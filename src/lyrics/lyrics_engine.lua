--[[ lyrics_engine.lua — holds the active song's parsed lines and resolves the
  current line from a playback time. Pure Lua.

  Uses an advancing cursor (amortized O(1) per tick) and re-seeks if time jumps
  backwards (song restart / seek). The game's GetTimelinePosition freezes on pause
  and resets toward 0 on restart, both of which this handles. --]]
local M = {}

local lines, count, cursor = {}, 0, 0

function M.Load(parsed, transParsed)
  lines = (parsed and parsed.lines) or {}
  count = #lines
  cursor = 0

  for i = 1, count do
    if lines[i] then lines[i].trans = nil end
  end

  local matched = 0
  local transLines = transParsed and transParsed.lines or nil
  if transLines and #transLines > 0 and count > 0 then
    local tCount, j = #transLines, 1
    local EPS = 0.080001
    for i = 1, count do
      local ln = lines[i]
      if ln and ln.text and ln.text ~= "" then
        while j <= tCount and transLines[j].t < ln.t - EPS do
          j = j + 1
        end
        local bestK, bestDiff = nil, 0
        local k = j
        while k <= tCount and transLines[k].t <= ln.t + EPS do
          local diff = math.abs(transLines[k].t - ln.t)
          if not bestK or diff < bestDiff then
            bestK, bestDiff = k, diff
          end
          k = k + 1
        end
        if bestK then
          local tr = transLines[bestK].text
          if tr and tr ~= "" and tr:lower() ~= ln.text:lower() then
            ln.trans = tr
            matched = matched + 1
          end
          j = bestK + 1
        end
      end
    end
  end
  return matched
end

function M.Clear()
  lines, count, cursor = {}, 0, 0
end

function M.HasLyrics()
  return count > 0
end

-- Returns currentText, nextText, currentIndex, transText, nextTransText for tSec (seconds).
-- When maxPreviewSec > 0, suppresses nextText if the next line is blank or more than
-- maxPreviewSec away (prevents spoiling upcoming sections across instrumentals/loops).
function M.At(tSec, maxPreviewSec)
  if count == 0 then return nil, nil, 0, "", "" end
  tSec = tSec or 0

  -- backwards jump (restart/seek) -> re-seek from the start
  if cursor > 0 and lines[cursor] and lines[cursor].t > tSec then
    cursor = 0
  end
  -- advance while the next line has already started
  while cursor < count and lines[cursor + 1].t <= tSec do
    cursor = cursor + 1
  end

  local curLine = (cursor >= 1) and lines[cursor] or nil
  local cur = curLine and curLine.text or nil
  local trans = (curLine and curLine.trans) or ""
  local nxt, nextTrans = "", ""
  if cursor < count then
    local nextLine = lines[cursor + 1]
    if nextLine and nextLine.text and nextLine.text ~= "" then
      if type(maxPreviewSec) ~= "number" or maxPreviewSec <= 0 or (nextLine.t - tSec) <= maxPreviewSec then
        nxt = nextLine.text
        nextTrans = nextLine.trans or ""
      end
    end
  end
  return cur, nxt, cursor, trans, nextTrans
end

return M
