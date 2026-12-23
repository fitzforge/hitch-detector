-- Hitch severity, cause, blame and the session smoothness score.
-- Pure functions over hitch records, so the report and the tests share them.
--
-- Duration tiers (ms): Minor 50-99, Moderate 100-249, Severe 250-499,
-- Critical 500+. A hitch under 50 ms (a lowered threshold) counts as Minor.
-- Context: combat weighs more than idle; a hitch just after a loading screen
-- weighs less. Several hitches within CLUSTER seconds count as a cluster.

local ADDON, ns = ...
local Stats = {}
ns.Stats = Stats

local floor, max, min = math.floor, math.max, math.min
local sort = table.sort

-- Tunable tier floors and the base points of each tier.
Stats.TIER = {
	{ name = "Minor", min = 0, base = 1 },
	{ name = "Moderate", min = 100, base = 2 },
	{ name = "Severe", min = 250, base = 4 },
	{ name = "Critical", min = 500, base = 8 },
}
Stats.CONTEXT = { combat = 1.5, loading = 0.6, idle = 1 }
Stats.CLUSTER = 3 -- seconds
Stats.CLUSTER_MOD = 1.25

function Stats.Tier(ms)
	ms = ms or 0
	local tier = Stats.TIER[1]
	for i = 2, #Stats.TIER do
		if ms >= Stats.TIER[i].min then tier = Stats.TIER[i] end
	end
	return tier.name, tier.base
end

-- Dominant cause from the hitch record the watcher already keeps.
-- Returns category, detail (addon name or nil).
function Stats.Cause(h)
	if not h then return "Unmeasured", nil end
	local tags = h.tags or ""
	if tags:find("loading screen", 1, true) or (h.events and h.events:find("loading", 1, true)) then
		return "Loading", nil
	end
	if h.heapKB and (h.heapKB <= -1024 or h.heapKB >= 1024) then
		return "Memory", nil
	end
	local ms = h.ms or 0
	local topName, topMs = nil, 0
	if h.top and h.top[1] then topName, topMs = h.top[1][1], h.top[1][2] or 0 end
	local addon = h.all or topMs or 0
	local game = 0
	local unmeasured = ms
	if h.app then
		addon = h.all or 0
		game = max(0, h.app - addon)
		unmeasured = max(0, ms - h.app)
	end
	if addon >= game and addon >= unmeasured and addon >= 1 then
		return "Addon", topName
	end
	if h.app and game >= unmeasured and game >= 1 then
		return "Game", nil
	end
	return "Unmeasured", nil
end

function Stats.Context(h)
	if h and h.combat then return "combat" end
	local tags = h and h.tags or ""
	if tags:find("loading screen", 1, true) then return "loading" end
	return "idle"
end

-- clustered: another hitch within CLUSTER seconds.
function Stats.HitchScore(h, clustered)
	local _, base = Stats.Tier(h and h.ms)
	local mod = Stats.CONTEXT[Stats.Context(h)] or 1
	if clustered then mod = mod * Stats.CLUSTER_MOD end
	return base * mod
end

function Stats.Grade(score)
	score = score or 0
	if score >= 90 then return "A" end
	if score >= 80 then return "B" end
	if score >= 70 then return "C" end
	if score >= 60 then return "D" end
	return "F"
end

local function percentile(sorted, p)
	local n = #sorted
	if n == 0 then return 0 end
	local i = max(1, min(n, floor((n - 1) * p + 1.5)))
	return sorted[i]
end

-- samples: array of hitch records with ms, and optionally t, app, all, top,
-- combat, tags, heapKB. seconds: session length.
function Stats.Summarize(samples, seconds, hitchMs)
	samples = samples or {}
	seconds = seconds or 0
	local n = #samples
	local msList = {}
	local sev = { Minor = 0, Moderate = 0, Severe = 0, Critical = 0 }
	local cause = { Addon = 0, Game = 0, Unmeasured = 0, Memory = 0, Loading = 0 }
	local causeMs = { Addon = 0, Game = 0, Unmeasured = 0, Memory = 0, Loading = 0 }
	local ctx = { combat = 0, loading = 0, idle = 0 }
	local addonMs, gameMs, unmeasMs = 0, 0, 0
	local worst, total = 0, 0
	local blame = {}
	-- Cluster: a hitch with a neighbour within CLUSTER seconds.
	local clustered = {}
	for i = 1, n do
		local t = samples[i].t or 0
		for j = 1, n do
			if i ~= j and math.abs((samples[j].t or 0) - t) <= Stats.CLUSTER then clustered[i] = true; break end
		end
	end
	local scoreSum = 0
	for i = 1, n do
		local h = samples[i]
		local ms = h.ms or 0
		msList[i] = ms
		total = total + ms
		if ms > worst then worst = ms end
		local tier = Stats.Tier(ms)
		sev[tier] = (sev[tier] or 0) + 1
		local cat, who = Stats.Cause(h)
		cause[cat] = (cause[cat] or 0) + 1
		causeMs[cat] = (causeMs[cat] or 0) + ms
		local c = Stats.Context(h)
		ctx[c] = (ctx[c] or 0) + 1
		if h.app then
			local addon = h.all or 0
			addonMs = addonMs + addon
			gameMs = gameMs + max(0, h.app - addon)
			unmeasMs = unmeasMs + max(0, ms - h.app)
		else
			unmeasMs = unmeasMs + ms
		end
		local hs = Stats.HitchScore(h, clustered[i])
		scoreSum = scoreSum + hs
		h.score, h.tier, h.cause, h.causeWho = hs, tier, cat, who
		if who then
			local b = blame[who]
			if not b then b = { name = who, blame = 0, hitches = 0, hitchMs = 0, worst = 0 }; blame[who] = b end
			b.blame = b.blame + hs * max(1, (h.top and h.top[1] and h.top[1][2]) or 1)
			b.hitches = b.hitches + 1
			b.hitchMs = b.hitchMs + ((h.top and h.top[1] and h.top[1][2]) or 0)
			if ms > b.worst then b.worst = ms end
		end
	end
	sort(msList)
	local lost = hitchMs or total
	local minutes = seconds > 0 and seconds / 60 or 0
	local rate = minutes > 0 and n / minutes or n
	-- Smoothness: start at 100, lose points for rate, severity mix and time lost.
	local score = 100
	score = score - min(40, rate * 4)
	score = score - min(35, n > 0 and (scoreSum / n) * 4 or 0)
	local lostShare = seconds > 0 and (lost / 1000) / seconds or 0
	score = score - min(25, lostShare * 200)
	if score < 0 then score = 0 end
	if score > 100 then score = 100 end
	score = floor(score + 0.5)
	local culprits = {}
	for _, b in pairs(blame) do culprits[#culprits + 1] = b end
	sort(culprits, function(a, b)
		if a.blame ~= b.blame then return a.blame > b.blame end
		return a.hitchMs > b.hitchMs
	end)
	local top = culprits[1]
	local problem = "No hitches"
	if n > 0 then
		if top then problem = top.name .. " (" .. (cause.Addon or 0) .. " addon hitches)"
		else
			local best, bestN = "Unmeasured", -1
			for _, k in ipairs({ "Addon", "Game", "Unmeasured", "Memory", "Loading" }) do
				if (cause[k] or 0) > bestN then best, bestN = k, cause[k] or 0 end
			end
			problem = best
		end
	end
	return {
		count = n, rate = rate, worst = worst, median = percentile(msList, 0.5), p95 = percentile(msList, 0.95),
		lostMs = lost, severity = sev, cause = cause, causeMs = causeMs, context = ctx,
		addonMs = addonMs, gameMs = gameMs, unmeasMs = unmeasMs,
		score = score, grade = Stats.Grade(score), problem = problem, culprits = culprits,
		samples = samples,
	}
end

-- Percent of part in whole, 0 when whole is 0.
function Stats.Pct(part, whole)
	if not whole or whole <= 0 then return 0 end
	return (part or 0) * 100 / whole
end
