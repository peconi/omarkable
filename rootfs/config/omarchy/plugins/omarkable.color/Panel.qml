// omarkable.color: what is in color, as an Omarchy bar panel. The bar shows a palette in the bar's
// foreground like every other icon (the owner, 2026-12-27: the green one "on tablet it just looks
// gray. So let's actually just make it black like the rest so it looks uniform"; white over a dark
// strip behind a Transparent bar); a tap opens upstream's
// dropdown card (KeyboardPanel) with three ticks, each upstream's ToggleSwitch: the status bar, the
// wallpaper (wherever no window covers it) and the color apps (their windows: drawing, photo and PDF
// apps, the browser; the list is edited in Settings > Display & power or `omarkable-display
// color-apps`). Each applies at once through `omarkable-display color bar|wallpaper|apps on|off`
// (the bridge's color sets, the theme's paper or color variant; docs/rootfs.md "Display and power
// settings"); the state comes from the daemon's $XDG_RUNTIME_DIR/omarkable-display.json, watched, so
// Settings and this panel always agree. While the bar or the wallpaper is ticked the open card itself
// is in color (ShellOverlay.qml reports it), so the switches' accent shows in color.
import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Panel {
  id: root
  moduleName: "omarkable.color"
  ipcTarget: "omarkable.color"

  property var st: ({})
  property var pending: ({})             // part -> "on"/"off" just tapped, until the daemon's file says so
  // A Transparent bar shows the wallpaper through its strip, which the panel draws like the wallpaper
  // (omarkable-display zone_ticks): the Status bar switch then shows the Wallpaper's and is disabled.
  readonly property bool barFollows: root.st.bar !== "solid"
  function partOn(part) {
    if (part === "bar" && root.barFollows) return root.partOn("wallpaper")
    if (root.pending[part] !== undefined) return root.pending[part] === "on"
    if (part === "apps") return (root.st.color_apps || "auto") !== "off"
    return (part === "bar" ? root.st.color_bar : root.st.color_wallpaper) === "on"
  }
  readonly property bool colorOn: partOn("bar") || partOn("wallpaper") || partOn("apps")
  // A saturated green for the open card's hero icon while something is in color (the card is then
  // in color itself); the bar's icon stays in the bar's foreground.
  readonly property color accent: "#00a040"
  readonly property string glyph: String.fromCodePoint(0xF03D8)   // palette
  readonly property var parts: [
    { value: "bar", label: "Status bar", text: "The bar's icons and clock, and the open menu and panel." },
    { value: "wallpaper", label: "Wallpaper", text: "Wherever no window covers it. A key typed in a window stays fast." },
    { value: "apps", label: "Apps", text: "Drawing, photo and PDF apps and the browser, whenever they are on the screen." }
  ]
  function summary() {
    var on = []
    for (var i = 0; i < parts.length; i++) if (partOn(parts[i].value)) on.push(parts[i].label)
    return on.length ? on.join(" + ") : "Off"
  }

  property double lastToggle: 0          // a bouncing finger gives two presses: ignore the second
  function tap() {
    var now = Date.now()
    if (now - root.lastToggle < 600) return
    root.lastToggle = now
    root.toggle()
  }

  function setPart(part, on) {
    if (part === "bar" && root.barFollows) return
    var p = Object.assign({}, root.pending)
    p[part] = on ? "on" : "off"
    root.pending = p
    Quickshell.execDetached(["omarkable-display", "color", part, on ? "on" : "off"])
    pendingTimeout.restart()
  }

  FileView {
    id: stateFile
    path: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/omarkable-display.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      try { root.st = JSON.parse(text()) } catch (e) { }
      var p = Object.assign({}, root.pending)
      if (p.bar === root.st.color_bar) delete p.bar
      if (p.wallpaper === root.st.color_wallpaper) delete p.wallpaper
      if (p.apps !== undefined && (p.apps === "on") === ((root.st.color_apps || "auto") !== "off")) delete p.apps
      root.pending = p
    }
  }
  Timer { id: pendingTimeout; interval: 5000; onTriggered: root.pending = ({}) }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.glyph
    foreground: root.bar ? root.bar.barForeground : Commons.Color.foreground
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
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      anchors.fill: parent
      implicitHeight: column.implicitHeight
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(14)

        // ---------- Hero: palette · title/level ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight)

          Text {
            id: heroIcon
            textFormat: Text.PlainText
            text: root.glyph
            color: root.colorOn ? root.accent : root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.display
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
          }

          Column {
            id: heroLabels
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.heroTitleInset(heroIcon.width)
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Text {
              text: "Color"
              textFormat: Text.PlainText
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
              width: parent.width
            }
            Text {
              text: root.summary().toUpperCase()
              textFormat: Text.PlainText
              color: Qt.darker(root.bar.foreground, 1.4)
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 1.2
              elide: Text.ElideRight
              width: parent.width
            }
          }
        }

        Text {
          width: parent.width
          text: "Ticked parts are in color. Color takes a slower redraw there, so the fewer the faster."
          textFormat: Text.PlainText
          wrapMode: Text.WordWrap
          color: root.bar.foreground
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.bodySmall
        }

        PanelSeparator { foreground: root.bar.foreground }

        PanelSectionHeader {
          text: "Color on the screen"
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
        }

        // ---------- One row per part: label, line, upstream's switch; the whole row is the target ----------
        Repeater {
          model: root.parts
          Item {
            required property var modelData
            width: column.width
            implicitHeight: Math.max(partLabels.implicitHeight, partSwitch.implicitHeight) + Style.space(6)

            Column {
              id: partLabels
              anchors.left: parent.left
              anchors.right: partSwitch.left
              anchors.rightMargin: Style.space(10)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.spacing.labelGap

              Text {
                text: modelData.label
                textFormat: Text.PlainText
                color: root.bar.foreground
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.body
                font.bold: true
                width: parent.width
                elide: Text.ElideRight
              }
              Text {
                text: modelData.value === "bar" && root.barFollows ? "Follows Wallpaper while the bar is transparent." : modelData.text
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
                color: root.bar.foreground
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.bodySmall
                width: parent.width
              }
            }

            ToggleSwitch {
              id: partSwitch
              checked: root.partOn(modelData.value)
              enabled: !(modelData.value === "bar" && root.barFollows)
              opacity: enabled ? 1 : 0.5
              trackHeight: Math.round(Style.font.body * 1.6)
              foreground: root.bar.foreground
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              onToggled: root.setPart(modelData.value, !root.partOn(modelData.value))
            }

            // The whole row is the switch's tap target (a finger, not a mouse pointer).
            MouseArea {
              anchors.fill: parent
              z: -1
              onClicked: root.setPart(modelData.value, !root.partOn(modelData.value))
            }
          }
        }
      }
    }
  }
}
