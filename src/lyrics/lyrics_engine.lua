--[[ lyrics_engine.lua — holds the active song's parsed lines and resolves the
  current line from a playback time. Pure Lua.

  Uses an advancing cursor (amortized O(1) per tick) and re-seeks if time jumps
  backwards (song restart / seek). The game's GetTimelinePosition freezes on pause
  and resets toward 0 on restart, both of which this handles. --]]
local M = {}

local hud_utils = require("utils.hud_utils")

local lines, count, cursor = {}, 0, 0

-- Attaches optional translation cues onto the already-loaded lines in O(N).
-- Can be called at initial load or lazily if translation display is enabled mid-song.
function M.AttachTranslations(transParsed, opts)
  for i = 1, count do
    local ln = lines[i]
    if ln then
      ln.trans = nil
      ln.subTrans = nil
    end
  end

  local matched, suppressed = 0, 0
  local transLines = transParsed and transParsed.lines or nil
  if not (transLines and #transLines > 0 and count > 0) then
    return 0, 0
  end

  opts = opts or {}
  local maxChars = tonumber(opts.maxChars) or 0
  local minDur   = tonumber(opts.minDur) or 0
  local maxCps   = tonumber(opts.maxCps) or 0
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
          if maxChars > 0 then
            tr = hud_utils.ClipWords(tr, maxChars)
          end
          ln.trans = tr
          matched = matched + 1

          local nextT = (i < count and lines[i + 1] and lines[i + 1].t) or nil
          local dur = (nextT and nextT > ln.t) and (nextT - ln.t) or 5.0
          local chLen = (utf8 and utf8.len and utf8.len(tr)) or #tr
          if (minDur > 0 and dur < minDur) or (maxCps > 0 and dur > 0 and (chLen / dur) > maxCps) then
            ln.subTrans = nil
            suppressed = suppressed + 1
          else
            ln.subTrans = tr
          end
        end
        j = bestK + 1
      end
    end
  end
  return matched, suppressed
end

function M.Load(parsed, transParsed, opts)
  lines = (parsed and parsed.lines) or {}
  count = #lines
  cursor = 0
  return M.AttachTranslations(transParsed, opts)
end

function M.Clear()
  lines, count, cursor = {}, 0, 0
end

function M.HasLyrics()
  return count > 0
end

-- Returns currentText, nextText, currentIndex, transText, nextTransText, subTransText for tSec (seconds).
-- When maxPreviewSec > 0, suppresses nextText if the next line is blank or more than
-- maxPreviewSec away (prevents spoiling upcoming sections across instrumentals/loops).
-- When maxLineSec > 0, hides the active line (and translation) after maxLineSec elapsed
-- with no newer line (clears trailing outro/instrumental lines).
function M.At(tSec, maxPreviewSec, maxLineSec)
  if count == 0 then return nil, nil, 0, "", "", "" end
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
  local subTrans = (curLine and curLine.subTrans) or ""
  if curLine and type(maxLineSec) == "number" and maxLineSec > 0 and (tSec - curLine.t) > maxLineSec then
    cur = nil
    trans = ""
    subTrans = ""
  end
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
  return cur, nxt, cursor, trans, nextTrans, subTrans
end

return M
