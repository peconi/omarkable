// omarkable: reports where the Omarchy menu's card can be, so the panel bridge can draw the menu's
// accent (its selected row's underline) in color at the color levels "bar" and "wallpaper" too. A
// custom Omarchy Shell bar module (shell.json: "type": "qml", "source": this file) that draws nothing.
//
// Why here: the menu is a layer surface, and neither sway's tree nor the bridge's screencopy image
// shows layer surfaces; only the shell knows their geometry. This module writes the card's column
// (logical pixels, "X,Y,W,H", centered, between the outer gaps) to $XDG_RUNTIME_DIR/omarkable-menu.zone
// at start and whenever it changes (rotation, menu text, interface size). omarkable-display turns it
// into buffer pixels at sway's output scale and sends it to the bridge as an `overlay` zone while a
// layer surface holds the keyboard (sway's seat focus is 0 exactly then) and `overlay none` after
// (rootfs/bin/omarkable-display, menu_overlay; docs/bridge.md). Logical, because at a fractional
// output scale (Interface size Compact or Medium) Qt's Screen.devicePixelRatio still says 2: the
// zone came out 400,8,2080,2144 at scale 1.5, a third too far right and taller than the panel. The first
// version sent the overlay from here on Qt.application.state, which turns Active when the menu takes
// the keyboard but never back: after the first menu the column stayed a color zone for the session.
//
// The column's width: upstream's Menu.qml sizes the card Style.space(300), or Style.space(520) for
// the menus in its wideMenus list (Appearance > Font, Capture > Screenrecord, Update > Kernel),
// centered. Which menu is open is not visible from here, so the column is the wide card's and every
// menu card lies inside it (the first version used 300, and the wide submenus got color only in
// their middle). A picker asking for a wider card (omarchy-menu-select --width 800) is capped by
// upstream at the screen width minus the gaps, and so is this column. device/tests/
// test-light-parity.py checks widestCard against upstream's Menu.qml at the pin.
//
// The bar's dropdown panels (upstream's battery, Wi-Fi, Bluetooth, clock and weather panels and
// omarkable's front light, refresh, color, pen and LocalSend plugins) are upstream's KeyboardPanel:
// a card on a full-screen layer surface, its rectangle in screen coordinates as cardTarget, owned
// by the widget's Panel item (opened while it shows). The card is not in the menu's column (the
// battery's sits at the right edge), so its rectangle goes to $XDG_RUNTIME_DIR/omarkable-panel.zone
// ("X,Y,W,H" in logical pixels, or "none" once it closes), and omarkable-display makes that the
// overlay zone while it is there (menu_overlay's panel), so a panel's accents are in color at the
// color level "bar" too. A custom module gets the bar's plugin API as `bar`, which says whether a
// panel is open (activePopout, a marker for another plugin's) but not where (the bar's own
// popoutCard stays behind the API), so the card is found by walking the bar's widgets as
// TouchBar.qml does: the open Panel's KeyboardPanel is in its data list.
import QtQuick
import QtQuick.Window
import Quickshell
import Quickshell.Io
import qs.Commons

Item {
  id: root
  property var bar
  property string moduleName
  property var settings

  implicitWidth: 0
  implicitHeight: 0

  // upstream Menu.qml cardWidth: wideMenus ? Style.space(520) : Style.space(300)
  readonly property int widestCard: 520

  readonly property string zone: {
    var w = Screen.width, h = Screen.height
    var cw = Math.min(Style.space(root.widestCard), w - Style.gapsOut * 2)
    var x = Math.floor((w - cw) / 2), y = Style.gapsOut
    return x + "," + y + "," + Math.ceil(cw) + "," + Math.ceil(h - Style.gapsOut * 2)
  }

  // The open panel's card, a little larger than the card for its border, or "none". Looked for
  // when a panel opens and twice a second while one is open (the card grows as its content loads).
  readonly property bool panelOpen: !!(root.bar && root.bar.activePopout)
  property string panelZone: "none"

  function openCard(item, depth) {
    if (!item || depth > 40) return null
    if (item.opened === true && item.data) {
      for (var i = 0; i < item.data.length; i++) {
        var d = item.data[i]
        if (d && ("cardTarget" in d) && d.open === true) return d.cardTarget
      }
    }
    var kids = item.children || []
    for (var j = 0; j < kids.length; j++) {
      var r = openCard(kids[j], depth + 1)
      if (r) return r
    }
    return null
  }

  function scanPanel() {
    var z = "none"
    if (root.panelOpen) {
      var top = root
      while (top.parent) top = top.parent
      var c = openCard(top, 0)
      if (c && c.width > 0 && c.height > 0) {
        var m = Style.space(4)
        var x = Math.max(0, Math.floor(c.x - m)), y = Math.max(0, Math.floor(c.y - m))
        z = x + "," + y + "," + Math.ceil(c.width + 2 * m) + "," + Math.ceil(c.height + 2 * m)
      }
    }
    if (z !== root.panelZone) root.panelZone = z
  }

  // A bar panel builds its card in several frames (the card, then its rows as they load): `batch`
  // asks the panel bridge to show them as one update (docs/bridge.md, batch).
  onPanelOpenChanged: { scanPanel(); if (root.panelOpen && !batchOpen.running) batchOpen.running = true }
  Process { id: batchOpen; command: ["omarkable-refresh", "batch", "400"] }
  Timer { interval: 500; running: root.panelOpen; repeat: true; onTriggered: root.scanPanel() }

  // Atomic writes (a temporary file renamed over the zone file). A Process ignores a new command
  // while the last one still runs, so each file has a short timer that writes the value current
  // when it fires and tries again while a write is under way: the last value always lands (the
  // panel's zone changes as its card grows, then turns "none" when it closes).
  function put(proc, name, value) {
    proc.command = ["sh", "-c", "d=\"${XDG_RUNTIME_DIR:-/tmp}\"; printf '%s\\n' \"$2\" > \"$d/$1.new\" && mv -f \"$d/$1.new\" \"$d/$1\"", "sh", name, value]
    proc.running = true
  }

  onZoneChanged: menuWrite.restart()
  onPanelZoneChanged: panelWrite.restart()
  Component.onCompleted: { menuWrite.restart(); panelWrite.restart() }

  Timer {
    id: menuWrite
    interval: 50
    onTriggered: tell.running ? restart() : root.put(tell, "omarkable-menu.zone", root.zone)
  }
  Timer {
    id: panelWrite
    interval: 50
    onTriggered: tellPanel.running ? restart() : root.put(tellPanel, "omarkable-panel.zone", root.panelZone)
  }

  Process { id: tell }
  Process { id: tellPanel }

  // the on-screen keyboard's dismiss X (OskDismiss.qml beside this file)
  OskDismiss { bar: root.bar }
}
