print("[Marquee] ~>> BOOT: main.lua initiated\n")

local log = require("utils.log")
local cfg = require("config")
local perf = require("utils.perf")
local game_handles = require("utils.game_handles")
local history_handler = require("handlers.history_handler")
local hud_handler = require("handlers.hud_handler")
local combat_stats = require("combat.combat_stats")
local hud_utils = require("utils.hud_utils")
-- lyrics is additive: never let a lyrics bug break the tracker
local lyrics_handler = nil
do
	local ok, mod = pcall(require, "lyrics.lyrics_handler")
	if ok then lyrics_handler = mod else print("[Marquee] [lyrics] load failed: " .. tostring(mod)) end
end
-- career stats (F6), progress & unlocks (F4) & leveling — preloaded at boot to avoid hitch
local stats_hud = nil
do local ok, m = pcall(require, "imgui.stats_hud"); if ok then stats_hud = m end end
local progress_hud = nil
do local ok, m = pcall(require, "imgui.progress_hud"); if ok then progress_hud = m end end
local toast_hud = nil
do local ok, m = pcall(require, "imgui.toast_hud"); if ok then toast_hud = m end end
local progression_handler = nil
do local ok, m = pcall(require, "handlers.progression_handler"); if ok then progression_handler = m end end
local leveling = nil
do local ok, m = pcall(require, "leveling.leveling"); if ok then leveling = m end end

print(string.format("[Marquee] ~>> BOOT: Marquee v%s on UE4SS %s -- all modules loaded (perf=%s)\n",
	cfg.MARQUEE_VERSION or "?", cfg.UE4SS_VERSION or "?", tostring(perf.Enabled)))

local pcall, string_format = pcall, string.format

--[[ ============ SESSION STATE ============
  Dead as Disco grades on Score + Combo + Sync Meter + Multiplier — NOT hit-accuracy.
  We POLL those signals from the game each HUD tick (see combat.combat_stats); nothing
  hooks the per-move ability dispatch — the game already tallies these, so we read them. The global keeps
  its historical name so existing references don't break; its contents are the new model. --]]
_G.__SessionAggAccuracy = _G.__SessionAggAccuracy or {
	-- live combat signals (filled by combat_stats.Poll/Accumulate)
	TotalScore = 0,
	Combo = 0,
	MaxCombo = 0,
	Multiplier = 1,
	-- sync ("rhythm perfection") accumulators
	SyncSamples = 0, SyncSum = 0, SyncPeak = 0,
	-- end-of-song snapshot
	MoveScores = nil, FinalAvgSync = nil, FinalPeakSync = nil, StarsAtEnd = nil,
	-- song identity / lyrics inputs
	SongName = "Unknown", AssetPath = "", SongUniqueID = "",
	CachedPB = nil,
	-- hud
	IsTrackerVisible = true,
	-- hook-registration flags (lifecycle + results only)
	__setup_hooks = false,
	__hb_hooks = false,
	__reg_hooks = { Lifecycle = false, Scores = false },
	__xpAwarded = false,
	__capturedFinal = false,
	__resultsHandled = false,
}

local is_valid = game_handles.IsValidObj
local is_indexable = game_handles.IsIndexable

local function call_get_addr(o) return o:GetAddress() end
local function call_get_current_song(sub) return sub:GetCurrentSong() end
local function call_get_timeline_pos(sub) return sub:GetTimelinePosition() end

--[[ ============ SONG IDENTITY (for lyrics + history key) ============ --]]
local _metaSongAddr = nil
local _metaSettled = false

local function CaptureSongMetadata()
	local state = _G.__SessionAggAccuracy
	local subsys = game_handles.GetMusicSubsystem()
	if not subsys then return end

	local okS, currentSong = pcall(call_get_current_song, subsys)
	if not okS or not is_valid(currentSong) then return end

	local okA, songAddr = pcall(call_get_addr, currentSong)
	if not okA then songAddr = nil end

	-- Fast O(1) exit once the current UCurrentSong pointer's metadata has already settled
	if _metaSettled and songAddr ~= nil and songAddr == _metaSongAddr then
		return
	end

	local t0 = perf.Begin()
	pcall(function()
		local newUID = currentSong:GetImportedSongUniqueID()
		local newName = currentSong.SongName:ToString()
		local newAssetPath = currentSong:GetFullName()
		if newUID ~= state.SongUniqueID or newName ~= state.SongName or newAssetPath ~= state.AssetPath then
			state.SongName = newName
			state.AssetPath = newAssetPath
			state.SongUniqueID = newUID
			state.SongArtist = nil

			pcall(function() state.CachedPB = history_handler.GetPB(state) end)
			pcall(function() state.SongLengthSec = subsys:GetSongLengthSeconds() end)
			pcall(function() state.SongIsImported = currentSong.bImportedSong end)
			pcall(function() state.Bpm = subsys:GetBPM() end)
			pcall(function()
				local pb = currentSong.PerformedBy
				local first = hud_utils.GetFirstTArrayElement(pb)
				if first ~= nil then
					state.SongArtist = (type(first) == "userdata" and is_indexable(first) and first.ToString and first:ToString()) or tostring(first)
				end
			end)
			log.info(string_format("CURRENT SONG changed: %s | %s | %s",
				tostring(state.SongUniqueID), state.SongName, state.AssetPath))
		elseif (type(state.SongLengthSec) ~= "number" or state.SongLengthSec <= 0) then
			pcall(function() state.SongLengthSec = subsys:GetSongLengthSeconds() end)
		end

		_metaSongAddr = songAddr
		_metaSettled = (songAddr ~= nil and newName ~= nil and newName ~= "" and newName ~= "Unknown"
			and newName ~= "No Song" and type(state.SongLengthSec) == "number" and state.SongLengthSec > 0)
	end)
	perf.End("capture_meta", t0)
end
_G.CaptureSongMetadata = CaptureSongMetadata

local function ClearAllSubsystemCaches()
	_metaSongAddr = nil
	_metaSettled = false
	game_handles.ClearAll()
	if lyrics_handler and lyrics_handler.ClearCache then
		lyrics_handler.ClearCache()
	end
	if progression_handler and progression_handler.InvalidateCache then
		pcall(progression_handler.InvalidateCache)
	end
end

--[[ ============ SONG LIFECYCLE ============ --]]
local function OnSongStart()
	local t0 = perf.Begin()
	local state = _G.__SessionAggAccuracy
	ClearAllSubsystemCaches()
	combat_stats.Reset(state)        -- clears per-song accumulators + stale handles
	state.__xpAwarded = false
	state.__resultsHandled = false
	CaptureSongMetadata()
	-- Refresh PB snapshot from RAM cache (important when retrying the same song after setting a new PB)
	pcall(function() state.CachedPB = history_handler.GetPB(state) end)
	pcall(function() if lyrics_handler then lyrics_handler.OnSongStart(state) end end)
	pcall(function() if stats_hud then stats_hud.Hide() end end)   -- close overlays on song start
	pcall(function() if progress_hud then progress_hud.Hide() end end)
	hud_handler.SetState(hud_handler.States.IN_GAME, state)
	perf.End("on_song_start", t0)
	log.debug("Gameplay started — polling combat stats (no per-move hooks)")
end
_G.OnSongStart = OnSongStart

local function pushToasts(list)
	if not toast_hud or type(list) ~= "table" then return end
	for i = 1, #list do
		pcall(toast_hud.Push, list[i])
	end
end

local function OnResults()
	local state = _G.__SessionAggAccuracy
	if state.__resultsHandled then return end
	state.__resultsHandled = true

	local t0 = perf.Begin()
	combat_stats.CaptureFinal(state) -- final score/combo/sync + move breakdown + stars
	if (state.TotalScore or 0) > 0 then
		history_handler.UpdateBestRun(state)
		if progression_handler then
			local okS, songToast = pcall(progression_handler.RecordCompletion, state, game_handles.GetGameMode())
			if cfg.PROGRESS_TOASTS_ENABLED ~= false and okS and songToast and toast_hud then
				pcall(toast_hud.Push, songToast)
			end
			if cfg.PROGRESS_TOASTS_ENABLED ~= false then
				local okT, list = pcall(progression_handler.PollToasts, true)
				if okT and list then pushToasts(list) end
			end
		end
		if cfg.LEVELING_ENABLED ~= false and leveling then
			pcall(leveling.AwardForRun, state)
		end
		log.info(string_format("Song ended: score=%d maxCombo=%d", state.TotalScore or 0, state.MaxCombo or 0))
	end
	hud_handler.SetState(hud_handler.States.RESULTS, state)
	pcall(function() if lyrics_handler then lyrics_handler.OnSongEnd() end end)
	perf.End("on_results", t0)

	if perf.Enabled and cfg.PERF_DUMP_ON_SONG_END ~= false then
		perf.DumpReport("song_end")
	end
end

--[[ ============ HOOKS — lifecycle + results ONLY (no per-move combat hooks) ============ --]]
local GAME_PATHS = {
	HighScores       = "/Game/Pagoda/UI/Game/HighScores/WBP_HighScoresList.WBP_HighScoresList_C",
	PlayerController = "/Game/Pagoda/Characters/Player/BP_PagodaPlayerController.BP_PagodaPlayerController_C",
	GameMode         = "/Game/Pagoda/Core/GameModes/BP_PagodaGameMode.BP_PagodaGameMode_C",
	LevelEnd         = "/Game/Pagoda/UI/Game/WBP_LevelEndScreen.WBP_LevelEndScreen_C",
}

local function RegisterLifecycleHooks()
	-- leaving a song -> back to the hub
	RegisterHook(GAME_PATHS.PlayerController .. ":ReceiveEndPlay", function()
		ClearAllSubsystemCaches()
		_G.__SessionAggAccuracy.__resultsHandled = false
		pcall(function() hud_handler.SetState(hud_handler.States.PRE_GAME, _G.__SessionAggAccuracy) end)
		pcall(function() if lyrics_handler then lyrics_handler.OnSongEnd() end end)
	end)
	-- gameplay start / retry (BP_PagodaGameMode covers all modes). Guard against non-gameplay world.
	RegisterHook(GAME_PATHS.GameMode .. ":ResetPlayerAttributesForRespawn", function()
		pcall(function()
			if not hud_handler.IsNonGameplayWorld() then
				OnSongStart()
			elseif progression_handler and progression_handler.InvalidateCache then
				progression_handler.InvalidateCache()
			end
		end)
	end)
end

local function RegisterScoresHooks()
	RegisterHook(GAME_PATHS.LevelEnd .. ":Construct", function()
		pcall(OnResults)
		log.debug("Level end screen constructed — captured final stats")
	end)
	RegisterHook(GAME_PATHS.HighScores .. ":Construct", function()
		pcall(OnResults)
		log.debug("Results screen detected — captured final stats")
	end)
	RegisterHook(GAME_PATHS.LevelEnd .. ":Destruct", function()
		pcall(hud_handler.HideResultsUI)
	end)
end

local function SetupHooks()
	local rh = _G.__SessionAggAccuracy.__reg_hooks
	if not rh.Lifecycle then rh.Lifecycle = pcall(RegisterLifecycleHooks) end
	if not rh.Scores   then rh.Scores   = pcall(RegisterScoresHooks)   end
	return rh.Lifecycle and rh.Scores
end

local function TryClientRestartHook(state)
	if state.__hb_hooks then return true end
	local ok = pcall(function()
		RegisterHook("/Script/Engine.PlayerController:ClientRestart", function()
			ExecuteInGameThread(function()
				ClearAllSubsystemCaches()
				hud_handler.EnsureUI(true)
			end)
		end)
	end)
	if ok then state.__hb_hooks = true end
	return ok
end

--[[ ============ UNIFIED GAME-THREAD SCHEDULER ============ --]]
-- Single game-thread timer eliminates multi-timer wakeup jitter and off-thread LoopAsync races.
local function StartGameThreadLoop(intervalMs, callback)
	if LoopInGameThreadWithDelay then
		LoopInGameThreadWithDelay(intervalMs, callback)
	else
		LoopAsync(intervalMs, function()
			ExecuteInGameThread(callback)
			return false
		end)
	end
end

local TICK_MS = cfg.TICK_INTERVAL_MS or 50
local HUD_INTERVAL_MS = cfg.HUD_UPDATE_INTERVAL_MS or 100
local HUD_DIVISOR = math.max(1, math.floor((HUD_INTERVAL_MS / TICK_MS) + 0.5))
local HOOK_RETRY_TICKS = math.max(1, math.floor(3000 / TICK_MS))
local CATALOG_RETRY_TICKS = math.max(1, math.floor(8000 / TICK_MS))

local _tickCount = 0
local _hudTickCount = 0
local _catalogTries = 0
local _progRetryPending = false

local STATE_LABELS = { "PRE", "PLAY", "RES" }

StartGameThreadLoop(TICK_MS, function()
	local state = _G.__SessionAggAccuracy
	_tickCount = _tickCount + 1

	perf.BeginTick(STATE_LABELS[hud_handler.CurrentState] or "?", TICK_MS)

	-- 1. O(1) world-change detector (caches map flags once per level transition)
	local tw = perf.Begin()
	local worldChanged = game_handles.RefreshWorldIfChanged()
	if worldChanged then
		state.__resultsHandled = false
		_metaSongAddr = nil
		_metaSettled = false
		if stats_hud and stats_hud.IsShowing() then pcall(stats_hud.Hide) end
		if progress_hud and progress_hud.IsShowing() then pcall(progress_hud.Hide) end
		if toast_hud then pcall(toast_hud.OnWorldChanged) end
		if lyrics_handler and lyrics_handler.OnWorldChanged then
			pcall(lyrics_handler.OnWorldChanged)
		end
		if progression_handler and progression_handler.InvalidateCache then
			pcall(progression_handler.InvalidateCache)
		end
	end
	perf.End("world_sync", tw)

	-- 2. Active state pipeline (lyrics share playhead position with HUD at HUD cadence)
	local curState = hud_handler.CurrentState
	if curState == hud_handler.States.IN_GAME then
		local sharedPos = nil
		if lyrics_handler then
			local okL, posOrNil = pcall(lyrics_handler.Tick, state)
			if okL and type(posOrNil) == "number" then
				sharedPos = posOrNil
			end
		end
		if (_tickCount % HUD_DIVISOR) == 0 then
			_hudTickCount = _hudTickCount + 1
			hud_handler.SyncInGame(state, sharedPos, _hudTickCount)
		end
	elseif curState == hud_handler.States.PRE_GAME then
		if (_tickCount % HUD_DIVISOR) == 0 then
			_hudTickCount = _hudTickCount + 1
			hud_handler.SyncPreGame(state, _hudTickCount)
		end
	end

	-- 2b. Progression toasts (1 Hz cached-pointer check in game & hub; 0ms idle fade tick)
	if cfg.PROGRESS_TOASTS_ENABLED ~= false and progression_handler and toast_hud then
		if (_tickCount % HUD_DIVISOR) == 0 and (_hudTickCount % 10) == 0
			and (curState == hud_handler.States.IN_GAME or curState == hud_handler.States.PRE_GAME) then
			local okT, list = pcall(progression_handler.PollToasts, false)
			if okT and list then pushToasts(list) end
		end
		pcall(toast_hud.Tick)
	end

	-- 3. Deferred boot initializers (run safely in GameThread until satisfied)
	if (not state.__hb_hooks or not state.__setup_hooks)
		and ((_tickCount == 1) or (_tickCount % HOOK_RETRY_TICKS == 0)) then
		TryClientRestartHook(state)
		if not state.__setup_hooks and SetupHooks() then
			state.__setup_hooks = true
			log.info("All hooks initialized (lifecycle + results only -- no per-move hooks)")
			hud_handler.EnsureUI(true)
		end
	end

	local hubEntered = (worldChanged and game_handles.IsHubWorld())
	local didCatalogThisTick = false
	if (cfg.LYRICS_DUMP_CATALOG ~= false or cfg.PROGRESS_TOASTS_ENABLED ~= false)
		and not state.__dumpedCatalog
		and curState ~= hud_handler.States.IN_GAME
		and (_tickCount == 1 or hubEntered or (_tickCount % CATALOG_RETRY_TICKS == 0)) then
		didCatalogThisTick = true
		_catalogTries = _catalogTries + 1
		local capped = _catalogTries >= 15
		if not lyrics_handler or not lyrics_handler.DumpCatalogManifest then
			state.__dumpedCatalog = true
		else
			local okD, n = pcall(lyrics_handler.DumpCatalogManifest)
			if (okD and type(n) == "number") or capped then
				state.__dumpedCatalog = true
			end
		end
	end

	if cfg.PROGRESS_TOASTS_ENABLED ~= false and progression_handler
		and curState ~= hud_handler.States.IN_GAME then
		if didCatalogThisTick then
			if hubEntered or (_tickCount % CATALOG_RETRY_TICKS == 0) then
				_progRetryPending = true
			end
		elseif progression_handler.IsDiscoveryActive()
			or _progRetryPending
			or hubEntered
			or (_tickCount % CATALOG_RETRY_TICKS == 0) then
			_progRetryPending = false
			if progression_handler.NeedsRefresh() then
				local okS = pcall(progression_handler.StepDiscovery)
				if not okS then
					pcall(progression_handler.InvalidateCache)
				end
			end
		end
	end

	perf.SetTickState(STATE_LABELS[hud_handler.CurrentState] or "?")
	perf.EndTick()
end)

--[[ ============ KEYBINDS (ALL marshaled cleanly onto GameThread) ============ --]]
local function BindGameThreadKey(key, fn)
	RegisterKeyBind(key, function()
		ExecuteInGameThread(fn)
	end)
end

local function BindGameThreadModifiedKey(key, mods, fn)
	RegisterKeyBind(key, mods, function()
		ExecuteInGameThread(fn)
	end)
end

BindGameThreadKey(Key.F2, function()
	if lyrics_handler then lyrics_handler.Toggle() end
end)
BindGameThreadModifiedKey(Key.F2, { ModifierKey.SHIFT }, function()
	if lyrics_handler and lyrics_handler.CycleTranslationMode then
		lyrics_handler.CycleTranslationMode()
	end
end)
-- live per-song lyric-sync nudge (saved per song): F9 earlier, F10 later, F11 reset
BindGameThreadKey(Key.F9, function()
	if lyrics_handler then lyrics_handler.NudgeOffset(-(cfg.LYRICS_NUDGE_STEP or 0.1)) end
end)
BindGameThreadKey(Key.F10, function()
	if lyrics_handler then lyrics_handler.NudgeOffset(cfg.LYRICS_NUDGE_STEP or 0.1) end
end)
BindGameThreadKey(Key.F11, function()
	if lyrics_handler then lyrics_handler.ResetOffset() end
end)
-- tracker HUD visibility
BindGameThreadKey(Key.F3, function()
	local s = _G.__SessionAggAccuracy
	s.IsTrackerVisible = not s.IsTrackerVisible
	hud_handler.UpdateModStatus(s)
	log.info("[F3] tracker HUD " .. (s.IsTrackerVisible and "ON" or "OFF"))
end)

-- F4: Built-in song completion, unlocks & ability/enemy counters (Pages 1 -> 2 -> 3 -> Close)
BindGameThreadKey(Key.F4, function()
	if stats_hud and stats_hud.IsShowing() then pcall(stats_hud.Hide) end
	if progress_hud then
		local ok, err = pcall(progress_hud.Toggle)
		if not ok then log.warn("[F4] progress_hud toggle failed: " .. tostring(err)) end
	end
end)

-- F5: Debug Status Print
BindGameThreadKey(Key.F5, function()
	local state = _G.__SessionAggAccuracy
	log.info("[DEBUG_F5] Current Mod Status:")
	log.info(string.format("  Song: %s (Artist: %s, Key: %s, Imported: %s, BPM: %s)",
		tostring(state.SongName), tostring(state.SongArtist),
		tostring(state.SongUniqueID), tostring(state.SongIsImported),
		tostring(state.Bpm)))
	log.info(string.format("  AssetPath: %s | SongLengthSec: %s",
		tostring(state.AssetPath), tostring(state.SongLengthSec)))

	local mode = game_handles.GetGameMode()
	local timelinePos = nil
	local subsys = game_handles.GetMusicSubsystem()
	if subsys then
		local okT, pos = pcall(call_get_timeline_pos, subsys)
		if okT and type(pos) == "number" then timelinePos = pos end
	end
	local lKey = lyrics_handler and lyrics_handler._songKey or nil
	local lStem = lyrics_handler and lyrics_handler._loadedStem or nil
	local lTransMode = lyrics_handler and lyrics_handler._transMode or nil
	local lTransStem = lyrics_handler and lyrics_handler._transStem or nil
	local lOff = lyrics_handler and lyrics_handler._songOffset or 0
	log.info(string_format("  Mode: %s | LyricsKey: %s (lrc=%s, trans=%s[%s], offset=%+.2fs) | TimelinePos: %s",
		tostring(mode), tostring(lKey), tostring(lStem), tostring(lTransStem or "none"), tostring(lTransMode), tonumber(lOff) or 0,
		timelinePos and string_format("%.2fs", timelinePos) or "nil"))

	if state.CachedPB then
		log.info(string.format("  CachedPB: name=%s, score=%s, combo=%s, sync=%s, count=%s",
			tostring(state.CachedPB.songName), tostring(state.CachedPB.highScore),
			tostring(state.CachedPB.bestCombo), tostring(state.CachedPB.bestSync),
			tostring(state.CachedPB.playCount)))
	else
		log.info("  CachedPB: nil")
	end

	log.info(string.format("  Current Score: %d, Combo: %d, Max Combo: %d | HitchAutopsy=%s",
		state.TotalScore or 0, state.Combo or 0, state.MaxCombo or 0, tostring(perf.Enabled)))
end)

-- F6: Career Stats panel (toggle)
BindGameThreadKey(Key.F6, function()
	if progress_hud and progress_hud.IsShowing() then pcall(progress_hud.Hide) end
	if stats_hud then
		local ok, err = pcall(stats_hud.Toggle)
		if not ok then log.warn("[F6] stats_hud toggle failed: " .. tostring(err)) end
	end
end)

-- F7: Toggle Hitch Autopsy profiler ON / OFF (dumping report on OFF)
BindGameThreadKey(Key.F7, function()
	perf.Toggle()
end)

-- F8: Dump Hitch Autopsy report immediately to data/_hitch_autopsy.log
BindGameThreadKey(Key.F8, function()
	perf.DumpReport("manual_F8")
end)
