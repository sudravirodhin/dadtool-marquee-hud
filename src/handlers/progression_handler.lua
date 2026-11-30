--[[ progression_handler.lua — read-only, spoiler-free snapshot of Dead as Disco's
  built-in song completions, visible unlock progress, and career counters.
  Zero gameplay tick cost: scans live UObjects only on demand when F4 opens. --]]
local M = {}

local game_handles = require("utils.game_handles")
local hud_utils = require("utils.hud_utils")
local resolver = require("lyrics.lyrics_resolver")
local perf = require("utils.perf")
local log = require("utils.log")

local is_valid = game_handles.IsValidObj
local is_indexable = game_handles.IsIndexable

M._builtinSongs     = nil    -- populated once at boot by lyrics_handler.DumpCatalogManifest()
M._builtinKeySet    = {}     -- [key] = true for playable built-in tracks
M._sessionClears    = {}     -- [songKey] = { clears = N, stars = S } captured on OnResults
M._achAssets        = nil    -- cached valid PagodaAchievementDataAsset UObjects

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

local function get_addr(obj)
	if not is_valid(obj) then return nil end
	local ok, addr = pcall(call_get_addr, obj)
	return ok and addr or nil
end

local function unwrap(elem)
	if elem ~= nil and is_indexable(elem) then
		local okG, fn = pcall(function() return elem.get end)
		if okG and type(fn) == "function" then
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
	local ok, tn = pcall(function() return tagStruct.TagName end)
	if not ok or tn == nil then return "" end
	return safeName(tn)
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
	local out = {}
	if container == nil or not is_indexable(container) then return out end
	local okArr, arr = pcall(function() return container.GameplayTags end)
	if not okArr or not arr or not is_indexable(arr) then return out end
	pcall(function()
		arr:ForEach(function(_, elem)
			local tagStruct = unwrap(elem)
			local tn = safeTagName(tagStruct)
			if tn ~= "" then
				out[#out + 1] = tn
			end
		end)
	end)
	return out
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

	local list = {}
	local arr = nil
	pcall(function() arr = sub.SongAssets end)
	if not arr or not is_indexable(arr) then
		pcall(function() arr = sub:GetAllSongs() end)
	end
	if not arr or not is_indexable(arr) then return {} end

	pcall(function()
		arr:ForEach(function(_, elem)
			local song = unwrap(elem)
			if not is_valid(song) then return end
			local okF, full = pcall(call_get_fullname, song)
			if not okF or type(full) ~= "string" or full:find("Default__", 1, true) then return end

			local imported = false
			pcall(function() imported = (song.bImportedSong == true) end)
			local uid = nil
			pcall(function() uid = song:GetImportedSongUniqueID() end)
			if imported or (uid ~= nil and uid ~= 0 and uid ~= "0" and uid ~= "") then return end

			local name = ""
			pcall(function() name = song.SongName:ToString() end)
			if resolver.IsPlaceholderSong({ SongName = name, AssetPath = full }) then return end

			local uiVis = 1
			pcall(function() uiVis = song.UIVisibility end)
			if uiVis == 2 then return end   -- EPagodaSongUIVisibility::Hide

			local key = full:match("([^.]+)$") or full
			local jbTag, progTag = "", ""
			pcall(function() jbTag = safeTagName(song.JukeBoxSongTag) end)
			pcall(function() progTag = safeTagName(song.ProgressionTag) end)

			list[#list + 1] = {
				key = key,
				name = (name ~= "" and name) or key,
				jukeboxTag = jbTag,
				progTag = progTag,
			}
		end)
	end)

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

local function walkCondition(cond, ctx, out, depth)
	if depth > 8 or not is_valid(cond) then return end
	local cls = safeClassName(cond)
	if cls == "" then return end

	if cls == "PagodaProgressionCondition_Value" then
		local tags = {}
		pcall(function() tags = collectTagContainer(cond.TagsToInclude) end)
		if #tags == 0 then return end

		local res = nil
		pcall(function() res = cond.Resolver end)
		if not is_valid(res) then return end

		local innerName = ""
		local resCls = safeClassName(res)
		for _ = 1, 4 do
			if resCls ~= "PagodaProgressionCompositeStateResolver" then break end
			pcall(function()
				local nm = safeName(res.InnerVariableName)
				if nm ~= "" then innerName = nm end
				res = res.InnerVariableResolver
			end)
			if not is_valid(res) then return end
			resCls = safeClassName(res)
		end

		if resCls == "PagodaProgressionCounterStateResolver" then
			local asTs = false
			pcall(function() asTs = (res.bAsTimespan == true) end)
			if asTs then
				local ticks = 0
				pcall(function() ticks = tonumber(res.Timespan.Ticks) or 0 end)
				if ticks > 0 then
					local tag = tags[1]
					local curMs = ctx.playthroughVals[tag] or 0
					if ticks >= 600000000 then
						local targetM = math.max(1, math.floor(ticks / 600000000))
						local curM = math.floor(curMs / 60000)
						out[#out + 1] = {
							label = humanizeTag(tag),
							cur = curM, target = targetM, unit = "m",
							met = (curM >= targetM),
						}
					else
						local targetS = math.max(1, math.floor(ticks / 10000000))
						local curS = math.floor(curMs / 1000)
						out[#out + 1] = {
							label = humanizeTag(tag),
							cur = curS, target = targetS, unit = "s",
							met = (curS >= targetS),
						}
					end
				end
			else
				local target = 0
				pcall(function() target = tonumber(res.Counter) or 0 end)
				if target > 0 then
					local tag = tags[1]
					local normInner = innerName:gsub("%s+", "")
					local cur = 0
					if startsWith(tag, "Progression.AbilityCounter.") then
						local ac = ctx.abilityCounters[tag]
						local k = (normInner ~= "" and ac and ac[normInner] ~= nil) and normInner or "ActivationCounter"
						cur = (ac and ac[k]) or 0
					else
						cur = ctx.playthroughVals[tag] or 0
					end
					out[#out + 1] = {
						label = formatInnerName(normInner, humanizeTag(tag)),
						cur = cur, target = target,
						met = (cur >= target),
						tag = tag,
						normInner = normInner,
					}
				end
			end
		elseif resCls == "PagodaProgressionCollectionNumReachedResolver" then
			local target = 0
			pcall(function() target = tonumber(res.NumReached) or 0 end)
			if target > 0 then
				local tag = tags[1]
				local col = ctx.collections[tag]
				local cur = (col and col.reached) or 0
				out[#out + 1] = {
					label = humanizeTag(tag),
					cur = cur, target = target,
					met = (cur >= target),
				}
			end
		elseif resCls == "PagodaProgressionCollectionPercentageResolver" then
			local pct = 0
			pcall(function() pct = tonumber(res.Percentage) or 0 end)
			if pct > 0 then
				local frac = (pct > 1.001) and (pct / 100.0) or pct
				local tag = tags[1]
				local col = ctx.collections[tag]
				if col and col.total > 0 then
					local target = math.max(1, math.ceil(col.total * frac))
					out[#out + 1] = {
						label = humanizeTag(tag),
						cur = col.reached, target = target,
						met = (col.reached >= target),
					}
				else
					local target = math.floor(frac * 100 + 0.5)
					out[#out + 1] = {
						label = humanizeTag(tag),
						cur = 0, target = target, unit = "%",
						met = false,
					}
				end
			end
		elseif #tags > 1 then
			local metCount = 0
			for i = 1, #tags do
				if isTagSetEntryComplete(tags[i], ctx) then
					metCount = metCount + 1
				end
			end
			out[#out + 1] = {
				label = humanizeTag(tags[1]) .. " set",
				cur = metCount, target = #tags,
				met = (metCount >= #tags),
			}
		elseif #tags == 1 then
			local tag = tags[1]
			if not tag:find("%.Dialogue%.") then
				local met = isTagSetEntryComplete(tag, ctx)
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
					out[#out + 1] = {
						label = lbl,
						cur = met and 1 or 0, target = 1,
						met = met,
						isHint = true,
					}
				end
			end
		end
		return
	end

	-- Composite node (_AND, _OR, PagodaProgressionCondition_Composite): recurse into InnerConditions
	local inner = nil
	pcall(function() inner = cond.InnerConditions end)
	if inner and is_indexable(inner) then
		pcall(function()
			inner:ForEach(function(_, elem)
				local child = unwrap(elem)
				if is_valid(child) then
					walkCondition(child, ctx, out, depth + 1)
				end
			end)
		end)
	end
end

local function extractDefRequirements(defObj, wantedState, ctx)
	local reqs = {}
	local hasTargetDef = false
	if not is_valid(defObj) then return reqs, false end
	local defs = nil
	pcall(function() defs = defObj.StateDefs end)
	if not defs or not is_indexable(defs) then return reqs, false end

	pcall(function()
		defs:ForEach(function(_, elem)
			local sd = unwrap(elem)
			if not is_valid(sd) then return end
			local st = nil
			pcall(function() st = sd.State end)
			if type(st) ~= "number" then
				pcall(function() st = sd:GetTargetState() end)
			end
			if st ~= wantedState then return end
			hasTargetDef = true
			local cond = nil
			pcall(function() cond = sd.AutoSetTrigger.Condition end)
			if is_valid(cond) then
				walkCondition(cond, ctx, reqs, 0)
			end
		end)
	end)
	return reqs, hasTargetDef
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

local function getAchAssets()
	if M._achAssets and #M._achAssets > 0 and is_valid(M._achAssets[1]) then
		return M._achAssets
	end
	perf.Count("findAllOf", 1)
	local raw = FindAllOf("PagodaAchievementDataAsset")
	if not raw then return {} end
	local out = {}
	for i = 1, #raw do
		local a = raw[i]
		if is_valid(a) then
			local okF, full = pcall(call_get_fullname, a)
			if okF and type(full) == "string" and not full:find("Default__", 1, true) then
				out[#out + 1] = a
			end
		end
	end
	if #out > 0 then M._achAssets = out end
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

local function collectLiveData(builtinSongs, builtinKeySet, requirePlaythrough)
	-- 1. Scopes: resolve ScopeTag + ContextId + SongKey by scope pointer address
	local scopesByAddr = {}
	local playthroughScopeObj, playthroughScopeAddr = nil, nil
	perf.Count("findAllOf", 1)
	local scopes = FindAllOf("PagodaProgressionScope")
	if scopes then
		for i = 1, #scopes do
			local sc = scopes[i]
			local addr = get_addr(sc)
			if addr then
				local sTag, ctx = "", ""
				pcall(function() sTag = safeTagName(sc.ScopeTag) end)
				pcall(function() ctx = safeName(sc.ContextId) end)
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

	if requirePlaythrough and not playthroughScopeObj then
		return nil
	end

	-- Helper to look up owning scope info of a variable without allocating in outer scope
	local function scopeOfVar(v)
		local okS, sc = pcall(call_get_scope, v)
		if not okS then return nil end
		local addr = get_addr(sc)
		return addr and scopesByAddr[addr] or nil
	end

	-- 2. Ability counters in Playthrough scope (values + backing Counter UObject refs)
	local abilityCounters = {}
	local abilityObjs = {}
	perf.Count("findAllOf", 1)
	local acs = FindAllOf("PagodaProgressionAbilityCounter")
	if acs then
		for i = 1, #acs do
			local ac = acs[i]
			if is_valid(ac) then
				local scInfo = scopeOfVar(ac)
				if scInfo and scInfo.tag == PLAYTHROUGH_SCOPE_TAG then
					local tag = ""
					pcall(function() tag = safeTagName(ac.Tag) end)
					if tag ~= "" then
						local entry, objs = {}, {}
						pcall(function()
							if is_valid(ac.ActivationCounter) then
								entry.ActivationCounter = tonumber(ac.ActivationCounter.CurrentState) or 0
								objs.ActivationCounter = ac.ActivationCounter
							end
						end)
						pcall(function()
							if is_valid(ac.PerfectActivationCounter) then
								entry.PerfectActivationCounter = tonumber(ac.PerfectActivationCounter.CurrentState) or 0
								objs.PerfectActivationCounter = ac.PerfectActivationCounter
							end
						end)
						pcall(function()
							if is_valid(ac.FailedCounter) then
								entry.FailedCounter = tonumber(ac.FailedCounter.CurrentState) or 0
								objs.FailedCounter = ac.FailedCounter
							end
						end)
						abilityCounters[tag] = entry
						abilityObjs[tag] = objs
					end
				end
			end
		end
	end

	-- 3. Song completions in Playthrough scope
	local songCompByTag = {}
	perf.Count("findAllOf", 1)
	local scs = FindAllOf("PagodaProgressionSongCompletion")
	if scs then
		for i = 1, #scs do
			local sObj = scs[i]
			if is_valid(sObj) then
				local scInfo = scopeOfVar(sObj)
				if scInfo and scInfo.tag == PLAYTHROUGH_SCOPE_TAG then
					local tag = ""
					pcall(function() tag = safeTagName(sObj.Tag) end)
					if tag ~= "" then
						local okD, done = pcall(call_song_done, sObj)
						local okC, cnt = pcall(call_song_count, sObj)
						local okSt, stars = pcall(call_song_stars, sObj)
						songCompByTag[tag] = {
							done   = (okD and done == true),
							clears = (okC and tonumber(cnt)) or 0,
							stars  = (okSt and tonumber(stars)) or 0,
						}
					end
				end
			end
		end
	end

	-- 4. Collections in Playthrough scope
	local collections = {}
	perf.Count("findAllOf", 1)
	local cols = FindAllOf("PagodaProgressionCollection")
	if cols then
		for i = 1, #cols do
			local cObj = cols[i]
			if is_valid(cObj) then
				local scInfo = scopeOfVar(cObj)
				if scInfo and scInfo.tag == PLAYTHROUGH_SCOPE_TAG then
					local tag = ""
					pcall(function() tag = safeTagName(cObj.Tag) end)
					if tag ~= "" then
						local okR, r = pcall(call_col_reached, cObj)
						local okT, t = pcall(call_col_total, cObj)
						collections[tag] = {
							reached = (okR and tonumber(r)) or 0,
							total   = (okT and tonumber(t)) or 0,
						}
					end
				end
			end
		end
	end

	-- 5. All scalar progression values (per-song Infinite Disco + Playthrough states/counters)
	local songClears = {}
	local playthroughVals = {}
	local valObjs = {}
	local jukeboxStates = {}
	local achStates = {}
	local achObjs = {}
	local visibleLockedItems = {}
	local watchedPurchasables = {}
	local counts = {
		achievements = { unlocked = 0, total = 0 },
		cosmetics    = { locked = 0, buyable = 0, owned = 0, total = 0 },
		memorabilia  = { locked = 0, buyable = 0, owned = 0, total = 0 },
		upgrades     = { locked = 0, buyable = 0, owned = 0, total = 0 },
		challenges   = { locked = 0, buyable = 0, owned = 0, total = 0 },
	}
	local STATE_CATEGORIES = {
		{ pfx = "Progression.PlayerCosmetics.", cls = "PagodaProgressionCosmeticItem",       cat = "Cosmetic",    bucket = counts.cosmetics,   targetState = 3 },
		{ pfx = "Progression.Memorabilia.",     cls = "PagodaProgressionMemorabilia",        cat = "Memorabilia", bucket = counts.memorabilia, targetState = 3 },
		{ pfx = "Progression.PlayerUpgrades.",  cls = "PagodaProgressionPlayerUpgradeItem", cat = "Upgrade",     bucket = counts.upgrades,    targetState = 3 },
		{ pfx = "Progression.Challenge.",       cls = "PagodaProgressionChallenge",           cat = "Challenge",   bucket = counts.challenges,  targetState = 3 },
	}

	perf.Count("findAllOf", 1)
	local vals = FindAllOf("PagodaProgressionValue")
	if vals then
		for i = 1, #vals do
			local v = vals[i]
			if is_valid(v) then
				local scInfo = scopeOfVar(v)
				if scInfo then
					local tag, cur = "", nil
					pcall(function() tag = safeTagName(v.Tag) end)
					pcall(function() cur = v.CurrentState end)
					if tag ~= "" and type(cur) == "number" then
						if scInfo.tag == INF_DISCO_SCOPE_TAG and scInfo.songKey then
							local rec = songClears[scInfo.songKey]
							if not rec then
								rec = { clears = 0, stars = 0 }
								songClears[scInfo.songKey] = rec
							end
							if tag == "Progression.Counter.Song.SuccessCount" and cur > rec.clears then
								rec.clears = cur
							elseif tag == "Progression.Counter.Song.HighestStarRating" and cur > rec.stars then
								rec.stars = cur
							end
						elseif scInfo.tag == PLAYTHROUGH_SCOPE_TAG then
							if not startsWith(tag, "Progression.AbilityCounter.") then
								-- Enforce exact UClass for state-bearing prefixes so inner composite
								-- counters sharing the same tag (e.g. Challenge stats) never collide.
								local matchedCat = nil
								local isStatePrefix = false
								if startsWith(tag, "Progression.JukeBoxSong.") then
									isStatePrefix = true
									if safeClassName(v) == "PagodaProgressionJukeBoxSong" then
										playthroughVals[tag] = cur
										valObjs[tag] = v
										jukeboxStates[tag] = cur
									end
								elseif startsWith(tag, "Progression.Unlockable.Achievement.") then
									isStatePrefix = true
									if safeClassName(v) == "PagodaProgressionUnlockable" then
										playthroughVals[tag] = cur
										valObjs[tag] = v
										achStates[tag] = cur
										achObjs[tag] = v
									end
								else
									for ci = 1, #STATE_CATEGORIES do
										local row = STATE_CATEGORIES[ci]
										if startsWith(tag, row.pfx) then
											isStatePrefix = true
											if safeClassName(v) == row.cls then
												matchedCat = row
											end
											break
										end
									end
									if matchedCat then
										playthroughVals[tag] = cur
										valObjs[tag] = v
										matchedCat.bucket.total = matchedCat.bucket.total + 1
										tallyState(matchedCat.bucket, cur)
										if cur == 2 then
											visibleLockedItems[#visibleLockedItems + 1] = {
												category = matchedCat.cat, tag = tag, val = v, targetState = matchedCat.targetState,
											}
										end
										if cur <= 2 and not tag:lower():find("%.test") then
											watchedPurchasables[#watchedPurchasables + 1] = {
												obj = v, tag = tag, kind = "unlock",
												category = matchedCat.cat, name = humanizeTag(tag),
												targetState = matchedCat.targetState, prev = cur, done = false,
											}
										end
									elseif not isStatePrefix then
										playthroughVals[tag] = cur
										valObjs[tag] = v
									end
								end
							end
						end
					end
				end
			end
		end
	end

	-- 6. Achievements (count all; reveal ONLY locked ones with bTrackProgress == true)
	local evalCtx = {
		playthroughVals = playthroughVals,
		abilityCounters = abilityCounters,
		collections     = collections,
		songCompByTag   = songCompByTag,
	}
	local visibleUnlocks = {}
	local watchedAchs = {}
	local achAssets = getAchAssets()
	for i = 1, #achAssets do
		local a = achAssets[i]
		local tag, track = "", false
		pcall(function() tag = safeTagName(a.VariableTag) end)
		pcall(function() track = (a.bTrackProgress == true) end)
		if tag ~= "" then
			counts.achievements.total = counts.achievements.total + 1
			local curState = achStates[tag] or 0
			local unlocked = (curState >= 1)
			if unlocked then
				counts.achievements.unlocked = counts.achievements.unlocked + 1
			else
				if is_valid(achObjs[tag]) then
					watchedAchs[#watchedAchs + 1] = {
						obj = achObjs[tag], tag = tag, kind = "achievement",
						category = "Achievement", name = humanizeTag(tag),
						targetState = 1, prev = curState, done = false,
					}
				end
				if track then
					local defObj = nil
					pcall(function() defObj = a.Definition end)
					local reqs = extractDefRequirements(defObj, 1, evalCtx)
					visibleUnlocks[#visibleUnlocks + 1] = {
						category = "Achievement",
						tag = tag,
						name = humanizeTag(tag),
						primary = pickPrimaryReq(reqs),
						ratio = 0,
					}
				end
			end
		end
	end

	-- Evaluate visible Locked (state == 2) purchasables/challenges (skip items with no StateDef trigger)
	for i = 1, #visibleLockedItems do
		local it = visibleLockedItems[i]
		local defObj = nil
		pcall(function() defObj = it.val.Definition end)
		local reqs, hasTargetDef = extractDefRequirements(defObj, it.targetState, evalCtx)
		if hasTargetDef then
			local prim = pickPrimaryReq(reqs)
			local ratio = (prim and prim.target > 0) and math.min(1, (prim.cur or 0) / prim.target) or -1
			visibleUnlocks[#visibleUnlocks + 1] = {
				category = it.category,
				tag = it.tag,
				name = humanizeTag(it.tag),
				primary = prim,
				ratio = ratio,
			}
		end
	end

	return {
		playthroughScopeObj  = playthroughScopeObj,
		playthroughScopeAddr = playthroughScopeAddr,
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

function M.EnsureWatchers()
	if M._watchersReady and is_valid(M._watchedScopeObj) and get_addr(M._watchedScopeObj) == M._watchedScopeAddr then
		return true
	end
	resetWatchers()

	local builtinSongs = getBuiltinSongs()
	local data = collectLiveData(builtinSongs, M._builtinKeySet, true)
	if not data then
		return false
	end

	mergeClearedKeys(builtinSongs, data.songClears, data.songCompByTag)

	-- 1. Seed unlock watchers (achievements + cur<=2 purchasables/challenges)
	local unlockWatchers = {}
	for i = 1, #data.watchedAchs do
		unlockWatchers[#unlockWatchers + 1] = data.watchedAchs[i]
	end
	for i = 1, #data.watchedPurchasables do
		unlockWatchers[#unlockWatchers + 1] = data.watchedPurchasables[i]
	end

	-- 2. Seed milestone watchers (active/unlocked abilities + Enemy/Boss totals)
	local milestoneWatchers = {}
	local handledAbility = {}
	local function addAbilityWatch(tag, label, milestones)
		local ac   = data.abilityCounters[tag]
		local objs = data.abilityObjs[tag]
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
		local obj = data.valObjs[tag]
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
				local objs = data.abilityObjs[prim.tag]
				if objs then
					local k = (prim.normInner and prim.normInner ~= "" and objs[prim.normInner])
						and prim.normInner or "ActivationCounter"
					obj = objs[k]
				end
			else
				obj = data.valObjs[prim.tag]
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
	return true
end

function M.PollToasts(forceAll)
	if not M._watchersReady then return nil end
	if not is_valid(M._watchedScopeObj) or get_addr(M._watchedScopeObj) ~= M._watchedScopeAddr then
		resetWatchers()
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

	local data = collectLiveData(builtinSongs, builtinKeySet, false)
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
