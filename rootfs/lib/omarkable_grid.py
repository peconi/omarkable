"""omarkable_grid: the touch launcher and Settings screen behind the omarkable-grid command (GTK 3 with
gtk-layer-shell). The command, rootfs/bin/omarkable-grid, holds the usage and the per-tap client: it asks
the session's resident grid (--daemon) to show a page and imports this module only when none takes the
call (the daemon itself, a grid of its own, or nothing on screen yet). Python compiles a script whole at
every start but loads an imported module from its compiled bytecode (setup-chroot.sh compiles share/lib
where the product installs it), so a tap no longer compiles the whole UI (157 KB: 0.25 s on an A55 core,
more with the memory bus at its Low point on battery).
"""
import os
import shutil
import signal
import stat
import sys
import time

# The runtime paths the client (rootfs/bin/omarkable-grid) uses too: keep them the same in both files.
RUN = os.environ.get("XDG_RUNTIME_DIR", "/tmp")
PIDF = os.path.join(RUN, "omarkable-grid.pid")
PANEL_CTL = os.path.join(RUN, "omarkable-panel.ctl")


def panel_batch(arg):
    """Tells the panel bridge that a page is being built (`batch MS`) or is built (`batch end`), so its
    frames (the window, its content, the idle reflow) reach the panel as one update instead of two or
    three (docs/bridge.md, batch). Never blocks; with no bridge reading the FIFO it does nothing."""
    try:
        fd = os.open(PANEL_CTL, os.O_WRONLY | os.O_NONBLOCK)
    except OSError:
        return False
    try:
        os.write(fd, ("batch %s\n" % arg).encode())
        return True
    except OSError:
        return False
    finally:
        os.close(fd)
SOCK = os.path.join(RUN, "omarkable-grid.sock")


def artwork_role(mode, portrait):
    """The brand role the full-screen artwork shows (omarkable-brand file ROLE): the sleep screen, the mark
    with "Sleeping" hand-lettered under it, while the tablet sleeps; None for goodbye (power off), a blank
    white page: a tablet that is off shows nothing (the owner, 2026-12-29: "If shut down, system should be
    blank")."""
    if mode == "sleep":
        return "sleep_portrait" if portrait else "sleep_landscape"
    return None


# A dark wake (the network woke the tablet) keeps the Sleeping page and puts small icons in its top right
# corner (the owner, 2026-12-29: "Let it say sleeping but two icons on top right. One little WOL square icon
# for wake on lan. And to the left of it a user / network computer icon to indicate active ssh connection if
# any. That way it shows sleeping but we omarkablians know what they stand for."): `omarkable-grid sleep wol
# [ssh]`, left to right SLEEP_ICONS, each SLEEP_ICON_PX logical px (the 44 px artwork at scale 2, about a
# status bar glyph), no text.
SLEEP_ICONS = ("ssh", "wol")
SLEEP_ICON_PX = 22
SLEEP_ICON_GAP = 10
SLEEP_ICON_MARGIN = 24


def sleep_icons(msg):
    """The corner icons a sleep message asks for, in the order they stand ("sleep wol ssh" -> ("ssh", "wol"))."""
    words = msg.split()
    return tuple(n for n in SLEEP_ICONS if n in words[1:]) if words[:1] == ["sleep"] else ()


def takes_keyboard(mode):
    """Whether the grid's surface takes the keyboard in MODE. The artwork (sleep, goodbye) never does: the
    PIN lock sits under the sleep screen, and its watcher sends Escape to a layer surface that holds the
    keyboard, which closed the sleep screen two seconds into the sleep; keys then reach the lock."""
    return mode not in ("sleep", "goodbye")


def write_field_mark(path, ms, rect=None):
    """omarkable-gestures' mark for the Apps search line, which takes the focus by itself as the grid
    opens: the wall-clock ms written just before it does, and its rectangle once laid out ("MS" or
    "MS X,Y,W,H", logical output pixels). The on-screen keyboard then waits for a tap on that line;
    the Folio still types into it at once."""
    line = "%d" % ms if not rect else "%d %d,%d,%d,%d" % ((ms,) + tuple(int(v) for v in rect))
    tmp = "%s.%d" % (path, os.getpid())
    try:
        with open(tmp, "w") as f:
            f.write(line + "\n")
        os.replace(tmp, path)
        return True
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        return False


def widget_rect(widget, top):
    """WIDGET's (x, y, width, height) inside TOP, or None before it is laid out. PyGObject's Gtk 3
    override of translate_coordinates returns (x, y) or None; the bare call returns (ok, x, y)."""
    try:
        r = widget.translate_coordinates(top, 0, 0)
        a = widget.get_allocation()
    except (TypeError, ValueError, AttributeError):
        return None
    if not r:
        return None
    if len(r) == 3:
        if not r[0]:
            return None
        r = r[1:]
    if len(r) != 2 or a.width <= 1 or a.height <= 1:
        return None
    return (r[0], r[1], a.width, a.height)




import json  # noqa: E402
import re  # noqa: E402
import shlex  # noqa: E402
import subprocess  # noqa: E402
import threading  # noqa: E402

import warnings  # noqa: E402

warnings.filterwarnings("ignore", category=DeprecationWarning)  # PyGI renames (GioUnix, GLibUnix)
import gi  # noqa: E402
gi.require_version("Gdk", "3.0")
gi.require_version("Gtk", "3.0")
gi.require_version("GtkLayerShell", "0.1")
from gi.repository import Gdk, Gio, GLib, Gtk, GtkLayerShell, Pango  # noqa: E402

STATE_CONF = "/var/lib/omarkable/state/session.conf"
FL = "/sys/class/backlight/rm_frontlight"
GOODBYE_REFRESH_MS = 700   # power off: the blank page first, then one full refresh cleans what it left
GOODBYE_EXIT_MS = 4000     # ... and sway goes once that refresh's flash is over (about 2 s)
HOME = os.environ.get("HOME", "/home/omk")
OMARCHY_CHECK = os.path.join(HOME, ".local/state/omarkable/omarchy-check.json")  # Settings > Update's last Omarchy check
# Kept while the grid is on screen: omarkable-gestures then leaves the right edge to the scroll
# column (no wheel steps of its own, no workspace swipes under the grid).
GRID_SHOWN = os.path.join(RUN, "omarkable-grid.shown")
# Written once the sleep page is drawn over the whole output (omarkable-display waits for it, then has the
# bridge refresh the whole panel, then holds it for the sleep).
SLEEP_DRAWN = os.path.join(RUN, "omarkable-sleep-drawn")


def output_size():
    """The output's size in logical pixels (width, height), or None when GDK cannot say."""
    try:
        geo = Gdk.Display.get_default().get_monitor(0).get_geometry()
        return (geo.width, geo.height)
    except (AttributeError, TypeError):
        return None


def covers_output(width, height, size):
    """Whether a page of WIDTH x HEIGHT covers the whole output of SIZE (unknown size: assume it does)."""
    if not size:
        return width > 1 and height > 1
    return width >= size[0] and height >= size[1]
# The Apps search line's focus mark for omarkable-gestures (write_field_mark).
FIELD_MARK = os.path.join(RUN, "omarkable-grid.field")

# The scroll column of every scrolled page (the app grid, Settings): one narrow column
# directly under the page's close button, Up at its top, the scroll bar, Down at its bottom, so the
# page keeps the rest of the width ("You are taking 1/5 of the screen with buttons and scroll bar",
# the operator, 2026-12-25). Sizes in logical px unless named _MM.
PPMM = 229 / 25.4      # panel pixels per mm (229 ppi)
COL_MM = 6.6           # the column's width on the panel, the same at every Interface size
HEAD_EDGE = 12         # between the screen edge and the close button
HEAD_BTN = 64          # the close button (CSS .headbtn), 12 mm at Medium
COL_BTN_H = 64         # Up and Down are as tall as the close button
COL_GAP = 8            # between the page and the column
DEFAULT_SCALE = 1.75   # Interface size Medium (omarkable-display's default)


def scroll_column(scale):
    """(width, outer margin) of the scroll column in logical px at an output scale: COL_MM wide on
    the panel, centered under the close button (HEAD_BTN wide, HEAD_EDGE from the screen edge)."""
    try:
        s = float(scale)
    except (TypeError, ValueError):
        s = DEFAULT_SCALE
    if not 0.5 <= s <= 4:
        s = DEFAULT_SCALE
    w = min(HEAD_BTN, max(16, int(round(COL_MM * PPMM / s))))
    return w, HEAD_EDGE + (HEAD_BTN - w) // 2


# Settings' tabs, in order ("In settings we had general. Display. And we should have tab for network /
# WiFi maybe", the operator, 2026-12-25). USB got its own tab on 2026-12-26 ("the Drive mode and
# selecting drive size, needs a bit more explanation [...] I wonder if it should go into its own tab?").
# Bluetooth joined as a tab of its own ("We should have a dropdown for Bluetooth in the system menu, and
# as a tab in settings probably", the operator, 2026-12-26); in portrait the tabs take a line of
# their own under the title (build_settings). General comes first and Settings opens on it ("System
# settings, the tabs at the top should be: General, Display & power, Network, Bluetooth, USB", the
# operator, 2026-12-27); the battery item still opens Display & power, the Wi-Fi item Network.
# Update joined last, after USB (the operator, 2026-12-27: "In Settings -> Updates should be it's own tab
# after USB, call it Update. And it should have Omarkable section, showing what you now show on General,
# and Omarchy section, showing current status and options / buttons to check/run the main system
# software piece too").
SETTINGS_TABS = [("general", "General"), ("display", "Display & power"), ("network", "Network"),
                 ("bluetooth", "Bluetooth"), ("usb", "USB"), ("update", "Update")]
# Between the tab buttons and Settings' scrolled page, level with the scroll column's Up button: the
# page began flush under the tabs, so a scrolled row ran into them.
TAB_GAP = 10
WIFI_KEEP = 30         # s a network list is shown again without a new scan (a scan takes about 4 s)
WAKE_LAN_NOTE = "Wake the sleeping tablet from another computer over Wi-Fi. Uses a little more battery while asleep."
# Wake on LAN's sub-choice (omarkable-display wake-net-filter; omarkable-wakenet, omarkable-kernel patch 0009):
# value, button, the one short line under it.
WAKE_FILTER_CHOICES = (
    ("magic", "Magic packet (recommended)", "Magic packet: only a Wake-on-LAN packet (a router, an app) wakes it."),
    ("any", "Any network traffic", "Any network traffic: also any connection, such as SSH or an app's server."))
WAKE_FILTER_SWITCH = "/sys/module/iw61x_mlan/parameters/omk_wake_filters"
# The top of Settings > USB: what Drive, Drive size and Keep mean (docs/guide/usb.md).
USB_NOTE = ("Tap Drive to copy files from your computer to your tablet. Look for the USB drive named PAPERPRO on "
            "your computer. Drive size sets how much of your tablet's storage the drive uses. In Drive or "
            "reMarkable files, the tablet switches back to Network after 120 seconds unless you tap Keep.")


# Settings > USB > reMarkable library (apps/rmsync, docs/guide/remarkable-sync.md), from
# omarkable-rmsync status --json: whether the library is on this tablet (reMarkable files needs it),
# Sync now (the light sync window: the TUI, syncing first) and the quiet sync's Daily or Off.
RMSYNC_SYNC_ARGV = ["omarkable-rmsync", "open", "--sync"]


def rmsync_library_text(r):
    if not r.get("mirror_ready"):
        text = "Your reMarkable library is not on this tablet yet. Sync it first."
        if not r.get("paired"):
            text += " Sync now asks for a one-time code from my.remarkable.com first."
        return text
    import time
    n, last = r.get("documents", 0), r.get("last_sync") or 0
    text = "%s in the reMarkable folder (~/reMarkable), last synced %s." % (
        "1 document" if n == 1 else "%d documents" % n,
        time.strftime("%d %b %H:%M", time.localtime(last)) if last else "never")
    if r.get("errors"):
        text += " %d did not download; Sync now tries again." % r["errors"]
    return text


def rmsync_auto_text(auto):
    if auto == "daily":
        return ("Daily: once a day on Wi-Fi, and when the tablet starts if the last sync is older than a day; "
                "never on battery below 20 percent. It only downloads: nothing changes on your reMarkable.")
    return "Off: your library on this tablet changes only when you tap Sync now."


# Settings > USB with a drive (apps/usbmode, docs/guide/usb.md): what the size buttons and the two-tap
# confirmations say, from omarkable-usbmode status --json. The helper decides; these only word it.
def usb_size_label(mb):
    """8192 -> "8 GB", 64 -> "64 MB"."""
    return "%d GB" % (mb // 1024) if mb >= 1024 and mb % 1024 == 0 else "%d MB" % mb


def usb_up_to(mb):
    """The room for a drive, rounded down: 18432 -> "18 GB"."""
    return "%d GB" % (mb // 1024) if mb >= 1024 else "%d MB" % max(0, mb)


def usb_files_text(n, hidden=0):
    t = "1 file" if n == 1 else "%d files" % n
    return t + (" (%d hidden)" % hidden if hidden else "")


def usb_size_choices(u):
    """(mb, marked, tappable) per size for Change size: the drive's own size marked (shown even when it
    is not one of the sizes, as an older 64 MB drive) and not a choice; a size the drive can change to
    now is tappable, and so is a smaller one its files do not fit, so a tap can say why."""
    cur = u.get("drive", {}).get("size_mb", 0)
    out = [(s["mb"], s["mb"] == cur, s["mb"] != cur and bool(s.get("resize") or (s["mb"] < cur and s.get("fits") and not s.get("files_fit"))))
           for s in u.get("sizes", [])]
    if cur and cur not in [c[0] for c in out]:
        out.append((cur, True, False))
    return sorted(out)


def usb_resize_plan(u, mb):
    """(ok, text): what a change to mb does, or why it cannot be done (the files do not fit)."""
    d = u.get("drive", {})
    cur, used = d.get("size_mb", 0), d.get("used_mb") or 0
    files = usb_files_text(d.get("files") or 0, d.get("hidden") or 0)
    size = dict((s["mb"], s) for s in u.get("sizes", [])).get(mb, {})
    if mb < cur and not size.get("files_fit"):
        return False, ("Your files use %d MB, more than a %s drive holds. To shrink the drive, remove or move some "
                       "files in the Drive folder (~/Drive) first, or pick a larger size." % (used, usb_size_label(mb)))
    if not size.get("resize"):
        return False, "There is no room for a %s drive: up to %s fits." % (usb_size_label(mb), usb_up_to(u.get("room_mb", 0)))
    head = ("Grow the drive from %s to %s" if mb > cur else "Shrink the drive from %s to %s") % (usb_size_label(cur), usb_size_label(mb))
    tail = ("It uses %s more of your tablet's storage." % usb_size_label(mb - cur) if mb > cur else
            "This frees %s; your computer will see a %s drive." % (usb_size_label(cur - mb), usb_size_label(mb)))
    return True, ("%s: a new %s drive is made, your %s %s copied into it and checked, then the old drive is "
                  "deleted. %s" % (head, usb_size_label(mb), files, "is" if d.get("files") == 1 else "are", tail))


def usb_remove_text(u):
    d = u.get("drive", {})
    files = "its files" if d.get("files") is None else "its " + usb_files_text(d["files"], d.get("hidden") or 0)
    return ("Remove the %s drive and delete %s, the Drive folder (~/Drive) on your tablet. They cannot be recovered."
            % (usb_size_label(d.get("size_mb", 0)), files))


def usb_open_argv(path, which):
    """~/Drive in Omarchy's own file manager, started as omarchy-launch-files starts Folio; yazi in a
    terminal where Folio is missing."""
    if which("folio"):
        return ["uwsm-app", "--", "folio", path]
    if which("yazi"):
        return ["xdg-terminal-exec", "yazi", path]
    return ["xdg-open", path]


# Pages that are a Settings tab: the Wi-Fi status item opens Network, the battery item (light mode's
# status item; full mode's is upstream's own panel) Display & power, never the last tab used.
PAGE_TABS = (("wifi", "network"), ("power", "display"), ("bluetooth", "bluetooth"), ("usb", "usb"),
             ("general", "general"), ("update", "update"))


def page_route(msg, shown, tab):
    """What a call for page msg does while page `shown` is on screen (None: hidden) with Settings on
    tab `tab`: ("close", None) for the page on screen (a second tap closes it; the Wi-Fi page is
    Settings' Network tab, the power page its Display & power tab, and a settings call closes Settings
    on any tab), else ("show", the tab to open: network for wifi, display for power, None to keep
    Settings' last tab)."""
    t = dict(PAGE_TABS).get(msg)
    if t:
        return ("close", None) if shown == "settings" and tab == t else ("show", t)
    return ("close", None) if shown == msg else ("show", None)


def palm_row(state, conf):
    """Settings > General > Palm rejection as (current choice, note). omarkable-display's word
    first (the reMarkable key changes it), else the saved one, else Auto."""
    notes = {"auto": "Auto: touch pauses while the pen is near",
             "on": "On: touch is off, the pen and the keys work"}
    cur = state.get("palm") if state.get("palm") in notes else conf.get("OMK_PALM")
    cur = cur if cur in notes else "auto"
    if cur == "on":   # said plainly, so nobody wonders why a finger does nothing
        return cur, "Touch off (palm rejection On): tap the reMarkable key to switch"
    return cur, notes[cur] + ". The reMarkable key, tapped alone, switches it."


def palm_refresh(visible, mode, tab, shown, new):
    """`omarkable-grid palm NEW` (omarkable-display, after the reMarkable key or the command line
    changed palm rejection): redraw only an open Settings page on General whose Palm rejection row
    shows another choice; never a closed grid, another page or tab, or a change Settings made itself."""
    return bool(visible) and mode == "settings" and tab == "general" and shown in ("auto", "on") and new != shown


def usb_refresh(visible, mode, tab, busy):
    """`omarkable-grid usbmode` (omarkable-usbmode, after a terminal or the automatic return changed
    the USB mode, Keep or the drive): redraw only an open Settings page on USB, which reads the status
    again; never a closed grid, another page or tab, or while a tap on that page still runs the helper
    (busy: that tap's own redraw follows when it is done)."""
    return bool(visible) and mode == "settings" and tab == "usb" and not busy


def wake_lan_row(full, state, conf):
    """Settings > Network > Wake on LAN as (enabled, current choice, short note beside the buttons).
    Off by default (it costs battery while asleep). Full mode only: it arms Wi-Fi wake around
    omarkable's own sleep, and in light mode the reMarkable OS sleeps, so the row shows disabled."""
    if not full:
        return False, "off", "Needs full mode"
    cur = state.get("wake_net") or conf.get("OMK_WAKE_NET") or "off"
    if cur not in ("on", "off"):
        cur = "off"
    held = cur == "off" and str(state.get("wake_net_now", "")).startswith("held")
    return True, cur, "On for now: an agent holds the tablet awake" if held else ""


def wake_filter_switch():
    """Whether the running kernel has the wake filter list (omarkable-kernel v6.12.49-omk7 and later)."""
    return os.path.exists(WAKE_FILTER_SWITCH)


def wake_filter_row(full, state, conf, switch):
    """Settings > Network > Wake on LAN's sub-choice as (enabled, current choice, short note): magic (the
    default) or any. Full mode only, like the row above. A kernel without the switch wakes on any
    network connection whatever the choice, and the note says so."""
    if not full:
        return False, "magic", "Needs full mode"
    cur = state.get("wake_net_filter") or conf.get("OMK_WAKE_NET_FILTER") or "magic"
    if cur not in ("magic", "any"):
        cur = "magic"
    return True, cur, "" if switch else "This kernel wakes on any traffic: update the kernel"


# Settings > Bluetooth (apps/bluetooth, docs/guide/bluetooth.md): everything through omarkable-bt, which
# serves light mode (the reMarkable's bluetoothd, its driver loaded while the session runs) and full mode
# (this root's own BlueZ, the radio's rfkill switch that the bar's Bluetooth panel moves too).
BT_CLI = ["omarkable-bt", "--json"]
BT_SCAN = 12           # s a scan listens
BT_KEEP = 60           # s a scan's list is shown again without a new scan
BT_NOTE = ("Keyboards and mice. Put the device in pairing mode, tap Scan, then tap it. "
           "A keyboard shows a code to type on it.")


def bt_rows(devs):
    """Settings > Bluetooth's list from omarkable-bt's devices: the paired ones first (connected before
    the rest), then the named devices a scan heard, keyboards and mice first, strongest signal first;
    unnamed ones (beacons, lights) are left out. Each row: address, text, actions."""
    order = {"keyboard": 0, "mouse": 1, "gamepad": 2, "audio": 3}
    paired = sorted((d for d in devs if d.get("paired")),
                    key=lambda d: (not d.get("connected"), (d.get("name") or d.get("address", "")).lower()))
    near = sorted((d for d in devs if not d.get("paired") and d.get("name")),
                  key=lambda d: (order.get(d.get("kind"), 9), -(d["rssi"] if d.get("rssi") is not None else -999)))
    rows = []
    for d in paired:
        text = "%s   %s" % (d.get("name") or d.get("address", ""), d.get("kind", "other"))
        if d.get("connected"):
            text += "   connected"
        if d.get("battery") is not None:
            text += "   %d%%" % d["battery"]
        rows.append({"address": d.get("address", ""), "name": d.get("name", ""), "text": text,
                     "actions": ["disconnect" if d.get("connected") else "connect", "forget"]})
    for d in near:
        rows.append({"address": d.get("address", ""), "name": d["name"], "text": "%s   %s" % (d["name"], d.get("kind", "other")),
                     "actions": ["pair"]})
    return rows


# Settings > Network > Printers (apps/printing, docs/guide/printing.md): Open starts upstream's printer
# UI, Print Settings; driverless printers on the network need no setup there.
PRINTERS_UI = "/usr/bin/system-config-printer"


def printers_state(full, have_ui):
    """Settings > Network > Printers as (enabled, note). Full mode only, like Wake on LAN beside it:
    CUPS and avahi run as services of omarkable's own system, and light mode runs none beside the
    reMarkable OS."""
    if not full:
        return False, "Needs full mode"
    if not have_ui:
        return False, "Not installed"
    return True, "Looking for printers..."


def printers_found(rc, out):
    """The row's note from `lpstat -e`: CUPS's own queues plus the driverless printers on the network
    (IPP Everywhere, AirPrint), which every app's Print dialog lists by themselves."""
    n = len([ln for ln in out.splitlines() if ln.strip()]) if rc == 0 else 0
    return "No printers found" if n == 0 else "1 printer found" if n == 1 else "%d printers found" % n


# Settings > Network and Settings > Bluetooth: Omarchy 3's TUIs on the same iwd and BlueZ (apps/nettui,
# docs/app-integration.md), opened in a terminal by omarkable-nettui.
NETTUI = {"wifi": ("impala", "Wi-Fi TUI"), "bluetooth": ("bluetui", "Bluetooth TUI")}


def nettui_state(full, have):
    """A TUI row as (enabled, note): full mode only (light mode's Wi-Fi and Bluetooth are the reMarkable
    OS's, which impala and bluetui cannot reach), once the package is installed."""
    if not full:
        return False, "Needs full mode"
    if not have:
        return False, "Not installed"
    return True, "Same networks and devices as this page"



# --- Settings > Update: omarkable's updater (omarkable-update) and Omarchy's own update ---
# Update Omarchy runs upstream's own Update > Omarchy action word for word (omarchy-menu.jsonc
# "update.omarchy"): `omarchy update` in upstream's floating terminal, light like every terminal here.
OMARCHY_UPDATE_CMD = ["omarchy-launch-floating-terminal-with-presentation", "omarchy-update"]
OMARCHY_NOTE = ("Update Omarchy runs Omarchy's own update (the same as Omarchy menu > Update > Omarchy): Omarchy "
                "and every system package. It can take a while on the tablet, half an hour or more when many "
                "packages changed, so keep the tablet charging. It asks for your PIN if you set one.")
OMK_AUTO_NOTE = "Once a day, only a notice on the bar; nothing installs by itself."


def omk_update_status(run=None):
    """`omarkable-update status --json`: local files only, no network."""
    import json
    import subprocess
    run = run or subprocess.run
    try:
        return json.loads(run(["omarkable-update", "status", "--json"], capture_output=True, text=True,
                              timeout=5).stdout) or {}
    except (OSError, ValueError, TypeError, subprocess.SubprocessError):
        return {}


def omk_version_short(v):
    """The version users see: v1.0.870-f1c823b (-dirty) -> 1.0.870, the build number; anything else as
    it is. The whole string stays in the Details row."""
    import re
    m = re.match(r"v(\d+(?:\.\d+)+)-[0-9a-f]{7,40}(?:-dirty)?$", v or "")
    return m.group(1) if m else (v or "")


def omk_update_text(st):
    """The omarkable section's two lines from omk_update_status(): the version (omarkable 1.0.N) with
    its channel, and what the last check found."""
    last = (st.get("last_check") or "")[:16].replace("T", " ")
    res = st.get("last_result") or ""
    if not last:
        seen = "never checked"
    elif res == "available":
        avail = omk_version_short(st.get("available"))
        seen = "%s is available (checked %s UTC)" % (("omarkable " + avail) if avail else "a new version", last)
    elif res in ("current", "ahead"):
        seen = "up to date (checked %s UTC)" % last
    elif res == "private":
        seen = "GitHub asked for a login; push updates from a computer"
    elif res == "offline":
        seen = "no network at the last check (%s UTC)" % last
    else:
        seen = "the last check failed (%s UTC)" % last
    inst = omk_version_short(st.get("installed"))
    return "%s, channel %s" % (("omarkable " + inst) if inst else "version unknown", st.get("channel") or "main"), seen


def last_system_update(path="/var/log/pacman.log"):
    """When the last full system upgrade started (pacman's own log: `pacman -Syu`, which `omarchy update`
    runs), as local "YYYY-MM-DD HH:MM"; "" when the log has none."""
    import datetime
    import re
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError:
        return ""
    at = data.rfind(b"] [PACMAN] starting full system upgrade")
    if at < 0:
        return ""
    line = data[data.rfind(b"\n", 0, at) + 1:at].decode(errors="replace")
    m = re.match(r"\[(\d{4}-\d\d-\d\d)[T ](\d\d:\d\d)(:\d\d)?([+-]\d{4})?$", line)
    if not m:
        return ""
    if m.group(4):
        t = datetime.datetime.strptime(m.group(1) + " " + m.group(2) + m.group(4), "%Y-%m-%d %H:%M%z")
        return t.astimezone().strftime("%Y-%m-%d %H:%M")
    return m.group(1) + " " + m.group(2)


def omarchy_status(run=None, pacman_log="/var/log/pacman.log"):
    """The Omarchy section's status from upstream's own commands: `omarchy-version` (the installed
    omarchy package), `omarchy-version-channel` (the channel of the pacman configuration and mirror
    list) and the last full upgrade in pacman's log. Local only: no network."""
    import subprocess
    run = run or subprocess.run

    def out(argv):
        try:
            p = run(argv, capture_output=True, text=True, timeout=10)
            return (p.stdout or "").strip() if p.returncode == 0 else ""
        except (OSError, subprocess.SubprocessError):
            return ""
    return {"version": out(["omarchy-version"]), "channel": out(["omarchy-version-channel"]),
            "last_update": last_system_update(pacman_log)}


def omarchy_check(run=None, which=None, env=None):
    """Upstream's own check, `omarchy-update-available` (what Omarchy Shell's update indicator runs: exit 0
    with the updates, 1 up to date, 2 the check failed), then the count of waiting packages from
    pacman-contrib's `checkupdates` (the tool upstream's check uses; its database is already fresh by
    then), never a package change. Takes the network: run it off the GTK thread."""
    import datetime
    import os
    import shutil
    import subprocess
    run, which = run or subprocess.run, which or shutil.which
    env = dict(os.environ if env is None else env)
    env.setdefault("OMARCHY_PATH", "/usr/share/omarchy")  # upstream's check reads it (set -u)
    c = {"checked": datetime.datetime.now().strftime("%Y-%m-%d %H:%M"), "result": "failed", "omarchy": "",
         "pending": None}
    try:
        p = run(["omarchy-update-available"], capture_output=True, text=True, timeout=240, env=env)
        rc, lines = p.returncode, [ln.strip() for ln in (p.stdout or "").splitlines() if ln.strip()]
    except (OSError, subprocess.SubprocessError):
        rc, lines = 2, []
    if rc == 0:
        c["result"] = "available"
        c["omarchy"] = next((ln for ln in lines if ln.split()[0] in ("omarchy", "omarchy-dev")), "")
    elif rc == 1:
        c["result"] = "current"
    if which("checkupdates"):
        try:
            p = run(["checkupdates", "--nocolor"], capture_output=True, text=True, timeout=240, env=env)
            if p.returncode == 0:
                c["pending"] = len([ln for ln in (p.stdout or "").splitlines() if ln.strip()])
            elif p.returncode == 2:
                c["pending"] = 0
        except (OSError, subprocess.SubprocessError):
            pass
    return c


def omarchy_check_text(c):
    """One line for the Omarchy section's Last check."""
    if not c or not c.get("checked"):
        return "never checked"
    res = c.get("result")
    if res == "available":
        text = (c.get("omarchy") + " is available") if c.get("omarchy") else "updates are waiting"
    elif res == "current":
        text = "Omarchy is up to date"
    else:
        text = "the check failed (no network?)"
    n = c.get("pending")
    if res != "failed" and n is not None:
        text += ", " + ("no package updates" if n == 0 else "1 package to update" if n == 1 else
                        "%d packages to update" % n)
    return "%s (checked %s)" % (text, c["checked"])


def g(cp):
    return chr(cp)


# Nerd Font glyphs (Material Design range), monochrome: crisp on e-ink in every refresh mode.
GL = {
    "terminal": g(0xF018D), "omawrite": g(0xF06D3), "koreader": g(0xF05DA), "xournalpp": g(0xF0F49),
    "web": g(0xF059F), "password": g(0xF0BC4), "files": g(0xF024B), "mail": g(0xF01EE), "localsend": g(0xF0497),
    "settings": g(0xF0493), "nvim": "\uf36f", "vim": "\ue62b", "pdf": g(0xF0226),
    "btop": g(0xF029A), "vpn": g(0xF0582), "app": g(0xF08C6), "close": g(0xF0156), "back": g(0xF004D),
    "wifi": [g(0xF091F), g(0xF0922), g(0xF0925), g(0xF0928)], "wifi_off": g(0xF092D), "lock": g(0xF033E),
    "light": g(0xF00DF), "power": g(0xF0425), "exit": g(0xF0206), "refresh": g(0xF0450), "bluetooth": g(0xF00AF),
    "camera": g(0xF0100), "keyboard": g(0xF030C), "palette": g(0xF03D8), "hand": g(0xF0E47),
    "command": g(0xF0633), "check": g(0xF012C), "search": g(0xF0349), "bar": g(0xF10AC),
    "reboot": g(0xF0709), "key": g(0xF0306), "info": g(0xF02FC), "help": g(0xF0625), "cloud": g(0xF063F),
    "up": g(0xF0143), "down": g(0xF0140),
}
# Messengers (apps/signal, apps/whatsapp, apps/discord): Nerd Fonts has no Signal mark, so a locked message
# bubble; WhatsApp and Discord (md-discord) have their own marks.
GL.update({"signal": g(0xF0FCC), "whatsapp": g(0xF05A3), "discord": g(0xF066F)})
GL.update({"doom": g(0xF068C)})  # DOOM (apps/doom): the skull, Material Design's skull
GL.update({"radio": g(0xF01E7)})  # Radio Atlas (apps/radio): md-earth, the globe its bar item shows
# Pictures and music (apps/media: omaview, cliamp) and the Wi-Fi TUI (apps/nettui: impala; bluetui takes
# the Bluetooth mark): md-image, md-music, md-wifi.
GL.update({"image": g(0xF02E9), "music": g(0xF075A), "wifi_tui": g(0xF05A9)})

# The launcher's fixed first tiles, in this order, each shown when installed (Settings always).
# (key, desktop ids, name, glyph key, fallback command when no desktop entry exists)
PINNED = [
    ("terminal", ["omarkable-terminal.desktop", "foot.desktop"], "Terminal", "terminal", ["foot"]),
    ("omawrite", ["omawrite.desktop"], "Omawrite", "omawrite", None),
    ("koreader", ["koreader.desktop", "omarkable-koreader.desktop", "rocks.koreader.KOReader.desktop"], "KOReader", "koreader", "koreader"),
    ("xournalpp", ["com.github.xournalpp.xournalpp.desktop", "xournalpp.desktop"], "Xournal++", "xournalpp", None),
    ("brave", ["brave-browser.desktop", "brave.desktop", "com.brave.Browser.desktop"], "Brave", "web", None),
    ("1password", ["1password.desktop"], "1Password", "password", None),
    ("files", ["folio.desktop", "yazi.desktop"], "Files", "files", None),  # Omarchy's Folio first
    ("mail", ["aerc.desktop"], "Mail", "mail", None),
    ("localsend", ["omarkable-localsend.desktop", "localsend.desktop", "org.localsend.localsend_app.desktop"], "LocalSend", "localsend", None),
    ("music", ["cliamp.desktop"], "Music", "music", None),  # upstream's music TUI (apps/media)
]
GLYPH_BY_WORD = [("nvim", "nvim"), ("neovim", "nvim"), ("vim", "vim"), ("zathura", "pdf"), ("btop", "btop"),
                 ("tailscale", "vpn"), ("koreader", "koreader"), ("xournal", "xournalpp"), ("mail", "mail"),
                 ("brave", "web"), ("chromium", "web"), ("1password", "password"), ("about", "info"),
                 ("fastfetch", "info"), ("terminal", "terminal"), ("files", "files"), ("settings", "settings"),
                 ("rmsync", "cloud"),
                 ("signal", "signal"), ("whatsapp", "whatsapp"), ("discord", "discord"),
                 ("doom", "doom"), ("radio", "radio"), ("omaview", "image"), ("cliamp", "music"), ("impala", "wifi_tui"), ("bluetui", "bluetooth")]
# omarkable's own action entries live in Settings, not in the grid.
HIDDEN_PREFIX = ("omarkable-",)
KEEP = {"omarkable-terminal.desktop", "omarkable-localsend.desktop", "omarkable-koreader.desktop"}
# Entries that are tools, not apps: upstream Omarchy's own launcher hide list (read at run time, so
# the grid hides what Omarchy's launcher hides) plus a few of omarkable's.
OMARCHY_HIDES = os.path.join(os.environ.get("OMARCHY_PATH", "/usr/share/omarchy"), "default/omarchy/launcher.hides")
HIDE_IDS = {"uuctl", "foot", "foot-server", "footclient", "org.gnupg.pinentry-qt", "qv4l2", "qvidcap",
            "xgps", "xgpsspeed", "vim", "avahi-discover", "bssh", "bvnc", "lstopo"}


# Omarchy hides these from its launcher because it opens them its own way (btop from its menus);
# on the tablet the grid is the way in, so they stay.
SHOW_IDS = {"btop"}


def hidden_ids():
    ids = set(HIDE_IDS)
    try:
        with open(OMARCHY_HIDES) as f:
            ids.update(ln.strip()[:-8] if ln.strip().endswith(".desktop") else ln.strip() for ln in f if ln.strip())
    except OSError:
        pass
    return ids - SHOW_IDS

CSS = b"""
* { font-family: "JetBrainsMono Nerd Font", "DejaVu Sans", sans-serif; transition: none; animation: none;
    box-shadow: none; text-shadow: none; -gtk-icon-shadow: none; outline-width: 0; }
window, .omk { background-color: #ffffff; background-image: none; color: #000000; }
button { background-color: #ffffff; background-image: none; border: 2px solid transparent; border-radius: 0;
         color: #000000; padding: 0; margin: 0; min-height: 0; min-width: 0; }
button:hover { background-color: #ffffff; border-color: transparent; }
button:focus { border-color: #000000; }
button:active, button.on, button.on:hover { background-color: #000000; color: #ffffff; border-color: #000000; }
button:disabled, .seg:disabled { color: #888888; border-color: #888888; }
.title { font-size: 26px; font-weight: 800; }
.headbtn { font-size: 30px; min-width: 64px; min-height: 64px; }
.tile .glyph { font-size: 56px; }
.tile .name { font-size: 22px; }
entry { font-size: 18px; background-color: #ffffff; background-image: none; color: #000000; border: none;
        border-bottom: 2px solid #000000; border-radius: 0; min-height: 44px; padding: 0 8px; }
entry selection { background-color: #000000; color: #ffffff; }
.rowlabel { font-size: 17px; font-weight: 800; }
.section { font-size: 21px; font-weight: 800; border-bottom: 2px solid #000000; margin-top: 6px; padding-bottom: 4px; }
.seg { font-size: 16px; min-height: 50px; padding: 0 20px; border: 2px solid #000000; margin-right: 10px; }
.card { border: 3px solid #000000; padding: 18px 22px; background-color: #ffffff; }
.cardtitle { font-size: 21px; font-weight: 800; }
.cardbody { font-size: 17px; }
.tab { padding: 0 14px; }
.big { font-size: 22px; }
.passkey { font-size: 44px; font-weight: 800; }
.note { font-size: 14px; }
.netrow { font-size: 18px; min-height: 64px; padding: 0 16px; border-bottom: 2px solid #000000; }
.colbtn { font-size: 26px; min-width: 0; min-height: 0; border: 2px solid #000000; }
scrollbar.colbar { background-color: #ffffff; background-image: none; border: 2px solid #000000; padding: 0;
                   margin: 0; min-width: 0; }
scrollbar.colbar trough { background-color: #ffffff; background-image: none; border: none; margin: 0; min-width: 0; }
scrollbar.colbar slider { background-color: #000000; background-image: none; border: none; border-radius: 0;
                          margin: 3px; min-height: 48px; }
scrollbar.colbar button { min-height: 0; min-width: 0; padding: 0; border: none; }
"""


FULL_MARK = "/usr/lib/omarkable/full/boot-ok"   # only a booted slot (full mode) has it
# Settings > Display & power, the Marker's charging, awake and asleep (omarkable-settings-root's
# marker_rule, reMarkable's own marker-manager rule; the same defaults there): below which charge a docked
# Marker starts charging (Off: only on wall power), and above which charge the tablet must be for it. A charge
# stops at 80 % (95 % on wall power) or after 30 min, as on the reMarkable OS.
PEN_ASLEEP_BELOW = [("off", "Off"), ("25", "25 %"), ("50", "50 %"), ("60", "60 %"), ("75", "75 %")]
PEN_ASLEEP_TABLET = [("10", "10 %"), ("25", "25 %"), ("50", "50 %"), ("75", "75 %"), ("90", "90 %")]
PEN_ASLEEP_DEFAULTS = {"OMK_PEN_ASLEEP_BELOW": "60", "OMK_PEN_ASLEEP_TABLET": "25"}   # 60: the reMarkable OS's
PEN_ASLEEP_OLD = {"100": "75"}   # an older build's choice shows as the nearest one offered now
# Battery care (the owner, 2026-12-30 22:50-23:05; omarkable-settings-root charge_rule): Full (default) with its
# Overnight switch, or Limit to 80 % (default) or 90 %.
CHARGING = [("full", "Full"), ("limit", "Limit")]
CHARGE_LIMITS = [("80", "80 %"), ("90", "90 %")]
OVERNIGHT = [("off", "Off"), ("on", "On")]


def full_mode():
    return os.path.exists(FULL_MARK)


def display_rows(full):
    """The rows of Settings > Display & power, in order. Light mode runs beside the reMarkable OS on
    its kernel: that OS owns sleep (the session holds a wake lock, the power key locks; Go to
    reMarkable lets the tablet sleep) and the kernel has no GPU driver, so Auto-sleep, the Marker's
    charging and Graphics acceleration are left out there instead of shown as rows that do nothing
    (docs/rootfs.md)."""
    rows = ["refresh", "color", "color-apps", "rotation", "folio", "profile"]
    rows.append("autosleep" if full else "sleep-note")
    if full:
        rows.append("pen-asleep")   # the Marker's charger: full mode owns it (light mode: the reMarkable OS's)
        rows.append("charging")     # battery care: the tablet's charger, full mode's too
    rows.append("frontlight")
    if full:
        rows.append("gpu")
    return rows


def read_conf():
    v = {}
    try:
        with open(STATE_CONF, encoding="utf-8") as f:
            for line in f:
                m = re.match(r"\s*(OMK_[A-Z_]+)=[\"']?([^\"'#\s]*)", line)
                if m:
                    v[m.group(1)] = m.group(2)
    except OSError:
        pass
    return v


# Settings > Display & power > Graphics acceleration: the row's note and the confirm card. The
# numbers are docs/hardware.md section 2.3 (2026-12-25, the same boot, sway on GLES2 against pixman):
# a key typed into foot 78.9 ms against 30.6 to 30.8 ms to the screen, sway's CPU per key +44 %, the
# power while typing +12 %.
GPU_NOTE = ("Off (the default): omarkable's usual kernel and software rendering. On: the same kernel with the GPU "
            "driver switched on and the screen drawn by the GPU, after a restart. Measured here, the GPU made typing "
            "slower and used more power; Off goes back the same way.")
GPU_CITE = "Measured on this tablet: docs/hardware.md, section 2.3."


def gpu_card_text(want, phase, reason=""):
    """title, body, cite, status and buttons [(label, keep|go)] of the Graphics acceleration card."""
    if want == "on":
        t = {"title": "Turn on the GPU?",
             "body": "On restarts the tablet with the GPU driver switched on and draws the screen with the GPU. "
                     "The chip has a GPU, but on this e-ink panel it is slower than software rendering: typing takes "
                     "about 79 ms to reach the screen instead of 31 ms, and it uses 44 % more CPU and 12 % more power. "
                     "That is why omarkable uses software rendering by default, and you probably do not want this. "
                     "It needs a restart; if the GPU kernel does not start, the tablet goes back to the reMarkable OS "
                     "by itself.",
             "cite": GPU_CITE, "buttons": [("Keep software rendering", "keep"), ("Turn on and restart", "go")]}
    else:
        t = {"title": "Turn off the GPU?",
             "body": "omarkable goes back to its usual kernel and software rendering, the faster choice on this panel. "
                     "It needs a restart; if the kernel does not start, the tablet goes back to the reMarkable OS by "
                     "itself.",
             "cite": "", "buttons": [("Keep the GPU on", "keep"), ("Turn off and restart", "go")]}
    t["status"] = ""
    if phase == "checking":
        t["status"] = "Checking that the switch can go ahead..."
    elif phase == "switching":
        t["status"] = "Switching the kernel. The tablet restarts by itself in a moment; do not turn it off."
        t["buttons"] = []
    elif phase in ("blocked", "failed"):
        t["status"] = ("Not possible right now: " if phase == "blocked" else "") + (reason or "nothing was changed.")
        t["buttons"] = [("OK", "keep")]
    return t


def gpu_answer(out, err):
    """(ok, reason) from omarkable-gpu check/switch's JSON line (through the root helper)."""
    try:
        j = json.loads((out or "").strip().splitlines()[-1])
        return bool(j.get("ok")), str(j.get("reason") or "")
    except (ValueError, IndexError, AttributeError):
        last = ((err or "").strip().splitlines() or ["the check did not answer"])[-1]
        return False, "nothing was changed (%s)." % last.replace("omarkable-settings-root: ", "")


def run_bg(argv, done=None, stdin=None, timeout=60):
    """Run argv off the GTK thread; done(rc, stdout, stderr) back on it."""
    def work():
        try:
            p = subprocess.run(argv, input=stdin, capture_output=True, text=True, timeout=timeout)
            r = (p.returncode, p.stdout, p.stderr)
        except (OSError, subprocess.SubprocessError) as e:
            r = (1, "", str(e))
        if done:
            GLib.idle_add(lambda: (done(*r), False)[1])
    threading.Thread(target=work, daemon=True).start()


def lock_running():
    """Whether the lock screen (omarkable-lock) runs: its window covers the grid's."""
    try:
        for pid in os.listdir("/proc"):
            if pid.isdigit():
                try:  # started directly (comm) or through its interpreter (python3 .../omarkable-lock)
                    with open("/proc/%s/cmdline" % pid, "rb") as f:
                        args = f.read().split(b"\0")[:3]
                    if any(os.path.basename(a) == b"omarkable-lock" for a in args):
                        return True
                except OSError:
                    pass
    except OSError:
        pass
    return False


def status_object(out):
    """A status helper's JSON object (a dict), else ValueError."""
    v = json.loads(out)
    if not isinstance(v, dict):
        raise ValueError("not a JSON object")
    return v


# Settings' slow status calls (each a Python start, about a second with the memory bus at its Low point
# on battery): KEY -> (argv, parse(stdout), the value when it fails, timeout s, the tab that shows it).
# Grid.status_later runs them after the page is drawn, never inside the build.
STATUS_CALLS = {
    "styles": (["omarkable-brand", "styles"],
               lambda out: [tuple(ln.split("\t", 1)) for ln in out.splitlines() if "\t" in ln], [], 5, "general"),
    "style": (["omarkable-brand", "style"], lambda out: out.strip(), "", 5, "general"),
    "gpu": (["omarkable-gpu", "status", "--json"], status_object, {}, 10, "display"),
    "usbmode": (["omarkable-usbmode", "status", "--json"], status_object, False, 15, "usb"),
    "rmsync": (["omarkable-rmsync", "status", "--json"], status_object, False, 15, "usb"),
}
STATUS_READING = "Reading..."
# A status call that has not answered STATUS_GRACE s after its own timeout is given up (Grid.status_lost):
# its row shows the failure (the Style row says so in words) and the next build asks again, so no row
# stays Reading... (a run_bg job lost to a sleep and wake, a callback that raised).
STATUS_GRACE = 5
# A page built while the window is up and not drawn within PAGE_DRAW_MS: the window is mapped again
# (Grid.check_drawn), so a window that stopped drawing (the owner's frozen Settings, 2026-12-31) mends.
PAGE_DRAW_MS = 4000


def light_off(fl=None):
    """The front light off (power off). The session user may write it (group frontlight)."""
    try:
        with open(os.path.join(fl or FL, "brightness"), "w") as f:
            f.write("0\n")
        return True
    except OSError:
        return False


LAUNCH_BOOST = os.environ.get("OMK_LAUNCHBOOST_FIFO", "/run/omarkable/launchboost")


def launch_boost(ms):
    """The memory bus at full speed for ms while something opens (rootfs/bin/omarkable-launchboost, off unless
    the launch-boost switch is on; the client's twin in rootfs/bin/omarkable-grid): one non-blocking write to the
    root service's FIFO, nothing when it is not there."""
    try:
        fd = os.open(LAUNCH_BOOST, os.O_WRONLY | os.O_NONBLOCK)
    except OSError:
        return
    try:
        if stat.S_ISFIFO(os.fstat(fd).st_mode):
            os.write(fd, b"boost %d\n" % ms)
    except OSError:
        pass
    finally:
        os.close(fd)


def spawn(argv):
    """Start a program detached from the grid (it stays in the session)."""
    subprocess.Popen(argv, cwd=HOME, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                     stderr=subprocess.DEVNULL, start_new_session=True)


def root(*args, stdin=None, done=None, timeout=60):
    run_bg(["sudo", "-n", "/usr/local/bin/omarkable-settings-root", *args], done=done, stdin=stdin, timeout=timeout)


class App:
    def __init__(self, key, name, glyph, argv=None, info=None):
        self.key, self.name, self.glyph, self.argv, self.info = key, name, glyph, argv, info
        self.words = name.lower()
        if info:
            self.words += " " + (info.get_string("Keywords") or "").lower() + " " + (info.get_executable() or "").lower()

    def command(self):
        if self.argv:
            return self.argv
        cl = self.info.get_commandline() or ""
        argv = [a for a in shlex.split(cl) if not re.fullmatch(r"%[fFuUdDnNickvm]", a)]
        if self.info.get_boolean("Terminal"):
            argv = ["foot", "--"] + argv
        return argv


def find_koreader():
    for p in ("/usr/local/bin/koreader", "/usr/bin/koreader"):
        if os.access(p, os.X_OK):
            return [p]
    base = "/usr/local/lib/omarkable/koreader"
    try:
        for v in sorted(os.listdir(base), reverse=True):
            p = os.path.join(base, v, "bin", "koreader")
            if os.access(p, os.X_OK):
                return [p]
    except OSError:
        pass
    return None


def app_key(app):
    """The grid's order: by name, whatever the case, so digits come first ("1Password", then
    "Brave", "btop", ...). The pinned apps and Settings sort in with the rest: the operator found
    Terminal and Omawrite ahead of 1Password (2026-12-26)."""
    return (app.name.casefold(), app.key)


def list_apps():
    infos = {}
    for ai in Gio.AppInfo.get_all():
        if isinstance(ai, Gio.DesktopAppInfo) and ai.get_id():
            infos[ai.get_id()] = ai
    used, apps = set(), []
    for key, ids, name, gk, fb in PINNED:
        hit = next((infos[i] for i in ids if i in infos), None)
        used.update(ids)  # one tile per app: the other desktop ids of the same app stay out
        if hit is None and key == "koreader":
            hit = next((ai for i, ai in infos.items() if "koreader" in i.lower()), None)
        if hit is not None:
            used.add(hit.get_id())
            apps.append(App(key, name, GL[gk], info=hit))
        elif fb == "koreader":
            k = find_koreader()
            if k:
                apps.append(App(key, name, GL[gk], argv=k))
        elif fb:
            apps.append(App(key, name, GL[gk], argv=fb))
    apps.append(App("settings", "Settings", GL["settings"], argv=["@settings"]))
    rest = []
    hides = hidden_ids()
    for i, ai in infos.items():
        if i in used or not ai.should_show() or i[:-8] in hides:
            continue
        if i.startswith(HIDDEN_PREFIX) and i not in KEEP:
            continue
        low = i.lower()
        gk = next((v for w, v in GLYPH_BY_WORD if w in low), "app")
        rest.append(App(i, ai.get_display_name() or ai.get_name(), GL[gk], info=ai))
    return sorted(apps + rest, key=app_key)


class Grid:
    def __init__(self, mode, resident=False):
        self.status_seen = {}       # STATUS_CALLS key -> the last answer (none yet: Reading...)
        self.status_pending = set()  # asked, not answered yet
        self.status_again = set()    # built again while asked: ask once more when it answers
        self.status_quiet = False    # the build an answer started: it asks nothing again
        self.status_asked = {}       # STATUS_CALLS key -> (ask number, time.monotonic() when asked)
        self.status_error = {}       # STATUS_CALLS key -> why its last call gave no answer (status_lost)
        self.status_n = 0
        self.draw_n = 0              # the page check_drawn waits for (show)
        self.page_drawn = True
        self.remaps = 0              # windows mapped again because a page was not drawn (check_drawn)
        self.resident = resident
        self.shown(False)
        self.apps_cache = None  # a prebuilt apps page (resident grid), shown without building
        self.rebuild_id = 0
        self.conf = read_conf()
        self.win = Gtk.Window()
        self.win.get_style_context().add_class("omk")
        GtkLayerShell.init_for_window(self.win)
        GtkLayerShell.set_namespace(self.win, "omarkable-grid")
        GtkLayerShell.set_layer(self.win, GtkLayerShell.Layer.OVERLAY)
        for e in (GtkLayerShell.Edge.TOP, GtkLayerShell.Edge.BOTTOM, GtkLayerShell.Edge.LEFT, GtkLayerShell.Edge.RIGHT):
            GtkLayerShell.set_anchor(self.win, e, True)
        self.zone = None
        self.keys = None
        self.fit_layer(mode)
        self.fit_keys(mode)
        self.win.connect("key-press-event", self.on_key)
        self.win.connect("destroy", lambda *_: Gtk.main_quit())
        self.page = None
        self.confirm = None
        # waybar restarted while the grid holds the keyboard comes back without the active
        # workspace's mark (it reads the workspace state once, while sway reports none focused):
        # restart it only after the grid has gone.
        self.bar_restart = False
        if resident:
            self.prebuild_apps()
            return
        self.show(mode)
        self.win.show_all()
        self.shown(True)

    def fit_layer(self, mode):
        """Settings leaves the status bar on screen and usable; the app grid and the full-screen
        artwork (sleep, goodbye) cover the whole output. Exclusive zone 0 asks sway to keep the
        surface out of other surfaces' exclusive zones (it arranges those first), so Settings starts
        under the bar's own zone in every orientation and Interface size, with no height of ours to
        keep in step; -1 is the whole output, bar included."""
        z = 0 if mode == "settings" else -1
        if self.zone != z:
            self.zone = z
            GtkLayerShell.set_exclusive_zone(self.win, z)

    def fit_keys(self, mode):
        """The keyboard for the pages, none for the artwork (takes_keyboard)."""
        want = takes_keyboard(mode)
        if self.keys == want:
            return
        self.keys = want
        try:
            GtkLayerShell.set_keyboard_mode(self.win, GtkLayerShell.KeyboardMode.EXCLUSIVE if want
                                            else GtkLayerShell.KeyboardMode.NONE)
        except AttributeError:
            GtkLayerShell.set_keyboard_interactivity(self.win, want)

    def shown(self, up):
        """On screen or not; GRID_SHOWN tells omarkable-gestures (it leaves the right edge alone)."""
        self.visible = up
        try:
            if up:
                with open(GRID_SHOWN, "w") as f:
                    f.write("%d\n" % os.getpid())
            else:
                os.unlink(GRID_SHOWN)
        except OSError:
            pass

    # --- resident grid: commands from omarkable-grid calls (socket), shown and hidden, never rebuilt
    # --- from scratch for a tap ---
    def command(self, msg):
        if not msg.strip():  # an empty message names no page (it used to raise and stop serve())
            return False
        if msg == "ping":
            return True
        if msg == "goodbye":
            self.goodbye()
            self.map_artwork()
            return True
        if msg.split()[:1] == ["sleep"]:
            icons = sleep_icons(msg)
            if self.visible and self.mode == "sleep" and getattr(self, "sleep_icon", None) and \
                    self.win.get_child() is self.page:
                # The page is up (a dark wake): only the corner icons change, so the panel gets a small
                # update of the corner, never a new page.
                self.show_sleep_icons(icons)
                return True
            # Straight to the full-screen artwork: never mapped first as Settings, whose page is built
            # for the area under the bar (exclusive zone 0), so the panel never gets a smaller page.
            self.mode = "sleep"
            self.sleep_icons_wanted = icons
            self.artwork()
            self.map_artwork()
            return True
        if msg == "wake":
            if self.visible and self.mode == "sleep":
                self.quit()
            return True
        if msg.startswith("palm "):  # palm rejection changed outside Settings (the reMarkable key, the CLI)
            if palm_refresh(self.visible, self.mode, getattr(self, "settings_tab", "general"),
                            getattr(self, "shown_palm", None), msg.split()[-1]):
                self.conf = read_conf()
                self.show("settings")
            return True
        if msg == "usbmode":  # the USB mode, Keep or the drive changed (a terminal, the automatic return)
            if usb_refresh(self.visible, self.mode, getattr(self, "settings_tab", "general"), getattr(self, "usb_busy", 0)):
                self.status_later("usbmode")  # read the status again; a changed answer redraws the page
            return True
        if msg not in ("apps", "settings") + tuple(dict(PAGE_TABS)):  # wifi, power, update...: a tab's page
            return False
        if page_route(msg, self.mode if self.visible else None, getattr(self, "settings_tab", "general"))[0] == "close":
            self.quit()
            return True
        self.conf = read_conf()
        self.confirm = None
        if not self.visible:
            self.gpu_ask = None
        self.show(msg)
        if not self.visible:
            self.win.show_all()
            self.shown(True)
        return True

    def prebuild_apps(self):
        """Build the apps page off screen, so the next tap only has to show it."""
        self.rebuild_id = 0
        if self.visible:
            return False
        page = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        page.get_style_context().add_class("omk")
        keep, self.page = self.page, page
        self.mode = "apps"
        self.build_apps(focus=False)
        self.page = keep
        page.show_all()
        self.apps_cache = page
        return False

    # --- frame ---
    def show(self, mode):
        asked = mode
        # One panel update for the page: the batch ends once GTK has laid out and drawn it (a low
        # priority idle runs after the redraw and after the page's own idle reflow, fits()).
        panel_batch(600)
        GLib.idle_add(lambda: (panel_batch("end"), False)[1], priority=GLib.PRIORITY_LOW)
        if mode == "wifi":  # the Wi-Fi page is Settings' Network tab
            self.settings_tab, mode = "network", "settings"
        elif mode == "power":  # the battery item's page is Settings' Display & power tab
            self.settings_tab, mode = "display", "settings"
        elif mode == "bluetooth":  # Settings' Bluetooth tab
            self.settings_tab, mode = "bluetooth", "settings"
        elif mode in dict(PAGE_TABS):  # the other tabs by name: usb, general, update (`settings update`)
            self.settings_tab, mode = dict(PAGE_TABS)[mode], "settings"
        self.mode = mode
        self.fit_layer(mode)
        self.fit_keys(mode)
        self.wifi_prompt = None
        theme_css()
        if not self.resident:
            with open(PIDF, "w") as f:
                f.write("%d %s\n" % (os.getpid(), asked))
        # The same page built again (a setting applied, a list refreshed) keeps its scroll position;
        # another tab, the Color apps editor or Settings opened again start at the top.
        key = self.page_key(mode)
        keep = None
        if self.page is not None and getattr(self, "shown_key", None) == key:
            adj = self.page_adjustment()
            keep = adj.get_value() if adj is not None else None
        if self.page:
            self.win.remove(self.page)
        self.shown_key = key
        if mode == "apps" and self.apps_cache is not None:
            self.page, self.apps_cache = self.apps_cache, None
            self.win.add(self.page)
            self.entry.set_text("")
            self.focus_search()
            return
        self.page = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        self.page.get_style_context().add_class("omk")
        self.win.add(self.page)
        {"apps": self.build_apps, "settings": self.build_settings}[mode]()
        self.shown_key = self.page_key(mode)  # build_settings may have corrected the tab
        self.watch_drawn(self.page)
        self.page.show_all()
        if keep:
            self.keep_scroll(self.page_adjustment(), keep)
        if mode != "apps":  # no focus frame on the first button for finger and pen users
            GLib.idle_add(lambda: (self.win.set_focus(None), False)[1])

    def watch_drawn(self, page):
        """check_drawn PAGE_DRAW_MS after a page is built: it must have been drawn by then."""
        self.draw_n += 1
        n = self.draw_n
        self.page_drawn = False

        def drawn(*_):
            if self.draw_n == n:
                self.page_drawn = True
            return False
        page.connect_after("draw", drawn)
        GLib.timeout_add(PAGE_DRAW_MS, lambda: (self.check_drawn(n), False)[1])

    def check_drawn(self, n):
        """The page n is up (the window shown) but GTK never drew it: the window stopped drawing (no frame
        from the compositor, or a surface it no longer shows), and with it taps. Map the window again: a new
        surface draws the page and takes taps. Once per page; logged so a recurrence leaves evidence."""
        if n != self.draw_n or self.page_drawn or not self.visible or self.mode not in ("apps", "settings"):
            return False
        if lock_running():
            return False  # under the lock screen nothing is drawn (covered), and the lock keeps the keyboard
        self.remaps += 1
        sys.stderr.write("omarkable-grid: the %s page was not drawn in %d ms: mapping the window again (%d)\n" % (
            self.mode, PAGE_DRAW_MS, self.remaps))
        try:
            self.win.hide()
            self.win.show_all()
        except Exception:  # noqa: BLE001
            import traceback
            traceback.print_exc()
        return False

    def page_key(self, mode):
        """What a page shows: its mode, and in Settings the tab and whether Color apps is being edited."""
        if mode != "settings":
            return (mode,)
        return (mode, getattr(self, "settings_tab", "general"), bool(getattr(self, "color_apps_edit", False)))

    def keep_scroll(self, adj, v):
        """Scroll a page that was just built again back to v. Its adjustment learns the page's height
        with the first size allocation (before anything is drawn, so the panel never shows the top
        first): set the value on each "changed" until the page is tall enough, at most 2 s."""
        if adj is None or v <= 0:
            return
        st = {}

        def stop():
            h = st.pop("h", None)
            if h is not None:
                adj.disconnect(h)
            return False

        def put(a):
            top = a.get_upper() - a.get_page_size()
            if top <= 0:
                return
            self.scroll_to(a, v)
            if top >= v:
                stop()
        st["h"] = adj.connect("changed", put)
        put(adj)
        GLib.timeout_add(2000, stop)

    def header(self, title, back=None):
        h = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=16)
        h.set_margin_top(14)
        left = self.conf.get("OMK_HANDEDNESS") == "left"
        # The close button HEAD_EDGE from its edge: the scroll column hangs under it.
        h.set_margin_start(HEAD_EDGE if left else 28)
        h.set_margin_end(28 if left else HEAD_EDGE)
        close = self.button(GL["close"], lambda *_: self.quit(), "headbtn")
        lab = Gtk.Label(label=title)
        lab.get_style_context().add_class("title")
        if left:
            h.pack_start(close, False, False, 0)
        if back:
            h.pack_start(self.button(GL["back"], back, "headbtn"), False, False, 0)
        h.pack_start(lab, False, False, 8)
        if not left:
            h.pack_end(close, False, False, 0)
        self.page.pack_start(h, False, False, 0)
        return h

    def button(self, text, cb, cls=None, on=False):
        b = Gtk.Button(label=text)
        b.set_relief(Gtk.ReliefStyle.NONE)
        if cls:
            b.get_style_context().add_class(cls)
        if on:
            b.get_style_context().add_class("on")
        b.connect("clicked", cb)
        return b

    def quit(self):
        if getattr(self, "bt_proc", None):
            self.bt_cancel()
        if self.bar_restart:
            self.bar_restart = False
            spawn(["sh", "-c", "sleep 0.5; exec omarkable-bar restart"])
        if self.resident:
            self.win.hide()
            self.shown(False)
            self.confirm = None
            self.gpu_ask = None
            self.status = None
            if self.page is not None and self.page is not self.apps_cache:
                self.win.remove(self.page)
                self.page = None
            # Rebuild the apps page a little later (an app may just be starting), so a newly
            # installed app shows up and the next tap is instant again.
            if self.rebuild_id:
                GLib.source_remove(self.rebuild_id)
            self.rebuild_id = GLib.timeout_add_seconds(3, self.prebuild_apps)
            return
        try:
            with open(PIDF) as f:
                if f.read().split()[0] == str(os.getpid()):
                    os.unlink(PIDF)
        except (OSError, IndexError):
            pass
        Gtk.main_quit()

    # --- scrolling: finger, pen, page buttons, keys ---
    DRAG_START = 16   # logical px a drag moves before it scrolls (a tap stays a tap)
    DRAG_STEP = 48    # the list moves in steps this tall while dragged: few e-ink updates, no glide
    PAGE = 0.8        # a page button or PgUp/PgDn moves this share of the visible height

    def out_scale(self):
        """The output scale (Interface size): omarkable-display's state, else the saved setting."""
        try:
            with open(os.path.join(RUN, "omarkable-display.json")) as f:
                return float(json.load(f).get("scale") or self.conf.get("OMK_SCALE") or DEFAULT_SCALE)
        except (OSError, ValueError, TypeError, AttributeError):
            try:
                return float(self.conf.get("OMK_SCALE") or DEFAULT_SCALE)
            except ValueError:
                return DEFAULT_SCALE

    def col_css(self, w):
        """The column's slider fills its bar (w wide, 2 px border, 3 px margins)."""
        if getattr(self, "col_w", None) == w:
            return
        self.col_w = w
        if getattr(self, "col_prov", None) is None:
            self.col_prov = Gtk.CssProvider()
            Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), self.col_prov,
                                                     Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + 2)
        self.col_prov.load_from_data(("scrollbar.colbar slider { min-width: %dpx; }" % max(4, w - 10)).encode())

    def scrolled(self, sw):
        """A scrolled page a finger and the pen can scroll, with its scroll column. GTK 3 pans a
        scrolled window only with kinetic scrolling on (off here: its glide ghosts on e-ink) and never
        for a pen, so a drag gesture anywhere on the page moves the list in DRAG_STEP steps; a drag
        claims the touch, a tap still reaches the button under it (an app tile's tap comes from this
        gesture's end: tap_through). The column (scroll_column: COL_MM
        wide, under the close button, on the left for left hands) holds Up, the scroll bar (a press
        or a drag on it moves the page there) and Down, and shows only while the page does not fit."""
        adj = sw.get_vadjustment()
        sw.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.EXTERNAL)  # the column's bar, no second one
        inner = sw.get_child()
        inner = inner.get_child() if isinstance(inner, Gtk.Viewport) else inner
        if isinstance(inner, Gtk.Container):
            inner.set_focus_vadjustment(adj)  # arrow keys: the view follows the focused button
        drag = Gtk.GestureDrag.new(sw)
        drag.set_propagation_phase(Gtk.PropagationPhase.CAPTURE)
        drag.set_touch_only(False)
        drag.set_button(0)
        st = {}

        def begin(_g, _x, _y):
            self.tap_tile = None  # the tile under this press sets it next (tap_through), after this capture phase
            st.update(v0=adj.get_value(), claimed=False)

        def update(g, _dx, dy):
            if not st.get("claimed"):
                if abs(dy) < self.DRAG_START:
                    return
                st["claimed"] = True
                g.set_state(Gtk.EventSequenceState.CLAIMED)
            self.scroll_to(adj, st["v0"] - round(dy / self.DRAG_STEP) * self.DRAG_STEP)

        def cancel(*_):
            self.tap_tile = None

        def end(_g, _dx, _dy):
            tile, self.tap_tile = getattr(self, "tap_tile", None), None
            if tile is not None and not st.get("claimed"):
                GLib.idle_add(lambda: (tile.clicked(), False)[1])  # a press that never became a drag: a tap
        drag.connect("drag-begin", begin)
        drag.connect("drag-update", update)
        drag.connect("cancel", cancel)
        drag.connect("drag-end", end)
        self.gestures = [g for g in getattr(self, "gestures", []) if g.get_widget() is not None] + [drag]
        w, edge = scroll_column(self.out_scale())
        self.col_css(w)
        col = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
        up = self.button(GL["up"], lambda *_: self.page_scroll(adj, -1), "colbtn")
        bar = Gtk.Scrollbar(orientation=Gtk.Orientation.VERTICAL, adjustment=adj)
        bar.get_style_context().add_class("colbar")
        down = self.button(GL["down"], lambda *_: self.page_scroll(adj, 1), "colbtn")
        for b in (up, down):
            b.set_size_request(w, COL_BTN_H)
        bar.set_size_request(w, -1)
        col.pack_start(up, False, False, 0)
        col.pack_start(bar, True, True, 0)
        col.pack_start(down, False, False, 0)
        col.set_margin_top(10)
        col.set_margin_bottom(12)
        left = self.conf.get("OMK_HANDEDNESS") == "left"
        if left:
            col.set_margin_start(edge)
        else:
            col.set_margin_end(edge)
        col.set_no_show_all(True)

        def fits(*_):
            # Showing the column only narrows the page (more rows, still too long) and hiding it only
            # widens it (fewer rows, still fits), so this never flips back and forth.
            if adj.get_upper() - adj.get_page_size() > 1:
                for x in (up, bar, down, col):
                    x.show()
            else:
                col.hide()
        adj.connect("changed", fits)
        row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=COL_GAP)
        if left:
            row.pack_start(col, False, False, 0)
            row.pack_start(sw, True, True, 0)
        else:
            row.pack_start(sw, True, True, 0)
            row.pack_end(col, False, False, 0)
        GLib.idle_add(lambda: (fits(), False)[1])
        return row

    def tap_through(self, b):
        """An app tile that leaves its press to the page's drag gesture (scrolled). GTK 3's button claims
        a touch or a click the moment it goes down, which ends every other gesture on that sequence, so
        a drag that began on a tile never scrolled the grid (only one in a gap did). The tile takes no
        primary press itself: the page's drag scrolls once it moves DRAG_START, and a press that ends
        before that is the tile's click. Keys (Enter, Space) still activate the focused tile."""
        def press(_b, ev):
            t = ev.get_event_type()
            primary = t in (Gdk.EventType.BUTTON_PRESS, Gdk.EventType._2BUTTON_PRESS, Gdk.EventType._3BUTTON_PRESS) \
                and ev.get_button()[1] == Gdk.BUTTON_PRIMARY
            if t == Gdk.EventType.TOUCH_BEGIN or primary:
                self.tap_tile = b
                return True
            return t in (Gdk.EventType.TOUCH_UPDATE, Gdk.EventType.TOUCH_END, Gdk.EventType.TOUCH_CANCEL)
        b.connect("button-press-event", press)
        b.connect("touch-event", press)

    @staticmethod
    def scroll_to(adj, v):
        adj.set_value(max(adj.get_lower(), min(v, adj.get_upper() - adj.get_page_size())))

    def page_scroll(self, adj, d):
        self.scroll_to(adj, adj.get_value() + d * adj.get_page_size() * self.PAGE)

    def page_adjustment(self):
        """The vertical adjustment of the scrolled list on the page shown (None without one)."""
        stack = [self.page] if self.page else []
        while stack:
            w = stack.pop()
            if isinstance(w, Gtk.ScrolledWindow):
                return w.get_vadjustment()
            if isinstance(w, Gtk.Container):
                stack.extend(w.get_children())
        return None

    def on_key(self, _w, ev):
        if not takes_keyboard(getattr(self, "mode", "")):
            return True   # the sleep screen and goodbye stay until the wake or the power off
        if ev.keyval in (Gdk.KEY_Page_Up, Gdk.KEY_Page_Down, Gdk.KEY_KP_Page_Up, Gdk.KEY_KP_Page_Down):
            adj = self.page_adjustment()
            if adj is not None:
                self.page_scroll(adj, -1 if ev.keyval in (Gdk.KEY_Page_Up, Gdk.KEY_KP_Page_Up) else 1)
                return True
        if ev.keyval == Gdk.KEY_Escape:
            if getattr(self, "wifi_prompt", None):  # the Wi-Fi password prompt: back to the networks
                self.wifi_cancel()
            elif getattr(self, "bt_proc", None):  # a pairing under way: cancel it, stay on the tab
                self.bt_cancel()
            else:
                self.quit()
            return True
        if self.mode == "apps" and ev.keyval in (Gdk.KEY_Return, Gdk.KEY_KP_Enter):
            first = next((a for a in self.apps if self.match(a)), None)
            if first:
                self.launch(first)
            return True
        return False

    # --- apps ---
    def build_apps(self, focus=True):
        h = self.header("Apps")
        self.entry = Gtk.Entry()
        self.entry.set_placeholder_text("Type to search")
        self.entry.set_width_chars(22)
        self.entry.connect("changed", lambda *_: self.flow.invalidate_filter())
        self.entry.connect("size-allocate", self.mark_search)
        h.pack_end(self.entry, False, False, 24)
        self.apps = list_apps()
        self.flow = Gtk.FlowBox()
        self.flow.set_selection_mode(Gtk.SelectionMode.NONE)
        self.flow.set_homogeneous(True)
        self.flow.set_min_children_per_line(3)  # portrait at Large is 810 logical px wide
        self.flow.set_max_children_per_line(5)
        self.flow.set_column_spacing(14)
        self.flow.set_row_spacing(14)
        self.flow.set_valign(Gtk.Align.START)
        self.flow.set_halign(Gtk.Align.CENTER)
        for a in self.apps:
            b = Gtk.Button()
            b.set_relief(Gtk.ReliefStyle.NONE)
            b.get_style_context().add_class("tile")
            b.set_size_request(176, 160)
            v = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
            # glyphs on one line across a row whether the name takes one line or two
            v.set_valign(Gtk.Align.START)
            v.set_margin_top(16)
            gl = Gtk.Label(label=a.glyph)
            gl.get_style_context().add_class("glyph")
            # Names up to two lines, wrapped between words and centered ("About this tablet",
            # "Yazi File Manager"); only a longer one ends in an ellipsis.
            nm = Gtk.Label(label=a.name)
            nm.get_style_context().add_class("name")
            nm.set_max_width_chars(12)
            nm.set_width_chars(12)
            nm.set_line_wrap(True)
            nm.set_line_wrap_mode(Pango.WrapMode.WORD_CHAR)
            nm.set_lines(2)
            nm.set_ellipsize(Pango.EllipsizeMode.END)
            nm.set_justify(Gtk.Justification.CENTER)
            nm.set_valign(Gtk.Align.START)
            v.pack_start(gl, False, False, 0)
            v.pack_start(nm, False, False, 0)
            b.add(v)
            b.connect("clicked", lambda _b, app=a: self.launch(app))
            self.tap_through(b)  # a drag that starts on the tile scrolls the grid
            child = Gtk.FlowBoxChild()
            child.set_can_focus(False)
            child.add(b)
            child.app = a
            self.flow.add(child)
        self.flow.set_filter_func(lambda c: self.match(c.app))
        sw = Gtk.ScrolledWindow()
        sw.set_kinetic_scrolling(False)
        sw.set_overlay_scrolling(False)
        sw.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        sw.add(self.flow)
        sw.set_margin_top(28)
        left = self.conf.get("OMK_HANDEDNESS") == "left"
        sw.set_margin_start(8 if left else 40)  # the scroll column's side needs no margin of its own
        sw.set_margin_end(40 if left else 8)
        sw.set_margin_bottom(20)
        self.page.pack_start(self.scrolled(sw), True, True, 0)
        if focus:
            self.focus_search()

    def focus_search(self):
        """The search line takes the focus (a Folio types into it at once); FIELD_MARK first, so the
        on-screen keyboard waits for a tap on the line, then the line's rectangle (mark_search)."""
        self.field_ms = time.time() * 1000
        write_field_mark(FIELD_MARK, self.field_ms)
        entry = self.entry
        GLib.idle_add(lambda: (entry.grab_focus_without_selecting(), self.mark_search(), False)[2])

    def mark_search(self, *_):
        """The search line's rectangle in output pixels beside its mark (the apps page fills the
        output), again whenever it moves (a rotation, the Interface size)."""
        ms, entry = getattr(self, "field_ms", None), getattr(self, "entry", None)
        if ms is None or entry is None or getattr(self, "mode", "") != "apps":
            return
        rect = widget_rect(entry, self.win)
        if rect:
            write_field_mark(FIELD_MARK, ms, rect)

    def match(self, a):
        q = self.entry.get_text().strip().lower() if self.mode == "apps" else ""
        return not q or all(w in a.words for w in q.split())

    def launch(self, a):
        argv = a.command()
        if argv == ["@settings"]:
            launch_boost(2500)
            self.show("settings")
            return
        if argv:
            launch_boost(3000)
            spawn(argv)
        self.quit()

    # --- settings ---
    def page_width(self):
        """The page's width in logical px: the output's (GTK 3 reports its logical size, 1234 x 925 at
        Medium, from xdg-output), else the window's. Not the window's first: the resident grid's
        window keeps the size it had when it was last shown, from before a turn to portrait."""
        try:
            w = Gdk.Display.get_default().get_monitor(0).get_geometry().width
        except (AttributeError, TypeError):
            w = 0
        return w if w > 1 else max(self.win.get_allocated_width(), 810)

    def row(self, box, title, widgets, note=None, wrap=False):
        """A Settings row: its name, then its buttons, which go onto more lines where the screen is
        too narrow for one (portrait: 925 logical px at Medium, and the Tools row needs 907). wrap: a
        name longer than the label column goes onto more lines inside it."""
        r = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=0)
        lab = Gtk.Label(label=title, xalign=0)
        lab.get_style_context().add_class("rowlabel")
        lab.set_size_request(230, -1)
        if wrap:
            lab.set_line_wrap(True)
            lab.set_max_width_chars(1)   # the column's width (230 px with the gap), never wider
            lab.set_size_request(218, -1)
            lab.set_margin_end(12)
        r.pack_start(lab, False, False, 0)
        if len(widgets) > 1:
            cw, edge = scroll_column(self.out_scale())
            room = self.page_width() - 230 - 60 - cw - edge - COL_GAP  # label, page margins, column
            lines = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
            line, used = None, 0
            for w in widgets:
                w.show_all()  # GTK 3 measures a hidden widget as 0 px wide
                nat = w.get_preferred_width()[1]
                if line is None or (used and used + nat > room):
                    line = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=0)
                    lines.pack_start(line, False, False, 0)
                    used = 0
                line.pack_start(w, False, False, 0)
                used += nat
            if len(lines.get_children()) > 1:
                lab.set_valign(Gtk.Align.START)
                lab.set_margin_top(12)
            r.pack_start(lines, False, False, 0)
        else:
            for w in widgets:
                r.pack_start(w, False, False, 0)
        if note is not None:
            r.pack_start(note, False, False, 12)
        box.pack_start(r, False, False, 0)

    def seg(self, key, choices, apply=None, default=None):
        # An unset key shows the value the rest of the code assumes for it (default), not
        # simply the first choice.
        cur = self.conf.get(key, choices[0][0] if default is None else default)
        out = []
        for value, label in choices:
            out.append(self.button(label, lambda _b, v=value: self.set_key(key, v, apply), "seg", on=(value == cur)))
        return out

    def set_key(self, key, value, apply):
        self.say("Saving...")

        def done(rc, _o, err):
            if rc != 0:
                self.say("Not saved: " + (err.strip().splitlines() or ["sudo failed"])[-1])
                return
            self.conf[key] = value
            self.say("Saved.")
            if apply:
                run_bg(apply)
            if key == "OMK_BRAND_STYLE":
                self.bar_restart = True
            self.show(self.mode)
        root("set", key, value, done=done)

    def say(self, text):
        if getattr(self, "status", None):
            self.status.set_text(text)

    def build_settings(self):
        h = self.header("Settings")
        tab = getattr(self, "settings_tab", "general")
        if tab not in dict(SETTINGS_TABS):
            tab = self.settings_tab = "general"
        left = self.conf.get("OMK_HANDEDNESS") == "left"
        tabs = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=0)
        for key, label in SETTINGS_TABS:
            b = self.button(label, lambda _b, k=key: self.settings_switch(k), "seg", on=(key == tab))
            ctx = b.get_style_context()
            ctx.add_class("tab")  # a narrower padding: the six tabs fit portrait at Large on a line of their own
            tabs.pack_start(b, False, False, 0)
        h.pack_start(tabs, False, False, 24)
        # The three tabs fit beside the title down to portrait at Large (810 logical px, about 790
        # needed); a header that is wider anyway (a bigger font) gets the tabs on a line of their own
        # instead of pushing the close button off the screen.
        h.show_all()  # GTK 3 measures a hidden widget as 0 px wide
        if h.get_preferred_width()[1] > self.page_width():
            h.remove(tabs)
            tabs.set_margin_top(10)
            tabs.set_margin_start(HEAD_EDGE + HEAD_BTN + 24 if left else 36)  # under the title
            self.page.pack_start(tabs, False, False, 0)
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=14)
        box.set_margin_top(14 - TAB_GAP)  # the first row 14 px under the tabs, as before
        box.set_margin_start(12 if left else 48)  # the scroll column's side: a small margin
        box.set_margin_end(48 if left else 12)
        box.set_margin_bottom(12)
        {"display": self.build_display, "network": self.build_network, "bluetooth": self.build_bluetooth,
         "usb": self.build_usb, "update": self.build_update,
         "general": self.build_general}[tab](box)
        self.status = Gtk.Label(label="", xalign=0)
        self.status.get_style_context().add_class("note")
        box.pack_start(self.status, False, False, 0)
        sw = Gtk.ScrolledWindow()
        sw.set_kinetic_scrolling(False)
        sw.set_overlay_scrolling(False)
        sw.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        sw.add(box)
        sw.set_margin_top(TAB_GAP)  # rows scroll out of sight TAB_GAP below the tabs, never into them
        self.page.pack_start(self.scrolled(sw), True, True, 0)

    def settings_switch(self, tab):
        self.gpu_ask = None
        self.settings_tab = tab
        self.color_apps_edit = False
        self.show("settings")

    def display_state(self):
        """omarkable-display's state (the daemon's file), else the saved choices."""
        try:
            with open(os.path.join(RUN, "omarkable-display.json")) as f:
                return json.load(f)
        except (OSError, ValueError):
            c = self.conf
            lv = c.get("OMK_COLOR", "wallpaper")  # an older build's level: what the ticks start from
            chosen = c.get("OMK_COLOR_BAR") in ("on", "off") or c.get("OMK_COLOR_WALLPAPER") in ("on", "off")
            return {"level": c.get("OMK_REFRESH_LEVEL", "calm"), "color": lv,
                    "color_bar": c.get("OMK_COLOR_BAR") or ("on" if lv in ("bar", "wallpaper", "all") else "off"),
                    "color_wallpaper": c.get("OMK_COLOR_WALLPAPER") or ("on" if lv in ("wallpaper", "all") else "off"),
                    "color_apps": "all" if lv == "all" and not chosen else c.get("OMK_COLOR_APPS", "auto"),
                    "rotation": c.get("OMK_ROTATION", "auto"), "keyboard_landscape": c.get("OMK_KEYBOARD_LANDSCAPE", "off"),
                    "profile": c.get("OMK_POWER_PROFILE", "balanced"), "autosleep": {"10": "15"}.get(c.get("OMK_AUTOSLEEP", "30"), c.get("OMK_AUTOSLEEP", "30")),
                    "size": {"1.5": "compact", "1.75": "medium", "2": "large"}.get(c.get("OMK_SCALE", "1.75"), ""),
                    "menu_text": c.get("OMK_MENU_TEXT", "medium"), "orientation": "", "sleep_supported": False,
                    "bar": c.get("OMK_BAR_BACKGROUND", "transparent")}

    def display_set(self, cmd, value, *more):
        self.say("Applying...")
        if cmd == "palm":  # the daemon tells the grid as well; this page redraws once, when it is done
            self.shown_palm = value

        def done(rc, _o, err):
            self.say("Done." if rc == 0 else "Not applied: " + (err.strip().splitlines() or ["failed"])[-1])
            if self.mode == "settings":
                GLib.timeout_add(200, lambda: (self.show("settings"), False)[1])
        run_bg(["omarkable-display", cmd, value] + list(more), done=done)

    def color_apps_open(self, on):
        self.color_apps_edit = on
        self.show("settings")

    def build_color_apps(self, box, d):
        """Settings > Display & power > Color apps: Edit: a checkbox per known app (omarkable's list and
        the installed apps), All apps, and omarkable's list again (forgets the user's changes)."""
        try:
            apps = json.loads(subprocess.run(["omarkable-display", "color-apps", "known"], capture_output=True,
                                             text=True, timeout=10).stdout or "[]")
        except (OSError, ValueError, subprocess.SubprocessError):
            apps = []
        mode = d.get("color_apps", "auto")
        self.row(box, "Color apps", [self.button("Back", lambda *_: self.color_apps_open(False), "seg"),
                                     self.button("All apps", lambda *_: self.display_set(
                                         "color-apps", "auto" if mode == "all" else "all"), "seg", on=(mode == "all")),
                                     self.button("omarkable's list", lambda *_: self.display_set("color-apps", "reset"), "seg")])
        lab = Gtk.Label(label="A ticked app's window is in color whenever it is on the screen; the others stay "
                              "black and white and redraw faster." + (" Apps is unticked under Color." if mode == "off" else ""),
                        xalign=0)
        lab.get_style_context().add_class("note")
        lab.set_line_wrap(True)
        self.row(box, "", [], note=lab)
        for a in apps:
            on = bool(a.get("on")) or mode == "all"
            self.row(box, "", [self.button(("[x] " if on else "[  ] ") + a.get("name", a.get("id", "")),
                                           lambda _b, a=a: self.display_set("color-apps", "remove" if a.get("on") else "add",
                                                                            a.get("id", "")), "seg", on=on)],
                     note=None)

    def build_display(self, box):
        """Display & power: each row applies at once through omarkable-display (docs/rootfs.md)."""
        d = self.display_state()
        if getattr(self, "color_apps_edit", False):
            return self.build_color_apps(box, d)

        def dseg(key, cmd, choices):
            cur = d.get(key)
            return [self.button(lab, lambda _b, v=v: self.display_set(cmd, v), "seg", on=(v == cur)) for v, lab in choices]

        def note(text):
            lab = Gtk.Label(label=text, xalign=0)
            lab.get_style_context().add_class("note")
            lab.set_line_wrap(True)  # a long note must not widen the page past the screen
            return lab
        self.row(box, "Refresh", dseg("level", "level", [("calm", "Calm"), ("balanced", "Balanced"), ("crisp", "Crisp")])
                 + [self.button("Full refresh now", lambda *_: self.refresh("full"), "seg")])
        self.row(box, "", [], note=note({"calm": "Calm: cleans up only after real pauses, fewest flashes",
                                         "balanced": "Balanced: cleans a finished line after a short pause",
                                         "crisp": "Crisp: always clean, flashes more often"}.get(d.get("level"), "")))
        # Color: three ticks (each a toggle), what each costs in the note under them.
        ticks = {"bar": d.get("color_bar") == "on", "wallpaper": d.get("color_wallpaper") == "on",
                 "apps": d.get("color_apps", "auto") != "off"}
        # A Transparent bar shows the wallpaper through its strip, which the panel then draws like the
        # wallpaper (omarkable-display zone_ticks): the Status bar tick shows the Wallpaper's, greyed out.
        clear = d.get("bar", "transparent") != "solid"
        if clear:
            ticks["bar"] = ticks["wallpaper"]
        cbuttons = [self.button(lab, lambda _b, k=k: self.display_set("color", k, "off" if ticks[k] else "on"),
                                "seg", on=ticks[k])
                    for k, lab in (("bar", "Status bar"), ("wallpaper", "Wallpaper"), ("apps", "Apps"))]
        cbuttons[0].set_sensitive(not clear)
        self.row(box, "Color", cbuttons)
        self.row(box, "", [], note=note("Ticked parts are in color; color redraws more slowly there. Wallpaper: "
                                        "wherever no window covers it, typing stays fast"
                                        + (". Status bar: Follows Wallpaper while the bar is transparent" if clear else "")))
        if "color-apps" in display_rows(full_mode()):
            mode = d.get("color_apps", "auto")
            n = len(d.get("color_apps_list") or [])
            self.row(box, "Color apps", [self.button("Edit", lambda *_: self.color_apps_open(True), "seg")],
                     note(("every window" if mode == "all" else "%d apps: drawing, photo and PDF apps, the browser" % n
                           if n else "drawing, photo and PDF apps, the browser") if mode != "off" else "Apps is unticked"))
        self.row(box, "Rotation", dseg("rotation", "rotation", [("auto", "Auto"), ("locked", "Locked")]),
                 note(("now " + d["orientation"].replace("-", " ")) if d.get("orientation") else ""))
        self.row(box, "Folio keyboard", dseg("keyboard_landscape", "keyboard-landscape",
                                             [("on", "Keeps landscape"), ("off", "Rotates too")]))
        # Interface size: sway's output scale (everything); Menu text: the Omarchy menu's type only.
        self.row(box, "Interface size", dseg("size", "size", [("compact", "Compact"), ("medium", "Medium"),
                                                               ("large", "Large")]))
        self.row(box, "Menu text", dseg("menu_text", "menu-text", [("small", "Small"), ("medium", "Medium"),
                                                                   ("large", "Large")]))
        self.row(box, "", [], note=note("Interface size scales everything on screen; Menu text only the Omarchy menu"))
        # Status bar: upstream's bar background, none (as shipped) or opaque (the operator, 2026-12-27:
        # "currently background photos seep through it, some users may like it not to be transparent").
        self.row(box, "Status bar", dseg("bar", "bar", [("transparent", "Transparent"), ("solid", "Solid")]))
        self.row(box, "", [], note=note("Solid puts the theme's background color behind the bar"))
        self.row(box, "Power profile", dseg("profile", "profile", [("saver", "Saver"), ("balanced", "Balanced"),
                                                                    ("performance", "Performance")]))
        rows = display_rows(full_mode())
        if "autosleep" in rows:
            self.row(box, "Auto-sleep", dseg("autosleep", "autosleep", [("5", "5 min"), ("15", "15 min"), ("30", "30 min"),
                                                                         ("45", "45 min"), ("60", "60 min"), ("off", "Never")]))
        if "sleep-note" in rows:
            self.row(box, "Sleep", [], note=note("Light mode keeps the tablet awake; the power key locks. "
                                                 "Go to reMarkable to let it sleep."))
        if "pen-asleep" in rows:
            # The Marker's charger, awake and asleep (the owner's two rows, 2026-12-30; the rule is the
            # reMarkable OS's): simple steps like the front light's; on a charger it always charges.
            below = self.conf.get("OMK_PEN_ASLEEP_BELOW", PEN_ASLEEP_DEFAULTS["OMK_PEN_ASLEEP_BELOW"])
            if below in PEN_ASLEEP_OLD:
                below = self.conf["OMK_PEN_ASLEEP_BELOW"] = PEN_ASLEEP_OLD[below]
            self.row(box, "Charge the Marker when it is below",
                     self.seg("OMK_PEN_ASLEEP_BELOW", PEN_ASLEEP_BELOW,
                              default=PEN_ASLEEP_DEFAULTS["OMK_PEN_ASLEEP_BELOW"]), wrap=True)
            tablet = self.seg("OMK_PEN_ASLEEP_TABLET", PEN_ASLEEP_TABLET,
                              default=PEN_ASLEEP_DEFAULTS["OMK_PEN_ASLEEP_TABLET"])
            for b in tablet:
                b.set_sensitive(below != "off")
            self.row(box, "Only if the tablet is above", tablet, wrap=True)
            self.row(box, "", [], note=note("As on reMarkable: to 80 %, at most 30 min at a time; "
                                            "on a charger always, to 95 %"))
        if "charging" in rows:
            # Battery care (the owner's rows, 2026-12-30): Full charges to 100 % as always (the default), with
            # Overnight to keep a wall charger's night at 80 %; Limit stops at 80 or 90 %. The rows that mean
            # nothing for the choice are greyed out, as the Marker's are.
            charge = self.conf.get("OMK_CHARGE", "full")
            self.row(box, "Charging", self.seg("OMK_CHARGE", CHARGING, default="full"), wrap=True)
            lim = self.seg("OMK_CHARGE_LIMIT", CHARGE_LIMITS, default="80")
            for b in lim:
                b.set_sensitive(charge == "limit")
            self.row(box, "Limit to", lim, wrap=True)
            night = self.seg("OMK_CHARGE_OVERNIGHT", OVERNIGHT, default="off")
            for b in night:
                b.set_sensitive(charge != "limit")
            self.row(box, "Overnight", night, wrap=True)
            self.row(box, "", [], note=note("Overnight, on a wall charger: 80 % from midnight, full by 07:00"))
        # Front light: the session user is in the frontlight group and writes sysfs directly.
        self.light_lab = Gtk.Label(label="")
        self.light_lab.get_style_context().add_class("big")
        self.light_lab.set_size_request(110, -1)
        self.row(box, "Front light", [self.button("-", lambda *_: self.light_step(-1), "seg"), self.light_lab,
                                      self.button("+", lambda *_: self.light_step(1), "seg"),
                                      self.button("Off", lambda *_: self.light_set(0), "seg"),
                                      self.button("Max", lambda *_: self.light_set(100), "seg")])
        self.light_show()
        if "gpu" not in rows:
            return
        # Graphics acceleration (full mode): the GPU is switched on by a kernel's device trees, so a
        # change is a kernel switch plus a restart. A tap opens a confirm card under the row (the
        # measured numbers, docs/hardware.md section 2.3); its Turn on/off button runs omarkable-gpu's
        # switch through the root helper: the kernel's dry run, then exactly that plan, with its one
        # armed attempt and fallback. No terminal, no plan id or typed phrase on the screen.
        g = self.status_later("gpu")
        if g is None:
            self.row(box, "Graphics acceleration", [self.reading()])
            return
        gst = g.get("state", "unavailable")
        missing = g.get("gpu_kernel") == "missing" and gst == "off"
        if gst in ("on", "off"):
            gpu = [self.button(lab, lambda _b, v=v: self.gpu_tap(v, gst), "seg", on=(v == gst))
                   for v, lab in (("off", "Off"), ("on", "On"))]
            if missing:
                gpu[1].set_sensitive(False)
            gnote = GPU_NOTE
            if missing:
                gnote += " " + (g.get("gpu_kernel_reason") or "This release has no GPU kernel.")
        else:
            gpu = [self.button("Full mode with omarkable's kernel only", lambda *_: None, "seg")]
            gpu[0].set_sensitive(False)
            gnote = ""
        self.row(box, "Graphics acceleration", gpu)
        self.row(box, "", [], note=note(gnote))
        a = getattr(self, "gpu_ask", None)
        if a and gst in ("on", "off") and a["want"] != gst:
            self.gpu_card(box, a)

    def gpu_card(self, box, a):
        """The confirm card for a Graphics acceleration switch (gpu_ask: want, phase, reason)."""
        t = gpu_card_text(a["want"], a["phase"], a.get("reason", ""))
        card = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12)
        card.get_style_context().add_class("card")
        card.set_margin_start(230)  # under the buttons, not the row names
        card.set_margin_top(8)
        for text, cls in ((t["title"], "cardtitle"), (t["body"], "cardbody"), (t["cite"], "note"), (t["status"], "cardbody")):
            if not text:
                continue
            lab = Gtk.Label(label=text, xalign=0)
            lab.set_line_wrap(True)
            if cls:
                lab.get_style_context().add_class(cls)
            card.pack_start(lab, False, False, 0)
        line = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=0)
        self.gpu_keep = None
        for label, what in t["buttons"]:
            b = self.button(label, lambda _b, w=what: self.gpu_go() if w == "go" else self.gpu_cancel(), "seg")
            if what == "go" and a["phase"] != "ready":
                b.set_sensitive(False)  # checking: the dry run has not answered yet
            if what == "keep":
                self.gpu_keep = b
            line.pack_start(b, False, False, 0)
        if t["buttons"]:
            card.pack_start(line, False, False, 0)
        box.pack_start(card, False, False, 0)

    def gpu_tap(self, v, gst):
        if v == gst:
            return
        self.gpu_ask = {"want": v, "phase": "checking", "reason": ""}
        self.gpu_refresh(focus=True)

        def done(rc, out, err):
            a = getattr(self, "gpu_ask", None)
            if not a or a["want"] != v or a["phase"] != "checking":
                return
            ok, reason = gpu_answer(out, err)
            a["phase"], a["reason"] = ("ready", "") if ok else ("blocked", reason)
            self.gpu_refresh(focus=ok)
        root("gpu", "check", v, done=done, timeout=120)

    def gpu_go(self):
        a = getattr(self, "gpu_ask", None)
        if not a or a["phase"] != "ready":
            return
        a["phase"] = "switching"
        self.gpu_refresh()

        def done(rc, out, err):
            ok, reason = gpu_answer(out, err)
            if ok:
                return  # the restart is under way; the card keeps saying so
            a["phase"], a["reason"] = "failed", reason
            self.gpu_refresh()
        root("gpu", "switch", a["want"], done=done, timeout=900)

    def gpu_cancel(self):
        self.gpu_ask = None
        if self.visible and self.mode == "settings":
            self.show("settings")

    def gpu_refresh(self, focus=False):
        """Build the page again with the card (the scroll position is kept), then bring the card into
        view; focus on the Keep button, the default choice."""
        if not (self.visible and self.mode == "settings" and getattr(self, "settings_tab", "") == "display"):
            return
        self.show("settings")

        def later():
            adj = self.page_adjustment()
            if adj is not None:
                self.scroll_to(adj, adj.get_upper() - adj.get_page_size())
            if focus and getattr(self, "gpu_keep", None) is not None:
                self.gpu_keep.grab_focus()
            return False
        GLib.timeout_add(150, later)

    def build_general(self, box):
        # The styles and, while none is saved, the style in use (styles.json's default: omarchy, Omarchy's
        # own lettering) come from omarkable-brand after the page is drawn (status_later).
        styles = self.status_later("styles")
        cur = self.conf.get("OMK_BRAND_STYLE")
        if cur is None:
            cur = self.status_later("style")
        err = self.status_error.get("styles") or (self.status_error.get("style") if "OMK_BRAND_STYLE" not in self.conf else None)
        if err and not styles:
            self.row(box, "Style", [], self.note("Could not read the styles (omarkable-brand: %s). Settings asks again "
                                                 "when it opens." % err))
        elif styles is None or cur is None:
            self.row(box, "Style", [self.reading()])
        elif styles:
            if "OMK_BRAND_STYLE" not in self.conf:
                self.conf["OMK_BRAND_STYLE"] = cur if cur in dict(styles) else styles[0][0]
            self.row(box, "Style", self.seg("OMK_BRAND_STYLE", styles, ["omarkable-brand", "apply", "--no-bar"]))
        # Omarchy's model (omarkable-keyboard): every desktop shortcut is Super. Mac style makes the
        # Cmd key Super; PC style keeps Ctrl for copy and paste and picks the Super key.
        kb = ["omarkable-keyboard", "apply"]
        mods = [("meta", "reMarkable key"), ("alt", "Left Alt"), ("capslock", "Caps Lock")]
        self.row(box, "Shortcuts", self.seg("OMK_CMD_STYLE", [("mac", "Mac"), ("pc", "PC")], kb, default="pc"))
        if self.conf.get("OMK_CMD_STYLE", "pc") == "mac":
            kb_text = "Mac: Left Alt = Cmd key (Cmd+W, Cmd+C, Cmd+V, Cmd+Space)"
        else:
            sup = dict(mods).get(self.conf.get("OMK_MOD_KEY", "meta"), "reMarkable key")
            kb_text = "PC: Ctrl+C/Ctrl+V as usual, Super is " + ("the " + sup if sup == "reMarkable key" else sup)
        kb_note = Gtk.Label(label=kb_text, xalign=0)
        kb_note.set_line_wrap(True)
        kb_note.get_style_context().add_class("note")
        self.row(box, "", [], note=kb_note)
        if self.conf.get("OMK_CMD_STYLE", "pc") != "mac":
            self.row(box, "Super key", self.seg("OMK_MOD_KEY", mods, kb))
        self.row(box, "Hand", self.seg("OMK_HANDEDNESS", [("right", "Right"), ("left", "Left")]))
        # Palm rejection (omarkable-display palm; the reMarkable key switches the same two).
        pcur, pnote = palm_row(self.display_state(), self.conf)
        self.shown_palm = pcur  # what the row shows: `omarkable-grid palm` redraws only when it differs
        self.row(box, "Palm rejection", [self.button(lab, lambda _b, v=v: v != pcur and self.display_set("palm", v), "seg", on=(v == pcur))
                                         for v, lab in (("auto", "Auto"), ("on", "On"))], self.note(pnote))
        self.row(box, "Tools", [self.button("On-screen keyboard", lambda *_: self.tool(["omarkable-osk", "toggle"]), "seg"),
                                self.button("Screenshot", lambda *_: self.tool(["sh", "-c", "sleep 1.5; exec omarkable-screenshot"]), "seg"),
                                self.button("Restart bar", lambda *_: self.restart_bar(), "seg"),
                                self.button("Reset bar", lambda *_: self.reset_bar(), "seg")])
        self.row(box, "Help", [self.button("Key bindings", lambda *_: self.tool(["omarkable-keybindings"]), "seg"),
                               self.button("Tour", lambda *_: self.tool(["omarkable-firstrun", "--tour"]), "seg")])
        # First-run answers: the time zone, and the PIN on its own screens (Set PIN when none is set,
        # else Change PIN and Remove PIN, which ask the current one first), never the whole wizard.
        try:
            tz = os.readlink("/etc/localtime").split("/zoneinfo/", 1)[1]
        except (OSError, IndexError):
            tz = "not set"
        tz_note = Gtk.Label(label=tz.replace("_", " "), xalign=0)
        tz_note.get_style_context().add_class("note")
        self.row(box, "Time zone", [self.button("Change", lambda *_: self.tool(["omarkable-firstrun", "--timezone"]), "seg")], tz_note)
        has_pin = os.path.exists("/var/lib/omarkable/state/pin.hash")
        if has_pin:
            pin_b = [self.button(GL["key"] + "  Change PIN", lambda *_: self.tool(["omarkable-firstrun", "--pin"]), "seg"),
                     self.button("Remove PIN", lambda *_: self.tool(["omarkable-firstrun", "--remove-pin"]), "seg")]
        else:
            pin_b = [self.button(GL["key"] + "  Set PIN", lambda *_: self.tool(["omarkable-firstrun", "--pin"]), "seg")]
        self.row(box, "PIN", pin_b)
        # The power menu (also the Omarchy menu's System entry): each action needs a second tap within 4 s.
        self.power_b = {}
        for what, glyph, label in (("lock", "lock", "Lock"), ("reboot", "reboot", "Reboot"),
                                   ("poweroff", "power", "Power off"), ("remarkable", "exit", "Go to reMarkable")):
            self.power_b[what] = self.button(GL[glyph] + "  " + label, lambda _b, w=what: self.power(w), "seg")
        self.row(box, "Power", [self.power_b[w] for w in ("lock", "reboot", "poweroff")])
        self.row(box, "reMarkable", [self.power_b["remarkable"]])

    # --- Update (docs/update.md): omarkable's own updater, then Omarchy's own update ---
    def build_update(self, box):
        """Update: an omarkable section (the block General had) and an Omarchy section, upstream's own
        status, check and update. Both read local files only while drawn; the checks run on a tap."""
        self.section(box, "omarkable")
        self.omk_update_rows(box)
        self.section(box, "Omarchy")
        self.omarchy_rows(box)

    def section(self, box, title):
        lab = Gtk.Label(label=title, xalign=0)
        lab.get_style_context().add_class("section")
        box.pack_start(lab, False, False, 0)

    def update_here(self):
        return self.visible and self.mode == "settings" and getattr(self, "settings_tab", "") == "update"

    def update_redraw(self, text):
        """After a check: draw the tab again with the new state (only while it is on screen), then say text."""
        if self.update_here():
            self.show("settings")
        self.say(text)

    def omk_update_rows(self, box):
        """omarkable-update: the version, the channel and the last check (no network); Check for updates
        runs the check here, Update now opens the update menu (check, changelog, update, channel, rollback)
        in a terminal, the same as Omarchy menu > Update > omarkable."""
        st = omk_update_status()
        ver, seen = omk_update_text(st)
        self.row(box, "Version", [], note=self.note(ver))
        if st.get("installed"):
            # The whole version: the commit it was built from, -dirty for a modified tree.
            self.row(box, "Details", [], note=self.note(st["installed"]))
        self.row(box, "Last check", [], note=self.note(seen))
        b = [self.button(GL["refresh"] + "  Check for updates", lambda *_: self.omk_check(), "seg"),
             self.button("Update now", lambda *_: self.tool(["omarkable-update", "tui"]), "seg")]
        if st.get("rollback"):
            b.append(self.button("Roll back to " + omk_version_short(st["rollback"]),
                                 lambda *_: self.tool(["omarkable-update", "tui", "rollback"]), "seg"))
        self.row(box, "Update", b)
        auto = "on" if st.get("auto") else "off"
        self.row(box, "Daily check", [self.button(lab, lambda _b, v=v: v != auto and self.omk_auto(v), "seg", on=(v == auto))
                                      for v, lab in (("off", "Off"), ("on", "On"))], self.note(OMK_AUTO_NOTE))

    def omk_check(self):
        """The check as root through the one sudo rule without the PIN (sudoers 31-omarkable-update)."""
        self.say("Checking for omarkable updates...")

        def done(rc, out, err):
            lines = [ln for ln in ((out or "") + "\n" + (err or "")).splitlines() if ln.strip()]
            self.update_redraw(lines[-1].replace("omarkable-update: ", "") if lines else
                               ("An update is available." if rc == 0 else "Up to date." if rc == 1 else "The check failed."))
        run_bg(["sudo", "-n", "/usr/local/bin/omarkable-update", "check"], done=done, timeout=300)

    def omk_auto(self, v):
        root("update-auto", v, done=lambda rc, _o, err: self.update_redraw(
            ("Daily check: %s." % v) if rc == 0 else "Not saved: " + (err.strip().splitlines() or ["sudo failed"])[-1]))

    def omarchy_rows(self, box):
        """Omarchy: the installed version and channel (upstream's omarchy-version and
        omarchy-version-channel), the last full system update (pacman's log), the last check; Check runs
        upstream's omarchy-update-available and counts the waiting packages, Update Omarchy opens
        upstream's own update in its floating terminal."""
        o = omarchy_status()
        ver = ("Omarchy %s, channel %s" % (o["version"], o["channel"] or "unknown")) if o["version"] else "Omarchy version unknown"
        self.row(box, "Version", [], note=self.note(ver))
        self.row(box, "Last update", [], note=self.note(o["last_update"] or "none recorded"))
        try:
            with open(OMARCHY_CHECK, encoding="utf-8") as f:
                c = json.load(f)
        except (OSError, ValueError):
            c = {}
        self.row(box, "Last check", [], note=self.note(omarchy_check_text(c if isinstance(c, dict) else {})))
        self.row(box, "Update", [self.button(GL["refresh"] + "  Check", lambda *_: self.omarchy_check_now(), "seg"),
                                 self.button("Update Omarchy", lambda *_: self.tool(OMARCHY_UPDATE_CMD), "seg")])
        self.row(box, "", [], note=self.note(OMARCHY_NOTE))

    def omarchy_check_now(self):
        self.say("Checking for Omarchy updates (a minute or so)...")

        def work():
            c = omarchy_check()
            try:
                os.makedirs(os.path.dirname(OMARCHY_CHECK), exist_ok=True)
                tmp = OMARCHY_CHECK + ".tmp"
                with open(tmp, "w", encoding="utf-8") as f:
                    json.dump(c, f)
                os.replace(tmp, OMARCHY_CHECK)
            except OSError:
                pass
            GLib.idle_add(lambda: (self.update_redraw(omarchy_check_text(c)), False)[1])
        threading.Thread(target=work, daemon=True).start()

    # --- Settings' slow status calls: the page is drawn first, the answers fill it in ---
    def status_later(self, key):
        """The last answer of STATUS_CALLS[key] for the page being built, None before the first (the row
        shows Reading...). The call runs after the page is drawn (a low priority idle, then run_bg) and an
        answer that differs from the one shown builds the page once more. Every other build asks again,
        so a page shows an older answer only until the helper has answered."""
        seen = self.status_seen.get(key)
        if key in self.status_pending and self.status_overdue(key):
            self.status_pending.discard(key)  # lost (a sleep and wake, a callback that raised): asked again below
            self.status_asked.pop(key, None)
        if self.status_quiet and (key in self.status_seen or key in self.status_pending):
            return seen
        if key in self.status_pending:
            self.status_again.add(key)
            return seen
        self.status_pending.add(key)
        self.status_n += 1
        n = self.status_n
        self.status_asked[key] = (n, time.monotonic())
        GLib.idle_add(lambda: (self.status_ask(key, n), False)[1], priority=GLib.PRIORITY_LOW)
        return seen

    def status_overdue(self, key):
        """The pending call of key was asked more than its timeout and STATUS_GRACE ago (CLOCK_MONOTONIC: a
        sleep does not count; the timer in status_ask gives up on it as well)."""
        asked = self.status_asked.get(key)
        return asked is None or time.monotonic() - asked[1] > STATUS_CALLS[key][3] + STATUS_GRACE

    def status_ask(self, key, n=None):
        argv, parse, fail, timeout, tab = STATUS_CALLS[key]
        if n is None:
            n = self.status_asked.get(key, (0, 0))[0]
        if key not in self.status_pending or self.status_asked.get(key, (n, 0))[0] != n:
            return  # given up (status_lost) or asked again before this idle ran

        def done(_rc, out, _err):
            try:
                value = parse(out)
            except Exception:  # noqa: BLE001  any parse error is the helper's failure value
                value = fail
            self.status_answer(key, n, value, None)
        try:
            run_bg(argv, done=done, timeout=timeout)
        except Exception as e:  # noqa: BLE001  a thread that cannot start: the failure, never Reading...
            self.status_answer(key, n, fail, "could not start: %s" % e)
            return
        GLib.timeout_add(int((timeout + STATUS_GRACE) * 1000), lambda: (self.status_lost(key, n, "no answer"), False)[1])

    def status_lost(self, key, n, why):
        """The call number n of key gave no answer in time: its row shows the failure (status_error says
        why) and the next build asks again. Nothing when it has answered or a newer call runs."""
        if key in self.status_pending and self.status_asked.get(key, (None, 0))[0] == n:
            sys.stderr.write("omarkable-grid: %s status (%s): %s after %d s\n" % (
                key, " ".join(STATUS_CALLS[key][0]), why, STATUS_CALLS[key][3] + STATUS_GRACE))
            self.status_answer(key, n, STATUS_CALLS[key][2], why)

    def status_answer(self, key, n, value, error):
        """Store key's answer (or its failure value with error), clear the pending call whatever happens,
        and build the shown tab again when the answer changed what it shows."""
        tab = STATUS_CALLS[key][4]
        if self.status_asked.get(key, (n, 0))[0] != n and key in self.status_pending:
            return  # a newer call of key runs: its answer counts
        self.status_pending.discard(key)
        self.status_asked.pop(key, None)
        old_err = self.status_error.get(key)
        if error:
            self.status_error[key] = error
        else:
            self.status_error.pop(key, None)
        changed = key not in self.status_seen or self.status_seen[key] != value or old_err != error
        self.status_seen[key] = value
        if key in self.status_again:
            self.status_again.discard(key)
            if error is None:
                self.status_later(key)
        if changed and self.visible and self.mode == "settings" and getattr(self, "settings_tab", "") == tab:
            self.status_quiet = True
            try:
                self.show("settings")
            except Exception:  # noqa: BLE001  a build that fails must not leave the next answers unshown
                import traceback
                traceback.print_exc()
            finally:
                self.status_quiet = False

    def reading(self):
        """The placeholder of a row whose status helper has not answered yet."""
        b = self.button(STATUS_READING, lambda *_: None, "seg")
        b.set_sensitive(False)
        return b

    def note(self, text, wrap=True):
        lab = Gtk.Label(label=text, xalign=0)
        lab.get_style_context().add_class("note")
        lab.set_line_wrap(wrap)  # a long note must not widen the page past the screen
        return lab

    def build_network(self, box):
        """Network: Wi-Fi (On, Off, the networks, joining one), with Wake on LAN under it. Wi-Fi goes
        through omarkable-settings-root wifi: iwd in full mode, the reMarkable's NetworkManager in
        light mode."""
        self.wifi_lab = self.note("reading...", wrap=False)
        self.wifi_lab.set_ellipsize(Pango.EllipsizeMode.END)  # an error text must not widen the page
        self.wifi_lab.set_max_width_chars(34)
        self.wifi_b = {v: self.button(lab, lambda _b, v=v: self.wifi_power(v), "seg") for v, lab in (("on", "On"), ("off", "Off"))}
        self.row(box, "Wi-Fi", [self.wifi_b["on"], self.wifi_b["off"]], self.wifi_lab)
        self.wifi_status()
        # Wake on LAN (omarkable-display wake-net): Wake-on-WLAN armed for each sleep, off by default.
        sens, cur, now = wake_lan_row(full_mode(), self.display_state(), self.conf)
        wake = [self.button(lab, lambda _b, v=v: v != cur and self.display_set("wake-net", v), "seg", on=(sens and v == cur))
                for v, lab in (("off", "Off"), ("on", "On"))]
        for b in wake:
            b.set_sensitive(sens)
        self.row(box, "Wake on LAN", wake, self.note(now))
        self.row(box, "", [], note=self.note(WAKE_LAN_NOTE))
        # What wakes it (omarkable-display wake-net-filter): a magic packet only by default.
        fsens, fcur, fnow = wake_filter_row(full_mode(), self.display_state(), self.conf, wake_filter_switch())
        wf = [self.button(lab, lambda _b, v=v: v != fcur and self.display_set("wake-net-filter", v), "seg",
                          on=(fsens and v == fcur)) for v, lab, _line in WAKE_FILTER_CHOICES]
        for b in wf:
            b.set_sensitive(fsens)
        self.row(box, "Wakes on", wf, self.note(fnow))
        for _v, _lab, line in WAKE_FILTER_CHOICES:
            self.row(box, "", [], note=self.note(line))
        self.printers_row(box)  # Printers (apps/printing)
        self.nettui_row(box, "wifi")  # impala (apps/nettui)
        # The networks, in the tab itself; a tap joins one (a password prompt for a new secured one).
        self.wifi_note = self.note("")
        self.row(box, "Networks", [self.button("Scan", lambda *_: self.wifi_scan(True), "seg")], self.wifi_note)
        self.wbox = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        self.wbox.set_margin_start(230)  # under the buttons, not the row names
        box.pack_start(self.wbox, False, False, 0)
        self.wifi_scan(False)

    def printers_row(self, box):
        """Settings > Network > Printers (apps/printing): Open starts Print Settings
        (system-config-printer, upstream's printer UI); the note counts the printers CUPS sees
        (`lpstat -e`: its queues plus the driverless printers on the network)."""
        sens, text = printers_state(full_mode(), os.access(PRINTERS_UI, os.X_OK))
        note = self.note(text)
        b = self.button("Open", lambda *_: self.open_printers(), "seg")
        b.set_sensitive(sens)
        self.row(box, "Printers", [b], note)
        if sens:  # the page may be gone when lpstat answers (a tab change rebuilds it)
            run_bg(["lpstat", "-e"], done=lambda rc, out, _e: note.get_parent() is not None and note.set_text(printers_found(rc, out)))

    def open_printers(self):
        spawn([PRINTERS_UI])
        self.quit()

    def nettui_row(self, box, kind):
        """Settings > Network > Wi-Fi TUI and Settings > Bluetooth > Bluetooth TUI (apps/nettui): Open in
        terminal starts impala or bluetui through omarkable-nettui, and Settings closes."""
        tui, title = NETTUI[kind]
        sens, text = nettui_state(full_mode(), shutil.which(tui) is not None)
        b = self.button("Open in terminal", lambda *_: self.open_nettui(kind), "seg")
        b.set_sensitive(sens)
        self.row(box, title, [b], self.note(text))

    def open_nettui(self, kind):
        spawn(["omarkable-nettui", kind])
        self.quit()

    # --- Bluetooth (Settings > Bluetooth; omarkable-bt, apps/bluetooth) ---
    def build_bluetooth(self, box):
        """Bluetooth: On, Off, then the devices: paired ones (Connect or Disconnect, Forget) and the
        nearby ones a scan heard (a tap pairs; a keyboard shows the code to type). Device names are
        shown here only, never written anywhere."""
        self.bt_lab = self.note("reading...", wrap=False)
        self.bt_lab.set_ellipsize(Pango.EllipsizeMode.END)
        self.bt_lab.set_max_width_chars(34)
        self.bt_b = {v: self.button(lab, lambda _b, v=v: self.bt_power(v), "seg") for v, lab in (("on", "On"), ("off", "Off"))}
        self.row(box, "Bluetooth", [self.bt_b["on"], self.bt_b["off"]], self.bt_lab)
        self.row(box, "", [], note=self.note(BT_NOTE))
        self.nettui_row(box, "bluetooth")  # bluetui (apps/nettui)
        self.bt_note = self.note("")
        self.row(box, "Devices", [self.button("Scan", lambda *_: self.bt_scan(True), "seg")], self.bt_note)
        self.btbox = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        self.btbox.set_margin_start(230)  # under the buttons, not the row names
        box.pack_start(self.btbox, False, False, 0)
        self.bt_confirm = None
        self.bt_status()

    def bt_here(self):
        return self.visible and self.mode == "settings" and getattr(self, "settings_tab", "") == "bluetooth"

    def bt_say(self, text):
        if getattr(self, "bt_note", None) is not None:
            self.bt_note.set_text(text)

    def bt_status(self):
        lab, btns = self.bt_lab, self.bt_b

        def done(rc, out, err):
            try:
                st = json.loads(out)
            except ValueError:
                st = {}
            if not isinstance(st, dict) or "hardware" not in st:
                lab.set_text("Bluetooth: " + ((err.strip().splitlines() or ["unavailable"])[-1].replace("omarkable-bt: ", "")[:60]))
                self.bt_on = False
                return
            self.bt_on = bool(st.get("powered"))
            if not self.bt_on:
                t = "off"
            elif st.get("connected"):
                t = "on, connected: " + ", ".join(d.get("name") or d.get("address", "") for d in st["connected"])
            else:
                t = "on, %d paired" % st.get("paired", 0)
            lab.set_text(t)
            for v, b in btns.items():
                ctx = b.get_style_context()
                if (v == "on") == self.bt_on:
                    ctx.add_class("on")
                else:
                    ctx.remove_class("on")
            if lab.get_parent() is not None and self.bt_here():
                self.bt_scan(False)
        run_bg(BT_CLI + ["status"], done=done)

    def bt_power(self, v):
        self.bt_lab.set_text("turning %s..." % v)
        self.bt_found = None

        def done(rc, _o, err):
            if rc != 0:
                self.bt_lab.set_text((err.strip().splitlines() or ["Bluetooth %s failed" % v])[-1].replace("omarkable-bt: ", "")[:80])
                return
            self.bt_status()
        run_bg(BT_CLI + [v], done=done)

    def bt_scan(self, force):
        """The list: the last scan again within BT_KEEP s (a tap rebuilds the tab), else the paired
        devices at once and, on Scan, BT_SCAN s of listening, one scan at a time."""
        if getattr(self, "bt_proc", None):
            return  # a pairing owns the list
        if not getattr(self, "bt_on", False):
            self.bt_show([], "Bluetooth is off.")
            return
        found, at = getattr(self, "bt_found", None), getattr(self, "bt_at", 0)
        if found is not None and not force and time.monotonic() - at < BT_KEEP:
            self.bt_show(found)
            return
        if getattr(self, "bt_scanning", False):
            self.bt_say("Scanning...")
            return
        if not force:
            run_bg(BT_CLI + ["list"], done=lambda rc, out, _e: self.bt_listed(rc, out, scan=False))
            return
        self.bt_scanning = True
        self.bt_say("Scanning for %d s..." % BT_SCAN)
        run_bg(BT_CLI + ["scan", str(BT_SCAN)], done=lambda rc, out, _e: self.bt_listed(rc, out, scan=True))

    def bt_listed(self, rc, out, scan):
        if scan:
            self.bt_scanning = False
        try:
            res = json.loads(out)
        except ValueError:
            res = {}
        devs = res.get("devices", []) if isinstance(res, dict) else (res if isinstance(res, list) else [])
        if scan and rc == 0:
            self.bt_found, self.bt_at = devs, time.monotonic()
        if not self.bt_here():
            return
        if rc != 0:
            self.bt_say("Bluetooth: " + (res.get("error", "unavailable") if isinstance(res, dict) else "unavailable"))
            return
        self.bt_show(devs, None if scan else ("Tap Scan to find nearby devices." if not devs else None))

    def bt_show(self, devs, text=None):
        box = getattr(self, "btbox", None)
        if box is None or getattr(self, "bt_proc", None):
            return
        for c in box.get_children():
            box.remove(c)
        rows = bt_rows(devs)
        self.bt_say(text or ("%d devices. Tap a nearby one to pair it." % len(rows) if rows else "No devices found."))
        for r in rows:
            if r["actions"] == ["pair"]:
                b = self.button(GL["bluetooth"] + "   " + r["text"], lambda _b, r=r: self.bt_pair(r["address"], r["name"]), "netrow")
                b.get_child().set_xalign(0)
                box.pack_start(b, False, False, 0)
                continue
            line = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=0)
            lab = Gtk.Label(label=r["text"], xalign=0)
            lab.get_style_context().add_class("big")
            lab.set_ellipsize(Pango.EllipsizeMode.END)
            line.pack_start(lab, True, True, 0)
            for a in r["actions"]:
                name = {"connect": "Connect", "disconnect": "Disconnect", "forget": "Forget"}[a]
                if a == "forget":
                    b = self.button(name, lambda bb, r=r: self.bt_forget(r["address"], bb), "seg")
                else:
                    b = self.button(name, lambda _b, a=a, r=r: self.bt_do(a, r["address"]), "seg")
                line.pack_start(b, False, False, 0)
            line.set_margin_top(6)
            line.set_margin_bottom(6)
            box.pack_start(line, False, False, 0)
        box.show_all()

    def bt_do(self, verb, addr):
        self.bt_say({"connect": "Connecting...", "disconnect": "Disconnecting...", "forget": "Forgetting..."}[verb])

        def done(rc, out, err):
            if not self.bt_here():
                return
            if rc != 0:
                try:
                    msg = json.loads(out).get("error")
                except (ValueError, AttributeError):
                    msg = None
                self.bt_say(msg or (err.strip().splitlines() or ["%s failed" % verb])[-1].replace("omarkable-bt: ", ""))
                return
            self.bt_found = None
            self.bt_status()
        run_bg(BT_CLI + [verb, addr], done=done)

    def bt_forget(self, addr, b):
        if self.bt_confirm != addr:
            self.bt_confirm = addr
            b.set_label("Tap again: forget")
            b.get_style_context().add_class("on")

            def undo():
                if self.bt_confirm == addr:
                    self.bt_confirm = None
                    if b.get_parent() is not None:
                        b.set_label("Forget")
                        b.get_style_context().remove_class("on")
                return False
            GLib.timeout_add_seconds(4, undo)
            return
        self.bt_confirm = None
        self.bt_do("forget", addr)

    def bt_pair(self, addr, name):
        """Pair, trust and connect through omarkable-bt pair, reading its events line by line: a
        keyboard's code appears big while the user types it on the keyboard."""
        box = self.btbox
        for c in box.get_children():
            box.remove(c)
        self.bt_say("Pairing with %s..." % (name or addr))
        self.bt_code = Gtk.Label(label="", xalign=0)
        self.bt_code.get_style_context().add_class("passkey")
        self.bt_code.set_line_wrap(True)
        self.bt_hint = self.note("Keep the device in pairing mode, close to the tablet.")
        box.pack_start(self.bt_code, False, False, 12)
        box.pack_start(self.bt_hint, False, False, 6)
        box.pack_start(self.button("Cancel", lambda *_: self.bt_cancel(), "seg"), False, False, 12)
        box.show_all()
        try:
            proc = subprocess.Popen(BT_CLI + ["pair", addr], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                    text=True, bufsize=1, start_new_session=True)
        except OSError as e:
            self.bt_say("Pairing failed: %s" % e)
            return
        self.bt_proc, self.bt_pairing = proc, {"name": name or addr, "done": False}

        def work():
            for line in proc.stdout:
                try:
                    ev = json.loads(line)
                except ValueError:
                    continue
                GLib.idle_add(lambda ev=ev: (self.bt_event(proc, ev), False)[1])
            rc = proc.wait()
            GLib.idle_add(lambda: (self.bt_ended(proc, rc), False)[1])
        threading.Thread(target=work, daemon=True).start()

    def bt_event(self, proc, ev):
        if proc is not getattr(self, "bt_proc", None):
            return
        name = self.bt_pairing["name"]
        e = ev.get("event")
        if "error" in ev:
            self.bt_pairing["done"] = True
            self.bt_say(ev["error"])
        elif e == "searching":
            self.bt_say("Looking for %s..." % name)
        elif e == "pairing":
            self.bt_say("Pairing with %s..." % name)
        elif e in ("passkey", "pin"):
            self.bt_code.set_text(ev.get("passkey") or ev.get("pin") or "")
            self.bt_hint.set_text("Type this code on the keyboard, then press Enter.")
        elif e == "confirm":
            self.bt_code.set_text(ev.get("passkey", ""))
            self.bt_hint.set_text("The same code should show on the device.")
        elif e == "paired":
            self.bt_code.set_text("")
            self.bt_say("Paired with %s. Connecting..." % name)
        elif e == "connected":
            self.bt_pairing["done"] = True
            self.bt_say("Connected: %s." % name)
        elif e == "cancelled":
            self.bt_say("The device cancelled the pairing.")

    def bt_ended(self, proc, rc):
        if proc is not getattr(self, "bt_proc", None):
            return
        self.bt_proc = None
        ok = rc == 0
        if not ok and not self.bt_pairing.get("done"):
            self.bt_say("Pairing with %s did not finish." % self.bt_pairing["name"])
        if self.bt_here():
            self.bt_found = None
            keep = self.bt_note.get_text()
            self.bt_status()
            GLib.timeout_add(1500, lambda: (self.bt_say(keep) if self.bt_here() and not ok else None, False)[1])

    def bt_cancel(self):
        proc, self.bt_proc = getattr(self, "bt_proc", None), None
        if proc is not None and proc.poll() is None:
            try:
                os.killpg(proc.pid, 15)
            except OSError:
                pass
        if self.bt_here():
            self.bt_say("Pairing cancelled.")
            self.bt_show(getattr(self, "bt_found", None) or [], "Pairing cancelled.")

    def reset_bar(self):
        """The shipped bar layout back (omarkable-shell-profile --reset-bar keeps the old shell.json
        as shell.json.omk-reset-<time>); Omarchy Shell reloads the file by itself."""
        self.say("Resetting the bar...")
        run_bg(["omarkable-shell-profile", "--quiet", "--reset-bar"],
               done=lambda rc, _o, err: self.say("Bar reset." if rc == 0 else "Not reset: " + (err.strip().splitlines() or ["failed"])[-1]))

    # --- USB (apps/usbmode, docs/usb.md): what the cable offers a computer ---
    def build_usb(self, box):
        """USB: what a computer on the cable sees (docs/usb.md), under a plain explanation."""
        self.row(box, "", [], note=self.note(USB_NOTE))
        if not self.usb_rows(box):
            self.row(box, "Mode", [], note=self.note("USB modes are not installed on this system."))
        self.rmsync_rows(box)

    def rmsync_rows(self, box):
        """The reMarkable library (apps/rmsync): is it on this tablet (reMarkable files copies it), Sync
        now, and Sync reMarkable library: Daily (the default) or Off. False when rmsync is missing."""
        r = self.status_later("rmsync")
        if r is None:
            self.row(box, "reMarkable library", [self.reading()])
            return True
        if r is False:
            return False
        self.row(box, "reMarkable library", [self.button("Sync now", lambda *_: self.rmsync_sync_now(), "seg")],
                 self.note(rmsync_library_text(r)))
        auto = r.get("auto", "daily")
        self.row(box, "Sync reMarkable library",
                 [self.button(lab, lambda _b, v=v: v != auto and self.rmsync_auto(v), "seg", on=(v == auto))
                  for v, lab in (("daily", "Daily"), ("off", "Off"))], self.note(rmsync_auto_text(auto)))
        return True

    def rmsync_sync_now(self):
        """The light sync window: omarkable-rmsync's TUI, syncing first with its progress, then the library."""
        spawn(RMSYNC_SYNC_ARGV)
        self.quit()

    def rmsync_auto(self, v):
        def done(rc, _o, err):
            self.say(("Sync reMarkable library: %s." % v) if rc == 0 else
                     "Not saved: " + (err.strip().splitlines() or ["failed"])[-1])
            self.status_later("rmsync")  # its answer redraws the page
        run_bg(["omarkable-rmsync", "auto", "on" if v == "daily" else "off"], done=done)

    def usb_rows(self, box):
        """Network (default), Drive, reMarkable files. Drive and reMarkable files drop the USB network,
        so omarkable-usbmode goes back to Network after 120 s unless Keep is tapped here. False when
        the helper is missing."""
        u = self.status_later("usbmode")
        if u is None:
            self.row(box, "Mode", [self.reading()])
            return True
        if u is False:
            return False  # not installed (or no sudo rule): no USB rows

        def note(text):
            lab = Gtk.Label(label=text, xalign=0)
            lab.get_style_context().add_class("note")
            lab.set_line_wrap(True)
            return lab
        if not u.get("available"):
            b = self.button("Network", lambda *_: None, "seg", on=True)
            b.set_sensitive(False)
            self.row(box, "Mode", [b], note(u.get("reason", "")))
            return True
        mode = u.get("mode", "network")
        self.row(box, "Mode", [self.button(lab, lambda _b, m=m: m != mode and self.usb_set(m), "seg", on=(m == mode))
                              for m, lab in (("network", "Network"), ("drive", "Drive"), ("files", "reMarkable files"))])
        drive = u.get("drive", {})
        if u.get("deadline"):
            at = time.strftime("%H:%M:%S", time.localtime(u["deadline"]))
            self.row(box, "", [self.button(GL["check"] + "  Keep", lambda *_: self.usb_keep(), "seg")],
                     note("Back to Network at %s unless you tap Keep" % at))
        elif mode == "drive":
            self.row(box, "", [], note("PAPERPRO is a %d MB USB drive. Eject it on your computer, then tap Network." % u.get("active_mb", drive.get("size_mb", 0))))
        elif mode == "files":
            self.row(box, "", [], note("You can copy files from your reMarkable library to your computer, but you can't "
                                       "change them on the drive. Eject the drive on your computer, then tap Network."))
        else:
            self.row(box, "", [], note("The USB-C cable provides a network connection to your computer. Drive and "
                                       "reMarkable files turn it off."))
        if drive.get("exists"):
            self.usb_drive_rows(box, u, mode, note)
        elif u.get("drive_reason"):
            self.row(box, "Drive size", [], note("No drive yet: " + u["drive_reason"] + "."))
        else:
            fits = [s["mb"] for s in u.get("sizes", []) if s.get("fits")]
            if getattr(self, "usb_size", None) not in fits:
                self.usb_size = u.get("default_mb") if u.get("default_mb") in fits else (fits[0] if fits else None)
            btns = []
            for s in u.get("sizes", []):
                b = self.button("%d GB" % (s["mb"] // 1024) if s["mb"] >= 1024 else "%d MB" % s["mb"],
                                lambda _b, mb=s["mb"]: self.usb_pick(mb), "seg", on=(s["mb"] == self.usb_size))
                b.set_sensitive(bool(s.get("fits")))
                btns.append(b)
            self.row(box, "Drive size", btns, note("Up to %s fits, keeping 2 GB of your tablet free. Choose a size before you "
                                                   "first use Drive; you can change it later." % usb_up_to(u.get("room_mb", 0))))
        return True

    def usb_drive_rows(self, box, u, mode, note):
        """The drive's size, its files and what can be done with it. In Network mode: Change size (the
        sizes again, the drive's own marked, then a second tap that says what happens), Remove drive
        (a second tap naming the files) and Open folder; in Drive and reMarkable files only Open folder."""
        drive = u.get("drive", {})
        cur = drive.get("size_mb", 0)
        path = drive.get("path") or os.path.join(HOME, "Drive")
        opener = self.button("Open folder", lambda *_: self.usb_open(path), "seg")
        if mode != "network":
            self.row(box, "Drive size", [opener], note("%s. While your computer has the drive, the Drive folder (~/Drive) on your "
                                                       "tablet stays empty; your files show there once you tap Network." % usb_size_label(cur)))
            return
        files = "" if drive.get("files") is None else ", " + usb_files_text(drive["files"], drive.get("hidden") or 0)
        cancel = self.button("Cancel", lambda *_: self.usb_cancel(), "seg")
        if getattr(self, "usb_removing", False):
            n = drive.get("files")
            what = "its files" if n is None else ("1 file" if n == 1 else "%d files" % n)
            self.row(box, "Drive size", [self.button("Delete the drive and " + what, lambda *_: self.usb_remove(), "seg"), cancel],
                     note(usb_remove_text(u)))
            return
        pend = getattr(self, "usb_pending", None)
        if pend:
            ok, text = usb_resize_plan(u, pend)
            act = ("Grow to %s" if pend > cur else "Shrink to %s") % usb_size_label(pend)
            self.row(box, "Drive size", ([self.button(act, lambda *_: self.usb_resize(pend), "seg")] if ok else []) + [cancel], note(text))
            return
        if getattr(self, "usb_changing", False):
            btns = []
            for mb, on, tap in usb_size_choices(u):
                # The drive's own size: marked, and a tap on it keeps it (never grayed: no gray text on e-ink).
                b = self.button(usb_size_label(mb), (lambda *_: self.usb_cancel()) if on else (lambda _b, mb=mb: self.usb_choose(mb)), "seg", on=on)
                b.set_sensitive(tap or on)
                btns.append(b)
            self.row(box, "Drive size", btns + [cancel],
                     note("Now %s%s. Up to %s fits. A smaller size works only when your files fit." % (usb_size_label(cur), files, usb_up_to(u.get("room_mb", 0)))))
            return
        self.row(box, "Drive size", [self.button("Change size", lambda *_: self.usb_change(), "seg"),
                                     self.button("Remove drive", lambda *_: self.usb_ask_remove(), "seg"), opener],
                 note("%s%s. Find your files in the Drive folder (~/Drive) on your tablet." % (usb_size_label(cur), files)))

    def usb_change(self):
        self.usb_changing, self.usb_pending, self.usb_removing = True, None, False
        self.show("settings")

    def usb_choose(self, mb):
        self.usb_pending = mb
        self.show("settings")

    def usb_ask_remove(self):
        self.usb_changing, self.usb_pending, self.usb_removing = False, None, True
        self.show("settings")

    def usb_cancel(self):
        self.usb_changing, self.usb_pending, self.usb_removing = False, None, False
        self.show("settings")

    def usb_after(self, fallback):
        def done(rc, _o, err):
            self.say("USB: " + ((err.strip().splitlines() or [fallback])[-1].replace("omarkable-usbmode: ", "")))
            if self.mode == "settings":
                GLib.timeout_add(200, lambda: (self.show("settings"), False)[1])
        return done

    def usb_resize(self, mb):
        """A new drive of mb MB with the same files, checked, then the old one deleted (the helper)."""
        self.usb_changing, self.usb_pending, self.usb_removing = False, None, False
        self.say("USB: changing the drive to %s (copying and checking your files)..." % usb_size_label(mb))
        self.usb_run(["sudo", "-n", "/usr/local/bin/omarkable-usbmode", "drive-resize", str(mb), "--yes"],
                     self.usb_after("done"), timeout=3600)

    def usb_remove(self):
        self.usb_changing, self.usb_pending, self.usb_removing = False, None, False
        self.say("USB: removing the drive...")
        self.usb_run(["sudo", "-n", "/usr/local/bin/omarkable-usbmode", "drive-remove", "--yes"], self.usb_after("removed"))

    def usb_open(self, path):
        spawn(usb_open_argv(path, shutil.which))
        self.quit()

    def usb_pick(self, mb):
        self.usb_size = mb
        self.show("settings")

    def usb_set(self, m):
        # An existing drive image needs no size; without one and no size that fits, the helper says why.
        self.say({"network": "USB: back to Network...", "drive": "USB: making the drive...",
                  "files": "USB: copying your reMarkable files..."}[m])
        argv = ["sudo", "-n", "/usr/local/bin/omarkable-usbmode", m]
        if m == "drive" and getattr(self, "usb_size", None):
            argv += ["--size", str(self.usb_size)]

        def done(rc, _o, err):
            self.say("USB: " + ((err.strip().splitlines() or ["done"])[-1].replace("omarkable-usbmode: ", "")))
            self.status_later("usbmode")  # the new status; its answer redraws the page
        self.usb_run(argv, done, timeout=900)  # the way back may move an older drive to the data partition

    def usb_keep(self):
        def done(rc, _o, err):
            self.say("USB: " + ((err.strip().splitlines() or ["kept"])[-1].replace("omarkable-usbmode: ", "")))
            self.status_later("usbmode")
        self.usb_run(["sudo", "-n", "/usr/local/bin/omarkable-usbmode", "keep"], done)

    def usb_run(self, argv, done, timeout=60):
        """omarkable-usbmode for a tap on this page. The helper tells the grid after every change
        (`omarkable-grid usbmode`, which redraws an open USB page for a terminal's change or the
        automatic return); while a tap's run is busy that message is skipped, so the page redraws once,
        from done."""
        self.usb_busy = getattr(self, "usb_busy", 0) + 1

        def finish(rc, out, err):
            self.usb_busy -= 1
            done(rc, out, err)
        run_bg(argv, done=finish, timeout=timeout)

    def light_read(self):
        try:
            with open(FL + "/actual_brightness") as f:
                b = int(f.read())
            with open(FL + "/max_brightness") as f:
                m = int(f.read())
            return b, m
        except (OSError, ValueError):
            return None, None

    def light_show(self):
        b, m = self.light_read()
        self.light_lab.set_text("--" if b is None else ("off" if b == 0 else "%d%%" % (b * 100 // m)))

    def light_set(self, pct):
        b, m = self.light_read()
        if m is None:
            self.say("No front light found.")
            return
        try:
            with open(FL + "/brightness", "w") as f:
                f.write(str(max(0, min(m, pct * m // 100))))
        except OSError as e:
            self.say("Front light: %s" % e)
        subprocess.run(["pkill", "-RTMIN+9", "-x", "waybar"], capture_output=True)
        self.light_show()

    def light_step(self, d):
        b, m = self.light_read()
        if m:
            self.light_set(max(0, min(100, b * 100 // m + d * 10)))

    def wifi_status(self):
        lab, btns = self.wifi_lab, self.wifi_b

        def done(rc, out, err):
            if rc != 0:
                lab.set_text("Wi-Fi: " + (err.strip().splitlines() or ["unavailable"])[-1][:60])
                return
            try:
                st = json.loads(out)
                enabled = bool(st["enabled"])
            except (ValueError, KeyError, TypeError):
                lab.set_text("Wi-Fi: unreadable status")
                return
            if not enabled:
                t = "off"
            elif st.get("ssid"):
                t = "%s  %d%%  %s" % (st["ssid"], st.get("strength", 0), st.get("ip", ""))
            else:
                t = "not connected"
            lab.set_text(t)
            for v, b in btns.items():  # On or Off marked like every other row's choice
                ctx = b.get_style_context()
                if (v == "on") == enabled:
                    ctx.add_class("on")
                else:
                    ctx.remove_class("on")
        root("wifi", "status", done=done)

    def wifi_power(self, on):
        self.wifi_lab.set_text("turning %s..." % on)

        def done(rc, _o, err):
            if rc != 0:
                self.wifi_lab.set_text(err.strip()[-80:] or "Wi-Fi %s failed" % on)
                return
            self.wifi_status()
            if on == "off":
                self.wifi_nets = None
            if not self.wifi_here():
                return
            if on == "on":
                self.wifi_scan(True)
            else:
                self.wifi_show([], "Wi-Fi is off.")
        root("wifi", on, done=done)

    def refresh(self, m):
        run_bg(["omarkable-refresh", m], done=lambda rc, o, e: self.say(("Refresh: %s" % m) if rc == 0 else e.strip()[-80:]))
        if m != "full":
            GLib.timeout_add(300, lambda: (self.show("settings"), False)[1])

    def restart_bar(self):
        self.bar_restart = True
        self.quit()

    def tool(self, argv):
        spawn(argv)
        self.quit()

    def power(self, what):
        b = self.power_b[what]
        if self.confirm != what:
            self.confirm = what
            b.set_label("Tap again: " + {"lock": "lock", "reboot": "reboot", "poweroff": "power off",
                                          "remarkable": "go to reMarkable"}[what])
            b.get_style_context().add_class("on")
            GLib.timeout_add_seconds(4, self.unconfirm, what)
            return
        self.confirm = None
        if what == "poweroff":
            def done(rc, _o, err):
                if rc != 0:
                    self.say("Power off failed: " + err.strip()[-80:])
                    return
                self.goodbye()
            root("poweroff-request", done=done)
            return
        # Lock, Reboot and Go to reMarkable: omarkable-power knows light and full mode.
        self.quit()
        spawn(["omarkable-power", what])

    def unconfirm(self, what):
        if self.confirm == what and self.mode == "settings" and self.power_b.get(what) is not None:
            self.confirm = None
            self.show("settings")
        return False

    def goodbye(self):
        """Power off: a blank white page with the front light off, cleaned by one full refresh, then the
        session ends (e-ink keeps the white page while the tablet is off: the owner, 2026-12-29, "If shut
        down, system should be blank")."""
        # The exit is armed first, so nothing below can leave the session hanging. 4 s: the page (about
        # 0.5 s), then the full refresh's flash (about 2 s) must be on the panel before sway goes.
        GLib.timeout_add(GOODBYE_EXIT_MS, lambda: (subprocess.run(["swaymsg", "exit"], capture_output=True), False)[1])
        self.mode = "goodbye"
        self.artwork()
        light_off()
        GLib.timeout_add(GOODBYE_REFRESH_MS, lambda: (spawn(["omarkable-refresh"]), False)[1])

    def map_artwork(self):
        """Show the window holding the artwork, when the resident grid was hidden."""
        if not self.visible:
            self.win.show_all()
            self.shown(True)

    def sleep_drawn(self, widget, _cr):
        """The sleep page has been drawn: once it fills the output (covers_output, either orientation),
        SLEEP_DRAWN tells omarkable-display that the whole panel can get its full refresh now."""
        if self.mode == "sleep" and covers_output(widget.get_allocated_width(), widget.get_allocated_height(),
                                                  output_size()):
            try:
                with open(SLEEP_DRAWN, "w") as f:
                    f.write("%d\n" % os.getpid())
            except OSError:
                pass
        return False

    def artwork(self):
        """Full screen for the output's orientation: the sleep screen (sleep), a blank white page (goodbye)."""
        self.fit_layer("artwork")
        self.fit_keys(self.mode)
        old = self.win.get_child()
        if old is not None:
            self.win.remove(old)
        portrait = False
        try:
            geo = Gdk.Display.get_default().get_monitor(0).get_geometry()
            portrait = geo.width < geo.height
        except (AttributeError, TypeError):
            pass
        role, p = artwork_role(self.mode, portrait), ""
        try:
            if role:
                p = subprocess.run(["omarkable-brand", "file", role], capture_output=True, text=True, timeout=5).stdout.strip()
        except (OSError, subprocess.SubprocessError):
            p = ""
        # The 2160x1620 artwork pixel for pixel on the scale-2 output: CSS -gtk-scaled() takes the
        # second image at scale 2 and draws it at half its size in logical pixels, unresampled
        # (Gtk.Image would need pycairo for a scaled surface, and shows a PNG at 1 px per logical px).
        # cover: at Interface size Compact or Medium the output is wider than 1080 logical px, and the
        # artwork still fills it (at scale 2 cover is its own size, so nothing is resampled there).
        self.page = Gtk.Box()
        css = Gtk.CssProvider()
        css.load_from_data(b".goodbye { background-color: #ffffff; background-image: none; }")
        self.page.get_style_context().add_provider(css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + 1)
        self.page.get_style_context().add_class("goodbye")
        if p and re.fullmatch(r"[A-Za-z0-9_./@-]+", p):
            css = Gtk.CssProvider()
            css.load_from_data((".goodbye { background-color: #ffffff; background-image: -gtk-scaled(url('%s'), url('%s'));"
                                " background-repeat: no-repeat; background-position: center; background-size: cover; }" % (p, p)).encode())
            self.page.get_style_context().add_provider(css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + 2)
            self.page.get_style_context().add_class("goodbye")
        self.sleep_icon = {}
        if self.mode == "sleep":
            self.page.connect_after("draw", self.sleep_drawn)
            self.sleep_corner()
        self.win.add(self.page)
        self.page.show_all()

    def sleep_corner(self):
        """The top right corner of the sleep page: one slot per icon (SLEEP_ICONS), always laid out, so showing
        or hiding one redraws its own square and moves nothing; shown by opacity."""
        corner = Gtk.Box(spacing=SLEEP_ICON_GAP, halign=Gtk.Align.END, valign=Gtk.Align.START)
        corner.set_margin_top(SLEEP_ICON_MARGIN)
        corner.set_margin_end(SLEEP_ICON_MARGIN)
        for name in SLEEP_ICONS:
            slot = Gtk.Box()
            slot.set_size_request(SLEEP_ICON_PX, SLEEP_ICON_PX)
            slot.omk_css = False
            slot.set_opacity(0.0)
            corner.pack_start(slot, False, False, 0)
            self.sleep_icon[name] = slot
        self.page.pack_end(corner, False, False, 0)
        self.sleep_corner_box = corner
        self.show_sleep_icons(getattr(self, "sleep_icons_wanted", ()))

    def show_sleep_icons(self, icons):
        """Show exactly ICONS in the corner. Each icon's picture is looked up the first time it shows
        (omarkable-brand file sleep_icon_NAME), so a plain sleep costs no lookup. Only the corner is
        redrawn; its draw runs the page's (clipped to the corner), which writes SLEEP_DRAWN."""
        for name, slot in self.sleep_icon.items():
            on = name in icons
            if on and not slot.omk_css:
                try:
                    p = subprocess.run(["omarkable-brand", "file", "sleep_icon_" + name], capture_output=True,
                                       text=True, timeout=5).stdout.strip()
                except (OSError, subprocess.SubprocessError):
                    p = ""
                if p and re.fullmatch(r"[A-Za-z0-9_./@-]+", p):
                    css = Gtk.CssProvider()
                    css.load_from_data((".omk-sleep-icon { background-image: url('%s'); background-repeat: no-repeat;"
                                        " background-size: %dpx %dpx; }" % (p, SLEEP_ICON_PX, SLEEP_ICON_PX)).encode())
                    slot.get_style_context().add_provider(css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + 2)
                    slot.get_style_context().add_class("omk-sleep-icon")
                    slot.omk_css = True   # found: never looked up again (not found: the next showing tries again)
            slot.set_opacity(1.0 if on else 0.0)
        self.sleep_corner_box.queue_draw()

    # --- Wi-Fi networks (Settings > Network) ---
    def wifi_say(self, text):
        if getattr(self, "wifi_note", None) is not None:
            self.wifi_note.set_text(text)

    def wifi_here(self):
        """Settings is on screen on the Network tab (a scan or a connect may answer after it left)."""
        return self.visible and self.mode == "settings" and getattr(self, "settings_tab", "") == "network"

    def wifi_scan(self, force):
        """The network list: the last one again within WIFI_KEEP s (a tap on a row above rebuilds the
        tab), else a scan through the root helper (about 4 s), one at a time."""
        nets, at = getattr(self, "wifi_nets", None), getattr(self, "wifi_at", 0)
        if nets is not None and not force and time.monotonic() - at < WIFI_KEEP:
            self.wifi_show(nets)
            return
        self.wifi_say("Scanning...")
        if getattr(self, "wifi_scanning", False):
            return  # the scan under way fills the list
        self.wifi_scanning = True
        root("wifi", "list", done=self.wifi_listed)

    def wifi_listed(self, rc, out, err):
        self.wifi_scanning = False
        if rc != 0:
            if self.wifi_here():
                self.wifi_say("Wi-Fi: " + (err.strip().splitlines() or ["unavailable"])[-1])
            return
        try:
            nets = json.loads(out)
        except ValueError:
            nets = []
        self.wifi_nets, self.wifi_at = nets, time.monotonic()
        if self.wifi_here():
            self.wifi_show(nets)

    def wifi_show(self, nets, text=None):
        if getattr(self, "wifi_prompt", None) or getattr(self, "wbox", None) is None:
            return
        for c in self.wbox.get_children():
            self.wbox.remove(c)
        self.wifi_say(text or ("%d networks. Tap one to connect." % len(nets) if nets else "No networks found."))
        for n in nets:
            lev = GL["wifi"][min(3, n["strength"] // 25)]
            text = "%s   %s%s%s" % (lev, n["ssid"], "   " + GL["lock"] if n["secured"] else "",
                                    "   connected" if n["active"] else ("   saved" if n["saved"] else ""))
            b = self.button(text, lambda _b, net=n: self.wifi_pick(net), "netrow")
            b.get_child().set_xalign(0)
            self.wbox.pack_start(b, False, False, 0)
        self.wbox.show_all()

    def wifi_pick(self, n):
        if n["active"]:
            self.wifi_say("Already connected to %s." % n["ssid"])
            return
        if n["secured"] and not n["saved"]:
            self.wifi_prompt = n
            for c in self.wbox.get_children():
                self.wbox.remove(c)
            lab = Gtk.Label(label="Password for %s" % n["ssid"], xalign=0)
            lab.get_style_context().add_class("rowlabel")
            pw = Gtk.Entry()
            pw.set_visibility(False)
            pw.set_width_chars(30)
            r = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=16)
            r.pack_start(pw, False, False, 0)
            go = self.button("Connect", lambda *_: self.wifi_connect(n, pw.get_text()), "seg")
            r.pack_start(go, False, False, 0)
            r.pack_start(self.button("Show", lambda *_: pw.set_visibility(not pw.get_visibility()), "seg"), False, False, 0)
            r.pack_start(self.button("Keyboard", lambda *_: spawn(["omarkable-osk", "toggle"]), "seg"), False, False, 0)
            r.pack_start(self.button("Cancel", lambda *_: self.wifi_cancel(), "seg"), False, False, 0)
            pw.connect("activate", lambda *_: self.wifi_connect(n, pw.get_text()))
            self.wbox.pack_start(lab, False, False, 12)
            self.wbox.pack_start(r, False, False, 12)
            self.wbox.show_all()
            pw.grab_focus()
            return
        self.wifi_connect(n, "")

    def wifi_cancel(self):
        self.wifi_prompt = None
        self.wifi_show(getattr(self, "wifi_nets", None) or [])

    def wifi_connect(self, n, psk):
        self.wifi_say("Connecting to %s..." % n["ssid"])

        def done(rc, _o, err):
            if rc != 0:
                if self.wifi_here():
                    self.wifi_say(err.strip()[-100:] or "Could not connect to %s." % n["ssid"])
                return  # a password prompt stays for another try
            nets = [dict(x, active=(x["ssid"] == n["ssid"]), saved=x["saved"] or x["ssid"] == n["ssid"])
                    for x in (getattr(self, "wifi_nets", None) or [])]
            self.wifi_nets = sorted(nets, key=lambda x: (not x["active"], -x["strength"]))
            if not self.wifi_here():
                return
            self.wifi_prompt = None
            self.wifi_show(self.wifi_nets, "Connected to %s." % n["ssid"])
            self.wifi_status()
        root("wifi", "connect", n["ssid"], stdin=psk + "\n", done=done)

SOCK_LINE_MAX = 64  # bytes in one message (the longest real one, "sleep wol ssh", has 13)
SOCK_READ_TIMEOUT = 2  # s a client has to send its line (omarkable-grid waits 3 s for the answer)
SOCK_CLIENTS_MAX = 16  # clients read at once; one more drops the oldest (a silent one, most likely)


def sock_log(text):
    print("omarkable-grid: socket: " + text, file=sys.stderr, flush=True)


def sock_line(buf, eof):
    """The message in a client's bytes so far: ("more", None) to read on, ("msg", TEXT), or ("bad", WHY).
    A message is one line of printable UTF-8 up to SOCK_LINE_MAX bytes, ended by a newline or by the
    client closing its side."""
    if b"\n" in buf:
        line = buf.split(b"\n", 1)[0]
    elif eof:
        line = buf
    elif len(buf) > SOCK_LINE_MAX:
        return "bad", "a line over %d bytes" % SOCK_LINE_MAX
    else:
        return "more", None
    if len(line) > SOCK_LINE_MAX:
        return "bad", "a line over %d bytes" % SOCK_LINE_MAX
    try:
        msg = line.decode("utf-8").strip()
    except UnicodeDecodeError:
        return "bad", "invalid UTF-8"
    if not msg:
        return "bad", "an empty message"
    if not msg.isprintable():
        return "bad", "a control character"
    return "msg", msg


def serve(grid):
    """The resident grid's socket: one page name per connection, answered ok or no. Each client is
    read without blocking the main loop and closed after SOCK_READ_TIMEOUT; an empty, partial, oversize
    or undecodable message gets no (logged), and no client or failing command stops the socket."""
    import socket
    try:
        os.unlink(SOCK)
    except OSError:
        pass
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(SOCK)
    os.chmod(SOCK, 0o600)
    srv.listen(8)
    srv.setblocking(False)
    clients = []  # being read, oldest first: {"sock", "buf", "io", "timer"}

    def close(cl, answer=None, why=None, current=None):
        """Answer and close CL; CURRENT names its source that is dispatching (it returns False itself)."""
        if cl in clients:
            clients.remove(cl)
        for key in ("io", "timer"):
            sid = cl.pop(key, 0)
            if sid and key != current:
                GLib.source_remove(sid)
        if why:
            sock_log(why)
        try:
            if answer:
                cl["sock"].send(answer)
        except OSError:
            pass
        cl["sock"].close()

    def on_data(_fd, _cond, cl):
        try:
            try:
                data = cl["sock"].recv(4096)
            except (BlockingIOError, InterruptedError):
                return True
            except OSError as e:
                close(cl, why="a client dropped: %s" % e, current="io")
                return False
            cl["buf"] += data
            state, val = sock_line(cl["buf"], eof=not data)
            if state == "more":
                return True
            if state == "bad":
                close(cl, b"no\n", "a client sent %s (%d bytes): no" % (val, len(cl["buf"])), "io")
                return False
            try:
                ok = grid.command(val)
            except Exception as e:  # noqa: BLE001 (a failing page never takes the socket down)
                import traceback
                traceback.print_exc()
                close(cl, b"no\n", "%r failed: %s: %s" % (val, type(e).__name__, e), "io")
                return False
            close(cl, b"ok\n" if ok else b"no\n", current="io")
        except Exception as e:  # noqa: BLE001
            sock_log("a client's read failed: %s: %s" % (type(e).__name__, e))
            close(cl, current="io")
        return False

    def on_timeout(cl):
        close(cl, b"no\n", "a client sent no whole line in %d s (%d bytes): no" % (SOCK_READ_TIMEOUT, len(cl["buf"])),
              "timer")
        return False

    def on_conn(_fd, _cond):
        while True:
            try:
                c, _ = srv.accept()
            except (BlockingIOError, InterruptedError):
                return True
            except OSError as e:
                sock_log("accept failed: %s" % e)
                return True
            try:
                c.setblocking(False)
                if len(clients) >= SOCK_CLIENTS_MAX:
                    close(clients[0], b"no\n", "%d clients being read: the oldest dropped" % len(clients))
                cl = {"sock": c, "buf": b""}
                cl["io"] = GLib.io_add_watch(c.fileno(), GLib.PRIORITY_DEFAULT,
                                             GLib.IO_IN | GLib.IO_HUP | GLib.IO_ERR, on_data, cl)
                cl["timer"] = GLib.timeout_add(SOCK_READ_TIMEOUT * 1000, on_timeout, cl)
                clients.append(cl)
            except Exception as e:  # noqa: BLE001 (the listening watch always stays)
                sock_log("a client could not be set up: %s: %s" % (type(e).__name__, e))
                c.close()
    GLib.io_add_watch(srv.fileno(), GLib.PRIORITY_DEFAULT, GLib.IO_IN, on_conn)
    grid.server = srv  # keep the socket object alive


THEME_JSON = os.path.join(os.path.expanduser("~"), ".local/state/omarkable/theme/current.json")
_theme = {"mtime": None, "prov": None}


def theme_css():
    """The e-ink theme's accent (omarkable-theme): in the color variant the chosen segment, tab and
    focused button get an accent underline; the paper variant keeps the black and white look."""
    try:
        mt = os.stat(THEME_JSON).st_mtime
    except OSError:
        mt = 0
    if mt == _theme["mtime"]:
        return
    _theme["mtime"] = mt
    acc = None
    try:
        with open(THEME_JSON, encoding="utf-8") as f:
            t = json.load(f)
        if t.get("variant") == "color" and re.fullmatch(r"#[0-9a-fA-F]{6}", t.get("accent") or ""):
            acc = t["accent"]
    except (OSError, ValueError, AttributeError):
        pass
    css = (("button.on, button.on:hover { border-bottom: 6px solid %s; }\n"
            "button:focus { border-bottom: 6px solid %s; }\n" % (acc, acc)) if acc else "").encode()
    if _theme["prov"] is None:
        _theme["prov"] = Gtk.CssProvider()
        Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), _theme["prov"],
                                                 Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + 3)
    _theme["prov"].load_from_data(css)


def main(mode, daemon):
    """Run the grid: with daemon it stays resident and hidden (the session's one), else it shows
    the page mode names until it closes."""
    prov = Gtk.CssProvider()
    prov.load_from_data(CSS)
    Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), prov, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + 1)
    s = Gtk.Settings.get_default()
    s.set_property("gtk-enable-animations", False)
    s.set_property("gtk-cursor-blink", False)
    theme_css()
    grid = Grid(mode, resident=daemon)
    try:  # `kill -USR1 PID` writes every thread's Python stack to the grid's log (a frozen window's evidence)
        import faulthandler
        faulthandler.register(signal.SIGUSR1, all_threads=True)
    except (ImportError, AttributeError, ValueError, OSError):
        pass
    if os.environ.get("OMK_GRID_TIMING"):  # wall-clock time when the grid is on screen (tests)
        grid.win.connect("map-event", lambda *_: print("omarkable-grid mapped at %.3f" % time.time(), file=sys.stderr, flush=True))
    if daemon:
        serve(grid)
        GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, lambda *_: (Gtk.main_quit(), False)[1])
    else:
        GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, lambda *_: (grid.quit(), False)[1])
    Gtk.main()
    grid.shown(False)
    if daemon:
        try:
            os.unlink(SOCK)
        except OSError:
            pass
        return
    try:
        with open(PIDF) as f:
            if f.read().split()[0] == str(os.getpid()):
                os.unlink(PIDF)
    except (OSError, IndexError):
        pass

