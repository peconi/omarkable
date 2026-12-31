// omarkable: the on-screen keyboard's dismiss button. While the keyboard shows
// ($XDG_RUNTIME_DIR/omarkable-osk.state says shown, written by omarkable-osk), a round X sits just above
// the keyboard's top right corner on a small layer surface of its own: the round button plus a finger
// margin, an opaque white circle with a black ring and X, no antialiased or translucent edge (e-ink
// dithers those to gray), the rest of the surface fully transparent. A tap hides the keyboard; the
// next text field or the bar's keyboard button brings it back. wvkbd's height is omarkable-osk's -L
// (landscape) and -H (portrait), read from $XDG_RUNTIME_DIR/omarkable-osk.geom (written at each
// keyboard start: the heights, whether it is dark, whether the X is drawn); 420 / 560 without the file.
// With osk-dark the X is inverted (black circle, white ring and X) so it reads as part of the keyboard;
// with osk-shortcuts the keyboard's own Hide key replaces it (dismiss false). Hosted by ShellOverlay.qml (a bar module that draws nothing), so the
// bar's layout is unchanged; the bar's keyboard button itself is upstream's command module
// (shell.json omarkable-osk, `omarkable-osk toggle`), drawn like the icon items beside it.
import QtQuick
import QtQuick.Window
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons

Item {
  id: root
  property var bar

  // the circle's diameter: the bar's height
  readonly property int size: bar ? bar.barSize : 44
  readonly property string runDir: Quickshell.env("XDG_RUNTIME_DIR") || "/tmp"
  // omarkable-osk's geometry file; omarkable-osk's defaults (wvkbd -L 420 -H 560) without it
  property int geomPortrait: 560
  property int geomLandscape: 420
  property bool dark: false
  property bool dismiss: true
  readonly property int keyboardHeight: Screen.width > Screen.height ? root.geomLandscape : root.geomPortrait
  // the finger margin around the circle
  readonly property int dismissPad: 6
  property string osk: "hidden"

  width: 0
  height: 0

  FileView {
    path: root.runDir + "/omarkable-osk.state"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.osk = text().trim() === "shown" ? "shown" : "hidden"
    onLoadFailed: root.osk = "hidden"
  }

  FileView {
    path: root.runDir + "/omarkable-osk.geom"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      let g = {};
      try { g = JSON.parse(text()); } catch (e) { g = {}; }
      root.geomPortrait = g.portrait > 0 ? g.portrait : 560;
      root.geomLandscape = g.landscape > 0 ? g.landscape : 420;
      root.dark = g.dark === true;
      root.dismiss = g.dismiss !== false;
    }
    onLoadFailed: { root.geomPortrait = 560; root.geomLandscape = 420; root.dark = false; root.dismiss = true; }
  }

  // The keyboard's dismiss button: just above its top right corner.
  PanelWindow {
    visible: root.osk === "shown" && root.dismiss
    color: "transparent"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    WlrLayershell.namespace: "omarkable-osk-dismiss"
    exclusionMode: ExclusionMode.Ignore
    anchors { bottom: true; right: true }
    // the circle's bottom 6 px above the keyboard and its right edge 12 px from the screen's, as
    // before; the finger margin around it is transparent and lies above the keyboard, never on it
    margins { bottom: root.keyboardHeight + 6 - root.dismissPad; right: 12 - root.dismissPad }
    implicitWidth: root.size + 2 * root.dismissPad
    implicitHeight: root.size + 2 * root.dismissPad

    Rectangle {
      x: root.dismissPad
      y: root.dismissPad
      width: root.size
      height: root.size
      radius: width / 2
      color: root.dark ? "#000000" : "#ffffff"
      border.color: root.dark ? "#ffffff" : "#000000"
      border.width: 2
      antialiasing: false
      Text {
        anchors.centerIn: parent
        text: "\u2715"
        color: root.dark ? "#ffffff" : "#000000"
        renderType: Text.NativeRendering
        font.pixelSize: Math.round(parent.height * 0.5)
      }
    }
    MouseArea {
      anchors.fill: parent
      onClicked: Quickshell.execDetached(["omarkable-osk", "hide"])
    }
  }
}
