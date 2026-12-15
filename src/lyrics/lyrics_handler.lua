--[[ lyrics_handler.lua — orchestrates synced lyrics.

  OnSongStart : resolve song -> load cached LRC (or queue a fetch request)
  Tick        : read the music playhead, advance the engine, update the HUD
  OnSongEnd   : clear + hide
  Toggle      : enable/disable at runtime

  Playhead = PagodaMusicSubsystem:GetTimelinePosition() (seconds; freezes on pause,
  resets on restart) — so sync is drift-free with no special pause handling. --]]
local M = {}

local log = require("utils.log")
local cfg = require("config")
local resolver = require("lyrics.lyrics_resolver")
local store = require("lyrics.lyrics_store")
local lrc = require("lyrics.lrc")
local engine = require("lyrics.lyrics_engine")
local lyrics_hud = require("lyrics.lyrics_hud")
local hud_handler = require("handlers.hud_handler")
local hud_utils = require("utils.hud_utils")
local game_handles = require("utils.game_handles")
local perf = require("utils.perf")
local progression_handler = nil
do
  local okP, modP = pcall(require, "handlers.progression_handler")
  if okP then progression_handler = modP end
end

-- DEBUG: last Tick stage, written to a file so a native crash localizes precisely.
local STAGE = "./ue4ss/Mods/Marquee/Scripts/data/lyrics/_tick_stage.txt"
local function mark(s)
  if not cfg.LYRICS_DEBUG then return end   -- off by default: no per-tick disk I/O
  local f = io.open(STAGE, "wb")
  if f then f:write(tostring(s)); f:close() end
end

M.enabled = (cfg.LYRICS_ENABLED ~= false)
M._tickCount = 0
M._active = false   -- a song WITH lyrics is currently loaded

-- "lyrics not found" notice: hold at full, then fade out (counted in Tick ticks)
local NOTICE_HOLD = cfg.LYRICS_NOTICE_HOLD_TICKS or 28
local NOTICE_FADE = cfg.LYRICS_NOTICE_FADE_TICKS or 18

local TRANS_MODES = { "sub", "en_top", "replace", "off" }
local TRANS_MODE_LABELS = {
  sub     = "sub (orig + EN)",
  en_top  = "EN top",
  replace = "replace (EN)",
  off     = "off",
}

local function normalizeTransMode(m)
  if type(m) == "string" and TRANS_MODE_LABELS[m] then return m end
  return "sub"
end

M._notice = 0   -- remaining notice ticks (hold+fade); 0 = inactive
M._songKey = nil
M._loadedStem = nil  -- actual LRC filename stem loaded ("<key>.<mode>" or "<key>")
M._transStem = nil   -- translation sidecar stem loaded ("<loadedStem>" or "<key>")
M._transMode = normalizeTransMode(cfg.LYRICS_TRANSLATION_MODE)
M._transChecked = false
M._lineCount = 0
M._lastTrans = nil
M._gameMode = nil
M._songOffset = 0   -- per-song lyric offset (sec): + = lyrics earlier
M._readoutText = nil
M._readoutEmptyText = nil
M._readoutTicks = 0
M._sigUid = nil
M._sigPath = nil
M._sigName = nil
M._sigMode = nil
M._resolvedMetaKey = nil

local is_indexable = hud_utils.is_indexable

local function call_is_song_playing(subsys)
  return subsys:IsSongPlaying()
end

local function call_get_timeline_position(subsys)
  return subsys:GetTimelinePosition()
end

local function clear_meta_sig()
  M._sigUid = nil
  M._sigPath = nil
  M._sigName = nil
  M._sigMode = nil
end

local function sync_meta_sig(state, mode)
  if not state then
    clear_meta_sig()
    return false
  end
  local uid  = state.SongUniqueID or ""
  local path = state.AssetPath or ""
  local name = state.SongName or ""
  local m    = mode or ""
  if uid ~= M._sigUid or path ~= M._sigPath or name ~= M._sigName or m ~= M._sigMode then
    M._sigUid, M._sigPath, M._sigName, M._sigMode = uid, path, name, m
    return true
  end
  return false
end

function M.ClearCache()
  game_handles.ClearAll()
  clear_meta_sig()
  M._resolvedMetaKey = nil
end

function M.EnsureUI()
  if not lyrics_hud.IsValid() then
    lyrics_hud.Create()
  end
end

local function buildTransOpts()
  return {
    maxChars = cfg.LYRICS_TRANS_MAX_CHARS,
    minDur   = cfg.LYRICS_TRANS_MIN_DUR_SEC,
    maxCps   = cfg.LYRICS_TRANS_MAX_CPS,
  }
end

local function loadTranslationIfNeeded(loadedStem, key, totalLines)
  M._transChecked = true
  if not loadedStem or loadedStem == "" then return 0, 0 end
  perf.Count("diskRead", 1)
  local transText, transStem = store.LoadTranslationLrc(loadedStem, key)
  if not transText then return 0, 0 end
  local transParsed = lrc.parse(transText)
  M._transStem = transStem
  local matchedTrans, skippedRapid = engine.AttachTranslations(transParsed, buildTransOpts())
  log.info(string.format("[lyrics] loaded translation %s.en.lrc (%d/%d lines matched, %d rapid-skipped, mode=%s)",
    tostring(M._transStem), matchedTrans or 0, totalLines or 0, skippedRapid or 0, tostring(M._transMode)))
  return matchedTrans, skippedRapid
end

function M.OnSongStart(state)
  if not M.enabled then return end
  local t0 = perf.Begin()
  engine.Clear()
  M._active = false
  M._tickCount = 0
  M._notice = 0
  M._songKey = nil
  M._loadedStem = nil
  M._transStem = nil
  M._transChecked = false
  M._lineCount = 0
  M._lastTrans = nil
  M._gameMode = nil
  M._songOffset = 0
  M._readoutText = nil
  M._readoutEmptyText = nil
  M._readoutTicks = 0
  M._lastMarkedCur = nil

  local mode = game_handles.GetGameMode()
  sync_meta_sig(state, mode)
  if resolver.IsPlaceholderSong(state) then
    lyrics_hud.Hide()
    perf.End("lyrics_load", t0)
    return
  end

  local info = resolver.Resolve(state)
  M._resolvedMetaKey = info and info.key or nil
  if not info then
    log.debug("[lyrics] could not resolve current song")
    lyrics_hud.Hide()   -- nothing to show; never leave a bar from the prior song
    perf.End("lyrics_load", t0)
    return
  end

  M._songKey = info.key
  M._gameMode = mode

  -- Skip lyrics completely on challenge maps if configured
  if cfg.LYRICS_DISABLE_ON_CHALLENGES == true and mode == "challenge" then
    log.info("[lyrics] challenge map detected, skipping lyrics")
    lyrics_hud.Hide()
    perf.End("lyrics_load", t0)
    return
  end

  -- Load + parse BEFORE drawing anything: check optional <key>.<mode>.lrc first,
  -- then fall back to canonical <key>.lrc. Offsets track whichever stem actually loaded.
  perf.Count("diskRead", 1)
  local text, loadedStem = store.LoadLrc(info.key, mode)
  M._loadedStem = loadedStem or info.key
  M._songOffset = store.LoadOffset(M._loadedStem)

  local parsed = text and lrc.parse(text) or nil
  if parsed and #parsed.lines > 0 then
    engine.Load(parsed)
    M._lineCount = #parsed.lines
    M._active = true
    M.EnsureUI()                    -- create the bar now that there's something to show
    lyrics_hud.SetActive(true)
    lyrics_hud.SetOpacity(1)
    lyrics_hud.Update("", "", "")   -- start blank; Tick fills the current line
    -- confirm lyrics are loaded if there's a wait before the first non-empty line
    local firstT = 0
    for i = 1, #parsed.lines do
      local ln = parsed.lines[i]
      if ln and ln.text and ln.text ~= "" then
        firstT = ln.t or 0
        break
      end
    end
    if cfg.LYRICS_SHOW_NOTICE ~= false and firstT > (cfg.LYRICS_READY_MIN_WAIT or 4) then
      M._notice = NOTICE_HOLD + NOTICE_FADE
      lyrics_hud.ShowNotice("♪ lyrics ready")
    end
    log.info(string.format("[lyrics] loaded %d lines for '%s' (key=%s, mode=%s, lrc=%s.lrc)",
      #parsed.lines, tostring(info.title), tostring(info.key), tostring(mode or "none"), tostring(M._loadedStem)))
    if M._transMode ~= "off" then
      loadTranslationIfNeeded(M._loadedStem, info.key, M._lineCount)
    end
    perf.End("lyrics_load", t0)
    return
  end

  -- No synced lyrics. Show a brief "not found" notice (Tick tears the bar down once
  -- it fades), or draw nothing at all when notices are disabled.
  if cfg.LYRICS_SHOW_NOTICE ~= false then
    M.EnsureUI()
    lyrics_hud.SetActive(true)
    M._notice = NOTICE_HOLD + NOTICE_FADE
    lyrics_hud.ShowNotice("♪ lyrics not found")
  else
    lyrics_hud.Hide()
  end

  -- No cached LRC. dadtool works off the boot catalog manifest (_catalog.jsonl), which already
  -- lists every song — so we no longer queue individual songs here; just note it for the log.
  log.debug("[lyrics] no synced lyrics for key=" .. info.key)
  perf.End("lyrics_load", t0)
end

function M.OnSongEnd()
  engine.Clear()
  M._active = false
  M._notice = 0
  M._lastMarkedCur = nil
  M._transStem = nil
  M._transChecked = false
  M._lineCount = 0
  M._lastTrans = nil
  M._readoutText = nil
  M._readoutEmptyText = nil
  M._readoutTicks = 0
  lyrics_hud.Hide()   -- HIDE not destroy: reuse the bar across songs to avoid create/destroy churn
                      -- (avoids rebuilding the bar every song); GC'd on map change anyway
end

function M.OnWorldChanged()
  engine.Clear()
  M._active = false
  M._notice = 0
  M._lastMarkedCur = nil
  clear_meta_sig()
  M._resolvedMetaKey = nil
  M._songKey = nil
  M._loadedStem = nil
  M._transStem = nil
  M._transChecked = false
  M._lineCount = 0
  M._lastTrans = nil
  M._readoutText = nil
  M._readoutEmptyText = nil
  M._readoutTicks = 0
  M._gameMode = nil
  lyrics_hud.Destroy()
end

function M.Tick(state)
  if not M.enabled then return nil end
  if not hud_handler or hud_handler.CurrentState ~= hud_handler.States.IN_GAME then return nil end

  local t0 = perf.Begin()
  M._tickCount = (M._tickCount or 0) + 1

  -- Only re-resolve song key when underlying metadata actually changed
  state = state or _G.__SessionAggAccuracy
  if state then
    if sync_meta_sig(state, game_handles.GetGameMode()) then
      if resolver.IsPlaceholderSong(state) then
        M._resolvedMetaKey = nil
        if M._active then
          M.OnSongEnd()
        end
      else
        local info = resolver.Resolve(state)
        local key = info and info.key or nil
        M._resolvedMetaKey = key
        if key and key ~= M._songKey then
          log.info(string.format("[lyrics] song key changed (%s -> %s), reloading lyrics...", tostring(M._songKey), tostring(key)))
          M.OnSongStart(state)
        end
      end
    end
  end

  if not lyrics_hud.IsAlive() then
    perf.End("lyrics_tick", t0)
    return nil
  end

  -- fade the transient notice (runs even when no song lyrics are active)
  if M._notice > 0 then
    M._notice = M._notice - 1
    local alpha = (M._notice < NOTICE_FADE) and (M._notice / NOTICE_FADE) or 1.0
    lyrics_hud.SetOpacity(alpha)
    if M._notice <= 0 then
      lyrics_hud.SetOpacity(1)
      lyrics_hud.Hide()   -- reuse the bar; the lyric Tick re-shows it below when lyrics are active
    end
    perf.End("lyrics_tick", t0)
    return nil   -- while a notice is showing it takes precedence over lyric display
  end

  if not M._active then
    perf.End("lyrics_tick", t0)
    return nil
  end

  local subsys = game_handles.GetMusicSubsystem()
  if not subsys then
    perf.End("lyrics_tick", t0)
    return nil
  end

  -- Only touch the playhead while the song is actually PLAYING (count-in not ready).
  local playingOk, playing = pcall(call_is_song_playing, subsys)
  if not playingOk or not playing then
    perf.End("lyrics_tick", t0)
    return nil
  end

  local ok, rawPos = pcall(call_get_timeline_position, subsys)
  if not ok or type(rawPos) ~= "number" then
    perf.End("lyrics_tick", t0)
    return nil
  end

  local pos = rawPos + (cfg.LYRICS_OFFSET_SEC or 0) + (M._songOffset or 0)
  local cur, nxt, _, trans, nextTrans, subTrans = engine.At(pos, cfg.LYRICS_NEXT_PREVIEW_MAX_SEC, cfg.LYRICS_MAX_LINE_SEC)

  local tMode = M._transMode or "sub"
  if tMode == "sub" then
    if subTrans and subTrans ~= "" then
      trans = subTrans
      if cfg.LYRICS_HIDE_NEXT_ON_TRANS ~= false then
        nxt = ""
      end
    else
      trans = ""
    end
  elseif tMode == "en_top" then
    if subTrans and subTrans ~= "" then
      nxt = cur or ""
      cur = subTrans
    end
    trans = ""
  elseif tMode == "replace" then
    cur = (trans and trans ~= "") and trans or cur
    nxt = (nextTrans and nextTrans ~= "") and nextTrans or nxt
    trans = ""
  else -- "off"
    trans = ""
  end

  -- brief non-blocking on-screen readout after F9/F10/F11 or Shift+F2
  if M._readoutTicks and M._readoutTicks > 0 then
    M._readoutTicks = M._readoutTicks - 1
    if cur == nil or cur == "" then
      cur = M._readoutEmptyText or M._readoutText
      trans = ""
    elseif M._readoutText and M._readoutText ~= "" then
      nxt = M._readoutText
    end
  end

  -- crash localizer (only when cfg.LYRICS_DEBUG): write ONLY on a line change, never
  -- per tick — so even when enabled it's well under 1 write/sec (SSD-safe).
  if cur ~= M._lastMarkedCur then
    M._lastMarkedCur = cur
    mark(string.format("t=%.1f cur=%s", pos, tostring(cur and cur:sub(1, 48) or "")))
  end
  M._lastTrans = trans
  lyrics_hud.Update(cur or "", nxt or "", trans or "")

  perf.End("lyrics_tick", t0)
  return rawPos
end

-- Live cycle through translation modes ("sub" -> "en_top" -> "replace" -> "off").
function M.CycleTranslationMode()
  local curIdx = 1
  for i = 1, #TRANS_MODES do
    if TRANS_MODES[i] == M._transMode then
      curIdx = i
      break
    end
  end
  local nextMode = TRANS_MODES[(curIdx % #TRANS_MODES) + 1]
  M._transMode = nextMode
  if M._active and nextMode ~= "off" and not M._transChecked then
    loadTranslationIfNeeded(M._loadedStem or M._songKey, M._songKey, M._lineCount)
  end
  local label = TRANS_MODE_LABELS[nextMode] or nextMode
  M._readoutText = string.format("[translations: %s]", label)
  M._readoutEmptyText = string.format("♪ translations: %s", label)
  M._readoutTicks = 30
  log.info(string.format("[lyrics] translation mode -> %s (%s)", tostring(nextMode), label))
  return nextMode
end

-- Live per-song lyric-sync calibration (saved to <loadedStem>.offset: <key>.<mode>.offset or <key>.offset).
function M.NudgeOffset(delta)
  local stem = M._loadedStem or M._songKey
  if not stem or stem == "" then return end
  M._songOffset = (M._songOffset or 0) + delta
  store.SaveOffset(stem, M._songOffset)
  M._readoutText = string.format("[offset %+.1fs]", M._songOffset or 0)
  M._readoutEmptyText = string.format("lyric offset %+.1fs", M._songOffset or 0)
  M._readoutTicks = 30
  log.info(string.format("[lyrics] offset %s = %+.2fs", stem, M._songOffset))
end

function M.ResetOffset()
  local stem = M._loadedStem or M._songKey
  if not stem or stem == "" then return end
  M._songOffset = 0
  store.SaveOffset(stem, 0)
  M._readoutText = "[offset +0.0s]"
  M._readoutEmptyText = "lyric offset +0.0s"
  M._readoutTicks = 30
  log.info("[lyrics] offset reset for " .. tostring(stem))
end

-- Dump the FULL catalog manifest (_catalog.jsonl: every in-game + imported song's current key
-- + title/artist) so dadtool always has the complete song list to generate lyrics from. No
-- per-song queue. Returns the count seen (>=0), or nil if the catalog isn't loaded yet (caller
-- retries). The main.lua trigger runs this once per game load.
-- Process one catalog entry (which may be a wrapped TArray element) into the manifest.
local function handleSong(elem, acc)
  pcall(function()
    local song = elem
    pcall(function() if song and is_indexable(song) and song.get then song = song:get() end end)   -- unwrap wrapped element
    if not game_handles.IsValidObj(song) then return end
    local full = song:GetFullName()
    if not full or full:find("Default__") then return end   -- skip the class-default object
    acc.seen = acc.seen + 1
    local st = { SongName = song.SongName:ToString(), AssetPath = full,
                 SongUniqueID = song:GetImportedSongUniqueID() }
    pcall(function() st.SongIsImported = song.bImportedSong end)
    local fmodEvent = ""
    if acc.wantManifest then
      pcall(function() st.SongLengthSec = song.SongLengthSec end)
      pcall(function()
        local pb = song.PerformedBy
        local first = hud_utils.GetFirstTArrayElement(pb)
        if first ~= nil then
          st.SongArtist = (type(first) == "userdata" and is_indexable(first) and first.ToString and first:ToString()) or tostring(first)
        end
      end)
      pcall(function()
        local ev = song.FMODEvent
        if game_handles.IsValidObj(ev) then
          local evFull = ev:GetFullName()
          if type(evFull) == "string" and evFull ~= "" then
            local short = evFull:match("([^.]+)$")
            fmodEvent = (short and short ~= "") and short or evFull
          end
        end
      end)
    end
    local info = resolver.Resolve(st)
    if info and info.key then
      if acc.manifest then
        info.fmodEvent = fmodEvent
        acc.manifest[#acc.manifest + 1] = info   -- record EVERY song into the manifest (no per-song queue)
      end
      if acc.builtinSongs and not info.isImported then
        local uiVis = 1
        pcall(function() uiVis = song.UIVisibility end)
        if uiVis ~= 2 then
          local jbTag, progTag = "", ""
          pcall(function()
            local tn = song.JukeBoxSongTag.TagName:ToString()
            if type(tn) == "string" and tn ~= "None" then jbTag = tn end
          end)
          pcall(function()
            local tn = song.ProgressionTag.TagName:ToString()
            if type(tn) == "string" and tn ~= "None" then progTag = tn end
          end)
          acc.builtinSongs[#acc.builtinSongs + 1] = {
            key = full:match("([^.]+)$") or info.key,
            name = st.SongName,
            jukeboxTag = jbTag,
            progTag = progTag,
          }
        end
      end
    end
  end)
end

function M.DumpCatalogManifest()
  local dumpManifest = M.enabled and (cfg.LYRICS_DUMP_CATALOG ~= false)
  local needBuiltin = progression_handler
    and progression_handler.HasBuiltinSongs
    and not progression_handler.HasBuiltinSongs()
  if not dumpManifest and not needBuiltin then return 0 end

  local t0 = perf.Begin()
  perf.Count("findAllOf", 1)
  local cats = FindAllOf("PagodaSongCatalogSubsystem")
  if not cats or #cats == 0 then
    perf.End("catalog_dump", t0)
    return nil
  end
  local sub = cats[1]
  if not game_handles.IsValidObj(sub) then
    perf.End("catalog_dump", t0)
    return nil
  end
  local acc = {
    seen = 0,
    wantManifest = dumpManifest,
    manifest = dumpManifest and {} or nil,
    builtinSongs = {},
  }
  -- Iterate the backing SongAssets TArray property first; GetAllSongs() returns a by-value TArray temp buffer
  local arr = nil
  pcall(function() arr = sub.SongAssets end)
  if arr and is_indexable(arr) then
    pcall(function() arr:ForEach(function(_, e) handleSong(e, acc) end) end)
  end
  if acc.seen == 0 then
    pcall(function() arr = sub:GetAllSongs() end)
    if arr and is_indexable(arr) then
      pcall(function() arr:ForEach(function(_, e) handleSong(e, acc) end) end)
    end
  end

  if acc.seen == 0 then
    perf.End("catalog_dump", t0)
    return nil   -- catalog not populated with real songs yet -> caller retries
  end
  if dumpManifest and acc.manifest then
    perf.Count("diskWrite", 1)
    pcall(function() store.WriteCatalog(acc.manifest) end)   -- full current-catalog snapshot for dadtool
  end
  if progression_handler and #acc.builtinSongs > 0 then
    pcall(progression_handler.SetBuiltinSongs, acc.builtinSongs)
  end
  perf.End("catalog_dump", t0)
  if dumpManifest and acc.manifest then
    log.info(string.format("[lyrics] catalog manifest: %d songs dumped for dadtool-importer", #acc.manifest))
  elseif #acc.builtinSongs > 0 then
    log.info(string.format("[progression] cached %d built-in songs from catalog", #acc.builtinSongs))
  end
  return acc.seen
end

function M.Toggle()
  M.enabled = not M.enabled
  lyrics_hud.SetActive(M.enabled)
  log.info("[lyrics] " .. (M.enabled and "enabled" or "disabled"))
  return M.enabled
end

return M
