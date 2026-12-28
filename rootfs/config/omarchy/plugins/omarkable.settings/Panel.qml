// omarkable.settings: the bar's gear as an Omarchy bar panel. A tap opens upstream's dropdown card
// (KeyboardPanel) with the things people change most, instead of the whole Settings window:
//   Themes            Omarchy's theme picker (the Omarchy menu at Style > Theme, which lists the
//                     e-ink themes on omarkable), straight to it; its second line names the
//                     current theme ("Current: Tokyo Night", Theme.js)
//   Wallpaper         "3/7 Name" with a left and a right arrow: the theme's previous and next
//                     background (omarkable-theme background prev|next, Super+Ctrl+W's cycle; Walls.js)
//   Wake on LAN       the switch Settings > Network has (omarkable-display wake-net on|off; full mode
//                     only, as there)
//   ----
//   Power...          the System menu the Omarchy logo's menu opens (Super+Escape), and beside it
//   System Settings   the Settings window the gear opened before (half width each, the operator's
//                     layout of 2026-12-27)
// Built from upstream's Panel, KeyboardPanel, BarIconButton, Button, ToggleSwitch and PanelSeparator
// like omarkable's other plugins; buttons with 6 px more vertical padding for a finger, every text in
// full ink, and the bar button ignores a second press within 600 ms (a bouncing finger).
import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Walls.js" as Walls
import "Theme.js" as Theme

Panel {
  id: root
  moduleName: "omarkable.settings"
  ipcTarget: "omarkable.settings"

  readonly property string glyph: String.fromCodePoint(0xF0493)       // nf-md-cog
  readonly property real padY: Style.spacing.controlPaddingY + Style.space(6)

  property double lastToggle: 0          // a bouncing finger gives two presses: ignore the second
  function tap() {
    var now = Date.now()
    if (now - root.lastToggle < 600) return
    root.lastToggle = now
    root.toggle()
  }

  // ---------- the Omarchy menu at a route (as the Omarchy logo opens it), and Settings ----------
  function openMenu(route) {
    root.close()
    var payload = JSON.stringify({ menu: route })
    if (root.bar && root.bar.shell && typeof root.bar.shell.toggle === "function" && root.bar.shell.toggle("omarchy.menu", payload))
      return
    Quickshell.execDetached(["omarkable-bar", "menu", route])
  }
  function openSettings() {
    root.close()
    Quickshell.execDetached(["omarkable-grid", "settings"])
  }

  // ---------- Themes: the current theme's name (upstream's record, omarkable's name for it) ----------
  readonly property string home: Quickshell.env("HOME") || ""
  property string themeFolder: ""
  property string themeInfo: ""
  readonly property string themeLine: Theme.label(root.themeFolder, root.themeInfo)
  FileView {
    path: root.home + "/.local/state/omarchy/current/theme.name"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.themeFolder = text()
    onLoadFailed: root.themeFolder = ""
  }
  FileView {
    path: root.home + "/.local/state/omarkable/theme/current.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.themeInfo = text()
    onLoadFailed: root.themeInfo = ""
  }

  // ---------- Wallpaper ----------
  property var walls: ({ items: [], index: -1 })
  function stepWall(dir) {
    var i = Walls.step(root.walls, dir)
    if (i < 0 || stepProc.running) return
    root.walls = { items: root.walls.items, index: i }      // shown at once, one refresh
    stepProc.command = ["omarkable-theme", "background", dir > 0 ? "next" : "prev"]
    stepProc.running = true
  }
  Process {
    id: listProc
    command: ["omarkable-theme", "background", "list"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.walls = Walls.parse(text) }
  }
  Process {
    id: stepProc
    onExited: { listProc.running = false; listProc.running = true }
  }

  // ---------- Wake on LAN (Settings > Network's row) ----------
  property var st: ({})
  property string wakePending: ""
  property bool full: false
  readonly property string wake: wakePending || (st.wake_net === "on" ? "on" : "off")
  readonly property bool wakeHeld: wake === "off" && String(st.wake_net_now || "").indexOf("held") === 0
  function setWake(on) {
    if (!root.full) return
    var v = on ? "on" : "off"
    if (v === root.wake) return
    root.wakePending = v
    Quickshell.execDetached(["omarkable-display", "wake-net", v])
    wakeTimeout.restart()
  }
  FileView {
    path: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/omarkable-display.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      try { root.st = JSON.parse(text()) } catch (e) { }
      if (root.st.wake_net === root.wakePending) root.wakePending = ""
    }
  }
  Timer { id: wakeTimeout; interval: 5000; onTriggered: root.wakePending = "" }
  // Full mode (a booted slot) has this file; Wake on LAN is full mode's, as in Settings.
  FileView {
    path: "/usr/lib/omarkable/full/boot-ok"
    printErrors: false
    onLoaded: root.full = true
    onLoadFailed: root.full = false
  }

  onOpenedChanged: if (opened) { listProc.running = false; listProc.running = true }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.glyph
    tooltipText: ""
    onPressed: function(b) { root.tap() }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(360))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      anchors.fill: parent
      implicitHeight: column.implicitHeight
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onMoveRequested: function(dx, dy) { if (dx !== 0) root.stepWall(dx) }

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(10)

        // ---------- Themes: "Themes" and under it "Current: <theme>" (one tap target) ----------
        Button {
          width: parent.width
          implicitHeight: themeLabels.implicitHeight + 2 * root.padY
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          bordered: true
          onClicked: root.openMenu("appearance.theme")

          Text {
            id: themeIcon
            textFormat: Text.PlainText
            text: String.fromCodePoint(0xF03D8)      // nf-md-palette
            color: root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.title
            anchors.left: parent.left
            anchors.leftMargin: Style.spacing.controlPaddingX
            anchors.verticalCenter: parent.verticalCenter
          }
          Column {
            id: themeLabels
            anchors.left: themeIcon.right
            anchors.leftMargin: Style.spacing.controlGap
            anchors.right: parent.right
            anchors.rightMargin: Style.spacing.controlPaddingX
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)
            Text {
              text: "Themes"
              textFormat: Text.PlainText
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.body
              elide: Text.ElideRight
              width: parent.width
            }
            Text {
              visible: text !== ""
              text: root.themeLine
              textFormat: Text.PlainText
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.bodySmall
              elide: Text.ElideRight
              width: parent.width
            }
          }
        }

        // ---------- Wallpaper: glyph · name and place in the cycle · previous, next ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(prevButton.implicitHeight, wallLabels.implicitHeight)

          Text {
            id: wallIcon
            textFormat: Text.PlainText
            text: String.fromCodePoint(0xF02E9)      // nf-md-image
            color: root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.title
            anchors.left: parent.left
            anchors.leftMargin: Style.spacing.controlPaddingX
            anchors.verticalCenter: parent.verticalCenter
          }
          Column {
            id: wallLabels
            anchors.left: wallIcon.right
            anchors.leftMargin: Style.space(10)
            anchors.right: prevButton.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)
            Text {
              text: "Wallpaper"
              textFormat: Text.PlainText
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.body
              elide: Text.ElideRight
              width: parent.width
            }
            Text {
              text: Walls.label(root.walls)
              textFormat: Text.PlainText
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.Wrap                    // a long picture title takes a second line
              maximumLineCount: 2
              elide: Text.ElideRight
              width: parent.width
            }
          }
          Button {
            id: prevButton
            width: implicitHeight * 1.2
            anchors.right: nextButton.left
            anchors.rightMargin: Style.space(6)
            anchors.verticalCenter: parent.verticalCenter
            iconText: String.fromCodePoint(0xF004D)  // nf-md-arrow_left
            iconSize: Style.font.title
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            verticalPadding: root.padY
            bordered: true
            enabled: root.walls.items.length > 1
            onClicked: root.stepWall(-1)
          }
          Button {
            id: nextButton
            width: implicitHeight * 1.2
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            iconText: String.fromCodePoint(0xF0054)  // nf-md-arrow_right
            iconSize: Style.font.title
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            verticalPadding: root.padY
            bordered: true
            enabled: root.walls.items.length > 1
            onClicked: root.stepWall(1)
          }
        }

        // ---------- Wake on LAN: the whole row is the switch's target ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(wakeSwitch.implicitHeight, wakeLabels.implicitHeight)
          opacity: root.full ? 1 : 0.5

          Text {
            id: wakeIcon
            textFormat: Text.PlainText
            text: String.fromCodePoint(0xF0317)      // nf-md-lan
            color: root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.title
            anchors.left: parent.left
            anchors.leftMargin: Style.spacing.controlPaddingX
            anchors.verticalCenter: parent.verticalCenter
          }
          Column {
            id: wakeLabels
            anchors.left: wakeIcon.right
            anchors.leftMargin: Style.space(10)
            anchors.right: wakeSwitch.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)
            Text {
              text: "Wake on LAN"
              textFormat: Text.PlainText
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.body
              elide: Text.ElideRight
              width: parent.width
            }
            Text {
              visible: text !== ""
              text: !root.full ? "Needs full mode" : (root.wakeHeld ? "On for now: an agent holds the tablet awake" : "")
              textFormat: Text.PlainText
              wrapMode: Text.WordWrap
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.bodySmall
              width: parent.width
            }
          }
          ToggleSwitch {
            id: wakeSwitch
            checked: root.wake === "on"
            interactive: root.full
            trackHeight: Math.round(Style.font.body * 1.6)
            foreground: root.bar.foreground
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            onToggled: root.setWake(root.wake !== "on")
          }
          MouseArea {
            anchors.fill: parent
            z: -1
            enabled: root.full
            onClicked: root.setWake(root.wake !== "on")
          }
        }

        PanelSeparator { foreground: root.bar.foreground }

        // ---------- Power on the left, System Settings on the right, half width each ----------
        Row {
          id: powerRow
          width: parent.width
          spacing: Style.space(10)
          MenuButton {
            width: (powerRow.width - powerRow.spacing) / 2
            iconText: String.fromCodePoint(0xF0425)   // nf-md-power
            text: "Power..."
            onClicked: root.openMenu("system")
          }
          MenuButton {
            width: (powerRow.width - powerRow.spacing) / 2
            iconText: root.glyph
            text: "System Settings"
            onClicked: root.openSettings()
          }
        }
      }
    }
  }

  component MenuButton: Button {
    width: parent ? parent.width : implicitWidth
    iconSize: Style.font.title
    fontSize: Style.font.body
    foreground: root.bar.foreground
    fontFamily: root.bar.fontFamily
    horizontalPadding: Style.spacing.controlPaddingX
    verticalPadding: root.padY
    leftAlign: true
    bordered: true
  }
}
