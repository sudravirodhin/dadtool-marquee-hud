--[[ progression_handler.lua — read-only, spoiler-free snapshot of Dead as Disco's
  built-in song completions, visible unlock progress, and career counters.
  Zero gameplay tick cost: scans live UObjects only on demand when F4 opens. --]]
local M = {}

local game_handles = require("utils.game_handles")
local hud_utils = require("utils.hud_utils")
local resolver = require("lyrics.lyrics_resolver")
local perf = require("utils.perf")
local log = require("utils.log")

local is_indexable = game_handles.IsIndexable

M._builtinSongs     = nil    -- populated once at boot by lyrics_handler.DumpCatalogManifest() or getBuiltinSongs()
M._builtinKeySet    = {}     -- [key] = true for playable built-in tracks
M._sessionClears    = {}     -- [songKey] = { clears = N, stars = S } captured on OnResults
M._achCatalog       = nil    -- cached immutable achievement metadata { { tag, name, track }, ... }
M._defCache         = {}     -- cached immutable Definition condition specs keyed by "<kind>:<tag>:<state>"
M._snapCache        = nil    -- cached UObject* handles keyed to current Playthrough scope
M._discovery        = nil    -- staggered PRE_GAME discovery state

-- Live toast-watcher state (seeded once outside gameplay; polled in O(1) via cached UObject ptrs)
M._watchersReady    = false
M._watchedScopeObj  = nil
M._watchedScopeAddr = nil
M._unlockWatchers   = {}
M._progressWatchers = {}
M._milestoneWatchers = {}
M._knownClearedKeys = {}
M._knownClearedCount = 0
M._toasted          = {}
M._pollCount        = 0

local PLAYTHROUGH_SCOPE_TAG = "Progression.Scope.Playthrough"
local INF_DISCO_SCOPE_TAG   = "Progression.Scope.Playthrough.InfiniteDiscoSong"

local ABILITY_MILESTONES = { 25, 50, 100, 150, 200, 250, 500, 1000, 2500, 5000, 10000, 25000, 50000 }
local BOSS_MILESTONES    = { 5, 10, 25, 50, 100, 250, 500 }
local ENEMY_MILESTONES   = { 500, 1000, 2500, 5000, 10000, 25000, 50000, 100000 }
local PROGRESS_TIERS     = { 25, 50, 75, 90 }

local ABILITY_LABELS = {
	CounterAttack            = "Counter Attacks",
	BasicAttack              = "Basic Attacks",
	StrongAttack             = "Strong Attacks",
	RangedAttack             = "Ranged Attacks",
	DanceMove                = "Dance Moves",
	FeverRush                = "Fever Rush",
	Takedown                 = "Takedowns",
	Dodge                    = "Dodges",
	BassInvader              = "Bass Invader",
	Block                    = "Block",
	ChainLightning           = "Chain Lightning",
	Singularity              = "Singularity",
	VermillionDance          = "Vermillion Dance",
	VermillionDanceRetaliate = "Vermillion Retaliate",
	Windmill                 = "Windmill",
}

local COUNTER_LABELS = {
	["DefeatedEnemy.AnyEnemy"]     = "Enemies Defeated",
	["DefeatedEnemy.AnyBoss"]      = "Bosses Defeated",
	["Gameplay.LevelWon"]          = "Levels Won",
	["InfiniteDisco.RoundMax"]     = "Inf. Disco Max Round",
	["GameLoop.Completed"]         = "Runs Completed",
	["Gameplay.ScoreMax"]          = "High Score",
	["Gameplay.ComboMax"]          = "Max Combo",
	["Gameplay.DamageDealt"]       = "Damage Dealt",
	["Gameplay.DamageReceived"]    = "Damage Taken",
	["Gameplay.GainedCredits"]     = "Credits Earned",
	["Gameplay.Death"]             = "Deaths",
	["Song.SuccessCount"]          = "Songs Cleared",
	["PlayTime.TotalMilliseconds"] = "Play Time",
}

local CORE_MOVE_ORDER = {
	"BasicAttack", "StrongAttack", "RangedAttack", "CounterAttack",
	"Dodge", "Takedown", "DanceMove", "FeverRush",
}

local BOSS_ABILITY_DEFS = {
	{ key = "Windmill",                 enable = "Charlie.Windmill.Enable" },
	{ key = "Block",                    enable = "Prophet.Block.Enable" },
	{ key = "BassInvader",              enable = "Rebel.DropTheBaxe.Enable" },
	{ key = "ChainLightning",           enable = "Shred.ChainLightning.Enable" },
	{ key = "Singularity",              enable = "Doll.Singularity.Enable" },
	{ key = "VermillionDance",          enable = "Dancer.VermillionDance.Enable" },
	{ key = "VermillionDanceRetaliate", enable = "Dancer.VermillionDance.Enable" },
}

local ENEMY_LABELS = {
	["Guard.Baton"]         = "Baton Guard",
	["Guard.Shield"]        = "Shield Guard",
	["Grunt.MeleeDollClone"]= "Melee Doll Clone",
	["Ranged.DollClone"]    = "Ranged Doll Clone",
	["Grunt.FireEcho"]      = "Fire Echo",
	["Grunt.Echo"]          = "Echo",
	["Grunt.Stan"]          = "Stan",
	["Grunt.Mosher"]        = "Mosher",
}

local STATE_CATEGORIES = {
	{ pfx = "Progression.PlayerCosmetics.", cls = "PagodaProgressionCosmeticItem",       cat = "Cosmetic",    bucketKey = "cosmetics",   targetState = 3 },
	{ pfx = "Progression.Memorabilia.",     cls = "PagodaProgressionMemorabilia",        cat = "Memorabilia", bucketKey = "memorabilia", targetState = 3 },
	{ pfx = "Progression.PlayerUpgrades.",  cls = "PagodaProgressionPlayerUpgradeItem", cat = "Upgrade",     bucketKey = "upgrades",    targetState = 3 },
	{ pfx = "Progression.Challenge.",       cls = "PagodaProgressionChallenge",           cat = "Challenge",   bucketKey = "challenges",  targetState = 3 },
}

local function call_is_valid(obj) return obj:IsValid() end
local function call_get_addr(obj) return obj:GetAddress() end
local function call_get_class(obj) return obj:GetClass() end
local function call_get_fname(obj) return obj:GetFName() end
local function call_get_fullname(obj) return obj:GetFullName() end
local function call_get_scope(obj) return obj:GetScope() end
local function call_to_string(v) return v:ToString() end
local function call_song_done(obj) return obj:HasBeenCompleted() end
local function call_song_count(obj) return obj:GetTotalCompletionCount() end
local function call_song_stars(obj) return obj:GetBestStarRating() end
local function call_col_reached(obj) return obj:GetNumReached() end
local function call_col_total(obj) return obj:GetNum() end
local function call_get_current_state(obj) return obj.CurrentState end
local function call_get_field(obj, key) return obj[key] end
local function call_get_all_songs(sub) return sub:GetAllSongs() end
local function call_get_imported_uid(song) return song:GetImportedSongUniqueID() end
local function call_get_target_state(sd) return sd:GetTargetState() end

local function is_valid(obj)
	if not obj then return false end
	local ok, valid = pcall(call_is_valid, obj)
	return ok and valid == true
end

local function get_addr(obj)
	if not is_valid(obj) then return nil end
	local ok, addr = pcall(call_get_addr, obj)
	return ok and addr or nil
end

local function safe_field(obj, key)
	if obj == nil then return nil end
	local ok, res = pcall(call_get_field, obj, key)
	if ok then return res end
	return nil
end

local function safe_call1(fn, arg)
	if arg == nil then return nil end
	local ok, res = pcall(fn, arg)
	if ok then return res end
	return nil
end

local function unwrap(elem)
	if elem ~= nil and is_indexable(elem) then
		local fn = safe_field(elem, "get")
		if type(fn) == "function" then
			local okU, inner = pcall(fn, elem)
			if okU and inner ~= nil then return inner end
		end
	end
	return elem
end

local function safeName(v)
	if v == nil then return "" end
	if type(v) == "string" then
		return (v == "None") and "" or v
	end
	local ok, s = pcall(call_to_string, v)
	if not ok or type(s) ~= "string" or s == "None" then return "" end
	return s
end

local function safeTagName(tagStruct)
	if tagStruct == nil or not is_indexable(tagStruct) then return "" end
	local tn = safe_field(tagStruct, "TagName")
	if tn == nil then return "" end
	return safeName(tn)
end

local _tmpList = nil
local function _collect_tag_cb(_, elem)
	local tn = safeTagName(unwrap(elem))
	if tn ~= "" then
		_tmpList[#_tmpList + 1] = tn
	end
end
local function _collect_unwrapped_cb(_, elem)
	local obj = unwrap(elem)
	if obj ~= nil then
		_tmpList[#_tmpList + 1] = obj
	end
end
local function _collect_statedef_cb(_, elem)
	local sd = unwrap(elem)
	if not is_valid(sd) then return end
	local st = safe_field(sd, "State")
	if type(st) ~= "number" then
		st = safe_call1(call_get_target_state, sd)
	end
	if type(st) == "number" then
		local trigger = safe_field(sd, "AutoSetTrigger")
		local cond = (trigger ~= nil and is_indexable(trigger)) and safe_field(trigger, "Condition") or nil
		_tmpList[#_tmpList + 1] = { state = st, cond = is_valid(cond) and cond or nil }
	end
end
local function call_foreach_tag(arr) arr:ForEach(_collect_tag_cb) end
local function call_foreach_unwrapped(arr) arr:ForEach(_collect_unwrapped_cb) end
local function call_foreach_statedef(arr) arr:ForEach(_collect_statedef_cb) end

local function runForEachCollect(arr, callFn)
	local out = {}
	if not arr or not is_indexable(arr) then return out end
	local prev = _tmpList
	_tmpList = out
	pcall(callFn, arr)
	_tmpList = prev
	return out
end

local function safeClassName(obj)
	if not is_valid(obj) then return "" end
	local okC, cls = pcall(call_get_class, obj)
	if not okC or not is_valid(cls) then return "" end
	local okF, fn = pcall(call_get_fname, cls)
	if not okF then return "" end
	return safeName(fn)
end

local function startsWith(s, pfx)
	return type(s) == "string" and s:sub(1, #pfx) == pfx
end

local function splitTag(tag)
	local out = {}
	for part in tostring(tag or ""):gmatch("[^.]+") do
		out[#out + 1] = part
	end
	return out
end

local function humanizeWord(s)
	s = tostring(s or ""):gsub("_+", " ")
	s = s:gsub("(%l)(%u)", "%1 %2")
	s = s:gsub("(%a)(%d)", "%1 %2")
	s = s:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
	return s
end

local function humanizeTag(tag)
	if type(tag) ~= "string" or tag == "" then return "" end
	local parts = splitTag(tag)
	if #parts >= 4 and parts[1] == "Progression" and parts[2] == "Unlockable" and parts[3] == "Achievement" then
		return humanizeWord(parts[4])
	end
	if #parts >= 4 and parts[1] == "Progression" and parts[2] == "PlayerCosmetics" then
		if parts[3] == "DanceMoves" then
			return humanizeWord(parts[#parts]) .. " (Dance)"
		end
		return humanizeWord(parts[#parts]) .. " (" .. humanizeWord(parts[#parts - 1]) .. ")"
	end
	if #parts >= 3 and parts[1] == "Progression" and parts[2] == "Memorabilia" then
		if #parts >= 4 then
			return humanizeWord(parts[#parts - 1]) .. ": " .. humanizeWord(parts[#parts])
		end
		return humanizeWord(parts[#parts])
	end
	if #parts >= 3 and parts[1] == "Progression" and parts[2] == "PlayerUpgrades" then
		if #parts >= 4 then
			return humanizeWord(parts[#parts - 1]) .. " - " .. humanizeWord(parts[#parts])
		end
		return humanizeWord(parts[#parts])
	end
	if #parts >= 3 and parts[1] == "Progression" and parts[2] == "Challenge" then
		local segs = {}
		for i = 3, #parts do segs[#segs + 1] = humanizeWord(parts[i]) end
		return table.concat(segs, " - ")
	end
	if #parts >= 3 and parts[1] == "Progression" and parts[2] == "AbilityCounter" then
		return ABILITY_LABELS[parts[3]] or humanizeWord(parts[3])
	end
	if #parts >= 3 and parts[1] == "Progression" and parts[2] == "Counter" then
		local rest = table.concat(parts, ".", 3)
		if COUNTER_LABELS[rest] then return COUNTER_LABELS[rest] end
		if #parts >= 4 then
			return humanizeWord(parts[#parts - 1]) .. " " .. humanizeWord(parts[#parts])
		end
		return humanizeWord(parts[#parts])
	end
	if #parts >= 3 and parts[1] == "Progression" and (parts[2] == "SongCompletion" or parts[2] == "LevelCompletion") then
		return humanizeWord(parts[3])
	end
	if #parts >= 3 and parts[1] == "Progression" and parts[2] == "PickupItem" then
		return humanizeWord(parts[#parts])
	end
	return humanizeWord(parts[#parts])
end

local function formatInnerName(innerName, baseLabel)
	if innerName == "PerfectActivationCounter" then return "Perfect " .. baseLabel
	elseif innerName == "FailedCounter" then return "Failed " .. baseLabel
	elseif innerName == "CompletionCount" then return baseLabel .. " Clears"
	elseif innerName == "HighestStarRating" then return baseLabel .. " Stars"
	end
	return baseLabel
end

local function collectTagContainer(container)
	if container == nil or not is_indexable(container) then return {} end
	local arr = safe_field(container, "GameplayTags")
	return runForEachCollect(arr, call_foreach_tag)
end

function M.HasBuiltinSongs()
	return M._builtinSongs ~= nil and #M._builtinSongs > 0
end

-- Extract playable built-in songs once if DumpCatalogManifest hasn't populated M._builtinSongs yet.
local function getBuiltinSongs()
	if M._builtinSongs and #M._builtinSongs > 0 then
		return M._builtinSongs
	end

	perf.Count("findAllOf", 1)
	local cats = FindAllOf("PagodaSongCatalogSubsystem")
	if not cats or #cats == 0 then return {} end
	local sub = cats[1]
	if not is_valid(sub) then return {} end

	local arr = safe_field(sub, "SongAssets")
	if not arr or not is_indexable(arr) then
		arr = safe_call1(call_get_all_songs, sub)
	end
	if not arr or not is_indexable(arr) then return {} end

	local list = {}
	local songs = runForEachCollect(arr, call_foreach_unwrapped)
	for i = 1, #songs do
		local song = songs[i]
		if is_valid(song) then
			local full = safe_call1(call_get_fullname, song)
			if type(full) == "string" and not full:find("Default__", 1, true) then
				local imported = (safe_field(song, "bImportedSong") == true)
				local uid = safe_call1(call_get_imported_uid, song)
				if not imported and (uid == nil or uid == 0 or uid == "0" or uid == "") then
					local name = safeName(safe_field(song, "SongName"))
					if not resolver.IsPlaceholderSong({ SongName = name, AssetPath = full }) then
						local uiVis = safe_field(song, "UIVisibility")
						if uiVis == nil then uiVis = 1 end
						if uiVis ~= 2 then   -- EPagodaSongUIVisibility::Hide
							local key = full:match("([^.]+)$") or full
							list[#list + 1] = {
								key = key,
								name = (name ~= "" and name) or key,
								jukeboxTag = safeTagName(safe_field(song, "JukeBoxSongTag")),
								progTag = safeTagName(safe_field(song, "ProgressionTag")),
							}
						end
					end
				end
			end
		end
	end

	if #list > 0 then
		M._builtinSongs = list
		M._builtinKeySet = {}
		for i = 1, #list do M._builtinKeySet[list[i].key] = true end
	end
	return list
end

function M.SetBuiltinSongs(songs)
	if type(songs) == "table" and #songs > 0 then
		M._builtinSongs = songs
		M._builtinKeySet = {}
		for i = 1, #songs do M._builtinKeySet[songs[i].key] = true end
	end
end

function M.RecordCompletion(state, mode)
	if not state or (state.TotalScore or 0) <= 0 then return nil end
	if state.SongIsImported == true then return nil end
	local uid = state.SongUniqueID
	if uid ~= nil and uid ~= 0 and uid ~= "0" and uid ~= "" then return nil end

	local path = state.AssetPath
	if type(path) ~= "string" or path == "" then return nil end
	local key = path:match("([^.]+)$") or path
	if key == "" or resolver.IsPlaceholderSong(state) then return nil end

	local entry = M._sessionClears[key]
	if not entry then
		entry = { clears = 0, stars = 0 }
		M._sessionClears[key] = entry
	end
	entry.clears = entry.clears + 1
	local s = tonumber(state.StarsAtEnd) or 0
	if s > entry.stars then entry.stars = s end
	-- A completed run can spawn new InfiniteDiscoSong / DefeatedEnemy variables; drop handle cache so next F4/hub rescans.
	M._snapCache = nil
	M._discovery = nil
	log.debug(string.format("[progression] recorded session clear: %s (mode=%s, stars=%d)", key, tostring(mode), s))

	if M._watchersReady and M._builtinKeySet[key] and not M._knownClearedKeys[key] then
		M._knownClearedKeys[key] = true
		M._knownClearedCount = M._knownClearedCount + 1
		local dedup = "song:" .. key
		if not M._toasted[dedup] then
			M._toasted[dedup] = true
			local songName = (type(state.SongName) == "string" and state.SongName ~= "") and state.SongName or key
			local total = M._builtinSongs and #M._builtinSongs or 0
			return {
				kind  = "song",
				title = "NEW SONG CLEARED!",
				body  = (total > 0)
					and string.format("%s  (%d / %d Built-In)", songName, M._knownClearedCount, total)
					or songName,
			}
		end
	end
	return nil
end

local function isTagSetEntryComplete(tag, ctx)
	if tag:find("^Progression%.SongCompletion%.") then
		local sc = ctx.songCompByTag[tag]
		return sc ~= nil and (sc.done or sc.clears >= 1)
	end
	local cur = ctx.playthroughVals[tag] or 0
	if tag:find("^Progression%.PlayerCosmetics%.")
		or tag:find("^Progression%.Memorabilia%.")
		or tag:find("^Progression%.PlayerUpgrades%.") then
		return cur >= 3
	elseif tag:find("^Progression%.Challenge%.") then
		return cur >= 4
	elseif tag:find("^Progression%.JukeBoxSong%.") then
		return cur >= 2
	end
	return cur >= 1
end

-- Parse immutable Definition condition tree into pure-Lua specs (zero UObject* pointers retained).
local function walkConditionParse(cond, specs, depth)
	if depth > 8 or not is_valid(cond) then return end
	local cls = safeClassName(cond)
	if cls == "" then return end

	if cls == "PagodaProgressionCondition_Value" then
		local tags = collectTagContainer(safe_field(cond, "TagsToInclude"))
		if #tags == 0 then return end

		local res = safe_field(cond, "Resolver")
		if not is_valid(res) then return end

		local innerName = ""
		local resCls = safeClassName(res)
		for _ = 1, 4 do
			if resCls ~= "PagodaProgressionCompositeStateResolver" then break end
			local nm = safeName(safe_field(res, "InnerVariableName"))
			if nm ~= "" then innerName = nm end
			res = safe_field(res, "InnerVariableResolver")
			if not is_valid(res) then return end
			resCls = safeClassName(res)
		end

		if resCls == "PagodaProgressionCounterStateResolver" then
			local asTs = (safe_field(res, "bAsTimespan") == true)
			if asTs then
				local ts = safe_field(res, "Timespan")
				local ticks = (ts ~= nil and is_indexable(ts)) and (tonumber(safe_field(ts, "Ticks")) or 0) or 0
				if ticks > 0 then
					local tag = tags[1]
					if ticks >= 600000000 then
						specs[#specs + 1] = {
							kind = "timespan", tag = tag, label = humanizeTag(tag),
							target = math.max(1, math.floor(ticks / 600000000)),
							unit = "m", divisor = 60000,
						}
					else
						specs[#specs + 1] = {
							kind = "timespan", tag = tag, label = humanizeTag(tag),
							target = math.max(1, math.floor(ticks / 10000000)),
							unit = "s", divisor = 1000,
						}
					end
				end
			else
				local target = tonumber(safe_field(res, "Counter")) or 0
				if target > 0 then
					local tag = tags[1]
					local normInner = innerName:gsub("%s+", "")
					specs[#specs + 1] = {
						kind = startsWith(tag, "Progression.AbilityCounter.") and "ability" or "counter",
						tag = tag, normInner = normInner,
						label = formatInnerName(normInner, humanizeTag(tag)),
						target = target,
					}
				end
			end
		elseif resCls == "PagodaProgressionCollectionNumReachedResolver" then
			local target = tonumber(safe_field(res, "NumReached")) or 0
			if target > 0 then
				local tag = tags[1]
				specs[#specs + 1] = {
					kind = "col_num", tag = tag, label = humanizeTag(tag), target = target,
				}
			end
		elseif resCls == "PagodaProgressionCollectionPercentageResolver" then
			local pct = tonumber(safe_field(res, "Percentage")) or 0
			if pct > 0 then
				local tag = tags[1]
				specs[#specs + 1] = {
					kind = "col_pct", tag = tag, label = humanizeTag(tag),
					frac = (pct > 1.001) and (pct / 100.0) or pct,
				}
			end
		elseif #tags > 1 then
			specs[#specs + 1] = {
				kind = "tag_set", tags = tags,
				label = humanizeTag(tags[1]) .. " set",
				target = #tags,
			}
		elseif #tags == 1 then
			local tag = tags[1]
			if not tag:find("%.Dialogue%.") then
				local lbl
				if startsWith(tag, "Progression.SongCompletion.") then
					lbl = "Clear " .. humanizeWord(tag:sub(28))
				elseif startsWith(tag, "Progression.LevelCompletion.") then
					lbl = "Complete " .. humanizeWord(tag:sub(29))
				elseif startsWith(tag, "Progression.Challenge.") then
					lbl = "Challenge: " .. humanizeTag(tag)
				elseif startsWith(tag, "Progression.PickupItem.") then
					lbl = "Find " .. humanizeWord(tag:match("([^.]+)$") or tag)
				else
					lbl = humanizeTag(tag)
				end
				if lbl and lbl ~= "" then
					specs[#specs + 1] = {
						kind = "hint", tag = tag, label = lbl, target = 1, isHint = true,
					}
				end
			end
		end
		return
	end

	-- Composite node (_AND, _OR, PagodaProgressionCondition_Composite): recurse into InnerConditions
	local inner = safe_field(cond, "InnerConditions")
	if inner and is_indexable(inner) then
		local children = runForEachCollect(inner, call_foreach_unwrapped)
		for i = 1, #children do
			local child = children[i]
			if is_valid(child) then
				walkConditionParse(child, specs, depth + 1)
			end
		end
	end
end

local function parseDefRequirements(defObj, wantedState)
	local specs = {}
	local hasTargetDef = false
	if not is_valid(defObj) then return specs, false end
	local defs = safe_field(defObj, "StateDefs")
	if not defs or not is_indexable(defs) then return specs, false end

	local entries = runForEachCollect(defs, call_foreach_statedef)
	for i = 1, #entries do
		local sd = entries[i]
		if sd.state == wantedState then
			hasTargetDef = true
			if sd.cond then
				walkConditionParse(sd.cond, specs, 0)
			end
		end
	end
	return specs, hasTargetDef
end

local function getCachedDefSpecs(cacheKey, defObj, wantedState)
	local cached = M._defCache[cacheKey]
	if cached then return cached end
	if not is_valid(defObj) then return nil end
	local specs, hasTargetDef = parseDefRequirements(defObj, wantedState)
	local entry = { specs = specs, hasTargetDef = hasTargetDef }
	M._defCache[cacheKey] = entry
	return entry
end

local function evalDefSpecs(specs, ctx)
	local out = {}
	for i = 1, #specs do
		local s = specs[i]
		local kind = s.kind
		if kind == "timespan" then
			local cur = math.floor((ctx.playthroughVals[s.tag] or 0) / s.divisor)
			out[#out + 1] = {
				label = s.label, cur = cur, target = s.target, unit = s.unit,
				met = (cur >= s.target),
			}
		elseif kind == "ability" then
			local ac = ctx.abilityCounters[s.tag]
			local k = (s.normInner ~= "" and ac and ac[s.normInner] ~= nil) and s.normInner or "ActivationCounter"
			local cur = (ac and ac[k]) or 0
			out[#out + 1] = {
				label = s.label, cur = cur, target = s.target,
				met = (cur >= s.target), tag = s.tag, normInner = s.normInner,
			}
		elseif kind == "counter" then
			local cur = ctx.playthroughVals[s.tag] or 0
			out[#out + 1] = {
				label = s.label, cur = cur, target = s.target,
				met = (cur >= s.target), tag = s.tag, normInner = s.normInner,
			}
		elseif kind == "col_num" then
			local col = ctx.collections[s.tag]
			local cur = (col and col.reached) or 0
			out[#out + 1] = {
				label = s.label, cur = cur, target = s.target,
				met = (cur >= s.target),
			}
		elseif kind == "col_pct" then
			local col = ctx.collections[s.tag]
			if col and col.total > 0 then
				local target = math.max(1, math.ceil(col.total * s.frac))
				out[#out + 1] = {
					label = s.label, cur = col.reached, target = target,
					met = (col.reached >= target),
				}
			else
				local target = math.floor(s.frac * 100 + 0.5)
				out[#out + 1] = {
					label = s.label, cur = 0, target = target, unit = "%",
					met = false,
				}
			end
		elseif kind == "tag_set" then
			local metCount = 0
			local tags = s.tags
			for j = 1, #tags do
				if isTagSetEntryComplete(tags[j], ctx) then
					metCount = metCount + 1
				end
			end
			out[#out + 1] = {
				label = s.label, cur = metCount, target = s.target,
				met = (metCount >= s.target),
			}
		elseif kind == "hint" then
			local met = isTagSetEntryComplete(s.tag, ctx)
			out[#out + 1] = {
				label = s.label, cur = met and 1 or 0, target = 1,
				met = met, isHint = true,
			}
		end
	end
	return out
end

local function pickPrimaryReq(reqs)
	if not reqs or #reqs == 0 then return nil end
	local best, bestScore = reqs[1], -1
	for i = 1, #reqs do
		local r = reqs[i]
		local s = (r.target > 1) and (2 + math.min(1, (r.cur or 0) / r.target)) or ((r.cur or 0) / math.max(1, r.target))
		if s > bestScore then
			bestScore = s
			best = r
		end
	end
	return best
end

local function matchScopeSongKey(ctxName, builtinKeySet, builtinSongs)
	if not ctxName or ctxName == "" then return nil end
	if builtinKeySet[ctxName] then return ctxName end
	for i = 1, #builtinSongs do
		local k = builtinSongs[i].key
		local suffix = "_" .. k
		if #ctxName > #suffix and ctxName:sub(-#suffix) == suffix then
			return k
		end
	end
	return ctxName:match("^PagodaPT_M_%d+_(.+)$")
end

local function getAchCatalog()
	if M._achCatalog then
		return M._achCatalog
	end
	perf.Count("findAllOf", 1)
	local raw = FindAllOf("PagodaAchievementDataAsset")
	if not raw then return {} end
	local out = {}
	for i = 1, #raw do
		local a = raw[i]
		if is_valid(a) then
			local full = safe_call1(call_get_fullname, a)
			if type(full) == "string" and not full:find("Default__", 1, true) then
				local tag = safeTagName(safe_field(a, "VariableTag"))
				if tag ~= "" then
					local track = (safe_field(a, "bTrackProgress") == true)
					if track then
						getCachedDefSpecs("ach:" .. tag, safe_field(a, "Definition"), 1)
					end
					out[#out + 1] = {
						tag = tag,
						name = humanizeTag(tag),
						track = track,
					}
				end
			end
		end
	end
	if #out > 0 then M._achCatalog = out end
	return out
end

local function tallyState(bucket, cur)
	if cur == 2 then
		bucket.locked = bucket.locked + 1
	elseif cur == 3 then
		bucket.buyable = bucket.buyable + 1
	elseif cur == 4 then
		bucket.owned = bucket.owned + 1
	end
end

local function makeAbilityRow(tag, ac)
	ac = ac or {}
	local act = ac.ActivationCounter or 0
	local perfCnt = ac.PerfectActivationCounter or 0
	return {
		label = humanizeTag(tag),
		value = act,
		extra = (perfCnt > 0) and perfCnt or nil,
	}
end

local function buildCareerSummary(playthroughVals)
	local out = {}
	local function add(label, tag)
		out[#out + 1] = { label = label, value = playthroughVals[tag] or 0 }
	end

	add("Enemies Defeated",     "Progression.Counter.DefeatedEnemy.AnyEnemy")
	add("Bosses Defeated",      "Progression.Counter.DefeatedEnemy.AnyBoss")
	add("Levels Won",           "Progression.Counter.Gameplay.LevelWon")
	add("Inf. Disco Max Round", "Progression.Counter.InfiniteDisco.RoundMax")
	add("Best Score",           "Progression.Counter.Gameplay.ScoreMax")
	add("Max Combo",            "Progression.Counter.Gameplay.ComboMax")
	add("Damage Dealt",         "Progression.Counter.Gameplay.DamageDealt")
	add("Credits Earned",       "Progression.Counter.Gameplay.GainedCredits")
	add("Deaths",               "Progression.Counter.Gameplay.Death")

	local totalMs = playthroughVals["Progression.Counter.PlayTime.TotalMilliseconds"] or 0
	local totalMin = math.floor(totalMs / 60000)
	out[#out + 1] = {
		label = "Play Time",
		valueText = string.format("%dh %dm", math.floor(totalMin / 60), totalMin % 60),
	}
	return out
end

local function buildCoreMoves(abilityCounters)
	local out = {}
	for i = 1, #CORE_MOVE_ORDER do
		local tag = "Progression.AbilityCounter." .. CORE_MOVE_ORDER[i]
		out[#out + 1] = makeAbilityRow(tag, abilityCounters[tag])
	end
	return out
end

local function hasAbilityActivity(ac)
	if not ac then return false end
	return (ac.ActivationCounter or 0) > 0
		or (ac.PerfectActivationCounter or 0) > 0
		or (ac.FailedCounter or 0) > 0
end

local function buildBossAbilities(playthroughVals, abilityCounters)
	local out, handled = {}, {}
	for i = 1, #CORE_MOVE_ORDER do
		handled["Progression.AbilityCounter." .. CORE_MOVE_ORDER[i]] = true
	end

	for i = 1, #BOSS_ABILITY_DEFS do
		local def = BOSS_ABILITY_DEFS[i]
		local tag = "Progression.AbilityCounter." .. def.key
		handled[tag] = true
		local ac = abilityCounters[tag]
		local unlocked = ((playthroughVals["Progression.Unlockable.Upgrades." .. def.enable] or 0) >= 1)
			or ((playthroughVals["Progression.PlayerUpgrades." .. def.enable] or 0) >= 3)
		if hasAbilityActivity(ac) or unlocked then
			out[#out + 1] = makeAbilityRow(tag, ac)
		end
	end

	-- Forward-compatible: include any additional active ability counters not in known lists
	local extra = {}
	for tag, ac in pairs(abilityCounters) do
		if not handled[tag] and hasAbilityActivity(ac) then
			extra[#extra + 1] = makeAbilityRow(tag, ac)
		end
	end
	table.sort(extra, function(a, b) return a.label:lower() < b.label:lower() end)
	for i = 1, #extra do out[#out + 1] = extra[i] end
	return out
end

local function buildDefeatCounters(playthroughVals)
	local bosses, enemies = {}, {}
	local pfx = "Progression.Counter.DefeatedEnemy."
	for tag, val in pairs(playthroughVals) do
		if startsWith(tag, pfx) and val > 0
			and tag ~= "Progression.Counter.DefeatedEnemy.AnyEnemy"
			and tag ~= "Progression.Counter.DefeatedEnemy.AnyBoss" then
			local sub = tag:sub(#pfx + 1)
			if startsWith(sub, "Boss.") then
				local name = sub:sub(6)
				bosses[#bosses + 1] = { label = humanizeWord(name) .. " (Boss)", value = val }
			else
				local lbl = ENEMY_LABELS[sub] or humanizeWord(sub:match("([^.]+)$") or sub)
				enemies[#enemies + 1] = { label = lbl, value = val }
			end
		end
	end
	table.sort(bosses,  function(a, b) return a.label:lower() < b.label:lower() end)
	table.sort(enemies, function(a, b)
		if a.value ~= b.value then return a.value > b.value end
		return a.label:lower() < b.label:lower()
	end)
	local out = {}
	for i = 1, #bosses  do out[#out + 1] = bosses[i]  end
	for i = 1, #enemies do out[#out + 1] = enemies[i] end
	return out
end

local function resetWatchers()
	M._watchersReady     = false
	M._watchedScopeObj   = nil
	M._watchedScopeAddr  = nil
	M._unlockWatchers    = {}
	M._progressWatchers  = {}
	M._milestoneWatchers = {}
end

local function clearScopeCaches()
	M._snapCache  = nil
	M._discovery  = nil
	M._defCache   = {}
	M._achCatalog = nil
end

local function invalidateAllCaches()
	clearScopeCaches()
	resetWatchers()
end

local function checkWatchedScopeValid()
	if not M._watchedScopeObj then return false end
	if not is_valid(M._watchedScopeObj) then
		invalidateAllCaches()
		return false
	end
	local addr = get_addr(M._watchedScopeObj)
	if not addr or addr ~= M._watchedScopeAddr then
		invalidateAllCaches()
		return false
	end
	return true
end

function M.InvalidateCache()
	clearScopeCaches()
	if M._watchedScopeObj ~= nil then
		checkWatchedScopeValid()
	end
end

function M.IsDiscoveryActive()
	return M._discovery ~= nil
end

function M.NeedsRefresh()
	if not M._watchersReady then return true end
	if not checkWatchedScopeValid() then return true end
	if not M._snapCache then return true end
	if not is_valid(M._snapCache.scopeObj) or get_addr(M._snapCache.scopeObj) ~= M._snapCache.scopeAddr then
		clearScopeCaches()
		return true
	end
	return false
end

local function advanceMilestoneIdx(milestones, cur)
	local idx = 1
	while idx <= #milestones and cur >= milestones[idx] do
		idx = idx + 1
	end
	return idx
end

local function highestProgressTier(cur, target)
	if not target or target <= 0 then return 0 end
	local pct = math.floor(((cur or 0) / target) * 100)
	local hit = 0
	for i = 1, #PROGRESS_TIERS do
		if pct >= PROGRESS_TIERS[i] then
			hit = PROGRESS_TIERS[i]
		end
	end
	return hit
end

local function scopeOfVar(v, scopesByAddr)
	local sc = safe_call1(call_get_scope, v)
	if not sc then return nil end
	local addr = get_addr(sc)
	return addr and scopesByAddr[addr] or nil
end

local function scanScopes(builtinSongs, builtinKeySet)
	local scopesByAddr = {}
	local playthroughScopeObj, playthroughScopeAddr = nil, nil
	perf.Count("findAllOf", 1)
	local scopes = FindAllOf("PagodaProgressionScope")
	if scopes then
		for i = 1, #scopes do
			local sc = scopes[i]
			local addr = get_addr(sc)
			if addr then
				local sTag = safeTagName(safe_field(sc, "ScopeTag"))
				local ctx  = safeName(safe_field(sc, "ContextId"))
				local sk = nil
				if sTag == INF_DISCO_SCOPE_TAG then
					sk = matchScopeSongKey(ctx, builtinKeySet, builtinSongs)
				elseif sTag == PLAYTHROUGH_SCOPE_TAG and not playthroughScopeObj then
					playthroughScopeObj = sc
					playthroughScopeAddr = addr
				end
				scopesByAddr[addr] = { tag = sTag, ctx = ctx, songKey = sk }
			end
		end
	end
	return scopesByAddr, playthroughScopeObj, playthroughScopeAddr
end

local function scanAbilityCounters(scopesByAddr)
	local entries = {}
	perf.Count("findAllOf", 1)
	local acs = FindAllOf("PagodaProgressionAbilityCounter")
	if not acs then return entries end
	for i = 1, #acs do
		local ac = acs[i]
		if is_valid(ac) then
			local scInfo = scopeOfVar(ac, scopesByAddr)
			if scInfo and scInfo.tag == PLAYTHROUGH_SCOPE_TAG then
				local tag = safeTagName(safe_field(ac, "Tag"))
				if tag ~= "" then
					local actObj  = safe_field(ac, "ActivationCounter")
					local perfObj = safe_field(ac, "PerfectActivationCounter")
					local failObj = safe_field(ac, "FailedCounter")
					entries[#entries + 1] = {
						tag     = tag,
						actObj  = is_valid(actObj)  and actObj  or nil,
						perfObj = is_valid(perfObj) and perfObj or nil,
						failObj = is_valid(failObj) and failObj or nil,
					}
				end
			end
		end
	end
	return entries
end

local function scanPlaythroughTaggedObjects(className, scopesByAddr)
	local entries = {}
	perf.Count("findAllOf", 1)
	local objs = FindAllOf(className)
	if not objs then return entries end
	for i = 1, #objs do
		local obj = objs[i]
		if is_valid(obj) then
			local scInfo = scopeOfVar(obj, scopesByAddr)
			if scInfo and scInfo.tag == PLAYTHROUGH_SCOPE_TAG then
				local tag = safeTagName(safe_field(obj, "Tag"))
				if tag ~= "" then
					entries[#entries + 1] = { tag = tag, obj = obj }
				end
			end
		end
	end
	return entries
end

local function scanProgressionValues(scopesByAddr)
	local songClearEntries = {}
	local playthroughValEntries = {}
	perf.Count("findAllOf", 1)
	local vals = FindAllOf("PagodaProgressionValue")
	if not vals then return songClearEntries, playthroughValEntries end

	for i = 1, #vals do
		local v = vals[i]
		if is_valid(v) then
			local scInfo = scopeOfVar(v, scopesByAddr)
			if scInfo then
				local tag = safeTagName(safe_field(v, "Tag"))
				local cur = safe_field(v, "CurrentState")
				if tag ~= "" and type(cur) == "number" then
					if scInfo.tag == INF_DISCO_SCOPE_TAG and scInfo.songKey then
						if tag == "Progression.Counter.Song.SuccessCount" then
							songClearEntries[#songClearEntries + 1] = { songKey = scInfo.songKey, field = "clears", obj = v }
						elseif tag == "Progression.Counter.Song.HighestStarRating" then
							songClearEntries[#songClearEntries + 1] = { songKey = scInfo.songKey, field = "stars", obj = v }
						end
					elseif scInfo.tag == PLAYTHROUGH_SCOPE_TAG and not startsWith(tag, "Progression.AbilityCounter.") then
						-- Enforce exact UClass for state-bearing prefixes so inner composite
						-- counters sharing the same tag (e.g. Challenge stats) never collide.
						if startsWith(tag, "Progression.JukeBoxSong.") then
							if safeClassName(v) == "PagodaProgressionJukeBoxSong" then
								playthroughValEntries[#playthroughValEntries + 1] = { tag = tag, obj = v, kind = "jukebox" }
							end
						elseif startsWith(tag, "Progression.Unlockable.Achievement.") then
							if safeClassName(v) == "PagodaProgressionUnlockable" then
								playthroughValEntries[#playthroughValEntries + 1] = { tag = tag, obj = v, kind = "ach" }
							end
						else
							local matchedIdx = nil
							local isStatePrefix = false
							for ci = 1, #STATE_CATEGORIES do
								local row = STATE_CATEGORIES[ci]
								if startsWith(tag, row.pfx) then
									isStatePrefix = true
									if safeClassName(v) == row.cls then
										matchedIdx = ci
									end
									break
								end
							end
							if matchedIdx then
								playthroughValEntries[#playthroughValEntries + 1] = {
									tag       = tag,
									obj       = v,
									kind      = "state",
									catIdx    = matchedIdx,
									humanName = humanizeTag(tag),
									isTest    = (tag:lower():find("%.test") ~= nil),
								}
							elseif not isStatePrefix then
								playthroughValEntries[#playthroughValEntries + 1] = { tag = tag, obj = v, kind = "plain" }
							end
						end
					end
				end
			end
		end
	end
	return songClearEntries, playthroughValEntries
end

local function readAbilityField(obj, entry, objs, fieldName)
	if obj == nil then return true end
	if not is_valid(obj) then return false end
	local ok, val = pcall(call_get_current_state, obj)
	entry[fieldName] = (ok and tonumber(val)) or 0
	if objs then objs[fieldName] = obj end
	return true
end

local function evaluateFromCache(snapCache, achCatalog, buildWatchers, allowNoScope)
	if not snapCache then return nil end
	if snapCache.scopeObj ~= nil then
		if not is_valid(snapCache.scopeObj) then return nil end
		local sAddr = get_addr(snapCache.scopeObj)
		if not sAddr or sAddr ~= snapCache.scopeAddr then return nil end
		if M._watchedScopeAddr ~= nil and sAddr ~= M._watchedScopeAddr then
			invalidateAllCaches()
			return nil
		end
	elseif not allowNoScope then
		return nil
	end

	-- 1. Ability counters in Playthrough scope
	local abilityCounters = {}
	local abilityObjs = buildWatchers and {} or nil
	for i = 1, #snapCache.abilityEntries do
		local e = snapCache.abilityEntries[i]
		local entry = {}
		local objs = buildWatchers and {} or nil
		if not readAbilityField(e.actObj, entry, objs, "ActivationCounter") then return nil end
		if not readAbilityField(e.perfObj, entry, objs, "PerfectActivationCounter") then return nil end
		if not readAbilityField(e.failObj, entry, objs, "FailedCounter") then return nil end
		abilityCounters[e.tag] = entry
		if abilityObjs then abilityObjs[e.tag] = objs end
	end

	-- 2. Song completions in Playthrough scope
	local songCompByTag = {}
	for i = 1, #snapCache.songCompEntries do
		local e = snapCache.songCompEntries[i]
		if not is_valid(e.obj) then return nil end
		local okD, done = pcall(call_song_done, e.obj)
		local okC, cnt = pcall(call_song_count, e.obj)
		local okSt, stars = pcall(call_song_stars, e.obj)
		songCompByTag[e.tag] = {
			done   = (okD and done == true),
			clears = (okC and tonumber(cnt)) or 0,
			stars  = (okSt and tonumber(stars)) or 0,
		}
	end

	-- 3. Collections in Playthrough scope
	local collections = {}
	for i = 1, #snapCache.collectionEntries do
		local e = snapCache.collectionEntries[i]
		if not is_valid(e.obj) then return nil end
		local okR, r = pcall(call_col_reached, e.obj)
		local okT, t = pcall(call_col_total, e.obj)
		collections[e.tag] = {
			reached = (okR and tonumber(r)) or 0,
			total   = (okT and tonumber(t)) or 0,
		}
	end

	-- 4. Scalar progression values (Infinite Disco song clears + Playthrough states/counters)
	local songClears = {}
	for i = 1, #snapCache.songClearEntries do
		local e = snapCache.songClearEntries[i]
		if not is_valid(e.obj) then return nil end
		local ok, cur = pcall(call_get_current_state, e.obj)
		if ok and type(cur) == "number" then
			local rec = songClears[e.songKey]
			if not rec then
				rec = { clears = 0, stars = 0 }
				songClears[e.songKey] = rec
			end
			if e.field == "clears" and cur > rec.clears then
				rec.clears = cur
			elseif e.field == "stars" and cur > rec.stars then
				rec.stars = cur
			end
		end
	end

	local playthroughVals = {}
	local valObjs = buildWatchers and {} or nil
	local jukeboxStates = {}
	local achStates = {}
	local achObjs = buildWatchers and {} or nil
	local visibleLockedItems = {}
	local watchedPurchasables = buildWatchers and {} or nil
	local counts = {
		achievements = { unlocked = 0, total = 0 },
		cosmetics    = { locked = 0, buyable = 0, owned = 0, total = 0 },
		memorabilia  = { locked = 0, buyable = 0, owned = 0, total = 0 },
		upgrades     = { locked = 0, buyable = 0, owned = 0, total = 0 },
		challenges   = { locked = 0, buyable = 0, owned = 0, total = 0 },
	}

	for i = 1, #snapCache.playthroughValEntries do
		local e = snapCache.playthroughValEntries[i]
		if not is_valid(e.obj) then return nil end
		local ok, cur = pcall(call_get_current_state, e.obj)
		if ok and type(cur) == "number" then
			local tag = e.tag
			playthroughVals[tag] = cur
			if valObjs then valObjs[tag] = e.obj end
			if e.kind == "jukebox" then
				jukeboxStates[tag] = cur
			elseif e.kind == "ach" then
				achStates[tag] = cur
				if achObjs then achObjs[tag] = e.obj end
			elseif e.kind == "state" then
				local row = STATE_CATEGORIES[e.catIdx]
				local bucket = counts[row.bucketKey]
				bucket.total = bucket.total + 1
				tallyState(bucket, cur)
				if cur == 2 then
					visibleLockedItems[#visibleLockedItems + 1] = {
						category = row.cat, tag = tag, name = e.humanName, val = e.obj, targetState = row.targetState,
					}
				end
				if watchedPurchasables and cur <= 2 and not e.isTest then
					watchedPurchasables[#watchedPurchasables + 1] = {
						obj = e.obj, tag = tag, kind = "unlock",
						category = row.cat, name = e.humanName,
						targetState = row.targetState, prev = cur, done = false,
					}
				end
			end
		end
	end

	-- 5. Achievements & visible locked item requirements via cached immutable Definition specs
	local evalCtx = {
		playthroughVals = playthroughVals,
		abilityCounters = abilityCounters,
		collections     = collections,
		songCompByTag   = songCompByTag,
	}
	local visibleUnlocks = {}
	local watchedAchs = buildWatchers and {} or nil
	for i = 1, #achCatalog do
		local a = achCatalog[i]
		counts.achievements.total = counts.achievements.total + 1
		local curState = achStates[a.tag] or 0
		if curState >= 1 then
			counts.achievements.unlocked = counts.achievements.unlocked + 1
		else
			if watchedAchs and is_valid(achObjs[a.tag]) then
				watchedAchs[#watchedAchs + 1] = {
					obj = achObjs[a.tag], tag = a.tag, kind = "achievement",
					category = "Achievement", name = a.name,
					targetState = 1, prev = curState, done = false,
				}
			end
			if a.track then
				local defEntry = M._defCache["ach:" .. a.tag]
				local reqs = defEntry and evalDefSpecs(defEntry.specs, evalCtx) or {}
				visibleUnlocks[#visibleUnlocks + 1] = {
					category = "Achievement",
					tag = a.tag,
					name = a.name,
					primary = pickPrimaryReq(reqs),
					ratio = 0,
				}
			end
		end
	end

	for i = 1, #visibleLockedItems do
		local it = visibleLockedItems[i]
		local defKey = "item:" .. it.tag .. ":" .. tostring(it.targetState)
		local defEntry = M._defCache[defKey]
		if not defEntry then
			defEntry = getCachedDefSpecs(defKey, safe_field(it.val, "Definition"), it.targetState)
		end
		if defEntry and defEntry.hasTargetDef then
			local reqs = evalDefSpecs(defEntry.specs, evalCtx)
			local prim = pickPrimaryReq(reqs)
			local ratio = (prim and prim.target > 0) and math.min(1, (prim.cur or 0) / prim.target) or -1
			visibleUnlocks[#visibleUnlocks + 1] = {
				category = it.category,
				tag = it.tag,
				name = it.name,
				primary = prim,
				ratio = ratio,
			}
		end
	end

	return {
		playthroughScopeObj  = snapCache.scopeObj,
		playthroughScopeAddr = snapCache.scopeAddr,
		abilityCounters      = abilityCounters,
		abilityObjs          = abilityObjs,
		songCompByTag        = songCompByTag,
		collections          = collections,
		songClears           = songClears,
		playthroughVals      = playthroughVals,
		valObjs              = valObjs,
		jukeboxStates        = jukeboxStates,
		visibleUnlocks       = visibleUnlocks,
		watchedAchs          = watchedAchs,
		watchedPurchasables  = watchedPurchasables,
		counts               = counts,
	}
end

local function collectLiveData(builtinSongs, builtinKeySet, requirePlaythrough, buildWatchers)
	local scopesByAddr, scopeObj, scopeAddr = scanScopes(builtinSongs, builtinKeySet)
	if requirePlaythrough and not scopeObj then
		return nil
	end
	if M._watchedScopeAddr ~= nil and scopeAddr ~= nil and scopeAddr ~= M._watchedScopeAddr then
		invalidateAllCaches()
	end

	local abilityEntries = scanAbilityCounters(scopesByAddr)
	local songCompEntries = scanPlaythroughTaggedObjects("PagodaProgressionSongCompletion", scopesByAddr)
	local collectionEntries = scanPlaythroughTaggedObjects("PagodaProgressionCollection", scopesByAddr)
	local songClearEntries, playthroughValEntries = scanProgressionValues(scopesByAddr)
	local achCatalog = getAchCatalog()

	local snapCache = {
		scopeObj              = scopeObj,
		scopeAddr             = scopeAddr,
		abilityEntries        = abilityEntries,
		songCompEntries       = songCompEntries,
		collectionEntries     = collectionEntries,
		songClearEntries      = songClearEntries,
		playthroughValEntries = playthroughValEntries,
	}

	local data = evaluateFromCache(snapCache, achCatalog, buildWatchers == true, not requirePlaythrough)
	if scopeObj and data then
		M._snapCache = snapCache
	end
	return data
end

local function mergeClearedKeys(builtinSongs, songClears, songCompByTag)
	M._knownClearedKeys = {}
	local count = 0
	for i = 1, #builtinSongs do
		local s = builtinSongs[i]
		local recScope = songClears[s.key]
		local recComp  = (s.progTag and s.progTag ~= "") and songCompByTag[s.progTag] or nil
		local recSess  = M._sessionClears[s.key]
		local clears = math.max(
			recScope and recScope.clears or 0,
			recComp  and recComp.clears  or 0,
			recSess  and recSess.clears  or 0
		)
		if (clears >= 1) or (recComp ~= nil and recComp.done == true) then
			M._knownClearedKeys[s.key] = true
			count = count + 1
		end
	end
	M._knownClearedCount = count
end

local function seedWatchersFromData(builtinSongs, data)
	mergeClearedKeys(builtinSongs, data.songClears, data.songCompByTag)

	-- 1. Seed unlock watchers (achievements + cur<=2 purchasables/challenges)
	local unlockWatchers = {}
	if data.watchedAchs then
		for i = 1, #data.watchedAchs do
			unlockWatchers[#unlockWatchers + 1] = data.watchedAchs[i]
		end
	end
	if data.watchedPurchasables then
		for i = 1, #data.watchedPurchasables do
			unlockWatchers[#unlockWatchers + 1] = data.watchedPurchasables[i]
		end
	end

	-- 2. Seed milestone watchers (active/unlocked abilities + Enemy/Boss totals)
	local milestoneWatchers = {}
	local handledAbility = {}
	local function addAbilityWatch(tag, label, milestones)
		local ac   = data.abilityCounters[tag]
		local objs = data.abilityObjs and data.abilityObjs[tag]
		if not objs then return end
		if is_valid(objs.ActivationCounter) then
			local cur = (ac and ac.ActivationCounter) or 0
			milestoneWatchers[#milestoneWatchers + 1] = {
				obj = objs.ActivationCounter, key = tag .. ":act",
				label = label, milestones = milestones,
				prev = cur, nextIdx = advanceMilestoneIdx(milestones, cur),
			}
		end
		if tag ~= "Progression.AbilityCounter.FeverRush" and is_valid(objs.PerfectActivationCounter) then
			local cur = (ac and ac.PerfectActivationCounter) or 0
			milestoneWatchers[#milestoneWatchers + 1] = {
				obj = objs.PerfectActivationCounter, key = tag .. ":perf",
				label = "Perfect " .. label, milestones = milestones,
				prev = cur, nextIdx = advanceMilestoneIdx(milestones, cur),
			}
		end
	end

	for i = 1, #CORE_MOVE_ORDER do
		local tag = "Progression.AbilityCounter." .. CORE_MOVE_ORDER[i]
		handledAbility[tag] = true
		addAbilityWatch(tag, humanizeTag(tag), ABILITY_MILESTONES)
	end
	for i = 1, #BOSS_ABILITY_DEFS do
		local def = BOSS_ABILITY_DEFS[i]
		local tag = "Progression.AbilityCounter." .. def.key
		handledAbility[tag] = true
		local ac = data.abilityCounters[tag]
		local unlocked = ((data.playthroughVals["Progression.Unlockable.Upgrades." .. def.enable] or 0) >= 1)
			or ((data.playthroughVals["Progression.PlayerUpgrades." .. def.enable] or 0) >= 3)
		if hasAbilityActivity(ac) or unlocked then
			addAbilityWatch(tag, humanizeTag(tag), ABILITY_MILESTONES)
		end
	end
	for tag, ac in pairs(data.abilityCounters) do
		if not handledAbility[tag] and hasAbilityActivity(ac) then
			addAbilityWatch(tag, humanizeTag(tag), ABILITY_MILESTONES)
		end
	end

	local function addCounterWatch(tag, label, milestones)
		local obj = data.valObjs and data.valObjs[tag]
		if not is_valid(obj) then return end
		local okC, cur = pcall(call_get_current_state, obj)
		if not okC or type(cur) ~= "number" then return end
		milestoneWatchers[#milestoneWatchers + 1] = {
			obj = obj, key = tag, label = label, milestones = milestones,
			prev = cur, nextIdx = advanceMilestoneIdx(milestones, cur),
		}
	end
	addCounterWatch("Progression.Counter.DefeatedEnemy.AnyBoss",  "Bosses Defeated",  BOSS_MILESTONES)
	addCounterWatch("Progression.Counter.DefeatedEnemy.AnyEnemy", "Enemies Defeated", ENEMY_MILESTONES)

	-- 3. Seed progress-threshold watchers ONLY on visible locked items with a backing Counter UObject
	local progressWatchers = {}
	for i = 1, #data.visibleUnlocks do
		local u = data.visibleUnlocks[i]
		local prim = u.primary
		if prim and (prim.target or 0) > 1 and not prim.unit and prim.tag then
			local obj = nil
			if startsWith(prim.tag, "Progression.AbilityCounter.") then
				local objs = data.abilityObjs and data.abilityObjs[prim.tag]
				if objs then
					local k = (prim.normInner and prim.normInner ~= "" and objs[prim.normInner])
						and prim.normInner or "ActivationCounter"
					obj = objs[k]
				end
			else
				obj = data.valObjs and data.valObjs[prim.tag]
			end
			if is_valid(obj) then
				local okC, cur = pcall(call_get_current_state, obj)
				if okC and type(cur) == "number" and cur < prim.target then
					progressWatchers[#progressWatchers + 1] = {
						obj = obj, key = u.tag, name = u.name, reqLabel = prim.label,
						target = prim.target, prev = cur,
						lastPctTier = highestProgressTier(cur, prim.target),
						done = false,
					}
				end
			end
		end
	end

	M._watchedScopeObj   = data.playthroughScopeObj
	M._watchedScopeAddr  = data.playthroughScopeAddr
	M._unlockWatchers    = unlockWatchers
	M._progressWatchers  = progressWatchers
	M._milestoneWatchers = milestoneWatchers
	M._watchersReady     = true

	log.info(string.format("[progression] watchers ready (unlocks=%d, progress=%d, milestones=%d, cleared=%d/%d)",
		#unlockWatchers, #progressWatchers, #milestoneWatchers, M._knownClearedCount, #builtinSongs))
end

-- Advance one staggered PRE_GAME discovery step (at most 1 FindAllOf per tick).
-- Returns true when complete, false while in progress, or nil if Playthrough scope is not loaded yet.
function M.StepDiscovery()
	if not M.NeedsRefresh() then
		M._discovery = nil
		return true
	end

	local d = M._discovery
	if not d then
		d = { step = M.HasBuiltinSongs() and "scopes" or "songs" }
		M._discovery = d
	end

	if d.step == "songs" then
		local list = getBuiltinSongs()
		if #list == 0 then
			M._discovery = nil
			return nil
		end
		d.step = "scopes"
		return false
	elseif d.step == "scopes" then
		local builtinSongs = M._builtinSongs or {}
		local builtinKeySet = M._builtinKeySet
		if not next(builtinKeySet) then
			for i = 1, #builtinSongs do builtinKeySet[builtinSongs[i].key] = true end
		end
		local scopesByAddr, scopeObj, scopeAddr = scanScopes(builtinSongs, builtinKeySet)
		if not scopeObj then
			M._discovery = nil
			return nil
		end
		if M._watchedScopeAddr ~= nil and scopeAddr ~= M._watchedScopeAddr then
			invalidateAllCaches()
			d = { step = "abilities" }
			M._discovery = d
		else
			d.step = "abilities"
		end
		d.scopesByAddr = scopesByAddr
		d.scopeObj = scopeObj
		d.scopeAddr = scopeAddr
		return false
	elseif d.step == "abilities" then
		d.abilityEntries = scanAbilityCounters(d.scopesByAddr)
		d.step = "songcomps"
		return false
	elseif d.step == "songcomps" then
		d.songCompEntries = scanPlaythroughTaggedObjects("PagodaProgressionSongCompletion", d.scopesByAddr)
		d.step = "collections"
		return false
	elseif d.step == "collections" then
		d.collectionEntries = scanPlaythroughTaggedObjects("PagodaProgressionCollection", d.scopesByAddr)
		d.step = "values"
		return false
	elseif d.step == "values" then
		d.songClearEntries, d.playthroughValEntries = scanProgressionValues(d.scopesByAddr)
		d.step = "achievements"
		return false
	elseif d.step == "achievements" then
		if M._achCatalog then
			d.achCatalog = M._achCatalog
			d.step = "finalize"
		else
			d.achCatalog = getAchCatalog()
			d.step = "finalize"
			return false
		end
	end

	if d.step == "finalize" then
		local snapCache = {
			scopeObj              = d.scopeObj,
			scopeAddr             = d.scopeAddr,
			abilityEntries        = d.abilityEntries,
			songCompEntries       = d.songCompEntries,
			collectionEntries     = d.collectionEntries,
			songClearEntries      = d.songClearEntries,
			playthroughValEntries = d.playthroughValEntries,
		}
		M._discovery = nil
		local data = evaluateFromCache(snapCache, d.achCatalog, true, false)
		if not data then
			clearScopeCaches()
			return nil
		end
		M._snapCache = snapCache
		seedWatchersFromData(M._builtinSongs or {}, data)
		return true
	end

	return false
end

function M.EnsureWatchers()
	if not M.NeedsRefresh() then
		return true
	end
	M._discovery = nil
	if M._watchedScopeObj ~= nil then
		checkWatchedScopeValid()
	end

	local builtinSongs = getBuiltinSongs()
	local data = collectLiveData(builtinSongs, M._builtinKeySet, true, true)
	if not data then
		return false
	end

	seedWatchersFromData(builtinSongs, data)
	return true
end

function M.PollToasts(forceAll)
	if not M._watchersReady then return nil end
	if not checkWatchedScopeValid() then
		return nil
	end

	M._pollCount = M._pollCount + 1
	local toasts = nil
	local function pushToast(dedupKey, kind, title, body)
		if M._toasted[dedupKey] then return end
		M._toasted[dedupKey] = true
		if not toasts then toasts = {} end
		toasts[#toasts + 1] = { kind = kind, title = title, body = body }
	end

	-- 1. Visible unlock % thresholds (25/50/75/90%)
	for i = 1, #M._progressWatchers do
		local w = M._progressWatchers[i]
		if not w.done and is_valid(w.obj) then
			local ok, cur = pcall(call_get_current_state, w.obj)
			if ok and type(cur) == "number" then
				if cur >= w.target then
					w.done = true
				elseif cur > w.prev then
					local hitTier = highestProgressTier(cur, w.target)
					if hitTier > w.lastPctTier then
						w.lastPctTier = hitTier
						pushToast(
							"prog:" .. w.key .. ":" .. tostring(hitTier),
							"progress",
							"UNLOCK PROGRESS",
							string.format("%s: %s / %s (%d%%)",
								w.name, hud_utils.Commafy(cur), hud_utils.Commafy(w.target), hitTier)
						)
					end
				end
				w.prev = cur
			end
		end
	end

	-- 2. Ability & defeat round milestones
	for i = 1, #M._milestoneWatchers do
		local w = M._milestoneWatchers[i]
		if w.nextIdx <= #w.milestones and is_valid(w.obj) then
			local ok, cur = pcall(call_get_current_state, w.obj)
			if ok and type(cur) == "number" then
				local reached = nil
				while w.nextIdx <= #w.milestones and cur >= w.milestones[w.nextIdx] do
					reached = w.milestones[w.nextIdx]
					w.nextIdx = w.nextIdx + 1
				end
				if reached and cur > w.prev then
					pushToast(
						"ms:" .. w.key .. ":" .. tostring(reached),
						"milestone",
						"MILESTONE REACHED",
						string.format("%s: %s", w.label, hud_utils.Commafy(reached))
					)
				end
				w.prev = cur
			end
		end
	end

	-- 3. New unlocks & achievements (0.5 Hz, or immediately at song results)
	if forceAll or (M._pollCount % 2) == 0 then
		for i = 1, #M._unlockWatchers do
			local w = M._unlockWatchers[i]
			if not w.done and is_valid(w.obj) then
				local ok, cur = pcall(call_get_current_state, w.obj)
				if ok and type(cur) == "number" then
					if cur >= w.targetState then
						w.done = true
						if w.prev < w.targetState and (w.kind ~= "unlock" or cur == 3 or w.prev <= 2) then
							if w.kind == "achievement" then
								pushToast("ach:" .. w.tag, "achievement", "ACHIEVEMENT UNLOCKED!", w.name)
							else
								pushToast("unlock:" .. w.tag, "unlock", "UNLOCKED!",
									string.format("[%s] %s", w.category, w.name))
							end
						end
					end
					w.prev = cur
				end
			end
		end
	end

	return toasts
end

function M.Snapshot()
	local t0 = perf.Begin()

	local builtinSongs = getBuiltinSongs()
	local builtinKeySet = M._builtinKeySet
	if not next(builtinKeySet) then
		for i = 1, #builtinSongs do builtinKeySet[builtinSongs[i].key] = true end
	end

	if M._watchedScopeObj ~= nil then
		checkWatchedScopeValid()
	end

	local data = nil
	if M._snapCache then
		local achCatalog = getAchCatalog()
		data = evaluateFromCache(M._snapCache, achCatalog, false, false)
		if not data then
			clearScopeCaches()
		end
	end
	if not data then
		M._discovery = nil
		data = collectLiveData(builtinSongs, builtinKeySet, false, false)
	end
	local visibleUnlocks = data.visibleUnlocks

	for i = 1, #visibleUnlocks do
		local u = visibleUnlocks[i]
		if u.primary and u.primary.target > 0 then
			u.ratio = math.min(1, (u.primary.cur or 0) / u.primary.target)
		else
			u.ratio = -1
		end
	end
	table.sort(visibleUnlocks, function(a, b)
		local aHas = (a.primary ~= nil and a.primary.target > 1)
		local bHas = (b.primary ~= nil and b.primary.target > 1)
		if aHas ~= bHas then return aHas end
		if a.ratio ~= b.ratio then return a.ratio > b.ratio end
		return a.name:lower() < b.name:lower()
	end)

	-- Merge Built-In Song completion across InfiniteDiscoSong scopes + SongCompletion + live session clears
	local songRows = {}
	local songsCleared = 0
	for i = 1, #builtinSongs do
		local s = builtinSongs[i]
		local recScope = data.songClears[s.key]
		local recComp  = (s.progTag and s.progTag ~= "") and data.songCompByTag[s.progTag] or nil
		local recSess  = M._sessionClears[s.key]

		local clears = math.max(
			recScope and recScope.clears or 0,
			recComp  and recComp.clears  or 0,
			recSess  and recSess.clears  or 0
		)
		local stars = math.max(
			recScope and recScope.stars or 0,
			recComp  and recComp.stars  or 0,
			recSess  and recSess.stars  or 0
		)
		local isDone = (clears >= 1) or (recComp ~= nil and recComp.done == true)
		if isDone and clears == 0 then clears = 1 end
		if isDone then
			songsCleared = songsCleared + 1
			M._knownClearedKeys[s.key] = true
		end

		local hidden = (not isDone) and (s.jukeboxTag ~= "" and data.jukeboxStates[s.jukeboxTag] == 0)
		songRows[#songRows + 1] = {
			key     = s.key,
			name    = hidden and "??? (Hidden Track)" or s.name,
			cleared = isDone,
			clears  = clears,
			stars   = stars,
			hidden  = hidden,
		}
	end
	M._knownClearedCount = songsCleared

	table.sort(songRows, function(a, b)
		if a.cleared ~= b.cleared then return not a.cleared end
		if a.hidden  ~= b.hidden  then return not a.hidden  end
		return a.name:lower() < b.name:lower()
	end)

	local counts = data.counts
	local visibleLockedTotal = counts.cosmetics.locked + counts.memorabilia.locked
		+ counts.upgrades.locked + counts.challenges.locked
	local buyableTotal = counts.cosmetics.buyable + counts.memorabilia.buyable
		+ counts.upgrades.buyable

	local careerSummary = buildCareerSummary(data.playthroughVals)
	perf.End("progression_snapshot", t0)
	return {
		songs              = songRows,
		songsCleared       = songsCleared,
		songsTotal         = #songRows,
		counts             = counts,
		visibleLockedTotal = visibleLockedTotal,
		buyableTotal       = buyableTotal,
		visibleUnlocks     = visibleUnlocks,
		careerSummary      = careerSummary,
		careerCounters     = careerSummary,
		coreMoves          = buildCoreMoves(data.abilityCounters),
		bossAbilities      = buildBossAbilities(data.playthroughVals, data.abilityCounters),
		defeatCounters     = buildDefeatCounters(data.playthroughVals),
	}
end

return M
