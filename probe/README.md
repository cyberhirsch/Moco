# Zeapon AXIS + PONS hardware probe

Small Python scripts that test the protocol read from the Zeapon app against the real slider and head.
Everything they send comes from [PROTOCOL.md](../docs/PROTOCOL.md), which is confirmed on hardware only in part; [GAPS.md](../docs/GAPS.md) lists what was measured.

Status: used on an AXIS slider (firmware 1.4.4) with one PONS (firmware 1.6.3) for scan, services, info, positions, jog, stored points and one run. The speed stream, computed positions and the slider-alone steps have not been run on hardware.

## Setup on the Mac (once)

```
cd probe
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
python -m unittest discover -s tests      # 12 tests, no Bluetooth needed
```

The first Bluetooth command makes macOS ask whether the terminal app may use Bluetooth. Allow it
(System Settings > Privacy & Security > Bluetooth), then run the command again.

Quit the Zeapon Lab app on every phone nearby first: a device connected to the app is invisible to the probe.

## Safety

- Keep the slider path clear, the camera off or well secured, and a hand near the power switch.
- Jog speed is capped at 30 % unless you pass `--max-pct`. Defaults are 5 % for 0.5 s.
- Ctrl-C sends a stop to every axis the tool set moving. If Bluetooth drops mid-move the tool cannot stop
  the axis, and whether the device stops by itself is one of the open questions: use the power switch.
- Firmware-update commands cannot be sent with this tool, with any flag.
- Every command that moves something or deletes points asks for `yes` first.

## Test order

Each step says what to look for. Everything is also written to `logs/session-*.jsonl`; send those files back.
Try any command without hardware by adding `--sim`.

**1. What is advertising?**

```
python -m zprobe scan
```

Expect one device with `kind=slider` (`ZP-AXIS Slider...`) and one with `kind=pons` (`PONS Pan...`).
If a Zeapon device shows `kind=?`, note its name and address and pass the address to later commands
with `--slider-addr` or `--pons-addr`. If nothing shows, run `python -m zprobe scan --all`.

**2. Services**

```
python -m zprobe gatt
```

Compare with the expected services printed at the end.

**3. Read-only queries** (nothing moves)

```
python -m zprobe info
```

Note firmware version, status and battery, and compare the battery value with the display on the device.

**4. Listen while you use the hardware controls** (nothing is sent)

```
python -m zprobe listen --seconds 60
```

Press the set-point button, turn the knob, change the speed level, move the carriage by hand.

**5. Positions** (sends a stop command to each axis; nothing should move)

```
python -m zprobe pos
```

**6. First motion, one axis at a time**

```
python -m zprobe jog slide
python -m zprobe jog slide --dir 2
python -m zprobe jog pan
python -m zprobe jog tilt
```

Note per axis: which physical direction is `--dir 1`, and whether the position number rises or falls.
If an axis stops by itself before the 0.5 s are over, repeat with `--ms 2000 --repeat-ms 200`.

**7. Units**

```
python -m zprobe calib slide --pct 10 --ms 2000
python -m zprobe calib pan --pct 10 --ms 2000
python -m zprobe calib tilt --pct 10 --ms 2000
```

Mark the start, let it move, measure the travel (mm for slide, degrees for pan and tilt), type it in.

**8. Keyframes and a three-axis run**

```
python -m zprobe point clean
python -m zprobe point set 1
python -m zprobe jog slide --ms 2000
python -m zprobe jog pan --ms 1000
python -m zprobe jog tilt --ms 1000
python -m zprobe point set 2
python -m zprobe point read
python -m zprobe run
```

`run` does the link handshake, sends everything back to point 1, then runs to point 2.
Watch whether slide, pan and tilt start together and end together.
Then try `python -m zprobe point speed --pct 50` and `run` again: the run should take longer.

**9. Speed stream** (decides whether the app can play free curves)

```
python -m zprobe stream slide --hz 20
python -m zprobe stream slide --hz 5
python -m zprobe stream slide --hz 50
python -m zprobe stream pan
python -m zprobe stream tilt
```

The axis speeds up and slows down again over 4 s, steered by speed updates. Note for each run whether the
motion is smooth or steps audibly, and whether the tool reports frames from the device during the move.

**10. Computed position** (decides whether the app can send an axis to an exact position)

```
python -m zprobe abspoint slide --order big --delta 500
```

Use the byte order that gave sensible numbers in step 6 (`--order big` or `--order little`). The tool stores a
point 500 steps from the current position, sends the axis there and stops it after 5 s whatever happens.
It overwrites stored points. Repeat for `pan` and `tilt`.

**11. Slider alone** (optional): repeat step 8 with `--dev slider` on every command.

## If something does not answer

- `no reply ... in 3.0 s`: the command went out but nothing matching came back. The raw lines (`<~`) just
  after it show what did arrive, if anything.
- `raw` sends a single command body for experiments: `python -m zprobe raw slider "fe 04" --expect fe04`.
  Bodies outside the allow-list need `--allow-unknown`.
