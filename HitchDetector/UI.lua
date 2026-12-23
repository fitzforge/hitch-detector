-- The window: the addons with the most time, the last hitches, the controls
-- and settings, and a box with the report to copy. Made on first use, from
-- the game's own templates; nothing of the game's is changed. Each frame made
-- from a template is named HitchDetector..., so the names a template gives
-- its parts ("$parentLeft") are ours too.

local ADDON, ns = ...
local Core = ns.Core
local UI = {}
ns.UI = UI

local fmt = string.format
local WIDTH, HEIGHT = 640, 440
local ROWS = 14
local frame, status, left, right, copyPane, copyBox, copyTitle
local sessionPane, sessionRows, sessionTitle
local pauseButton, thresholdBox, memoryBox, chatCheck
local SESSION_ROWS = 12

local function text(parent, font, justify)
	local fs = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
	fs:SetJustifyH(justify or "LEFT")
	fs:SetWordWrap(false)
	return fs
end

local function button(name, parent, label, width, onClick)
	local b = CreateFrame("Button", "HitchDetector" .. name, parent, "UIPanelButtonTemplate")
	b:SetSize(width, 22)
	b:SetText(label)
	b:SetScript("OnClick", onClick)
	return b
end

-- A small number box; commit(value) returns the value kept, or nil.
local function numberBox(name, parent, width, commit, current)
	local e = CreateFrame("EditBox", "HitchDetector" .. name, parent, "InputBoxTemplate")
	e:SetSize(width, 20)
	e:SetAutoFocus(false)
	e:SetNumeric(true)
	e:SetMaxLetters(4)
	e:SetScript("OnEnterPressed", function(self)
		local v = commit(self:GetText())
		self:SetText(tostring(v or current()))
		self:ClearFocus()
	end)
	e:SetScript("OnEscapePressed", function(self)
		self:SetText(tostring(current()))
		self:ClearFocus()
	end)
	e:SetScript("OnEditFocusLost", function(self) self:SetText(tostring(current())) end)
	return e
end

local function syncControls()
	local st = Core.Settings()
	pauseButton:SetText(Core.IsPaused() and "Resume" or "Pause")
	if st then
		if not thresholdBox:HasFocus() then thresholdBox:SetText(tostring(st.threshold)) end
		if not memoryBox:HasFocus() then memoryBox:SetText(tostring(st.memInterval)) end
		chatCheck:SetChecked(st.chat)
	end
end

local function build()
	local f = CreateFrame("Frame", "HitchDetectorFrame", UIParent, "BasicFrameTemplateWithInset")
	f:SetSize(WIDTH, HEIGHT)
	f:SetPoint("CENTER")
	f:SetFrameStrata("DIALOG")
	f:SetClampedToScreen(true)
	f:SetMovable(true)
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", f.StartMoving)
	f:SetScript("OnDragStop", f.StopMovingOrSizing)
	f:SetScript("OnShow", function()
		Core.SetWindowOpen(true)
		UI.Refresh()
	end)
	f:SetScript("OnHide", function() Core.SetWindowOpen(false) end)
	local title = f.TitleText or (f.TitleContainer and f.TitleContainer.TitleText)
	if not title then
		title = text(f, "GameFontNormal", "CENTER")
		title:SetPoint("TOP", 0, -5)
	end
	title:SetText("Hitch Detector")

	status = text(f, "GameFontNormalSmall")
	status:SetPoint("TOPLEFT", 14, -32)
	status:SetWidth(WIDTH - 28)

	local colW = (WIDTH - 40) / 2
	local headL = text(f, "GameFontNormalSmall")
	headL:SetPoint("TOPLEFT", 14, -54)
	headL:SetText("Addons: ms a frame · hitches it was in")
	local headR = text(f, "GameFontNormalSmall")
	headR:SetPoint("TOPLEFT", 26 + colW, -54)
	headR:SetText("Last hitches: time · frame · top addons (ms)")
	left, right = {}, {}
	for i = 1, ROWS do
		local y = -56 - i * 16
		local name = text(f)
		name:SetPoint("TOPLEFT", 14, y)
		name:SetWidth(colW - 90)
		local avg = text(f, nil, "RIGHT")
		avg:SetPoint("TOPLEFT", 14 + colW - 90, y)
		avg:SetWidth(50)
		local hits = text(f, nil, "RIGHT")
		hits:SetPoint("TOPLEFT", 14 + colW - 40, y)
		hits:SetWidth(40)
		left[i] = { name = name, avg = avg, hits = hits }
		local h = text(f)
		h:SetPoint("TOPLEFT", 26 + colW, y)
		h:SetWidth(colW)
		right[i] = h
	end

	-- Controls.
	local y = 14 + 30
	pauseButton = button("Pause", f, "Pause", 80, function()
		if Core.IsPaused() then Core.Resume() else Core.Pause() end
		UI.Refresh()
	end)
	pauseButton:SetPoint("BOTTOMLEFT", 14, y)
	local reset = button("Reset", f, "Reset", 80, function()
		Core.Reset()
		UI.Refresh()
	end)
	reset:SetPoint("LEFT", pauseButton, "RIGHT", 6, 0)
	local mem = button("Memory", f, "Sample memory", 120, function() Core.Command("mem") end)
	mem:SetPoint("LEFT", reset, "RIGHT", 6, 0)
	local report = button("Report", f, "Copy report", 110, function() UI.ShowText("Report", Core.Report()) end)
	report:SetPoint("LEFT", mem, "RIGHT", 6, 0)
	local last = button("Last", f, "Sessions", 110, function() UI.ShowSessions() end)
	last:SetPoint("LEFT", report, "RIGHT", 6, 0)

	local tLabel = text(f, "GameFontHighlightSmall")
	tLabel:SetPoint("BOTTOMLEFT", 16, 18)
	tLabel:SetText("Hitch at (ms):")
	thresholdBox = numberBox("Threshold", f, 44, function(v) return Core.Set("threshold", v) end, function() return Core.Settings().threshold end)
	thresholdBox:SetPoint("LEFT", tLabel, "RIGHT", 10, 0)
	local mLabel = text(f, "GameFontHighlightSmall")
	mLabel:SetPoint("LEFT", thresholdBox, "RIGHT", 16, 0)
	mLabel:SetText("Memory every (s, 0 = on request):")
	memoryBox = numberBox("MemoryEvery", f, 44, function(v) return Core.Set("memInterval", v) end, function() return Core.Settings().memInterval end)
	memoryBox:SetPoint("LEFT", mLabel, "RIGHT", 10, 0)
	chatCheck = CreateFrame("CheckButton", "HitchDetectorChat", f, "UICheckButtonTemplate")
	chatCheck:SetSize(24, 24)
	chatCheck:SetPoint("LEFT", memoryBox, "RIGHT", 14, 0)
	chatCheck:SetScript("OnClick", function(self) Core.Set("chat", self:GetChecked() and true or false) end)
	local cLabel = text(f, "GameFontHighlightSmall")
	cLabel:SetPoint("LEFT", chatCheck, "RIGHT", 2, 0)
	cLabel:SetText("Chat line per hitch")

	-- The report to copy, over the lists.
	copyPane = CreateFrame("Frame", "HitchDetectorCopy", f)
	copyPane:SetPoint("TOPLEFT", 10, -28)
	copyPane:SetPoint("BOTTOMRIGHT", -10, 10)
	copyPane:SetFrameLevel(f:GetFrameLevel() + 10)
	copyPane:EnableMouse(true)
	local bg = copyPane:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints()
	bg:SetColorTexture(0.05, 0.05, 0.05, 0.96)
	copyTitle = text(copyPane, "GameFontNormal")
	copyTitle:SetPoint("TOPLEFT", 8, -6)
	copyTitle:SetWidth(WIDTH - 140)
	local back = button("Back", copyPane, "Back", 80, function() copyPane:Hide() end)
	back:SetPoint("TOPRIGHT", -6, -2)
	local scroll = CreateFrame("ScrollFrame", "HitchDetectorCopyScroll", copyPane, "UIPanelScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT", 8, -30)
	scroll:SetPoint("BOTTOMRIGHT", -28, 8)
	copyBox = CreateFrame("EditBox", "HitchDetectorCopyBox", scroll)
	copyBox:SetMultiLine(true)
	copyBox:SetAutoFocus(false)
	copyBox:SetFontObject(ChatFontNormal)
	copyBox:SetWidth(WIDTH - 66)
	copyBox:SetScript("OnEscapePressed", function() copyPane:Hide() end)
	-- Read-only: typing puts the report back, selected.
	copyBox:SetScript("OnTextChanged", function(self, user)
		if user then
			self:SetText(self.report or "")
			self:HighlightText()
		end
	end)
	scroll:SetScrollChild(copyBox)
	copyPane:Hide()

	-- Saved sessions, newest first; a row opens that session's report.
	sessionPane = CreateFrame("Frame", "HitchDetectorSessions", f)
	sessionPane:SetPoint("TOPLEFT", 10, -28)
	sessionPane:SetPoint("BOTTOMRIGHT", -10, 10)
	sessionPane:SetFrameLevel(f:GetFrameLevel() + 10)
	sessionPane:EnableMouse(true)
	local sbg = sessionPane:CreateTexture(nil, "BACKGROUND")
	sbg:SetAllPoints()
	sbg:SetColorTexture(0.05, 0.05, 0.05, 0.96)
	sessionTitle = text(sessionPane, "GameFontNormal")
	sessionTitle:SetPoint("TOPLEFT", 8, -6)
	sessionTitle:SetWidth(WIDTH - 140)
	local sback = button("SessionsBack", sessionPane, "Back", 80, function() sessionPane:Hide() end)
	sback:SetPoint("TOPRIGHT", -6, -2)
	sessionRows = {}
	for i = 1, SESSION_ROWS do
		local row = CreateFrame("Button", "HitchDetectorSession" .. i, sessionPane)
		row:SetPoint("TOPLEFT", 8, -28 - (i - 1) * 22)
		row:SetSize(WIDTH - 40, 20)
		row:SetScript("OnClick", function(self)
			if self.n then UI.ShowText("Session " .. self.n, Core.SessionReport(self.n) or "") end
		end)
		row.label = text(row)
		row.label:SetPoint("LEFT", 4, 0)
		row.label:SetWidth(WIDTH - 48)
		sessionRows[i] = row
	end
	sessionPane:Hide()

	frame = f
	f:Hide()
end

function UI.IsShown() return frame ~= nil and frame:IsShown() end

function UI.Toggle()
	if not frame then build() end
	if frame:IsShown() then frame:Hide() else frame:Show() end
end

function UI.Refresh()
	if not UI.IsShown() then return end
	status:SetText(Core.Status() .. (Core.HasProfiler() and "" or " · the game's addon profiler is off: no addon times"))
	local list = Core.TopAddons(ROWS)
	for i = 1, ROWS do
		local row, e = left[i], list[i]
		row.name:SetText(e and e.name or "")
		row.avg:SetText(e and Core.ms(e.avg) or "")
		row.hits:SetText(e and tostring(e.hitches) or "")
	end
	local hitches = Core.LastHitches(ROWS)
	for i = 1, ROWS do right[i]:SetText(hitches[i] and Core.HitchLine(hitches[i]) or "") end
	if #list == 0 then left[1].name:SetText(Core.HasProfiler() and "(nothing measured yet)" or "") end
	if #hitches == 0 then right[1]:SetText("(no hitches yet)") end
	syncControls()
end

-- Shows text in the copy box, selected.
function UI.ShowText(titleText, body)
	if not frame then build() end
	frame:Show()
	if sessionPane then sessionPane:Hide() end
	copyTitle:SetText(titleText .. ": press Ctrl+C to copy")
	copyBox.report = body
	copyBox:SetText(body)
	copyPane:Show()
	copyBox:SetFocus()
	copyBox:HighlightText()
end

-- Lists saved sessions. fromAt/toAt limit the list to that date and time range.
function UI.ShowSessions(fromAt, toAt)
	if not frame then build() end
	frame:Show()
	copyPane:Hide()
	local list = Core.SessionsBetween(fromAt, toAt)
	sessionTitle:SetText(#list == 0 and "No saved sessions in this range" or "Saved sessions, newest first")
	for i = 1, SESSION_ROWS do
		local row, e = sessionRows[i], list[i]
		row.n = e and e.n or nil
		row.label:SetText(e and Core.SessionLine(e.n, e.rec) or "")
		if e then row:Show() else row:Hide() end
	end
	sessionPane:Show()
end

function HitchDetector_OnAddonCompartmentClick() UI.Toggle() end
