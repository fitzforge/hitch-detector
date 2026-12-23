-- The report dashboard: score, cause bars, severity bars, a hitch timeline,
-- culprit bars and a score trend. Built on first open. Nothing runs while
-- it is hidden.
--
-- The look follows Polestar's on-screen panels (night ground, hairline
-- border, accent on the active tab): Polestar, Copyright (c) 2026 The
-- Polestar authors, GPL-3.0, https://github.com/Polestar-Guides/polestar.
-- Drawn with the client's own textures. No Polestar file is loaded.
--
-- Plain frames only. No secure templates, and no game frame is touched.

local ADDON, ns = ...
local Core, Stats = ns.Core, ns.Stats
local Dash = {}
ns.Dashboard = Dash

local fmt = string.format
local floor, max, min = math.floor, math.max, math.min
local WHITE = "Interface\\Buttons\\WHITE8X8"
local WIDTH, HEIGHT = 520, 360

local GRADE_COLOR = {
	A = { 0.25, 0.82, 0.35 }, B = { 0.55, 0.82, 0.30 }, C = { 0.95, 0.78, 0.18 },
	D = { 0.95, 0.55, 0.18 }, F = { 0.90, 0.22, 0.18 },
}
local CAUSE_COLOR = {
	Addon = { 0.35, 0.65, 1 }, Game = { 0.95, 0.75, 0.25 }, Unmeasured = { 0.65, 0.65, 0.7 },
	Memory = { 0.75, 0.45, 0.9 }, Loading = { 0.4, 0.8, 0.75 },
}
local SEV_COLOR = {
	Minor = { 0.35, 0.75, 0.4 }, Moderate = { 0.9, 0.8, 0.25 },
	Severe = { 0.95, 0.5, 0.2 }, Critical = { 0.9, 0.22, 0.18 },
}

local frame, tip, tab, pick
local panels = {}

-- Chart data. Tests call these without opening the window.

function Dash.CauseBars(sum)
	local order = { "Addon", "Game", "Unmeasured", "Memory", "Loading" }
	local total = 0
	for _, k in ipairs(order) do total = total + (sum.causeMs[k] or 0) end
	local out = {}
	for _, k in ipairs(order) do
		local ms = sum.causeMs[k] or 0
		out[#out + 1] = { name = k, ms = ms, pct = Stats.Pct(ms, total), count = sum.cause[k] or 0 }
	end
	return out, total
end

function Dash.SeverityBars(sum)
	local order = { "Minor", "Moderate", "Severe", "Critical" }
	local total = sum.count or 0
	local out = {}
	for _, k in ipairs(order) do
		local n = sum.severity[k] or 0
		out[#out + 1] = { name = k, count = n, pct = Stats.Pct(n, total) }
	end
	return out, total
end

-- Bin hitches into `bins` slots across the session. Each bin keeps the worst ms.
function Dash.Timeline(samples, seconds, bins)
	bins = bins or 40
	seconds = max(seconds or 0, 0.001)
	local out = {}
	for i = 1, bins do out[i] = { ms = 0, count = 0, tier = nil } end
	for _, h in ipairs(samples or {}) do
		local t = h.t or 0
		local i = min(bins, max(1, floor(t / seconds * bins) + 1))
		local b = out[i]
		b.count = b.count + 1
		if (h.ms or 0) >= b.ms then
			b.ms = h.ms or 0
			b.tier = Stats.Tier(h.ms)
			b.sample = h
		end
	end
	return out
end

function Dash.CulpritBars(sum)
	local out, top = {}, 0
	for i = 1, min(8, #(sum.culprits or {})) do
		local c = sum.culprits[i]
		out[i] = c
		if c.blame > top then top = c.blame end
	end
	for _, c in ipairs(out) do c.pct = Stats.Pct(c.blame, top) end
	return out, top
end

-- Score of each saved session, oldest first, for the trend line.
function Dash.Trend(sessions)
	local out = {}
	for i = #(sessions or {}), 1, -1 do
		local rec = sessions[i]
		if rec and rec.sc then out[#out + 1] = { n = i, score = rec.sc, grade = rec.gr or Stats.Grade(rec.sc) } end
	end
	return out
end

local function tex(parent, layer)
	local t = parent:CreateTexture(nil, layer or "ARTWORK")
	t:SetTexture(WHITE)
	return t
end

local function showTip(owner, text)
	if not tip then return end
	tip.label:SetText(text or "")
	tip:ClearAllPoints()
	tip:SetPoint("BOTTOMLEFT", owner, "TOPLEFT", 0, 4)
	tip:Show()
end

local function hideTip() if tip then tip:Hide() end end

local function savePos()
	if not (frame and HitchDetectorDB) then return end
	local x, y = frame:GetCenter()
	if x and y then HitchDetectorDB.dashPos = { floor(x + 0.5), floor(y + 0.5) } end
end

local function place()
	frame:ClearAllPoints()
	local pos = HitchDetectorDB and HitchDetectorDB.dashPos
	if type(pos) == "table" and type(pos[1]) == "number" then
		frame:SetPoint("CENTER", UIParent, "BOTTOMLEFT", pos[1], pos[2])
	else
		frame:SetPoint("CENTER")
	end
end

local function currentSummary()
	if pick and pick > 0 then
		local rec = Core.Sessions()[pick]
		if not rec or rec.mig then return Core.LiveSummary(), "Saved session" end
		local samples = {}
		for _, row in ipairs(rec.h or {}) do samples[#samples + 1] = Core.DecodeHitch(row) end
		return Stats.Summarize(samples, rec.d or 0, rec.m or 0), Core.SessionLine(pick, rec)
	end
	return Core.LiveSummary(), "This session"
end

local function clearBars(list)
	for _, b in ipairs(list) do b:Hide() end
end

local function paint()
	if not (frame and frame:IsShown()) then return end
	local sum, title = currentSummary()
	if not sum then return end
	frame.header:SetText(fmt("%s · %d (%s)", title or "", sum.score, sum.grade))
	local col = GRADE_COLOR[sum.grade] or GRADE_COLOR.F
	frame.badge:SetVertexColor(col[1], col[2], col[3], 1)
	frame.badgeText:SetText(sum.grade)

	for name, panel in pairs(panels) do panel:SetShown(name == tab) end

	if tab == "Overview" then
		local causes = Dash.CauseBars(sum)
		local x = 0
		for i, c in ipairs(causes) do
			local bar = panels.Overview.causes[i]
			local w = max(0, floor(460 * c.pct / 100 + 0.5))
			bar:ClearAllPoints()
			bar:SetPoint("TOPLEFT", panels.Overview, "TOPLEFT", 16 + x, -36)
			bar:SetSize(max(w, c.pct > 0 and 2 or 0), 18)
			local rgb = CAUSE_COLOR[c.name]
			bar:SetVertexColor(rgb[1], rgb[2], rgb[3], 1)
			bar.tip = fmt("%s · %.1f%% · %d hitch%s", c.name, c.pct, c.count, c.count == 1 and "" or "es")
			if w > 0 then bar:Show() else bar:Hide() end
			x = x + w
		end
		local sevs = Dash.SeverityBars(sum)
		for i, s in ipairs(sevs) do
			local bar = panels.Overview.sevs[i]
			local h = floor(80 * s.pct / 100 + 0.5)
			bar:ClearAllPoints()
			bar:SetPoint("BOTTOMLEFT", panels.Overview, "BOTTOMLEFT", 24 + (i - 1) * 110, 28)
			bar:SetSize(48, max(h, s.count > 0 and 2 or 0))
			local rgb = SEV_COLOR[s.name]
			bar:SetVertexColor(rgb[1], rgb[2], rgb[3], 1)
			bar.tip = fmt("%s · %d · %.1f%%", s.name, s.count, s.pct)
			bar:Show()
			panels.Overview.sevLabel[i]:SetText(s.name .. " " .. s.count)
		end
	elseif tab == "Timeline" then
		local seconds = Core.Session().seconds
		local samples = Core.Session().samples or {}
		if pick and pick > 0 and Core.Sessions()[pick] and not Core.Sessions()[pick].mig then
			local rec = Core.Sessions()[pick]
			seconds = rec.d or 0
			samples = {}
			for _, row in ipairs(rec.h or {}) do
				local h = Core.DecodeHitch(row)
				if h then h.t = 0; samples[#samples + 1] = h end
			end
		end
		local bins = Dash.Timeline(samples, max(seconds, 1), 40)
		local peak = 1
		for _, b in ipairs(bins) do if b.ms > peak then peak = b.ms end end
		for i, b in ipairs(bins) do
			local bar = panels.Timeline.bars[i]
			local h = floor(140 * b.ms / peak + 0.5)
			bar:ClearAllPoints()
			bar:SetPoint("BOTTOMLEFT", panels.Timeline, "BOTTOMLEFT", 16 + (i - 1) * 12, 36)
			bar:SetSize(8, max(h, b.count > 0 and 2 or 1))
			local rgb = SEV_COLOR[b.tier or "Minor"] or SEV_COLOR.Minor
			if b.count == 0 then bar:SetVertexColor(0.25, 0.25, 0.28, 1) else bar:SetVertexColor(rgb[1], rgb[2], rgb[3], 1) end
			bar.tip = b.count > 0 and fmt("%s ms · %s · %d hitch%s", Core.ms(b.ms), b.tier or "", b.count, b.count == 1 and "" or "es") or "No hitch"
			bar:Show()
		end
	elseif tab == "Culprits" then
		local bars = Dash.CulpritBars(sum)
		for i = 1, 8 do
			local bar, label, c = panels.Culprits.bars[i], panels.Culprits.labels[i], bars[i]
			if c then
				bar:SetWidth(max(2, floor(280 * c.pct / 100 + 0.5)))
				bar:Show()
				label:SetText(c.name)
				bar.tip = fmt("%s · blame %.1f · %d hitches · %s ms · worst %s ms", c.name, c.blame, c.hitches, Core.ms(c.hitchMs), Core.ms(c.worst))
			else
				bar:Hide()
				label:SetText("")
			end
		end
	elseif tab == "Compare" then
		local trend = Dash.Trend(Core.Sessions())
		clearBars(panels.Compare.bars)
		for i, p in ipairs(trend) do
			local bar = panels.Compare.bars[i]
			if not bar then break end
			bar:ClearAllPoints()
			bar:SetPoint("BOTTOMLEFT", panels.Compare, "BOTTOMLEFT", 16 + (i - 1) * 22, 40)
			bar:SetSize(14, max(2, floor(140 * p.score / 100 + 0.5)))
			local rgb = GRADE_COLOR[p.grade] or GRADE_COLOR.F
			bar:SetVertexColor(rgb[1], rgb[2], rgb[3], 1)
			bar.tip = fmt("Session %d · %d (%s)", p.n, p.score, p.grade)
			bar:Show()
		end
		panels.Compare.note:SetText(#trend == 0 and "No scored sessions yet." or (#trend .. " scored sessions, oldest first"))
	end
end

local function setTab(name)
	tab = name
	paint()
end

local function build()
	if frame then return frame end
	local f = CreateFrame("Frame", "HitchDetectorDashboard", UIParent)
	f:SetSize(WIDTH, HEIGHT)
	f:SetFrameStrata("DIALOG")
	f:SetClampedToScreen(true)
	f:SetMovable(true)
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", f.StartMoving)
	f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); savePos(); place() end)
	f:SetScript("OnHide", hideTip)
	local bg = tex(f, "BACKGROUND")
	bg:SetAllPoints()
	bg:SetVertexColor(0.06, 0.06, 0.07, 0.94)
	local border = tex(f, "BORDER")
	border:SetPoint("TOPLEFT", 0, 0)
	border:SetPoint("TOPRIGHT", 0, 0)
	border:SetHeight(1)
	border:SetVertexColor(0.4, 0.75, 1, 0.8)

	f.badge = tex(f, "ARTWORK")
	f.badge:SetSize(28, 28)
	f.badge:SetPoint("TOPLEFT", 12, -10)
	f.badgeText = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	f.badgeText:SetPoint("CENTER", f.badge, "CENTER", 0, 0)
	f.header = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	f.header:SetPoint("LEFT", f.badge, "RIGHT", 8, 0)
	f.header:SetWidth(360)
	f.header:SetJustifyH("LEFT")

	local close = CreateFrame("Button", "HitchDetectorDashClose", f)
	close:SetSize(22, 22)
	close:SetPoint("TOPRIGHT", -8, -8)
	close:SetScript("OnClick", function() f:Hide() end)
	local closeText = close:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	closeText:SetPoint("CENTER")
	closeText:SetText("X")

	local prev = CreateFrame("Button", "HitchDetectorDashPrev", f)
	prev:SetSize(50, 20)
	prev:SetPoint("TOPRIGHT", -90, -12)
	prev:SetScript("OnClick", function()
		pick = min(#Core.Sessions(), (pick or 0) + 1)
		paint()
	end)
	local prevText = prev:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	prevText:SetPoint("CENTER")
	prevText:SetText("Older")
	local nxt = CreateFrame("Button", "HitchDetectorDashNext", f)
	nxt:SetSize(50, 20)
	nxt:SetPoint("RIGHT", prev, "LEFT", -4, 0)
	nxt:SetScript("OnClick", function()
		pick = max(0, (pick or 0) - 1)
		paint()
	end)
	local nxtText = nxt:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	nxtText:SetPoint("CENTER")
	nxtText:SetText("Newer")

	local names = { "Overview", "Timeline", "Culprits", "Compare" }
	for i, name in ipairs(names) do
		local b = CreateFrame("Button", "HitchDetectorDashTab" .. i, f)
		b:SetSize(90, 20)
		b:SetPoint("TOPLEFT", 12 + (i - 1) * 96, -46)
		b:SetScript("OnClick", function() setTab(name) end)
		local fs = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		fs:SetPoint("CENTER")
		fs:SetText(name)
		local panel = CreateFrame("Frame", nil, f)
		panel:SetPoint("TOPLEFT", 8, -72)
		panel:SetPoint("BOTTOMRIGHT", -8, 8)
		panels[name] = panel
		panel:Hide()
	end

	panels.Overview.causes, panels.Overview.sevs, panels.Overview.sevLabel = {}, {}, {}
	for i = 1, 5 do
		local bar = CreateFrame("Button", nil, panels.Overview)
		bar:EnableMouse(true)
		local t = tex(bar)
		t:SetAllPoints()
		bar.tex = t
		bar:SetScript("OnEnter", function(self) showTip(self, self.tip) end)
		bar:SetScript("OnLeave", hideTip)
		-- Button textures: color the button via a texture child. SetVertexColor on the button is not a texture.
		bar.SetVertexColor = function(self, r, g, b, a) self.tex:SetVertexColor(r, g, b, a) end
		panels.Overview.causes[i] = bar
	end
	for i = 1, 4 do
		local bar = CreateFrame("Button", nil, panels.Overview)
		local t = tex(bar)
		t:SetAllPoints()
		bar.SetVertexColor = function(self, r, g, b, a) t:SetVertexColor(r, g, b, a) end
		bar:SetScript("OnEnter", function(self) showTip(self, self.tip) end)
		bar:SetScript("OnLeave", hideTip)
		panels.Overview.sevs[i] = bar
		local lab = panels.Overview:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		lab:SetPoint("BOTTOMLEFT", panels.Overview, "BOTTOMLEFT", 16 + (i - 1) * 110, 10)
		panels.Overview.sevLabel[i] = lab
	end

	panels.Timeline.bars = {}
	for i = 1, 40 do
		local bar = CreateFrame("Button", nil, panels.Timeline)
		local t = tex(bar)
		t:SetAllPoints()
		bar.SetVertexColor = function(self, r, g, b, a) t:SetVertexColor(r, g, b, a) end
		bar:SetScript("OnEnter", function(self) showTip(self, self.tip) end)
		bar:SetScript("OnLeave", hideTip)
		panels.Timeline.bars[i] = bar
	end

	panels.Culprits.bars, panels.Culprits.labels = {}, {}
	for i = 1, 8 do
		local lab = panels.Culprits:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		lab:SetPoint("TOPLEFT", 12, -8 - (i - 1) * 28)
		lab:SetWidth(120)
		panels.Culprits.labels[i] = lab
		local bar = CreateFrame("Button", nil, panels.Culprits)
		bar:SetPoint("LEFT", lab, "RIGHT", 6, 0)
		bar:SetHeight(14)
		local t = tex(bar)
		t:SetAllPoints()
		t:SetVertexColor(0.35, 0.65, 1, 1)
		bar:SetScript("OnEnter", function(self) showTip(self, self.tip) end)
		bar:SetScript("OnLeave", hideTip)
		panels.Culprits.bars[i] = bar
	end

	panels.Compare.bars = {}
	for i = 1, 20 do
		local bar = CreateFrame("Button", nil, panels.Compare)
		local t = tex(bar)
		t:SetAllPoints()
		bar.SetVertexColor = function(self, r, g, b, a) t:SetVertexColor(r, g, b, a) end
		bar:SetScript("OnEnter", function(self) showTip(self, self.tip) end)
		bar:SetScript("OnLeave", hideTip)
		bar:Hide()
		panels.Compare.bars[i] = bar
	end
	panels.Compare.note = panels.Compare:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	panels.Compare.note:SetPoint("BOTTOMLEFT", 12, 12)

	tip = CreateFrame("Frame", "HitchDetectorDashTip", UIParent)
	tip:SetSize(280, 28)
	tip:SetFrameStrata("TOOLTIP")
	local tbg = tex(tip, "BACKGROUND")
	tbg:SetAllPoints()
	tbg:SetVertexColor(0.05, 0.05, 0.05, 0.94)
	tip.label = tip:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	tip.label:SetPoint("LEFT", 6, 0)
	tip.label:SetWidth(268)
	tip:Hide()

	frame = f
	tab, pick = "Overview", 0
	place()
	f:Hide()
	return f
end

function Dash.Toggle()
	build()
	if frame:IsShown() then frame:Hide() else frame:Show(); paint() end
end

function Dash.IsShown() return frame ~= nil and frame:IsShown() end
function Dash.Frame() return frame end

-- Refresh only while shown. Called from the slash command and tab clicks, not from the watcher.
function Dash.Refresh() paint() end
