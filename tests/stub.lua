-- A small stand-in for the game's API, enough to run Hitch Detector under
-- Lua 5.1: frames that keep their scripts, a clock the test moves, a fake
-- C_AddOnProfiler and addon list, and memory figures.
--
-- The fake profiler behaves like the client's: the LastTime figures read in
-- an OnUpdate are those of the frame before (a frame's work shows on the next
-- read). Stub.frame(ms, work) runs one OnUpdate of `ms` milliseconds and
-- sets `work` ({ addon = ms }, game = ms) as that frame's figures, read from
-- the next frame on (Stub.lagged = false makes them visible at once).

local Stub = {}

local root = (debug.getinfo(1, "S").source:match("^@(.*)/tests/") or ".")
Stub.root = root

local function noop() end
local Object = {}
-- Keys a real frame may not have: nil, not a method.
local FIELDS = { TitleText = true, TitleContainer = true }
Object.__index = function(t, k)
	local v = rawget(Object, k)
	if v ~= nil or FIELDS[k] then return v end
	return noop
end
function Object:SetScript(name, fn) self.scripts[name] = fn end
function Object:GetScript(name) return self.scripts[name] end
function Object:RegisterEvent(e)
	if Stub.unknownEvents[e] then error("unknown event " .. e) end
	self.events[e] = true
end
function Object:UnregisterEvent(e) self.events[e] = nil end
function Object:SetText(t) self.text = t end
function Object:GetText() return rawget(self, "text") end
function Object:Show()
	if not self.shown then
		self.shown = true
		if self.scripts.OnShow then self.scripts.OnShow(self) end
	end
end
function Object:IsShown() return self.shown end
function Object:Hide()
	if self.shown then
		self.shown = false
		if self.scripts.OnHide then self.scripts.OnHide(self) end
	end
end
function Object:SetChecked(v) self.checked = v end
function Object:GetChecked() return self.checked end
function Object:HasFocus() return false end
function Object:GetFrameLevel() return 1 end
function Object:CreateFontString()
	local fs = Stub.object()
	fs.SetTextColor = function(self, r, g, b, a) self.color = { r, g, b, a } end
	return fs
end
function Object:CreateTexture() return Stub.object() end
function Object:SetSize(w, h) self.w, self.h = w, h end
function Object:SetWidth(w) self.w = w end
function Object:SetHeight(h) self.h = h end
function Object:ClearAllPoints() self.points = {} end
function Object:SetPoint(point, rel, relPoint, x, y)
	if type(self.points) ~= "table" then self.points = {} end
	self.points[#self.points + 1] = { point, rel, relPoint, x, y }
	if point == "CENTER" and relPoint == "BOTTOMLEFT" then self.cx, self.cy = x, y end
end
function Object:GetCenter()
	local x, y = rawget(self, "cx"), rawget(self, "cy")
	return x or 100, y or 100
end
function Object:StartMoving() self.moving = true end
function Object:StopMovingOrSizing() self.moving = nil end
function Object:SetTextColor(r, g, b, a) self.color = { r, g, b, a } end

function Stub.object()
	return setmetatable({ scripts = {}, events = {}, shown = true, points = {} }, Object)
end

function Stub.install()
	Stub.frames = {}
	Stub.unknownEvents = {}
	Stub.printed = {}
	Stub.now = 1000 -- ms
	Stub.clockCalls = 0
	Stub.clockStep = 0
	Stub.lagged = true
	Stub.heapKB = 50000
	Stub.memory = {}
	Stub.memoryUpdates = 0
	Stub.addons = {}
	Stub.inCombat = false

	_G.debugprofilestop = function()
		Stub.clockCalls = Stub.clockCalls + 1
		local t = Stub.now
		Stub.now = Stub.now + Stub.clockStep
		return t
	end
	_G.GetTime = function() return Stub.now / 1000 end
	_G.time = function(t)
		if type(t) == "table" then return os.time(t) end
		return 1765400000
	end
	_G.date = function(f, at) return os.date(f or "%Y-%m-%d %H:%M", at or 1765400000) end
	_G.GetBuildInfo = function() return "1.60.1", "99999", "Dec 1 2026", 16001 end
	_G.GetLocale = function() return "enUS" end
	_G.InCombatLockdown = function() return Stub.inCombat end
	_G.GetRealZoneText = function() return "Orgrimmar" end
	_G.UnitName = function() return "Tester" end
	_G.GetSubZoneText = function() return "Valley of Strength" end
	_G.IsInInstance = function() return false, "none" end
	_G.IsShiftKeyDown = function() return Stub.shift end
	Stub.shift = false
	_G.print = function(s) Stub.printed[#Stub.printed + 1] = s end
	_G.SlashCmdList = {}
	_G.UIParent = Stub.object()
	_G.ChatFontNormal = {}
	_G.HitchDetectorDB = nil
	_G.CreateFrame = function()
		local f = Stub.object()
		f.shown = true
		Stub.frames[#Stub.frames + 1] = f
		return f
	end
	local realGC = collectgarbage
	_G.collectgarbage = function(opt, ...)
		if opt == "count" then return Stub.heapKB end
		return realGC(opt, ...)
	end
	_G.UpdateAddOnMemoryUsage = function() Stub.memoryUpdates = Stub.memoryUpdates + 1 end
	_G.GetAddOnMemoryUsage = function(name) return Stub.memory[name] end

	-- The addon list: { name, title, loaded }.
	_G.C_AddOns = {
		GetNumAddOns = function() return #Stub.addons end,
		GetAddOnInfo = function(i)
			local a
			if type(i) == "number" then a = Stub.addons[i] else
				for _, x in ipairs(Stub.addons) do if x[1] == i then a = x end end
			end
			if a then return a[1], a[2] end
		end,
		IsAddOnLoaded = function(i)
			local a = type(i) == "number" and Stub.addons[i]
			return a and a[3] ~= false or false
		end,
	}

	_G.Enum = { AddOnProfilerMetric = { SessionAverageTime = 0, RecentAverageTime = 1, EncounterAverageTime = 2, LastTime = 3, PeakTime = 4,
		CountTimeOver1Ms = 5, CountTimeOver5Ms = 6, CountTimeOver10Ms = 7, CountTimeOver50Ms = 8, CountTimeOver100Ms = 9 } }
	local M = _G.Enum.AddOnProfilerMetric
	-- Per addon: last (visible LastTime), next (this frame's work, visible from the next frame), recent, session,
	-- peak and counters.
	Stub.prof = { addons = {}, app = { last = 0, nextv = 0, peak = 0, c = { 0, 0, 0 } }, all = { last = 0, nextv = 0, peak = 0, c = { 0, 0, 0 } } }
	local function rec(name)
		local r = Stub.prof.addons[name]
		if not r then
			r = { last = 0, nextv = 0, recent = 0, session = 0, peak = 0, c = { 0, 0, 0 } }
			Stub.prof.addons[name] = r
		end
		return r
	end
	Stub.profRec = rec
	local function value(r, m)
		if m == M.LastTime then return r.last end
		if m == M.RecentAverageTime then return r.recent or 0 end
		if m == M.SessionAverageTime then return r.session or 0 end
		if m == M.PeakTime then return r.peak end
		if m == M.CountTimeOver5Ms then return r.c[1] end
		if m == M.CountTimeOver10Ms then return r.c[2] end
		if m == M.CountTimeOver50Ms then return r.c[3] end
		return 0
	end
	Stub.profilerCalls = 0
	_G.C_AddOnProfiler = {
		IsEnabled = function() return true end,
		GetAddOnMetric = function(name, m)
			Stub.profilerCalls = Stub.profilerCalls + 1
			local known = false
			for _, a in ipairs(Stub.addons) do if a[1] == name then known = true end end
			if not known and not Stub.prof.addons[name] then error("unknown addon " .. tostring(name)) end
			return value(rec(name), m)
		end,
		GetOverallMetric = function(m) Stub.profilerCalls = Stub.profilerCalls + 1 return value(Stub.prof.all, m) end,
		GetApplicationMetric = function(m) Stub.profilerCalls = Stub.profilerCalls + 1 return value(Stub.prof.app, m) end,
		GetTopKAddOnsForMetric = function(m, k)
			local list = {}
			for name, r in pairs(Stub.prof.addons) do list[#list + 1] = { addOnName = name, metricValue = value(r, m) } end
			table.sort(list, function(a, b) return a.metricValue > b.metricValue end)
			for i = #list, k + 1, -1 do list[i] = nil end
			return list
		end,
	}
end

-- Loads the addon's files as the client does, with one namespace.
function Stub.load()
	Stub.ns = {}
	local files = { "Core.lua", "UI.lua" }
	local bf = io.open(root .. "/HitchDetector/Button.lua", "r")
	if bf then bf:close(); files[#files + 1] = "Button.lua" end
	for _, file in ipairs(files) do
		local chunk = assert(loadfile(root .. "/HitchDetector/" .. file))
		chunk("HitchDetector", Stub.ns)
	end
	Stub.watcher = Stub.frames[1]
	return Stub.ns
end

function Stub.fire(event, ...)
	for _, f in ipairs(Stub.frames) do
		if f.events[event] and f.scripts.OnEvent then f.scripts.OnEvent(f, event, ...) end
	end
end

-- Login: the addon loads, the player logs in, enters the world and the loading screen ends.
function Stub.login()
	Stub.fire("ADDON_LOADED", "HitchDetector")
	Stub.fire("PLAYER_LOGIN")
	Stub.fire("PLAYER_ENTERING_WORLD", true, false)
	Stub.fire("LOADING_SCREEN_DISABLED")
end

local function counts(r, v)
	if v > 5 then r.c[1] = r.c[1] + 1 end
	if v > 10 then r.c[2] = r.c[2] + 1 end
	if v > 50 then r.c[3] = r.c[3] + 1 end
	if v > r.peak then r.peak = v end
end

-- A frame's figures become the profiler's: its LastTime, peaks and counters.
local function publish(P)
	for _, r in pairs(P.addons) do
		r.last = r.nextv
		counts(r, r.last)
	end
	P.app.last, P.all.last = P.app.nextv, P.all.nextv
	counts(P.app, P.app.last)
	counts(P.all, P.all.last)
end

-- One frame of `ms` ms; `work` = { [addon] = ms, game = ms } spent in it.
function Stub.frame(ms, work)
	work = work or {}
	local P = Stub.prof
	-- What was done in the frame before becomes visible now.
	if Stub.lagged then publish(P) end
	local all = 0
	for _, r in pairs(P.addons) do r.nextv = 0 end
	for name, v in pairs(work) do
		if name ~= "game" then
			all = all + v
			Stub.profRec(name).nextv = v
		end
	end
	P.all.nextv = all
	P.app.nextv = all + (work.game or 0)
	if not Stub.lagged then publish(P) end
	Stub.now = Stub.now + ms
	local fn = Stub.watcher.scripts.OnUpdate
	if fn then fn(Stub.watcher, ms / 1000) end
end

return Stub
