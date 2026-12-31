#!/bin/bash
# Reapply the U1 camera tuning after every printer reboot.
#
# The printer resets /etc at each boot, so the tuning cannot live there. Every few minutes this asks Moonraker
# how long the printer has been up, and only logs in over SSH once per boot. On the printer it edits the stock
# ISP tuning file, raises the snapshot JPEG quality and restarts the camera (live view drops for a few seconds).
#
# It never touches the camera during a print, does nothing if a firmware update changed the files it edits, and
# goes back to stock if the test snapshot fails. Undo: disable the schedule and reboot the printer.
#
# Runs on Unraid (User Scripts plugin). Settings are in u1.conf; see README.md.
# Env overrides (for testing): CONF, STATE, NOTIFY, FORCE=1 (check over SSH even if this boot is already done)
set -uo pipefail

CONF="${CONF:-/boot/config/plugins/user.scripts/scripts/u1_camera_tuning/u1.conf}"
STATE="${STATE:-/run/u1_camera_tuning/state}"
NOTIFY="${NOTIFY:-/usr/local/emhttp/webGui/scripts/notify}"
FORCE="${FORCE:-0}"
TAG=u1_camera_tuning
MIN_UPTIME=120          # seconds; let the printer finish starting
SSH_FAIL_ALERT=6        # failed runs in a row before notifying

log() { echo "$(date '+%F %T') $*"; logger -t "$TAG" -- "$*"; }
problem() { log "PROBLEM: $*"; "$NOTIFY" -e "Snapmaker U1" -s "Camera tuning not applied" -d "$*" -i warning; }

exec 9>"/var/lock/$TAG.lock"
flock -n 9 || exit 0

mkdir -p -m 700 "$(dirname "$STATE")"

PRINTER_IP="" PRINTER_PASSWORD=""
[ -r "$CONF" ] && . "$CONF"
[ -n "$PRINTER_IP" ] && [ -n "$PRINTER_PASSWORD" ] || { log "PRINTER_IP or PRINTER_PASSWORD missing in $CONF"; exit 1; }
API="http://$PRINTER_IP:7125"

# Printer off or still booting: try again on the next run.
up=$(curl -sf -m 5 "$API/machine/proc_stats" | jq -r '.result.system_uptime // empty | floor' 2>/dev/null)
[[ $up =~ ^[0-9]{1,10}$ ]] && [ "$up" -ge "$MIN_UPTIME" ] || exit 0
boot=$(( $(date +%s) - up ))

# State: boot time of the last boot that is dealt with, and SSH failures in a row.
done_boot=0 fails=0
[ -r "$STATE" ] && read -r done_boot fails < "$STATE"
[[ $done_boot =~ ^[0-9]{1,12}$ ]] || done_boot=0
[[ $fails =~ ^[0-9]{1,6}$ ]] || fails=0
diff=$(( boot - done_boot ))
[ "$FORCE" = 1 ] || [ "${diff#-}" -ge 60 ] || exit 0

idle() {
  curl -sf -m 5 "$API/printer/objects/query?print_stats=state&idle_timeout=state" 2>/dev/null |
    jq -e '.result.status | (.print_stats.state | IN("standby", "complete", "cancelled")) and .idle_timeout.state != "Printing"' >/dev/null 2>&1
}
idle || exit 0

# No sshpass on Unraid: ssh asks this helper for the password instead.
askpass=$(mktemp /tmp/u1askpass.XXXXXX) || exit 1
trap 'rm -f "$askpass"' EXIT
printf '#!/bin/sh\nprintf "%%s\\n" "$U1_PW"\n' > "$askpass"
chmod 700 "$askpass"

remote_script() { cat <<'REMOTE'
umask 022
D=/run/u1_camera_tuning     # /run is writable by root only, unlike /tmp
mkdir -p -m 700 $D
cat > $D/tune.py <<'PY'
"""Edit the stock ISP tuning: natural sharpening without halos, brightness, contrast, and a fixed white balance."""
import json
import sys

iq = json.load(open(sys.argv[1]))
isp = iq["main_scene"][0]["sub_scene"][0]["scene_isp32"]

# Auto brightness: ignore the LED-lit front right corner of the plate (15x15 zones, row by row), and settle within 2-4%
# of the target. Stock's 10-15% leaves the same scene brighter or darker depending on what came before.
ae = isp["ae_calib"]
for row in range(9, 15):
    for col in range(10, 15):
        ae["CommCtrl"]["AecGridWeight"][row * 15 + col] = 0
ae["LinearAeCtrl"]["ToleranceIn"] = 2
ae["LinearAeCtrl"]["ToleranceOut"] = 4

# Expose at 70% to protect the highlights. The tone curve below brings the midtones back to where they were.
setpoint = ae["LinearAeCtrl"]["DySetpoint"]
setpoint["DySetpoint"] = [round(v * 0.7, 2) for v in setpoint["DySetpoint"]]

# Tone curve: deeper shadows than stock for contrast, and a soft roll-off near white. It is matched to the 70% above, so
# change both together.
isp["agamma_calib_v11"]["GammaTuningPara"]["Gamma_curve"] = [
    0, 6, 12, 18, 24, 30, 35, 41, 47, 59, 71, 82, 93,
    115, 137, 158, 179, 221, 262, 301, 339, 414, 487, 559, 628, 762,
    889, 1013, 1130, 1355, 1563, 1761, 1928, 2214, 2433, 2626, 2806, 3118, 3374,
    3580, 3741, 3864, 3954, 4016, 4056, 4080, 4091, 4095, 4095,
]

# Automatic white balance turns everything orange when the teal plate fills the picture. These red and blue gains suit
# the chamber LED at 100% plus warm room light.
wb = isp["wb_v32"]
wb["control"]["mode"] = "CALIB_WB_MODE_MANUAL"
wb["manualPara"]["mode"] = "CALIB_MWB_MODE_WBGAIN"
wb["manualPara"]["cfg"]["mwbGain"] = [1.509, 1, 1, 2.172]                       # R, Gr, Gb, B

for setting in isp["sharp_v33"]["TuningPara"]["Setting"]:
    for iso in setting["Tuning_ISO"]:
        for key in ("sharp_ratio", "sharp_ratio_0", "sharp_ratio_1"):
            iso[key] = round(iso[key] * 0.35, 3)                                # sharpening strength 35%
        for key in ("hf_clip", "hf_clip_neg"):                                  # cap on strong edges: no halos
            iso["luma_para"][key] = [int(round(v * 0.16)) for v in iso["luma_para"][key]]
        iso["pbf_ratio"] = 0.35                                                 # half of stock's pre-smoothing
        sigma = iso["kernel_sigma"]
        for key in sigma:
            if key.startswith("GaussianFilter_sigma"):
                sigma[key] = 1
        sigma["prefilter_sigma"] = 0.7
        sigma["hfBilateralFilter_sigma"] = 0.5

json.dump(iq, open(sys.argv[2], "w"), separators=(",", ":"))
PY
cat > $D/run.sh <<'RUN'
# Exit codes: 0 applied, 10 already applied, 11 busy, 12 files changed by a firmware update, 13 failed, back to stock
D=/run/u1_camera_tuning
IQ=/etc/iqfiles/gc2053_default_JX8006.json
INIT=/etc/init.d/S99v4l2-mpp-mipi
AIQ=/etc/init.d/S40rkaiq_3A
STOCK_MD5=a0593ef4aade3868a95d3d5ba64da0b6
QUALITY=9
touched=0
restart_camera() {
  $INIT stop; $AIQ stop; sleep 0.5
  pidof rkaiq_3A_server && killall -9 rkaiq_3A_server
  rm -f /tmp/.rkaiq_3A
  $AIQ start; sleep 1.2
  $INIT start; sleep 6
}
running_quality() { for p in $(pidof capture-v4l2-raw-mpp); do tr '\0' ' ' < /proc/$p/cmdline; done | grep -c -- "--jpeg-quality $1 "; }
snapshot_ok() {
  set -- $(curl -s -m 5 -o $D/snap.jpg -w '%{http_code} %{size_download}' http://127.0.0.1/webcam/snapshot.jpg)
  rm -f $D/snap.jpg
  [ "$1" = 200 ] && [ "$2" -gt 5000 ] && pidof rkaiq_3A_server >/dev/null
}
finish() {
  code=$?
  if [ $touched = 1 ] && [ $code != 0 ]; then
    cat /overlay$IQ > $IQ; cat /overlay$INIT > $INIT
    restart_camera >/dev/null 2>&1
    snapshot_ok && echo "back on stock settings, camera works" || echo "back on stock settings, but the camera gives no snapshot"
    code=13
  fi
  echo "EXIT $code"
}
trap finish EXIT
trap 'exit 13' INT TERM HUP

# The untouched firmware files stay visible under /overlay.
if [ "$(md5sum < /overlay$IQ | cut -d' ' -f1)" != $STOCK_MD5 ]; then echo "the stock camera tuning file changed"; exit 12; fi
if [ "$(grep -c -- '--jpeg-quality 7 ' /overlay$INIT)" != 1 ]; then echo "the camera start script changed"; exit 12; fi
python3 -I $D/tune.py /overlay$IQ $D/tuned.json || { echo "could not edit the tuning file"; exit 12; }
sed "s/--jpeg-quality 7 /--jpeg-quality $QUALITY /" /overlay$INIT > $D/init
sh -n $D/init || exit 12
if cmp -s $D/tuned.json $IQ && cmp -s $D/init $INIT && [ "$(running_quality $QUALITY)" -ge 1 ]; then echo "already applied"; exit 10; fi

curl -s -m 5 'http://127.0.0.1:7125/printer/objects/query?print_stats=state' | grep -Eq '"state": *"(standby|complete|cancelled)"' || { echo "printer is busy"; exit 11; }
touched=1
cat $D/tuned.json > $IQ && cat $D/init > $INIT || exit 13
restart_camera >/dev/null 2>&1
snapshot_ok && [ "$(running_quality $QUALITY)" -ge 1 ] || { echo "test snapshot failed"; exit 13; }
echo "tuning and JPEG quality $QUALITY applied, test snapshot is fine"
RUN
# Detached, so a dropped connection cannot leave the camera half configured.
if [ ! -d $D/lock ]; then
  mkdir $D/lock && rm -f $D/log
  setsid sh -c "sh $D/run.sh; rmdir $D/lock" > $D/log 2>&1 < /dev/null &
fi
i=0
while [ $i -lt 45 ]; do grep -q '^EXIT ' $D/log 2>/dev/null && break; sleep 1; i=$((i + 1)); done
cat $D/log
REMOTE
}

out="" rc=255
for _ in 1 2 3 4 5 6; do    # the printer's SSH server refuses a good password now and then
  out=$(remote_script | U1_PW="$PRINTER_PASSWORD" SSH_ASKPASS="$askpass" SSH_ASKPASS_REQUIRE=force timeout 80 \
    ssh -o ConnectTimeout=8 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
        -o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1 "root@$PRINTER_IP" sh -s 2>/dev/null)
  rc=$?
  [ $rc = 255 ] || break
  sleep 2
done

code=$(sed -n 's/^EXIT \([0-9]*\).*/\1/p' <<< "$out" | tail -1)
# Plain characters only: this text ends up in the log and in the Unraid web UI.
msg=$(grep -v '^EXIT ' <<< "$out" | paste -sd ';' | sed 's/;/; /g' | tr -cd 'A-Za-z0-9 .,;:_/-' | cut -c1-300)

case "$code" in
  0)  log "Applied: $msg"; echo "$boot 0" > "$STATE" ;;
  10) log "Nothing to do: $msg"; echo "$boot 0" > "$STATE" ;;
  11) log "Waiting: $msg" ;;
  12) problem "A firmware update may have changed the camera files: $msg. The camera is on stock settings."; echo "$boot 0" > "$STATE" ;;
  13) problem "Tuning failed: $msg"; echo "$boot 0" > "$STATE" ;;
  *)  fails=$(( fails + 1 ))
      log "No result from the printer (ssh exit $rc), failure $fails in a row"
      [ "$fails" = "$SSH_FAIL_ALERT" ] && problem "Could not run the update on the printer $fails times in a row (ssh exit $rc). Check the password in u1.conf."
      echo "$done_boot $fails" > "$STATE" ;;
esac
exit 0
