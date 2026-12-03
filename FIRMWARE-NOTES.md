# Snapmaker U1 + paxx extended firmware: how it behaves

Notes on how the U1 and the [paxx extended firmware](https://github.com/paxx12-snapmaker-u1/SnapmakerU1-Extended-Firmware)
behave, as they matter for running anything custom on the printer. Verified on the
printer in Nov 2026.

- Access: `ssh root@PRINTER_IP`, password `snapmaker` (dropbear). Password auth
  fails intermittently (about 1 in 3 tries); just retry.
- OS: Buildroot, aarch64, glibc 2.38, Python 3.11, ~1 GB RAM, no swap. BusyBox userland
  with real `bash` and GNU coreutils. BusyBox `start-stop-daemon` can't `chdir` or set env.
- Projects: [`obico/`](obico/README.md) for Obico AI failure detection.
- Config and slicer customizations: [`CUSTOMIZATIONS.md`](CUSTOMIZATIONS.md) (files in [`klipper/`](klipper/)).

## What survives what

| Location | Reboot | Firmware update | Notes |
|---|---|---|---|
| `/` (rootfs: `/etc`, `/home/lava/moonraker`, `/usr`, ...) | only with `/oem/.debug` | **wiped** | overlayfs, writes go to `/oem/overlay/upper` |
| `/oem/.debug` itself | yes | **deleted** | |
| `/home/lava/printer_data` (`-> /oem/printer_data`) | yes | yes | config, database, app state |
| `/home/lava/printer_data/logs` (`-> /userdata/logs`) | yes | yes | shown in Fluidd |
| `/userdata` (27 GB, ext4) | yes | yes | gcodes, logs, our installs |
| `/oem/apps` | yes | yes | paxx `extended-pkg` installs (tailscale, octoeverywhere, ...) |
| `/tmp`, `/run` | no | no | tmpfs |

How it works: `/etc/init.d/S01aoverlayfs` mounts `/` as an overlay with the writable layer
in `/oem/overlay/upper`, and runs `rm -rf /oem/overlay/*` at boot unless `/oem/.debug`
exists. A firmware update removes the persisted layer and the flag. Paxx documents this in
[Data Persistence](https://github.com/paxx12-snapmaker-u1/SnapmakerU1-Extended-Firmware/blob/main/docs/data_persistence.md).

Consequences:

- There is no user-owned boot hook in persistent storage. Init scripts
  (`/etc/init.d`), service hooks (`/etc/hooks/{klipper,moonraker,lmd}.d/*.sh`), Moonraker
  components and Klipper extras all live in the rootfs. Anything custom that starts at
  boot needs `/oem/.debug` and has to be put back after every firmware update.
- **Avoid `/oem/.debug` on this printer.** With it set (Nov 2026), Wi-Fi did not auto-join
  after reboot on two consecutive boots. The touchscreen app opened Wi-Fi but never
  scanned (`/userdata/logs/gui.log`), and the screen looked different from a normal boot.
  It came back only after a manual login on the screen. Removing the flag and rebooting
  restored normal auto-join (~20 s after boot). The overlay persists runtime files the
  firmware expects to regenerate (`/etc/wpa_supplicant.conf`, `/var/db/dhcpcd`, the
  dropbear host key, ...). Removing the flag also gives the printer a new SSH host key
  (`ssh-keygen -R PRINTER_IP`).
- Paxx's own integrations avoid this because they ship inside the firmware image: the
  init script is in the image, the app is downloaded to `/oem/apps/<name>` by
  `extended-pkg`, and state goes in `printer_data`. Truly durable custom services would
  need either a custom firmware build ([mods](https://github.com/paxx12-snapmaker-u1/SnapmakerU1-Extended-Firmware/blob/main/docs/mods.md))
  or an upstream PR to paxx.
- The only things persisted *and* read automatically are config includes:
  `printer_data/config/extended/klipper/*.cfg` and `.../extended/moonraker/*.cfg`.
  Neither can run a program: there's no `gcode_shell_command`, and Moonraker components
  must sit in the rootfs. A Moonraker include that names a missing component is a
  boot-time liability after a firmware update.
- Moonraker's API (`:7125`) and the camera (`/webcam/snapshot.jpg`) are reachable from the
  LAN without an API key (stock `trusted_clients` includes `192.0.0.0/8`). So the cleanest
  way to add an agent is to run it **off the printer** and point it at the printer, as
  [`obico/`](obico/README.md) does on the NAS.

## Memory cgroups

Services run in cgroup v2 groups with memory caps (`/sys/fs/cgroup/...`):

| cgroup | memory.max | members |
|---|---|---|
| `rt` | max | klipper |
| `apps` | 625 MB | moonraker, nginx, GUI (`S61moonraker` joins it itself) |
| `ext/firmware-config` | **48 MB** | firmware-config web UI **and dropbear, so every SSH session** |
| `ext/actions` | max | for package installs |
| `ext/<service>` | per service | paxx extras via `limits_enter <name> <max>` |

- An SSH shell inherits the 48 MB cap. `pip install` gets OOM-killed (SIGKILL), which
  `python3 -m venv` reports as `ensurepip ... returned non-zero exit status 1`. Check with
  `dmesg | grep -i "out of memory"`. To escape:
  `. /usr/local/sbin/limits-helper.sh; limits_enter actions max` (what `extended-pkg` does).
- `limits_enter <name> <max>` creates/joins `ext/<name>` and also exports
  `PYTHONMALLOC=malloc MALLOC_ARENA_MAX=1 ...` so Python returns freed memory to the OS.

## Other gotchas

- Root's umask is `077`. Files root writes for Moonraker/Klipper (which run as `lava`)
  come out `-rw------- root` and Moonraker refuses to start if it can't read/write a
  config include. Use `umask 022` and `chown lava:lava`.
- `pkill -f <pattern>` over `ssh host '...'` also matches the remote shell, whose
  command line contains the pattern. Match an exact argv element via `/proc/*/cmdline`.
- Klipper agents installed *on* the printer may edit `printer.cfg`. moonraker-obico appends
  `[include moonraker_obico_macros.cfg]` (a symlink into its install dir). Deleting the
  install then leaves a dangling include and Klipper fails with a config error. The stock
  `printer.cfg` to compare against is `/home/lava/origin_printer_data/config/printer.cfg`.
- Moonraker sends `server:klippy_ready` on every Klippy (re)connect (`RESTART`,
  `FIRMWARE_RESTART`, error recovery), not just once per boot.
- Camera (paxx `internal: paxx12`): `http://127.0.0.1/webcam/snapshot.jpg` (single JPEG)
  and `/webcam/stream.mjpg` (MJPEG) via nginx. `/snapshot.jpg` returns the web UI's HTML
  with a 200, so don't use it as a health check.
