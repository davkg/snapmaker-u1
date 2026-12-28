# Snapmaker U1 customizations

My config tweaks, fixes and notes for a Snapmaker U1 running the
[paxx extended firmware](https://github.com/paxx12-snapmaker-u1/SnapmakerU1-Extended-Firmware)
(`2.1.2-paxx12-25`). This is a personal setup, shared in case it helps someone else. Read before copying: spool IDs and slicer preset
names are mine, and `PRINTER_IP` / `NAS_IP` in the files stand for your printer's and NAS's addresses.

**`printer.cfg` stays stock.** Every Klipper change is its own file in `printer_data/config/extended/klipper/`.
`printer.cfg` includes those files last, and firmware updates leave them alone. Nothing is installed on the printer,
and `/oem/.debug` stays off.

## What's here

### Klipper ([`klipper/`](klipper/))

| File | What it does |
|---|---|
| [`04_print_end_clean_break.cfg`](klipper/04_print_end_clean_break.cfg) | **Clean break at print end and cancel**, as paxx `_PRINT_END_*` / `_CANCEL_PRINT_*` hooks. Starts cooling the nozzle, lifts and retracts, then snaps the string with a fast travel. At print end it also docks the head right away, like a tool change. Gets rid of the PETG string and ooze that stock `PRINT_END` leaves on top of the part. The `04_` prefix matters: it has to load before paxx's `05_pushraker.cfg` (push notifications), which otherwise lifts the hot nozzle straight up first. |
| [`10_printer_overrides.cfg`](klipper/10_printer_overrides.cfg) | Quieter Z-hops: `max_z_accel` 200 (stock 500) gets rid of the thump on every Z-hop. Also `max_z_velocity` 20 (stock 30). Probing is unaffected. |
| [`30_pressure_advance_smoothing.cfg`](klipper/30_pressure_advance_smoothing.cfg) | `pressure_advance_smooth_time` 0.02 s on all four extruders (Klipper default 0.04). |
| [`40_probe_samples_tolerance.cfg`](klipper/40_probe_samples_tolerance.cfg) | Bed mesh probe `samples_tolerance` 0.03 (stock 0.02), which fixes meshing failing with error 530. |
| [`50_nozzle_wipe_check.cfg`](klipper/50_nozzle_wipe_check.cfg) | **Logs a possible dirty nozzle** just before bed leveling: the second nozzle-wipe touch should read lower than the first. It can also cancel the print, but that is off for now because the reading is not reliable enough. Plastic on the nozzle gives an even mesh but a first layer that is too high. |

### RFID / Spoolman ([`openrfid/`](openrfid/))

- [`openrfid_user.cfg`](openrfid/openrfid_user.cfg): stops heads without an RFID tag from losing their filament
  info and Spoolman spool on every boot and Klipper restart. Turns off OpenRFID's `not_present_exporter`.

### Fluidd

- [`fluidd-theme/custom.css`](fluidd-theme/custom.css): gives the camera card its 16:9 size before the stream
  connects, so the dashboard doesn't jump.
- [`fluidd-webcam-keepalive.user.js`](fluidd-webcam-keepalive.user.js): a userscript (Violentmonkey /
  Tampermonkey) that keeps the webcam stream open for 15 minutes after the Fluidd tab is hidden, so switching tabs
  doesn't force a new WebRTC connection. Set `@match` to your printer's address.

### OrcaSlicer ([`orca/`](orca/))

- [`change_filament_gcode.gcode`](orca/change_filament_gcode.gcode): fixes Orca's bundled U1 tool-change G-code in
  **by-object** prints. Orca applies an absolute height as a relative move, which runs past Z max once parts are
  ~134 mm tall. This is Snapmaker Orca's newer fixed version.
- Start G-code: `SET_PRINT_PREFERENCES BED_LEVEL=1 TIME_LAPSE_CAMERA=1 FORCE=1`. Orca's bundled commands don't exist
  on this firmware, so Orca jobs got no bed mesh and no timelapse. See [CUSTOMIZATIONS.md](CUSTOMIZATIONS.md#slicer-orcaslicer).
- [`spool_check.py`](orca/spool_check/spool_check.py): an OrcaSlicer 2.5+ plugin that **stops an upload when a head the
  print uses is empty or has no Spoolman spool assigned**, and warns right after slicing. See
  [CUSTOMIZATIONS.md](CUSTOMIZATIONS.md#spool-check-plugin--spool_checkpy-2026-12-25).
- Travel speed 300 mm/s (bundled 500) in the process presets: at 500 the travels were the loudest part of a print.

### Obico, run off the printer ([`obico/`](obico/README.md))

- AI failure detection with moonraker-obico running as a Docker container on an Unraid NAS and talking to the
  printer over the LAN. The printer stays stock: no installer, no `/oem/.debug`, and nothing added to `printer.cfg`.

### Printer settings (touchscreen)

- Spaghetti detection **off**, because Obico's is more accurate. Air Print Detection **on**: the filament feeders
  check that filament is actually moving, which should also catch a spool tangle. See [CUSTOMIZATIONS.md](CUSTOMIZATIONS.md#printer-settings-touchscreen).

## Docs

- **[CUSTOMIZATIONS.md](CUSTOMIZATIONS.md)**: every change in detail: why it was made, how it was tested, and how to
  restore and check it.
- **[FIRMWARE-NOTES.md](FIRMWARE-NOTES.md)**: how the U1 and paxx firmware behave: what survives a reboot or a
  firmware update, memory cgroups (SSH sessions are capped at 48 MB), and other gotchas.

## Installing a Klipper file

With the printer idle, copy it to `/home/lava/printer_data/config/extended/klipper/` (or upload it in Fluidd under
`extended/klipper/`). Then restart Klipper. Over SSH, run `umask 022` first and `chown lava:lava` the file afterwards,
because Klipper runs as `lava` and root's umask is 077.

One gotcha if you write your own paxx hooks: **don't put digits in macro names.** Klipper reads
`_PRINT_END_10_FOO` as the command `_PRINT_END_10`, so the hook never runs and the only sign is an
`Unknown command` line in the log.

No warranty: these changes move the toolhead. Read a macro before you run it on your printer.

## License

MIT for my own files, see [LICENSE](LICENSE). `openrfid/openrfid_user.cfg` (paxx, GPL-3.0) and
`orca/change_filament_gcode.gcode` (Snapmaker's Orca profile, AGPL-3.0) keep their original licenses.
