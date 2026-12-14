# Moco: plan for a custom slider and camera control app

Status: plan only, 2026-12-11. No app code written. Nothing has been tested on hardware yet.

## 1. Goal

One app for macOS and Android that

- drives the Zeapon AXIS 120 Pro on all three axes (slide, pan, tilt) over Bluetooth LE,
- remote-controls a Sony camera at the same time (FX30, A7C II, A7 III),
- ties both together: keyframes that hold position and focus, timelapse (move, settle, shoot), video moves with record start and stop.

## 2. What is known

### Slider and head (from the decompiled Zeapon Lab app, see [PROTOCOL.md](docs/PROTOCOL.md))

- The slider and the pan/tilt head are two Bluetooth devices. The phone connects to both; there is no relay and no master. The app tells each device which axes the other has, then sends commands to both.
- Slider: name `ZP-AXIS Slider`, service `00000001-1212-efde-1523-785fef13d123`, write `f001`, notify `f004`.
- Head: the single-axis PONS (confirmed by the owner, 2026-12-11), name `PONS Pan*`, service `0000f001-1212-efde-1523-785fef13d123`, one write+notify characteristic `ff02`.
- Axis split in this combination: the AXIS slider itself carries slide (address `01`) and pan (address `02`); the PONS is assigned tilt during linking.
- Slider framing: `[axis] [command] 0D 0A 82`. PONS framing differs: no axis byte, no terminator, frames zero-padded to 12 bytes. No pairing, no encryption, no checksum on either.
- Link handshake: status query to both, pan-direction query to the PONS, then `00 80 06` to the PONS and `00 80 01` to the slider. Run commands carry the other device's axes as suffix: `04` on the slider link, `01 03` on the PONS link.
- Known commands: jog and stop per axis, keyframe create/read/delete/go-to, point speed, back to start, run/loop/stop for preview and video, battery, firmware version, status, timelapse settings.
- A multi-axis run is coordinated by the phone: back-to-start to all devices, wait for all, then start to each in turn.

### Cameras (web research, sources in section 9)

| | FX30 | A7C II | A7 III |
|---|---|---|---|
| Sony Camera Remote SDK (macOS, Windows, Linux; no Android) | yes | yes | not supported |
| Sony PTP over USB (own code or libgphoto2 style) | likely, no ID in libgphoto2 | yes | yes |
| Sony PTP over Wi-Fi (PTP/IP) | yes, needs access authentication | yes, needs access authentication | not verified, probably USB only |
| Bluetooth remote (buttons only) | not verified | yes | yes, firmware 3.00+ |
| Wired release (Multi terminal) | yes | no (USB-C only) | yes |

What each path can control:

- **Sony SDK**: everything, including absolute focus position ("Focus Position Setting", needs calibration per lens and again after a camera firmware update; on the FX30 not verified), shutter, ISO, aperture, white balance, record, live view, zoom, in-camera interval shooting.
- **PTP**: shutter, ISO, aperture, white balance mode and Kelvin, capture, record, live view, AF, focus magnifier, zoom. Focus only as relative near/far steps.
- **Bluetooth remote**: half and full shutter, record, AF-ON, C1, zoom, focus near/far with speed. Reports focus, shutter and record state. No exposure or white balance settings.

Consequences:

- Repeatable focus keyframes are realistic on the A7C II and perhaps the FX30, on macOS only (Sony SDK). On Android and on the A7 III focus is relative steps, so focus keyframes drift.
- "Lock white balance" means: read the current white balance, then set the camera to a fixed Kelvin value. A true AWB-lock command over PTP is not verified.
- Frame interval is driven by the app (move, settle, trigger), not by the camera's own interval function, so frames stay in step with the motion.

## 3. Architecture

Decided 2026-12-11: separate native apps in separate repositories, macOS first. Public open-source release, built and distributed through GitHub.

- **macOS app**: Swift and SwiftUI, CoreBluetooth for slider, PONS and the Sony Bluetooth remote, Network framework for PTP/IP, ImageCaptureCore for PTP over USB (Apple's own camera framework, which avoids the `ptpcamerad` conflict; to be verified in phase 1).
- **iPhone**: the Swift core is written as a Swift package so an iOS app can reuse it. Only the UI would be new.
- **Android**: a later rewrite in Kotlin against the same protocol spec.
- **Shared between all apps**: a protocol repository with the spec and recorded test frames, so each app is tested against the same data.
- **Sony SDK**: not bundled (licence). Absolute focus is an optional macOS add-on where the user supplies the SDK.
- **Build**: this PC runs Windows and cannot compile Swift apps. Code is built on the MacBook and by GitHub Actions on macOS runners.
- **Repository contents**: own spec and code only. No APK, no decompiled sources, no code copied from GPL projects.

Layers:

1. **Transport**: BLE link (slider, head, camera remote), PTP/IP, PTP/USB, Sony SDK.
2. **Devices**: `ZeaponSlider`, `ZeaponHead`, `SonyCamera` (one interface, three backends), each exposing capabilities so the UI shows only what the connected body can do.
3. **Rig**: axis model (slide, pan, tilt, focus), units and limits, link handshake between slider and head.
4. **Sequencer**: keyframes, runs, timelapse loop, record sync.
5. **UI**: connect, jog, keyframes, camera panel, sequence, run.

Safety built into layer 1: an allow-list of command prefixes. Firmware-update commands (`fe01`, `fe05`, `fe0d0a`, `4F54..`, `0D0A80..`) cannot be sent by this app at all.

## 4. Phases

### Phase 0: hardware probe (Python scripts, no app)

Purpose: turn "read from code" into "seen on the device". Small `bleak` scripts, run from the Mac or this PC.

1. Scan: record advertised names, services and characteristics of slider and PONS; confirm they match the code.
2. Read-only queries: firmware version, status, battery.
3. Jog one axis at the lowest speed for half a second, stop, read position. Repeat per axis.
4. Calibrate: position units per millimetre and per degree, direction meaning, travel limits.
5. Link handshake slider + head, then a three-axis A to B run.
6. Answer the open questions in PROTOCOL.md (about 20), update the spec.

Done when: all three axes jog and stop on command, and an A to B run works from a script.

### Phase 1: camera probe (scripts, no app)

1. A7C II and FX30: PTP/IP over Wi-Fi with access authentication. Read and set shutter, ISO, white balance; trigger; record; relative focus steps.
2. A7 III: the same over USB.
3. Bluetooth remote on each body: pair, trigger, record, focus near/far, state notifications.
4. macOS: Sony SDK sample, absolute focus on A7C II and FX30.
5. Measure trigger latency per path (needed for timelapse settle times).

Done when: a per-camera capability table exists that is measured, not researched.

### Phase 2: core library

Transport, devices, rig and link handshake as a Swift package, with unit tests against recorded frames from phases 0 and 1 and a simulated slider for development without hardware.

### Phase 3: macOS app, motion only

Connect screen, three-axis jog (slider rocker plus pan/tilt pad), keyframes A/B and more, speed, back to start, run, loop, stop, battery and status.

### Phase 4: camera in the app

Camera connect, settings panel (shutter, ISO, aperture, white balance fixed/Kelvin, focus), live view where the path allows, record start/stop tied to runs.

### Phase 5: combined sequences

- Timelapse: move, settle, trigger, wait for capture done, next. Interval, frame count, exposure ramp optional.
- Video: back to start, start record, run, stop record.
- Focus as fourth axis: absolute on Sony SDK bodies, relative elsewhere, clearly labelled.
- Save and load setups.
- Stop motion: frame-by-frame capture. The rig steps to the next position, waits for the animator, and takes one frame on a key press or button; step back to redo a frame.
- Onion skinning for stop motion: the last captured frames shown semi-transparent over the live picture, with adjustable opacity and number of frames.

### Phase 6: packaging

macOS build published as a GitHub release (signing and notarisation need an Apple Developer account, 99 USD per year; without it users must allow the app manually), short manual.

### Later: iPhone and Android apps

## 5. Risks

- The PONS uses a second, different frame format, so two encoders are needed and both must be verified on hardware.
- The firmware runs moves itself between stored points. Free curves with many keyframes would need streamed jog speeds, and whether jog can be updated fast enough is unknown.
- Start of a multi-axis run is sequential per device, so there is a small skew between slider and head. Size unknown.
- Sony warns that some PTP commands may stop working on some models from 2027.
- The Sony SDK licence forbids standalone redistribution. An open-source release would have to ship without it.
- macOS grabs USB cameras for its own service (`ptpcamerad`); USB PTP there needs a workaround.
- Zeapon firmware updates may change the protocol. The Zeapon app stays usable for updates.

## 6. Decisions

- Native apps, separate repositories, macOS first (2026-12-11).
- Public open-source release through GitHub (2026-12-11).
- First hardware test: 2026-12-14 on a MacBook Pro M5.
- Licence: MIT (2026-12-11).

## 7. Not in scope

Firmware updates of slider or head, Zeapon's panorama/matrix modes (can follow later).

## 8. Files

- [PROTOCOL.md](docs/PROTOCOL.md): Zeapon protocol spec.
- [probe/](probe/README.md): hardware probe scripts.
- [TASK.md](TASK.md): build task for the macOS app.

## 9. Sources (camera research)

- https://support.d-imaging.sony.co.jp/app/sdk/en/index.html
- https://support.d-imaging.sony.co.jp/app/sdk/licenseagreement_d/en.html
- https://support.d-imaging.sony.co.jp/app/cameraremotecommand/en/index.html
- https://helpguide.sony.net/promobile/mc/v1/en/contents/supported_camera.html
- https://helpguide.sony.net/ilc/1720/v1/en/contents/TP0002287120.html
- https://github.com/gphoto/libgphoto2
- https://github.com/watsonmw/alphawire
- https://github.com/coral/freemote
- https://github.com/Staacks/alpharemote
- https://gethypoxic.com/blogs/technical/sony-camera-ble-control-protocol-di-remote-control
