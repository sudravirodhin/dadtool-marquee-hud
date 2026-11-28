--[[ combat_stats.lua — reads Dead as Disco's OWN performance signals. No hooks.

  Reads Score + Combo + Sync Meter + Multiplier + Stars + MoveScores via
  O(1) cached game_handles and static pcall wrappers (zero per-tick closures).
  Everything here is pcall-guarded; any read can fail to nil without breaking a tick. --]]
local M = {}

local log = require("utils.log")
local cfg = require("config")
local game_handles = require("utils.game_handles")
local hud_utils = require("utils.hud_utils")
local perf = require("utils.perf")

local is_valid = game_handles.IsValidObj
local is_indexable = hud_utils.is_indexable

-- Static pcall wrappers (no closure allocated on each poll)
local function call_get_field(obj, key) return obj[key] end
local function call_get_combat_score(sc) return sc:GetCombatScore() end
local function call_get_max_combo(sc) return sc:GetMaxComboCount() end
local function call_get_bpm(sub) return sub:GetBPM() end
local function call_get_timeline(sub) return sub:GetTimelinePosition() end
local function call_get_song_len(sub) return sub:GetSongLengthSeconds() end
local function call_get_stars(pd) return pd:GetStars() end
local function call_get_obj_val(x) return x:get() end
local function call_to_string(x) return x:ToString() end

local function safe_field(obj, key)
  if not obj then return nil end
  local ok, res = pcall(call_get_field, obj, key)
  if ok then return res end
  return nil
end

local function safe_call1(fn, arg)
  if not arg then return nil end
  local ok, res = pcall(fn, arg)
  if ok then return res end
  return nil
end

local _diagged = false   -- one-shot move-key diagnostic (logs once ever, not per read)

-- Reused snapshot table returned by M.Poll() to avoid per-tick GC allocations
local _snap = {
  score = nil,
  sync = nil,
  maxSync = nil,
  mult = nil,
  bpm = nil,
}

-- Read a GAS attribute's live value: the field is an FGameplayAttributeData, value
-- lives in .CurrentValue (plain numbers pass straight through).
local function attr(attrSet, name)
  if not is_indexable(attrSet) then return nil end
  local a = safe_field(attrSet, name)
  if a == nil then return nil end
  if type(a) == "number" then return a end
  if not is_indexable(a) then return nil end
  local cv = safe_field(a, "CurrentValue")
  if type(cv) == "number" then return cv end
  return nil
end

--[[ ---- live snapshot (call each HUD tick) ----
  Reuses module _snap table; callers must treat it as ephemeral for the current tick.
  tickIndex ~= nil enables 1Hz BPM throttling and optional Sync polling gating. --]]
function M.Poll(tickIndex, forceSync)
  local t0 = perf.Begin()
  _snap.score = nil
  _snap.sync = nil
  _snap.maxSync = nil
  _snap.mult = nil
  _snap.bpm = nil

  local sc = game_handles.GetScoreComponent()
  if sc then
    _snap.score = safe_call1(call_get_combat_score, sc)
  end

  local wantSync = (cfg.POLL_SYNC_IN_GAME == true) or (forceSync == true)
  local poas = game_handles.GetAttributeSet()
  if poas then
    if wantSync then
      _snap.sync = attr(poas, "MusicSyncMeter")
      _snap.maxSync = attr(poas, "MaxMusicSyncMeter")
    end
    _snap.mult = attr(poas, "CombatScoreGainMult")
  end

  if tickIndex == nil or (tickIndex % 10 == 0) then
    local subsys = game_handles.GetMusicSubsystem()
    if subsys then
      _snap.bpm = safe_call1(call_get_bpm, subsys)
    end
  end

  perf.End("combat_poll", t0)
  return _snap
end

-- Sync meter as a 0..1 fraction of its max (the rhythm "how perfect am I" gauge).
function M.SyncFraction(snap)
  if not snap or type(snap.sync) ~= "number" then return nil end
  local mx = (type(snap.maxSync) == "number" and snap.maxSync > 0) and snap.maxSync or 140
  return math.max(0, math.min(1, snap.sync / mx))
end

--[[ ---- running accumulation (folds a snapshot into the session state) ----
  Accepts optional sharedPos (seconds) already read by lyrics_handler to avoid
  duplicate GetTimelinePosition() engine calls. --]]
function M.Accumulate(state, snap, sharedPos)
  if not state or not snap then return end
  local t0 = perf.Begin()

  local f = M.SyncFraction(snap)
  if f then
    state.SyncSamples = (state.SyncSamples or 0) + 1
    state.SyncSum     = (state.SyncSum or 0) + f
    state.SyncPeak    = math.max(state.SyncPeak or 0, f)
  end
  if type(snap.score) == "number" then state.TotalScore = snap.score end
  if type(snap.mult)  == "number" then
    state.Multiplier = math.max(state.Multiplier or 1, snap.mult)
  end
  if type(snap.bpm)   == "number" and snap.bpm > 0 then state.Bpm = snap.bpm end

  local subsys = nil
  local pos = (type(sharedPos) == "number") and sharedPos or nil
  local len = state.SongLengthSec

  local needTimeline = (not cfg.POLL_MOVE_SCORES_IN_GAME)
    or (state.CachedPB and type(state.CachedPB.highScore) == "number" and state.CachedPB.highScore > 0)

  if needTimeline then
    if pos == nil or type(len) ~= "number" or len <= 0 then
      subsys = game_handles.GetMusicSubsystem()
    end
    if pos == nil and subsys then
      pos = safe_call1(call_get_timeline, subsys)
    end
    if (type(len) ~= "number" or len <= 0) and subsys then
      local fetchedLen = safe_call1(call_get_song_len, subsys)
      if type(fetchedLen) == "number" and fetchedLen > 0 then
        state.SongLengthSec = fetchedLen
        len = fetchedLen
      end
    end
  end

  -- Capture per-move breakdown: either throttled during gameplay if configured,
  -- or throttled to ~1 Hz during the final 3 seconds when combat has ceased.
  state.__moveTick = (state.__moveTick or 0) + 1
  if cfg.POLL_MOVE_SCORES_IN_GAME then
    if state.__moveTick % 5 == 0 then
      local m = M.ReadMoveScores()
      if #m > 0 then state.MoveScores = m end
    end
  elseif type(pos) == "number" and type(len) == "number" and len > 3 and pos >= (len - 3.0) then
    if state.__moveTick % 10 == 1 then
      local m = M.ReadMoveScores()
      if #m > 0 then state.MoveScores = m end
    end
  end

  -- PB Ghost Tracker (delta display)
  state.PbDelta = nil
  if state.CachedPB and type(state.CachedPB.highScore) == "number" and state.CachedPB.highScore > 0 then
    if type(pos) == "number" and type(len) == "number" and len > 0 then
      local expected = state.CachedPB.highScore * (pos / len)
      state.PbDelta = (state.TotalScore or 0) - expected
    end
  end

  perf.End("combat_accum", t0)
end

function M.AvgSync(state)
  if not state or not state.SyncSamples or state.SyncSamples == 0 then return nil end
  return state.SyncSum / state.SyncSamples
end

local MOVE_TAG_FIELDS = { "ActionTag", "GameplayTag", "Tag", "Name", "ActionName" }

--[[ ---- per-move score breakdown (read at song end) ----
  CombatActionScores is a TMap<action, score> on the score component's ScoreBreakdown.
  Confirmed iterable via :ForEach on this UE4SS build (keys/values arrive wrapped, so
  :get() each). Returns a list sorted by score desc: { {move=<raw key str>, score=n}, ... }. --]]
local function moveKeyName(key)
  if key == nil then return nil end
  if type(key) == "string" or type(key) == "number" then return tostring(key) end
  if not is_indexable(key) then return nil end
  -- FGameplayTag.TagName is an FName -> "Family.Action"
  local tagNameObj = safe_field(key, "TagName")
  if tagNameObj and is_indexable(tagNameObj) then
    local n = safe_call1(call_to_string, tagNameObj)
    if type(n) == "string" and n ~= "" and n ~= "None" then return n end
  end
  for i = 1, #MOVE_TAG_FIELDS do
    local x = safe_field(key, MOVE_TAG_FIELDS[i])
    if type(x) == "string" and x ~= "" and x ~= "None" then
      return x
    elseif type(x) == "userdata" and is_indexable(x) then
      local tag = safe_field(x, "TagName")
      if tag and is_indexable(tag) then
        local s = safe_call1(call_to_string, tag)
        if type(s) == "string" and s ~= "" and s ~= "None" then return s end
      end
      local s = safe_call1(call_to_string, x)
      if type(s) == "string" and s ~= "" and s ~= "None" then return s end
    end
  end
  return nil
end

function M.ReadMoveScores()
  local sc = game_handles.GetScoreComponent()
  if not sc then return {} end
  local sb = safe_field(sc, "ScoreBreakdown")
  local map = sb and safe_field(sb, "CombatActionScores")
  if not map then return {} end

  local t0 = perf.Begin()
  local out = {}
  pcall(function()
    map:ForEach(function(k, v)
      local key = is_indexable(k) and safe_call1(call_get_obj_val, k) or nil
      local val = is_indexable(v) and safe_call1(call_get_obj_val, v) or nil
      if type(val) ~= "number" and is_indexable(v) then
        val = tonumber(v)
      end
      if not _diagged then
        _diagged = true
        local rawStr = is_indexable(k) and safe_call1(call_to_string, k) or nil
        local tagField = is_indexable(key) and safe_field(key, "TagName") or nil
        local tagStr = is_indexable(tagField) and safe_call1(call_to_string, tagField) or nil
        log.debug(string.format("[combat] move-key diag: get=%s | k:ToString=%s | TagName=%s",
          tostring(key), tostring(rawStr), tostring(tagStr)))
      end
      if type(val) == "number" then
        local name = moveKeyName(key)
        if not name and is_indexable(k) then
          local s = safe_call1(call_to_string, k)
          if type(s) == "string" and not s:find("Struct") and s ~= "" then name = s end
        end
        out[#out + 1] = { move = name, raw = tostring(key), score = val }
      end
    end)
  end)
  table.sort(out, function(a, b) return a.score > b.score end)
  perf.End("combat_read_moves", t0)
  return out
end

function M.ReadMaxCombo()
  local sc = game_handles.GetScoreComponent()
  if not sc then return nil end
  local mc = safe_call1(call_get_max_combo, sc)
  if type(mc) == "number" then return mc end
  return nil
end

-- The game's own level grade (meta-progression Stars). nil if unavailable (e.g. Infinite Disco).
function M.ReadStars()
  local ps = game_handles.GetPlayerState()
  if not ps then return nil end
  local pd = safe_field(ps, "PlaythroughData")
  if not is_valid(pd) then return nil end
  return safe_call1(call_get_stars, pd)
end

-- Snapshot everything into state at song end (for the results screen + XP).
function M.CaptureFinal(state)
  if not state then return end
  if state.__capturedFinal then return end
  state.__capturedFinal = true

  local snap = M.Poll(nil, true)
  M.Accumulate(state, snap)
  local mc = M.ReadMaxCombo()
  if type(mc) == "number" then state.MaxCombo = mc end
  local fm = M.ReadMoveScores()
  if #fm > 0 then state.MoveScores = fm end
  state.FinalAvgSync = M.AvgSync(state)
  state.FinalPeakSync = state.SyncPeak
  local stars = M.ReadStars()
  if stars ~= nil then
    state.StarsAtEnd = stars
    if type(state.StarsStart) == "number" then
      state.StarsEarned = math.max(0, state.StarsAtEnd - state.StarsStart)
    end
  end
  log.debug(string.format("[combat] final: score=%s maxCombo=%s avgSync=%s peakSync=%s moves=%d",
    tostring(state.TotalScore), tostring(state.MaxCombo),
    state.FinalAvgSync and string.format("%.2f", state.FinalAvgSync) or "nil",
    state.FinalPeakSync and string.format("%.2f", state.FinalPeakSync) or "nil",
    #(state.MoveScores or {})))
end

-- Reset the per-song accumulators (call at song start).
function M.Reset(state)
  if not state then return end
  state.__capturedFinal = false
  state.SyncSamples, state.SyncSum, state.SyncPeak = 0, 0, 0
  state.Combo, state.MaxCombo, state.Multiplier = 0, 0, 1
  state.MoveScores = nil
  state.__moveTick = 0
  state.FinalAvgSync, state.FinalPeakSync = nil, nil
  state.StarsAtEnd, state.StarsEarned = nil, nil
  state.StarsStart = M.ReadStars()

  state.PbDelta = nil
  state.Bpm = nil
end

function M.ClearCache()
  game_handles.ClearAll()
end

function M.RecordHit(state, combo)
  if not state then return end
  state.Combo = combo
  state.MaxCombo = math.max(state.MaxCombo or 0, combo)
end

return M
