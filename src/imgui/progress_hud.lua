--[[ progress_hud.lua — Marquee Progress & Unlocks panel (cycled with F4).
  Page 1: Playable Built-In Songs checklist (cleared vs remaining, non-spoiling).
  Page 2: Visible progress-tracked unlocks + all-time career summary counters.
  Page 3: Core moves, spoiler-free boss & special abilities, and enemy defeat counters.
  100% read-only & zero hot-path overhead (reads snapshot only when F4 opens). --]]
local M = {}

local umg_factory = require("utils.umg_factory")
local hud_utils = require("utils.hud_utils")
local progression_handler = require("handlers.progression_handler")

M.widget = nil
M.page = 0
M._snapshot = nil

local PRIMARY_FONT = "/Game/Pagoda/UI/Fonts/Primary_Font.Primary_Font"

local COL_WHITE    = hud_utils.FSlateColor(1, 1, 1, 1)
local COL_ROW      = hud_utils.FSlateColor(1, 1, 1, 0.9)
local COL_MUTED    = hud_utils.FSlateColor(1, 1, 1, 0.65)
local COL_DIM      = hud_utils.FSlateColor(1, 1, 1, 0.42)
local COL_CYAN     = hud_utils.FSlateColor(0.25, 0.9, 1, 0.95)
local COL_SECTION  = hud_utils.FSlateColor(0, 1, 1, 0.55)
local COL_GREEN    = hud_utils.FSlateColor(0.35, 1, 0.55, 0.95)
local COL_GREEN_TX = hud_utils.FSlateColor(0.78, 1, 0.85, 0.88)
local COL_GOLD     = hud_utils.FSlateColor(1, 0.85, 0.25, 0.92)

local function progressBar(cur, target, width)
	width = width or 10
	local ratio = 0
	if target and target > 0 then
		ratio = math.max(0, math.min(1, (cur or 0) / target))
	end
	local filled = math.floor(ratio * width + 0.5)
	if filled > width then filled = width end
	return "[" .. string.rep("#", filled) .. string.rep(".", width - filled) .. "]"
end

local function formatReqValue(cur, target, unit)
	cur = math.floor(tonumber(cur) or 0)
	target = math.floor(tonumber(target) or 0)
	if unit and unit ~= "" then
		return string.format("%d%s / %d%s", cur, unit, target, unit)
	end
	return string.format("%s / %s", hud_utils.Commafy(cur), hud_utils.Commafy(target))
end

local function section(box, id, title)
	umg_factory.CreateTextBlock(box, "Sp_" .. id, { size = 8, text = " " })
	umg_factory.CreateTextBlock(box, "Sec_" .. id, {
		size = 11, text = title, color = COL_SECTION,
	})
end

local function renderTwoColCounters(vBox, prefix, items, labelColor)
	local cCols = umg_factory.CreateHorizontalBox(vBox, prefix .. "Cols")
	local cColL = umg_factory.CreateVerticalBox(cCols, prefix .. "ColL")
	umg_factory.CreateTextBlock(cCols, prefix .. "Gap", { size = 11, text = "      " })
	local cColR = umg_factory.CreateVerticalBox(cCols, prefix .. "ColR")

	local mid = math.ceil(#items / 2)
	for i = 1, #items do
		local c = items[i]
		local box = (i <= mid) and cColL or cColR
		local hBox = umg_factory.CreateHorizontalBox(box, prefix .. "Row_" .. i)
		umg_factory.CreateTextBlock(hBox, prefix .. "Lbl_" .. i, {
			size = 11, text = "  " .. c.label .. ": ", color = labelColor or COL_MUTED,
		})
		local vText
		if c.valueText then
			vText = c.valueText
		elseif c.extra then
			vText = string.format("%s  |  %s perf", hud_utils.Commafy(c.value), hud_utils.Commafy(c.extra))
		else
			vText = hud_utils.Commafy(c.value)
		end
		umg_factory.CreateTextBlock(hBox, prefix .. "Val_" .. i, {
			size = 11, text = vText, color = COL_ROW,
		})
	end
end

local function renderSongRow(colBox, idx, row)
	local hBox = umg_factory.CreateHorizontalBox(colBox, "SongRow_" .. idx)
	if row.cleared then
		umg_factory.CreateTextBlock(hBox, "SongChk_" .. idx, {
			size = 11, text = "[x] ", color = COL_GREEN,
		})
		umg_factory.CreateTextBlock(hBox, "SongNm_" .. idx, {
			size = 11, text = hud_utils.Clip(row.name, 25), color = COL_GREEN_TX,
		})
		local suffix = string.format("  ×%d", row.clears or 1)
		if (row.stars or 0) > 0 then
			suffix = suffix .. string.format(" %d*", row.stars)
		end
		umg_factory.CreateTextBlock(hBox, "SongMeta_" .. idx, {
			size = 10, text = suffix, color = COL_GOLD,
		})
	else
		umg_factory.CreateTextBlock(hBox, "SongChk_" .. idx, {
			size = 11, text = "[ ] ", color = row.hidden and COL_DIM or COL_CYAN,
		})
		umg_factory.CreateTextBlock(hBox, "SongNm_" .. idx, {
			size = 11, text = hud_utils.Clip(row.name, 28), color = row.hidden and COL_DIM or COL_ROW,
		})
	end
end

local function renderPage1(vBox, snap)
	umg_factory.CreateTextBlock(vBox, "Title", {
		size = 24, text = "BUILT-IN SONGS", color = COL_WHITE, fontPath = PRIMARY_FONT,
	})

	local total = snap.songsTotal or 0
	local cleared = snap.songsCleared or 0
	local pct = (total > 0) and math.floor((cleared / total) * 100 + 0.5) or 0
	local rem = math.max(0, total - cleared)
	local bar = progressBar(cleared, math.max(1, total), 12)

	umg_factory.CreateTextBlock(vBox, "SongSummary", {
		size = 13,
		text = string.format("%d / %d Cleared (%d%%)  %s   ·   %d Remaining", cleared, total, pct, bar, rem),
		color = (total > 0 and cleared >= total) and COL_GREEN or COL_CYAN,
	})

	local ach = snap.counts.achievements
	local ch  = snap.counts.challenges
	umg_factory.CreateTextBlock(vBox, "GlobalSummary", {
		size = 10,
		text = string.format("Achievements: %d/%d  ·  Challenges: %d/%d  ·  Ready to Buy: %d",
			ach.unlocked, ach.total, ch.owned, ch.total or 0, snap.buyableTotal or 0),
		color = COL_MUTED,
	})

	umg_factory.CreateTextBlock(vBox, "Sp_cols", { size = 6, text = " " })

	local songs = snap.songs or {}
	if #songs == 0 then
		umg_factory.CreateTextBlock(vBox, "NoSongs", {
			size = 11, text = "  (built-in catalog not loaded yet — open again after menu loads)", color = COL_MUTED,
		})
	else
		local colsBox = umg_factory.CreateHorizontalBox(vBox, "SongsCols")
		local colL = umg_factory.CreateVerticalBox(colsBox, "SongsColL")
		umg_factory.CreateTextBlock(colsBox, "SongsColGap", { size = 11, text = "      " })
		local colR = umg_factory.CreateVerticalBox(colsBox, "SongsColR")

		local mid = math.ceil(#songs / 2)
		for i = 1, mid do
			renderSongRow(colL, i, songs[i])
		end
		for i = mid + 1, #songs do
			renderSongRow(colR, i, songs[i])
		end
	end

	umg_factory.CreateTextBlock(vBox, "Sp_foot", { size = 8, text = " " })
	umg_factory.CreateTextBlock(vBox, "Footer", {
		size = 9, text = "Page 1/3  ·  F4: Unlocks & Milestones", color = COL_DIM,
	})
end

local function renderPage2(vBox, snap)
	umg_factory.CreateTextBlock(vBox, "Title", {
		size = 24, text = "UNLOCKS & MILESTONES", color = COL_WHITE, fontPath = PRIMARY_FONT,
	})

	local ach = snap.counts.achievements
	local ch  = snap.counts.challenges
	local cos = snap.counts.cosmetics
	local mem = snap.counts.memorabilia
	umg_factory.CreateTextBlock(vBox, "GlobalCounts", {
		size = 11,
		text = string.format(
			"Achievements: %d/%d  ·  Challenges: %d/%d  ·  Cosmetics: %d (%d ready)  ·  Memorabilia: %d (%d ready)",
			ach.unlocked, ach.total, ch.owned, ch.total or 0, cos.owned, cos.buyable, mem.owned, mem.buyable),
		color = COL_MUTED,
	})

	section(vBox, "SongsSec", "BUILT-IN SONGS")
	local total = snap.songsTotal or 0
	local cleared = snap.songsCleared or 0
	local pct = (total > 0) and math.floor((cleared / total) * 100 + 0.5) or 0
	umg_factory.CreateTextBlock(vBox, "SongsBar", {
		size = 12,
		text = string.format("  Built-In Songs Cleared:  %d / %d  %s  (%d%%)",
			cleared, total, progressBar(cleared, math.max(1, total), 12), pct),
		color = (total > 0 and cleared >= total) and COL_GREEN or COL_CYAN,
	})

	section(vBox, "UnlocksSec", "UNLOCK PROGRESS")
	local unlocks = snap.visibleUnlocks or {}
	if #unlocks == 0 then
		umg_factory.CreateTextBlock(vBox, "NoUnlocks", {
			size = 11,
			text = "  No active numeric/locked unlocks! (Hidden / ??? items stay hidden)",
			color = COL_GREEN_TX,
		})
	else
		local limit = math.min(#unlocks, 10)
		for i = 1, limit do
			local u = unlocks[i]
			local hBox = umg_factory.CreateHorizontalBox(vBox, "UnlockRow_" .. i)
			umg_factory.CreateTextBlock(hBox, "UnlockName_" .. i, {
				size = 11,
				text = string.format("  [%s] %s  ", u.category, hud_utils.Clip(u.name, 26)),
				color = COL_ROW,
			})
			local req = u.primary
			if req and (req.target or 0) > 1 then
				local valTxt = formatReqValue(req.cur, req.target, req.unit)
				local bar = progressBar(req.cur, req.target, 8)
				local reqLbl = (req.label and req.label ~= "") and (" (" .. hud_utils.Clip(req.label, 22) .. ")") or ""
				umg_factory.CreateTextBlock(hBox, "UnlockProg_" .. i, {
					size = 11,
					text = string.format("%s  %s%s", valTxt, bar, reqLbl),
					color = req.met and COL_GREEN or COL_CYAN,
				})
			elseif req and req.label and req.label ~= "" then
				umg_factory.CreateTextBlock(hBox, "UnlockProg_" .. i, {
					size = 11, text = "Requires: " .. hud_utils.Clip(req.label, 34), color = COL_GOLD,
				})
			else
				umg_factory.CreateTextBlock(hBox, "UnlockProg_" .. i, {
					size = 11, text = "Unlock in Story / Hub", color = COL_GOLD,
				})
			end
		end
		if #unlocks > limit then
			umg_factory.CreateTextBlock(vBox, "MoreUnlocks", {
				size = 10,
				text = string.format("  ...and %d more", #unlocks - limit),
				color = COL_MUTED,
			})
		end
	end

	section(vBox, "CountersSec", "CAREER SUMMARY (ALL-TIME)")
	renderTwoColCounters(vBox, "Summary", snap.careerSummary or snap.careerCounters or {})

	umg_factory.CreateTextBlock(vBox, "Sp_foot", { size = 8, text = " " })
	umg_factory.CreateTextBlock(vBox, "Footer", {
		size = 9, text = "Page 2/3  ·  F4: Ability & Enemy Counters  ·  Hidden / ??? unlocks stay hidden", color = COL_DIM,
	})
end

local function renderPage3(vBox, snap)
	umg_factory.CreateTextBlock(vBox, "Title", {
		size = 24, text = "ABILITY & ENEMY COUNTERS", color = COL_WHITE, fontPath = PRIMARY_FONT,
	})
	umg_factory.CreateTextBlock(vBox, "Sub", {
		size = 10, text = "All-time Playthrough counters  ·  format: Activations | Perfects (tracked independently)", color = COL_MUTED,
	})

	section(vBox, "CoreSec", "CORE COMBAT MOVES")
	renderTwoColCounters(vBox, "Core", snap.coreMoves or {})

	section(vBox, "BossAbilSec", "BOSS & SPECIAL ABILITIES")
	local bossAbil = snap.bossAbilities or {}
	if #bossAbil > 0 then
		renderTwoColCounters(vBox, "BossAbil", bossAbil, COL_GOLD)
	else
		umg_factory.CreateTextBlock(vBox, "NoBossAbil", {
			size = 11, text = "  (unlock boss & special abilities to track here)", color = COL_DIM,
		})
	end

	section(vBox, "DefeatSec", "BOSS & ENEMY DEFEATS")
	local defeats = snap.defeatCounters or {}
	if #defeats > 0 then
		renderTwoColCounters(vBox, "Defeat", defeats)
	else
		umg_factory.CreateTextBlock(vBox, "NoDefeats", {
			size = 11, text = "  (defeat enemies & bosses to track here)", color = COL_DIM,
		})
	end

	umg_factory.CreateTextBlock(vBox, "Sp_foot", { size = 8, text = " " })
	umg_factory.CreateTextBlock(vBox, "Footer", {
		size = 9, text = "Page 3/3  ·  press F4 to close  ·  Unencountered bosses/abilities stay hidden", color = COL_DIM,
	})
end

local function call_is_valid(w)
	return w:IsValid()
end

local function call_remove_from_parent(w)
	if w:IsValid() then
		w:RemoveFromParent()
	end
end

function M.Show(page)
	if M.widget then
		pcall(call_remove_from_parent, M.widget)
	end
	M.widget = nil

	if not M._snapshot then
		M._snapshot = progression_handler.Snapshot()
	end
	page = (page == 2 or page == 3) and page or 1

	local hud = umg_factory.CreateHUD("MarqueeProgressHUD")
	if not hud then return end
	local canvas = umg_factory.CreateCanvas(hud.WidgetTree, "ProgressCanvas")
	local border = umg_factory.CreateBorder(canvas, "ProgressBorder", {
		brushColor = hud_utils.FLinearColor(0, 0, 0, 0.78),
		padding = { Left = 36, Top = 20, Right = 36, Bottom = 20 },
		noAutoAdd = true,
	})
	local vBox = umg_factory.CreateVerticalBox(border, "ProgressVBox")

	if page == 1 then
		renderPage1(vBox, M._snapshot)
	elseif page == 2 then
		renderPage2(vBox, M._snapshot)
	else
		renderPage3(vBox, M._snapshot)
	end

	umg_factory.ApplyAlignment(canvas, border, "center", { X = 0, Y = 0 })

	hud.Visibility = hud_utils.Visibility.HITTESTINVISIBLE
	hud:AddToViewport(1002)
	M.widget = hud
	M.page = page
end

function M.Hide()
	if M.widget then
		pcall(call_remove_from_parent, M.widget)
	end
	M.widget = nil
	M.page = 0
	M._snapshot = nil
end

function M.IsShowing()
	if not M.widget then return false end
	local ok, valid = pcall(call_is_valid, M.widget)
	return ok and valid == true
end

function M.Toggle()
	if not M.IsShowing() or M.page == 0 then
		M._snapshot = progression_handler.Snapshot()
		M.Show(1)
	elseif M.page == 1 then
		M.Show(2)
	elseif M.page == 2 then
		M.Show(3)
	else
		M.Hide()
	end
end

return M
