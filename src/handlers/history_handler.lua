local M = {}

local json = require("utils.json")
local log = require("utils.log")
local perf = require("utils.perf")

-- History file path
local SAVE_PATH = "./ue4ss/Mods/Marquee/Scripts/data/performance_history.json"
local TMP_PATH = SAVE_PATH .. ".tmp"
local BAK_PATH = SAVE_PATH .. ".bak"   -- last-good copy; recovers PBs if the main file ever corrupts

local _cache = nil

local function shallow_copy(tbl)
	if type(tbl) ~= "table" then return nil end
	local copy = {}
	for k, v in pairs(tbl) do
		copy[k] = v
	end
	return copy
end


--- centralizes and sanitizes Primary Key (PK) generation
local function _getCleanPrimaryKey(session)
	if session.SongUniqueID and session.SongUniqueID ~= 0
		and session.SongUniqueID ~= "" and session.SongUniqueID ~= "0" then
		local num = tonumber(session.SongUniqueID)
		if num then
			return string.format("%.0f", num)
		end
		return tostring(session.SongUniqueID)
	end

	if session.SongName and session.SongName ~= ""
		and session.SongName == "No Song" then
		return nil
	end

	if session.AssetPath and session.AssetPath ~= "" then
		-- capture only what comes after the last dot
		-- e.g. "/Game/Pagoda/Maps/Song_Disco.Song_Disco" -> "Song_Disco"
		local clean = session.AssetPath:match("([^.]+)$")
		if clean and clean ~= "" then
			return clean
		end
		return session.AssetPath
	end

	-- PK must be AssetPath or SongUniqueID for consistency; SongName is too volatile.
	return nil
end

-- Read + decode a history file, or nil if missing / empty / corrupt.
local function _tryLoad(path)
	local f = io.open(path, "rb")
	if not f then return nil end
	local content = f:read("*all")
	f:close()
	if not content or content == "" then return nil end
	local ok, data = pcall(json.decode, content)
	if not ok or type(data) ~= "table" then return nil end
	return data
end

---@return table
function M.LoadHistory()
	if _cache ~= nil then return _cache end
	local t0 = perf.Begin()
	perf.Count("diskRead", 1)
	local data = _tryLoad(SAVE_PATH)
	if not data then
		-- primary unreadable (missing / empty / corrupt) -> recover from .bak before wiping
		data = _tryLoad(BAK_PATH)
		if data then
			log.info("[history] primary history unreadable — RECOVERED from .bak")
		else
			log.debug("No readable history (and no usable backup). Starting fresh.")
			data = {}
		end
	end
	_cache = data
	perf.End("history_load", t0)
	return _cache
end

---@param data table
function M.SaveHistory(data)
	_cache = data
	local t0 = perf.Begin()
	perf.Count("diskWrite", 1)
	local ok, content = pcall(json.encode, data)
	if not ok then
		perf.End("history_save", t0)
		log.error("Error encoding JSON history.")
		return
	end

	-- 1. ATOMIC WRITE: write to a temp file first
	local f = io.open(TMP_PATH, "wb")
	if not f then
		perf.End("history_save", t0)
		log.error("Could not open temporary history file for writing.")
		return
	end
	log.debug("Writing history to temp file")
	f:write(content)
	f:close()

	-- 2. SAFE SWAP (Windows blocks os.rename onto an existing file): remove then rename.
	os.remove(SAVE_PATH)
	local success, err = os.rename(TMP_PATH, SAVE_PATH)
	if success then
		log.debug("History saved atomically successfully.")
		-- mirror the good content to a backup so a future corrupt/interrupted main write can recover
		local fb = io.open(BAK_PATH, "wb")
		if fb then fb:write(content); fb:close() end
	else
		log.error("Atomic swap failed: " .. tostring(err) .. ". Executing fallback write.")
		local f_fallback = io.open(SAVE_PATH, "wb")
		if f_fallback then
			f_fallback:write(content)
			f_fallback:close()
		end
	end
	perf.End("history_save", t0)
end

--- Fetch a shallow snapshot of the Personal Best without exposing the cached entry to mutation
---@param session table The global state snapshot
---@return table|nil The PB snapshot or nil if not found
function M.GetPB(session)
	local pk = _getCleanPrimaryKey(session)
	if not pk or pk == "" then
		return nil
	end
	local history = M.LoadHistory()
	return shallow_copy(history[pk])
end

--- Core logic to update Personal Best
---@param session table The global state snapshot (__SessionAggAccuracy)
---@return boolean, table Returns whether it's a new record (isNewPB) and the updated PB data
function M.UpdateBestRun(session)
	log.debug("Updating best run for song: " .. (session.SongName or "Unknown"))

	local pk = _getCleanPrimaryKey(session)
	log.debug("Determined PK for history: " .. tostring(pk))

	if not pk or pk == "" then
		log.error("Could not determine a valid PK for history. Aborting update.")
		return false, nil
	end

	local history = M.LoadHistory()
	local hist_count = 0
	for _ in pairs(history) do
		hist_count = hist_count + 1
	end
	log.debug("Current history entries: " .. tostring(hist_count))

	local pb = history[pk]
		or {
			songName = session.SongName,
			songID = session.SongUniqueID or session.SongID or "Unknown",
			highScore = 0,
			bestCombo = 0,
			bestSync = 0,
			playCount = 0,
		}
	log.debug("Local Personal Best for: " .. tostring(pb.songName or pk))

	-- Increment the play counter
	pb.playCount = pb.playCount + 1

	-- Business Rule: update stats only if the current Score beats the stored high score
	local isNewPB = false
	local currentScore = session.TotalScore or 0
	if currentScore > pb.highScore or (pb.highScore == 0 and currentScore > 0) then
		isNewPB = true
		pb.highScore = currentScore
		pb.bestCombo = session.MaxCombo or pb.bestCombo
		pb.bestSync = session.FinalAvgSync or pb.bestSync
	end

	history[pk] = pb
	M.SaveHistory(history)

	return isNewPB, pb
end

return M
