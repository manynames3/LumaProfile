<div align="center">

# LumaProfile

**Make your Mac screen show true colors.**<br>
Plug in a color meter. Click through 4 steps. Get a checked color profile.

> **Update to 0.1.10.** 0.1.9 is withdrawn: it made whites look blotchy and yellow. Earlier versions had a "black-screen guard" that switched profiles while screens were asleep, the likeliest cause of screens staying black after waking. 0.1.10 removes it, runs nothing in the background, refuses any calibration curve that could darken a screen, and puts profiles changed by 0.1.9 back automatically the first time you open it. If a screen is black, pick sRGB for it in System Settings → Displays, or unplug and replug it. [Details](docs/guide.md#black-screen-safety) · [Every version](CHANGELOG.md).

**[⬇ Download for Mac (0.1.10 preview)](https://github.com/manynames3/LumaProfile/releases/download/v0.1.10/LumaProfile-0.1.10-arm64.dmg)**<br>
<sub>Apple Silicon · macOS 15+ · not notarized, so macOS asks you to approve it once</sub>

<img src="docs/images/hardware.jpg" alt="LumaProfile calibrating a Dell monitor with an i1 Display Pro meter" width="720">

</div>

## What it does

- **Guides you.** 4 short steps. It won't start until you pick the right screen.
- **Shows the change.** Flip Before / After and see it yourself.
- **Helps you set brightness.** *Adjust Live* tells you "lower it" or "raise it".
- **Checks its own work.** It measures the result and gives a grade.
- **Keeps you safe.** Your old profile is saved first. Cancel and it comes back.
- **One install.** The color engine (ArgyllCMS) is inside the app.
- **Private.** Nothing leaves your Mac.

## See it

<table>
  <tr>
    <td width="50%"><img src="docs/images/display.jpg" alt="Pick your display and meter"></td>
    <td width="50%"><img src="docs/images/target.jpg" alt="Pick a target and speed"></td>
  </tr>
  <tr>
    <td align="center"><b>1. Pick screen + meter</b></td>
    <td align="center"><b>2. Pick target + speed</b></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/images/prepare.jpg" alt="Check brightness and white point"></td>
    <td width="50%"><img src="docs/images/history.jpg" alt="Results graded Excellent"></td>
  </tr>
  <tr>
    <td align="center"><b>3. Check brightness</b></td>
    <td align="center"><b>4. See your grade</b></td>
  </tr>
</table>

## Real result

One test on the maker's own screen (Dell S3221QS + i1 Display Pro):

| Color error (avg) | Worst error | White point | Brightness | Gamma |
|:-:|:-:|:-:|:-:|:-:|
| **0.63** | 1.76 | 0.38 | 117 cd/m² | 2.20 |

Lower error is better. LumaProfile graded it **Excellent**. This is one run on one setup. Your results may differ.

## Try it

You need:
- An Apple Silicon Mac on macOS 15 or newer
- An X-Rite i1Display Pro or Plus meter (USB)

1. [Download the DMG](https://github.com/manynames3/LumaProfile/releases/download/v0.1.10/LumaProfile-0.1.10-arm64.dmg) ([all releases](https://github.com/manynames3/LumaProfile/releases)).
2. Open it. Drag LumaProfile to Applications.
3. Right-click the app and choose **Open** the first time.

Want to build it yourself? See the [full guide](docs/guide.md).

## Good to know

- **Not notarized.** macOS may ask you to approve it once. Right-click the app and choose **Open**.
- **Tested on one setup only.** Other screens and meters are untested.
- **No admin password.** Never run it with `sudo`.

## More

- [Full guide](docs/guide.md): steps, safety, rollback, limits
- [Hardware test checklist](docs/manual-hardware-acceptance.md)
- [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [Project notes](PROJECT_STATE.md)

Licensed under AGPLv3. Includes ArgyllCMS 3.5.0 (AGPLv3). See [third-party notices](THIRD_PARTY_NOTICES.md).
