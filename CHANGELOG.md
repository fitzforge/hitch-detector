# Changelog

## 0.1.1 (2026-12-10)

- Fixed: the game's own (secure) addons raised "Cannot get memory usage for secure AddOns" on every memory sample, and the error stopped the sample. They are skipped now, and no error stops a sample.
- Memory is sampled only when you ask (`/hd mem`, or the window's button) by default. Sampling every addon's memory is slow with many addons and could cause a hitch of its own. `/hd memory 60` turns the timer back on; an interval you chose yourself is kept.

## 0.1.0 (2026-12-10)

First version.

- Watches every frame and records each hitch (a frame of 50 ms or more, set
  with `/hd threshold`): its length, the addons that took the most in it, how
  much was addons, the game itself and unmeasured time, and its context
  (combat, zone, instance, the frame's events, garbage collections).
- A per-addon summary for the session: average time a frame, peak, frames over
  5/10/50 ms, the hitches it was in and its share of the hitch time.
- Addon memory sampled every 60 seconds or on request (`/hd memory`,
  `/hd mem`), with each addon's growth.
- A window (`/hd` or `/hitch`) with the addons with the most time, the last
  hitches, the controls and settings, and a report to copy (`/hd report`).
  The last session's report is kept (`/hd last`).
- Optional chat line per hitch (`/hd chat on`), off at first.
- Reports its own cost a frame.
