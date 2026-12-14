# Moco

[![CI](https://github.com/cyberhirsch/Moco/actions/workflows/ci.yml/badge.svg)](https://github.com/cyberhirsch/Moco/actions/workflows/ci.yml)
[![Licence: MIT](https://img.shields.io/badge/licence-MIT-blue.svg)](LICENSE)

Open-source motion control for the **Zeapon AXIS** motorized camera slider (developed for the AXIS 120 Pro) and the **PONS** pan/tilt head: a macOS app with a keyframe timeline and curve editor, plus a documented Bluetooth LE protocol so others can build their own tools.

An independent alternative to the Zeapon Lab phone app, for people who want to run slide, pan and tilt from a computer, edit moves as curves, and control a Sony Alpha camera in the same timeline.

![Moco with a simulated slider and head: devices and jog controls on the left, camera picture in the middle, camera settings on the right, keyframe curves below](docs/screenshots/main-window.png)

## Status

Early, and tested on exactly one rig: an AXIS 120 Pro slider (firmware 1.4.4) with one PONS head (firmware 1.6.3) and a Sony A7C II, in December 2026.

| Part | State |
|---|---|
| Bluetooth LE protocol for AXIS slider and PONS head ([docs/PROTOCOL.md](docs/PROTOCOL.md)) | Jog, stop, positions and stored points confirmed on the hardware; runs and linking only partly. Results in [docs/GAPS.md](docs/GAPS.md) |
| Hardware probe (Python, [probe/](probe/README.md)) | Used for the first hardware session: scan, info, jog, stored points, one run |
| App: jog, zero point, calibration, travel limits on the real slider and head | Works on the test rig. The stop at the travel limits is new and not yet confirmed on hardware |
| App: playing a programmed move on the real rig | Written, not yet run on hardware |
| Camera picture over USB (any camera the Mac sees as a video device, e.g. Sony USB Streaming) | Works |
| Sony camera over Wi-Fi (A7C II): connect, read all settings, live view ([docs/CAMERA.md](docs/CAMERA.md)) | Confirmed on the camera. Setting values, taking pictures and recording reported working; focus steps not yet confirmed |
| Sony Bluetooth remote (A7C II): shutter, record, AF-ON, focus, zoom | The camera is found; pairing with a Mac not yet completed |
| Sony camera over USB remote, other bodies (FX30, A7 III) | Planned |
| Stop motion (frame-by-frame capture, onion skinning) | Planned |

The protocol was worked out from the vendor's Android app for interoperability with hardware we own. It is unofficial and may be wrong in places. Use at your own risk, and keep a hand near the power switch.

Not affiliated with Zeapon or Sony.

If you own this hardware and want to help, running the [probe](probe/README.md) and sending the log files is the most useful thing you can do.

## The app

A macOS app (Swift, SwiftUI, macOS 14 or later, Apple Silicon). It opens with the devices you used last. Without hardware, add the simulated slider and head from the Add device menu to try the timeline.

**Devices**
- Add the Zeapon AXIS slider and the PONS head over Bluetooth, or simulated ones, from the Add device menu. Presets at the top of the window bring a saved set of devices back in one step.
- Jog slide, pan and tilt. Positions are shown in mm and degrees, with the devices' own step counts underneath.
- **Set zero here** stores a reference point in the devices; they only report positions once one exists.
- **Calibrate…** walks through six positions you can judge by eye (both ends of the rail, head level and tipped up, head forward and turned right) and works out steps per mm and per degree. A second method measures a single timed move.
- Once an axis is calibrated, Moco slows it near its travel limits and stops it there. Uncalibrated axes can be jogged but not sent to a position.

**Camera**
- Picture from any video device the Mac sees, for example a Sony body in USB Streaming mode, with focus peaking. Frames can be saved as PNG.
- Sony camera over Wi-Fi: shutter, aperture, ISO, white balance, trigger, record and live view; focus as near/far steps and, from the camera's own focus readout, towards a position. Bluetooth remote for trigger and record. Details and the first-test steps are in [docs/CAMERA.md](docs/CAMERA.md).

**Timeline**
- One track per axis and per camera setting, with previous/next keyframe arrows on every track.
- Curve editor: drag keyframes, linear, ease, bezier or hold, bezier handles, flat and smooth handles, easing presets, multiple selection and box select, copy and paste, time and value fields, double-click or Option-click to add.
- Parts of a curve that an axis cannot follow because they are faster than its top speed are drawn red; a speed strip shows how close the move is to the limit.
- New, Open and Save for shots; undo and redo.
- Preview, run and record, timelapse (move, settle, shoot), and a Stop all button (Esc).

### Get it

Every push builds the app on GitHub: open the latest run under [Actions](https://github.com/cyberhirsch/Moco/actions/workflows/ci.yml) and download the `Moco-mac` artifact. Tagged versions appear under [Releases](https://github.com/cyberhirsch/Moco/releases).

The app is not signed with an Apple Developer ID. The first time, open it with right-click > Open, or allow it under System Settings > Privacy & Security.

### Build it

On a Mac with Xcode 16 or the Swift 6 toolchain:

```
swift build
swift test
swift run Moco              # run from source
scripts/build-app.sh        # dist/Moco.app and a zip of it
```

What is assumed instead of measured is listed in [docs/GAPS.md](docs/GAPS.md).

## What is here

| Path | What |
|---|---|
| `Sources/MocoKit` | Protocol, devices, simulator, rig, sequence model, playback. No UI. |
| `Sources/MocoApp` | The SwiftUI app |
| `Tests/MocoKitTests` | Unit tests, run against the simulator and a fake camera |
| `scripts/build-app.sh` | Builds `Moco.app` |
| `Design/icons` | App icon and in-app symbols, with their sources |
| [PLAN.md](PLAN.md) | Goals, architecture, phases, risks |
| [TASK.md](TASK.md) | Build task for the macOS app |
| [docs/PROTOCOL.md](docs/PROTOCOL.md) | Zeapon AXIS and PONS Bluetooth LE protocol, as read from the app code |
| [docs/CAMERA.md](docs/CAMERA.md) | Sony camera control over Wi-Fi and Bluetooth: what is built, the protocol as implemented, first hardware test |
| [docs/GAPS.md](docs/GAPS.md) | Every assumption waiting for a test result |
| [probe/](probe/README.md) | Python scripts to test the protocol on real hardware, with a simulator |

## Safety

The tools in this repository cannot send firmware-update commands. That block is deliberate and has no switch.

## Licence

[MIT](LICENSE).
