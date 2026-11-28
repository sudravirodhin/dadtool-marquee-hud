local M = {}
local umg_factory = require("utils.umg_factory")
local hud_utils = require("utils.hud_utils")
local cfg = require("config")

M.statusIndicatorWidget = nil
M.statusIndicatorValue = nil

function M.Create()
	M.Destroy()
	local hud = umg_factory.CreateHUD("ModStatusHUD")
	if not hud then
		return
	end

	local canvas = umg_factory.CreateCanvas(hud.WidgetTree, "ModStatusCanvas")
	local border = umg_factory.CreateBorder(canvas, "StatusBorder", {
		padding = { Left = 8, Top = 2, Right = 8, Bottom = 2 },
		brushColor = hud_utils.FLinearColor(0, 0, 0, 0.22),
		noAutoAdd = true,
	})
	local vBox = umg_factory.CreateVerticalBox(border, "StatusVBox")

	local hBox = umg_factory.CreateHorizontalBox(vBox, "StatusHBox")

	umg_factory.CreateTextBlock(hBox, "StatusLabel", {
		size = 9,
		text = "♪ Marquee ",
		color = hud_utils.FSlateColor(1, 1, 1, 0.45),
	})

	M.statusIndicatorValue = umg_factory.CreateTextBlock(hBox, "StatusValue", {
		size = 9,
		text = "ON",
		color = hud_utils.FSlateColor(0.4, 1, 0.6, 0.7),
	})

	umg_factory.CreateTextBlock(vBox, "StatusVersion", {
		size = 7,
		text = string.format("v%s  /  UE4SS %s", cfg.MARQUEE_VERSION or "?", cfg.UE4SS_VERSION or "?"),
		color = hud_utils.FSlateColor(1, 1, 1, 0.3),
	})

	M.statusLevel = umg_factory.CreateTextBlock(vBox, "StatusLevel", {
		size = 10,
		text = "",
		color = hud_utils.FSlateColor(1, 1, 1, 0.9),
	})

	-- hub-only hint (this badge only shows in The Encore / DiveBar) pointing at the F6 stats panel
	umg_factory.CreateTextBlock(vBox, "StatsHint", {
		size = 8,
		text = "press F6 for stats",
		color = hud_utils.FSlateColor(0.55, 0.85, 1, 0.6),
	})

	umg_factory.ApplyAlignment(canvas, border, "bottomright")

	hud.Visibility = hud_utils.Visibility.HITTESTINVISIBLE
	M._cachedVis = hud_utils.Visibility.HITTESTINVISIBLE
	M._lastLevelText = nil
	M._lastLevelRgbKey = nil
	M._lastStatus = nil
	hud:AddToViewport(999)
	M.statusIndicatorWidget = hud
end

local function call_is_valid(obj) return obj:IsValid() end
local function call_set_vis(obj, v) obj:SetVisibility(v) end
local function call_remove(obj) if obj:IsValid() then obj:RemoveFromParent() end end
local function call_is_in_viewport(obj) return obj:IsInViewport() end
local function call_set_text_color(tb, txt, col)
	if txt ~= nil then tb:SetText(umg_factory.ToFText(txt)) end
	if col ~= nil then tb:SetColorAndOpacity(col) end
end

local COL_ON  = hud_utils.FSlateColor(0.4, 1, 0.6, 0.7)
local COL_OFF = hud_utils.FSlateColor(1, 0.4, 0.4, 0.7)
local TXT_ON  = "ON"
local TXT_OFF = "OFF"

function M.SetVisibility(v)
	if not M.statusIndicatorWidget or not M.statusIndicatorWidget:IsValid() then return end
	if M._cachedVis == v then return end
	pcall(call_set_vis, M.statusIndicatorWidget, v)
	M._cachedVis = v
end

-- Remove the badge from the viewport entirely (used when leaving the hub world).
function M.Destroy()
	if M.statusIndicatorWidget then
		pcall(call_remove, M.statusIndicatorWidget)
	end
	M.statusIndicatorWidget = nil
	M.statusIndicatorValue = nil
	M.statusLevel = nil
	M._cachedVis = nil
	M._lastLevelText = nil
	M._lastLevelRgbKey = nil
	M._lastStatus = nil
end

-- show the current level + title, colored by tier
function M.SetLevel(text, rgb)
	if not M.statusLevel or not M.statusLevel:IsValid() then return end
	local t = text or ""
	local rk = rgb and string.format("%.2f,%.2f,%.2f", rgb[1], rgb[2], rgb[3]) or nil
	if M._lastLevelText == t and M._lastLevelRgbKey == rk then return end
	local col = (rk ~= M._lastLevelRgbKey and rgb) and hud_utils.FSlateColor(rgb[1], rgb[2], rgb[3], 0.95) or nil
	local txt = (t ~= M._lastLevelText) and t or nil
	pcall(call_set_text_color, M.statusLevel, txt, col)
	M._lastLevelText = t
	if rk then M._lastLevelRgbKey = rk end
end

function M.SetStatus(isOn)
	if not M.statusIndicatorValue or not M.statusIndicatorValue:IsValid() then
		return
	end
	local state = isOn and true or false
	if M._lastStatus == state then return end
	pcall(call_set_text_color, M.statusIndicatorValue, state and TXT_ON or TXT_OFF, state and COL_ON or COL_OFF)
	M._lastStatus = state
end

function M.IsAlive()
	if not M.statusIndicatorWidget then return false end
	local ok, valid = pcall(call_is_valid, M.statusIndicatorWidget)
	return ok and valid == true
end

function M.IsValid()
	local isValid = M.statusIndicatorWidget and M.statusIndicatorWidget:IsValid()
	if isValid then
		local ok, inView = pcall(call_is_in_viewport, M.statusIndicatorWidget)
		if ok and not inView then
			return false
		end
	end
	return isValid
end

return M
