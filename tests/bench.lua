-- The watcher's cost per frame under Lua 5.1, with 150 loaded addons and a
-- profiler whose calls are plain table reads (in the game they are C calls,
-- so this is the Lua side only). Run: lua5.1 tests/bench.lua

local here = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path
local Stub = require("stub")

Stub.install()
for i = 1, 150 do Stub.addons[i] = { "Addon" .. i, "Addon " .. i } end
local values = {}
for i = 1, 150 do values["Addon" .. i] = (i % 7) * 0.1 end
local last = 3
_G.C_AddOnProfiler = {
	IsEnabled = function() return true end,
	GetAddOnMetric = function(name, m) return values[name] or 0 end,
	GetOverallMetric = function(m) return 2.5 end,
	GetApplicationMetric = function(m) return 9 end,
	GetTopKAddOnsForMetric = function(m, k)
		local out = {}
		for i = 1, k do out[i] = { addOnName = "Addon" .. i, metricValue = 10 - i } end
		return out
	end,
}
for i = 1, 150 do Stub.memory["Addon" .. i] = i * 100 end
_G.debugprofilestop = function() return os.clock() * 1000 end
local ns = Stub.load()
Stub.login()
local fn = Stub.watcher.scripts.OnUpdate
fn(Stub.watcher, 0.016) -- reference frame

local N = 300000
local t0 = os.clock()
for i = 1, N do
	-- one frame in 1000 is a 60 ms hitch
	fn(Stub.watcher, i % 1000 == 0 and 0.060 or 0.016)
end
local per = (os.clock() - t0) * 1000 / N
local own = ns.Core.OwnCost()
io.write(string.format("%d frames (%.0f s of play): %.5f ms a frame by os.clock; the addon's own counter says %.5f ms a frame; %d hitches; %d memory samples",
	N, ns.Core.Session().seconds, per, own, ns.Core.Session().hitchCount, ns.Core.Session().memSamples) .. "\n")
