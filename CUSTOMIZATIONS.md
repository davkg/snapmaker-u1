# Snapmaker U1 — customizations

`PRINTER_IP` and `NAS_IP` below stand for the printer's and the NAS's LAN addresses.

Printer: `PRINTER_IP`, `root` / `snapmaker` (dropbear). The SSH host key and any installed key are
lost on every reboot (no `/oem/.debug`), so log in with the password:
`sshpass -p snapmaker ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@PRINTER_IP`.
Moonraker API: `http://PRINTER_IP:7125` (no auth on LAN). Background on the firmware is in [FIRMWARE-NOTES.md](FIRMWARE-NOTES.md).

Baseline: **paxx extended firmware `2.1.2-paxx12-25`** (pre-release, Snapmaker base `2.1.2.159`), updated from
`2.0.0-paxx12-24` on 2026-12-14. Last verified 2026-12-14: every file below survived the update unchanged and is loaded.

## Where the changes live

- **`printer.cfg` is not edited.** It's still identical to the stock copy at
  `/home/lava/origin_printer_data/config/printer.cfg`. A firmware update replaces it (the Nov 12 update saved the
  previous one as `printer-20261112_075705.cfg`), so edits there would be lost.
- **All Klipper changes are separate files in `printer_data/config/extended/klipper/`.** `printer.cfg` includes
  `extended/klipper/*.cfg` on its last line, so they load after (and override) it. `printer_data` survives reboots
  and firmware updates. Exact copies are in [`klipper/`](klipper/).
- OpenRFID's user override is `printer_data/config/extended/openrfid_user.cfg` (copy in [`openrfid/`](openrfid/)).
- Nothing is installed on the printer and `/oem/.debug` is not set. Obico runs on the NAS ([`obico/`](obico/README.md)).
- Slicer changes are OrcaSlicer user presets in `~/Library/Application Support/OrcaSlicer/user/<account id>/`
  (signed in to an Orca account; `user/default/` holds an older, unsynced copy).

To restore the Klipper files (printer idle): copy them into `/home/lava/printer_data/config/extended/klipper/`
with `umask 022` and `chown lava:lava` (root's umask is 077 and Klipper runs as `lava`), then restart Klipper
(Fluidd Save & Restart, or `curl -X POST http://PRINTER_IP:7125/printer/restart`). Check with
[Verify](#verify).

## Printer (Klipper)

### 1. Z motion limits — `10_printer_overrides.cfg` (2026-11-13)

```ini
[printer]
max_z_accel: 200      ; stock 500
max_z_velocity: 20    ; stock 30
```

**Why:** quieter Z-hops. At the stock Z accel of 500, every Z-hop makes a thumping noise; at 200 it's gone.

- A later `[printer]` section only overrides the options it lists; everything else stays stock.
- **Probing isn't affected.** The inductance probe switches to its own Z accel for every probe move and switches
  back afterwards (`probe_inductance_coil.py`), and homing's Z-hop does the same (`homing_xyz_override.py`).
- Z velocity *does* cap probe moves (Klipper limits every Z move to it), but they're slow: Z homing 10 mm/s,
  inductance probe 2 mm/s, homing Z-hop 5 mm/s. Only the bed mesh lifts (30 mm/s) get slower. Don't go below 10.
- Stock `SHAKE_Z` ends with a hard-coded `SET_MAX_Z_ACCEL A=500` / `SET_MAX_Z_VELOCITY V=30`. Nothing in the
  config or slicer G-code calls it.
- The XY limits are stock (500 mm/s, 20000 mm/s², square corner velocity 8). Raising them does nothing for these
  prints: the slicer never asks for more than 500 mm/s or 10000 mm/s². `square_corner_velocity` would change every
  print; it's a separate print-quality test if ever wanted.

### 2. Clean break at print end and cancel — `04_print_end_clean_break.cfg` (2026-11-13, revised 2026-12-14)

Stock `PRINT_END` retracts 2 mm while standing still over the part, then moves straight up to Z 200. That left a
string/bead on top of the print. Paxx runs every `_PRINT_END_*` / `_CANCEL_PRINT_*` macro at the very start of
`PRINT_END` / `CANCEL_PRINT`. The hooks `_PRINT_END_CLEAN_BREAK` and `_CANCEL_PRINT_CLEAN_BREAK` both call the shared
`_CLEAN_BREAK` macro, which has no hook prefix so paxx never runs it on its own. `_CLEAN_BREAK` does:

1. `SET_HEATER_TEMPERATURE HEATER=<active head> TARGET=100`: start cooling the nozzle right away, like Orca's ooze
   prevention does at a tool change. Otherwise the nozzle stays at print temperature through the ~9 s climb and
   docking (`PRINT_END` turns heaters off last) and keeps feeding the string. Nothing later needs heat:
   end-of-print auto-unload is off for all heads (`print_task_config.end_unload_filament`).
2. `G1 Z1 E-1 F1200`: lift off the top while retracting.
3. `G1 X±14 Y±14 E-1 F18000`: a fast ~20 mm travel toward the bed centre (stays in range wherever the part is),
   which breaks the string the way an in-print travel does.
4. `G1 E-2 F1800`: once off the part, 2 mm more retraction standing still, at a controlled 30 mm/s (folding it into
   the 0.05–0.07 s lift/travel moves would mean 40+ mm/s retracts). The nozzle cools only ~2 °C/s with the fan
   off: on a 2026-11-15 print it was still ~232 °C when the head docked 8.6 s later (almost all of that is the
   ~175 mm bed drop at the 20 mm/s Z cap), so the cooling barely helps before docking. This retraction is
   what holds the melt back during the wait.
5. **Print end only** (`DOCK=1`, added 2026-11-17): `G1 E-2 F1800` more, then `PARK_EXTRUDER` right away, so the
   end of a print works like a tool change: the head goes to its dock, where the nozzle sits on the dock's silicone
   pad, and only then does stock `PRINT_END` lower the bed. Before, the hot nozzle hung over the part for ~9 s
   (v4 still left a small ooze thread). Mid-print, heads dock straight after use, sometimes at 250 °C for minutes,
   without oozing. Details:
   - The extra 2 mm stands in for `PRINT_END`'s own 2 mm. After docking, the firmware switches to T0
     (`extruder3 -> extruder`), so the stock retract goes to T0 instead (skipped if T0 is cold; harmless if not).
   - Stock `PRINT_END` later calls `PARK_EXTRUDER` again. With every head docked, the firmware just prints
     `All extruder is parked` and returns (`extruder.py`, tested by hand on the idle printer 2026-11-17).
   - Dock path = tool-change path: the firmware moves flat at the current Z (Y to 250, X, then into the dock).
     In by-layer prints nothing is taller than the current layer + our 1 mm lift. In by-object prints both
     slicers' end G-code lifts to the tallest part + 2 mm before `PRINT_END`, as the tool-change G-code does.

**Has to load before `05_pushraker.cfg`**, hence the `04_` prefix (it was `20_` until 2026-12-14). Paxx `2.1.2-paxx12-25`
added push notifications (pushraker), with its own `_PRINT_END_NTFY` / `_CANCEL_PRINT_NTFY` hooks. When the Print
complete / cancelled notification includes a camera snapshot, they first lift Z 15 mm straight up so the photo shows the
part. Hooks run in the order they're loaded, so with the `20_` name that lift came first, with the nozzle still hot: the
slow vertical pull the clean break is there to avoid. Now the string is broken and the head docked before the lift and
the snapshot. On a cancel the clean break also goes first, then the lift with the head still out.

It prints `clean break (print_end): … retract 6 mm, … dock` or `clean break (cancel): …` (or `… skipped …`) to the console, so you
can confirm it ran.

**Cancel** (added 2026-11-15) runs only when `print_stats.state` is `printing` and
`exclude_object.current_object` is set, i.e. the nozzle is printing a part. Otherwise the head may not be over the
part: a paused print sits at the purge chute (`INNER_PAUSE`), and a cancel during the start G-code can leave it at
the chute or wiper, where a 1 mm lift + diagonal move could hit hardware. Cancelling from pause (or from the
prime tower) therefore skips the clean break and uses only stock `CANCEL_PRINT` (2 mm retract, Z up).
Cancel never docks the head (stock `CANCEL_PRINT` doesn't either). That's wanted: after a cancel the head stays out
for inspecting and cleaning the nozzle, and a cancel gets no slicer lift, so in a by-object print a taller part could
be in the dock path.
If the touchscreen pauses before cancelling, the console will show `clean break (cancel) skipped (state paused…)`.

Total retraction before the head docks: slicer 1.5 mm (PLA SnapSpeed 1.2) + hook 6 = about 7.5 mm (before v5: hook 4
+ `PRINT_END` 2).
For comparison, a tool change retracts 10 mm for PETG (`retract_length_toolchange`) and 5 mm for PLA (filament
override), and drops the old head to 100 °C. Checked in a PETG+PLA G-code (2026-11-15): the tool change's
`G1 E-10 F1800` comes right after extruding on the prime tower, so it's a full 10 mm from neutral. The firmware's
switch code (`_cmd_SWITCH_EXTRUDER` in `extruder.py`) makes no extruder moves. A 10 mm-retracted PETG head is later
picked up and pushed back with `G1 E10` with no problem, so this hotend handles 10 mm. The difference from the end of
a print was time: a tool change docks the head within ~1–2 s, while stock `PRINT_END` waits ~9 s for the bed first
(v5 now docks first).
Neither cools with the part fan. The slicer sends `M106 S0` just before `PRINT_END`. At a tool change, the firmware
sets the part fan to 0 when the switch starts and gives the saved speed to the new head.
`switch_extruder_ctr_fan_pwm: False`, so the all-fans-100% grip check is off. The next print's
`SM_PRINT_PREEXTRUDE_FILAMENT` pushes 20 mm into the purge chute (10 mm for soft filament) before the 15 mm purge
line, which more than refills a 7.5 mm retraction.

History:
- **v1 (2026-11-13)** `X±3 Y±3 F3000` + `Z2`, and **v2 (2026-11-14)** lift + fast travel: **neither ever ran.** The
  macro was named `_PRINT_END_10_CLEAN_BREAK`, and Klipper reads a command name only up to the first number, so it
  became `Unknown command:"_PRINT_END_10"` (seen in `gui.log` at the end of a print). Every print until then used
  the stock end sequence, which is why the PETG string stayed attached to the part.
- **v3 (2026-11-14):** renamed without digits, immediate cooling added, retraction 1 + 1 mm, console message.
  Calling it by name on the idle printer works (it reports "skipped" when cold). First real run 2026-11-15
  (PETG): **the string is gone**, but a ~3 mm thread oozed out while the bed lowered.
- **v4 (2026-11-15):** + 2 mm stationary retract after the travel (hook total 4 mm). Same day: moved into the shared
  `_CLEAN_BREAK` and added the cancel hook. Ran on a 2026-11-17 PETG print: the 3 mm thread shrank to a small ooze
  thread on the nozzle.
- **v5 (2026-11-17):** print end docks the head immediately after the clean break (step 5); cancel unchanged.
- **2026-12-14:** renamed from `20_` to `04_` to run before pushraker's hooks; macros unchanged. Load order checked in
  `klippy.log`; not yet run on a print with the new firmware.

**Status:** v5 not yet confirmed on a print. If a thread still forms, next option: retract PETG to 10 mm total
(matching its tool change; `print_task_config.filament_type[<head>]` says which heads hold PETG), leaving PLA at
7.5. Don't go past ~10 mm: pulling melt deeper into the heat break risks a heat-creep clog on the next print.

### 3. Pressure advance smoothing 0.02 s — `30_pressure_advance_smoothing.cfg` (2026-11-19)

```ini
[extruder]            ; same for extruder1..3
pressure_advance_smooth_time: 0.02   ; Klipper default 0.04
```

- Smooth time is the window Klipper averages extruder velocity over before applying PA. It doesn't change how much
  PA is applied, only how sharply it kicks in. At U1 accelerations the speed-up and slow-down phases are 15–40 ms,
  about the length of the 40 ms default window, so the correction was spread past corners and seams.
- **K values left unchanged** (Orca filament profiles, `config/snapmaker/flow_calibrator.json`). K describes the
  material and nozzle, and Snapmaker's calibrator measures it at smooth time 0.001 anyway. Expect a shift of at
  most about one calibration step. Re-run Orca's PA pattern on the main PLA and PETG if corners look off.
- **Set in config, not at runtime.** `flow_calibrator.py` (`_set_pressure_advance`, ~line 378) resets to
  `config_smooth_time` on several paths, so `SET_PRESSURE_ADVANCE SMOOTH_TIME=` could quietly revert. Orca's
  `SET_PRESSURE_ADVANCE ADVANCE=…` doesn't pass `SMOOTH_TIME`, so it keeps 0.02.
- Don't go to 0.01: the extruder motor (~646 steps/mm, 0.8 A) gets noisier and can skip steps, for little gain.
- Applying it needed a Klipper restart. Afterwards heads 2 and 4 (no RFID card) were cleared again. Restored
  with `SET_SPOOL_ID CHANNEL=<0-based head> SPOOL_ID=<id>`. Fixed 2026-12-03, see
  [RFID / Spoolman](#rfid--spoolman-openrfid--spoollink).

### 4. Bed mesh probe tolerance 0.03 mm — `40_probe_samples_tolerance.cfg` (2026-12-03)

```ini
[inductance_coil extruder]
samples_tolerance: 0.03   ; stock 0.020
```

- Bed meshing could fail with the stock 0.02: `!! Probe samples exceed samples_tolerance` (error 530, last seen in
  `gui.log` 2026-12-03 01:52 UTC), which stops the mesh even after `samples_tolerance_retries: 10`. Each mesh point
  takes 3 samples (averaged; `samples: 3` in `[bed_mesh]` overrides the coil section's 4), and the spread of those 3
  has to be within the tolerance.
- The head that starts the print does the homing and meshing, not always head 1. Only `[inductance_coil extruder]`
  sets `samples_tolerance` in `printer.cfg`, but the value appears to apply to every head: head 4 has retried at a
  spread of 0.041, which the 0.1 default would have let through. `samples`, `samples_result` and the retries stay
  stock.
- Measured 2026-12-31 over 31 meshes (640 points, Dec 16-31, heads 1, 3 and 4): median spread 0.012, 95% under 0.016,
  worst 0.027. One point was over the stock 0.02, none over 0.03, and no mesh point needed a retry.
- First applied by editing `printer.cfg` directly, then moved here the same day. `printer.cfg` is back to stock 0.020
  (identical to the origin copy again); the pre-move copy is `/home/lava/printer.cfg.tol030.bak`.

## RFID / Spoolman (OpenRFID + SpoolLink)

Tags are read by paxx's OpenRFID service, not Snapmaker's built-in reader (the paxx tweak
`extended/klipper/disable-rfid-reader.cfg` turns that one off). SpoolLink maps tags and manual `SET_SPOOL_ID`
assignments to Spoolman spools (NAS, `http://NAS_IP:7912`).

### Spools survive restarts — `extended/openrfid_user.cfg` (2026-12-03)

```ini
[webhook_exporter not_present_exporter]
enabled = false
```

**Problem:** every boot and every Klipper restart cleared heads 2 and 4 (no RFID tag) to no filament and spool 0.
The spools had to be set again with `SET_SPOOL_ID`. Head 1 (tagged) came back by itself.

**Cause:**
1. When Klipper starts, the firmware (`filament_detect._ready`) asks for a tag read on every head that has filament
   loaded. OpenRFID scans each one ~20 times.
2. On a head with no tag, OpenRFID's `not_present_exporter` POSTs `{"channel": N}` to
   `/printer/filament_detect/set`.
3. That empty update clears the head only if it's marked "official". Filament set by hand on the touchscreen isn't,
   so it survives. But SpoolLink marks every spool it assigns as official, card or not, so the head's filament info
   and `filament_spool_id` are wiped.

Seen at the 2026-12-03 00:34 power-on and after Klipper restarts (2026-11-17, 11-19, 12-03). Starting a print
doesn't trigger it.

**Fix:** turn that exporter off in OpenRFID's user config. OpenRFID loads `printer_data/config/extended/openrfid_user.cfg`
last, on top of its own `/usr/local/share/openrfid/extended/*.cfg`, so a section with the same name only overrides
the keys it lists. The file was the stock example (comments only); the override is added at the end. Copy in
[`openrfid/openrfid_user.cfg`](openrfid/openrfid_user.cfg), original saved on the printer as
`/home/lava/openrfid_user.cfg.orig`. It's in `printer_data`, so firmware updates keep it. Apply with
`/etc/init.d/S99openrfid restart` (no Klipper restart needed); the merged result is written to `/tmp/openrfid.cfg`,
and `openrfid.log` lists the active exporters (`Exporters: parse_error_exporter,success_exporter`).

- **Tested 2026-12-03:** after a Klipper restart, OpenRFID scanned all four heads, found no tag on 2–4, and
  `filament_spool_id` stayed `[4, 13, 0, 2]` (checked for 60 s; before the fix, heads were cleared after ~19 s).
- **Still works:** reading tags (head 1's card still resolves to spool 4; its ID flips to 0 and back within a second
  while it does) and reporting unreadable tags (`parse_error_exporter`).
- **What's lost:** a scan that finds no tag no longer clears the head. Unloading should still clear it. With the
  built-in reader off, `filament_detect` clears the head itself on a runout/unload event (`request_clear_filament_info`
  → `_filament_info_update(..., is_clear=True)`). That's from reading the code; an unload hasn't been tested yet
  (see Open items).
- **Proper fix is upstream** (paxx): SpoolLink shouldn't mark card-less spools official, or a "not present" update
  shouldn't clear a head that has a spool assigned. Deliberately not reported (2026-12-03): the override works.

## Fluidd

### Camera card keeps its size — `.fluidd-theme/custom.css` (2026-11-14)

Fluidd (v1.37.7 here) loads `printer_data/config/.fluidd-theme/custom.css` if it exists. Until the WebRTC stream
connects, the camera's `<video>` has no size of its own and shows at the browser default of 300×150. When the
1920×1080 stream arrives the card grows and pushes the dashboard down. The stylesheet gives the video a full-width
16:9 box from the start:

```css
.camera-container video.camera-image { width: 100%; aspect-ratio: 16 / 9; }
```

Copy in [`fluidd-theme/custom.css`](fluidd-theme/custom.css). To restore it, put it in
`/home/lava/printer_data/config/.fluidd-theme/` (`umask 022`, `chown -R lava:lava`) and reload Fluidd. It's in
`printer_data`, so firmware updates keep it. If the camera's aspect ratio changes, update the `16 / 9`.

### Webcam stays connected in a background tab — userscript (2026-11-17)

Fluidd closes the webcam stream as soon as its tab is hidden and opens a new WebRTC connection when the tab is shown
again, so every tab switch costs a reconnect. Its camera base class (`assets/camera-*.js` in v1.37.7) adds a
`visibilitychange` listener, `checkPlayback()`, that calls `stopPlayback()` when `document.hidden` is true and
`startPlayback()` when it isn't. For the `webrtc-camerastreamer` camera, stopping closes the `RTCPeerConnection`.

[`fluidd-webcam-keepalive.user.js`](fluidd-webcam-keepalive.user.js) (Violentmonkey, `@match` set to the printer's address)
wraps only that listener:

- **Tab hidden:** the stop is delayed by `GRACE_MS` (15 min). Set it to `Infinity` to never stop.
- **Back within the grace period:** the stop is cancelled, the start is skipped, and the original connection keeps
  playing.
- **Back after the grace period, or after a WebRTC connection failed while hidden** (laptop sleep, Wi-Fi drop,
  printer reboot): a clean stop then start, the same as Fluidd normally does. Time away is measured on the wall clock,
  because browser timers don't advance during system sleep. This matters because Fluidd only retries a connection that
  fails during setup and never notices an established one dying.

The script runs in the browser, so nothing on the printer changes. It finds the listener by its function name
(`bound checkPlayback`). If a Fluidd update renames it, the script does nothing and Fluidd's normal behavior comes
back. While the tab is hidden, the printer keeps sending video over Wi-Fi.

## Camera tuning (2026-12-29)

Details and install steps: [`camera/README.md`](camera/README.md). Notes from tuning it:

- **Tuned for the room the printer is in, which is lit:** warm overhead light, plus the chamber LED at 100%. In a dark
  room or in different light, expect to retune the white balance and brightness.
- Stock sharpening draws white outlines and its smoothing hides faint surface lines. With no smoothing at all, noise gets
  sharpened into a "squiggly worms" pattern. Half of stock's smoothing is the best balance.
- JPEG quality 7 hides about 70% of the grain in dark areas, so compare settings at quality 10.
- Temporal and color denoise have to stay on. The ISP's "HDR" mode adds a crosshatch pattern.
- Rejected: stacking RAW frames (works, but the tuned ISP gets close enough) and shifting Z between frames (1–5% gain).
- White balance is fixed (2026-12-30), because automatic turned orange with the plate in view. The room light is warm and
  the LED is blue, so no setting makes both neutral. Reference: the white of the QR sticker on the toolhead, measured in
  a RAW capture, then a little less green by eye. The white toolhead cover was a worse reference: its left
  side came out too blue, its right side too warm.
- Brightness: with the plate up, stock metering makes everything else about 3x darker. Metering on the plate or nozzle
  would be darker still. Ignoring the LED-lit corner helps, most of all with the LED at 100%.
- Highlights (2026-12-31): at LED 100% the glare is partly lost in the sensor itself, so a curve alone can't bring it
  back. Exposing at 70% and lifting the midtones with the tone curve does, for slightly more grain. 55% adds little.
- Contrast: also in the tone curve, because the ISP's own contrast setting doubles the blown-out area. Mild, because
  stronger curves hide detail in black prints.
- Obico fetches one snapshot every 10 s while printing, so quality 9 costs about 0.5 Mbit/s.

## Printer settings (touchscreen)

Set on the printer, not in a file. They are stored in the printer's own settings and are not part of this repo.

- **Spaghetti detection: off** (2026-12-03). Obico's spaghetti detection ([`obico/`](obico/README.md)) is more
  accurate, so the printer's own camera check is off. The printer's other camera checks are
  unchanged. Check: `defect_detection.noodle.enable` is `false`.
- **Air Print Detection: on** (2026-12-03). Uses the filament feeders to check that filament is actually moving
  while printing, which catches a clog, a spool tangle, or a print running on air. Check: `print_task_config.filament_entangle_detect`
  is `true` (this looks like the setting behind it; the touchscreen doesn't show the key name).

## Slicer (OrcaSlicer)

Snapmaker Orca (Snorca) is also used, with stock profiles. Snorca's print dialog sets leveling / flow calibration /
timelapse per job; Orca has no dialog, so Orca jobs reach the printer with all three **off**.

### Printer: "Snapmaker U1 (0.4 nozzle) - Copy" (inherits Orca's bundled "Snapmaker U1 (0.4 nozzle)")

- **Start G-code, line 1:** `SET_PRINT_PREFERENCES BED_LEVEL=1 TIME_LAPSE_CAMERA=1 FORCE=1`. This replaces the
  bundled profile's `SET_PRINT_AUTO_BED_LEVELING ENABLE=1` and `SET_TIME_LAPSE_CAMERA ENABLE=1`, which don't exist on
  this firmware (`Unknown command`, a warning only). With leveling off, Snapmaker's `BED_MESH_CALIBRATE` skips
  meshing during a print (`print_task_config configuration does not do auto-leveling`) and `TIMELAPSE_START` refuses
  (`cannot start, not enabled!`). Both Orca prints before the fix had no mesh and no timelapse. `FORCE=1` is required
  while printing (otherwise error 531 stops the print). Confirmed on a 2026-11-14 PETG print: 4×4 adaptive mesh
  over the part, and a timelapse was recorded (`/userdata/.tmp_timelapse/<date>/*.mp4`).
- **Chamber LED stays at 100%** (2026-12-31): `DEFECT_DETECTION_START` and `TIMELAPSE_START` set it, no extra line needed.
  From 2026-12-29 to 2026-12-31 a `SET_LED LED=cavity_led WHITE=0.5` line after `DETECT_BED_PLATE` dimmed it to 50% to
  limit glare. It's removed because the camera is now tuned for 100% (see Camera tuning), which also lights black prints
  better. Files sliced in between still dim it and look too warm.
- **Start G-code, middle touch** (2026-12-27): just before the second `G28 Z`, measurement only (the `G28 Z` after it
  sets the zero). It touches the same spot as the first homing, for the Z drift total under Open items. Adds about 17 s.
  Moves to Y250 first because the nozzle is at the back edge after the wipe.

  ```gcode
  ; Z drift measurement, logging only. The next G28 Z sets the zero.
  RESPOND MSG="z drift: middle touch"
  G0 Y250 F10000
  G0 X140 Y140
  PROBE PROBE_SPEED=5 PROBE_FAST_SPEED=5 SAMPLES=2 SAMPLES_TOLERANCE=0.1
  G0 Z5
  PROBE SAMPLES=3 SAMPLES_TOLERANCE=0.1
  G0 Z5
  ```
- With leveling on, the bundled profile's mesh is adaptive: Orca writes the first-layer area (prime tower
  included) into `BED_MESH_CALIBRATE mesh_min=… mesh_max=… PROBE_COUNT=… ADAPTIVE=0 ADAPTIVE_MARGIN=0`
  (`ADAPTIVE=0` stops Klipper recalculating it). Snorca's start G-code always meshes the full bed (11×11).
- **Z-hop type:** Spiral Lift. **Z-hop only on:** Top Only. Set on all 4 extruders (standard nozzle variant).
  Height 0.4 mm and travel angle 3° are the defaults.
- **Machine limits, Z accel:** 200 for all 4 extruders (standard-nozzle variants; the high-flow variants are still
  partly 500). Time estimate only.
- **Change filament G-code** (2026-11-15): overridden with [`orca/change_filament_gcode.gcode`](orca/change_filament_gcode.gcode)
  to fix by-object tool changes. Orca's bundled template (dated 20260607, still the same on Orca `main`) works out an
  *absolute* height to clear the tallest printed object, `z_offset + min(max_layer_z + 2, max_print_height)`, but
  applies it with `G91` (relative). The head then rises by that height instead of to it: an object 150 mm tall
  would ask for Z ≈ 302, past the 270 limit, and stop the print. The formula is clearly meant as absolute: it's
  clamped to `max_print_height`, and the end G-code uses the same formula with `G90`. Snapmaker Orca's newer
  template (20261003) moves by-object prints to that height with `G90` and keeps the 1.5 mm relative lift for
  by-layer prints. The override's script block is identical to Snapmaker's, so only the header comment differs.
  By-layer output is unchanged. Because it's an override, future Orca updates to this template won't come through;
  compare against Orca's bundled template after Orca updates. Orca updates don't touch user presets. Checked on
  2.5.0 → 2.5.1 (2026-11-15): all customizations intact, and the bundled U1 profile is unchanged (no Snapmaker
  profile commits, profile version still 02.04.00.20), so the override is still current.

### Process presets

- **Travel speed 300 mm/s** (bundled 500) in every U1 process preset in use, on all 4 extruders. 2026-12-08, for
  noise: once the Z-hop thump was gone, the 500 mm/s travels were the loudest thing the printer did. Costs a little
  print time. The tool-change G-code moves at `min(350, travel_speed)`, so tool-change travels also drop to 300.
  The printer's Klipper limits are unchanged.

### Filament

- **"Snapmaker PLA SnapSpeed @U1 - Copy":** pressure advance enabled, 0.017 for the standard nozzle (2026-12-25; it was
  0.02, inherited). The value is the printer's own flow calibration from the first print (2026-11-12, head 1, measured
  0.016941), not a printed test pattern. Removed the inherited Z-hop height/type overrides (it forced Slope Lift), so
  the printer's Spiral Lift applies. Retraction 1.2 mm is inherited.
- **"Qidi PETG @U1 0.4 nozzle - Copy"** (inherits "Generic PETG @U1 0.4 nozzle"): pressure advance 0.054,
  flow 0.95, 250 °C.

### Spool check plugin — `spool_check.py` (2026-12-25)

**Problem:** a print started on a head with no Spoolman spool isn't tracked, and nothing says so. pushraker's "Not
enough filament" check skips heads without a spool.

[`orca/spool_check/spool_check.py`](orca/spool_check/spool_check.py) reads `filament_spool_id` and `filament_exist`
(filament loaded) of `print_task_config` from Moonraker and compares them with the filaments the plate uses:

- **After slicing:** a notification in OrcaSlicer, e.g. "Head 3 (PLA) has no Spoolman spool assigned." or "…
  has no filament loaded."
- **On upload:** the same check on the G-code. An empty head or missing spool fails the upload before it is queued, so nothing
  reaches the printer. The slice stays valid: fix it and send again.

It only blocks on a confirmed problem. If the printer can't be reached, the upload goes ahead. Saving G-code to
disk and other printer models are ignored. To only warn, set `{"block_upload": false}` in the plugin's Config tab.

The printer's address comes from the printer preset (`print_host`), so there is nothing to edit in the file.

**Install:** copy it to `~/Library/Application Support/OrcaSlicer/orca_plugins/spool_check/` and turn it on in
OrcaSlicer's Plugins dialog. Then pick **Spool Check** under Process > Others > Slicing Pipeline Plugin in **each U1
process preset** (Advanced mode) and save. A preset without it isn't checked; there is no global default. OrcaSlicer
asks for network access to the printer on the first slice. That first check is skipped, so allow it and slice again.

**Limits:**
- Prints started from Fluidd, the touchscreen or Snapmaker Orca aren't checked.
- Filament N is taken to print on head N.
- A head counts as loaded if either its own sensor or its feeder detects filament (that's how the firmware sets
  `filament_exist`), so filament waiting in the feeder isn't reported as empty.
- The warning after slicing doesn't see filament changes added at a layer. The upload check does.
- A preset that names the plugin can't slice while the plugin is missing or turned off.

**Tested** 2026-12-25 with OrcaSlicer's bundled Python, a stand-in `orca` module, a real sliced file and the live
printer. The hooks were checked against the v2.5.4 source: `UploadStarted` is documented but never fired there, so the
plugin uses the `psGCodePostProcess` step. Confirmed in OrcaSlicer 2.5.4 the same day: with head 3 unassigned, a plate
using it got the warning after slicing and its upload was refused, and prints not using it went through. The empty-head
message is only tested outside the app. To see what it did, search OrcaSlicer's `log/debug_*.log` for `Spool Check`.

### Per print

- Prime tower: rib walls (default) with the **wall filament set to the print's primary material**, so the walls
  don't alternate between PLA and PETG (they bond poorly). Prime tower brim 5 mm (it was 0).

## Decisions (deliberately not changed)

- **Purge:** Snapmaker's stock purge, not KAMP `LINE_PURGE`. It's tool-aware (`SM_PRINT_PREEXTRUDE_FILAMENT` per
  head, plus a 100 mm line at the front edge), and the line is already far from the part.
- **No per-print flow calibration.** Fixed pressure advance from the Orca filament profiles instead. `PRINT_START`
  loads the last calibrated values (`config/snapmaker/flow_calibrator.json`) but Orca's `SET_PRESSURE_ADVANCE`
  overrides them at each filament start.
- **Timelapse on every print** (wanted).
- **Tool change time 5 s** in the slicer. It only affects the time estimate; 5 matched reality.
- **No automatic dirty-nozzle check** (tried 2026-12-26, removed 2026-12-27). Now and then a first layer is evenly a
  little too high. Plastic on the nozzle that does the homing and meshing is the suspect, not proven. The check compared
  the two nozzle wipe touches and cancelled if the second was higher. They are at different spots, and on head 4 the
  difference went from about +0.04 to -0.48 mm with nothing cleaned or reseated, on a print with a good first layer.
  The macro is in git history (`1eb2537`). A better candidate is under Open items.

## Open items

- **First layer now and then evenly too high: testing a better signal** (2026-12-27, from logs only, nothing installed).
  The start sequence homes Z twice, before and after the nozzle wipe, and each homing is measured from the touch before
  it. Adding the two shows how far the zero drifted since the start of the print:
  `total = (home1 - 299) + (home2 - 299)`, from the last `probe at` line of each homing, then corrected for plate shape.
  - 25 prints, 2026-12-09 to 2026-12-27: the two with a high first layer (one of them less certain) are at +0.098 and
    +0.088 mm. PETG is at -0.031 to +0.055 mm, other PLA at -0.051 to +0.030 mm.
  - Since 2026-12-27 the start G-code also touches X140 Y140 after the wipe, which needs no plate shape correction:
    `total = (home1 - 299) + (last middle touch + 0.1)`. On the first two prints it agreed with the first formula to
    about 0.01 mm: PETG +0.072 (first formula +0.067, the highest PETG so far), PLA +0.010 (-0.001).
    Both had a good first layer.
  - Not proven: only two bad prints, and the signal was picked after seeing the data. PETG reads higher than PLA,
    so judge them separately. No bad PETG print has been seen yet.
  - Next: add new prints before the logs rotate (`gui.log` goes back about 16 days) and note how each first layer looked.
    Build a check only if a new bad print also lands near +0.09 mm while good ones stay low.
  - If it happens again, look at the starting head's nozzle before cleaning it.
- **PETG part fan.** "Generic PETG @U1" turns the part fan on: 0–40% for layers under 20 s, and 100% for bridges
  and overhangs of 95% and up. To make PETG fan-free: fan max 0, and turn off forced cooling for overhangs/bridges
  (or keep ~30–50% there only). "SUNLU PETG @System" also runs the fan, if it's ever used on the U1.
- Confirm the v5 clean break (dock at print end) stops the end-of-print PETG ooze (console: `clean break (print_end): … dock`,
  then `All extruder is parked`). Also check on the first print with `2.1.2-paxx12-25` that this line comes before
  `pushraker_hook complete`.
- Use the "Snapmaker PLA SnapSpeed @U1 - Copy" preset in every PLA slot. A 2026-11-14 project still had the system
  preset in slot 1, which brings back Slope Lift and turns pressure advance off for that slot.
- **Unload still clears a head** with the OpenRFID `not_present_exporter` off: next time a head is unloaded, check
  that its filament info and `filament_spool_id` go to NONE / 0 (expected from the code, not yet seen).

## Verify

```sh
# Klipper ready, no config warnings, overrides and hook loaded
curl -s 'http://PRINTER_IP:7125/printer/objects/query?webhooks=state&configfile=warnings,config' | python3 -c '
import json,sys; s=json.load(sys.stdin)["result"]["status"]; c=s["configfile"]
print(s["webhooks"]["state"], c["warnings"], c["config"]["printer"]["max_z_accel"], c["config"]["printer"]["max_z_velocity"],
      [k for k in c["config"] if "CLEAN_BREAK" in k])'
# PA smoothing 0.02 on all four heads
curl -s 'http://PRINTER_IP:7125/printer/objects/query?extruder=smooth_time&extruder1=smooth_time&extruder2=smooth_time&extruder3=smooth_time'
# Probe samples_tolerance 0.03 (set in head 1's coil section, appears to apply to all heads)
curl -s 'http://PRINTER_IP:7125/printer/objects/query?configfile=settings' | python3 -c '
import json,sys; print(json.load(sys.stdin)["result"]["status"]["configfile"]["settings"]["inductance_coil extruder"]["samples_tolerance"])'
# Touchscreen settings: spaghetti (noodle) detection off, Air Print Detection (entangle detect) on
curl -s 'http://PRINTER_IP:7125/printer/objects/query?defect_detection=noodle&print_task_config=filament_entangle_detect'
# Spool IDs per head (should survive a Klipper restart; OpenRFID's not_present_exporter is off)
curl -s 'http://PRINTER_IP:7125/printer/objects/query?print_task_config=filament_spool_id'
# Hooks are callable by name (idle + cold: both print "... skipped", no movement)
curl -s -X POST 'http://PRINTER_IP:7125/printer/gcode/script?script=_PRINT_END_CLEAN_BREAK'
curl -s -X POST 'http://PRINTER_IP:7125/printer/gcode/script?script=_CANCEL_PRINT_CLEAN_BREAK'
curl -s 'http://PRINTER_IP:7125/server/gcode_store?count=4'
```

- In the Fluidd console, `SET_MAX_Z_ACCEL` / `SET_MAX_Z_VELOCITY` with no argument print the current values.
- After a print, `/userdata/logs/gui.log` should have no `Unknown command`, `does not do auto-leveling` or
  `[timelapse] cannot start` lines, should have a `clean break (print_end):` line, and the mesh should have probed only the
  print area.

## Notes

- Klipper's live log is `/oem/klippylogs/klippy.log`. `/userdata/logs/klippy.log` stopped updating on Nov 12.
  G-code responses (console messages) are in `/userdata/logs/gui.log` (`notify_gcode_response` lines), not
  `moonraker.log`. Moonraker's `/server/gcode_store` has the most recent ones.
- Runtime Z limits: `SET_MAX_Z_ACCEL A=<mm/s²>`, `SET_MAX_Z_VELOCITY V=<mm/s>` (Snapmaker additions).
- Paxx hooks: `_PRINT_START_*` runs after `PRINT_START`, which is the first line of the start G-code (before
  homing and meshing). `_PRINT_END_*` and `_CANCEL_PRINT_*` run at the start of those macros. They run in the
  order Klipper loads them: files in `extended/klipper/` alphabetically, then top to bottom within a file.
- **Macro names must not contain digits followed by more letters.** Paxx's docs suggest numeric prefixes like
  `_PRINT_END_10_SPOOLMAN`, but Klipper reads a command name only up to the first number, so that runs
  `_PRINT_END_10` (`Unknown command`) and the hook silently never runs. Use letters for ordering if ever needed
  (`_PRINT_END_A_…`). A macro being registered doesn't prove it's callable; call it by name to check.
- **Purge chute (`SM_PRINT_PREEXTRUDE_FILAMENT`)** runs once per head per print. The first head does it during
  the start G-code. Every other head does it the first time it's picked up mid-print, and later pickups use only the
  prime tower. The "done" flags are in `config/snapmaker/print_stats.json` and reset when a new print starts (not on a
  power-loss resume). Each run pushes 20 mm (10 mm for soft filament) into the chute, then cuts and wipes. The start
  G-code also wipes the nozzle at the chute several times (rough + fine clean) on every print, without the 20 mm push.
- **Snorca vs Orca start/end G-code** (compared 2026-11-15, Snorca profile dated 20260128/20261003). The only
  real differences are the Orca line 1 above and the full vs adaptive mesh. The purifier block differs but does
  nothing because no purifier is fitted (`[purifier] purifier not exist!`). The plate Z-offset branches don't
  apply to Textured PEI. End G-code is identical for by-layer prints. Orca's by-object tool-change bug is fixed
  in the printer preset (see Slicer).
- The slicer's "aux fan" (`M106 P2`) is the cavity (chamber) fan. With PLA in a job it runs only while the PLA
  head prints and is off before the PETG head resumes.
