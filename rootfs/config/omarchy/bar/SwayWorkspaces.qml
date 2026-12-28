// omarkable: Omarchy Shell's workspaces widget for sway (i3 IPC), used in place of upstream's
// omarchy.workspaces, which speaks only Hyprland IPC (on sway it shows 1 to 5 with none active).
// A custom bar module (shell.json: "type": "qml", "source": this file), so upstream's files stay
// untouched. Looks like upstream's: the numbers 1 to 5, empty ones dimmed; the tablet profile marks
// the shown workspace by weight and a small dot under it instead of a filled block. In the e-ink
// theme's color variant (color level on) an underline in the theme's accent takes the dot's place
// (omarkable's own theme: the brand green); the paper variant draws exactly what it drew before, so it
// costs nothing there. A tap switches.
//
// Where the bar is too narrow for every number (the tablet in portrait at Medium: the workspaces and
// the status items met, the dimmed 5 touching LocalSend's arrow), the empty numbers step out and only
// the workspaces sway lists (with windows, or shown) stay. TouchBar.qml measures the sections in its
// fit() and sets `compact`; "hideEmpty" in this module's shell.json entry overrides it: "auto"
// (default, follow the room), "always" or "never".
import QtQuick
import Quickshell
import Quickshell.I3
import Quickshell.Io

Item {
  id: root
  property var bar
  property string moduleName
  property var settings

  readonly property int count: settings && settings.count ? settings.count : 5
  readonly property string hideEmpty: settings && settings.hideEmpty ? String(settings.hideEmpty) : "auto"
  // Set by TouchBar.qml's fit() while the left and right sections would overlap with every number.
  property bool compact: false
  readonly property bool emptyOut: hideEmpty === "always" || (hideEmpty === "auto" && compact)
  // The bar's foreground of the moment: white over a dark wallpaper strip on a Transparent bar
  // (upstream's barForeground, from omarchy-bar-text-color), the theme's text otherwise.
  readonly property color fg: bar ? bar.barForeground : "black"
  readonly property int size: bar ? bar.barSize : 26
  // Upstream's body size: the bar is 26 px at the 12 px font base and both scale with shell.toml's
  // [font] base-size, so this follows the tablet profile's bigger type without importing the shell's
  // own singletons.
  readonly property int fontPx: settings && settings.fontSize ? settings.fontSize : Math.round(size * 12 / 26)
  // About 8 mm per number on the 229 ppi panel at scale 2 (36 logical px), whichever is wider.
  readonly property int slot: Math.max(36, Math.round(fontPx * 1.6))

  // The e-ink theme (omarkable-theme writes this file on every theme or variant change).
  property var theme: ({})
  readonly property bool colorVariant: theme.variant === "color"
  readonly property color accent: theme.accent || "#678549"
  FileView {
    path: (Quickshell.env("HOME") || "") + "/.local/state/omarkable/theme/current.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      try { root.theme = JSON.parse(text()) } catch (e) { }
    }
  }

  function workspace(n) {
    var values = I3.workspaces.values
    for (var i = 0; i < values.length; i++) {
      if (values[i].number === n) return values[i]
    }
    return null
  }

  implicitWidth: row.implicitWidth
  implicitHeight: size

  Row {
    id: row
    anchors.verticalCenter: parent.verticalCenter

    Repeater {
      model: root.count

      Item {
        id: cell
        required property int index
        readonly property int num: index + 1
        readonly property var ws: root.workspace(num)
        readonly property bool shown: ws !== null && ws.focused

        // Row leaves an invisible cell out, so the row shrinks to the numbers that stay.
        visible: !root.emptyOut || cell.ws !== null
        width: root.slot
        height: root.size

        Text {
          id: label
          anchors.centerIn: parent
          anchors.verticalCenterOffset: -Math.round(root.fontPx * 0.1)
          text: String(cell.num)
          color: root.fg
          // sway lists a workspace only while it has windows or is shown.
          opacity: cell.ws !== null ? 1 : 0.45
          font.family: root.bar ? root.bar.fontFamily : "monospace"
          font.pixelSize: root.fontPx
          font.bold: cell.shown
        }

        // Color variant: an accent underline under the number (about 0.9 mm thick at fontPx 24).
        Rectangle {
          visible: cell.shown && root.colorVariant
          width: Math.round(root.slot * 0.62)
          height: Math.max(3, Math.round(root.fontPx / 6))
          color: root.accent
          anchors.horizontalCenter: parent.horizontalCenter
          anchors.top: label.bottom
          anchors.topMargin: 1
        }

        Rectangle {
          visible: cell.shown && !root.colorVariant
          width: Math.max(4, Math.round(root.fontPx / 4))
          height: width
          radius: width / 2
          color: root.fg
          anchors.horizontalCenter: parent.horizontalCenter
          anchors.top: label.bottom
          anchors.topMargin: 1
        }

        MouseArea {
          anchors.fill: parent
          onClicked: I3.dispatch("workspace number " + cell.num)
        }
      }
    }
  }
}
