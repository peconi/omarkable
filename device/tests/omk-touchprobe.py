#!/usr/bin/python3
"""omk-touchprobe.py: a full-screen probe that prints where the session delivers touch and pen.

Run in the session as the session user (`omarkable exec /usr/bin/python3 omk-touchprobe.py SECS`).
It covers the output on the overlay layer, prints one line per press with the device's source
(touchscreen, pen, mouse) and the position in output pixels (logical px x the output scale), and
exits after SECS seconds. Pair it with omk-touchtap.py: a tap aimed at X,Y must print X,Y.
"""
import sys
import warnings

warnings.filterwarnings("ignore", category=DeprecationWarning)
import gi  # noqa: E402
gi.require_version("Gdk", "3.0")
gi.require_version("Gtk", "3.0")
gi.require_version("GtkLayerShell", "0.1")
from gi.repository import Gdk, GLib, Gtk, GtkLayerShell  # noqa: E402

secs = float(sys.argv[1]) if len(sys.argv) > 1 else 20
win = Gtk.Window()
GtkLayerShell.init_for_window(win)
GtkLayerShell.set_layer(win, GtkLayerShell.Layer.OVERLAY)
GtkLayerShell.set_namespace(win, "omk-touchprobe")
for e in (GtkLayerShell.Edge.TOP, GtkLayerShell.Edge.BOTTOM, GtkLayerShell.Edge.LEFT, GtkLayerShell.Edge.RIGHT):
    GtkLayerShell.set_anchor(win, e, True)
GtkLayerShell.set_exclusive_zone(win, -1)
area = Gtk.DrawingArea()
area.add_events(Gdk.EventMask.BUTTON_PRESS_MASK | Gdk.EventMask.TOUCH_MASK)
win.add(area)
SRC = {Gdk.InputSource.TOUCHSCREEN: "touch", Gdk.InputSource.PEN: "pen", Gdk.InputSource.MOUSE: "mouse",
       Gdk.InputSource.ERASER: "eraser", Gdk.InputSource.CURSOR: "cursor"}


def report(kind, ev):
    dev = ev.get_source_device()
    src = SRC.get(dev.get_source(), str(dev.get_source())) if dev else "?"
    scale = win.get_scale_factor()
    print("probe %s %s at output %d,%d (logical %.1f,%.1f)" % (kind, src, round(ev.x * scale), round(ev.y * scale), ev.x, ev.y), flush=True)


def on_touch(_w, ev):
    if ev.type == Gdk.EventType.TOUCH_BEGIN:
        report("touch-begin", ev)
    return True


def on_button(_w, ev):
    if ev.type == Gdk.EventType.BUTTON_PRESS:
        report("press", ev)
    return True


area.connect("touch-event", on_touch)
area.connect("button-press-event", on_button)
win.connect("destroy", Gtk.main_quit)
win.show_all()
GLib.timeout_add(int(secs * 1000), Gtk.main_quit)
print("probe ready", flush=True)
Gtk.main()
