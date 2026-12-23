-- Hitch Detector: when the game hitches, which addons and how much of the
-- game itself took the time.
--
-- One OnUpdate measures each frame (its `elapsed`). A frame of the hitch
-- threshold or more is a hitch. The game's addon profiler (C_AddOnProfiler,
-- metric LastTime) gives each addon's time in the last finished frame; on this
-- client the figures read on a slow frame describe the frame before it, so a
-- hitch's addons are read on the frame after it as well and the reading whose
-- whole-game time is larger is kept.
--
-- Per frame it reads two numbers from the profiler (the whole game's and all
-- addons' last-frame time) and the recent average of RR addons in turn, which
-- adds up to each addon's estimated total. Everything else (the per-addon
-- counters, memory) is read on a hitch, every few seconds or on request.
--
-- It never hooks or wraps anything, writes into no game frame or setting and
-- sends nothing anywhere.

local ADDON, ns = ...
local Core = {}
ns.Core = Core
Core.VERSION = "0.1.1"

local floor, max, min, abs = math.floor, math.max, math.min, math.abs
local fmt, sort, concat = string.format, table.sort, table.concat
local pcall, type, tostring, tonumber, ipairs, pairs = pcall, type, tostring, tonumber, ipairs, pairs

local TOP = 5 -- addons kept per hitch
local RING = 100 -- hitches kept
local WORST = 5 -- largest hitches kept whatever the ring drops
local RR = 4 -- addons whose recent average is read per frame
local IN_HITCH_MS = 1 -- an addon "was in" a hitch with this much of it
local UI_EVERY = 1 -- seconds between window refreshes while it is shown
local CHAT_EVERY = 2 -- seconds between chat lines at most
local AFTER_LOADING = 3 -- a hitch this soon after a loading screen is tagged with it
local LOADING_FAILSAFE = 20 -- seconds after entering the world without a loading-screen-ended event
local REPORT_ADDONS = 15
local REPORT_LAST = 15
local REPORT_MEMORY = 10
local REPORT_CAP = 16000 -- characters of the last-session report; history is structured, not this text
local SESSION_ADDONS = 20 -- culprit addons kept with a saved session
local HISTORY_BYTES = 900 * 1024 -- whole SavedVariables estimate; defaults stay well under 1 MB
-- Memory is sampled on request by default: UpdateAddOnMemoryUsage walks every
-- addon's memory and, with many addons loaded, is a hitch of its own.
local DEFAULTS = { threshold = 50, chat = false, memInterval = 0, maxSessions = 20, maxHitches = 500 }
local SETTINGS_VERSION = 3
Core.DEFAULTS, Core.TOP, Core.RING, Core.REPORT_CAP = DEFAULTS, TOP, RING, REPORT_CAP
Core.SESSION_ADDONS, Core.HISTORY_BYTES = SESSION_ADDONS, HISTORY_BYTES

local clock = debugprofilestop
local gcount = collectgarbage
local flush, commas

-- Labels for the events noted as a hitch's context.
local EVENTS = {
	PLAYER_REGEN_DISABLED = "combat start",
	PLAYER_REGEN_ENABLED = "combat end",
	LOOT_OPENED = "loot",
	QUEST_ACCEPTED = "quest accepted",
	QUEST_TURNED_IN = "quest turned in",
	ZONE_CHANGED_NEW_AREA = "zone change",
	ZONE_CHANGED = "subzone change",
	ZONE_CHANGED_INDOORS = "subzone change",
	BAG_UPDATE_DELAYED = "bags",
	PLAYER_LEVEL_UP = "level up",
	PLAYER_TARGET_CHANGED = "target change",
	GROUP_ROSTER_UPDATE = "group change",
	MERCHANT_SHOW = "merchant",
	MAIL_SHOW = "mailbox",
	GOSSIP_SHOW = "gossip",
}

-- The game's profiler, when it is there and on.
local P, LAST, RECENT, SESSION, PEAK, O5, O10, O50
local appMetric, allMetric, addonMetric, topK

local function initProfiler()
	P = nil
	local p, M = C_AddOnProfiler, Enum and Enum.AddOnProfilerMetric
	LAST = M and M.LastTime
	if not (p and LAST and p.GetAddOnMetric and p.GetOverallMetric and p.GetApplicationMetric) then return end
	if p.IsEnabled and not p.IsEnabled() then return end
	local ok1, a = pcall(p.GetApplicationMetric, LAST)
	local ok2, b = pcall(p.GetOverallMetric, LAST)
	if not (ok1 and ok2 and type(a) == "number" and type(b) == "number") then return end
	P = p
	RECENT = M.RecentAverageTime or LAST
	SESSION, PEAK = M.SessionAverageTime, M.PeakTime
	O5, O10, O50 = M.CountTimeOver5Ms, M.CountTimeOver10Ms, M.CountTimeOver50Ms
	appMetric, allMetric, addonMetric = p.GetApplicationMetric, p.GetOverallMetric, p.GetAddOnMetric
	topK = type(p.GetTopKAddOnsForMetric) == "function" and p.GetTopKAddOnsForMetric or nil
end

function Core.HasProfiler() return P ~= nil end

-- Loaded addons, by folder name.
local A = C_AddOns or {}
local numAddOns = A.GetNumAddOns or GetNumAddOns
local addOnInfo = A.GetAddOnInfo or GetAddOnInfo
local isLoaded = A.IsAddOnLoaded or IsAddOnLoaded
local names, known, titles = {}, {}, {}

local function addName(name)
	if type(name) ~= "string" or known[name] then return end
	if P then
		local ok, v = pcall(addonMetric, name, RECENT)
		if not ok or type(v) ~= "number" then return end
	end
	known[name] = true
	names[#names + 1] = name
end

local function scanAddOns()
	if not (numAddOns and addOnInfo and isLoaded) then return end
	for i = 1, numAddOns() or 0 do
		local name = addOnInfo(i)
		if name and isLoaded(i) then addName(name) end
	end
end

local function clean(s)
	s = s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|T.-|t", ""):gsub("|A.-|a", "")
	return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

function Core.Title(name)
	local t = titles[name]
	if t == nil then
		local ok, _, title = pcall(addOnInfo, name)
		t = ok and type(title) == "string" and clean(title) or false
		if t == "" then t = false end
		titles[name] = t
	end
	return t or nil
end

-- "Folder (Title)", or the folder alone when the title is the same.
function Core.Label(name)
	local t = Core.Title(name)
	if t and t ~= name then return name .. " (" .. t .. ")" end
	return name
end

-- Settings and saved data.
local db, settings
local threshold, memEvery = DEFAULTS.threshold, DEFAULTS.memInterval

local function num(v, lo, hi, def)
	v = tonumber(v)
	if not v or v ~= v then return def end
	return min(hi, max(lo, floor(v + 0.5)))
end

local function capText(s)
	if type(s) ~= "string" then return nil end
	if #s > REPORT_CAP then s = s:sub(1, REPORT_CAP) .. "\n(cut here)" end
	return s
end

-- A game number, or nil when the client marked it secret.
local function safeNum(v)
	if issecretvalue and issecretvalue(v) then return nil end
	return tonumber(v)
end

local function safeText(v)
	if issecretvalue and issecretvalue(v) then return nil end
	if type(v) == "string" and v ~= "" then return v end
	return nil
end

local function playerName()
	return UnitName and safeText(UnitName("player")) or nil
end

local function zoneName()
	return GetRealZoneText and safeText(GetRealZoneText()) or nil
end

-- Rough size of a saved value, in bytes, for the history cap.
local function sizeOf(v, depth)
	depth = depth or 0
	if depth > 8 then return 8 end
	local t = type(v)
	if t == "string" then return #v + 8 end
	if t == "number" or t == "boolean" then return 8 end
	if t ~= "table" then return 0 end
	local n = 16
	for k, x in pairs(v) do n = n + sizeOf(k, depth + 1) + sizeOf(x, depth + 1) end
	return n
end

local function loadDB()
	local old = type(HitchDetectorDB) == "table" and HitchDetectorDB or {}
	local st = type(old.settings) == "table" and old.settings or {}
	settings = {
		threshold = num(st.threshold, 10, 1000, DEFAULTS.threshold),
		chat = st.chat == true,
		memInterval = st.memInterval == 0 and 0 or num(st.memInterval, 10, 3600, DEFAULTS.memInterval),
		maxSessions = num(st.maxSessions, 5, 100, DEFAULTS.maxSessions),
		maxHitches = num(st.maxHitches, 50, 2000, DEFAULTS.maxHitches),
		v = SETTINGS_VERSION,
	}
	-- 0.1.0 sampled every 60 s by default; an untouched 60 from then becomes on request.
	if (tonumber(st.v) or 1) < 2 and st.memInterval == 60 then settings.memInterval = 0 end
	local names = {}
	if type(old.names) == "table" then
		for i = 1, #old.names do
			if type(old.names[i]) == "string" then names[#names + 1] = old.names[i] end
		end
	end
	local sessions = {}
	if type(old.sessions) == "table" then
		for i = 1, #old.sessions do
			if type(old.sessions[i]) == "table" then sessions[#sessions + 1] = old.sessions[i] end
		end
	end
	local lastReport, lastReportAt = capText(old.lastReport), safeNum(old.lastReportAt)
	-- 0.1.1 kept only lastReport: keep that text as one history entry, once.
	if #sessions == 0 and lastReport then
		sessions[1] = { mig = 1, e = lastReportAt, r = lastReport }
	end
	local dashPos
	if type(old.dashPos) == "table" and type(old.dashPos[1]) == "number" and type(old.dashPos[2]) == "number" then
		dashPos = { old.dashPos[1], old.dashPos[2] }
	end
	db = { settings = settings, lastReport = lastReport, lastReportAt = lastReportAt, names = names, sessions = sessions, dashPos = dashPos }
	HitchDetectorDB = db
	threshold, memEvery = settings.threshold, settings.memInterval
end

function Core.Settings() return settings end

-- Session state; a new one on reset.
local S
local pending -- the hitch waiting for the next frame's profiler figures
local rr = 0
-- loading: "login" until the first loading screen ends, true in a later one.
local loading, loadDeadline, skipNext = "login", nil, true
local paused, started = false, false
local lastKB
local ownWork -- the frame whose OnUpdate did the addon's own heavy work (memory sample, baseline)
local uiNext, chatNext, uiOpen = 0, 0, false
local watcher

local function newSession()
	return {
		seconds = 0, frames = 0, frameMs = 0, appMs = 0, allMs = 0,
		hitchCount = 0, hitchMs = 0, worst = 0,
		ring = {}, head = 0, n = 0, worstList = {},
		addons = {},
		allocKB = 0, gcSteps = 0, gcFreedKB = 0,
		loadingScreens = 0,
		own = { watch = 0, events = 0, mem = 0, ui = 0, base = 0, other = 0 },
		memSamples = 0, nextMem = memEvery,
		startedAt = time and time() or nil,
		log = {}, dropN = 0, dropMs = 0, samples = {},
	}
end
S = newSession()

local function rec(name)
	local r = S.addons[name]
	if not r then
		r = { est = 0, seen = S.frames, hitches = 0, hitchMs = 0, hitchMax = 0 }
		S.addons[name] = r
	end
	return r
end

-- A new session, with a record for each loaded addon from its first frame.
local function fresh()
	S = newSession()
	for i = 1, #names do rec(names[i]) end
end

-- This frame's events, by label, at most six.
local fe, feN, feSeen = {}, 0, {}
local function note(label)
	if not label or feSeen[label] or feN >= 6 then return end
	feN = feN + 1
	fe[feN] = label
	feSeen[label] = true
end
local function clearEvents()
	for i = 1, feN do
		feSeen[fe[i]] = nil
		fe[i] = nil
	end
	feN = 0
end

-- The counters the profiler keeps since it started: frames over 5, 10 and
-- 50 ms and the peak.
local function four(f, x)
	if x ~= nil then return { f(x, O5) or 0, f(x, O10) or 0, f(x, O50) or 0, f(x, PEAK) or 0 } end
	return { f(O5) or 0, f(O10) or 0, f(O50) or 0, f(PEAK) or 0 }
end
local function counters(f, x)
	if not (P and O5 and O10 and O50 and PEAK) then return nil end
	local ok, v = pcall(four, f, x)
	return ok and v or nil
end

local function takeBase()
	if not P then return end
	local t0 = clock()
	local base = {}
	for i = 1, #names do base[names[i]] = counters(addonMetric, names[i]) end
	S.base, S.baseAll, S.baseApp = base, counters(allMetric), counters(appMetric)
	S.own.base = S.own.base + (clock() - t0)
	ownWork = S.frames
end

-- The game's own addons are secure: GetAddOnMemoryUsage raises an error for
-- them ("Cannot get memory usage for secure AddOns"). They are never asked;
-- any other name that raises once is not asked again.
local noMemory = {}
local isSecure = A.IsAddOnSecure or IsAddOnSecure
local function memoryAllowed(name)
	if noMemory[name] then return false end
	if name:sub(1, 9) == "Blizzard_" then noMemory[name] = true; return false end
	if isSecure then
		local ok, sec = pcall(isSecure, name)
		if ok and sec then noMemory[name] = true; return false end
	end
	return true
end

-- Each loaded addon's memory, in KB.
local function sampleMemory()
	if not (UpdateAddOnMemoryUsage and GetAddOnMemoryUsage) then return false end
	local t0 = clock()
	UpdateAddOnMemoryUsage()
	local m = {}
	for i = 1, #names do
		local name = names[i]
		if memoryAllowed(name) then
			local ok, kb = pcall(GetAddOnMemoryUsage, name)
			if not ok then noMemory[name] = true elseif kb then m[name] = kb end
		end
	end
	local s = S
	if not s.memFirst then s.memFirst, s.memFirstAt = m, s.seconds end
	s.mem, s.memAt, s.memLua = m, s.seconds, gcount("count")
	s.memSamples = s.memSamples + 1
	s.own.mem = s.own.mem + (clock() - t0)
	ownWork = s.frames
	return true
end

-- The addons with the most time in the last finished frame.
local function readTop()
	local out = {}
	if topK then
		local ok, list = pcall(topK, LAST, TOP)
		if ok and type(list) == "table" then
			for _, r in ipairs(list) do
				local v = type(r) == "table" and tonumber(r.metricValue)
				if v and v > 0 and type(r.addOnName) == "string" then out[#out + 1] = { r.addOnName, v } end
			end
			sort(out, function(a, b) return a[2] > b[2] end)
			return out
		end
	end
	for i = 1, #names do
		local v = addonMetric(names[i], LAST)
		if v and v > 0 then
			local j = #out + 1
			while j > 1 and out[j - 1][2] < v do j = j - 1 end
			if j <= TOP then
				table.insert(out, j, { names[i], v })
				out[TOP + 1] = nil
			end
		end
	end
	return out
end

local function ms(v)
	if not v then return "?" end
	if v >= 100 then return fmt("%.0f", v) end
	if v >= 10 then return fmt("%.1f", v) end
	return fmt("%.2f", v)
end
Core.ms = ms

local function duration(sec)
	sec = floor((sec or 0) + 0.5)
	local h, m, s = floor(sec / 3600), floor(sec % 3600 / 60), sec % 60
	if h > 0 then return fmt("%dh %02dm", h, m) end
	if m > 0 then return fmt("%dm %02ds", m, s) end
	return fmt("%ds", s)
end
Core.duration = duration

local function mb(kb) return kb >= 1024 and fmt("%.1f MB", kb / 1024) or fmt("%.0f KB", kb) end

-- "Questie 41.2, Zygor 9.00" for a hitch's first n addons.
local function topText(h, n)
	local out = {}
	for i = 1, min(n, h.top and #h.top or 0) do out[i] = h.top[i][1] .. " " .. ms(h.top[i][2]) end
	return concat(out, ", ")
end

local function place(h)
	local p = h.zone or ""
	if h.sub and h.sub ~= "" and h.sub ~= h.zone then p = p ~= "" and (p .. " - " .. h.sub) or h.sub end
	if h.inst then p = p .. " (" .. h.inst .. ")" end
	return p
end

-- One hitch in a line. long: the game/addons split and its context too.
function Core.HitchLine(h, long)
	local parts = { duration(h.t), ms(h.ms) .. " ms" }
	if long and h.app then
		parts[#parts + 1] = fmt("addons %s, game %s, unmeasured %s", ms(h.all), ms(max(0, h.app - h.all)), ms(max(0, h.ms - h.app)))
	end
	if h.pending then
		parts[#parts + 1] = "(reading)"
	elseif h.top and #h.top > 0 then
		parts[#parts + 1] = topText(h, 3)
	elseif P then
		parts[#parts + 1] = "no addon time"
	end
	if long then
		if h.combat then parts[#parts + 1] = "in combat" end
		local p = place(h)
		if p ~= "" then parts[#parts + 1] = p end
		if h.events then parts[#parts + 1] = "events: " .. h.events end
		if h.tags then parts[#parts + 1] = h.tags end
		if h.heapKB and h.heapKB <= -1024 then
			parts[#parts + 1] = "Lua garbage collection freed " .. mb(-h.heapKB)
		elseif h.heapKB and h.heapKB >= 1024 then
			parts[#parts + 1] = "Lua memory +" .. mb(h.heapKB)
		end
	end
	return concat(parts, " · ")
end

local function chatLine(h)
	if not (settings and settings.chat) then return end
	local now = S.seconds
	if now < chatNext then return end
	chatNext = now + CHAT_EVERY
	local who = h.top and #h.top > 0 and (": " .. topText(h, 3)) or ""
	print(fmt("|cff33bbffHitch Detector|r: %s ms hitch%s%s", ms(h.ms), who, h.combat and " (in combat)" or ""))
end

-- A hitch's addons: this frame's reading or the one before, whichever has
-- the larger whole-game time (consumed: the reading before already went to
-- the previous hitch).
local function finalize(h, app, all)
	local top
	if P then
		if app and (h.noA or app >= (h.app0 or 0)) then
			h.app, h.all = app, all
			top = readTop()
		elseif not h.noA then
			h.app, h.all = h.app0, h.all0
			top = h.top0
		end
	end
	h.app0, h.all0, h.top0, h.noA, h.pending = nil, nil, nil, nil, nil
	h.top = top or {}
	for _, e in ipairs(h.top) do
		if e[2] >= IN_HITCH_MS then
			local r = rec(e[1])
			r.hitches = r.hitches + 1
			r.hitchMs = r.hitchMs + e[2]
			if e[2] > r.hitchMax then r.hitchMax = e[2] end
		end
	end
	chatLine(h)
	-- Full sample for scoring; the saved log keeps the worst records only.
	local sample = {
		at = time and time() or 0, t = h.t, ms = h.ms, app = h.app, all = h.all,
		combat = h.combat, tags = h.tags, heapKB = h.heapKB, events = h.events, top = {},
	}
	for i = 1, min(3, #h.top) do sample.top[i] = { h.top[i][1], h.top[i][2] } end
	if S.samples and #S.samples < 4000 then S.samples[#S.samples + 1] = sample end
	-- Compact live log for the saved session: time, length, top culprits.
	local log = S.log
	if log then
		local row = sample
		log[#log + 1] = row
		local cap = settings and settings.maxHitches or DEFAULTS.maxHitches
		if #log > cap then
			local worst = 1
			for i = 2, #log do if log[i].ms < log[worst].ms then worst = i end end
			S.dropN = (S.dropN or 0) + 1
			S.dropMs = (S.dropMs or 0) + log[worst].ms
			table.remove(log, worst)
		end
	end
end

local function newHitch(frameMs, app, all, consumed, dkb)
	local s = S
	local h = { t = s.seconds, ms = frameMs, app0 = app, all0 = all, noA = consumed, heapKB = dkb, pending = true }
	if P and not consumed then h.top0 = readTop() end
	local combat = InCombatLockdown and InCombatLockdown()
	if issecretvalue and issecretvalue(combat) then combat = nil end
	h.combat = combat or nil
	h.zone = GetRealZoneText and GetRealZoneText() or nil
	h.sub = GetSubZoneText and GetSubZoneText() or nil
	if IsInInstance then
		local inside, kind = IsInInstance()
		if inside and kind and kind ~= "none" then h.inst = kind end
	end
	if feN > 0 then h.events = concat(fe, ", ", 1, feN) end
	local tags
	if s.loadingEnd and s.seconds - s.loadingEnd <= AFTER_LOADING then tags = "just after a loading screen" end
	if ownWork and ownWork == s.frames - 1 then
		tags = (tags and (tags .. "; ") or "") .. "Hitch Detector sampled memory or its baseline just before"
	end
	h.tags = tags
	s.hitchCount = s.hitchCount + 1
	s.hitchMs = s.hitchMs + frameMs
	if frameMs > s.worst then s.worst = frameMs end
	s.head = s.head % RING + 1
	s.ring[s.head] = h
	if s.n < RING then s.n = s.n + 1 end
	local w = s.worstList
	local i = #w + 1
	while i > 1 and w[i - 1].ms < frameMs do i = i - 1 end
	if i <= WORST then
		table.insert(w, i, h)
		w[WORST + 1] = nil
	end
	return h
end

local function dropPending()
	if pending then
		finalize(pending)
		pending = nil
	end
end

local function onUpdate(_, elapsed)
	local t0 = clock()
	local s = S
	if loading or skipNext then
		dropPending()
		clearEvents()
		if loading and loadDeadline and GetTime() >= loadDeadline then loading, loadDeadline = false, nil end
		if not loading then skipNext = false end
		lastKB = gcount("count")
		s.own.watch = s.own.watch + (clock() - t0)
		return
	end
	elapsed = safeNum(elapsed)
	if not elapsed then
		s.own.watch = s.own.watch + (clock() - t0)
		return
	end
	local frameMs = elapsed * 1000
	local frames = s.frames + 1
	s.frames = frames
	s.seconds = s.seconds + elapsed
	s.frameMs = s.frameMs + frameMs
	if not s.based then
		s.based = true
		takeBase()
		if memEvery > 0 then sampleMemory() end
	end
	local app, all
	if P then
		app, all = safeNum(appMetric(LAST)) or 0, safeNum(allMetric(LAST)) or 0
		s.appMs = s.appMs + app
		s.allMs = s.allMs + all
	end
	local consumed = false
	if pending then
		finalize(pending, app, all)
		pending = nil
		consumed = true
	end
	local kb = gcount("count")
	local dkb = lastKB and kb - lastKB or 0
	lastKB = kb
	if dkb > 0 then
		s.allocKB = s.allocKB + dkb
	elseif dkb <= -1024 then
		s.gcSteps = s.gcSteps + 1
		s.gcFreedKB = s.gcFreedKB - dkb
	end
	if frameMs >= threshold then pending = newHitch(frameMs, app, all, consumed, dkb) end
	local n = #names
	if P and n > 0 then
		local ad, addons = s.addons, n < RR and n or RR
		for _ = 1, addons do
			rr = rr % n + 1
			local name = names[rr]
			local r = ad[name] or rec(name)
			local v = addonMetric(name, RECENT)
			if v and v > 0 then r.est = r.est + v * (frames - r.seen) end
			r.seen = frames
		end
	end
	if feN > 0 then clearEvents() end
	if memEvery > 0 and s.seconds >= s.nextMem then
		sampleMemory()
		s.nextMem = s.seconds + memEvery
	end
	if uiOpen and s.seconds >= uiNext then
		uiNext = s.seconds + UI_EVERY
		local t1 = clock()
		ns.UI.Refresh()
		s.own.ui = s.own.ui + (clock() - t1)
	end
	s.own.watch = s.own.watch + (clock() - t0)
end

-- Starts the watcher; the frame after it only sets the reference.
local function run()
	skipNext = true
	watcher:SetScript("OnUpdate", onUpdate)
end

local function start()
	if started then return end
	started = true
	initProfiler()
	scanAddOns()
	fresh()
	if not paused then run() end
end

local function nameIndex()
	local ix = {}
	for i, name in ipairs(db.names or {}) do ix[name] = i end
	return ix
end

local function intern(ix, name)
	local id = ix[name]
	if id then return id end
	db.names[#db.names + 1] = name
	id = #db.names
	ix[name] = id
	return id
end

-- Hitch record, one string: at,ms,addonId,addonMs[,addonId,addonMs...]
-- Addon ids point into db.names. A string stays small in SavedVariables.
local function packRow(ix, row)
	local out = { tostring(row.at or 0), tostring(floor((row.ms or 0) + 0.5)) }
	for i = 1, min(3, row.top and #row.top or 0) do
		local name, took = row.top[i][1], row.top[i][2]
		if type(name) == "string" and took then
			out[#out + 1] = tostring(intern(ix, name))
			out[#out + 1] = tostring(floor(took * 10 + 0.5) / 10)
		end
	end
	local packed = concat(out, ",")
	-- Context suffix, ignored by older readers that only split the numbers before it:
	-- combat flag, loading flag, heap KB.
	local combat = row.combat and 1 or 0
	local loading = (row.tags and row.tags:find("loading screen", 1, true)) and 1 or 0
	return packed .. ";" .. combat .. "," .. loading .. "," .. tostring(floor(row.heapKB or 0))
end

local function hitchMs(row)
	if type(row) == "string" then return tonumber(row:match("^[^,]+,([^,]+)")) or 0 end
	if type(row) == "table" then return row[2] or row.ms or 0 end
	return 0
end

-- Decode a saved hitch into ms and { name, ms } culprits.
function Core.DecodeHitch(row)
	if type(row) == "table" then return row end
	if type(row) ~= "string" then return nil end
	local body, ctx = row:match("^([^;]*);?(.*)$")
	local nums = {}
	for n in (body or row):gmatch("[^,]+") do nums[#nums + 1] = tonumber(n) end
	local combat, loading, heap
	if ctx and ctx ~= "" then
		local c = {}
		for n in ctx:gmatch("[^,]+") do c[#c + 1] = tonumber(n) end
		combat, loading, heap = c[1] == 1, c[2] == 1, c[3]
	end
	local top = {}
	for i = 3, #nums, 2 do
		local name = Core.AddonName(nums[i])
		if name then top[#top + 1] = { name, nums[i + 1] } end
	end
	return {
		at = nums[1], ms = nums[2], top = top, combat = combat or nil,
		tags = loading and "just after a loading screen" or nil, heapKB = heap,
	}
end

local function trimHitchList(list, cap)
	if type(list) ~= "table" or #list <= cap then return 0, 0 end
	sort(list, function(a, b) return hitchMs(a) > hitchMs(b) end)
	local dropN, dropMs = 0, 0
	for i = #list, cap + 1, -1 do
		dropN = dropN + 1
		dropMs = dropMs + hitchMs(list[i])
		list[i] = nil
	end
	return dropN, dropMs
end

-- Drop unused addon names and rewrite ids.
local function reindexNames()
	local used, names = {}, {}
	for _, rec in ipairs(db.sessions) do
		if type(rec.a) == "table" then
			for _, a in ipairs(rec.a) do used[a[1]] = true end
		end
		if type(rec.h) == "table" then
			for _, h in ipairs(rec.h) do
				if type(h) == "string" then
					local i = 0
					local body = h:match("^[^;]*") or h
					for n in body:gmatch("[^,]+") do
						i = i + 1
						if i >= 3 and (i % 2) == 1 then used[tonumber(n)] = true end
					end
				elseif type(h) == "table" then
					for i = 3, #h, 2 do used[h[i]] = true end
				end
			end
		end
	end
	local map = {}
	for i, name in ipairs(db.names or {}) do
		if used[i] then
			names[#names + 1] = name
			map[i] = #names
		end
	end
	for _, rec in ipairs(db.sessions) do
		if type(rec.a) == "table" then
			for _, a in ipairs(rec.a) do a[1] = map[a[1]] or a[1] end
		end
		if type(rec.h) == "table" then
			for hi, h in ipairs(rec.h) do
				if type(h) == "string" then
					local nums, i = {}, 0
					local body, suffix = h:match("^([^;]*)(;.*)$")
					body = body or h
					for n in body:gmatch("[^,]+") do
						i = i + 1
						local v = tonumber(n)
						if i >= 3 and (i % 2) == 1 then v = map[v] or v end
						nums[i] = tostring(v)
					end
					rec.h[hi] = concat(nums, ",") .. (suffix or "")
				elseif type(h) == "table" then
					for i = 3, #h, 2 do h[i] = map[h[i]] or h[i] end
				end
			end
		end
	end
	db.names = names
end

-- Keep the last N sessions, the hitch cap, and the size ceiling. Oldest first out.
local function pruneHistory()
	if not (db and db.sessions and settings) then return end
	local list = db.sessions
	for _, rec in ipairs(list) do
		if type(rec.h) == "table" then
			local dropN, dropMs = trimHitchList(rec.h, settings.maxHitches)
			if dropN > 0 then
				rec.x = (rec.x or 0) + dropN
				rec.xm = (rec.xm or 0) + dropMs
			end
		end
	end
	while #list > settings.maxSessions do list[#list] = nil end
	while #list > 1 and sizeOf(db) > HISTORY_BYTES do list[#list] = nil end
	reindexNames()
end

-- Snapshot the live session into history (newest first). Empty sessions are skipped.
local function archiveSession()
	if not db then return end
	dropPending()
	local s = S
	if (s.frames or 0) <= 0 and (s.hitchCount or 0) <= 0 then return end
	flush()
	db.names = db.names or {}
	local ix = nameIndex()
	local addons = {}
	for name, r in pairs(s.addons) do
		if r.hitches > 0 then
			addons[#addons + 1] = { name = name, hitches = r.hitches, hitchMs = r.hitchMs, hitchMax = r.hitchMax }
		end
	end
	sort(addons, function(a, b) return a.hitchMs > b.hitchMs end)
	local packed = {}
	for i = 1, min(SESSION_ADDONS, #addons) do
		local a = addons[i]
		packed[i] = { intern(ix, a.name), a.hitches, a.hitchMs, a.hitchMax }
	end
	local hitches = {}
	for i, row in ipairs(s.log or {}) do hitches[i] = packRow(ix, row) end
	local rec = {
		s = s.startedAt, e = time and time() or nil,
		c = playerName(), z = zoneName(),
		d = s.seconds, f = s.frames, n = s.hitchCount, m = s.hitchMs, w = s.worst, th = threshold,
		a = packed, h = hitches,
	}
	if (s.dropN or 0) > 0 then rec.x, rec.xm = s.dropN, s.dropMs end
	if ns.Stats then
		local sum = ns.Stats.Summarize(s.samples or {}, s.seconds, s.hitchMs)
		rec.sc, rec.gr = sum.score, sum.grade
	end
	table.insert(db.sessions, 1, rec)
	pruneHistory()
end

local function save()
	if not db then return end
	archiveSession()
	db.lastReport = capText(Core.Report(true))
	db.lastReportAt = time and time() or nil
end

local function onEvent(_, event, a1, a2)
	local t0 = clock()
	if event == "ADDON_LOADED" then
		if a1 == ADDON then
			loadDB()
			S.nextMem = memEvery
		elseif started then
			addName(a1)
			if known[a1] then
				rec(a1)
				if S.base then S.base[a1] = counters(addonMetric, a1) end
			end
			note("loaded " .. tostring(a1))
		end
	elseif event == "PLAYER_LOGIN" then
		start()
	elseif event == "PLAYER_LOGOUT" then
		save()
	elseif event == "LOADING_SCREEN_ENABLED" then
		loading = true
		dropPending()
	elseif event == "LOADING_SCREEN_DISABLED" then
		if loading then
			if loading == true then S.loadingScreens = S.loadingScreens + 1 end
			loading, loadDeadline, skipNext = false, nil, true
			S.loadingEnd = S.seconds
		end
		note("loading screen ended")
	elseif event == "PLAYER_ENTERING_WORLD" then
		note(a1 and "login" or a2 and "reload" or "entering world")
		if loading then loadDeadline = GetTime() + LOADING_FAILSAFE end
	else
		note(EVENTS[event])
	end
	S.own.events = S.own.events + (clock() - t0)
end

watcher = CreateFrame("Frame")
watcher:SetScript("OnEvent", onEvent)
for _, e in ipairs({ "ADDON_LOADED", "PLAYER_LOGIN", "PLAYER_LOGOUT", "PLAYER_ENTERING_WORLD", "LOADING_SCREEN_ENABLED", "LOADING_SCREEN_DISABLED" }) do
	watcher:RegisterEvent(e)
end
for e in pairs(EVENTS) do pcall(watcher.RegisterEvent, watcher, e) end

-- Controls.

function Core.IsPaused() return paused end
function Core.IsRunning() return started and not paused end

function Core.Pause()
	if paused then return false end
	paused = true
	dropPending()
	watcher:SetScript("OnUpdate", nil)
	return true
end

function Core.Resume()
	if not paused then return false end
	paused = false
	if started then run() end
	return true
end

function Core.Reset()
	archiveSession()
	pending = nil
	fresh()
	rr, lastKB, ownWork, uiNext, chatNext = 0, nil, nil, 0, 0
	skipNext = true
	clearEvents()
end

-- Changes a setting; returns its new value, or nil for a bad one.
function Core.Set(key, value)
	if not settings then return nil end
	if key == "threshold" then
		local v = tonumber(value)
		if not v then return nil end
		settings.threshold = num(v, 10, 1000, DEFAULTS.threshold)
		threshold = settings.threshold
		return threshold
	elseif key == "chat" then
		settings.chat = value and true or false
		return settings.chat
	elseif key == "memInterval" then
		local v = tonumber(value)
		if not v then return nil end
		settings.memInterval = v <= 0 and 0 or num(v, 10, 3600, DEFAULTS.memInterval)
		memEvery = settings.memInterval
		S.nextMem = S.seconds + memEvery
		return memEvery
	elseif key == "maxSessions" then
		local v = tonumber(value)
		if not v then return nil end
		settings.maxSessions = num(v, 5, 100, DEFAULTS.maxSessions)
		pruneHistory()
		return settings.maxSessions
	elseif key == "maxHitches" then
		local v = tonumber(value)
		if not v then return nil end
		settings.maxHitches = num(v, 50, 2000, DEFAULTS.maxHitches)
		pruneHistory()
		return settings.maxHitches
	end
	return nil
end

-- Samples memory now (on request).
function Core.SampleMemory() return sampleMemory() end

-- The window, while shown, is refreshed from the watcher once a second.
function Core.SetWindowOpen(open)
	uiOpen = open and true or false
	uiNext = 0
end

function Core.Session() return S end
function Core.LiveSummary()
	if not ns.Stats then return nil end
	return ns.Stats.Summarize(S.samples or {}, S.seconds, S.hitchMs)
end
function Core.LastReport() return db and db.lastReport, db and db.lastReportAt end
function Core.Sessions() return db and db.sessions or {} end
function Core.HistorySize() return db and sizeOf(db) or 0 end
function Core.AddonName(id) return db and db.names and db.names[id] or nil end

-- Long names for a stored session, including the first saved format.
function Core.SessionView(rec)
	if not rec then return nil end
	if rec.mig or rec.migrated then
		return { mig = true, startAt = rec.startAt or rec.e, endAt = rec.endAt or rec.e, report = rec.r or rec.report }
	end
	return {
		startAt = rec.s or rec.startAt, endAt = rec.e or rec.endAt,
		char = rec.c, zone = rec.z,
		seconds = rec.d or rec.seconds, frames = rec.f or rec.frames,
		hitchCount = rec.n or rec.hitchCount, hitchMs = rec.m or rec.hitchMs, worst = rec.w or rec.worst,
		threshold = rec.th or rec.threshold,
		dropN = rec.x or 0, dropMs = rec.xm or 0,
		addons = rec.a or rec.addons, hitches = rec.h or rec.hitches,
	}
end

-- Parse YYYY-MM-DD or YYYY-MM-DDTHH:MM as local time. endOfDay: a date alone
-- means 23:59:59 that day.
function Core.ParseWhen(text, endOfDay)
	if type(text) ~= "string" then return nil end
	local y, m, d, hh, mm = text:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)[Tt](%d%d):(%d%d)$")
	if not y then
		y, m, d = text:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
		if not y then return nil end
		hh, mm = endOfDay and 23 or 0, endOfDay and 59 or 0
		if not time then return nil end
		return time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = hh, min = mm, sec = endOfDay and 59 or 0 })
	end
	if not time then return nil end
	return time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = tonumber(hh), min = tonumber(mm), sec = 0 })
end

local function stamp(at)
	if at and date then return date("%Y-%m-%d %H:%M", at) end
	return "?"
end
Core.Stamp = stamp

-- Sessions whose start or end falls in [fromAt, toAt], newest first.
-- Either bound may be nil.
function Core.SessionsBetween(fromAt, toAt)
	local out = {}
	for i, raw in ipairs(Core.Sessions()) do
		local rec = Core.SessionView(raw)
		local a, b = rec.startAt or rec.endAt, rec.endAt or rec.startAt
		if a and b then
			if (not fromAt or b >= fromAt) and (not toAt or a <= toAt) then
				out[#out + 1] = { n = i, rec = rec }
			end
		elseif not fromAt and not toAt then
			out[#out + 1] = { n = i, rec = rec }
		end
	end
	return out
end

function Core.SessionLine(n, rec)
	rec = Core.SessionView(rec or Core.Sessions()[n])
	if not rec then return nil end
	local when = stamp(rec.startAt) .. " to " .. stamp(rec.endAt)
	if rec.mig then
		return fmt("%d. %s · saved report from an earlier version", n, stamp(rec.endAt))
	end
	local who = rec.char and (" · " .. rec.char) or ""
	local where = rec.zone and (" · " .. rec.zone) or ""
	return fmt("%d. %s%s%s · %s · %d hitch%s · %.1f s", n, when, who, where, duration(rec.seconds),
		rec.hitchCount or 0, (rec.hitchCount or 0) == 1 and "" or "es", (rec.hitchMs or 0) / 1000)
end

-- Plain-text report of a saved session.
function Core.SessionReport(n)
	local rec = Core.SessionView(Core.Sessions()[n])
	if not rec then return nil end
	if rec.mig and rec.report then return rec.report end
	local L = {}
	local function add(line) L[#L + 1] = line end
	add(fmt("Hitch Detector %s session %d · %s to %s", Core.VERSION, n, stamp(rec.startAt), stamp(rec.endAt)))
	if rec.char or rec.zone then
		add(fmt("%s%s", rec.char or "", rec.zone and ((rec.char and " · " or "") .. rec.zone) or ""))
	end
	add(fmt("Session: %s measured · %s frames", duration(rec.seconds), commas(rec.frames or 0)))
	add(fmt("Hitches (frames of %d ms or more): %d%s", rec.threshold or threshold, rec.hitchCount or 0,
		(rec.hitchCount or 0) > 0 and fmt(" · worst %s ms · %.1f s in all", ms(rec.worst), (rec.hitchMs or 0) / 1000) or ""))
	if rec.score or (Core.Sessions()[n] and Core.Sessions()[n].sc) then
		local raw = Core.Sessions()[n]
		add(fmt("Smoothness: %d (%s)", raw.sc or 0, raw.gr or "?"))
	end
	if (rec.dropN or 0) > 0 then
		add(fmt("Kept the worst hitch records; %d smaller hitch%s (%.1f s) are in the totals only.",
			rec.dropN, rec.dropN == 1 and "" or "es", (rec.dropMs or 0) / 1000))
	end
	add("")
	local addons = rec.addons or {}
	if #addons > 0 then
		add("Culprit addons, most hitch time first (hitches it was in · hitch ms · worst ms · share of hitch time):")
		for i, a in ipairs(addons) do
			local name = a.name or Core.AddonName(a[1]) or "?"
			local hitches, hitchMs, hitchMax = a.hitches or a[2], a.hitchMs or a[3], a.hitchMax or a[4]
			local share = (rec.hitchMs or 0) > 0 and fmt("%.1f%%", (hitchMs or 0) * 100 / rec.hitchMs) or "-"
			add(fmt("%2d. %s · %d · %s · %s · %s", i, Core.Label(name), hitches or 0, ms(hitchMs), ms(hitchMax), share))
		end
		add("")
	end
	local hitches = rec.hitches or {}
	if #hitches > 0 then
		add(fmt("Saved hitch records, newest first (%d):", #hitches))
		for i = #hitches, 1, -1 do
			local h = Core.DecodeHitch(hitches[i])
			if h then
				local parts = { ms(h.ms) .. " ms" }
				for _, e in ipairs(h.top or {}) do parts[#parts + 1] = e[1] .. " " .. ms(e[2]) end
				add("  " .. concat(parts, " · "))
			end
		end
	else
		add("No hitches in this session.")
	end
	return concat(L, "\n")
end

-- The newest n hitches, newest first.
function Core.LastHitches(n)
	local s, out = S, {}
	for i = 0, min(n, s.n) - 1 do out[#out + 1] = s.ring[(s.head - 1 - i) % RING + 1] end
	return out
end

local function avg(r) return S.frames > 0 and r.est / S.frames or 0 end

-- Addons with time or hitches, the most time per frame first.
function Core.TopAddons(n)
	local list = {}
	for name, r in pairs(S.addons) do
		if r.est > 0 or r.hitches > 0 then list[#list + 1] = { name = name, avg = avg(r), hitches = r.hitches, hitchMs = r.hitchMs } end
	end
	sort(list, function(a, b)
		if a.avg ~= b.avg then return a.avg > b.avg end
		return a.hitchMs > b.hitchMs
	end)
	for i = #list, (n or #list) + 1, -1 do list[i] = nil end
	return list
end

-- Brings every addon's estimate up to this frame.
flush = function()
	if not P then return end
	local frames = S.frames
	for i = 1, #names do
		local r = rec(names[i])
		local v = addonMetric(names[i], RECENT)
		if v and v > 0 then r.est = r.est + v * (frames - r.seen) end
		r.seen = frames
	end
end

-- The per-frame cost, ms.
function Core.OwnCost()
	local s = S
	local o = s.own
	local f = max(1, s.frames)
	return (o.watch + o.events) / f, o
end

function Core.Status()
	local s = S
	local state = not started and "Starting" or paused and "Paused" or (loading and "Waiting for the loading screen") or "Running"
	return fmt("%s · %s · %d hitch%s of %d ms or more%s", state, duration(s.seconds), s.hitchCount, s.hitchCount == 1 and "" or "es",
		threshold, s.hitchCount > 0 and (" · worst " .. ms(s.worst) .. " ms") or "")
end

commas = function(n)
	local s = tostring(floor(n))
	local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	return (out:gsub("^,", ""))
end

local function delta(now, base, i)
	if not now then return nil end
	return now[i] - (base and base[i] or 0)
end

-- The plain-text report. quiet: no fresh memory sample (at logout).
function Core.Report(quiet)
	local t0 = clock()
	local s = S
	if not quiet and started then sampleMemory() end
	flush()
	local L = {}
	local function add(line) L[#L + 1] = line end
	local sum = ns.Stats and ns.Stats.Summarize(s.samples or {}, s.seconds, s.hitchMs)
	add(fmt("Hitch Detector %s report%s", Core.VERSION, date and (" · " .. date("%Y-%m-%d %H:%M")) or ""))
	add("")
	add("Summary")
	if sum then
		add(fmt("  Smoothness: %d (%s)", sum.score, sum.grade))
		add("  Top problem: " .. sum.problem)
		add(fmt("  Hitch rate: %.1f a minute · median %s ms · p95 %s ms · worst %s ms",
			sum.rate, ms(sum.median), ms(sum.p95), ms(sum.worst)))
	end
	if GetBuildInfo then
		local version, build, _, toc = GetBuildInfo()
		add(fmt("Client: %s build %s (interface %s)%s", tostring(version), tostring(build), tostring(toc), GetLocale and (", " .. GetLocale()) or ""))
	end
	local f = max(1, s.frames)
	add(fmt("Session: %s measured%s · %s frames · %s ms a frame on average (%.0f fps)", duration(s.seconds), paused and " (paused now)" or "",
		commas(s.frames), ms(s.frameMs / f), s.frameMs > 0 and s.frames * 1000 / s.frameMs or 0))
	add(fmt("Hitches (frames of %d ms or more): %d%s", threshold, s.hitchCount,
		s.hitchCount > 0 and fmt(" · worst %s ms · %.1f s in all", ms(s.worst), s.hitchMs / 1000) or ""))
	if s.loadingScreens > 0 then add(fmt("Loading screens: %d (not counted as hitches)", s.loadingScreens)) end
	if P then
		add(fmt("Time per frame on average: addons %s ms · game %s ms · unmeasured %s ms (drawing, waiting, loading)",
			ms(s.allMs / f), ms(max(0, s.appMs - s.allMs) / f), ms(max(0, s.frameMs - s.appMs) / f)))
		local app, all = counters(appMetric), counters(allMetric)
		if app and all then
			add(fmt("Frames over 5/10/50 ms: whole game %d/%d/%d · all addons together %d/%d/%d",
				delta(app, s.baseApp, 1), delta(app, s.baseApp, 2), delta(app, s.baseApp, 3),
				delta(all, s.baseAll, 1), delta(all, s.baseAll, 2), delta(all, s.baseAll, 3)))
		end
	else
		add("The game's addon profiler is off or missing on this client: only frame times are recorded, no addon times.")
	end
	add("")
	if sum then
		add("Severity breakdown")
		add(fmt("  Minor %d · Moderate %d · Severe %d · Critical %d",
			sum.severity.Minor, sum.severity.Moderate, sum.severity.Severe, sum.severity.Critical))
		add("")
		add("Causes by category")
		local lost = max(1, sum.addonMs + sum.gameMs + sum.unmeasMs)
		add(fmt("  Hitch time: addons %.1f%% · game %.1f%% · unmeasured %.1f%%",
			ns.Stats.Pct(sum.addonMs, lost), ns.Stats.Pct(sum.gameMs, lost), ns.Stats.Pct(sum.unmeasMs, lost)))
		add(fmt("  Addon %d · Game %d · Unmeasured %d · Memory %d · Loading %d",
			sum.cause.Addon, sum.cause.Game, sum.cause.Unmeasured, sum.cause.Memory, sum.cause.Loading))
		add(fmt("  Context: combat %d · loading %d · idle %d", sum.context.combat, sum.context.loading, sum.context.idle))
		add("")
		add("Top culprits")
		if #sum.culprits == 0 then add("  (none)") end
		for i = 1, min(10, #sum.culprits) do
			local c = sum.culprits[i]
			local share = s.hitchMs > 0 and fmt("%.1f%%", c.hitchMs * 100 / s.hitchMs) or "-"
			add(fmt("  %2d. %s · blame %.1f · %d hitches · %s ms · worst %s ms · %s",
				i, Core.Label(c.name), c.blame, c.hitches, ms(c.hitchMs), ms(c.worst), share))
		end
		add("")
	end
	if P then
		add("Addons, most time per frame first (avg ms a frame · peak ms · frames over 5/10/50 ms · hitches it was in · its share of hitch time):")
		local list = Core.TopAddons()
		local shown = {}
		local function row(i, e)
			local r = s.addons[e.name]
			local c = counters(addonMetric, e.name)
			local b = s.base and s.base[e.name]
			local peak, counts = "?", "?"
			if c then
				local o5, o10, o50 = delta(c, b, 1), delta(c, b, 2), delta(c, b, 3)
				counts = fmt("%d/%d/%d", o5, o10, o50)
				if c[4] > (b and b[4] or 0) then
					peak = ms(c[4])
				elseif r.hitchMax > 0 then
					peak = ms(r.hitchMax)
				else
					peak = o50 > 0 and "50+" or o10 > 0 and "10+" or o5 > 0 and "5+" or "<5"
				end
			elseif r.hitchMax > 0 then
				peak = ms(r.hitchMax)
			end
			local share = s.hitchMs > 0 and fmt("%.1f%%", r.hitchMs * 100 / s.hitchMs) or "-"
			add(fmt("%2d. %s · %s · %s · %s · %d of %d · %s", i, Core.Label(e.name), ms(e.avg), peak, counts, r.hitches, s.hitchCount, share))
			shown[e.name] = true
		end
		for i = 1, min(REPORT_ADDONS, #list) do row(i, list[i]) end
		if #list == 0 then add("  (no addon time yet)") end
		local more = {}
		for name, r in pairs(s.addons) do
			if r.hitches > 0 and not shown[name] then more[#more + 1] = { name = name, avg = avg(r), hitchMs = r.hitchMs } end
		end
		sort(more, function(a, b) return a.hitchMs > b.hitchMs end)
		if #more > 0 then
			add("Also in hitches:")
			for i = 1, min(5, #more) do row(REPORT_ADDONS + i, more[i]) end
		end
		add("")
	end
	if s.hitchCount > 0 then
		add("Worst hitches")
		add("Hitch lines: time into the session · frame · addons, game, unmeasured · top addons in ms · context")
		if s.hitchCount > REPORT_LAST then
			add("Worst hitches:")
			for _, h in ipairs(s.worstList) do add("  " .. Core.HitchLine(h, true)) end
		else
			for _, h in ipairs(s.worstList) do add("  " .. Core.HitchLine(h, true)) end
		end
		add("")
		add("Timeline")
		add(fmt("Last %d hitch%s, newest first:", min(REPORT_LAST, s.n), s.n == 1 and "" or "es"))
		for _, h in ipairs(Core.LastHitches(REPORT_LAST)) do add("  " .. Core.HitchLine(h, true)) end
	else
		add("No hitches yet.")
	end
	add("")
	add("Memory")
	if s.mem then
		local total = 0
		for _, kb in pairs(s.mem) do total = total + kb end
		add(fmt("Memory (sampled %d time%s, last %s ago): addons %s, Lua in all %s", s.memSamples, s.memSamples == 1 and "" or "s",
			duration(s.seconds - s.memAt), mb(total), mb(s.memLua or 0)))
		local list = {}
		for name, kb in pairs(s.mem) do list[#list + 1] = { name, kb } end
		sort(list, function(a, b) return a[2] > b[2] end)
		local minutes = (s.memAt - (s.memFirstAt or s.memAt)) / 60
		for i = 1, min(REPORT_MEMORY, #list) do
			local name, kb = list[i][1], list[i][2]
			local first = s.memFirst and s.memFirst[name]
			local growth = ""
			if first and minutes >= 0.5 then
				local g = (kb - first) / minutes
				growth = fmt(" (%s%s a minute)", g >= 0 and "+" or "-", mb(abs(g)))
			end
			add(fmt("  %s %s%s", Core.Label(name), mb(kb), growth))
		end
	else
		add("Memory: not sampled yet.")
	end
	if s.seconds > 0 then
		add(fmt("Lua memory growth between frames: about %s a minute; garbage collections that freed 1 MB or more at once: %d",
			mb(s.allocKB * 60 / s.seconds), s.gcSteps))
	end
	add("")
	local per, o = Core.OwnCost()
	local line = fmt("Hitch Detector used %s ms a frame on average (memory samples %d, %s ms each; window %s ms a frame)",
		fmt("%.4f", per), s.memSamples, s.memSamples > 0 and ms(o.mem / s.memSamples) or "0", fmt("%.4f", o.ui / f))
	if P and SESSION then
		local ok, v = pcall(addonMetric, ADDON, SESSION)
		if ok and type(v) == "number" then line = line .. fmt("; the game's profiler says %.4f ms a frame", v) end
	end
	add(line)
	add("Settings")
	add(fmt("Settings: hitch threshold %d ms · chat line %s · memory sample %s", threshold, settings and settings.chat and "on" or "off",
		memEvery > 0 and fmt("every %d s", memEvery) or "on request only"))
	S.own.other = S.own.other + (clock() - t0)
	ownWork = S.frames
	return concat(L, "\n")
end

-- Slash commands.
local function say(text) print("|cff33bbffHitch Detector|r: " .. text) end
Core.say = say

local HELP = {
	"/hd: show or hide the window (/hitch works too)",
	"/hd report: the report to copy · /hd last: the last session's report",
	"/hd dashboard: the report window with charts",
	"/hd sessions: saved sessions · /hd session <n>: one of them · /hd sessions <from> <to>",
	"/hd sessions keep <n>: how many sessions to keep (5-100, now %d)",
	"/hd sessions hitches <n>: hitch records kept per session (50-2000, now %d)",
	"/hd pause, /hd resume, /hd reset",
	"/hd threshold <ms>: a hitch is a frame this long or longer (10-1000, now %d)",
	"/hd chat on|off: one chat line per hitch (now %s)",
	"/hd memory <seconds>: sample memory this often, 0 for on request only (now %s)",
	"/hd mem: sample memory now",
	"Dates: YYYY-MM-DD or YYYY-MM-DDTHH:MM. Newest saved session is 1.",
}

function Core.Command(msg)
	local cmd, arg = (msg or ""):lower():match("^%s*(%S*)%s*(.-)%s*$")
	local UI = ns.UI
	if cmd == "" then
		UI.Toggle()
	elseif cmd == "report" then
		UI.ShowText("Report", Core.Report())
	elseif cmd == "dashboard" then
		if ns.Dashboard then ns.Dashboard.Toggle() end
	elseif cmd == "last" then
		local text, at = Core.LastReport()
		if text then
			UI.ShowText("Last session's report" .. (at and date and (" (" .. date("%Y-%m-%d %H:%M", at) .. ")") or ""), text)
		else
			say("no report from an earlier session yet.")
		end
	elseif cmd == "pause" then
		Core.Pause()
		say("paused.")
	elseif cmd == "resume" then
		Core.Resume()
		say("running.")
	elseif cmd == "reset" then
		Core.Reset()
		say("reset: the session was saved and a new one starts now.")
	elseif cmd == "sessions" then
		local a, b = arg:match("^(%S+)%s+(%S+)$")
		if arg == "" then
			UI.ShowSessions()
		elseif a == "keep" then
			local v = Core.Set("maxSessions", b)
			say(v and fmt("keeping the last %d sessions.", v) or "give a number of sessions, e.g. /hd sessions keep 20")
		elseif a == "hitches" then
			local v = Core.Set("maxHitches", b)
			say(v and fmt("keeping up to %d hitch records a session.", v) or "give a number of hitch records, e.g. /hd sessions hitches 500")
		elseif a and b then
			local fromAt, toAt = Core.ParseWhen(a, false), Core.ParseWhen(b, true)
			if not (fromAt and toAt) then
				say("give dates as YYYY-MM-DD or YYYY-MM-DDTHH:MM, e.g. /hd sessions 2026-12-01 2026-12-10")
			else
				UI.ShowSessions(fromAt, toAt)
			end
		else
			say("use /hd sessions, /hd sessions <from> <to>, /hd sessions keep <n> or /hd sessions hitches <n>")
		end
	elseif cmd == "session" then
		local n = tonumber(arg)
		local text = n and Core.SessionReport(n)
		if text then
			UI.ShowText("Session " .. n, text)
		else
			say("give a saved session number, e.g. /hd session 1")
		end
	elseif cmd == "threshold" then
		local v = Core.Set("threshold", arg)
		say(v and fmt("a hitch is now a frame of %d ms or more.", v) or "give a number of ms, e.g. /hd threshold 50")
	elseif cmd == "chat" then
		local v = Core.Set("chat", arg == "on" or (arg == "" and not settings.chat))
		say(v and "one chat line per hitch." or "no chat lines.")
	elseif cmd == "memory" then
		local v = Core.Set("memInterval", arg)
		say(not v and "give a number of seconds, e.g. /hd memory 60" or v == 0 and "memory is sampled on request only." or fmt("memory is sampled every %d s.", v))
	elseif cmd == "mem" then
		if Core.SampleMemory() then
			local s = S
			local list = {}
			for name, kb in pairs(s.mem) do list[#list + 1] = { name, kb } end
			sort(list, function(a, b) return a[2] > b[2] end)
			local top = {}
			for i = 1, min(3, #list) do top[i] = list[i][1] .. " " .. mb(list[i][2]) end
			say(fmt("memory sampled: Lua %s in all; most: %s", mb(s.memLua or 0), concat(top, ", ")))
			if UI.IsShown() then UI.Refresh() end
		else
			say("this client cannot report addon memory.")
		end
	else
		for _, line in ipairs(HELP) do
			say(fmt(line, line:find("threshold") and threshold or line:find("chat on") and (settings.chat and "on" or "off")
				or line:find("memory <") and (memEvery > 0 and (memEvery .. " s") or "on request")
				or line:find("keep <n>") and settings.maxSessions
				or line:find("hitches <n>") and settings.maxHitches or nil))
		end
	end
end

SLASH_HITCHDETECTOR1 = "/hitch"
SLASH_HITCHDETECTOR2 = "/hd"
SlashCmdList.HITCHDETECTOR = Core.Command
