# Moco

Open-source motion control for the Zeapon AXIS slider and PONS head, with Sony camera control, for macOS.

**Status: early.** Nothing here has been tested on hardware yet. The Bluetooth protocol was worked out from the vendor's Android app for interoperability with hardware we own; it is unofficial and may be wrong in places. Use at your own risk, and keep a hand near the power switch.

Not affiliated with Zeapon or Sony.

## What is here

| Path | What |
|---|---|
| [PLAN.md](PLAN.md) | Goals, architecture, phases, risks |
| [TASK.md](TASK.md) | Build task for the macOS app |
| [docs/PROTOCOL.md](docs/PROTOCOL.md) | Zeapon AXIS and PONS Bluetooth LE protocol, as read from the app code |
| [probe/](probe/README.md) | Python scripts to test the protocol on real hardware, with a simulator |

## Goals

- Drive slide, pan and tilt together, with keyframes and editable curves.
- Control a Sony camera at the same time: focus, shutter, aperture, ISO, white balance, record, timelapse trigger.
- Camera feed with focus peaking.

## Safety

The tools in this repository cannot send firmware-update commands. That block is deliberate and has no switch.

## Licence

Not chosen yet. Until a licence file is added, all rights are reserved.
