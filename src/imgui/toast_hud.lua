--[[ toast_hud.lua — Lightweight, reusable queued top-right toast banner for unlocks,
  achievements, milestones, and first-time built-in song clears.
  Zero idle overhead: O(1) early exit in Tick() when queue is empty. --]]
local M = {}

local umg_factory = require("utils.umg_factory")
local hud_utils = require("utils.hud_utils")
local perf = require("utils.perf")

local PRIMARY_FONT = "/Game/Pagoda/UI/Fonts/Primary_Font.Primary_Font"

local HOLD_TICKS = 70   -- 3.5s at 50ms scheduler
local FADE_TICKS = 16   -- 0.8s smooth fade-out
local GAP_TICKS  = 5    -- 0.25s pause between queued toasts
local MAX_QUEUE  = 8

local KIND_COLORS = {
	achievement = hud_utils.FSlateColor(1, 0.85, 0.2, 1),
	unlock      = hud_utils.FSlateColor(0.35, 1, 0.55, 1),
	song        = hud_utils.FSlateColor(0.35, 1, 0.55, 1),
	progress    = hud_utils.FSlateColor(0.25, 0.9, 1, 1),
	milestone   = hud_utils.FSlateColor(0.25, 0.9, 1, 1),
}
local DEFAULT_TITLE_COLOR = KIND_COLORS.progress
local BODY_COLOR = hud_utils.FSlateColor(1, 1, 1, 0.95)

M.widget     = nil
M.titleText  = nil
M.bodyText   = nil
M._vis       = nil
M._opacity   = nil
M._lastTitle = nil
M._lastBody  = nil
M._lastKind  = nil

M._queue     = {}
M._active    = nil
M._ticksLeft = 0
M._gapTicks  = 0

local function call_is_valid(w) return w:IsValid() end
local function call_is_in_viewport(w) return w:IsInViewport() end
local function call_remove_from_parent(w) if w:IsValid() then w:RemoveFromParent() end end
local function call_set_visibility(w, vis) w:SetVisibility(vis) end
local function call_set_render_opacity(w, op) w:SetRenderOpacity(op) end
local function call_set_text(tb, ft) tb:SetText(ft) end
local function call_set_color(tb, col) tb:SetColorAndOpacity(col) end

local function is_valid(obj)
	if not obj then return false end
	local ok, res = pcall(call_is_valid, obj)
	return ok and res == true
end

local function createWidget()
	M.Destroy()
	local hud = umg_factory.CreateHUD("MarqueeToastHUD")
	if not hud or not is_valid(hud) then return false end

	local canvas = umg_factory.CreateCanvas(hud.WidgetTree, "ToastCanvas")
	local border = umg_factory.CreateBorder(canvas, "ToastBorder", {
		brushColor = hud_utils.FLinearColor(0.04, 0.06, 0.1, 0.86),
		padding = { Left = 18, Top = 10, Right = 18, Bottom = 10 },
		noAutoAdd = true,
	})
	local vBox = umg_factory.CreateVerticalBox(border, "ToastVBox")

	M.titleText = umg_factory.CreateTextBlock(vBox, "ToastTitle", {
		size = 11,
		text = "",
		color = DEFAULT_TITLE_COLOR,
		fontPath = PRIMARY_FONT,
		shadowOffset = { X = 1, Y = 1 },
		shadowColor = hud_utils.FLinearColor(0, 0, 0, 1),
	})
	M.bodyText = umg_factory.CreateTextBlock(vBox, "ToastBody", {
		size = 13,
		text = "",
		color = BODY_COLOR,
		shadowOffset = { X = 1, Y = 1 },
		shadowColor = hud_utils.FLinearColor(0, 0, 0, 1),
	})

	umg_factory.ApplyAlignment(canvas, border, "topright", { X = -24, Y = 24 })

	hud.Visibility = hud_utils.Visibility.HIDDEN
	M._vis = hud_utils.Visibility.HIDDEN
	M._opacity = 1
	hud:AddToViewport(1003)
	M.widget = hud
	return true
end

local function ensureCreated()
	if is_valid(M.widget) and is_valid(M.titleText) and is_valid(M.bodyText) then
		local okV, inView = pcall(call_is_in_viewport, M.widget)
		if okV and inView == true then
			return true
		end
	end
	return createWidget()
end

local function setVisibility(v)
	if not is_valid(M.widget) then return end
	if M._vis == v then return end
	M._vis = v
	perf.Count("setVis", 1)
	pcall(call_set_visibility, M.widget, v)
end

local function setOpacity(alpha)
	if not is_valid(M.widget) then return end
	if M._opacity == alpha then return end
	M._opacity = alpha
	perf.Count("setOpacity", 1)
	pcall(call_set_render_opacity, M.widget, alpha)
end

local function showToast(toast)
	if not toast then return false end
	if not ensureCreated() then return false end

	local kind  = toast.kind or "progress"
	local title = tostring(toast.title or "")
	local body  = tostring(toast.body or "")

	if kind ~= M._lastKind and is_valid(M.titleText) then
		local col = KIND_COLORS[kind] or DEFAULT_TITLE_COLOR
		pcall(call_set_color, M.titleText, col)
		M._lastKind = kind
	end
	if title ~= M._lastTitle and is_valid(M.titleText) then
		perf.Count("setText", 1)
		pcall(call_set_text, M.titleText, umg_factory.ToFText(title))
		M._lastTitle = title
	end
	if body ~= M._lastBody and is_valid(M.bodyText) then
		perf.Count("setText", 1)
		pcall(call_set_text, M.bodyText, umg_factory.ToFText(body))
		M._lastBody = body
	end

	setOpacity(1)
	setVisibility(hud_utils.Visibility.HITTESTINVISIBLE)
	M._active = toast
	M._ticksLeft = HOLD_TICKS + FADE_TICKS
	return true
end

function M.Hide()
	setVisibility(hud_utils.Visibility.HIDDEN)
end

function M.Destroy()
	if is_valid(M.widget) then
		pcall(call_remove_from_parent, M.widget)
	end
	M.widget     = nil
	M.titleText  = nil
	M.bodyText   = nil
	M._vis       = nil
	M._opacity   = nil
	M._lastTitle = nil
	M._lastBody  = nil
	M._lastKind  = nil
end

function M.OnWorldChanged()
	M.Destroy()
	M._active    = nil
	M._ticksLeft = 0
	M._gapTicks  = 0
end

function M.Push(toast)
	if type(toast) ~= "table" then return end
	if not toast.title and not toast.body then return end
	if #M._queue >= MAX_QUEUE then return end
	M._queue[#M._queue + 1] = toast
end

function M.Tick()
	-- O(1) idle early exit: zero allocations or engine calls when nothing is queued/showing
	if not M._active and #M._queue == 0 and M._gapTicks <= 0 then
		return
	end

	if M._active then
		M._ticksLeft = M._ticksLeft - 1
		if M._ticksLeft <= 0 then
			M.Hide()
			setOpacity(1)
			M._active = nil
			M._ticksLeft = 0
			if #M._queue > 0 then
				M._gapTicks = GAP_TICKS
			end
		elseif M._ticksLeft < FADE_TICKS then
			setOpacity(M._ticksLeft / FADE_TICKS)
		end
		return
	end

	if M._gapTicks > 0 then
		M._gapTicks = M._gapTicks - 1
		return
	end

	if #M._queue > 0 then
		if ensureCreated() then
			local nxt = table.remove(M._queue, 1)
			showToast(nxt)
		end
	end
end

return M
