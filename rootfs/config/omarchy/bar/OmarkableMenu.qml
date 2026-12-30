// omarkable: the bar's menu button with omarkable's mark (the Paper Wink) in place of upstream's
// omarchy.menu widget, which draws Omarchy's logo. A custom bar module (shell.json: "type": "qml",
// "source": this file). Same actions as upstream's (shell/plugins/menu/BarWidget.qml): a tap opens
// the Omarchy menu (shell.toggle("omarchy.menu", {menu: "root"})), a right click (a long press: the
// gesture helper sends one) opens a terminal. Same slot as upstream's icon buttons (Style.bar.iconSlot
// wide, the bar's height), so the touch target is unchanged.
//
// The mark is the bar file of the brand style picked in Settings (omarkable-brand file mark_bar_2x:
// 64 x 64 pixels, drawn at 32 logical px, so one image pixel is one panel pixel at Interface size
// Large and stays crisp on e-ink), asked again when the e-ink theme changes.
//
// A click, not a press, opens the menu, and a second click within 600 ms is ignored: a finger that
// bounces on the glass gives two, and the second closed the menu again at once. TouchBar.qml keeps
// upstream's drag-to-edit area from swallowing the click.
//
// The on-screen keyboard waits for a tap on the menu's search line (omarkable-gestures): opening
// the menu writes the time to $XDG_RUNTIME_DIR/omarkable-menu.opened first, and the search line's
// cursor rectangle (Qt.inputMethod's, in the menu's full-screen window, so screen logical pixels)
// goes to omarkable-menu.field whenever it changes.
import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons

Item {
  id: root
  property var bar
  property string moduleName
  property var settings

  readonly property int size: bar ? bar.barSize : 44
  // The bar's foreground of the moment (upstream's barForeground: white over a dark wallpaper strip
  // on a Transparent bar, omarchy-bar-text-color). The mark is a black picture and Qt's software
  // renderer on the tablet draws no shader effects (a tint through QtQuick.Effects drew nothing), so a light
  // foreground shows a white copy of it (omarkable-theme bar-mark, made once per mark).
  readonly property color fg: bar && bar.barForeground ? bar.barForeground : "black"
  readonly property bool lightGlyphs: fg.a > 0 && 0.299 * fg.r + 0.587 * fg.g + 0.114 * fg.b > 0.5
  property string markWhite: ""
  property string mark: ""
  property double lastClick: 0

  implicitWidth: Style.bar.iconSlot
  implicitHeight: size

  Process {
    id: brand
    command: ["omarkable-brand", "file", "mark_bar_2x"]
    running: true
    stdout: StdioCollector {
      onStreamFinished: {
        var p = text.trim()
        if (/^\/[A-Za-z0-9_.\/@-]+$/.test(p)) root.mark = "file://" + p
      }
    }
  }

  Process {
    id: whiteMark
    stdout: StdioCollector {
      onStreamFinished: {
        var p = text.trim()
        if (/^\/[A-Za-z0-9_.\/@-]+$/.test(p)) root.markWhite = "file://" + p
      }
    }
  }
  onMarkChanged: {
    root.markWhite = ""
    if (!root.mark) return
    // the command set here, not bound: a binding to mark can still hold the old path when this runs
    whiteMark.running = false
    whiteMark.command = ["omarkable-theme", "bar-mark", root.mark.replace(/^file:\/\//, "")]
    whiteMark.running = true
  }

  FileView {
    path: (Quickshell.env("HOME") || "") + "/.local/state/omarkable/theme/current.json"
    watchChanges: true
    printErrors: false
    onFileChanged: { brand.running = false; brand.running = true }
  }

  Image {
    anchors.centerIn: parent
    width: 32
    height: 32
    source: root.lightGlyphs && root.markWhite ? root.markWhite : root.mark
    sourceSize.width: 64
    sourceSize.height: 64
    smooth: false
    mipmap: false
    fillMode: Image.PreserveAspectFit
  }

  readonly property string runDir: Quickshell.env("XDG_RUNTIME_DIR") || "/tmp"
  FileView {
    id: menuMark
    path: root.runDir + "/omarkable-menu.opened"
    blockLoading: false
    blockWrites: true
    atomicWrites: true
    printErrors: false
  }
  FileView {
    id: menuLine
    path: root.runDir + "/omarkable-menu.field"
    atomicWrites: true
    printErrors: false
  }
  Connections {
    target: Qt.inputMethod
    function onCursorRectangleChanged() {
      var r = Qt.inputMethod.cursorRectangle
      if (r.height > 0) menuLine.setText(Math.round(r.x) + "," + Math.round(r.y) + "," + Math.round(r.width) + "," + Math.round(r.height) + "\n")
    }
  }

  function openMenu() {
    menuMark.setText(String(Date.now()) + "\n")   // before the menu takes the focus
    var payload = JSON.stringify({ menu: "root" })
    if (root.bar && root.bar.shell && typeof root.bar.shell.toggle === "function" && root.bar.shell.toggle("omarchy.menu", payload))
      return
    Quickshell.execDetached(["omarchy-shell", "shell", "toggle", "omarchy.menu", payload])
  }

  MouseArea {
    anchors.fill: parent
    acceptedButtons: Qt.LeftButton | Qt.RightButton
    onClicked: function(mouse) {
      var now = Date.now()
      if (now - root.lastClick < 600) return
      root.lastClick = now
      if (mouse.button === Qt.RightButton) Quickshell.execDetached(["xdg-terminal-exec"])
      else root.openMenu()
    }
  }
}
