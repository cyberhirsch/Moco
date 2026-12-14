# Moco

[![CI](https://github.com/cyberhirsch/Moco/actions/workflows/ci.yml/badge.svg)](https://github.com/cyberhirsch/Moco/actions/workflows/ci.yml)
[![Licence: MIT](https://img.shields.io/badge/licence-MIT-blue.svg)](LICENSE)

Open-source motion control for the **Zeapon AXIS** motorized camera slider (developed for the AXIS 120 Pro) and the **PONS** pan/tilt head: a macOS app with a keyframe timeline and curve editor, plus a documented Bluetooth LE protocol so others can build their own tools.

An independent alternative to the Zeapon Lab phone app, for people who want to run slide, pan and tilt from a computer, edit moves as curves, and (planned) control a Sony Alpha / FX camera in the same timeline.

## Status

Early. **Nothing here has been tested on hardware yet.**

| Part | State |
|---|---|
| Bluetooth LE protocol for AXIS slider and PONS head ([docs/PROTOCOL.md](docs/PROTOCOL.md)) | Written from the vendor app's code, unconfirmed on a device |
| Hardware probe (Python, [probe/](probe/README.md)) | Works against its simulator; first hardware test pending |
| macOS app on the simulated demo rig | Builds and passes its tests in CI; not yet reviewed on screen |
| macOS app on the real slider and head over Bluetooth | Written, never run against hardware |
| Sony camera control over Wi-Fi (A7C II): shutter, aperture, ISO, white balance, trigger, record, live view ([docs/CAMERA.md](docs/CAMERA.md)) | Written from public protocol descriptions, tested against a fake camera only, never run against a camera |
| Sony Bluetooth remote (A7C II): shutter, record, AF-ON, focus, zoom | Written, never run against a camera |
| Sony camera over USB, other bodies (FX30, A7 III), absolute focus | Planned |

The protocol was worked out from the vendor's Android app for interoperability with hardware we own. It is unofficial and may be wrong in places. Use at your own risk, and keep a hand near the power switch.

Not affiliated with Zeapon or Sony.

If you own this hardware and want to help, running the [probe](probe/README.md) and sending the log files is the most useful thing you can do.

## The app

A macOS app (Swift, SwiftUI, macOS 14 or later). It opens on a **demo rig**: a simulated slider, head and camera, so everything can be tried without hardware.

- Jog slide, pan and tilt; positions in mm and degrees.
- Timeline with one track per axis and per camera setting. Edit the curves: drag keyframes, choose linear, ease, bezier or hold, Option-click to add a keyframe.
- Keyframe every camera setting: shutter, aperture, ISO, white balance, focus.
- Camera feed with focus peaking (on the demo rig: a test scene that reacts to position and focus).
- "Sony camera" in the devices panel connects a real camera over Wi-Fi or as a Bluetooth remote in place of the simulated one. Unconfirmed on a camera; the steps for a first test are in [docs/CAMERA.md](docs/CAMERA.md).
- Preview, run and record, timelapse (move, settle, shoot), and a Stop all button (Esc).
- Switch the rig to "Zeapon over Bluetooth" to drive the real slider and PONS. That path is written from the protocol spec and has never run against hardware.

Build and run on a Mac with Xcode 16 or the Swift 6 toolchain:

```
swift build
swift test
swift run Moco
```

What is assumed instead of measured is listed in [docs/GAPS.md](docs/GAPS.md).

Not done yet: a camera test on hardware, camera control over USB, repeatable (absolute) focus on a real camera, a signed .app bundle.

## What is here

| Path | What |
|---|---|
| `Sources/MocoKit` | Protocol, devices, simulator, rig, sequence model, playback. No UI. |
| `Sources/MocoApp` | The SwiftUI app |
| `Tests/MocoKitTests` | Unit tests, run against the simulator |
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
