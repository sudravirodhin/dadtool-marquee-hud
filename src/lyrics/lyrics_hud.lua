--[[ lyrics_hud.lua — UMG karaoke view. Mirrors imgui/in_game_progress_hud.lua:
  Create() builds the widget once, Update(cur, next) sets the stored TextBlocks.
  A faint subtitle bar (Border) sits bottom-center; it hides during instrumental
  gaps (no current line). White text + outline/shadow for legibility over gameplay. --]]
local M = {}

local umg_factory = require("utils.umg_factory")
local hud_utils = require("utils.hud_utils")
local cfg = require("config")
local perf = require("utils.perf")

M.widget = nil
M.curText = nil
M.transText = nil
M.nextText = nil
M._active = true
M._lastCur, M._lastTrans, M._lastNext = nil, nil, nil
M._vis = nil      -- cached widget visibility — avoids widget:GetVisibility(), which throws on UE4SS v4.0.0
M._transVis = nil -- cached Lyrics_Trans visibility
M._nextVis = nil  -- cached Lyrics_Next visibility
M._opacity = nil

local function call_set_justification(tb, j)
  tb:SetJustification(j)
end

local function call_is_valid(w)
  return w:IsValid()
end

local function call_set_visibility(w, vis)
  w:SetVisibility(vis)
end

local function call_set_slot_padding(tb, pad)
  if not (tb and tb:IsValid()) then return end
  local sl = tb.Slot
  if sl and sl:IsValid() then
    sl:SetPadding(pad)
  end
end

local function set_trans_vis(v)
  if M._transVis == v then return end
  if M.transText and M.transText:IsValid() then
    M._transVis = v
    perf.Count("setVis", 1)
    pcall(call_set_visibility, M.transText, v)
  end
end

local function set_next_vis(v)
  if M._nextVis == v then return end
  if M.nextText and M.nextText:IsValid() then
    M._nextVis = v
    perf.Count("setVis", 1)
    pcall(call_set_visibility, M.nextText, v)
  end
end

function M.Create()
  M.Destroy()
  local hud = umg_factory.CreateHUD("LyricsHUD")
  if not hud then return end

  local canvas = umg_factory.CreateCanvas(hud.WidgetTree, "LyricsCanvas")
  local border = umg_factory.CreateBorder(canvas, "LyricsBorder", {
    brushColor = hud_utils.FLinearColor(0, 0, 0, cfg.LYRICS_BG_ALPHA or 0.52),
    padding = { Left = 22, Top = 8, Right = 22, Bottom = 8 },
    noAutoAdd = true,
  })
  local vBox = umg_factory.CreateVerticalBox(border, "LyricsVBox")

  local cur = umg_factory.CreateTextBlock(vBox, "Lyrics_Current", {
    size = cfg.LYRICS_FONT_SIZE or 20,
    text = "",
    color = hud_utils.FSlateColor(1, 1, 1, 1),
    shadowOffset = { X = 1.5, Y = 1.5 },
    shadowColor = hud_utils.FLinearColor(0, 0, 0, 1),
    outline = { size = 2, color = hud_utils.FLinearColor(0, 0, 0, 1) },
  })
  local trans = umg_factory.CreateTextBlock(vBox, "Lyrics_Trans", {
    size = cfg.LYRICS_TRANS_FONT_SIZE or 16,
    text = "",
    color = hud_utils.FSlateColor(1.0, 0.94, 0.74, 0.96),
    skew = 0,
    shadowOffset = { X = 1.5, Y = 1.5 },
    shadowColor = hud_utils.FLinearColor(0, 0, 0, 1),
    outline = { size = 2, color = hud_utils.FLinearColor(0, 0, 0, 1) },
  })
  local nxt = umg_factory.CreateTextBlock(vBox, "Lyrics_Next", {
    size = cfg.LYRICS_NEXT_FONT_SIZE or 13,
    text = "",
    color = hud_utils.FSlateColor(1, 1, 1, 0.45),
    shadowOffset = { X = 1, Y = 1 },
    shadowColor = hud_utils.FLinearColor(0, 0, 0, 1),
    outline = { size = 1, color = hud_utils.FLinearColor(0, 0, 0, 1) },
  })
  -- center each line within the bar (ETextJustify::Center = 1)
  pcall(call_set_justification, cur, 1)
  pcall(call_set_justification, trans, 1)
  pcall(call_set_justification, nxt, 1)
  local rowPad = { Left = 0, Top = 3, Right = 0, Bottom = 0 }
  pcall(call_set_slot_padding, trans, rowPad)
  pcall(call_set_slot_padding, nxt, rowPad)
  if trans and trans:IsValid() then
    pcall(call_set_visibility, trans, hud_utils.Visibility.COLLAPSED)
  end
  if nxt and nxt:IsValid() then
    pcall(call_set_visibility, nxt, hud_utils.Visibility.COLLAPSED)
  end

  M.curText, M.transText, M.nextText = cur, trans, nxt
  M._lastTrans, M._lastNext = "", ""
  M._transVis = hud_utils.Visibility.COLLAPSED
  M._nextVis  = hud_utils.Visibility.COLLAPSED
  umg_factory.ApplyAlignment(canvas, border, cfg.LYRICS_ALIGNMENT or "bottom",
    { X = cfg.LYRICS_POS_X or 0, Y = cfg.LYRICS_POS_Y or -70 })

  hud.Visibility = hud_utils.Visibility.HIDDEN
  M._vis = hud_utils.Visibility.HIDDEN
  M._opacity = 1
  hud:AddToViewport(998)
  M.widget = hud
end

local function call_remove_from_parent(w)
  if w:IsValid() then
    w:RemoveFromParent()
  end
end

local function call_set_text(tb, fText)
  tb:SetText(fText)
end

local function call_set_render_opacity(w, opacity)
  w:SetRenderOpacity(opacity)
end

local function call_is_in_viewport(w)
  return w:IsInViewport()
end

function M.SetVisibility(v)
  if not M.widget or not M.widget:IsValid() then return end
  if M._vis == v then return end
  M._vis = v
  perf.Count("setVis", 1)
  pcall(call_set_visibility, M.widget, v)
end

function M.Hide()
  set_trans_vis(hud_utils.Visibility.COLLAPSED)
  set_next_vis(hud_utils.Visibility.COLLAPSED)
  M._lastTrans, M._lastNext = "", ""
  M.SetVisibility(hud_utils.Visibility.HIDDEN)
end

-- Remove the karaoke bar from the viewport entirely (used between songs and when a
-- song has no lyrics) so nothing lingers/draws when there's nothing to show.
function M.Destroy()
  if M.widget and M.widget:IsValid() then
    pcall(call_remove_from_parent, M.widget)
  end
  M.widget = nil
  M.curText = nil
  M.transText = nil
  M.nextText = nil
  M._lastCur, M._lastTrans, M._lastNext = nil, nil, nil
  M._vis = nil
  M._transVis = nil
  M._nextVis = nil
  M._opacity = nil
end

function M.SetActive(on)
  M._active = on and true or false
  if not M._active then M.Hide() end
end

local function update_cur_text(cur)
  if M.curText:IsValid() then
    perf.Count("setText", 1)
    M.curText:SetText(umg_factory.ToFText(cur))
    M.curText:SetVisibility(hud_utils.Visibility.VISIBLE)
  end
end

local function update_next_text(nxt)
  if not (M.nextText and M.nextText:IsValid()) then return end
  if nxt ~= "" then
    perf.Count("setText", 1)
    M.nextText:SetText(umg_factory.ToFText(nxt))
    set_next_vis(hud_utils.Visibility.VISIBLE)
  else
    set_next_vis(hud_utils.Visibility.COLLAPSED)
  end
end

local function update_trans_text(trans)
  if not (M.transText and M.transText:IsValid()) then return end
  if trans ~= "" then
    perf.Count("setText", 1)
    M.transText:SetText(umg_factory.ToFText(trans))
    set_trans_vis(hud_utils.Visibility.VISIBLE)
  else
    set_trans_vis(hud_utils.Visibility.COLLAPSED)
  end
end

function M.Update(currentText, nextText, transText)
  if not M._active then return end
  if not M.widget or not M.widget:IsValid() then return end
  if not (M.curText and M.nextText) then return end

  local cur = currentText or ""
  -- nothing to show (intro / instrumental gap) -> just hide; no text churn
  if cur == "" then
    M.SetVisibility(hud_utils.Visibility.HIDDEN)
    return
  end

  local t0 = perf.Begin()
  local nxt = nextText or ""
  local trans = transText or ""
  if cur ~= M._lastCur then
    pcall(update_cur_text, cur)
    M._lastCur = cur
  end
  if trans ~= M._lastTrans then
    pcall(update_trans_text, trans)
    M._lastTrans = trans
  end
  if nxt ~= M._lastNext then
    pcall(update_next_text, nxt)
    M._lastNext = nxt
  end
  M.SetVisibility(hud_utils.Visibility.HITTESTINVISIBLE)
  perf.End("lyrics_draw", t0)
end

function M.SetOpacity(alpha)
  if not M.widget or not M.widget:IsValid() then return end
  if M._opacity == alpha then return end
  M._opacity = alpha
  perf.Count("setOpacity", 1)
  pcall(call_set_render_opacity, M.widget, alpha)
end

local function show_notice_cur(text)
  if M.curText and M.curText:IsValid() then
    perf.Count("setText", 1)
    M.curText:SetText(umg_factory.ToFText(text or ""))
    M.curText:SetVisibility(hud_utils.Visibility.VISIBLE)
  end
end

-- Show a transient message on the bar (e.g. "lyrics not found"); the fade is driven
-- externally by the handler via SetOpacity().
function M.ShowNotice(text)
  if not M.widget or not M.widget:IsValid() then return end
  if not (M.curText and M.nextText) then return end
  M.SetOpacity(1)
  pcall(show_notice_cur, text)
  set_trans_vis(hud_utils.Visibility.COLLAPSED)
  set_next_vis(hud_utils.Visibility.COLLAPSED)
  M._lastCur, M._lastTrans, M._lastNext = nil, "", ""
  M.SetVisibility(hud_utils.Visibility.HITTESTINVISIBLE)
end

function M.IsAlive()
  if not M.widget or M._vis == nil then return false end
  local ok, valid = pcall(call_is_valid, M.widget)
  return ok and valid == true
end

function M.IsValid()
  local ok = M.widget and M.widget:IsValid()
  if ok then
    local okk, inView = pcall(call_is_in_viewport, M.widget)
    if okk and not inView then return false end
  end
  return ok
end

return M
