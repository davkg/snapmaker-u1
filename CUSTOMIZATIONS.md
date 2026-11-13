# Snapmaker U1 — customizations

Printer: `PRINTER_IP`, `root` / `snapmaker` (dropbear). The SSH host key and any installed key are
lost on every reboot (no `/oem/.debug`), so log in with the password:
`sshpass -p snapmaker ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@PRINTER_IP`.
Moonraker API: `http://PRINTER_IP:7125` (no auth on LAN). Background on the firmware is in [README.md](README.md).

Baseline: **paxx extended firmware `2.0.0-paxx12-24`** (Snapmaker base `2.0.0.205_20260914173503`).
Last verified 2026-11-13.

## Where the changes live

- **`printer.cfg` is not edited.** It's still identical to the stock copy at
  `/home/lava/origin_printer_data/config/printer.cfg`. A firmware update replaces it (the Nov 12 update saved the
  previous one as `printer-20261112_075705.cfg`), so edits there would be lost.
- **All Klipper changes are separate files in `printer_data/config/extended/klipper/`.** `printer.cfg` includes
  `extended/klipper/*.cfg` on its last line, so they load after (and override) it. `printer_data` survives reboots
  and firmware updates. Exact copies are in [`klipper/`](klipper/).
- Nothing is installed on the printer and `/oem/.debug` is not set. Obico runs on the NAS ([`obico/`](obico/README.md)).
- Slicer changes are OrcaSlicer user presets in `~/Library/Application Support/OrcaSlicer/user/default/`.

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

### 2. End-of-print clean break — `20_print_end_clean_break.cfg` (2026-11-13)

Stock `PRINT_END` retracts 2 mm while standing still over the part, then moves straight up to Z 200. That left a
string/bead on top of the print. A paxx `_PRINT_END_*` hook runs at the very start of `PRINT_END`, so
`_PRINT_END_10_CLEAN_BREAK` first does `G1 X±3 Y±3 E-0.75` then `G1 Z2 E-0.75` (relative moves; the XY direction
flips near the bed edge so it can't go out of range). Same idea as the Q2C end G-code.

Total retraction before the head docks: slicer 1.5 mm (PLA SnapSpeed 1.2) + hook 1.5 + `PRINT_END` 2 = about 5 mm,
which matches the U1's own tool-change retraction (`filament_retract_length_toolchange = 5`).

**Status:** installed and loaded, not yet confirmed on a print.

## Slicer (OrcaSlicer)

Snapmaker Orca (Snorca) is also used, with stock profiles. Snorca's print dialog sets leveling / flow calibration /
timelapse per job; Orca has no dialog, so Orca jobs reach the printer with all three **off**.

### Printer: "Snapmaker U1 (0.4 nozzle) - Copy" (inherits Orca's bundled "Snapmaker U1 (0.4 nozzle)")

- **Start G-code, line 1:** `SET_PRINT_PREFERENCES BED_LEVEL=1 TIME_LAPSE_CAMERA=1 FORCE=1`. This replaces the
  bundled profile's `SET_PRINT_AUTO_BED_LEVELING ENABLE=1` and `SET_TIME_LAPSE_CAMERA ENABLE=1`, which don't exist on
  this firmware (`Unknown command`, a warning only). With leveling off, Snapmaker's `BED_MESH_CALIBRATE` skips
  meshing during a print (`print_task_config configuration does not do auto-leveling`) and `TIMELAPSE_START` refuses
  (`cannot start, not enabled!`). Both Orca prints before the fix had no mesh and no timelapse. `FORCE=1` is required
  while printing (otherwise error 531 stops the print).
- With leveling on, the bundled profile's mesh is adaptive: Orca writes the first-layer area (prime tower
  included) into `BED_MESH_CALIBRATE mesh_min=… mesh_max=… PROBE_COUNT=… ADAPTIVE=0 ADAPTIVE_MARGIN=0`
  (`ADAPTIVE=0` stops Klipper recalculating it). Snorca's start G-code always meshes the full bed (11×11).
- **Z-hop type:** Spiral Lift. **Z-hop only on:** Top Only. Set on all 4 extruders (standard nozzle variant).
  Height 0.4 mm and travel angle 3° are the defaults.
- **Machine limits, Z accel:** 200 (only extruder 1 so far; extruders 2–4 still 500). Time estimate only.

### Filament

- **"Snapmaker PLA SnapSpeed @U1 - Copy":** pressure advance enabled (0.02, inherited). Removed the inherited Z-hop
  height/type overrides (it forced Slope Lift), so the printer's Spiral Lift applies. Retraction 1.2 mm is inherited.
- **"Qidi PETG @U1 0.4 nozzle - Copy"** (inherits "Generic PETG @U1 0.4 nozzle"): pressure advance 0.054,
  flow 0.95, 250 °C.

### Per print

- Prime tower: rib walls (default) with the **wall filament set to the print's primary material**, so the walls
  don't alternate between PLA and PETG (they bond poorly).

## Decisions (deliberately not changed)

- **Purge:** Snapmaker's stock purge, not KAMP `LINE_PURGE`. It's tool-aware (`SM_PRINT_PREEXTRUDE_FILAMENT` per
  head, plus a 100 mm line at the front edge), and the line is already far from the part.
- **No per-print flow calibration.** Fixed pressure advance from the Orca filament profiles instead. `PRINT_START`
  loads the last calibrated values (`config/snapmaker/flow_calibrator.json`) but Orca's `SET_PRESSURE_ADVANCE`
  overrides them at each filament start.
- **Timelapse on every print** (wanted).
- **Tool change time 5 s** in the slicer. It only affects the time estimate; 5 matched reality.

## Open items

- **PETG part fan.** "Generic PETG @U1" turns the part fan on: 0–40% for layers under 20 s, and 100% for bridges
  and overhangs of 95% and up. To make PETG fan-free: fan max 0, and turn off forced cooling for overhangs/bridges
  (or keep ~30–50% there only). "SUNLU PETG @System" also runs the fan, if it's ever used on the U1.
- **Prime tower brim** is 0 (changed from the system default) — add one (Auto, or 3–5 mm) if towers tip over.
- Set Z accel 200 for extruders 2–4 in Orca's machine limits.
- Confirm the clean-break hook removes the end-of-print bead.

## Verify

```sh
# Klipper ready, no config warnings, overrides and hook loaded
curl -s 'http://PRINTER_IP:7125/printer/objects/query?webhooks=state&configfile=warnings,config' | python3 -c '
import json,sys; s=json.load(sys.stdin)["result"]["status"]; c=s["configfile"]
print(s["webhooks"]["state"], c["warnings"], c["config"]["printer"]["max_z_accel"], c["config"]["printer"]["max_z_velocity"],
      "gcode_macro _PRINT_END_10_CLEAN_BREAK" in c["config"])'
```

- In the Fluidd console, `SET_MAX_Z_ACCEL` / `SET_MAX_Z_VELOCITY` with no argument print the current values.
- After an Orca print, `moonraker.log` should have no `Unknown command`, `does not do auto-leveling` or
  `[timelapse] cannot start` lines, and the mesh should have probed only the print area.

## Notes

- Klipper's live log is `/oem/klippylogs/klippy.log`. `/userdata/logs/klippy.log` stopped updating on Nov 12.
  G-code responses (console messages) are in `/userdata/logs/moonraker.log`.
- Runtime Z limits: `SET_MAX_Z_ACCEL A=<mm/s²>`, `SET_MAX_Z_VELOCITY V=<mm/s>` (Snapmaker additions).
- Paxx hooks: `_PRINT_START_*` runs after `PRINT_START`, which is the first line of the start G-code (before
  homing and meshing). `_PRINT_END_*` and `_CANCEL_PRINT_*` run at the start of those macros. Order is
  alphabetical, so use numeric prefixes.
- The slicer's "aux fan" (`M106 P2`) is the cavity (chamber) fan. With PLA in a job it runs only while the PLA
  head prints and is off before the PETG head resumes.
