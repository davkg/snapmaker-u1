# Obico for the Snapmaker U1 (runs on the NAS)

AI print-failure detection for the U1 via [moonraker-obico](https://github.com/TheSpaghettiDetective/moonraker-obico),
linked to the self-hosted Obico server (`http://NAS_IP:3334`, Unraid container `obico`).

**Nothing is installed on the printer.** moonraker-obico runs as a second Unraid container
(`moonraker-obico`) next to the Obico server, using the official image, and talks to the
printer over the LAN:

```
Obico server (NAS:3334) <-- moonraker-obico (NAS container) --> printer Moonraker PRINTER_IP:7125
                                                             --> printer camera http://PRINTER_IP/webcam/snapshot.jpg
```

## Why off-printer

The U1 (stock + paxx extended firmware) resets its root filesystem on every boot. The only
way to auto-start anything on the printer is `/oem/.debug` (persist the overlay), which is
what Tareku99's installer relies on. On this printer that broke Wi-Fi auto-join after reboot.
See [`../FIRMWARE-NOTES.md`](../FIRMWARE-NOTES.md). Running the agent on the NAS avoids all of it:

- Printer stays stock: no files, no init scripts, no `/oem/.debug`. Survives reboots and
  firmware updates by construction.
- `printer.cfg` stays untouched. On-printer, moonraker-obico appends
  `[include moonraker_obico_macros.cfg]` and symlinks that file into its install dir.
  Remove the install and Klipper fails to start. In the container that script targets a
  path that doesn't exist and exits 1 (logged as a warning), so nothing changes.
- No extra RAM/CPU on the printer next to Klipper.
- If the NAS is down, the Obico server is down too, so this adds no new dependency.

Moonraker allows the NAS without an API key: the stock `[authorization] trusted_clients`
includes `192.0.0.0/8`. The printer has a DHCP reservation, so its address doesn't change.

## Files

| Repo | On the NAS |
|---|---|
| [`unraid/my-moonraker-obico.xml`](unraid/my-moonraker-obico.xml) | `/boot/config/plugins/dockerMan/templates-user/my-moonraker-obico.xml` |
| [`moonraker-obico.cfg.template`](moonraker-obico.cfg.template) | `/mnt/user/appdata/moonraker-obico/config/moonraker-obico.cfg` (+ `auth_token`, not in git) |
| | `/mnt/user/appdata/moonraker-obico/logs/moonraker-obico.log` |

Image: `ghcr.io/thespaghettidetective/moonraker-obico:v2.2.4` (pinned). Container runs as
uid 1000, so the appdata dirs must be owned by `1000`. Autostart: listed in
`/var/lib/docker/unraid-autostart` (the Unraid Docker tab toggle).

## Setup from scratch

```sh
D=/mnt/user/appdata/moonraker-obico
ssh nas "mkdir -p $D/config $D/logs"
ssh nas "cat > $D/config/moonraker-obico.cfg" < moonraker-obico.cfg.template
ssh nas "cat > /boot/config/plugins/dockerMan/templates-user/my-moonraker-obico.xml" < unraid/my-moonraker-obico.xml
ssh nas "chown -R 1000:1000 $D && chmod 600 $D/config/moonraker-obico.cfg"

# Link (interactive): get a 6-digit code for a Klipper printer in the Obico web UI first.
ssh -t nas "docker run --rm -it -v $D/config:/opt/printer_data/config \
  --entrypoint /opt/venv/bin/python ghcr.io/thespaghettidetective/moonraker-obico:v2.2.4 \
  -m moonraker_obico.link -c /opt/printer_data/config/moonraker-obico.cfg"
```

Then in Unraid: Docker tab, then **Add Container**, then template **moonraker-obico**, then
**Apply**, and turn on autostart. The current container was created with the equivalent
`docker run` (same name, volumes and `net.unraid.docker.managed=dockerman` label), so
**Edit** in the Docker tab works from the template.

To upgrade: change the tag in the template (and here), then Edit, then Apply in Unraid.

## Checking it

```sh
ssh nas 'tail -20 /mnt/user/appdata/moonraker-obico/logs/moonraker-obico.log'
```

Healthy startup: `connection is open`, `Klippy ready`, `Linked printer: ...`,
`state change: Offline -> Operational`. Expected warnings:

- `ensure_include_cfgs.sh ... exited with 1`: the printer.cfg macro include is skipped (intended).
- `OBICO_LINK_STATUS not configured as a macro`: follows from the above. Optional macro.
- `No ffmpeg found, or ffmpeg does NOT support h264_omx...`: no hardware encoder on the NAS.
- `Can not find nozzle camera. First Layer AI disabled.`

## Webcam

AI detection uses snapshots: `JpegPoster` posts one frame every 10 s while printing when the
Obico app is open or detection is active, otherwise every 120 s, and nothing when idle.
`disable_video_streaming = True` keeps it that way. The image ships Janus, so live video
would otherwise relay the printer's 1080p MJPEG stream over Wi-Fi to the NAS. To try live
video, set it to `False` and restart the container.

## Known behavior

- The printer's own spaghetti detection is off on the touchscreen, so Obico is the only one that
  pauses for spaghetti (Obico's is more accurate).
- Printer off or Moonraker restarting: the agent shows the printer offline and reconnects
  on its own (moonraker-obico retries with backoff, up to a 120 s watchdog).
- The printer's IP must not change (DHCP reservation on the router).
