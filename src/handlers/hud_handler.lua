local M = {}

local cfg = require("config")
local combat_stats = require("combat.combat_stats")
local in_game_progress_hud = require("imgui.in_game_progress_hud")
local results_hud = require("imgui.results_hud")
-- (input_overlay_hud removed to restore stability)
local status_indicator_hud = require("imgui.status_indicator_hud")
local hud_utils = require("utils.hud_utils")
local game_handles = require("utils.game_handles")
local perf = require("utils.perf")
local leveling = nil
do local ok, m = pcall(require, "leveling.leveling"); if ok then leveling = m end end

-- Enums for Mod State
M.States = {
	PRE_GAME = 1, -- Main Menu, Loading, Prep
	IN_GAME = 2, -- Countdown finished, actively playing
	RESULTS = 3, -- Song finished, HighScores screen visible
}

M.CurrentState = M.States.PRE_GAME

--- Returns true ONLY when in The Encore hub (O(1) cached per world transition)
function M.IsHubWorld()
	return game_handles.IsHubWorld()
end

--- Returns true for any non-gameplay map (O(1) cached per world transition)
function M.IsNonGameplayWorld()
	return game_handles.IsNonGameplayWorld()
end

-- Create-if-missing helpers: fast alive check in normal ticks; optional viewport verification.
local function ensureStats(verifyViewport)
	local ready = verifyViewport and in_game_progress_hud.IsValid() or in_game_progress_hud.IsAlive()
	if not ready then in_game_progress_hud.Create() end
end

local function ensureBadge(verifyViewport)
	local ready = verifyViewport and status_indicator_hud.IsValid() or status_indicator_hud.IsAlive()
	if not ready then
		status_indicator_hud.Create()
		M.UpdateModStatus()
		M.RefreshLevel()
	end
end

local function call_is_song_paused(subsys)
	return subsys:IsSongPaused() == true
end

local function isSongPaused()
	local sub = game_handles.GetMusicSubsystem()
	if not sub then return false end
	local ok, paused = pcall(call_is_song_paused, sub)
	return ok and paused == true
end

function M.ClearCache()
	game_handles.ClearAll()
end

--- Ensure only the widget the CURRENT state needs exists (lightweight fast path by default).
function M.EnsureUI(verifyViewport)
	local t0 = perf.Begin()
	if M.CurrentState == M.States.IN_GAME then
		ensureStats(verifyViewport)
	elseif M.CurrentState == M.States.PRE_GAME then
		if game_handles.IsHubWorld() then ensureBadge(verifyViewport) else status_indicator_hud.Destroy() end
	end
	-- RESULTS: the report is recreated on demand in results_hud.Show(); the badge and
	-- stats panel are intentionally absent there.
	perf.End("ensure_ui", t0)
end

function M.HideResultsUI()
	results_hud.Hide()
end

--- Primary Router for State Changes. Each state owns exactly the widgets it needs
--- and tears down the rest, so nothing lingers or draws where it shouldn't.
---@param newState number One of M.States
function M.SetState(newState, sessionState)
	M.CurrentState = newState
	local liveState = sessionState or _G.__SessionAggAccuracy

	if newState == M.States.PRE_GAME then
		-- hub: stats panel + report gone; badge only in The Encore
		in_game_progress_hud.Destroy()
		results_hud.Hide()
		if game_handles.IsHubWorld() then ensureBadge(true) else status_indicator_hud.Destroy() end
		M.RefreshLevel()

	elseif newState == M.States.IN_GAME then
		-- gameplay: badge + report gone; live stats panel up (if the tracker is on)
		status_indicator_hud.Destroy()
		results_hud.Hide()
		ensureStats(true)
		if liveState.IsTrackerVisible then
			in_game_progress_hud.SetVisibility(hud_utils.Visibility.HITTESTINVISIBLE)
		else
			in_game_progress_hud.SetVisibility(hud_utils.Visibility.HIDDEN)
		end

	elseif newState == M.States.RESULTS then
		-- results: only the report is drawn; hub badge + stats panel stay gone
		status_indicator_hud.Destroy()
		in_game_progress_hud.Destroy()
		if sessionState then
			results_hud.Show(sessionState)
		end
	end
end

--- Pre-game tick (hub/menus): maintain badge and self-heal into IN_GAME once a song starts.
function M.SyncPreGame(sessionState, hudTickCount)
	local verifyViewport = (hudTickCount == nil) or ((hudTickCount % 10) == 0)
	M.EnsureUI(verifyViewport)

	-- Self-healing state transition: if in a gameplay map but state is PRE_GAME, trigger OnSongStart only when a real song is playing
	if M.CurrentState == M.States.PRE_GAME and not game_handles.IsNonGameplayWorld() then
		local t0 = perf.Begin()
		if _G.CaptureSongMetadata then
			pcall(_G.CaptureSongMetadata)
		end
		local liveState = sessionState or _G.__SessionAggAccuracy
		if liveState and liveState.SongName and liveState.SongName ~= "Unknown" and liveState.SongName ~= "No Song" then
			if _G.OnSongStart then
				pcall(_G.OnSongStart)
			end
		end
		perf.End("pregame_heal", t0)
	end
end

--- Active gameplay tick (IN_GAME): poll combat stats, fold with sharedPos, update live HUD.
function M.SyncInGame(sessionState, sharedPos, hudTickCount)
	if M.CurrentState ~= M.States.IN_GAME then return end
	local t0 = perf.Begin()

	local liveState = sessionState or _G.__SessionAggAccuracy
	local is1Hz = (hudTickCount == nil) or ((hudTickCount % 10) == 0)

	if is1Hz then
		M.EnsureUI(true)
		if _G.CaptureSongMetadata then
			pcall(_G.CaptureSongMetadata)
		end
	end

	local snap = combat_stats.Poll(hudTickCount)
	combat_stats.Accumulate(liveState, snap, sharedPos)
	in_game_progress_hud.Update(liveState)

	if liveState.IsTrackerVisible and not isSongPaused() then
		in_game_progress_hud.SetVisibility(hud_utils.Visibility.HITTESTINVISIBLE)
	else
		in_game_progress_hud.SetVisibility(hud_utils.Visibility.HIDDEN)
	end

	perf.End("hud_sync", t0)
end

--- Backwards-compatible unified Sync entrypoint
function M.Sync(sessionState, sharedPos, hudTickCount)
	if M.CurrentState == M.States.IN_GAME then
		M.SyncInGame(sessionState, sharedPos, hudTickCount)
	elseif M.CurrentState == M.States.PRE_GAME then
		M.SyncPreGame(sessionState, hudTickCount)
	end
end

function M.UpdateModStatus(sessionState)
	local liveState = sessionState or _G.__SessionAggAccuracy
	status_indicator_hud.SetStatus(liveState.IsTrackerVisible)
	if M.CurrentState == M.States.IN_GAME then
		if liveState.IsTrackerVisible and not isSongPaused() then
			in_game_progress_hud.SetVisibility(hud_utils.Visibility.HITTESTINVISIBLE)
		else
			in_game_progress_hud.SetVisibility(hud_utils.Visibility.HIDDEN)
		end
	end
end

function M.RefreshLevel()
	if not leveling then return end
	local ok, p = pcall(leveling.Get)
	if ok and p then
		status_indicator_hud.SetLevel(
			string.format("Lv%d  %s", p.level, leveling.Title(p.level)),
			leveling.LevelColor(p.level))
	end
end

return M