-- Zero-overhead Hitch Autopsy & performance telemetry for Marquee.
-- When M.Enabled is false (default), every hot-path call returns immediately
-- after checking a single local boolean upvalue (no os.clock, no tables, no strings).

local cfg = require("config")

local M = {}

local LOG_PATH = "./ue4ss/Mods/Marquee/Scripts/data/_hitch_autopsy.log"
local MAX_EVENTS = 64

M.Enabled = (cfg.PERF_DEBUG == true)
M.Verbose = (cfg.PERF_VERBOSE == true)
M.LogPath = LOG_PATH

local enabled = M.Enabled
local verbose = M.Verbose

local _sessionStartMs = 0
local _lastTickEndMs = nil
local _lastTickEndKb = nil
local _lastTickWasSlow = false
local _lastTickState = ""
local _lastWarnConsoleMs = -10000
local _lastHeartbeatMs = 0

local _tickCount = 0
local _totalTickMs = 0
local _maxTickMs = 0
local _slowTickCount = 0
local _maxGapMs = 0
local _hitchGapCount = 0
local _gcDropCount = 0

local _startKb = 0
local _peakKb = 0
local _expectedIntervalMs = tonumber(cfg.TICK_INTERVAL_MS) or 50

-- Stage aggregation: name -> { calls, totalMs, maxMs, slow }
local _stages = {}
local _stageOrder = {}

-- Current tick accumulators (reset without allocating new tables)
local _tickStartMs = 0
local _tickStartKb = 0
local _tickState = ""
local _tickStageMs = {}
local _tickStageUsed = {}

-- Global operation counters
local _counters = {}
local _counterOrder = {}

-- 64-slot ring buffer for hitch / spike autopsy events
local _events = {}
local _eventWriteIdx = 0
local _eventTotal = 0

local function now_ms()
  return os.clock() * 1000.0
end

local function reset_state()
  _sessionStartMs = now_ms()
  _lastTickEndMs = nil
  _lastTickEndKb = nil
  _lastTickWasSlow = false
  _lastTickState = ""
  _lastWarnConsoleMs = _sessionStartMs - 10000
  _lastHeartbeatMs = _sessionStartMs

  _tickCount = 0
  _totalTickMs = 0
  _maxTickMs = 0
  _slowTickCount = 0
  _maxGapMs = 0
  _hitchGapCount = 0
  _gcDropCount = 0

  _startKb = collectgarbage("count")
  _peakKb = _startKb

  _stages = {}
  _stageOrder = {}
  _tickStageMs = {}
  _tickStageUsed = {}
  _counters = {}
  _counterOrder = {}
  _events = {}
  _eventWriteIdx = 0
  _eventTotal = 0
end

if enabled then
  reset_state()
end

local function ensure_stage(name)
  local st = _stages[name]
  if not st then
    st = { calls = 0, totalMs = 0, maxMs = 0, slow = 0 }
    _stages[name] = st
    _stageOrder[#_stageOrder + 1] = name
  end
  return st
end

local function push_event(ev)
  _eventTotal = _eventTotal + 1
  _eventWriteIdx = (_eventWriteIdx % MAX_EVENTS) + 1
  _events[_eventWriteIdx] = ev
end

function M.Reset()
  reset_state()
end

function M.SetEnabled(on, isVerbose)
  local want = (on == true)
  if want and not enabled then
    reset_state()
  end
  enabled = want
  M.Enabled = want
  if isVerbose ~= nil then
    verbose = (isVerbose == true)
  else
    verbose = want or (cfg.PERF_VERBOSE == true)
  end
  M.Verbose = verbose
  _lastTickEndMs = nil
end

function M.Toggle()
  if enabled then
    local path = M.DumpReport("toggle_off")
    M.SetEnabled(false, false)
    print(string.format("[INFO][Marquee] >> Hitch Autopsy OFF (saved -> %s)\n", tostring(path or "none")))
    return false
  else
    M.SetEnabled(true, true)
    print(string.format(
      "[INFO][Marquee] >> Hitch Autopsy ON (tickWarn=%.1fms stageWarn=%.1fms gapWarn=%.1fms | F8=dump F7=off)\n",
      tonumber(cfg.PERF_TICK_WARN_MS) or 6.0,
      tonumber(cfg.PERF_STAGE_WARN_MS) or 3.0,
      tonumber(cfg.PERF_HITCH_GAP_MS) or 95.0
    ))
    return true
  end
end

function M.Count(name, delta)
  if not enabled then return end
  local d = delta or 1
  local cur = _counters[name]
  if cur == nil then
    _counters[name] = d
    _counterOrder[#_counterOrder + 1] = name
  else
    _counters[name] = cur + d
  end
end

function M.Begin()
  if not enabled then return 0 end
  return now_ms()
end

function M.End(name, t0)
  if not enabled or not t0 or t0 == 0 then return 0 end
  local dt = now_ms() - t0
  if dt < 0 then dt = 0 end

  local st = ensure_stage(name)
  st.calls = st.calls + 1
  st.totalMs = st.totalMs + dt
  if dt > st.maxMs then st.maxMs = dt end

  local warnMs = tonumber(cfg.PERF_STAGE_WARN_MS) or 3.0
  if dt >= warnMs then
    st.slow = st.slow + 1
  end

  local prev = _tickStageMs[name]
  if prev == nil then
    _tickStageUsed[#_tickStageUsed + 1] = name
    _tickStageMs[name] = dt
  else
    _tickStageMs[name] = prev + dt
  end

  return dt
end

function M.BeginTick(stateLabel, expectedIntervalMs)
  if not enabled then return end
  _tickStartMs = now_ms()
  _tickStartKb = collectgarbage("count")
  _tickState = stateLabel or "?"
  if expectedIntervalMs then
    _expectedIntervalMs = expectedIntervalMs
  end
  if _tickStartKb > _peakKb then
    _peakKb = _tickStartKb
  end

  -- Clear per-tick stage timings in place without allocating a new table
  for i = 1, #_tickStageUsed do
    _tickStageMs[_tickStageUsed[i]] = 0
  end
end

function M.SetTickState(stateLabel)
  if not enabled then return end
  _tickState = stateLabel or _tickState
end

function M.EndTick()
  if not enabled then return end

  local tEnd = now_ms()
  local kbEnd = collectgarbage("count")
  if kbEnd > _peakKb then _peakKb = kbEnd end

  _tickCount = _tickCount + 1
  local tickMs = tEnd - _tickStartMs
  if tickMs < 0 then tickMs = 0 end
  _totalTickMs = _totalTickMs + tickMs
  if tickMs > _maxTickMs then _maxTickMs = tickMs end

  local tickWarnMs = tonumber(cfg.PERF_TICK_WARN_MS) or 6.0
  local gapWarnMs = tonumber(cfg.PERF_HITCH_GAP_MS) or 95.0
  local isSlowTick = (tickMs >= tickWarnMs)
  if isSlowTick then
    _slowTickCount = _slowTickCount + 1
  end

  local gapMs = 0
  local interGcDropKb = 0
  if _lastTickEndMs ~= nil then
    gapMs = _tickStartMs - _lastTickEndMs
    if gapMs < 0 then gapMs = 0 end
    if gapMs > _maxGapMs then _maxGapMs = gapMs end
    if _lastTickEndKb ~= nil and _tickStartKb < (_lastTickEndKb - 64) then
      interGcDropKb = _lastTickEndKb - _tickStartKb
    end
  end

  local intraGcDropKb = 0
  if kbEnd < (_tickStartKb - 64) then
    intraGcDropKb = _tickStartKb - kbEnd
  end
  if interGcDropKb > 0 or intraGcDropKb > 0 then
    _gcDropCount = _gcDropCount + 1
  end

  local isHitchGap = (_lastTickEndMs ~= nil and gapMs >= gapWarnMs)
  if isHitchGap then
    _hitchGapCount = _hitchGapCount + 1
  end

  if isSlowTick or isHitchGap then
    local topStage = "-"
    local topMs = 0
    for i = 1, #_tickStageUsed do
      local k = _tickStageUsed[i]
      local v = _tickStageMs[k] or 0
      if v > topMs then
        topMs = v
        topStage = k
      end
    end

    local kind, cause
    if isSlowTick and isHitchGap then
      kind = "GAP+SLOW"
    elseif isSlowTick then
      kind = "TICK_SLOW"
    else
      kind = "GT_GAP"
    end

    if isSlowTick then
      cause = string.format("MARQUEE(%s=%.1fms)", topStage, topMs)
    elseif gapMs >= 1500 then
      cause = "ENGINE_LOAD_OR_ALT_TAB"
    elseif _lastTickWasSlow then
      cause = "MARQUEE_PREV_TICK"
    elseif interGcDropKb > 0 or intraGcDropKb > 0 then
      cause = string.format("LUA_GC(-%.0fKB)", math.max(interGcDropKb, intraGcDropKb))
    else
      cause = "ENGINE_OR_UE_GC"
    end

    local relSec = (tEnd - _sessionStartMs) / 1000.0
    local line = string.format(
      "#%05d +%.2fs | %-9s | %-24s | gap=%.1fms (excess=+%.1fms) | tick=%.1fms | top=%s(%.1fms) | kb=%.0f(d=%+.0f) | state=%s",
      _tickCount,
      relSec,
      kind,
      cause,
      gapMs,
      math.max(0, gapMs - _expectedIntervalMs),
      tickMs,
      topStage,
      topMs,
      kbEnd,
      kbEnd - _tickStartKb,
      _tickState ~= "" and _tickState or _lastTickState
    )
    push_event(line)

    if verbose and (tEnd - _lastWarnConsoleMs >= 250) then
      _lastWarnConsoleMs = tEnd
      print("[PERF][Marquee] >> " .. line .. "\n")
    end
  elseif verbose and (tEnd - _lastHeartbeatMs >= 10000) then
    _lastHeartbeatMs = tEnd
    local avgTick = _tickCount > 0 and (_totalTickMs / _tickCount) or 0
    print(string.format(
      "[PERF][Marquee] >> Heartbeat: ticks=%d avg=%.2fms maxTick=%.1fms maxGap=%.1fms slow=%d gaps=%d luaMem=%.0fKB findAllOf=%d setText=%d\n",
      _tickCount, avgTick, _maxTickMs, _maxGapMs, _slowTickCount, _hitchGapCount, kbEnd,
      _counters.findAllOf or 0, _counters.setText or 0
    ))
  end

  _lastTickEndMs = tEnd
  _lastTickEndKb = kbEnd
  _lastTickWasSlow = isSlowTick
  _lastTickState = _tickState
end

function M.DumpReport(reason)
  local tNow = now_ms()
  local curKb = collectgarbage("count")
  local elapsedSec = math.max(0.001, (tNow - _sessionStartMs) / 1000.0)
  local avgTick = _tickCount > 0 and (_totalTickMs / _tickCount) or 0

  local lines = {}
  local n = 0
  local function add(s)
    n = n + 1
    lines[n] = s
  end

  add("=== MARQUEE HITCH AUTOPSY REPORT ===")
  add(string.format("Version:      %s (UE4SS %s)", tostring(cfg.MARQUEE_VERSION), tostring(cfg.UE4SS_VERSION)))
  add(string.format("Timestamp:    %s", os.date("%Y-%m-%d %H:%M:%S")))
  add(string.format("Reason:       %s", tostring(reason or "manual")))
  add(string.format("Enabled:      %s | Verbose: %s | ExpectedTick: %dms",
    tostring(enabled), tostring(verbose), _expectedIntervalMs))
  add(string.format("Elapsed:      %.2fs | Ticks: %d (%.1f/s)",
    elapsedSec, _tickCount, _tickCount / elapsedSec))
  add(string.format("TickCost:     avg=%.3fms | total=%.1fms | max=%.1fms | slow(>=%.1fms)=%d",
    avgTick, _totalTickMs, _maxTickMs, tonumber(cfg.PERF_TICK_WARN_MS) or 6.0, _slowTickCount))
  add(string.format("MainThread:   maxGap=%.1fms | hitchGaps(>=%.1fms)=%d | majorGCDrops=%d",
    _maxGapMs, tonumber(cfg.PERF_HITCH_GAP_MS) or 95.0, _hitchGapCount, _gcDropCount))
  add(string.format("LuaMemory:    start=%.0fKB | now=%.0fKB | peak=%.0fKB | delta=%+.0fKB",
    _startKb, curKb, _peakKb, curKb - _startKb))
  add("")

  add("--- Operation Counters ---")
  if #_counterOrder == 0 then
    add("  (none recorded)")
  else
    local sortedC = {}
    for i = 1, #_counterOrder do sortedC[i] = _counterOrder[i] end
    table.sort(sortedC)
    for i = 1, #sortedC do
      local k = sortedC[i]
      local v = _counters[k] or 0
      add(string.format("  %-18s : %8d  (%.2f/s)", k, v, v / elapsedSec))
    end
  end
  add("")

  add("--- Stage Breakdown ---")
  if #_stageOrder == 0 then
    add("  (none recorded)")
  else
    add(string.format("  %-18s | %7s | %9s | %7s | %7s | %5s",
      "Stage", "Calls", "TotalMs", "AvgMs", "MaxMs", "Slows"))
    local sortedS = {}
    for i = 1, #_stageOrder do sortedS[i] = _stageOrder[i] end
    table.sort(sortedS, function(a, b)
      return (_stages[a].totalMs or 0) > (_stages[b].totalMs or 0)
    end)
    for i = 1, #sortedS do
      local k = sortedS[i]
      local st = _stages[k]
      local avg = st.calls > 0 and (st.totalMs / st.calls) or 0
      add(string.format("  %-18s | %7d | %9.2f | %7.3f | %7.1f | %5d",
        k, st.calls, st.totalMs, avg, st.maxMs, st.slow))
    end
  end
  add("")

  add(string.format("--- Hitch / Slow Events (showing last %d of %d) ---",
    math.min(_eventTotal, MAX_EVENTS), _eventTotal))
  if _eventTotal == 0 then
    add("  (zero hitches detected!)")
  else
    local count = math.min(_eventTotal, MAX_EVENTS)
    local startIdx = (_eventTotal <= MAX_EVENTS) and 1 or ((_eventWriteIdx % MAX_EVENTS) + 1)
    for i = 0, count - 1 do
      local idx = ((startIdx - 1 + i) % MAX_EVENTS) + 1
      if _events[idx] then
        add("  " .. _events[idx])
      end
    end
  end
  add("=== END REPORT ===")

  local payload = table.concat(lines, "\n") .. "\n"
  local f = io.open(LOG_PATH, "wb")
  if f then
    f:write(payload)
    f:close()
    print(string.format(
      "[INFO][Marquee] >> Hitch autopsy saved (%s): ticks=%d avg=%.2fms maxTick=%.1fms maxGap=%.1fms hitches=%d -> %s\n",
      tostring(reason or "manual"), _tickCount, avgTick, _maxTickMs, _maxGapMs, _eventTotal, LOG_PATH
    ))
    return LOG_PATH
  else
    print(string.format("[WARN][Marquee] >> Failed to write hitch autopsy log: %s\n", LOG_PATH))
    return nil
  end
end

return M
