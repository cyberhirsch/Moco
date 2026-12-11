# Zeapon AXIS motorized slider ("ZP-AXIS Slider") — BLE protocol

Source: static reading of the decompiled Zeapon Lab Android app (build 2026-06-21). The decompiled sources are not part of this repository; `file:line` citations refer to a local JADX output. Nothing was executed and no traffic was captured.

- **OBSERVED** = read directly from code; the citation is `file:line` relative to `work/jadx/sources`.
- **INFERRED** = a conclusion drawn from the code, not stated by it.
- Everything about what the *device* does (reply contents not parsed by the app, physical directions, units of steps) is unverified until a BLE capture confirms it. See "Open questions".

Short names used in citations:

| Short | File |
|---|---|
| `nm` | `com/zeapon/sdk/device/nm.java` (AXIS device class) |
| `m0` | `com/zeapon/sdk/device/m0.java` (base class) |
| `b/f`, `b/m`, `b/e` | send/receive bridge, AXIS bridge subclass, send queue thread |
| `a/l`, `a/k`, `a/a`, `a/i` | GATT write, GATT callback, notify enabling, scan callback |
| `c/c` | notification reassembly thread |
| `d/a`, `d/g` | number/hex helpers, hex string <-> bytes |
| `CM` | `com/zeapon/sdk/ZPCentralManager.java` |
| `CLM` | `com/zeapon/sdk/ZPConnectListeningManager.java` |
| `Hdr` | `com/zeapon/sdk/constant/ZPCmdHeader.java` |
| `VMF` | `com/memphis/zeapon/Fragment/VideoModeFragment.java` |

Other bare file names: two-letter classes (`ej.java`, `jj.java`, `qj.java`, ...) are reply handlers in `com/zeapon/sdk/device/`; `ZPDeviceXManager.java`, `ZPDeviceXData.java`, `ZPBTReceiveModel.java` are in `com/zeapon/sdk/model/`; `ZPDefine.java` in `com/zeapon/sdk/constant/`; `ZPHardwareDeviceType.java` in `com/zeapon/sdk/states/`; `MainActivity.java`, `DeviceControlActivity.java` in `com/memphis/zeapon/Activity/`; `ByteUtil.java`, `CustomToast.java` in `com/memphis/zeapon/Utils/`; `ZPReceiverHelper.java` in `com/memphis/zeapon/helper/`.

---

## 1. Transport

| Item | Value | Status |
|---|---|---|
| Service | `00000001-1212-efde-1523-785fef13d123` | OBSERVED `nm:33` |
| Write characteristic | `0000f001-1212-efde-1523-785fef13d123` (all commands) | OBSERVED `nm:34`, bound to `m0.f413d` in `a/k:206-208` |
| Notify characteristic | `0000f004-1212-efde-1523-785fef13d123` (all replies and events) | OBSERVED `nm:35`, enabled in `a/a:49-58` |
| Battery read characteristic | none for AXIS. `m0.i`, `m0.l`, `m0.m` stay empty in `nm`; battery is a command (`fd02`) | OBSERVED `nm:32-60`, `nm:489-497` |
| Write type | `WRITE_TYPE_NO_RESPONSE` (`setWriteType(1)`), every write | OBSERVED `a/l:75`, `a/l:211`, `b/f:259` |
| Notifications | `setCharacteristicNotification(true)`, then `ENABLE_NOTIFICATION_VALUE` (`01 00`) written to every descriptor of `f004`; the app waits up to 5 s for `onDescriptorWrite`, then reports "connect complete" | OBSERVED `a/a:51-73`, `a/a:103-109`, `a/k:169-179` |
| MTU | never requested (no `requestMtu` anywhere in SDK or app) -> default ATT MTU 23, 20 payload bytes | OBSERVED (absence, grep), consequence INFERRED |
| Connection | `connectGatt(ctx, false, cb, 2)` = direct connect, LE transport; 5 s connect timeout; `discoverServices()` right after connect | OBSERVED `a/l:166-169`, `a/k:128` |
| Pairing / bonding / encryption | none. No `createBond`, no key exchange, no challenge | OBSERVED (absence, grep) |
| RSA (`assets/rsa_public_key.pem`) | RSA helper classes exist only in the app package (`com/memphis/zeapon/Rsa/*`, `com/memphis/zeapon/Utils/RSA*.java`). No call site in `com/zeapon/sdk` and none elsewhere in the app outside those classes. Not part of BLE control | OBSERVED (grep) |
| "Rolling code" `fe06` | implemented in the SDK (`nm:535-543`) but never called by the app (no `getRollingCode` call in `com/memphis`) -> not a required handshake | OBSERVED |

### Scan and device selection

- Scan has no filter, scan mode 1 (balanced). OBSERVED `a/l:114-117`.
- A result is accepted when its name is a substring of the concatenated known device names and contains `ZP-` or `PONS Pan`. OBSERVED `a/i:54-58`.
- Known AXIS names: `ZP-AXIS Slider`, `ZP-AXIS Slider-Test`, `-Image`, `-TestA`, `-AP`, all device type 180 (slider). OBSERVED `ZPDefine.java:16` (embedded device list), `ZPDefine.java:34-35`.
- Class choice: device type slider and name `startsWith("ZP-AXIS Slider")` -> `new nm()`. OBSERVED `CLM:150-158`. Hardware type `ZPHardwareDeviceSingleSlider` for any name containing `ZP-AXIS Slider`. OBSERVED `ZPHardwareDeviceType.java:48-49`.
- Firmware version is also read from the advertisement: the hex between the first `ff` in the scan record and the device MAC, byte-reversed. OBSERVED `a/i:103-128`. INFERRED: manufacturer data = version bytes followed by the MAC.

---

## 2. Framing

### 2.1 Sending

All frames are plain bytes, written as one characteristic write. There is no length byte and no checksum. OBSERVED `d/g:23-36` (hex string -> bytes, nothing added), `a/l:200-217`.

```
[ADDR 1 byte] [OPCODE + PARAMS ...] 0D 0A 82
```

- Terminator `0d0a82` is appended by the AXIS bridge to every command. OBSERVED `b/m:22-25`, `b/m:40-43`, `ZPDefine.java:15`.
- `ADDR` (first byte) selects the target inside the device:

| ADDR | Target | How it gets there |
|---|---|---|
| `00` | whole device ("linkage"/common commands) | bridge method `b()` prepends `00`. OBSERVED `b/m:28-31` |
| `01` | axis 1 = slide | per-axis commands prepend `ZPDeviceXData.prefix`. OBSERVED `nm:42-49`, `ZPDeviceXManager.java:14-20` |
| `02` | axis 2 = pan (lone AXIS, or AXIS + single-axis PONS; removed when a two-axis head is linked, section 8) | same, second axis exists because `n = "0103"` has length > 2. OBSERVED `nm:36`, `nm:50-59`. Bridge method `c()` also prepends `02` (panorama/matrix). OBSERVED `b/m:34-37` |

- Axis mapping for a lone AXIS: slide = `deviceX 1`, horizontal pan = `deviceX 2`. OBSERVED `com/memphis/zeapon/Utils/ZPConnectHelper.java:373-381`. **Correction:** this does not make the system two-axis. The app supports three axes (slide, pan, tilt) by adding a separately connected head; with a two-axis head the AXIS is reduced to slide only (ADDR `02` is then unused on the slider) and pan + tilt move to the head. See section 8. OBSERVED `ZPConnectHelper.java:370-394`, `nm:106-109`.
- OTA frames are the only ones sent raw, without `ADDR`/terminator handling by the bridge (`w.f(...)`). OBSERVED `nm:63-73`, `nm:1624-1632`.
- No chunking of commands. The longest control frame is 12 bytes (create point). INFERRED from the layouts below.

### 2.2 Number encoding helpers

| Helper | Result | Citation |
|---|---|---|
| `d.a.a(value, width)` | big-endian hex, zero-padded to `width` hex chars | OBSERVED `d/a:90-100` |
| `d.a.a(String)` on 4 hex chars | byte swap -> **little-endian 16 bit** | OBSERVED `d/a:102-106` |
| `d.a.a(String)` on 8 hex chars | full byte reversal (LE32), **except** when the value is < 65536: then the result is `00 00 lo hi`, not `lo hi 00 00` | OBSERVED `d/a:107-113` |

The 8-char quirk matters for shutter times: 1000 ms -> `00 00 e8 03`, 100000 ms -> `a0 86 01 00`.

### 2.3 Send timing

- Commands with a reply go through one queue thread per device: write, then sleep 100 ms before the next. OBSERVED `b/e:23-41`, `b/f:201-217`.
- Jog ("start moving") bypasses the queue and is written immediately. OBSERVED `nm:713`, `b/f:219-225`, `a/l:64-81`.
- Reply timeout 3000 ms. For commands sent with "active timeout" (no reply expected) the timer is 500 ms and expiry counts as success. With "no timeout" the handler stays registered until the event arrives. OBSERVED `ZPBTReceiveModel.java:37-78`, `CustomToast.java:9` (500).

### 2.4 Receiving

1. Each notification is turned into a lowercase hex string. OBSERVED `a/k:33-56`, `d/g:8-21`.
2. Strings are concatenated; if the buffer contains `0d0a82` it is split on that string and every piece is one frame. A buffer without the terminator is discarded. OBSERVED `c/c:34-56`. The split works on the hex text, so it is not byte-aligned (a match across nibbles is possible). OBSERVED.
3. Frame = `[ADDR 1 byte][payload]`. The first byte becomes `prefixType`, the rest becomes `dataHex`. Frames shorter than 2 bytes are dropped. OBSERVED `b/m:57-62`.
4. `dataHex` is matched against the pending reply keys with `startsWith`; first match wins and gets the callback. OBSERVED `b/f:284-313`.
5. Unmatched frames go through a fixed chain of special cases (section 5). OBSERVED `b/f:318-572`.

Reply `ADDR` is `01`/`02` for per-axis replies (it selects the axis in `setPointTempByPrefix`). OBSERVED `ZPDeviceXManager.java:35-39`, `nj.java:31-33`. Its value on replies to `00` commands is not used by the app -> unknown.

---

## 3. Init sequence

No handshake is required by the code: after notifications are enabled the app simply starts sending queries. OBSERVED `a/a:103-109`.

What the app does after connecting a single AXIS (order OBSERVED `VMF:1309-1368`, `VMF:1270-1306`; before that `MainActivity.java:228`, `:635`, `:1062`):

| # | Step | TX bytes | Purpose |
|---|---|---|---|
| 1 | firmware version | `00 fe 04 0d 0a 82` | stored, used for feature gating |
| 2 | device status | `00 08 00 0d 0a 82` | resume a running mode |
| 3 | `checkSelectDone` | (no traffic) sets suffix `o = "03"` for a lone device | OBSERVED `CM:1702-1717` |
| 4 | speed level | `00 fe 07 0d 0a 82` | |
| 5 | battery | `00 fd 02 0d 0a 82` | |
| 6 | firmware version again | `00 fe 04 0d 0a 82` | |
| 7 | device status again | `00 08 00 0d 0a 82` | |
| 8 | only if status is not `0800`: read points 1..6 on both axes, then get play time | `01 03 0N 0d 0a 82`, `02 03 0N 0d 0a 82`, `00 30 07 03 0d 0a 82` | restore UI |

`o` ("peripheral codes") is a suffix appended to every linkage command (`30xx`, `31xx`, `33xx`, `34xx`, `35xx`, `fe08xx`). For a single connected device it is the constant `03`. OBSERVED `CM:1711`, `ZPDefine.java:25`. With several devices it is the sorted concatenation of the other devices' codes. OBSERVED `CM:3672-3685`. Sections 3-7 assume a lone AXIS, `o = 03`; section 8 covers the linked case.

Not sent to a lone AXIS: slider-type/pan-type announcements `8001`/`8002`/`8006` (only when a separate pan head is connected, `CM:3135-3143`, `nm:511-532`), stop-flashing `fd03` (Micro3 only, `CM:4209-4220`), calibrate / confirm-point-mode / set-fw-point-mode (`nm` does not override them; base class returns an empty success, `m0:324-338`).

---

## 4. Command reference

All TX rows show the full frame except the terminator: append `0d 0a 82`. `P` = axis byte `01` (slide) or `02` (pan). `o` = `03`. RX shows `dataHex`, i.e. after the leading ADDR byte. All layouts OBSERVED at the cited lines; remarks marked INFERRED are not.

### 4.1 Queries

| Name | TX | RX prefix / layout | Notes |
|---|---|---|---|
| Firmware version | `00 fe 04` | `fe 04 v1 v2 v3` (>= 5 bytes) | version = the 6 hex chars, each pair parsed as a decimal number, e.g. `010405` = 1.4.5. `nm:500-508`, `ej.java:31-36`, `c/a:36-43` |
| Battery | `00 fd 02` | `fd 02 BB` | `BB` handed to the UI as a 2-char string. `nm:489-497`, `lm.java:29-33`. Hex vs. decimal percent: open question |
| Speed level | `00 fe 07` | `fe 07 LL PP` | `LL` = speed level (UI shows high/low speed mode), `PP` = point speed percent, stored as the global percent. `nm:467-475`, `cm.java:32-47`, `VMF:2467-2496`. Also arrives unsolicited (section 5) |
| Device status | `00 08 00` | `08 SS` | see status table below. `nm:478-486`, `km.java:29` |
| Play time | `00 30 07 o` | `30 01 T(4 bytes BE) [W(4 bytes BE)] ...` | `T` = run duration in ms (UI divides by 1000). `W` = second ms value used by the timelapse screen. `nm:558-567`, `ij.java:29-33`, `VMF:685-690`, `SmartDelayFragment.java:555-556`, `ByteUtil.java:99-101` |
| Rolling code | `00 fe 06` | `fe 06 01` = ok | never called by the app. `nm:535-543`, `gj.java:31` |

Status byte `SS` (meaning from which screen the app restores, `DeviceControlActivity.java:535-619`; mode names partly INFERRED from fragment/modeTag use at `:105-248`):

| `08SS` | App reaction |
|---|---|
| `0800` | idle |
| `0801` | video screen, running, no loop |
| `0802` | video screen, running, loop |
| `0807` | video screen, recording, loop |
| `0808` | video screen, recording, no loop |
| `0813` | panorama (modeTag 4) |
| `0814` | matrix (modeTag 5) |
| `0825` | modeTag 3 (INFERRED stop-motion) |
| `0833`, `0844` | modeTag 2 (custom timelapse) |
| `0853`, `0854` | modeTag 1 (smart timelapse) |
| `0865` | modeTag 6 (camera) |
| `08ff` | treated like idle when devices disagree (`MainActivity.java:684`) |

### 4.2 Jog

| Name | TX | RX | Notes |
|---|---|---|---|
| Start moving | `P 02 DD 00 SH SL` | none awaited | `DD` = direction `01` or `02`. `SH SL` = speed, big-endian 16 bit = `maxSpeed * int(pct * 0.9) / 100`, `maxSpeed = 1200`, `int(pct*0.9)` floored at 1. So the range is 12..1080 (`000c`..`0438`). Written immediately, no queue. `nm:696-715`, `nm:45`, `nm:54` |
| Stop moving | `P 02 DD 00 00 00` | slide: `03 S1 S2 S3 S4`; pan: `02 S1 S2 S3 S4` | i.e. the jog frame with speed 0. `DD` = last direction used. Reply key is `03` for axis 1, `02` for axis 2. The 4 bytes are the current position ("step"); the app stores them as an opaque 8-char string and echoes them when creating a point. `nm:718-727`, `qj.java:22-28`, `CM:4264-4275` |

- Direction: the app sends `1` for joystick value > 0 and `2` for < 0; stop is sent when |value| <= 0.1. Percent = `|joystick| * globalSpeedPercent`. OBSERVED `VMF:2010-2041` (slide), `VMF:2044-2075` (pan). Which physical direction `01` is: unknown.
- The app re-sends "start moving" whenever the joystick value changes. Whether the device needs a repeat/keep-alive while moving: unknown.
- Before the first stop reply the stored position is the placeholder `0000000f`. OBSERVED `nm:48`, `CM:4266`. The UI refuses to create a point without a real step (`VMF:1057`, `CM:723-725`).

### 4.3 Points (keyframes)

Points are stored per axis. Index `i` is 0-based in the SDK; up to 6 points are read (`VMF:1647`, `CM:3068`). A new point must have `i == current point count`; only the last point can be deleted. OBSERVED `CM:1842`, `CM:1983`.

| Name | TX | RX | Notes |
|---|---|---|---|
| Create point `i` (sent once per axis) | `P 1i i0 VV S1 S2 S3 S4 PP` | `10 0x ..` (3 bytes), key `100_P`; success iff it starts with `10 01` | `1i i0`: hex digits `1`,`i`,`i`,`0` (point 0 = `10 00`, point 1 = `11 10`, point 2 = `12 20`). `VV` = `pointSpeed / 24` where `pointSpeed = 1200 * pct / 100` (100 % -> `32`). `S1..S4` = that axis' current step, verbatim. `PP` = global speed percent (100 -> `64`). `nm:599-628`, `ZPDeviceXData.java:17-25`, `b/f:432-438`, `CM:1933-1957` |
| Read point `i` (once per axis) | `P 03 NN`, `NN = i+1` | `03 NN FF VH VL S1 S2 S3 S4` (9 bytes), key `03NNxxP` | `FF` = flag, `VH VL` = point speed BE, step 4 bytes. A point with step `00000000` or speed 0 counts as "not set". `nm:570-596`, `jj.java:44-57`, `b/f:351-353` |
| Delete point `i` | `00 00 0i 01`; for `i = 0`: `00 00 00 00` | none awaited (500 ms) | digits `0`,`0`,`0`,`i`,`0`,`1`. `nm:653-668` |
| Clean all points | `00 00 00 00` | one frame per axis: `03 S1..S4` (slide) and `02 S1..S4` (pan), key `03-02` | the reply steps are stored as each axis' current position. `nm:671-680`, `nj.java:31-40`, `b/f:425-430` |
| Switch / go to point | `00 00 AA BB` | none awaited (500 ms) | `AA`, `BB` = 1-based point numbers. The app sends `(1, N)` when the first point is tapped and `(N, 1)` when the last is tapped (`N` = point count). INFERRED: `AA` = point to move to. `nm:683-693`, `VMF:1026-1041` |
| Change point speed (once per axis) | `P 01 01 VH VL` | `01 ..` (3 bytes), key `01_P` | `VH VL` = `1200 * pct / 100` big-endian, pct 1..100 (100 % -> `04 b0`). Sent when the speed slider is released; the app then re-reads the play time. `nm:730-748`, `CM:1601-1610`, `b/f:417-419`, `VMF:851-853`, `VMF:1202-1208`, `CM:3054-3065` |

Delete point `i` and switch `(i, 1)` produce the same bytes (`00 00 0i 01`). OBSERVED from the two builders above. How the firmware tells them apart: unknown.

Only with more than one device connected the app also sends linkage mappings `00 30 01 c i i 0 VH VL S1..S4` and `00 30 02 c i VH VL` (`c` = peripheral code digit). OBSERVED `ZPDeviceXManager.java:91-119`, `:51-79`, `CM:1870-1911`, `nm:631-650`. Not sent for a lone AXIS (`CM:1836`, `CM:1925-1957`).

### 4.4 Preview and video run

There is no "set duration" command in the AXIS class. Duration follows from the point speed percent (4.3) and is read back with "Play time" (4.1). OBSERVED: `nm` has no setter; `Hdr:22-23` (`PlayTime`) are only reply prefixes.

| Name | TX | RX / completion | Notes |
|---|---|---|---|
| Back to start | `00 35 04 00 o` | event `35 01 ..` or `35 03 ..` (key `3501-3503`, no timeout) | same frame for preview and video. `nm:833-843`, `nm:883-893`, `b/f:355`, `b/f:540-543` |
| Start preview | `00 35 01 01 o` | event `14 0x ..` (key `140`, no timeout) | `nm:846-862` |
| Start preview, loop | `00 35 01 05 o` | same | `nm:848-849`, `Hdr:190` |
| Stop preview | `00 35 01 00 o` | none awaited | `nm:865-875` |
| Start video | `00 35 02 01 o` | event `14 0x ..` | `nm:896-912` |
| Start video, loop | `00 35 02 05 o` | same | `Hdr:200` |
| Stop video | `00 35 02 00 o` | none awaited | `nm:915-925` |

Sequence used by the app for a lone AXIS (OBSERVED `CM:211-273` preview, `CM:442-513` video; `nm.b(true)` returns false at `nm:101-103`, which selects this branch):

1. Back to start, wait for `3501`/`3503`.
2. Start (loop or not), wait for `140`.
3. On `140`, if loop is off, the SDK sends Stop itself and reports "exit". With loop on, nothing is sent until the user stops.

The loop flag is only a local variable that picks the `01`/`05` variant. OBSERVED `nm:878-880`, `CM:1197`.

The back-to-start handler fires on either `3501` or `3503` and is not removed afterwards. OBSERVED `b/f:575-586`. Which of the two means "arrived": unknown.

### 4.5 Timelapse, stop-motion, camera (linkage variants used by the AXIS)

`LE16` and `LE32*` are the helpers from 2.2 (`LE32*` has the < 65536 quirk).

| Name | TX | RX / completion | Notes |
|---|---|---|---|
| Photos, smart mode | `00 30 03 00 00 o` | none | count is not sent. `nm:928-938` |
| Photos, custom / stop-motion / camera | `00 30 03 LE16(n) o` | none | `nm:1056-1066`, `:1184-1194`, `:1330-1340` |
| FPS (all modes) | `00 30 04 FF o` | none | `FF` = fps, 1 byte. `nm:941-951` |
| Shutter time (all modes) | `00 30 05 NR LE32*(ms) o` | none | `NR` = `10` with noise-reduction flag, else `00`. Input text `"a/b"`, decimal or integer seconds -> ms. `nm:954-1001`, `:1082-1129`, `:1212-1264` |
| Interval, smart / custom | `00 30 06 LE16(v) o` | none | `v` = the integer typed in the UI; unit INFERRED seconds. `nm:1004-1014`, `:1132-1142` |
| Start smart / custom | `00 31 01 01 o` | event `05 02 ..` (no timeout) | `nm:1030-1040`, `:1145-1155` |
| Stop smart / custom | `00 31 01 00 o` | none | `nm:1043-1053`, `:1171-1181` |
| Back to start, smart / custom | `00 31 01 04 o` | event `31 01` or `31 03` | `nm:1017-1027`, `:1158-1168` |
| Stop-motion: enter / exit | `00 33 01 01 o` / `00 33 01 02 o` | none | `nm:1280-1303` |
| Stop-motion: back to start | `00 33 01 04 o` | event `33 01` or `33 03` | `nm:1267-1277` |
| Stop-motion: take photo | `00 33 02 03 o` | `22 07 ...`, payload after 2 bytes returned raw | `nm:1306-1315`, `cl.java:28-33` |
| Stop-motion: skip photos | `00 33 02 07 LE16(n) o` | `22 07 ...` | `nm:1318-1327` |
| Camera mode: start / stop | `00 34 01 01 o` / `00 34 01 02 o` | none | `nm:409-432` |
| Camera mode: take | `00 34 02 02 o` | `22 07 ...` | `nm:1369-1378` |
| Camera mode: back to start | `00 34 01 04 o` | `34 01 ..` | `nm:1356-1366` |

Panorama / matrix are addressed to the pan axis (ADDR `02`): `02 40 02 LE16(focal) <ratio> <order> 02|01`, `02 40 03 NR LE32*(ms)`, `02 40 06 LE16(v)`, `02 40 04 01` -> `40 04 10 ..`, `02 40 01 01` (start, completion `05 02`), `02 40 01 00` (stop). OBSERVED `nm:1381-1614`.

### 4.6 Other

| Name | TX | Notes |
|---|---|---|
| Close device | `00 ff` | called by "close all connected devices". Effect on the device (power off?) unknown. `nm:546-555`, `CM:1794-1802` |
| Query / exit firmware point-setting mode | `00 fe 08 00 o` / `00 fe 08 01 o` -> `fe 08 0x SS` | the app only calls the query for EVO / pan-tilt heads (`VMF:1415`). The version check in `nm:780-818` did not decompile cleanly |
| Firmware / image update | exists (`fe01`, `4F5441`, `4F5442`, `0D0A..` data blocks). Deliberately not documented. Do not send frames starting `00 fe 01`, `00 fe 05`, `4f 54 4x` | `nm:63-73`, `nm:1624-1670` |

---

## 5. Unsolicited notifications

Evaluated only when no pending reply key matches. Prefixes are on `dataHex` (after ADDR). All OBSERVED in `b/f:318-572`.

| Prefix | Layout | Meaning in the app |
|---|---|---|
| `1f 10` (10 bytes total) | `1f 10 [k n] [x x] VH VL S1 S2 S3 S4` (`k`,`n` = nibbles) | `k = 0`: position/speed update while the carriage is moved without the app joystick; stored as that axis' current step and speed (ignored while the app is jogging that axis). `k = 1`: hardware "set point" button; the app answers by creating point index `n`. `b/f:440-476`, `CM:3313-3338`, `ZPReceiverHelper.java` (createPoint with `substring(1,2)`) |
| `fe 07` | `fe 07 LL PP` | speed level / percent changed on the device. `b/f:477-505` |
| `14 0x` | | run reached its end ("complete shoot") when no start command is pending. `b/f:356-386`, `Hdr:24` |
| `06 01` | | only used with the older non-linkage video start. `b/f:388-405` |
| `35 01`, `35 03` | | back-to-start progress, preview/video. `b/f:355`, `:540-543` |
| `31 01`, `31 03` | | back-to-start, timelapse. `b/f:407`, `:534-537` |
| `33 01`, `33 03` | | back-to-start, stop-motion. `b/f:415`, `:528-531` |
| `05 00`, `05 02` | | timelapse finished. `b/f:416`, `:508-526` |
| `05 09` | | reached shoot location. `b/f:320-327` |
| `20 09`, `21 09` | rest = remaining photos | `b/f:546-556` |
| `30 01` / `07` | `T(4) W(4)` ms | play / wait time push. `b/f:560-571` |
| `40 04 12`, `40 04 11` | | panorama/matrix remaining photos / time. `b/f:329-349` |

---

## 6. Worked examples

Complete byte strings as written to `f001`. Replies are what the parser expects on `f004`; `??` = not determined statically. Lone AXIS, `o = 03`.

**Connect init**

```
(enable notifications on f004: CCCD <- 01 00)
TX 00 fe 04 0d 0a 82        RX ?? fe 04 v1 v2 v3 0d 0a 82
TX 00 08 00 0d 0a 82        RX ?? 08 00 0d 0a 82          (idle)
TX 00 fe 07 0d 0a 82        RX ?? fe 07 LL PP 0d 0a 82
TX 00 fd 02 0d 0a 82        RX ?? fd 02 BB 0d 0a 82
```

**Jog slide, direction 1, 50 %** (`int(50*0.9) = 45`, `1200*45/100 = 540 = 0x021c`)

```
TX 01 02 01 00 02 1c 0d 0a 82          (no reply awaited)
```

Pan, direction 2, 100 % (`1080 = 0x0438`): `02 02 02 00 04 38 0d 0a 82`.

**Stop slide**

```
TX 01 02 01 00 00 00 0d 0a 82
RX 01 03 S1 S2 S3 S4 0d 0a 82          (S = current slide position, keep it)
```

Stop pan: `TX 02 02 02 00 00 00 0d 0a 82`, `RX 02 02 P1 P2 P3 P4 0d 0a 82`.

**Set point A** (index 0, speed 100 %: `VV = 1200/24 = 0x32`, `PP = 0x64`)

```
TX 01 10 00 32 S1 S2 S3 S4 64 0d 0a 82     RX 01 10 01 ?? 0d 0a 82
TX 02 10 00 32 P1 P2 P3 P4 64 0d 0a 82     RX 02 10 01 ?? 0d 0a 82
```

**Set point B** (index 1), after jogging and stopping again to get new positions:

```
TX 01 11 10 32 S1 S2 S3 S4 64 0d 0a 82     RX 01 10 01 ?? 0d 0a 82
TX 02 11 10 32 P1 P2 P3 P4 64 0d 0a 82     RX 02 10 01 ?? 0d 0a 82
```

**Run A -> B in N seconds.** Duration cannot be written directly; set the speed percent, read the resulting time, adjust.

```
TX 01 01 01 02 58 0d 0a 82     RX 01 01 ?? ?? 0d 0a 82     (50 %: 600 = 0x0258)
TX 02 01 01 02 58 0d 0a 82     RX 02 01 ?? ?? 0d 0a 82
TX 00 30 07 03 0d 0a 82        RX ?? 30 01 T1 T2 T3 T4 ... 0d 0a 82    (T = ms, big-endian)
   ... repeat with another percent until T is close to N*1000 ...
TX 00 35 04 00 03 0d 0a 82     wait for ?? 35 01 .. / ?? 35 03 ..      (back to A)
TX 00 35 02 01 03 0d 0a 82     wait for ?? 14 0x ..                    (run finished)
TX 00 35 02 00 03 0d 0a 82                                             (stop, as the app does)
```

Use `35 01 01` / `35 01 00` instead of `35 02 01` / `35 02 00` for a preview run.

**Read battery**

```
TX 00 fd 02 0d 0a 82           RX ?? fd 02 BB 0d 0a 82
```

---

## 7. Open questions (need a BLE capture on the real device)

Not determinable from the app code:

1. ADDR byte of replies to `00` commands (the app strips and ignores it).
2. Step/position encoding: byte order, signedness, steps per mm / per degree, travel limits. The app treats the 4 bytes as opaque and only echoes them. No slider length or steps-per-mm constant exists in the app for the AXIS.
3. Physical meaning of jog direction `01` vs `02` on each axis, and the unit of the speed value (max 1080 of a nominal 1200).
4. Whether jog needs to be repeated while moving, and what the device does if the link drops mid-jog (no watchdog visible in the app).
5. Third byte of the create-point reply (`10 01 ??`) and of the change-speed reply (`01 ?? ??`); failure codes (`10 00`?).
6. How the firmware separates "delete point i" from "switch point (i, 1)" (identical bytes), and the exact meaning of the two switch-point arguments.
7. `35 01` vs `35 03` (and `31/33 01` vs `03`): which one means "arrived at start". Second/third bytes of the `14 0x` completion frame.
8. Whether "change point speed" (`P 01 01 VH VL`) rescales existing points on its own in single-device mode, and how the device derives the play time (ramps, slowest axis).
9. Battery byte: percent as binary or as decimal digits; range.
10. Speed level byte `LL` values (high/low) and whether it can be set over BLE (no setter in the AXIS class).
11. Interval unit for `30 06` (seconds assumed) and whether the `LE32*` quirk for shutter times < 65.536 s is what the firmware expects (it is what the app sends).
12. Effect of `00 ff` (close device).
13. Whether the device accepts write-with-response and whether notifications ever carry more than one frame or a frame split over two notifications (the reassembly code allows both).
14. Advertisement layout (manufacturer data = version + MAC is inferred from the parser only).
15. Behaviour of status codes not listed in 4.1, and whether `08 SS` carries more bytes.

Decompilation gaps: the version gate in `nm:780-818` (query firmware point-setting mode) is marked by JADX as incorrectly decompiled; it does not affect the commands above.

---

## Head (pan/tilt) and 3-axis linked mode

Same rules as above: static reading only, citations relative to `work/jadx/sources`. Extra short names: `r3` = `com/zeapon/sdk/device/r3.java` (two-axis head), `p7` = `com/zeapon/sdk/device/p7.java` (single-axis PONS), `devb` = `com/zeapon/sdk/device/b.java` (common base of both), `b/g`, `b/h` = their bridges, `CH` = `com/memphis/zeapon/Utils/ZPConnectHelper.java`, `MA` = `MainActivity.java`.

### 8.1 Which devices form the head

| Advertised name (prefix match) | devType | Hardware type | Class | Axes / code `n` | Status |
|---|---|---|---|---|---|
| `ZP-Pan-Test...` ("PanDoubleName") | 181 pan | `ZPHardwareDevicePanDouble` | `r3` | two axes, `n = "0304"` (03 = pan/H, 04 = tilt/V), fixed | OBSERVED `ZPDefine.java:16`, `:24`, `CLM:80-88`, `ZPHardwareDeviceType.java:45-46`, `r3:27-55` |
| `PONS Pan...` | 181 pan | `ZPHardwareDevicePan2` | `p7` | one axis, `n` = `03` or `04`, decided at link time | OBSERVED `CLM:90-96`, `ZPHardwareDeviceType.java:39-40`, `p7:27-42`, `p7:247-253` |
| ` PONS Pan ...`, ` PONS Pan -Test` (leading space) | 181 pan | `ZPHardwareDevicePan3` | `p7` | same | OBSERVED `ZPDefine.java:16`, `ZPHardwareDeviceType.java:42-43` |
| `ZP-Sync Module` | 183 | `ZPHardwareDeviceSync` | `wm` | no motion axis (8.5) | OBSERVED `CLM:99-106`, `wm:24-28` |

- Every pan-type device that does not start with `ZP-Pan-Test` becomes `p7`. OBSERVED `CLM:79-97`. No other head name exists in the built-in device list; the list can be replaced from the server at runtime (`ZPDefine.java:97-112`), so a retail two-axis head may advertise a name not present in this APK, but only a `ZP-Pan-Test` prefix selects `r3`. INFERRED: `ZP-Pan-Test` is the two-axis pan/tilt head of the AXIS Pro kit (the only class with a tilt axis of its own, and the only one for which the app strips the pan axis from the AXIS).
- `ZP-SingleAxis`, `ZP-AXIS`, `ZP-Synchronize` are `devCode` values in the device list, not advertised names. OBSERVED `ZPDefine.java:16`.

Transport of both head classes (differs from the slider):

| Item | Value | Status |
|---|---|---|
| Service | `0000f001-1212-efde-1523-785fef13d123` | OBSERVED `r3:28`, `p7:28` |
| Write and notify characteristic (one characteristic for both) | `0000ff02-1212-efde-1523-785fef13d123` | OBSERVED `r3:29-30`, `p7:29-30` |
| Sync module | service `00000001-0000-1000-8000-00805f9b34fb`, `f001` / `f002`, battery `180f`/`2a19` | OBSERVED `wm:24-28` |

Framing:

- **Two-axis head `r3`: identical to the AXIS.** `[ADDR][cmd] 0d 0a 82`, ADDR `00` = device (`b/g:28-31`), `01` = axis 1, `02` = axis 2 (`r3:37-54`, `ZPDeviceXManager.java:14-20`); replies split on `0d0a82`, first byte = ADDR (`b/g:22-25`, `:57-62`). Panorama commands use ADDR `01` (`b/g:34-37`), where the AXIS uses `02`. OBSERVED.
- **Single-axis PONS `p7`: different.** No ADDR, no terminator. Every frame is zero-padded to exactly 12 bytes; replies are cut into 12-byte blocks and trimmed by opcode. OBSERVED `b/h:18-26`, `:49-104`. Opcodes are the same as on the AXIS (`02` jog, `1i i0` create, `03` read, `30xx`/`35xx` linkage). OBSERVED `p7:399-560`.
- Head battery is `fe 02` (slider: `fd 02`). OBSERVED `r3:284-292`, `Hdr:11`.

### 8.2 Linking model: two BLE connections, no relay

- OBSERVED: each device has its own GATT connection and its own device object; all multi-device operations loop over the list of connected devices and write to each one's own characteristic. `CLM:68-169`, `com/zeapon/sdk/e.java:7-9`, e.g. `CM:165-207`, `CM:1837-1850`, `CM:4172-4183`.
- OBSERVED: nothing is forwarded through one device to the other. Jog for an axis goes only to the device owning it (`CM:4168-4185` selects by MAC).
- OBSERVED: the devices are told about each other in three ways: (1) type announcements `8006` / `8002` / `8001`, (2) the suffix `o` on every linkage command = axis codes of the *other* devices, (3) "mapping" frames `30 01` / `30 02` that copy the other devices' keyframes to each device (8.3).
- INFERRED: this lets each device compute the common run time on its own. A device-to-device radio link is neither proven nor excluded by the app code.

Axis codes: `01` = slide, `03` = pan (H), `04` = tilt (V). OBSERVED `nm:36`, `r3:31`, `p7:247-253`, `e4.java:34-41`. `o` of a device = sorted concatenation of all devices' `n` with its own `n` removed. OBSERVED `CM:3672-3685`, `CM:734-750`.

Supported 3-axis combinations with the AXIS (the app rejects AXIS + more than one pan-type device, `MA:840-857`):

| Combination | AXIS (`nm`) | Head | `o` slider / `o` head | Status |
|---|---|---|---|---|
| **A: AXIS + two-axis head (`r3`)** | reduced to slide only: `n = "01"`, axis 2 removed | pan = axis 1, tilt = axis 2 | `0304` / `01` | OBSERVED `CM:1696-1701`, `nm:106-109`, `CH:370-394` |
| **B: AXIS + one PONS (`p7`)** | keeps slide + pan, `n = "0103"` | forced to tilt: `n = "04"` | `04` / `0103` | OBSERVED `MA:858-864`, `CM:1589-1598`, `p7:247-253`, `CH:373-389` |

Handshake, in the order the app performs it after both devices are connected and "done" is pressed (all OBSERVED; TX shown for combination A, head frames use the `r3` framing):

| # | Step | To | TX | Reply | Citation |
|---|---|---|---|---|---|
| 1 | read status | both | `00 08 00` | `08 SS`, must agree | `MA:598`, `MA:633-703` |
| 2 | version check (no traffic; a `PONS Pan` of type Pan2 next to an AXIS is sent to the update screen) | - | - | - | `MA:590`, `CM:656-665` |
| 3 | get pan direction | head | `00 40 04 02` | `40 04 02 01 02` = H+V (two-axis) ; PONS: `40 04 02 01` = H, `40 04 02 02` = V | `MA:770-776`, `r3:262-270`, `p1.java:28-31`, `e4.java:34-41` |
| 4 | combination check (local): combination B forces the PONS to V | - | - | - | `MA:838-869` |
| 5 | start confirm-point mode, two-axis head only | head | `00 fe 0a 01` | `fe 0a 01 01` required | `MA:1008-1034`, `r3:583-591` |
| 6 | `checkSelectDone` (local): combination A strips pan from the AXIS; then `o` is computed | - | - | - | `MA:1062`, `CM:1694-1737` |
| 7 | speed level, battery | both | `00 fe 07`; slider `00 fd 02`, head `00 fe 02` | | `VMF:1356-1368` |
| 8 | announce slider type to head | head | `00 80 06` (AXIS) | prefix `80 0` | `VMF:1540-1553`, `CM:3195-3243`, `devb:11-37` |
| 9 | announce head type to slider | slider | `00 80 02` (two-axis head) or `00 80 01` (PONS) | same bytes echoed | `VMF:1557-1576`, `CM:3135-3193`, `nm:511-532` |
| 10 | firmware version, fw point-setting mode (`00 fe 08 00 o`, two-axis head or EVO only), status again | both | | | `VMF:1332-1351`, `VMF:1414-1416` |

- Step 9 is skipped (reported as success, nothing sent) when the stored AXIS firmware version is below 1.4.5 or unknown. OBSERVED `nm:513-519`, `c/a:25-70`.
- Steps 8/9 run even if the previous one failed. OBSERVED `VMF:1549-1551`.
- Other slider types announce `80 03 00` / `80 03 01` / `80 04 00` / `80 04 01` / `80 05 00`. OBSERVED `devb:14-29`.

### 8.3 Per-axis addressing in linked mode

`S` = slider connection (service `00000001-...`, `f001`/`f004`), `H` = head connection (service `0000f001-...`, `ff02`). Frames without terminator; append `0d 0a 82` (not for PONS `p7`: no ADDR, pad to 12 bytes).

| Operation | Combination A (two-axis head) | Combination B (PONS as tilt) | Citation |
|---|---|---|---|
| Jog slide | `S: 01 02 DD 00 SH SL` | same | `VMF:2010-2041`, `nm:696-715` |
| Jog pan | `H: 01 02 DD 00 SH SL` | `S: 02 02 DD 00 SH SL` | `VMF:2044-2075`, `CH:386-394`, `r3:467-486` |
| Jog tilt | `H: 02 02 DD 00 SH SL` | `H: 02 DD 00 SH SL` (no ADDR) | `VMF:2078-2109`, `p7:518-529` |
| Stop axis | jog frame with speed `00 00`; reply slide `01 03 S1..S4`, head `P 02 S1..S4` (key `02_P`) | PONS reply `02 S1..S4` | `nm:718-727`, `r3:489-501`, `b/f:421-423`, `p7:533-541` |
| Create point `i` | `S: 01 1i i0 VV step PP`, `H: 01 1i i0 VV step PP`, `H: 02 1i i0 VV step PP`; all must answer `10 01`; then mapping (below) | `S: 01 ..`, `S: 02 ..`, `H: 1i i0 ..` | `CM:1830-1911`, `r3:370-399` |
| Read point `i` | `S: 01 03 NN`, `H: 01 03 NN`, `H: 02 03 NN` | `S: 01/02 03 NN`, `H: 03 NN` | `CM:3067-3125`, `r3:341-367` |
| Delete / clean / switch point | `00 00 0i 01`, `00 00 00 00`, `00 00 AA BB` to **both** devices | same (PONS without the leading `00`) | `CM:1975-2015`, `CM:4284-4315`, `r3:424-464` |
| Point speed | `P 01 01 VH VL` per axis on its device, then mapping | same | `CM:1601-1690`, `r3:504-522` |
| Play time | `00 30 07 o` to both | same | `CM:2486-2494`, `r3:329-337` |
| Back to start, start/stop/loop preview and video | `00 35 04 00 o`, `00 35 01 01/05/00 o`, `00 35 02 01/05/00 o` to **both**, each with its own `o` | same opcodes | `r3:594-685`, `nm:833-925`, `p7:599-749` |
| Timelapse / stop-motion / camera settings and start | the `30xx` / `31xx` / `33xx` / `34xx` frames of 4.5 to **both**, each with its own `o` | same | `r3:151-226`, `r3:689-1138` |

- Jog speed on the head: `1200 * pct / 100`, big-endian, without the 0.9 factor of the slider (max `04 b0`). OBSERVED `r3:469-474`, `p7:520`.
- The `55xx` "2PanAxis" variants (`55 04 00`, `55 01 01/05/00`, `55 02 01/05/00`) are used only when exactly two pan-type devices and nothing else are connected (two PONS as pan + tilt, no slider). Never with a slider, never by `r3`. OBSERVED `CLM:284-296`, `p7:587-597`, `p7:614-628`, `p7:650-652`, `p7:673-683`, `p7:700-714`, `p7:736-738`.
- `o` with a head present is the peers' axis codes (table in 8.2), e.g. start video in combination A: `S: 00 35 02 01 03 04`, `H: 00 35 02 01 01`. `03` alone is only the lone-device constant. OBSERVED `CM:1702-1717`, `CM:3672-3685`.

Mapping frames (sent after every create-point and point-speed change, only with more than one device; no reply awaited):

```
00 30 01 [c i] [i 0] VH VL S1 S2 S3 S4      create point i for peer axis c   (c = 1 slide, 3 pan, 4 tilt)
00 30 02 [c 0] VH VL                        point speed for peer axis c (index digit is always 0)
```

Each device receives one frame per code digit in its own `o`: in combination A the slider gets the `3` and `4` frames, the head gets the `1` frame. `VH VL` = `1200 * pct / 100`, step = that axis' stored position. OBSERVED `ZPDeviceXManager.java:51-79`, `:91-119`, `CM:1870-1911`, `CM:1643-1686`, `nm:631-650`, `r3:402-421`, `r3:525-545`.

Example, combination A, point A (index 0) at 100 %: `S: 00 30 01 30 00 04 b0 P1 P2 P3 P4`, `S: 00 30 01 40 00 04 b0 T1 T2 T3 T4`, `H: 00 30 01 10 00 04 b0 S1 S2 S3 S4`.

### 8.4 Synchronisation of a multi-axis run

- OBSERVED: the phone is the only coordinator. Sequence (`CM:163-207` preview, `CM:395-438` video): send back-to-start to every device; when **all** have answered `35 01`/`35 03`, send start to every device in connection order; when all have reported `14 0x` and loop is off, send stop to every device.
- OBSERVED: there is no timestamp, countdown or sync command, and no master/slave flag. Start is one write per device through per-device queues (2.3), so the start offset is BLE latency.
- INFERRED: a common duration comes from the mapping frames and `o` (each device knows all axes' keyframes); whether the devices also align start among themselves is unknown.
- `ZP-Sync Module` is not a motion synchroniser: it is kept out of the motion device list and only receives one-byte camera trigger commands (`01` video, `04` timelapse / stop-motion). OBSERVED `CLM:99-106`, `wm:36-64`, `CM:1544-1583`.

### 8.5 App UI for the combined mode

- One video screen (`VideoModeFragment`) with a 1-D rocker `rv_speed` (slide) and a 2-D rocker `rv_direction`: left/right = pan (`panXMoveWithRate`), up/down = tilt (`panYMoveWithRate`), plus lock checkboxes `cb_pan` / `cb_tilt` (`rl_pan`, `rl_tilt`), shown when a tilt axis exists. Three axes in total. OBSERVED `VMF:353-378`, `VMF:498-514`, `VMF:1931-1968`, `VMF:2010-2109`.
- Joystick dead zone 0.1; direction `1` for positive, `2` for negative, same as the slider. OBSERVED `VMF:2047-2050`, `VMF:2081-2084`.
- No per-axis angle or travel limits exist in the app; positions stay opaque 4-byte steps. OBSERVED (grep of `VideoModeFragment.java`).

### 8.6 Open questions (need a capture on the real slider + head)

1. Advertised name of the head and therefore which class applies (`ZP-Pan-Test...` -> `r3`, combination A; `PONS Pan` -> `p7`, combination B). Check the scan first.
2. Whether the head really exposes service `0000f001-1212-...` with a single read/notify/write characteristic `ff02`.
3. Whether the devices talk to each other (radio or cable) or only run from the mapping data; measured start skew between slider and head.
4. Replies to `80 06` / `80 02` and what the announcements change in the firmware; whether a run works without them and without the `fe 0a 01` step.
5. Whether the AXIS still accepts ADDR `02` commands once `80 02` was sent (the app stops using them).
6. Step units and limits of pan and tilt; physical direction of `01`/`02` on each head axis.
7. ADDR byte in replies of the head to `00` commands, and whether mapping frames are acknowledged.
