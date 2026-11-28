local M = {}
local UEHelpers = require("UEHelpers")
local helpers = require("utils.hud_utils")
local perf = require("utils.perf")

-- Caches for UMG Classes and Fonts
local C = {
	UserWidget = nil,
	WidgetTree = nil,
	CanvasPanel = nil,
	Border = nil,
	TextBlock = nil,
	VerticalBox = nil,
	HorizontalBox = nil,
	KTextLib = nil,
	Fonts = {},
	EmptyText = nil,
	ClassesReady = false,
}

local function call_is_valid(obj)
	return obj:IsValid()
end

local function is_valid(obj)
	if not obj then return false end
	local ok, res = pcall(call_is_valid, obj)
	return ok and res == true
end

local function cached_find_class(field, path)
	local existing = C[field]
	if is_valid(existing) then return existing end
	perf.Count("staticFind", 1)
	local found = StaticFindObject(path)
	C[field] = found
	return found
end

local function InitCaches()
	if not C.ClassesReady then
		cached_find_class("UserWidget", "/Script/UMG.UserWidget")
		cached_find_class("WidgetTree", "/Script/UMG.WidgetTree")
		cached_find_class("CanvasPanel", "/Script/UMG.CanvasPanel")
		cached_find_class("Border", "/Script/UMG.Border")
		cached_find_class("TextBlock", "/Script/UMG.TextBlock")
		cached_find_class("VerticalBox", "/Script/UMG.VerticalBox")
		cached_find_class("HorizontalBox", "/Script/UMG.HorizontalBox")
		C.ClassesReady = (C.UserWidget ~= nil and C.WidgetTree ~= nil and C.CanvasPanel ~= nil
			and C.Border ~= nil and C.TextBlock ~= nil and C.VerticalBox ~= nil and C.HorizontalBox ~= nil)
	end
	if not is_valid(C.KTextLib) then
		C.KTextLib = UEHelpers.GetKismetTextLibrary()
		C.EmptyText = nil
	end
end

local function ToFText(str)
	if str == "" or str == nil then
		if C.EmptyText ~= nil then
			return C.EmptyText
		end
	end
	perf.Count("toFText", 1)
	local res
	if not C.KTextLib then
		res = FText(str or "")
	else
		res = C.KTextLib:Conv_StringToText(str or "")
	end
	if str == "" or str == nil then
		C.EmptyText = res
	end
	return res
end

local _objCounter = 0
local function genUniqueName(prefix)
	_objCounter = _objCounter + 1
	return FName((prefix or "Obj") .. "_" .. _objCounter)
end

function M.CreateHUD(name)
	InitCaches()
	local gi = UEHelpers.GetGameInstance()
	if not gi then
		return nil
	end

	perf.Count("widgetCreate", 1)
	local hud = StaticConstructObject(C.UserWidget, gi, genUniqueName(name))
	if hud and hud:IsValid() then
		hud.WidgetTree = StaticConstructObject(C.WidgetTree, hud, genUniqueName(name .. "_Tree"))
	end
	return hud
end

function M.CreateCanvas(tree, name)
	local canvas = StaticConstructObject(C.CanvasPanel, tree, genUniqueName(name))
	tree.RootWidget = canvas
	return canvas
end

function M.CreateVerticalBox(parent, name)
	local box = StaticConstructObject(C.VerticalBox, parent, genUniqueName(name))
	if box and box:IsValid() and parent.AddChild then
		parent:AddChild(box)
	end
	return box
end

function M.CreateHorizontalBox(parent, name)
	local box = StaticConstructObject(C.HorizontalBox, parent, genUniqueName(name))
	if box and box:IsValid() and parent.AddChild then
		parent:AddChild(box)
	end
	return box
end

function M.CreateTextBlock(parent, name, params)
	params = params or {}
	-- Default: a subtle black outline so all HUD text reads cleanly over gameplay
	-- (matches the lyrics look). Callers override via params.outline (or {size=0} to disable).
	-- Skip outlines on pure-whitespace spacers so they don't allocate extra Slate font atlas glyphs.
	local isWhitespaceOnly = (type(params.text) == "string" and params.text:match("^%s+$") ~= nil)
	if params.outline == nil and not isWhitespaceOnly then
		params.outline = { size = 1, color = helpers.FLinearColor(0, 0, 0, 1) }
	end
	local tb = StaticConstructObject(C.TextBlock, parent, genUniqueName(name))
	if tb and tb:IsValid() then
		tb.Font.Size = params.size or 10
		tb.Font.SkewAmount = params.skew or 0
		tb:SetColorAndOpacity(params.color or helpers.FSlateColor(1, 1, 1, 1))
		tb:SetShadowOffset(params.shadowOffset or { X = 1, Y = 1 })
		tb:SetShadowColorAndOpacity(params.shadowColor or helpers.FLinearColor(0, 0, 0, 0))

		-- Handle Custom Font (cached in C.Fonts to avoid repeated StaticFindObject scans)
		if params.fontPath then
			local fontObj = C.Fonts[params.fontPath]
			if not is_valid(fontObj) then
				perf.Count("staticFind", 1)
				fontObj = StaticFindObject(params.fontPath)
				if is_valid(fontObj) then
					C.Fonts[params.fontPath] = fontObj
				else
					fontObj = nil
				end
			end
			if fontObj then
				tb.Font.FontObject = fontObj
			end
		end

		-- Handle Outline
		if params.outline and params.outline.size and params.outline.size > 0 then
			tb.Font.OutlineSettings.OutlineSize = params.outline.size
			if params.outline.color then
				tb.Font.OutlineSettings.OutlineColor = params.outline.color
			end
		end

		if params.text then
			tb:SetText(ToFText(params.text))
		end

		if parent.AddChild then
			parent:AddChild(tb)
		elseif parent.SetContent then
			parent:SetContent(tb)
		end
	end
	return tb
end

function M.CreateBorder(parent, name, params)
	params = params or {}
	local border = StaticConstructObject(C.Border, parent, genUniqueName(name))
	if border and border:IsValid() then
		border:SetBrushColor(params.brushColor or helpers.FLinearColor(0, 0, 0, 0.2))
		border:SetPadding(params.padding or { Left = 20, Top = 10, Right = 20, Bottom = 10 })
		if params.content then
			border:SetContent(params.content)
		end
		if not params.noAutoAdd then
			if parent.AddChild then
				parent:AddChild(border)
			elseif parent.SetContent then
				parent:SetContent(border)
			end
		end
	end
	return border
end

function M.ApplyAlignment(canvas, widget, alignmentKey, customPos)
	local slot = canvas:AddChildToCanvas(widget)
	slot:SetAutoSize(true)
	local a = helpers.Alignments[alignmentKey] or helpers.Alignments.bottomleft
	slot:SetAnchors({ Minimum = { X = a.anchor[1], Y = a.anchor[2] }, Maximum = { X = a.anchor[1], Y = a.anchor[2] } })
	slot:SetAlignment({ X = a.align[1], Y = a.align[2] })

	local finalPos = customPos or { X = a.pos[1], Y = a.pos[2] }
	slot:SetPosition({ X = finalPos.X, Y = finalPos.Y })
	return slot
end

function M.ToFText(str)
	InitCaches()
	return ToFText(str)
end

return M
