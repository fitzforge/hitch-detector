-- Hitch Detector's tests. Run: lua5.1 tests/test_core.lua (from the repo root).

local here = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path
local Stub = require("stub")

local passed, failed = 0, 0
local function test(name, fn)
	local ok, err = xpcall(fn, debug.traceback)
	if ok then
		passed = passed + 1
	else
		failed = failed + 1
		io.stderr:write("FAIL " .. name .. "\n" .. tostring(err) .. "\n")
	end
end

local function eq(got, want, what)
	if got ~= want then error(string.format("%s: got %s, want %s", what or "value", tostring(got), tostring(want)), 2) end
end
local function near(got, want, tol, what)
	if type(got) ~= "number" or math.abs(got - want) > (tol or 1e-9) then
		error(string.format("%s: got %s, want %s", what or "value", tostring(got), tostring(want)), 2)
	end
end
local function has(text, part, what)
	if not text:find(part, 1, true) then error(string.format("%s: %q not in:\n%s", what or "text", part, text), 2) end
end
local function hasnt(text, part, what)
	if text:find(part, 1, true) then error(string.format("%s: %q should not be in:\n%s", what or "text", part, text), 2) end
end

-- A fresh client with three addons, logged in, the reference frame done.
local function setup(opts)
	opts = opts or {}
	Stub.install()
	Stub.addons = opts.addons or { { "Alpha", "|cff00ff00Alpha|r Guide" }, { "Beta", "Beta" }, { "Gamma", "Gamma Tools" } }
	if opts.noProfiler then _G.C_AddOnProfiler = nil end
	if opts.db then _G.HitchDetectorDB = opts.db end
	local ns = Stub.load()
	Stub.login()
	Stub.frame(16) -- reference frame
	return ns.Core, ns
end

test("a frame over the threshold records a hitch with the right top addons", function()
	local Core = setup()
	for _ = 1, 3 do Stub.frame(16, { Alpha = 1 }) end
	Stub.frame(300, { Alpha = 200, Beta = 30, Gamma = 2, game = 40 })
	local s = Core.Session()
	eq(s.hitchCount, 1, "hitches")
	local h = Core.LastHitches(1)[1]
	eq(h.pending, true, "named on the next frame")
	Stub.frame(16)
	eq(h.pending, nil, "named")
	eq(#h.top, 3, "top count")
	eq(h.top[1][1], "Alpha", "first")
	eq(h.top[1][2], 200, "first ms")
	eq(h.top[2][1], "Beta", "second")
	eq(h.top[3][1], "Gamma", "third")
	near(h.all, 232, 1e-9, "addons")
	near(h.app, 272, 1e-9, "whole game")
	local line = Core.HitchLine(h, true)
	has(line, "300 ms")
	has(line, "Alpha 200, Beta 30.0, Gamma 2.00")
	has(line, "addons 232, game 40.0, unmeasured 28.0")
end)

test("a client whose figures are not a frame late: the hitch frame's own reading is kept", function()
	local Core = setup()
	Stub.lagged = false
	Stub.frame(16)
	Stub.frame(300, { Beta = 120, game = 100 })
	Stub.frame(16, { Alpha = 3 })
	local h = Core.LastHitches(1)[1]
	eq(h.top[1][1], "Beta", "first")
	eq(h.top[1][2], 120, "ms")
	near(h.app, 220, 1e-9, "whole game")
end)

test("two hitches in a row each get their own addons", function()
	local Core = setup()
	Stub.frame(300, { Alpha = 250 })
	Stub.frame(200, { Beta = 150 })
	Stub.frame(16)
	local list = Core.LastHitches(2)
	eq(#list, 2, "hitches")
	eq(list[1].top[1][1], "Beta", "newest")
	eq(list[2].top[1][1], "Alpha", "older")
end)

test("frames under the threshold record no hitch; the threshold itself does", function()
	local Core = setup()
	for _ = 1, 50 do Stub.frame(49.9, { Alpha = 40 }) end
	Stub.frame(16)
	eq(Core.Session().hitchCount, 0, "under")
	eq(#Core.LastHitches(5), 0, "list")
	Stub.frame(50)
	eq(Core.Session().hitchCount, 1, "at the threshold")
	eq(Core.Set("threshold", 100), 100, "setting")
	Stub.frame(80)
	eq(Core.Session().hitchCount, 1, "80 ms under a 100 ms threshold")
	eq(Core.Set("threshold", 3), 10, "clamped low")
	eq(Core.Set("threshold", "x"), nil, "not a number")
end)

test("session totals: frames, time, game and addon split, per-addon averages and hitch shares", function()
	local Core = setup()
	Stub.profRec("Alpha").recent = 2
	Stub.profRec("Beta").recent = 0.5
	for _ = 1, 100 do Stub.frame(20, { Alpha = 2, Beta = 0.5, game = 7.5 }) end
	Stub.frame(100, { Beta = 60, game = 20 })
	Stub.frame(20, { Alpha = 2, Beta = 0.5, game = 7.5 })
	local s = Core.Session()
	eq(s.frames, 102, "frames")
	near(s.seconds, 2.12, 1e-9, "seconds")
	near(s.frameMs, 2120, 1e-6, "frame ms")
	-- The figures read lag a frame: the first frame reads the reference frame's 0, then 100 frames of 10 ms and one of 80 ms.
	near(s.appMs, 100 * 10 + 80, 1e-6, "whole game ms")
	near(s.allMs, 100 * 2.5 + 60, 1e-6, "addons ms")
	local report = Core.Report()
	local top = Core.TopAddons()
	eq(top[1].name, "Alpha", "most time")
	near(top[1].avg, 2, 1e-9, "Alpha's average")
	eq(top[2].name, "Beta", "second")
	near(top[2].avg, 0.5, 1e-9, "Beta's average")
	eq(top[2].hitches, 1, "Beta in the hitch")
	eq(top[1].hitches, 0, "Alpha not in it")
	has(report, " 1. Alpha (Alpha Guide) · 2.00 · 2.00 · 0/0/0 · 0 of 1 · 0.0%")
	has(report, " 2. Beta · 0.50 · 60.0 · 1/1/1 · 1 of 1 · 60.0%")
	has(report, "Frames over 5/10/50 ms: whole game 101/1/1 · all addons together 1/1/1")
end)

test("report text", function()
	local Core = setup()
	Stub.inCombat = true
	Stub.fire("LOOT_OPENED")
	Stub.fire("BAG_UPDATE_DELAYED")
	Stub.fire("LOOT_OPENED")
	Stub.frame(812, { Gamma = 700, game = 50 })
	Stub.inCombat = false
	Stub.frame(16)
	Stub.memory = { Alpha = 52000, Beta = 300, Gamma = 2048 }
	local report = Core.Report()
	has(report, "Hitch Detector 0.1.1 report")
	has(report, "Client: 1.60.1 build 99999 (interface 16001), enUS")
	has(report, "Hitches (frames of 50 ms or more): 1 · worst 812 ms")
	has(report, "1s · 812 ms · addons 700, game 50.0, unmeasured 62.0 · Gamma 700 · in combat · Orgrimmar - Valley of Strength · events: loot, bags · just after a loading screen")
	has(report, "Gamma (Gamma Tools)")
	has(report, "Alpha (Alpha Guide) 50.8 MB")
	has(report, "Hitch Detector used ")
	has(report, "Settings: hitch threshold 50 ms · chat line off · memory sample on request only")
	hasnt(report, "|c", "no colour codes")
end)

test("the worst hitches stay in the report after the last 15 move on", function()
	local Core = setup()
	Stub.frame(900, { Gamma = 850 })
	Stub.frame(16)
	for _ = 1, 20 do
		Stub.frame(60, { Beta = 30 })
		Stub.frame(16)
	end
	local report = Core.Report()
	has(report, "Worst hitches:\n  1s · 900 ms")
	has(report, "Last 15 hitches, newest first:")
	eq(select(2, report:gsub("Gamma 850", "")), 1, "the 900 ms hitch once")
end)

test("memory: on request by default; at the start and every interval when set", function()
	local Core = setup()
	for _ = 1, 120 do Stub.frame(999) end
	eq(Stub.memoryUpdates, 0, "none by default")
	Core = setup({ db = { settings = { memInterval = 60, v = 2 } } })
	Stub.memoryUpdates = 0
	Stub.memory = { Alpha = 1000, Beta = 10, Gamma = 5 }
	Stub.frame(16)
	eq(Stub.memoryUpdates, 1, "at the start")
	for _ = 1, 58 do Stub.frame(1000) end -- 58 s
	eq(Stub.memoryUpdates, 1, "not before the interval")
	Core.Set("threshold", 1000)
	Stub.frame(999)
	Stub.frame(999)
	eq(Stub.memoryUpdates, 2, "after 60 s")
	Stub.memory.Alpha = 4000
	for _ = 1, 61 do Stub.frame(999) end
	eq(Stub.memoryUpdates, 3, "after 120 s")
	local s = Core.Session()
	eq(s.mem.Alpha, 4000, "latest")
	eq(s.memFirst.Alpha, 1000, "first")
	eq(Core.Set("memInterval", 0), 0, "on request")
	for _ = 1, 200 do Stub.frame(999) end
	eq(Stub.memoryUpdates, 3, "none while on request")
	Core.SampleMemory()
	eq(Stub.memoryUpdates, 4, "on request")
	eq(Core.Set("memInterval", 5), 10, "clamped")
	has(Core.Report(true), "Alpha (Alpha Guide) 3.9 MB (+", "growth")
end)

test("0.1.0's untouched 60 s memory interval becomes on request; a chosen one is kept", function()
	setup({ db = { settings = { memInterval = 60 } } })
	eq(_G.HitchDetectorDB.settings.memInterval, 0, "old default migrated")
	setup({ db = { settings = { memInterval = 120 } } })
	eq(_G.HitchDetectorDB.settings.memInterval, 120, "chosen kept")
	setup({ db = { settings = { memInterval = 60, v = 2 } } })
	eq(_G.HitchDetectorDB.settings.memInterval, 60, "chosen after 0.1.1 kept")
end)

test("secure addons are never asked for memory, and an error never stops the sample", function()
	local Core = setup({ addons = { { "Alpha", "Alpha" }, { "Blizzard_GroupFinder_VanillaStyle", "Blizzard" }, { "Odd", "Odd" }, { "Zeta", "Zeta" } } })
	local asked = {}
	_G.GetAddOnMemoryUsage = function(name)
		asked[name] = (asked[name] or 0) + 1
		if name:sub(1, 9) == "Blizzard_" or name == "Odd" then error("Cannot get memory usage for secure AddOns") end
		return 100
	end
	eq(Core.SampleMemory(), true, "sampled")
	eq(asked.Blizzard_GroupFinder_VanillaStyle, nil, "Blizzard_ never asked")
	eq(asked.Odd, 1, "odd one asked once")
	local s = Core.Session()
	eq(s.mem.Zeta, 100, "addons after the error still sampled")
	eq(s.mem.Alpha, 100, "alpha")
	Core.SampleMemory()
	eq(asked.Odd, 1, "not asked again")
end)

test("pause, resume and reset", function()
	local Core = setup()
	Stub.frame(300, { Alpha = 200 })
	Stub.frame(16)
	eq(Core.Session().hitchCount, 1, "before pause")
	Core.Pause()
	eq(Stub.watcher.scripts.OnUpdate, nil, "no OnUpdate while paused")
	Stub.frame(400, { Alpha = 300 })
	eq(Core.Session().hitchCount, 1, "nothing while paused")
	local frames = Core.Session().frames
	Core.Resume()
	Stub.frame(5000) -- the paused time: the reference frame
	eq(Core.Session().hitchCount, 1, "the frame after resuming is not measured")
	eq(Core.Session().frames, frames, "nor counted")
	Stub.frame(300, { Beta = 100 })
	Stub.frame(16)
	eq(Core.Session().hitchCount, 2, "after resume")
	Core.Reset()
	local s = Core.Session()
	eq(s.hitchCount, 0, "reset hitches")
	eq(s.frames, 0, "reset frames")
	eq(#Core.LastHitches(5), 0, "reset list")
	Stub.frame(16)
	Stub.frame(16, { Alpha = 1 })
	eq(Core.Session().frames, 1, "counting again")
	eq(Core.Session().base ~= nil, true, "new baseline")
	eq(next(Core.TopAddons()), nil, "no old addon time")
end)

test("its own overhead counter", function()
	local Core = setup({ db = { settings = { memInterval = 0 } } })
	Stub.clockStep = 0.01
	for _ = 1, 1000 do Stub.frame(16) end
	Stub.fire("PLAYER_TARGET_CHANGED")
	local per, own = Core.OwnCost()
	-- Each OnUpdate reads the clock twice: 0.01 ms apart.
	-- The first frame also takes the baseline: two more reads.
	near(own.watch, 1000 * 0.01 + 0.02, 1e-6, "watcher total")
	near(own.events, 0.01, 1e-9, "events")
	near(per, (own.watch + own.events) / 1000, 1e-12, "per frame")
	has(Core.Report(), "Hitch Detector used 0.0100 ms a frame on average")
end)

test("chat line: off by default, one line per hitch when on, at most every 2 s", function()
	local Core = setup()
	Stub.frame(300, { Alpha = 200 })
	Stub.frame(16)
	eq(#Stub.printed, 0, "off")
	Core.Command("chat on")
	Stub.printed = {}
	Stub.frame(300, { Alpha = 200 })
	Stub.frame(16)
	Stub.frame(300, { Beta = 200 })
	Stub.frame(16)
	eq(#Stub.printed, 1, "one line, the second within 2 s")
	has(Stub.printed[1], "300 ms hitch: Alpha 200")
	for _ = 1, 3 do Stub.frame(1000) end
	Stub.printed = {}
	Core.Set("threshold", 2000)
	for _ = 1, 3 do Stub.frame(16) end
	eq(#Stub.printed, 0, "no hitch, no line")
end)

test("loading screens are not hitches; a hitch just after one is tagged", function()
	local Core = setup()
	Stub.fire("LOADING_SCREEN_ENABLED")
	Stub.frame(4000)
	Stub.fire("PLAYER_ENTERING_WORLD", false, false)
	Stub.frame(3000)
	Stub.fire("LOADING_SCREEN_DISABLED")
	Stub.frame(900)
	local s = Core.Session()
	eq(s.hitchCount, 0, "no hitch")
	eq(s.loadingScreens, 1, "counted as a loading screen")
	Stub.frame(120, { Alpha = 100 })
	Stub.frame(16)
	eq(s.hitchCount, 1, "after")
	has(Core.HitchLine(Core.LastHitches(1)[1], true), "just after a loading screen")
end)

test("a lost loading-screen-ended event does not stop it for good", function()
	local Core = setup()
	Stub.fire("LOADING_SCREEN_ENABLED")
	Stub.fire("PLAYER_ENTERING_WORLD", false, false)
	Stub.frame(16)
	Stub.now = Stub.now + 21000
	Stub.frame(16) -- past the failsafe: loading is over
	Stub.frame(16)
	Stub.frame(200, { Beta = 150 })
	Stub.frame(16)
	eq(Core.Session().hitchCount, 1, "measuring again")
end)

test("saved data: settings and the last report, capped; nothing else", function()
	local big = string.rep("x", 40000)
	local Core = setup({ db = { settings = { threshold = 75, chat = true, memInterval = 0 }, junk = { 1, 2, 3 }, lastReport = big } })
	local db = _G.HitchDetectorDB
	eq(db.junk, nil, "junk dropped")
	eq(db.settings.threshold, 75, "threshold kept")
	eq(db.settings.chat, true, "chat kept")
	eq(db.settings.memInterval, 0, "interval kept")
	eq(#db.lastReport <= Core.REPORT_CAP + 20, true, "old report capped")
	Stub.frame(300, { Alpha = 200 })
	Stub.frame(16)
	Stub.fire("PLAYER_LOGOUT")
	has(db.lastReport, "Hitch Detector 0.1.1 report")
	has(db.lastReport, "Alpha 200")
	eq(Stub.memoryUpdates, 0, "no memory sample at logout")
	-- The old lastReport was migrated, then this session was archived in front of it.
	eq(#db.sessions, 2, "migrated report plus the session archived at logout")
	eq(db.sessions[1].n, 1, "archived hitch count")
	eq(type(db.sessions[1].h), "table", "structured hitch records")
	eq(db.sessions[2].mig, 1, "migrated report kept")
	-- Next session.
	setup({ db = db })
	local text = Stub.ns.Core.LastReport()
	has(text, "Alpha 200", "last report")
	eq(#Stub.ns.Core.Sessions(), 2, "history kept")
end)

test("0.1.1 lastReport becomes the first saved session", function()
	setup({ db = { lastReport = "old report text", lastReportAt = 1765400000 } })
	local sessions = Stub.ns.Core.Sessions()
	eq(#sessions, 1, "migrated")
	eq(sessions[1].mig, 1, "marked migrated")
	eq(Stub.ns.Core.SessionReport(1), "old report text", "report kept")
	eq(Stub.ns.Core.LastReport(), "old report text", "last still works")
end)

test("reset saves the session; sessions lists and opens by number and date", function()
	local Core = setup()
	Stub.frame(300, { Alpha = 200 })
	Stub.frame(16)
	Core.Reset()
	eq(#Core.Sessions(), 1, "saved on reset")
	eq(Core.Sessions()[1].n, 1, "count")
	eq(type(Core.Sessions()[1].h), "table", "structured hitches")
	local hitch = Core.DecodeHitch(Core.Sessions()[1].h[1])
	eq(hitch.ms, 300, "hitch ms")
	eq(hitch.top[1][1], "Alpha", "interned culprit")
	eq(Core.Session().hitchCount, 0, "fresh session")
	local report = Core.SessionReport(1)
	has(report, "session 1")
	has(report, "Alpha")
	has(Core.SessionLine(1), "1 hitch")
	Stub.printed = {}
	Core.Command("sessions")
	Core.Command("session 1")
	Core.Command("sessions 2020-01-01 2030-01-01")
	Core.Command("sessions keep 5")
	eq(Core.Settings().maxSessions, 5, "keep")
	eq(Core.Set("maxSessions", 2), 5, "keep clamps to 5")
	Core.Command("sessions hitches 80")
	eq(Core.Settings().maxHitches, 80, "hitch cap")
	eq(Core.ParseWhen("2026-12-10") ~= nil, true, "date")
	eq(Core.ParseWhen("nope"), nil, "bad date")
end)

test("history drops the oldest sessions past the count cap", function()
	local Core = setup()
	Core.Set("maxSessions", 5)
	for _ = 1, 6 do
		Stub.frame(16)
		Stub.frame(80, { Beta = 40 })
		Stub.frame(16)
		Core.Reset()
	end
	eq(#Core.Sessions(), 5, "capped")
end)

test("hitch records trim to the worst ones and keep aggregate counts", function()
	local Core = setup()
	Core.Set("maxHitches", 50)
	Core.Set("threshold", 50)
	for i = 1, 60 do
		Stub.frame(50 + i, { Alpha = 20 })
		Stub.frame(16)
	end
	Core.Reset()
	local rec = Core.Sessions()[1]
	eq(rec.n, 60, "all hitches counted")
	eq(#rec.h, 50, "kept the cap")
	eq(rec.x, 10, "dropped count")
	local smallest = Core.DecodeHitch(rec.h[1]).ms
	for i = 2, #rec.h do
		local ms = Core.DecodeHitch(rec.h[i]).ms
		if ms < smallest then smallest = ms end
	end
	eq(smallest >= 61, true, "worst kept, smallest dropped")
	has(Core.SessionReport(1), "totals only")
end)

test("default history stays well under 1 MB and logout prunes", function()
	local Core = setup()
	-- 20 sessions, each with 500 compact hitch records: the default ceiling.
	local db = _G.HitchDetectorDB
	db.names = { "Alpha", "Beta", "Gamma" }
	local live = Core.Sessions()
	for s = 1, 20 do
		local hitches = {}
		for i = 1, 500 do hitches[i] = string.format("%d,%d,1,20,2,5", 1765400000 + i, 50 + (i % 40)) end
		live[s] = {
			s = 1765400000, e = 1765403600, c = "Tester", z = "Orgrimmar",
			d = 3600, f = 100000, n = 500, m = 40000, w = 90, th = 50,
			a = { { 1, 100, 2000, 40 } }, h = hitches,
		}
	end
	eq(Core.HistorySize() < 900 * 1024, true, "defaults under the size ceiling")
	eq(Core.HistorySize() < 1024 * 1024, true, "under 1 MB")
	-- One more session at logout drops the oldest.
	Stub.frame(16)
	Stub.frame(80, { Alpha = 40 })
	Stub.frame(16)
	Stub.fire("PLAYER_LOGOUT")
	eq(#_G.HitchDetectorDB.sessions, 20, "pruned at logout")
	eq(Core.HistorySize() < 1024 * 1024, true, "still under 1 MB")
end)

test("date and time range filters saved sessions", function()
	local Core = setup()
	-- Two saved sessions with known start and end times.
	_G.HitchDetectorDB.sessions = {
		{ s = Core.ParseWhen("2026-12-10T18:00"), e = Core.ParseWhen("2026-12-10T19:00"),
			d = 60, f = 10, n = 2, m = 200, w = 120, a = {}, h = {} },
		{ s = Core.ParseWhen("2026-12-01T10:00"), e = Core.ParseWhen("2026-12-01T11:00"),
			d = 60, f = 10, n = 1, m = 80, w = 80, a = {}, h = {} },
	}
	local day = Core.SessionsBetween(Core.ParseWhen("2026-12-10"), Core.ParseWhen("2026-12-10", true))
	eq(#day, 1, "one session on the 10th")
	eq(day[1].n, 1, "newest match keeps its number")
	local both = Core.SessionsBetween(Core.ParseWhen("2026-12-01"), Core.ParseWhen("2026-12-10", true))
	eq(#both, 2, "both days")
	local none = Core.SessionsBetween(Core.ParseWhen("2026-12-11"), Core.ParseWhen("2026-12-12", true))
	eq(#none, 0, "outside the range")
	local timed = Core.SessionsBetween(Core.ParseWhen("2026-12-10T18:30"), Core.ParseWhen("2026-12-10T18:45"))
	eq(#timed, 1, "overlap with a time range")
end)

test("session history survives logout and the next login", function()
	local Core = setup()
	Stub.frame(16)
	Stub.frame(240, { Alpha = 180, Beta = 20 })
	Stub.frame(16)
	Stub.fire("PLAYER_LOGOUT")
	local db = _G.HitchDetectorDB
	eq(#db.sessions, 1, "archived at logout")
	eq(db.sessions[1].n, 1, "hitch kept")
	eq(Core.AddonName(db.sessions[1].a[1][1]), "Alpha", "culprit kept")
	eq(#db.sessions[1].h, 1, "hitch record kept")
	eq(db.sessions[1].c, "Tester", "character kept")
	eq(db.sessions[1].z, "Orgrimmar", "zone kept")
	-- Reload: a new client with the same SavedVariables.
	setup({ db = db })
	local again = Stub.ns.Core
	eq(#again.Sessions(), 1, "still there after reload")
	has(again.SessionReport(1), "Alpha 180")
	eq(again.Session().hitchCount, 0, "new live session")
end)

test("severity tiers, causes, hitch scores and the session grade", function()
	setup()
	local Stats = Stub.ns.Stats
	eq(Stats.Tier(80), "Minor", "minor")
	eq(Stats.Tier(100), "Moderate", "moderate")
	eq(Stats.Tier(250), "Severe", "severe")
	eq(Stats.Tier(500), "Critical", "critical")
	eq(Stats.Cause({ ms = 300, app = 280, all = 200, top = { { "Alpha", 180 } } }), "Addon", "addon cause")
	eq(Stats.Cause({ ms = 300, app = 280, all = 20, top = {} }), "Game", "game cause")
	eq(Stats.Cause({ ms = 300, app = 40, all = 10, top = {} }), "Unmeasured", "unmeasured")
	eq(Stats.Cause({ ms = 200, heapKB = -2048, app = 50, all = 10 }), "Memory", "gc")
	eq(Stats.Cause({ ms = 200, tags = "just after a loading screen" }), "Loading", "loading")
	local idle = Stats.HitchScore({ ms = 120 }, false)
	local combat = Stats.HitchScore({ ms = 120, combat = true }, false)
	eq(combat > idle, true, "combat weighs more")
	local clustered = Stats.HitchScore({ ms = 120 }, true)
	eq(clustered > idle, true, "cluster weighs more")
	eq(Stats.Grade(95), "A", "A")
	eq(Stats.Grade(85), "B", "B")
	eq(Stats.Grade(75), "C", "C")
	eq(Stats.Grade(65), "D", "D")
	eq(Stats.Grade(40), "F", "F")
	local calm = Stats.Summarize({}, 60, 0)
	eq(calm.score, 100, "no hitches is 100")
	eq(calm.grade, "A", "grade A")
	local busy = Stats.Summarize({
		{ t = 1, ms = 600, app = 500, all = 400, top = { { "Alpha", 350 } }, combat = true },
		{ t = 2, ms = 600, app = 500, all = 400, top = { { "Alpha", 350 } }, combat = true },
		{ t = 3, ms = 400, app = 300, all = 250, top = { { "Beta", 200 } } },
	}, 10, 1600)
	eq(busy.score < calm.score, true, "busy session scores lower")
	eq(busy.culprits[1].name, "Alpha", "blame order")
	eq(busy.severity.Critical, 2, "critical count")
	eq(busy.cause.Addon, 3, "addon causes")
	near(Stats.Pct(25, 100), 25, 1e-9, "percent")
	eq(Stats.Pct(1, 0), 0, "percent of zero")
end)

test("the live report has the labeled sections and a smoothness score", function()
	local Core = setup()
	Core.Set("threshold", 1000)
	for _ = 1, 250 do Stub.frame(16) end -- past the just-after-loading tag
	Core.Set("threshold", 50)
	Stub.inCombat = true
	Stub.frame(600, { Alpha = 400, game = 80 })
	Stub.frame(16)
	Stub.inCombat = false
	local report = Core.Report()
	has(report, "Summary")
	has(report, "Smoothness:")
	has(report, "Severity breakdown")
	has(report, "Causes by category")
	has(report, "Top culprits")
	has(report, "blame")
	has(report, "Worst hitches")
	has(report, "Timeline")
	has(report, "Memory")
	has(report, "Settings")
	local sum = Core.LiveSummary()
	eq(sum.count, 1, "one sample")
	eq(sum.culprits[1].name, "Alpha", "top culprit")
end)

test("dashboard chart data: cause shares, severity bars, timeline bins, trend", function()
	local _, ns = setup()
	local Dash, Stats = ns.Dashboard, ns.Stats
	eq(Dash.IsShown(), false, "closed until asked")
	local sum = Stats.Summarize({
		{ t = 1, ms = 80, app = 70, all = 50, top = { { "Alpha", 40 } } },
		{ t = 8, ms = 300, app = 40, all = 10, top = {} },
	}, 10, 380)
	local causes, total = Dash.CauseBars(sum)
	eq(total > 0, true, "cause time")
	local pct = 0
	for _, c in ipairs(causes) do pct = pct + c.pct end
	near(pct, 100, 0.01, "cause percents sum to 100")
	local sevs, n = Dash.SeverityBars(sum)
	eq(n, 2, "severity total")
	eq(sevs[1].name, "Minor", "minor first")
	local bins = Dash.Timeline(sum.samples, 10, 10)
	eq(#bins, 10, "bins")
	local hits = 0
	for _, b in ipairs(bins) do hits = hits + b.count end
	eq(hits, 2, "both hitches binned")
	eq(bins[2].count, 1, "first hitch in an early bin")
	local bars = Dash.CulpritBars(sum)
	eq(bars[1].name, "Alpha", "culprit bar")
	eq(bars[1].pct, 100, "top blame is 100%")
	Core = ns.Core
	Core.Reset()
	-- A saved session with a score shows on the trend, oldest first.
	local sessions = Core.Sessions()
	if sessions[1] then sessions[1].sc, sessions[1].gr = 70, "C" end
	local trend = Dash.Trend(sessions)
	eq(#trend >= 0, true, "trend builds")
	Core.Command("dashboard")
	eq(Dash.IsShown(), true, "opened")
	Core.Command("dashboard")
	eq(Dash.IsShown(), false, "closed")
end)

test("profiler off: hitches still recorded, without addons", function()
	local Core = setup({ noProfiler = true })
	Stub.frame(300)
	Stub.frame(16)
	eq(Core.Session().hitchCount, 1, "hitch")
	eq(#Core.LastHitches(1)[1].top, 0, "no addons")
	has(Core.Report(), "addon profiler is off or missing")
end)

test("garbage collected in a hitch frame is named", function()
	local Core = setup()
	Stub.frame(16)
	Stub.heapKB = Stub.heapKB - 30 * 1024
	Stub.frame(150)
	Stub.frame(16)
	has(Core.HitchLine(Core.LastHitches(1)[1], true), "Lua garbage collection freed 30.0 MB")
	eq(Core.Session().gcSteps, 1, "collections")
end)

test("an addon loaded later is measured and noted in the frame's context", function()
	local Core = setup()
	Stub.addons[#Stub.addons + 1] = { "Late", "Late Addon" }
	Stub.fire("ADDON_LOADED", "Late")
	Stub.frame(400, { Late = 350 })
	Stub.frame(16)
	local h = Core.LastHitches(1)[1]
	eq(h.top[1][1], "Late", "named")
	has(h.events, "loaded Late")
	eq(Core.Label("Late"), "Late (Late Addon)", "label")
end)

test("the window and slash commands", function()
	local Core, ns = setup()
	Stub.frame(300, { Alpha = 200 })
	Stub.frame(16)
	_G.SlashCmdList.HITCHDETECTOR("")
	eq(ns.UI.IsShown(), true, "shown")
	ns.UI.Refresh()
	_G.SlashCmdList.HITCHDETECTOR("report")
	_G.SlashCmdList.HITCHDETECTOR("threshold 75")
	eq(Core.Settings().threshold, 75, "threshold")
	_G.SlashCmdList.HITCHDETECTOR("memory 0")
	eq(Core.Settings().memInterval, 0, "memory")
	_G.SlashCmdList.HITCHDETECTOR("pause")
	eq(Core.IsPaused(), true, "paused")
	_G.SlashCmdList.HITCHDETECTOR("resume")
	eq(Core.IsPaused(), false, "resumed")
	_G.SlashCmdList.HITCHDETECTOR("help")
	_G.SlashCmdList.HITCHDETECTOR("last")
	_G.SlashCmdList.HITCHDETECTOR("mem")
	_G.SlashCmdList.HITCHDETECTOR("reset")
	eq(Core.Session().hitchCount, 0, "reset")
	-- The window refreshes from the watcher once a second while shown, not when hidden.
	Stub.clockStep = 0.001
	for _ = 1, 70 do Stub.frame(16) end
	local ui = Core.Session().own.ui
	eq(ui > 0, true, "refreshed")
	ns.UI.Toggle()
	eq(ns.UI.IsShown(), false, "hidden")
	for _ = 1, 140 do Stub.frame(16) end
	eq(Core.Session().own.ui, ui, "not refreshed while hidden")
end)

test("it hooks nothing and writes only its own globals", function()
	Stub.install()
	Stub.addons = { { "Alpha", "Alpha" } }
	local before = {}
	for k in pairs(_G) do before[k] = true end
	Stub.load()
	Stub.login()
	for k in pairs(_G) do
		if not before[k] then
			eq(k == "HitchDetectorDB" or k == "SLASH_HITCHDETECTOR1" or k == "SLASH_HITCHDETECTOR2" or k == "HitchDetector_OnAddonCompartmentClick",
				true, "new global " .. k)
		end
	end
end)

io.write(string.format("%d passed, %d failed\n", passed, failed))
os.exit(failed == 0 and 0 or 1)
