# Gap report

Every place where the app runs on an assumption instead of a measurement. Each is marked `// GAP(<id>)` in code.
First hardware session: 2026-12-14, AXIS slider firmware 1.4.4 with one PONS (firmware 1.6.3, mounted as tilt), probe logs in `probe/logs/`. Results are in the next section; gaps not listed there are still **open**.

## Measured on hardware (2026-12-14)

| Id | Result | State |
|---|---|---|
| `names` | Advertised as `ZP-AXIS Slider` and ` PONS Pan` (leading space). Services and characteristics as assumed. Extra, unused: the PONS has a second write characteristic `ff04`; the slider exposes `fef5` (firmware update, never touched). | closed |
| `reply-addr` | Replies to `00` commands carry address `00`. | closed |
| `battery` | Slider `0x39`, PONS `0x42`. Not yet compared with the devices' displays, so plain number (57 %, 66 %) versus decimal digits (39 %, 42 %) is undecided. | open |
| `step-order`, `units`, `limits` | **Positions are signed big-endian steps counted from stored point 1.** While no point is stored (or point 1 has step 0, as after the slider lost its reference) every position field is the constant `00 00 00 0f`; standing on point 1 reads the same value. Measured with the app's calibration by reference positions: slide about 130,000 steps per mm over 1000 mm of rail, pan about 144,000 and tilt about 182,000 steps per degree (one rig, from 90 degree turns judged by eye). `Rig.setZero` stores point 1; calibration is saved per user, not in the code. | closed for this rig |
| `jog-keepalive` | Not needed. One jog frame kept the slide moving for the full 2 s until the stop. | closed |
| `position-feedback` | Reported when an axis stops (stop reply plus one `1f 10` per axis), never while it moves. The app estimates in between and watches the travel limits on that estimate. Driving the slide against its end stop makes the slider count steps that are not travel (about 21 mm in one overrun). | closed |
| `direction` | Seen from behind the camera: slide direction 1 = right, steps rise; pan direction 1 = left, steps rise; tilt direction 1 = up, steps fall. | closed |
| `speed-unit` | Steps per second per speed unit: slide about 4050, pan about 2000, tilt about 4080, consistent between 15 % and 30 %. Whether it stays linear up to 100 % is not measured. 5 % for 0.5 s on the slide produced no movement anyone noticed. | mostly closed |
| jog frames | Slide `S: 01 02 DD 00 SH SL`, pan `S: 02 02 DD 00 SH SL`, tilt `H: 02 DD 00 SH SL` all move their axis as documented (combination B). | confirmed |
| PONS speed level | `fe 07` gets no reply from the PONS. | new finding |
| connect burst | Right after notifications are enabled the slider repeats its last notification about ten times with address `00`. Harmless, but a reply matcher must not take it for the answer to the first command. | new finding |

| `absolute-step` | Points with step values the device reported itself are stored and read back correctly. Storing a computed step and sending the axis there is not tried. | open |
| `link-handshake` | The PONS echoes `80 06`. The slider does not answer `80 01` (firmware 1.4.4, below the 1.4.5 the vendor app requires for that step), so the app shows the two as not linked; jogging works regardless. | partly |
| `back-to-start`, `play-time` | One firmware run between two stored points: both devices answered back-to-start at once (`35 01` slider, `35 03` PONS), reported a play time of 1.54 s, and sent `14 00` 1.61 s after start. Where the rig physically ended was not observed. | open |

Not exercised yet: start skew between slider and head (`start-skew`), speed stream at different rates (`jog-rate`), link loss.

## Open assumptions

To close one: change the marked place, replace the simulated value with the measured one, and add a test with the bytes recorded by the probe.

| Id | Unknown | Assumed for now | Settled by | Where |
|---|---|---|---|---|
| `names` | advertised names and services of slider and PONS | values from the app code | probe step 1, 2 | `Sources/MocoKit/Protocol/Frames.swift:15`<br>`Sources/MocoKit/Transport/BLELink.swift:7` |
| `reply-addr` | address byte on replies to device commands | `00` | probe step 3 | `Sources/MocoKit/Sim/SimLink.swift:94` |
| `battery` | battery byte encoding | plain percent | probe step 3 | `Sources/MocoKit/Devices/ZeaponDevice.swift:207`<br>`Sources/MocoKit/Sim/SimLink.swift:161` |
| `step-order` | byte order and sign of positions | big-endian unsigned | probe step 5, 6 | `Sources/MocoKit/Rig/Rig.swift:45`<br>`Sources/MocoKit/Sim/SimLink.swift:42` |
| `units` | steps per mm (slide), per degree (pan, tilt) | 1000 / mm, 100 / degree | probe step 7 | `Sources/MocoKit/Rig/Rig.swift:18`<br>`Sources/MocoKit/Sim/SimLink.swift:69` |
| `limits` | travel limits per axis | 0 to 1200 mm, ±180°, ±45° | probe step 6, 7 | `Sources/MocoKit/Rig/Rig.swift:22`<br>`Sources/MocoKit/Sim/SimLink.swift:69` |
| `direction` | physical meaning of direction 1 and 2 | 1 = positive | probe step 6 | `Sources/MocoKit/Rig/Rig.swift:24`<br>`Sources/MocoKit/Sim/SimLink.swift:140` |
| `speed-unit` | speed value to mm/s and degrees/s | linear | probe step 7, 9 | `Sources/MocoKit/Rig/Rig.swift:26`<br>`Sources/MocoKit/Sim/SimLink.swift:69` |
| `jog-keepalive` | whether jog must be repeated to keep moving | not needed | probe step 6 | `Sources/MocoKit/Rig/Rig.swift:170` |
| `jog-rate` | how often jog speed can be updated, and how smoothly | 20 Hz | probe step 9 | `Sources/MocoKit/Playback/Player.swift:8`<br>`Sources/MocoKit/Playback/Player.swift:33` |
| `position-feedback` | whether position is reported while moving | only on stop; estimated between | probe step 4, 9 | `Sources/MocoKit/Playback/Player.swift:8`<br>`Sources/MocoKit/Rig/Rig.swift:141` |
| `absolute-step` | whether a stored point accepts a position the device did not report itself | accepted | probe step 10 | `Sources/MocoKit/Rig/Rig.swift:245` |
| `link-loss` | what an axis does when the link drops mid-move | keeps moving | probe, with care | `Sources/MocoKit/Transport/BLELink.swift:14` |
| `link-handshake` | replies to the slider and PONS announcements, and whether a run needs them | echoed, needed | probe step 8 | `Sources/MocoKit/Rig/Rig.swift:121`<br>`Sources/MocoKit/Sim/SimLink.swift:165` |
| `start-skew` | time between slider and PONS starting a run | 100 ms | probe step 8 | `Sources/MocoKit/Rig/Rig.swift:301` |
| `back-to-start` | which of `35 01` / `35 03` means arrived | `35 01` | probe step 8 | `Sources/MocoKit/Rig/Rig.swift:290`<br>`Sources/MocoKit/Sim/SimLink.swift:55`<br>`Sources/MocoKit/Sim/SimLink.swift:171` |
| `play-time` | how run duration follows from point speed | fixed | probe step 8 | `Sources/MocoKit/Rig/Rig.swift:274`<br>`Sources/MocoKit/Sim/SimLink.swift:196` |
| `cam-transport` | working transport per camera (Wi-Fi, USB, Bluetooth remote) | simulated camera until one is connected. Wi-Fi through the SSH tunnel works on a real A7C II (2026-12-14: handshake, property list and live view in the log); the direct route and the Bluetooth remote have not met a camera | first camera test, [CAMERA.md](CAMERA.md) | `Sources/MocoApp/AppModel.swift:80`<br>`Sources/MocoApp/SonyController.swift:7`<br>`Sources/MocoKit/Devices/SonyPTPCamera.swift:6`<br>`Sources/MocoKit/Transport/SSHTunnel.swift:6`<br>`Sources/MocoKit/Devices/SonyRemote.swift:4`<br>`Sources/MocoKit/Devices/SonyBLERemote.swift:6` |
| `cam-properties` | which settings each body accepts, with ranges; Sony's codes and value packing | demo camera: full set. Sony over Wi-Fi: the values the camera lists itself, codes and packing unconfirmed | first camera test | `Sources/MocoKit/Devices/Camera.swift:39`<br>`Sources/MocoKit/Devices/Camera.swift:126`<br>`Sources/MocoKit/Devices/SonyProperties.swift:5` |
| `cam-focus` | absolute focus set, absolute read, or steps only | demo camera: absolute. Sony over Wi-Fi: steps plus a position readout 0...100 (seen on the A7C II); on the A7C II in movie mode the step control D2D1 is accepted but moves nothing (event C222 result 2); buttons D2D7/D2D8 and property E042 are tried next, untested on a camera | first camera test | `Sources/MocoKit/Devices/Camera.swift:93`<br>`Sources/MocoKit/Devices/Camera.swift:112`<br>`Sources/MocoKit/Devices/SonyPTPCamera.swift:26`<br>`Sources/MocoKit/Devices/SonyPTPCamera.swift:488` |
| `cam-liveview` | live view format, size and rate | test scene, a USB video source, or JPEG pictures fetched one by one over Wi-Fi (works on the A7C II, about 47 kB a picture; rate not measured) | first camera test | `Sources/MocoApp/Peaking/FeedRenderer.swift:8`<br>`Sources/MocoApp/Peaking/CameraFeed.swift:8` |
| `cam-latency` | trigger and capture-done latency; which event means capture done | demo camera: 150 ms. Sony over Wi-Fi: event 0xC206, waited for up to exposure + 3 s, then carries on | first camera test | `Sources/MocoKit/Devices/Camera.swift:113`<br>`Sources/MocoKit/Devices/SonyPTPCamera.swift:54`<br>`Sources/MocoKit/Devices/SonyPTPCamera.swift:458` |

Regenerate the Where column with `grep -rn "GAP(" Sources`.
