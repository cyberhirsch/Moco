# Sony camera control

How Moco talks to a Sony camera, what is built, and how to run the first test on a real body.

**State (2026-12-14): the Wi-Fi route works against a real A7C II** through the SSH tunnel (Access Authen. on, camera and Mac on a phone hotspot). Seen in the session log of that test:

- SSH login, PTP/IP init, OpenSession and the three handshake steps all answered OK; the camera calls itself "ILCE-7CM2" and speaks protocol version 300 (333 properties, 48 controls).
- The all-properties list read cleanly: 333 of 333 entries, two choice lists per entry.
- Shutter, aperture, ISO, white balance mode and colour temperature arrived with plausible values and choice lists.
- Live view: object info 82 bytes, then pictures of about 47 kB; the header gives offset and size as implemented.
- Focus: mode `500A` = 1 in manual focus; position `D24C` is a readout 0...100 (valid, read only); the "steps enabled" flag `D235` is 0 and marked not valid even in manual focus; the step control `D2D1` is in the camera's control list.

The owner's report for that session: "the rest works nicely" apart from focus. Setting values, taking a picture and recording do not appear in a kept log yet, so they are reported as working but not logged. The Bluetooth remote has not connected to a camera yet.

**Focus steps, second test (19:03):** in movie mode M with manual focus, the step control `D2D1` was sent five times (+3 three times, -3 twice). Each time the camera answered OK (0x2001), then sent event `0xC222` with parameters `9207D2D1`, 2, 0, and the focus position stayed at 94. So the camera accepts the command and does not move the lens; result 2 in that event presumably means "not carried out". The camera also lists two focus buttons (`D2D7`, `D2D8`) and reports the properties `E042` and `E043`, which other software names "focus position to set" and "focus position (absolute)". Moco now tries those in turn: after two steps that leave both focus readouts unchanged it switches from the step control to the buttons, then to the position property, and says so in the log. None of the three has moved the lens on a camera yet.

Every camera log line is written to `~/Library/Logs/Moco/session-<start time>.log`, so a test leaves a record without copying anything.

## Two routes

| | Wi-Fi (PTP/IP) | Bluetooth remote |
|---|---|---|
| Shutter, aperture, ISO | read and set | no |
| White balance in Kelvin | read and set (switches the mode to colour temperature) | no |
| Take a picture | yes | yes |
| Start and stop recording | yes | yes (one button, toggles) |
| Live picture | yes, as a picture source in the feed | no |
| Focus | steps nearer and farther; a position 0...100 is read back, and once a step has been seen to move it, Moco steps to a wanted position (keyframes) | nearer and farther while held |
| Zoom, AF-ON | no | yes |
| Camera states | all properties, twice a second | focus locked, shutter, recording |

Both can be open at once. Then the settings go over Wi-Fi, and a switch decides whether pictures and recording go through Wi-Fi or Bluetooth.

Focus over Wi-Fi: the camera takes steps and reports a position. After the first step by hand that visibly changes the position, Moco knows which way the lens runs and the Focus slider and track become usable: a wanted position is reached by stepping towards it (large steps far away, single steps close by) until the readout is within one unit. Until then, and outside manual focus, the Focus track is disabled with the reason. Setting a focus position returns at once and the lens follows; a timelapse frame does not wait for it beyond the settle time.

## Where the code is

| File | What |
|---|---|
| `Sources/MocoKit/Transport/PTPIP.swift` | PTP/IP packets and a client: command and event connection, one operation at a time |
| `Sources/MocoKit/Transport/SSHTunnel.swift` | starts the system `ssh` for cameras with Access Authen. on (macOS only) |
| `Sources/MocoKit/Devices/SonyProperties.swift` | Sony operation, property and control codes; the all-properties list; value packing; live view object |
| `Sources/MocoKit/Devices/SonyPTPCamera.swift` | the `Camera` backend over Wi-Fi |
| `Sources/MocoKit/Devices/SonyRemote.swift` | Bluetooth remote bytes, and `RemoteTriggerCamera` (trigger and record through a remote) |
| `Sources/MocoKit/Devices/SonyBLERemote.swift` | the Bluetooth remote over CoreBluetooth |
| `Sources/MocoApp/SonyController.swift`, `Views/SonyCameraSection.swift` | connections, the "Sony camera" row and its panel, the log |
| `Tests/MocoKitTests/SonyTests.swift`, `FakeSonyCamera.swift` | byte fixtures, and a fake camera on localhost |

## Wi-Fi protocol as implemented

The camera listens for PTP/IP on TCP port 15740.

- **Access Authen. on** (the camera's default): the port is only reachable through an SSH tunnel to the camera. Moco runs `/usr/bin/ssh -N -L <free local port>:localhost:15740 <user>@<camera>` with keyboard-interactive login. The password goes to ssh through a helper script that reads it from an environment variable; it is not on the command line, not saved and not logged. The camera's SSH key is stored on first use in `~/Library/Application Support/Moco/known_hosts`; a different key later is refused. If ssh and the camera share no algorithm, Moco retries with the algorithm the camera offers.
- **Access Authen. off**: Moco connects to port 15740 directly. Sony says the computer must be paired with the camera for this. What pairing is on the wire is not known, so this route may be refused (PTP/IP "init fail", reason 1).

Then, on the command connection:

1. PTP/IP init command (16-byte client id, name "Moco"), init event on the second connection.
2. `OpenSession` (0x1002), session 1.
3. Sony handshake: `0x9201` with parameters 1, 0, 0; then 2, 0, 0; `0x9202` with the protocol version 300 and 1 (repeated while the camera says busy, falling back to version 200); `0x9201` with 3, 0, 0.
4. Twice a second `0x9209` (all properties; parameters 0, 1 from version 300). Each entry is: code, type, settable, enabled, default value, current value, form (none, range, or list). Version 300 sends two lists per entry (values that can be set, values that can show up), version 200 one.
5. Set a value: `0x9205`, parameter = property code, data = the value in the property's type. Moco sends one of the values the camera listed for that property.
6. Press a control: `0x9207`, parameter = control code, data = 2 for down, 1 for up.
7. Live view: `GetObject` (0x1009) on handle 0xFFFFC002; the object starts with the JPEG's offset and size.

| Thing | Code | Packing |
|---|---|---|
| Shutter | 0xD20D | 32 bit: numerator << 16 \| denominator; 1/50 = 0x00010032, 2.5 s = 0x0019000A |
| ISO | 0xD21E | 32 bit: value in the low 24 bits, 0xFFFFFF = auto |
| Aperture | 0x5007 | 16 bit: f-number × 100 |
| White balance mode | 0x5005 | 16 bit: 0x8012 = colour temperature |
| Colour temperature | 0xD20F | 16 bit: Kelvin |
| Recording state | 0xD21D | 1 = recording |
| Half press, release | 0xD2C1, 0xD2C2 | button |
| Movie button | 0xD2C8 | button |
| Focus step | 0xD2D1 | signed 16 bit, -7 (near) ... 7 (far) |
| Focus position | 0xD24C | 8 bit readout, 0 ... 100 |
| Focus buttons near, far | 0xD2D7, 0xD2D8 | button; tried when the step control moves nothing |
| Focus position to set, absolute readout | 0xE042, 0xE043 | tried last; units unknown |
| Verdict on a control | event 0xC222 | operation << 16 \| control, result (2 seen with a step that moved nothing) |
| Capture done | event 0xC206 | |

A picture is: half press down, release down, release up, half press up, then wait for event 0xC206 (for the exposure time plus 3 s; if none comes, Moco logs it and carries on). Recording is: movie button down, up, then wait for the recording state to change.

## Bluetooth remote as implemented

Service `8000FF00-FF00-FFFF-FFFF-FFFFFFFFFFFF`, commands written to characteristic `FF01`, states notified on `FF02`.

- Button: `01 <code>`, lowest bit of the code = pressed. Half press 06/07, full press 08/09, record 0E/0F, AF-ON 14/15, C1 20/21.
- Rocker: `02 <code> <speed>`. Zoom in 44/45, zoom out 46/47, focus near 6A/6B, focus far 6C/6D; speed up to 7F, 00 on release.
- State: `02 3F xx` focus, `02 A0 xx` shutter, `02 D5 xx` recording; bit 0x20 of `xx` means on.
- The camera advertises manufacturer data starting `2D 01 03 00`; after tag `22` a flag byte: 0x40 = pairing open, 0x02 = remote on.

Pairing is done by macOS when Moco subscribes to the state.

## What is unconfirmed

Everything on hardware. In order of how likely it is to need a change:

1. The direct route without SSH. (The SSH login worked on the A7C II on 2026-12-14.)
2. The capture-done event and its timing (GAP `cam-latency`).
3. Whether the movie button toggles on a press as assumed, or starts on "down" and stops on "up".
4. How focus is moved at all on this body (see the second test above), then how far one step moves the position and whether stepping to a position is repeatable enough for keyframes. Worth trying by hand: the same arrows in a still photo mode instead of movie mode.
5. Live view object header on this body.
6. Pairing the Bluetooth remote with a Mac.
7. Which values each mode allows (the camera says so itself; Moco disables a setting the camera marks read-only).

## First hardware test: Wi-Fi

About 15 minutes. You need the camera, a lens, a card, and a network both the Mac and the camera can join.

**Network.** The Mac and the camera join the same access point. Two things can stop that on a university or company network: the camera cannot join a Wi-Fi that asks for a personal login (user name and password), and some networks block traffic between devices. Check the second after step 2 with `ping <camera address>` in Terminal; if there is no answer, use a phone's personal hotspot for both instead. Menu names below are from Sony's help guide for this generation and may differ slightly on the body; please note where they do.

On the camera:

1. MENU > Network > Wi-Fi > Wi-Fi Connect: On. Access Point Set.: choose the access point the Mac is on, enter its password.
2. MENU > Network > Wi-Fi > Display Wi-Fi Info: write down the IP address.
3. MENU > Network > Cnct./Remote Sht. > Remote Shoot Function > Remote Shooting: On. (Older menus call it PC Remote Function > PC Remote. If it asks for a connection method, choose Wi-Fi access point, not USB.)
4. In the same place, Still Img. Save Dest.: Camera Only. Otherwise the camera waits for the computer to collect each picture.
5. MENU > Network > Network Option > Access Authen. Settings > Access Authen.: On. Then Access Authen. Info: it shows a user name and a password. Leave that screen open or note both.
6. Mode dial on M, lens on a subject, USB cable unplugged.

On the Mac, in Terminal.app (not from an agent; macOS blocks that):

```
cd ~/Developer/Moco/.claude/worktrees/sony-camera-control-395c2d
swift run Moco
```

If macOS asks whether Terminal may find devices on the local network, allow it.

In Moco:

1. Left panel, row "Sony camera", button **Set up…**.
2. Under Wi-Fi: camera address = the IP address from step 2; user name and password from the camera's Access Authen. Info screen. Press **Connect**. The first connection can take up to 20 s.
3. Expected: green "ILCE-7CM2", and the Camera panel on the right shows the camera's real shutter, aperture and ISO.
4. In the Camera panel, step shutter, aperture and ISO with the arrows. Watch the camera's display follow.
5. Drag white balance. Expected: the camera switches to colour temperature and follows.
6. In the Set up panel under "Try it": **Take picture**. Then switch the mode dial to movie and press **Start or stop recording** twice (start, stop).
7. Under the picture in the middle, choose "ILCE-7CM2 over Wi-Fi" in the Picture menu. Expected: the camera's live picture.
8. Set the lens or body to manual focus, then press and hold each of the six Focus arrows for a second or two.
9. Press **Copy log** in the Set up panel.

Paste back:

- the copied log (it contains no password; please glance over it before pasting),
- for each of steps 3 to 8: worked, did nothing, or the message Moco showed,
- any menu name that was different on the camera.

If step 2 fails, also try once with Access Authen. Off in the camera and both user name and password empty in Moco, and paste that log too.

## First hardware test: Bluetooth remote

About 5 minutes. Can be done with or without Wi-Fi connected.

On the camera:

1. MENU > Network > Bluetooth > Bluetooth Function: On.
2. MENU > Network > Bluetooth > Bluetooth Rmt Ctrl: On.
3. MENU > Network > Bluetooth > Pairing. Leave the pairing screen open.

In Moco (started from Terminal.app as above):

1. **Set up…** > Bluetooth remote > **Connect**. If macOS asks whether Terminal may use Bluetooth, allow it.
2. macOS should show a pairing request, and the camera a confirmation. Accept both. Expected: green "Connected".
3. Press Half press, Shutter, Record (twice), AF-ON, Focus near, Focus far, Zoom in, Zoom out. Focus needs manual focus; zoom needs a power zoom lens or Clear Image Zoom.
4. Watch the state line under the buttons while half-pressing the camera's own shutter button and while recording.
5. **Copy log**, and paste it back with what each button did.

If the connection fails, the log line starting `camera remote found` shows what the camera advertised; that line is the most useful one.
