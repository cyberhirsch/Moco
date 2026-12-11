# Moco

Open-source motion control for the Zeapon AXIS slider and PONS head, with Sony camera control, for macOS.

**Status: early.** Nothing here has been tested on hardware yet. The Bluetooth protocol was worked out from the vendor's Android app for interoperability with hardware we own; it is unofficial and may be wrong in places. Use at your own risk, and keep a hand near the power switch.

Not affiliated with Zeapon or Sony.

## The app

A macOS app (Swift, SwiftUI, macOS 14 or later). It opens on a **demo rig**: a simulated slider, head and camera, so everything can be tried without hardware.

- Jog slide, pan and tilt; positions in mm and degrees.
- Timeline with one track per axis and per camera setting. Edit the curves: drag keyframes, choose linear, ease, bezier or hold, Option-click to add a keyframe.
- Keyframe every camera setting: shutter, aperture, ISO, white balance, focus.
- Camera feed with focus peaking (on the demo rig: a test scene that reacts to position and focus).
- Preview, run and record, timelapse (move, settle, shoot), and a Stop all button (Esc).
- Switch the rig to "Zeapon over Bluetooth" to drive the real slider and PONS. That path is written from the protocol spec and has never run against hardware.

Build and run on a Mac with Xcode 16 or the Swift 6 toolchain:

```
swift build
swift test
swift run Moco
```

What is assumed instead of measured is listed in [docs/GAPS.md](docs/GAPS.md).

Not done yet: real camera backends (the camera is simulated on both rigs), the Mac's own camera as a feed source, a signed .app bundle.

## What is here

| Path | What |
|---|---|
| `Sources/MocoKit` | Protocol, devices, simulator, rig, sequence model, playback. No UI. |
| `Sources/MocoApp` | The SwiftUI app |
| `Tests/MocoKitTests` | Unit tests, run against the simulator |
| [PLAN.md](PLAN.md) | Goals, architecture, phases, risks |
| [TASK.md](TASK.md) | Build task for the macOS app |
| [docs/PROTOCOL.md](docs/PROTOCOL.md) | Zeapon AXIS and PONS Bluetooth LE protocol, as read from the app code |
| [docs/GAPS.md](docs/GAPS.md) | Every assumption waiting for a test result |
| [probe/](probe/README.md) | Python scripts to test the protocol on real hardware, with a simulator |

## Safety

The tools in this repository cannot send firmware-update commands. That block is deliberate and has no switch.

## Licence

Not chosen yet. Until a licence file is added, all rights are reserved.
