--[[ in_game_progress_hud.lua — the live in-game panel.
  Shows the game's OWN signals, polled (no hooks): Combo · Score · Sync% · ×Mult.
  Sync% is the rhythm gauge (MusicSyncMeter / max) — the DaD-native "how perfect am I". --]]
local M = {}
local cfg = require("config")
local hud_utils = require("utils.hud_utils")
local umg_factory = require("utils.umg_factory")
local perf = require("utils.perf")

M.progressWidget = nil
M.borderWidget = nil
M.controls = {}
M._lastText = {}
M._lastColor = {}

local COL_WHITE = hud_utils.FSlateColor(1, 1, 1, 0.9)
local COL_MUTED = hud_utils.FSlateColor(1, 1, 1, 0.5)
local COL_POS   = hud_utils.FSlateColor(0.1, 1, 0.1, 0.9)
local COL_NEG   = hud_utils.FSlateColor(1, 0.2, 0.2, 0.9)

local function call_is_valid(obj)
	return obj:IsValid()
end

function M.Create()
	M.Destroy()
	local hud = umg_factory.CreateHUD("InGameProgressHUD")
	if not hud then return end

	local canvas = umg_factory.CreateCanvas(hud.WidgetTree, "InGameProgressCanvas")
	local border = umg_factory.CreateBorder(canvas, "InGameProgressBorder", { noAutoAdd = true })
	M.borderWidget = border
	local vBox = umg_factory.CreateVerticalBox(border, "StatsVerticalBox")

	local function row(label, key, valColor)
		local hBox = umg_factory.CreateHorizontalBox(vBox, "HBox_" .. key)
		umg_factory.CreateTextBlock(hBox, "Lbl_" .. key, {
			size = 11, text = label, skew = 0.176,
			shadowOffset = { X = 0.2, Y = 0.2 }, shadowColor = hud_utils.FLinearColor(0, 0, 0, 1),
		})
		M.controls[key] = umg_factory.CreateTextBlock(hBox, "Val_" .. key, {
			size = 11, text = "—", color = valColor or COL_WHITE,
		})
		M._lastText[key] = "—"
		M._lastColor[key] = valColor and "custom" or "white"
	end

	-- Setup HUD elements aligned to 6-character labels for perfect spacing
	row("BPM   ", "bpm")
	row("PB    ", "pb")
	row("Delta ", "pb_delta")

	umg_factory.ApplyAlignment(canvas, border, cfg.HUD_MAIN_ALLIGNMENT or "topright",
		{ X = cfg.HUD_POS_X or -25, Y = cfg.HUD_POS_Y or 95 })

	hud.Visibility = hud_utils.Visibility.HIDDEN
	M._cachedVisibility = hud_utils.Visibility.HIDDEN
	hud:AddToViewport(999)
	M.progressWidget = hud
end

local function call_set_text(textBlock, fText)
	textBlock:SetText(fText)
end

local function call_set_color(textBlock, color)
	textBlock:SetColorAndOpacity(color)
end

local function call_remove_from_parent(widget)
	if widget:IsValid() then
		widget:RemoveFromParent()
	end
end

local function call_set_visibility(widget, vis)
	widget:SetVisibility(vis)
end

local function call_is_in_viewport(widget)
	return widget:IsInViewport()
end

local function set_widget_val(key, text, colorKey, colorObj)
	local textChanged = (M._lastText[key] ~= text)
	local colorChanged = (colorKey ~= nil and M._lastColor[key] ~= colorKey)
	if not textChanged and not colorChanged then return end

	local c = M.controls[key]
	if c and c:IsValid() then
		if textChanged then
			local fText = umg_factory.ToFText(text)
			perf.Count("setText", 1)
			pcall(call_set_text, c, fText)
			M._lastText[key] = text
		end
		if colorChanged and colorObj then
			pcall(call_set_color, c, colorObj)
			M._lastColor[key] = colorKey
		end
	end
end

function M.Update(state)
	if not M.progressWidget or not M.progressWidget:IsValid() then return end
	if not M.controls then return end
	local t0 = perf.Begin()

	-- 1. Song BPM (Tempo)
	if state and type(state.Bpm) == "number" and state.Bpm > 0 then
		set_widget_val("bpm", string.format("%d", math.floor(state.Bpm + 0.5)), "white", COL_WHITE)
	else
		set_widget_val("bpm", "—", "muted", COL_MUTED)
	end

	-- 2. PB to beat
	if state and state.CachedPB and state.CachedPB.highScore and state.CachedPB.highScore > 0 then
		set_widget_val("pb", hud_utils.Abbrev(state.CachedPB.highScore), "white", COL_WHITE)
	else
		set_widget_val("pb", "—", "muted", COL_MUTED)
	end

	-- 3. Live PB Delta (ghost tracker)
	if state and type(state.PbDelta) == "number" then
		local d = state.PbDelta
		local prefix = d >= 0 and "+" or ""
		local colorKey = d >= 0 and "pos" or "neg"
		local colorObj = d >= 0 and COL_POS or COL_NEG
		set_widget_val("pb_delta", string.format("%s%s", prefix, hud_utils.Commafy(math.floor(d + 0.5))), colorKey, colorObj)
	else
		set_widget_val("pb_delta", "—", "muted", COL_MUTED)
	end

	perf.End("hud_draw", t0)
end

-- Remove the stats panel from the viewport entirely (used when leaving gameplay).
function M.Destroy()
	if M.progressWidget and M.progressWidget:IsValid() then
		pcall(call_remove_from_parent, M.progressWidget)
	end
	M.progressWidget = nil
	M.borderWidget = nil
	M.controls = {}
	M._lastText = {}
	M._lastColor = {}
	M._cachedVisibility = nil
end

function M.SetVisibility(visibility)
	if not M.progressWidget or not M.progressWidget:IsValid() then return end
	if M._cachedVisibility == visibility then return end
	perf.Count("setVis", 1)
	pcall(call_set_visibility, M.progressWidget, visibility)
	M._cachedVisibility = visibility
end

function M.Toggle()
	if not M.progressWidget or not M.progressWidget:IsValid() then return false end
	local current = M._cachedVisibility or hud_utils.Visibility.HIDDEN
	local nextVisibility = (
		current == hud_utils.Visibility.HITTESTINVISIBLE and hud_utils.Visibility.HIDDEN
		or hud_utils.Visibility.HITTESTINVISIBLE
	)
	M.SetVisibility(nextVisibility)
	return nextVisibility == hud_utils.Visibility.HITTESTINVISIBLE
end

function M.IsAlive()
	if not M.progressWidget or M._cachedVisibility == nil then return false end
	local ok, valid = pcall(call_is_valid, M.progressWidget)
	return ok and valid == true
end

function M.IsValid()
	local isValid = M.progressWidget and M.progressWidget:IsValid()
	if isValid then
		local ok, inView = pcall(call_is_in_viewport, M.progressWidget)
		if ok and not inView then return false end
	end
	return isValid
end

return M
