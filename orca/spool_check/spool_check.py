# /// script
# requires-python = ">=3.12"
# dependencies = []
#
# [tool.orcaslicer.plugin]
# name = "Spool Check"
# description = "Stops an upload to the Snapmaker U1 when a head the print uses is empty or has no Spoolman spool assigned. Also warns right after slicing."
# author = "davkg"
# version = "1.2.0"
# ///
"""Spool Check: an OrcaSlicer (2.5+) plugin for the Snapmaker U1 with paxx SpoolLink.

After slicing: a notification if a head the plate uses has no filament loaded
or no Spoolman spool assigned.
On upload: checks again and fails the upload with the same message, so the
print can't start. Fix it and send again; no need to re-slice.

Only a confirmed problem blocks. If the check itself can't run (printer
off, unexpected reply), the upload goes ahead and the reason is logged.

The printer's address comes from the printer preset (the one uploads go to).
Setup: see CUSTOMIZATIONS.md.
"""

import http.client
import json
from urllib.parse import urlsplit

import orca

PRINTER_MODEL = "Snapmaker U1"
TIMEOUT = 3  # seconds

# Which filament prints what, per region (1-based filament numbers)
WALLS = ("outer_wall_filament_id", "inner_wall_filament_id")
FILLS = ("sparse_infill_filament_id", "internal_solid_filament_id",
         "top_surface_filament_id", "bottom_surface_filament_id")


def read_heads(print_host):
    """(spool ID, filament loaded) of each head. Spool ID 0: none assigned.

    print_host is the printer preset's address: "host", "host:port" or a URL.
    """
    url = urlsplit(print_host if "://" in print_host else f"http://{print_host}")
    if url.scheme != "http" or not url.hostname:
        raise RuntimeError("the printer preset has no usable http address")
    conn = http.client.HTTPConnection(url.hostname, url.port or 80, timeout=TIMEOUT)
    try:
        conn.request("GET", "/printer/objects/query?print_task_config=filament_spool_id,filament_exist")
        reply = conn.getresponse()
        body = reply.read()
        if reply.status != 200:
            raise RuntimeError(f"Moonraker answered HTTP {reply.status}")
    finally:
        conn.close()
    status = json.loads(body)["result"]["status"]["print_task_config"]
    ids, loaded = status["filament_spool_id"], status["filament_exist"]
    if not ids or len(ids) != len(loaded):
        raise RuntimeError("the printer reported no usable list of heads")
    return list(zip(ids, loaded))


def filaments_in_gcode(path):
    """Filaments the file uses, from the header's "; filament: 2,1" line."""
    with open(path, encoding="utf-8", errors="replace") as gcode:
        for line in gcode:
            if line.startswith("; filament:"):
                return {int(n) for n in line.split(":", 1)[1].split(",") if n.strip()}
            if line.startswith("; HEADER_BLOCK_END"):
                break
    raise RuntimeError("no filament list in the G-code header")


def filaments_in_print(print_):
    """Filaments a sliced plate uses, before there is any G-code.

    Doesn't see filament changes added at a layer in the preview; the check on
    upload reads the G-code, so it does.
    """
    used = set()

    def add(source, keys):
        for key in keys:
            number = int(source.config_value(key) or 0)
            if number > 0:  # 0: same filament as the object
                used.add(number)

    for obj in print_.objects():
        seen = set()
        for layer in obj.layers():
            for index, region in enumerate(layer.regions()):
                for keys, extrusions in ((WALLS, region.perimeters), (FILLS, region.fills)):
                    if (index, keys) not in seen and extrusions.size():
                        seen.add((index, keys))
                        add(region, keys)
        if obj.support_layers():
            add(obj, ("support_filament", "support_interface_filament"))
    return used


def find_problems(filaments, heads, types):
    """What's wrong with the used heads, "" if nothing. Filament N prints on head N."""
    empty, unassigned = [], []
    for number in sorted(filaments):
        if number > len(heads):
            continue
        spool_id, loaded = heads[number - 1]
        kind = types[number - 1].strip().strip('"') if number <= len(types) else ""
        name = f"Head {number} ({kind})" if kind else f"Head {number}"
        if not loaded:
            empty.append(name)
        elif not spool_id:
            unassigned.append(name)
    return " ".join(
        f"{' and '.join(names)} {'has' if len(names) == 1 else 'have'} {what}."
        for names, what in ((empty, "no filament loaded"),
                            (unassigned, "no Spoolman spool assigned")) if names)


class SpoolCheck(orca.slicing.SlicingPipelineCapabilityBase):
    def __init__(self):
        super().__init__()
        self.notice = None  # (level name, text) to show once slicing is done

    def get_name(self):
        return "Spool Check"

    def get_default_config(self):
        return {"block_upload": True}

    def blocks(self):
        return json.loads(self.get_config() or "{}").get("block_upload", True)

    def problems(self, ctx, filaments):
        types = (ctx.config_value("filament_type") or "").split(";")
        host = (ctx.config_value("print_host") or "").strip().strip('"')
        return find_problems(filaments, read_heads(host), types)

    def execute(self, ctx):
        # Runs on the slicing thread, where orca.host.ui must not be called
        step = orca.slicing.Step
        if ctx.step not in (step.psSkirtBrim, step.psGCodePostProcess):
            return orca.ExecutionResult.success()
        if (ctx.config_value("printer_model") or "").strip('"') != PRINTER_MODEL:
            return orca.ExecutionResult.success()
        if ctx.step == step.psSkirtBrim:
            return self.after_slicing(ctx)
        if ctx.host == "File":  # saved to disk, not sent to a printer
            return orca.ExecutionResult.success()
        return self.before_upload(ctx)

    def after_slicing(self, ctx):
        self.notice = None
        try:
            problems = self.problems(ctx, filaments_in_print(ctx.print))
        except Exception as exc:
            self.notice = ("RegularNotificationLevel", f"Spool Check couldn't check the heads: {exc}")
            return orca.ExecutionResult.success(f"not checked: {exc!r}")
        if problems:
            self.notice = ("WarningNotificationLevel", f"{problems} Fix this before you print.")
        return orca.ExecutionResult.success(problems or "all heads ready")

    def before_upload(self, ctx):
        try:
            problems = self.problems(ctx, filaments_in_gcode(ctx.gcode_path))
            block = self.blocks()
        except Exception as exc:
            return orca.ExecutionResult.success(f"not checked: {exc!r}")
        if problems and block:
            return orca.ExecutionResult.failure(
                orca.PluginResult.RecoverableError,
                f"{problems}\nNothing was sent to the printer. Fix this, then send again.")
        return orca.ExecutionResult.success(problems or "all heads ready")

    def on_lifecycle_event(self, event, ctx):
        # Fired on the UI thread
        if event != orca.LifecycleEvent.SlicingJobComplete:
            return
        notice, self.notice = self.notice, None
        if notice and ctx.code == orca.LifecycleEvtCode.Ok:
            ui = orca.host.ui
            ui.push_notification(getattr(ui.NotificationLevel, notice[0]), notice[1])


@orca.plugin
class SpoolCheckPlugin(orca.base):
    def register_capabilities(self):
        # Presets can't be read yet here, so OrcaSlicer asks for network access
        # to the printer on the first slice instead
        orca.register_capability(SpoolCheck)
