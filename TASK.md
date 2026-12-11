# Task: build the Moco macOS app, mockup first

Build the app described in [PLAN.md](PLAN.md) to the point where only the results of the hardware and camera tests are missing. Until those results exist, every device runs against a simulator, so the whole app can be used, demonstrated and tested without a slider or a camera.

Read first: [PLAN.md](PLAN.md), [docs/PROTOCOL.md](docs/PROTOCOL.md), [probe/README.md](probe/README.md).

## 1. Result

A macOS app (Swift, SwiftUI, macOS 14 or later, Apple Silicon) in this repository that

1. opens to one main window with the layout in section 3,
2. runs completely on simulated devices by default ("Demo rig"),
3. lets the user edit motion and camera settings as curves on a timeline,
4. shows a camera feed with focus peaking,
5. can keyframe every camera setting,
6. plays a sequence back against the simulated rig, and
7. has every hardware-dependent value and behaviour isolated behind the gaps in section 6, each marked in code with `// GAP(<id>)`.

It builds and its tests pass on GitHub Actions (macOS runner). The development PC runs Windows and cannot compile it, so CI is the first proof that it builds.

## 2. Structure

```
Package.swift
Sources/
  MocoKit/              no UI, no Apple UI frameworks; fully unit-tested
    Protocol/           frame building and parsing for slider and PONS, safety guard
    Transport/          Link protocol; BLE link (CoreBluetooth); simulated link
    Devices/            ZeaponSlider, ZeaponHead, Camera protocol + backends
    Rig/                axes, units, limits, link handshake
    Sequence/           tracks, keyframes, curves, evaluation, document format
    Playback/           player, strategies (firmware points / streamed speed), timelapse loop
    Sim/                simulated slider, PONS and camera
  MocoApp/              SwiftUI app
    Views/              main window, panels, curve editor, feed view
    Peaking/            focus peaking filter (Core Image or Metal)
Tests/MocoKitTests/
.github/workflows/ci.yml
```

- `MocoKit` is a Swift package so a later iPhone app can reuse it.
- Port the frame builders, parsers, guard and simulator from `probe/zprobe` (Python). The unit tests there are the reference: the Swift tests must assert the same byte strings.
- The firmware-update block list from `probe/zprobe/proto.py` is carried over unchanged and sits in the lowest send path. No flag disables it.
- No third-party dependencies unless one is clearly needed; say why in the commit that adds it.
- Camera code is written fresh. Do not copy from GPL projects. The Sony SDK is not used or referenced in this repository.

## 3. Main window

Approved layout, one window, four areas and a toolbar.

**Toolbar**: project name; Back to start; Preview; Run and record; Stop all (always enabled, always visible, also on the Escape key).

**Left, Devices and jog**
- One row per device: slider, head, camera. State (searching, connected, lost), battery, connect and disconnect.
- Jog: a two-axis pad for pan (x) and tilt (y), a one-axis control for slide. Releasing a control stops that axis. Dead zone 0.1, as in the vendor app.
- Live position per axis in real units (mm, degrees), marked as estimated when it is not measured.

**Centre, Camera feed**
- Live view from the camera backend. In the demo rig: the Mac's own camera, or a bundled test clip if there is none.
- Focus peaking overlay: toggle, colour, threshold. Edge detection on the luminance of the feed, drawn over the image.
- Focus control under the feed. Shows absolute position where the camera reports one, otherwise near/far step buttons.

**Right, Camera settings**
- Shutter, aperture, ISO, white balance (mode and Kelvin), focus, record state.
- Each setting has a keyframe button (diamond): filled when a keyframe exists at the playhead, click to add or remove.
- White balance lock: reads the current value and fixes it as Kelvin.
- Timelapse: interval, frame count, settle time, resulting duration.
- A setting the connected camera cannot control is shown disabled with the reason, not hidden.

**Bottom, Timeline and curve editor**
- Tracks: Slide, Pan, Tilt, Focus, and one per keyframed camera setting.
- Curve editor on a shared time axis: add, move, delete keyframes; per-keyframe interpolation (linear, ease, bezier with handles, hold); select a track to edit, others stay visible dimmed; zoom and scroll in time; snap to frames or to timelapse frames.
- Continuous values (positions, focus, Kelvin) are curves. Discrete values (shutter, aperture, ISO steps) are stepped tracks that change at keyframes.
- Scrubbing the playhead updates the readouts and, in the demo rig, the simulated rig.
- Per-axis limits are drawn in the editor; a curve cannot leave them.

## 4. Sequence model

- A sequence has a duration, a mode (video or timelapse) and tracks.
- A track has a target (axis or camera setting), a value type (continuous or stepped) and keyframes (time, value, interpolation, handles).
- Evaluation: `value(track, time)`; also first derivative for continuous tracks, since streamed playback needs speed.
- Document: one JSON file, versioned, human-readable. Open, save, undo and redo through the standard document architecture.

## 5. Playback

Two strategies behind one interface. Which one a rig uses is a capability, decided after the hardware test.

- **Firmware points**: reduce each motion track to the firmware's stored points (up to 6), set point speed, run with the firmware's own run commands. Known to match what the vendor app does. Curves are approximated by straight moves between points.
- **Streamed speed**: the app sends jog speed updates at a fixed rate along the curve. Gives free curves. Needs GAP(jog-rate) and GAP(position-feedback).

Timelapse: for each frame, move to the frame's position, wait the settle time, apply stepped camera changes, trigger, wait for capture done, continue.

Video: back to start, start record, run, stop record.

Stop all: stop commands to every axis and the run-stop command to every device, then stop record. Must work from any state, including mid-connect.

## 6. Gaps to fill from test results

Each gap has one place in code, a simulated value so the app works now, and the probe step that settles it.

| Id | Unknown | Simulated as | Settled by |
|---|---|---|---|
| `names` | advertised names and services of slider and PONS | values from the app code | probe step 1, 2 |
| `reply-addr` | address byte on replies to device commands | `00` | probe step 3 |
| `battery` | battery byte encoding | plain percent | probe step 3 |
| `step-order` | byte order and sign of positions | big-endian unsigned | probe step 5, 6 |
| `units` | steps per mm (slide), per degree (pan, tilt) | 1000 / mm, 100 / degree | probe step 7 |
| `limits` | travel limits per axis | 0 to 1200 mm, ±180°, ±45° | probe step 6, 7 |
| `direction` | physical meaning of direction 1 and 2 | 1 = positive | probe step 6 |
| `speed-unit` | speed value to mm/s and degrees/s | linear | probe step 7 |
| `jog-keepalive` | whether jog must be repeated to keep moving | not needed | probe step 6 |
| `jog-rate` | how often jog speed can be updated, and how smoothly | 20 Hz | new probe step, to be written |
| `position-feedback` | whether position is reported while moving | only on stop; estimated between | probe step 4, new probe step |
| `absolute-step` | whether a stored point accepts a position the device did not report itself | accepted | new probe step, to be written |
| `link-loss` | what an axis does when the link drops mid-move | keeps moving | probe, with care |
| `link-handshake` | replies to the slider and PONS announcements, and whether a run needs them | echoed, needed | probe step 8 |
| `start-skew` | time between slider and PONS starting a run | 100 ms | probe step 8 |
| `back-to-start` | which of `35 01` / `35 03` means arrived | `35 01` | probe step 8 |
| `play-time` | how run duration follows from point speed | fixed | probe step 8 |
| `cam-transport` | working transport per camera (Wi-Fi, USB) | simulated camera | camera probe |
| `cam-properties` | which settings each body accepts, with ranges | full set | camera probe |
| `cam-focus` | absolute focus set, absolute read, or steps only | absolute | camera probe |
| `cam-liveview` | live view format, size and rate | Mac camera | camera probe |
| `cam-latency` | trigger and capture-done latency | 150 ms | camera probe |

When a gap is settled: change the one marked place, replace the simulated value with the measured one, add a test with the recorded bytes from the probe log.

## 7. Order of work

1. Package, CI workflow, empty app that builds on the runner.
2. `MocoKit` protocol layer ported from the probe, with the same tests.
3. Simulated slider, PONS and camera; rig; link handshake.
4. Sequence model, curve evaluation, document format, tests.
5. Main window with all four areas on the demo rig: jog, readouts, feed with peaking.
6. Curve editor.
7. Camera settings panel with keyframe buttons and stepped tracks.
8. Playback: firmware-points strategy, timelapse loop, video run, stop all.
9. Streamed-speed strategy against the simulator.
10. Real links: CoreBluetooth for slider and PONS, behind the same interface as the simulator.
11. README with screenshots, and a gap report listing every `GAP` and its state.

Steps 1 to 9 need no hardware. Step 10 is written from the spec and first proven on the test day.

## 8. Done when

- CI is green: build and unit tests.
- A new user can start the app, see the demo rig connected, jog three axes, set keyframes for position, focus and aperture, shape the curves, press Preview and watch the simulated rig and the readouts follow the curves.
- Focus peaking visibly marks sharp edges in the feed and can be switched off.
- A timelapse sequence runs on the demo rig: move, settle, trigger, repeat, with the frame counter advancing.
- Stop all halts everything within one command interval in every state.
- Every unknown in section 6 is a marked, single place in code, and the gap report lists them.
- No firmware-update command can be sent; a test proves it.

## 9. Not part of this task

Real camera backends beyond the simulated one (they follow the camera probe), the Sony SDK add-on, iPhone and Android apps, signing and notarisation, panorama and matrix modes.
