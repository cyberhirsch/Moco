# Gap report

Every place where the app runs on an assumption instead of a measurement. Each is marked `// GAP(<id>)` in code.
All gaps are **open**: nothing has been tested on hardware yet.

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
| `cam-transport` | working transport per camera (Wi-Fi, USB, Bluetooth remote) | simulated camera until one is connected; Wi-Fi (PTP/IP, SSH tunnel) and Bluetooth remote are built from public descriptions and tested against a fake camera only | first camera test, [CAMERA.md](CAMERA.md) | `Sources/MocoApp/AppModel.swift:80`<br>`Sources/MocoApp/SonyController.swift:7`<br>`Sources/MocoKit/Devices/SonyPTPCamera.swift:6`<br>`Sources/MocoKit/Transport/SSHTunnel.swift:6`<br>`Sources/MocoKit/Devices/SonyRemote.swift:4`<br>`Sources/MocoKit/Devices/SonyBLERemote.swift:6` |
| `cam-properties` | which settings each body accepts, with ranges; Sony's codes and value packing | demo camera: full set. Sony over Wi-Fi: the values the camera lists itself, codes and packing unconfirmed | first camera test | `Sources/MocoKit/Devices/Camera.swift:39`<br>`Sources/MocoKit/Devices/Camera.swift:126`<br>`Sources/MocoKit/Devices/SonyProperties.swift:5` |
| `cam-focus` | absolute focus set, absolute read, or steps only | demo camera: absolute. Sony over Wi-Fi: steps only, not keyframed, step control unconfirmed | first camera test | `Sources/MocoKit/Devices/Camera.swift:93`<br>`Sources/MocoKit/Devices/Camera.swift:112`<br>`Sources/MocoKit/Devices/SonyPTPCamera.swift:25`<br>`Sources/MocoKit/Devices/SonyPTPCamera.swift:424` |
| `cam-liveview` | live view format, size and rate | test scene, a USB video source, or JPEG pictures fetched one by one over Wi-Fi (object layout unconfirmed) | first camera test | `Sources/MocoApp/Peaking/FeedRenderer.swift:8`<br>`Sources/MocoApp/Peaking/CameraFeed.swift:8` |
| `cam-latency` | trigger and capture-done latency; which event means capture done | demo camera: 150 ms. Sony over Wi-Fi: event 0xC206, waited for up to exposure + 3 s, then carries on | first camera test | `Sources/MocoKit/Devices/Camera.swift:113`<br>`Sources/MocoKit/Devices/SonyPTPCamera.swift:37`<br>`Sources/MocoKit/Devices/SonyPTPCamera.swift:394` |

Regenerate the Where column with `grep -rn "GAP(" Sources`.
