# Camera tuning

More natural looking photos from the U1's built-in camera, without the white outlines the stock sharpening draws around
edges. [`u1_camera_tuning.sh`](u1_camera_tuning.sh) runs on an Unraid NAS and reapplies the tuning after
each printer reboot.

**This is a compromise to keep `/oem/.debug` off.** With that flag on, the edits would simply stay on the printer and no
script would be needed. But the flag keeps *every* system change across reboots, including broken ones. With it off, each
boot starts from clean firmware files, so a reboot undoes any mistake. The price is a job on another machine, and stock
camera settings for the first few minutes after a reboot.

## What it changes

It edits the printer's own files, so no Snapmaker file is copied into this repo.

| Setting | Stock | Tuned |
|---|---|---|
| Sharpening strength (`sharp_ratio*`) | 1 | × 0.35 |
| Cap on strong edges (`hf_clip`, `hf_clip_neg`) | 1 | × 0.16 (removes the halos) |
| Smoothing before sharpening (`pbf_ratio`, `prefilter_sigma`) | 0.6–0.7, 1 | 0.35, 0.7 |
| Detail filter (`hfBilateralFilter_sigma`) | 1 | 0.5 |
| Auto brightness area (`AecGridWeight`) | whole picture | ignores the LED-lit front right corner of the plate |
| Auto brightness dead zone (`ToleranceIn`, `ToleranceOut`) | 10%, 15% | 2%, 4% |
| Brightness target (`DySetpoint`) | 1 | × 0.7 (protects the highlights) |
| Tone curve (`Gamma_curve`) | stock curve | brings the midtones back up, deeper shadows, soft roll-off near white |
| White balance (`wb_v32`) | automatic | fixed: red 1.509, blue 2.172 |
| Snapshot JPEG quality | 7 | 9 (about 170 kB → 500–600 kB) |

All but the JPEG quality are in `/etc/iqfiles/gc2053_default_JX8006.json` and affect the live view too. JPEG quality is in
`/etc/init.d/S99v4l2-mpp-mipi`. Denoising stays stock.

**The white balance is matched to one light setup:** chamber LED at 100% plus warm room light. Automatic turned everything
orange whenever the teal plate filled the picture. With other lighting (daylight, LED off or dimmed), colors will be off.
To match your own light, change `mwbGain` in the script: raise the first number for more red, the last for more blue, and
both together for less green.

**The brightness target and the tone curve belong together.** Changing only one makes the picture too dark or too bright.

## How it works

With `/oem/.debug` off, the printer resets `/etc` at every boot, and paxx has no setting for these, so:

1. Every 5 minutes the script asks Moonraker how long the printer has been up. If this boot is already done, it stops.
2. It waits until the printer is idle. It never touches the camera during a print.
3. It logs in, checks that the stock files are the ones it knows, makes the edits and restarts the camera. The live view
   drops for a few seconds.
4. It takes a test snapshot, and goes back to the stock files if that fails.

It sends an Unraid notification if a firmware update changed the files, if the tuning failed, or if it could not log in
for 30 minutes. The tuning is back within about 7 minutes of a reboot. A print started before that keeps the stock look
until it finishes.

## Install (Unraid, User Scripts plugin)

1. Add a script named `u1_camera_tuning` and paste in `u1_camera_tuning.sh`.
2. Next to it, in `/boot/config/plugins/user.scripts/scripts/u1_camera_tuning/`, create `u1.conf`:
   ```
   PRINTER_IP=PRINTER_IP
   PRINTER_PASSWORD=your-ssh-password
   ```
3. Set the schedule to custom, `*/5 * * * *`.

**After a firmware update** that changes the tuning file, check that the edits still make sense, then update `STOCK_MD5`
in the script. **To undo everything,** disable the schedule and reboot the printer.
