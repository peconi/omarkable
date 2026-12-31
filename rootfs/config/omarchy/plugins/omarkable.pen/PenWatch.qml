// omarkable.pen: what the tablet knows about the reMarkable Marker, without drawing anything. The
// Marker's charge while the digitizer reports the pen (elants-marker-battery present) or the pen
// charges in its holder (nfc-marker-battery), else the last charge it saw (PenState.js, kept in
// ~/.local/state/omarkable/pen.json: out of the holder and away from the screen neither supply knows
// the pen). In the holder with no charge due the Marker daemon (omarkable-marker) keeps the holder's NFC
// chip off, so its supply reads present 0 too: the daemon's record /run/omarkable/marker.json (the Hall
// switch's docked, its charging, its last reading) says the pen is in its holder. Two places show it: upstream's battery panel in full mode, where bar/TouchBar.qml makes
// one of these and puts PenSection.qml under the power profile row, and this plugin's own bar item
// (Panel.qml) where upstream's battery panel does not run (light mode, no UPower). A capacity of 0
// with present 0 means "not known yet", not an empty pen (docs/hardware.md 4.11).
import QtQuick
import Quickshell
import Quickshell.Io
import "PenState.js" as PenState

Item {
  id: root
  visible: false
  width: 0
  height: 0

  property int pollMs: 300000          // closed: the bar entry's interval
  property bool fast: false            // a card showing the pen is open: every 10 s

  readonly property string ps: "/sys/class/power_supply/"
  property var pen: ({ present: false, capacity: -1, status: "" })     // elants-marker-battery
  property var holder: ({ present: false, capacity: -1, status: "" })  // nfc-marker-battery
  readonly property bool inHolder: holder.present && (holder.status === "Charging" || holder.status === "Full")
  property var last: null                                              // pen.json: the last value seen
  property var dock: null                                              // marker.json: docked, charging, pct
  readonly property var choice: PenState.choose(root.pen, root.holder, root.last, root.dock)
  readonly property bool shown: root.choice.shown
  readonly property int charge: root.choice.charge
  readonly property string statusText: PenState.status(root.choice, root.last, root.inHolder, root.holder.status, root.dock)
  readonly property string holderText: PenState.holderLine(root.holder, root.dock)
  readonly property string glyph: String.fromCodePoint(0xF03EA)   // nf-md-pen

  function val(f) {
    f.reload()
    return String(f.text() || "").trim()
  }
  function read() {
    var c = parseInt(val(penCap), 10), hc = parseInt(val(holderCap), 10)
    root.pen = { present: val(penPresent) === "1", capacity: isFinite(c) ? c : -1, status: val(penStatus) }
    root.holder = { present: val(holderPresent) === "1", capacity: isFinite(hc) ? hc : -1, status: val(holderStatus) }
    if (root.last === null) root.last = PenState.parseLast(val(lastFile))
    root.dock = PenState.parseDock(val(dockFile))
  }
  // A new live value (or where it comes from) is kept for when neither supply knows the pen. After
  // the change, not inside it: `choice` reads `last`, so setting it here would be a binding loop.
  onChoiceChanged: Qt.callLater(root.keep)
  function keep() {
    var rec = PenState.remember(root.choice, root.last, Date.now())
    if (!rec) return
    root.last = rec
    lastFile.setText(JSON.stringify(rec) + "\n")
  }
  onFastChanged: if (fast) read()

  FileView { id: penPresent; path: root.ps + "elants-marker-battery/present"; blockLoading: true; printErrors: false }
  FileView { id: penCap; path: root.ps + "elants-marker-battery/capacity"; blockLoading: true; printErrors: false }
  FileView { id: penStatus; path: root.ps + "elants-marker-battery/status"; blockLoading: true; printErrors: false }
  FileView { id: holderPresent; path: root.ps + "nfc-marker-battery/present"; blockLoading: true; printErrors: false }
  FileView { id: holderCap; path: root.ps + "nfc-marker-battery/capacity"; blockLoading: true; printErrors: false }
  FileView { id: holderStatus; path: root.ps + "nfc-marker-battery/status"; blockLoading: true; printErrors: false }
  // The Marker daemon's record (omarkable-settings-root marker_state_save; root's /run, readable by all)
  FileView { id: dockFile; path: (Quickshell.env("OMK_MARKER_RUN") || "/run/omarkable") + "/marker.json"; blockLoading: true; printErrors: false }
  FileView { id: lastFile; path: (Quickshell.env("HOME") || "") + "/.local/state/omarkable/pen.json"; blockLoading: true; printErrors: false; atomicWrites: true }
  Timer { interval: root.fast ? 10000 : Math.max(10000, root.pollMs); running: true; repeat: true; onTriggered: root.read() }
  Component.onCompleted: read()
}
