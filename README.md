# Hitch Detector

[![Latest Release](https://img.shields.io/github/v/release/fitzforge/hitch-detector?display_name=tag)](https://github.com/fitzforge/hitch-detector/releases/latest)
[![CI](https://github.com/fitzforge/hitch-detector/actions/workflows/ci.yml/badge.svg)](https://github.com/fitzforge/hitch-detector/actions/workflows/ci.yml)
[![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-blue.svg)](LICENSE)
[![Game: WoW Forever 1.60.x](https://img.shields.io/badge/WoW%3A%20Forever-1.60.x-f0b429.svg)](HitchDetector/HitchDetector.toc)

**Find out what actually caused that frame hitch in World of Warcraft: Forever.**

When your game freezes or stutters, Hitch Detector breaks the slow frame down into **addons**, **the game itself**, and **unmeasured time** (rendering, GPU/disk wait, loading), names the top addons responsible, and captures what happened in that exact frame. Copy the plain-text report and paste it into Discord or a GitHub issue instead of guessing which addon is to blame.

Standalone — works with any set of addons and requires no libraries or dependencies.

---

## Features

- **Frame-by-frame hitch capture** — Watches every frame and records any frame at or above your threshold (default **50 ms**, configurable from 10 to 1000 ms). Loading screens are ignored, and hitches within 3 seconds of a loading screen are clearly tagged.
- **Exact blame breakdown** — Splits every hitch into **addons**, **game**, and **unmeasured** time, and lists the top 5 addons that spent time in that frame.
- **Rich frame context** — Captures combat state, zone/subzone/instance, Lua garbage collection spikes (≥ 1 MB freed or allocated), and in-frame events (`combat start/end`, `loot`, `quest accepted/turned in`, `bags`, `zone/subzone change`, `addon loaded`, `level up`, `target change`, `group change`, `merchant`, `mailbox`, `gossip`, `login/reload`).
- **Session-wide addon summary** — Tracks every addon's average ms/frame, peak ms, frames over 5 / 10 / 50 ms, how many hitches it contributed to (≥ 1 ms), and its share of total hitch time.
- **On-request memory profiling** — Samples every non-secure addon's memory on demand (`/hd mem` or the window button) or on an optional timer (`/hd memory 60`), showing total usage and MB/KB growth per minute. Secure Blizzard addons are skipped safely.
- **Self-measuring & ultra-light** — Reports its own average ms/frame alongside the game profiler's figure for Hitch Detector itself.
- **Copy-ready plain-text reports** — One click or `/hd report` opens a clean, colour-code-free report already selected for `Ctrl+C`, and automatically saves your last session's report on logout (`/hd last`).
- **Report dashboard** — `/hd dashboard` opens a movable chart window: cause and severity bars, a hitch timeline, culprit bars, and a score trend across saved sessions. Charts are drawn only while the window is open.
- **Session stats** — Each hitch gets a severity tier (Minor, Moderate, Severe, Critical), a cause (Addon, Game, Unmeasured, Memory, Loading), and a score that weighs combat and clusters. The session gets a 0–100 smoothness score and a letter grade. `/hd report` is split into Summary, Severity breakdown, Causes by category, Top culprits, Worst hitches, Timeline, Memory, and Settings.
- **Session history** — Each finished session (logout, reload, or `/hd reset`) is stored as compact data: start and end time, character, zone, totals, culprit addons, and hitch records (time, length, top addons). Reports are built from that data when you ask. List sessions with `/hd sessions`, open one with `/hd session <n>`, or limit the list to a date and time range. The last 20 sessions are kept by default (5–100), with up to 500 hitch records each (the worst ones, plus totals, when a session has more). History is pruned at logout.
- **Graceful profiler fallback** — Addon timings come from the client's `C_AddOnProfiler`. If the profiler is disabled or unavailable, Hitch Detector still records hitches, frame times, heap activity, and context.

---

## Install

1. Download **`HitchDetector-0.1.1.zip`** from the [latest release](https://github.com/fitzforge/hitch-detector/releases/latest) *(use the release zip, not GitHub's "Source code" archive)*.
2. Extract the zip into your WoW: Forever `AddOns` folder:
   ```text
   World of Warcraft/_forever_/Interface/AddOns/
   ```
   Verify that this file exists after extracting:
   ```text
   World of Warcraft/_forever_/Interface/AddOns/HitchDetector/HitchDetector.toc
   ```
3. **Restart World of Warcraft completely** the first time you install it (WoW only discovers newly added addon folders on startup). For later updates, `/reload` is enough.

---

## Quick Start

- Type **`/hd`** or **`/hitch`** (or click **Hitch Detector** in the minimap Addon Compartment) to open the window.
  - **Left column:** addons ranked by average ms/frame and how many hitches each was involved in.
  - **Right column:** most recent hitches with duration and top offending addons.
  - **Bottom bar:** Pause/Resume, Reset, Sample memory, Copy report, Sessions, plus inline controls for threshold, memory interval, and chat alerts.
- Play normally. When you hit a stutter — or after a session — click **Copy report** (or run `/hd report`) and press **`Ctrl+C`**.
- Forgot to copy before logging out or reloading? Run **`/hd last`** on your next login to pull up the previous session's report, or **`/hd sessions`** (or the window's **Sessions** button) to pick any saved session.

---

## Slash Commands

| Command | Description |
| --- | --- |
| `/hd` or `/hitch` | Show or hide the Hitch Detector window |
| `/hd report` | Open the current session report, pre-selected for `Ctrl+C` |
| `/hd dashboard` | Open or close the chart dashboard |
| `/hd last` | Open the report automatically saved at the end of your previous session |
| `/hd sessions` | List saved sessions, newest first (the window's **Sessions** button does the same) |
| `/hd session <n>` | Open saved session `n` (`1` is the newest) |
| `/hd sessions <from> <to>` | List sessions overlapping that range. Dates are `YYYY-MM-DD` or `YYYY-MM-DDTHH:MM` (local time) |
| `/hd sessions keep <n>` | Keep at most this many sessions (`5`–`100`, default `20`) |
| `/hd sessions hitches <n>` | Keep at most this many hitch records per session (`50`–`2000`, default `500`); if a session has more, the worst are kept and the totals still count every hitch |
| `/hd pause` / `/hd resume` | Pause or resume watching (when paused, `OnUpdate` is detached and costs nothing) |
| `/hd reset` | Clear all counters and hitches and start a fresh session |
| `/hd threshold <ms>` | Set the hitch threshold in ms (`10`–`1000`, default `50`) |
| `/hd chat on` / `off` | Print a local chat line on each hitch, throttled to once every 2 s (default `off`) |
| `/hd mem` | Sample addon memory immediately |
| `/hd memory <seconds>` | Set automatic memory sampling interval (`10`–`3600`, or `0` for on-request only; default `0`) |
| `/hd help` | Print available commands and current settings in chat |

---

## Reading a Report

```text
Hitch Detector 0.1.1 report · 2026-12-10 21:04
Client: 1.60.1 build 12345 (interface 16001), enUS
Session: 42m 10s measured · 151,203 frames · 16.7 ms a frame on average (60 fps)
Hitches (frames of 50 ms or more): 37 · worst 812 ms · 4.1 s in all
Time per frame on average: addons 2.31 ms · game 9.12 ms · unmeasured 5.27 ms (drawing, waiting, loading)
Frames over 5/10/50 ms: whole game 20410/3021/40 · all addons together 812/95/12

Addons, most time per frame first (avg ms a frame · peak ms · frames over 5/10/50 ms · hitches it was in · its share of hitch time):
 1. SomeAddon (Some Addon) · 0.84 · 120 · 310/45/3 · 12 of 37 · 31.0%
 ...

Hitch lines: time into the session · frame · addons, game, unmeasured · top addons in ms · context
Worst hitches:
  12m 03s · 812 ms · addons 640, game 120, unmeasured 52.0 · SomeAddon 600, OtherAddon 22.3 · in combat · Orgrimmar - Valley of Strength · events: loot, bags
Last 15 hitches, newest first:
  ...

Memory (sampled 4 times, last 40s ago): addons 210.4 MB, Lua in all 230.1 MB
  SomeAddon (Some Addon) 52.1 MB (+120 KB a minute)
  ...
Lua memory growth between frames: about 1.4 MB a minute; garbage collections that freed 1 MB or more at once: 6

Hitch Detector used 0.0040 ms a frame on average (memory samples 4, 3.10 ms each; window 0.0002 ms a frame); the game's profiler says 0.0050 ms a frame
Settings: hitch threshold 50 ms · chat line off · memory sample on request only
```

### What the numbers mean

- **Addon names** — Listed by folder name, followed by the TOC title in parentheses when they differ.
- **`avg ms a frame`** — Average time the addon spends on every frame. Small numbers compound: 30 addons at `0.20 ms` each add `6 ms` to every single frame.
- **`peak ms`** — Slowest single frame seen for that addon this session (`<5`, `5+`, `10+`, or `50+` when the exact peak wasn't exceeded after the session baseline).
- **`frames over 5/10/50 ms`** — Count of frames where that addon crossed each mark, hitch or not. Frequent spikes over 10 ms cause noticeable micro-stutter even with a low average.
- **`hitches it was in` & `share of hitch time`** — Number of recorded hitches where the addon took at least `1 ms`, and its percentage of all recorded hitch time. An addon with a high share is the first suspect to inspect.
- **`addons / game / unmeasured`** — Splits the slow frame into addon Lua, the client's own work, and everything outside the profiler (rendering, waiting on GPU/disk, loading). If a hitch is mostly `game` or `unmeasured`, an addon wasn't the cause.
- **`events`** — Events fired in that frame. Hitches tagged `loot`, `bags`, or `quest turned in` point toward addons reacting to those events; `loaded SomeAddon` indicates a load-on-demand spike.
- **`Lua garbage collection freed X MB`** — A Lua GC sweep happened during that hitch. High memory growth rates (shown under **Memory**) cause bigger and more frequent sweeps.
- **`Worst hitches`** — Shown automatically whenever you have more than 15 hitches so the worst spikes are never pushed off the report.
- **`just after a loading screen`** — Addons often initialize right after loading finishes; these hitches are usually less concerning than mid-gameplay hitches.
- **`Hitch Detector sampled memory or its baseline just before`** — Marks hitches immediately following Hitch Detector's own memory scan or initial baseline capture. Leave `/hd memory 0` (the default) if periodic sampling causes noticeable pauses.

---

## How It Works & Overhead

- **Per-frame work is tiny:** On each `OnUpdate`, Hitch Detector checks `elapsed`, reads two profiler totals (`LastTime` for whole game and all addons), checks `collectgarbage("count")`, and polls `RecentAverageTime` for 4 addons round-robin — with **zero per-frame table allocations**. Everything else runs only on a hitch, once a second while the window is open, or on demand.
- **Handles frame-lagged profiler readings:** On WoW: Forever, `C_AddOnProfiler` `LastTime` values often reflect the previous completed frame. When a hitch occurs, Hitch Detector reads the top addons on both the hitch frame and the immediately following frame and keeps whichever reading has the larger whole-game `LastTime` (without ever double-counting consecutive hitches).
- **Low overhead:** Targets well under **0.05 ms/frame** in game (under `0.003 ms/frame` on Lua 5.1 in the included 300,000-frame / 150-addon benchmark) and prints its own measured cost in every report.
- **Why memory sampling defaults to on-request (`0`):** `UpdateAddOnMemoryUsage()` walks every addon's Lua memory table and can itself take several milliseconds when many addons are loaded. Sampling on demand (or when generating a report) keeps normal gameplay hitch-free.

---

## Privacy & Safety

- **No hooks, no tampering:** Never hooks or wraps any other addon's functions, never modifies game frames or CVars, and never executes code from strings.
- **Zero communication:** Sends no chat messages, no addon channel messages, and no network traffic. The optional hitch alert (`/hd chat on`) prints locally to your chat frame only.
- **Minimal saved data:** Stores your settings, the last session's report (still capped at 16,000 characters), and session history as compact structured data in `HitchDetectorDB`. Addon names are stored once and referred to by number. Each hitch record is a short string of time, length, and culprit ids with their milliseconds. At the defaults the saved data stays well under 1 MB. Oldest sessions are dropped at logout when the session cap is reached.

---

## Development & Tests

The core logic is covered by a standalone Lua 5.1 test suite (also passes under LuaJIT) with a controllable client/profiler stub:

```bash
lua5.1 tests/test_core.lua
lua5.1 tests/bench.lua
```

### Repository layout

```text
HitchDetector/
  HitchDetector.toc   # Addon manifest (Interface 16001)
  Core.lua            # Frame watcher, profiler sampling, hitches, reports, slash commands
  UI.lua              # Native Blizzard-template window & copy dialog
  LICENSE             # GPL-3.0 license copy shipped inside the addon
tests/
  stub.lua            # Mock WoW client, frames, clock, memory & frame-lagged profiler
  test_core.lua       # Unit & integration tests
  bench.lua           # 300,000-frame / 150-addon per-frame overhead benchmark
```

---

## Changelog & License

- See [CHANGELOG.md](CHANGELOG.md) for release history.
- Licensed under the **GNU General Public License v3.0** — see [LICENSE](LICENSE).
