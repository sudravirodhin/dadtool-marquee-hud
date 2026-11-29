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
M._notice = 0   -- remaining notice ticks (hold+fade); 0 = inactive
M._songKey = nil
M._songOffset = 0   -- per-song lyric offset (sec): + = lyrics earlier
M._offsetReadout = 0
M._lastMetaSig = nil
M._resolvedMetaKey = nil

local is_indexable = hud_utils.is_indexable

local function call_is_song_playing(subsys)
  return subsys:IsSongPlaying()
end

local function call_get_timeline_position(subsys)
  return subsys:GetTimelinePosition()
end

function M.ClearCache()
  game_handles.ClearAll()
  M._lastMetaSig = nil
  M._resolvedMetaKey = nil
end

function M.EnsureUI()
  if not lyrics_hud.IsValid() then
    lyrics_hud.Create()
  end
end

local function make_meta_sig(state)
  return tostring(state.SongUniqueID or "") .. "|" .. tostring(state.AssetPath or "") .. "|" .. tostring(state.SongName or "")
end

function M.OnSongStart(state)
  if not M.enabled then return end
  local t0 = perf.Begin()
  engine.Clear()
  M._active = false
  M._tickCount = 0
  M._notice = 0
  M._songKey = nil
  M._songOffset = 0
  M._offsetReadout = 0
  M._lastMarkedCur = nil

  M._lastMetaSig = state and make_meta_sig(state) or nil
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
  M._songOffset = store.LoadOffset(info.key)   -- per-song manual sync correction

  -- Skip lyrics completely on challenge / infinite maps to prevent timing drift issues
  if cfg.LYRICS_DISABLE_ON_CHALLENGES == true then
    local isChallenge = false
    local map = game_handles.GetMapId()
    if map then
      local low = map:lower()
      local ch_names = cfg.CHALLENGE_MAP_NAMES or { "challenge" }
      for _, frag in ipairs(ch_names) do
        if low:find(frag, 1, true) then
          isChallenge = true
          break
        end
      end
    end

    if isChallenge then
      log.info("[lyrics] challenge map detected, skipping lyrics")
      lyrics_hud.Hide()
      perf.End("lyrics_load", t0)
      return
    end
  end

  -- Load + parse BEFORE drawing anything: the karaoke bar is created only when we
  -- actually have lyrics (or a brief notice to show), never just to sit there empty.
  perf.Count("diskRead", 1)
  local text = store.LoadLrc(info.key)
  local parsed = text and lrc.parse(text) or nil
  if parsed and #parsed.lines > 0 then
    engine.Load(parsed)
    M._active = true
    M.EnsureUI()                 -- create the bar now that there's something to show
    lyrics_hud.SetActive(true)
    lyrics_hud.SetOpacity(1)
    lyrics_hud.Update("", "")    -- start blank; Tick fills the current line
    -- confirm lyrics are loaded if there's a wait before the first line
    local firstT = parsed.lines[1] and parsed.lines[1].t or 0
    if cfg.LYRICS_SHOW_NOTICE ~= false and firstT > (cfg.LYRICS_READY_MIN_WAIT or 4) then
      M._notice = NOTICE_HOLD + NOTICE_FADE
      lyrics_hud.ShowNotice("♪ lyrics ready")
    end
    log.info(string.format("[lyrics] loaded %d lines for '%s' (key=%s)",
      #parsed.lines, tostring(info.title), info.key))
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
  lyrics_hud.Hide()   -- HIDE not destroy: reuse the bar across songs to avoid create/destroy churn
                      -- (avoids rebuilding the bar every song); GC'd on map change anyway
end

function M.OnWorldChanged()
  engine.Clear()
  M._active = false
  M._notice = 0
  M._lastMarkedCur = nil
  M._lastMetaSig = nil
  M._resolvedMetaKey = nil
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
    local sig = make_meta_sig(state)
    if sig ~= M._lastMetaSig then
      M._lastMetaSig = sig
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
  local cur, nxt = engine.At(pos)

  -- brief on-screen readout right after a nudge
  if M._offsetReadout and M._offsetReadout > 0 then
    M._offsetReadout = M._offsetReadout - 1
    if cur == nil or cur == "" then
      cur = string.format("lyric offset %+.1fs", M._songOffset or 0)
    else
      nxt = string.format("[offset %+.1fs]", M._songOffset or 0)
    end
  end

  -- crash localizer (only when cfg.LYRICS_DEBUG): write ONLY on a line change, never
  -- per tick — so even when enabled it's well under 1 write/sec (SSD-safe).
  if cur ~= M._lastMarkedCur then
    M._lastMarkedCur = cur
    mark(string.format("t=%.1f cur=%s", pos, tostring(cur and cur:sub(1, 48) or "")))
  end
  lyrics_hud.Update(cur or "", nxt or "")

  perf.End("lyrics_tick", t0)
  return rawPos
end

-- Live per-song lyric-sync calibration (saved per song to <key>.offset).
function M.NudgeOffset(delta)
  if not M._songKey or M._songKey == "" then return end
  M._songOffset = (M._songOffset or 0) + delta
  store.SaveOffset(M._songKey, M._songOffset)
  M._offsetReadout = 30
  log.info(string.format("[lyrics] offset %s = %+.2fs", M._songKey, M._songOffset))
end

function M.ResetOffset()
  if not M._songKey or M._songKey == "" then return end
  M._songOffset = 0
  store.SaveOffset(M._songKey, 0)
  M._offsetReadout = 30
  log.info("[lyrics] offset reset for " .. tostring(M._songKey))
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
    if not song or not is_indexable(song) or not song:IsValid() then return end
    local full = song:GetFullName()
    if not full or full:find("Default__") then return end   -- skip the class-default object
    acc.seen = acc.seen + 1
    local st = { SongName = song.SongName:ToString(), AssetPath = full,
                 SongUniqueID = song:GetImportedSongUniqueID() }
    pcall(function() st.SongIsImported = song.bImportedSong end)
    pcall(function() st.SongLengthSec = song.SongLengthSec end)
    pcall(function()
      local pb = song.PerformedBy
      local first = hud_utils.GetFirstTArrayElement(pb)
      if first ~= nil then
        st.SongArtist = (type(first) == "userdata" and is_indexable(first) and first.ToString and first:ToString()) or tostring(first)
      end
    end)
    local info = resolver.Resolve(st)
    if info and info.key then
      acc.manifest[#acc.manifest + 1] = info   -- record EVERY song into the manifest (no per-song queue)
    end
  end)
end

function M.DumpCatalogManifest()
  if not M.enabled then return 0 end
  local t0 = perf.Begin()
  perf.Count("findAllOf", 1)
  local cats = FindAllOf("PagodaSongCatalogSubsystem")
  if not cats or #cats == 0 then
    perf.End("catalog_dump", t0)
    return nil
  end
  local sub = cats[1]
  if not sub or not is_indexable(sub) then
    perf.End("catalog_dump", t0)
    return nil
  end
  local acc = { seen = 0, manifest = {} }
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
  perf.Count("diskWrite", 1)
  pcall(function() store.WriteCatalog(acc.manifest) end)   -- full current-catalog snapshot for dadtool
  perf.End("catalog_dump", t0)
  log.info(string.format("[lyrics] catalog manifest: %d songs dumped for dadtool-importer", #acc.manifest))
  return acc.seen
end

function M.Toggle()
  M.enabled = not M.enabled
  lyrics_hud.SetActive(M.enabled)
  log.info("[lyrics] " .. (M.enabled and "enabled" or "disabled"))
  return M.enabled
end

return M
