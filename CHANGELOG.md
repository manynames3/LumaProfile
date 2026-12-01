# Changelog

Every LumaProfile version, what changed, and what we learned while fixing it. Newest first. Full release notes for each version are in [`docs/releases/`](docs/releases/).

Tested hardware throughout: Mac mini (Apple Silicon), Dell S3221QS (main), ASUS VP229 (rotated), MacBook Pro built-in screen, X-Rite i1 Display Pro.

## 0.1.10 (2026-12-01) — current

**Fixed: screens staying black after waking.** The likeliest cause was LumaProfile's own "black-screen guard" (added in 0.1.5, background version in 0.1.7). When a screen went to sleep, macOS's normal fade to black looked like a blackout to it, so it switched profiles on the sleeping screen.

- Removed the guard completely. LumaProfile runs nothing in the background and removes the old background guard the first time it opens.
- LumaProfile only changes a screen's profile when you click Use New Profile, Go Back to Old Profile, or Old / New. A CI check (`Scripts/ci/check-display-safety.sh`) fails the build if any other code changes a profile, writes a screen's curve directly, or installs a background agent.
- New safety gate (`VideoCurveSafety`): a calibration curve must start near black, rise steadily, be at least 20% bright halfway up and end at 70% or more. Anything else is refused at build and install, and quarantined if found.
- After switching a profile on, LumaProfile reads back every screen and puts the old profile back if any went dark.
- Back to standard calibration curves (see 0.1.9). Profiles that 0.1.9 changed are restored automatically on first launch, and screens using them are switched back.

**Verified on hardware (2026-12-01):** restore put both screens back on their original profiles; the yellow, blotchy whites were gone; 25 forced sleep/wake cycles with a 1-second curve logger running showed no change at all to either screen's curve. A multi-day soak is in progress.

## 0.1.9 (2026-11-30) — withdrawn

Tried to make it impossible for a profile to touch the video signal by removing the calibration curve (`vcgt`) and folding the calibration into the profile with ArgyllCMS `applycal`.

- **Why it failed:** macOS draws relative to a profile's own white, so a profile alone cannot move the white point. The folded tone curves went flat near white, and on the ASUS near-white areas turned yellow and blotchy. Our CI colour-accuracy test passed but did not catch this; real screens did.
- Withdrawn the next day. The download was deleted; the `v0.1.9` tag and its source remain.
- Also found: macOS keeps a display's profile in memory, so rewriting a profile file in place has no effect until the profile is set again. 0.1.10 never rewrites an installed profile.

## 0.1.8 (2026-11-27)

- Checked every profile installed by earlier versions at each start: healthy ones locked, damaged ones (an ArgyllCMS "Dispwin Temp" copy, or a black curve) moved to `Quarantined Profiles`.
- Still had the background guard from 0.1.7 (removed in 0.1.10).

## 0.1.7 (2026-11-27)

- **Blocked the proven cause of black screens during calibration.** ArgyllCMS's `dispwin` makes a calibration "persistent" on macOS by renaming the screen's profile and writing a temporary copy in its place; interrupted, it leaves the real profile replaced. LumaProfile now checks every ArgyllCMS command and only ever runs `dispwin -?`; `dispread` must use `-K`, never `-k`.
- Installed profiles are locked (macOS "Locked" flag).
- Added a background black-screen guard (LaunchAgent). *Later found to be the likeliest cause of the wake blackouts; removed in 0.1.10.*

## 0.1.6 (2026-11-24)

- Status strip at the bottom of the screen being measured: current step in plain words, progress, Cancel, and a "Waiting for you" prompt with Continue. Needed because the measuring window hides the app on single-screen Macs.

## 0.1.5 (2026-11-24)

- **Found the first real cause of a black screen.** Reproduced on hardware: loading a calibration into the second display (`dispwin -d2 file.cal`) zeroed the *main* display's curve. LumaProfile stopped loading calibrations into any display; the second measuring stage applies the calibration to the test colours instead.
- Added a 2-second in-app check that reset any display whose curve read black. *This is the guard later removed in 0.1.10.*
- Hands-off runs from start to finished profile; Adjust Live closes itself once brightness is on target; plain-language buttons (Use & Check New Profile, Use New Profile, Go Back to Old Profile).

## 0.1.4 (2026-11-23)

- Adjust Live no longer changes a display's curve (it had replaced it while the gauge was open, and a two-display Mac was left with black screens). The full cause was found in 0.1.5.

## 0.1.3 (2026-11-23)

- "Waiting for you" prompt floats above the measuring window, so Continue is visible on small and single screens.

## 0.1.2 (2026-11-23)

- New four-step interface and dark design; Adjust Live brightness and white gauge (about one reading a second); Before | After switch; clearer Prepare checklist (count, Tick All, what Continue is waiting for); dated profile names.
- Fixes: cancel and Restore Before reload calibration through ColorSync; an interrupted run no longer gets stuck when the profile was changed elsewhere; a crash when the meter tool exited early.
- First release built and published automatically by GitHub Actions.

## 0.1.1 (2026-08-21)

- First tagged build: native SwiftUI app driving the bundled ArgyllCMS 3.5.0, with profile install and rollback.

## The black-screen investigation, in short

| Date | What happened | What we learned |
|---|---|---|
| Nov 23 | Both screens black after Adjust Live's Done (0.1.2/0.1.3) | Adjust Live touched the curve; removed in 0.1.4 |
| Nov 24 | Dell black while calibrating the ASUS | Reproduced: ArgyllCMS loading a curve into display 2 zeroed display 1. Fixed in 0.1.5 |
| Nov 27 | Dell black after waking, app closed | Suspected ArgyllCMS profile swapping; blocked in 0.1.7. Guard added |
| Nov 28 | ASUS black overnight | 1-second logger started: curves always came back within seconds of each wake |
| Nov 30 | Black after waking (twice), fixed by unplugging | Logger had stopped; cause unproven. Tried removing the curve (0.1.9) |
| Dec 1 | 0.1.9 whites yellow and blotchy | Profile-only calibration can't move white on macOS. Independent review found the guard switching profiles during sleep fades; the log showed that pattern at 3:20 AM Nov 29 |
| Dec 1 | 0.1.10: guard removed, standard curves, safety gate | 25 sleep/wake cycles: no curve change on either screen |

If a screen ever stays black: press the monitor's own menu button first. If the menu shows over black, the Mac is sending black (choose sRGB in System Settings → Displays and report it). If it says "No signal", the monitor or cable didn't wake (unplug and replug).
