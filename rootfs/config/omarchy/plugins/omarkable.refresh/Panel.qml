// omarkable.refresh: the e-ink refresh level as an Omarchy bar panel. The bar shows a speedometer
// (slow, medium or full needle for calm, balanced, crisp); a tap opens upstream's dropdown card
// (KeyboardPanel) with the three levels as upstream's buttons, the way the battery panel offers its
// power profiles. A level applies at once through omarkable-display (the bridge's clean-up timings,
// docs/hardware.md 8.5); the state comes from the daemon's $XDG_RUNTIME_DIR/omarkable-display.json,
// watched, so a change made in Settings or by a power profile shows here too. Replaces the bar's
// earlier speedometer, which went to the next level on each tap (the earlier bar module DisplayToggles.qml).
import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Panel {
  id: root
  moduleName: "omarkable.refresh"
  ipcTarget: "omarkable.refresh"

  property var st: ({})
  property string pending: ""             // the level just tapped, until the daemon's file says so
  readonly property string level: pending || st.level || "calm"
  readonly property var levels: [
    { value: "calm", label: "Calm", text: "Clean-ups only after real pauses: fewest flashes, a little more ghosting while you work." },
    { value: "balanced", label: "Balanced", text: "A finished line is cleaned after a short pause, at most once every 8 seconds while you type." },
    { value: "crisp", label: "Crisp", text: "Always clean; flashes more often." }
  ]

  function glyphFor(lv) {
    if (lv === "calm") return String.fromCodePoint(0xF0F86)    // speedometer-slow
    if (lv === "crisp") return String.fromCodePoint(0xF04C5)   // speedometer
    return String.fromCodePoint(0xF0F85)                       // speedometer-medium
  }
  function info(lv) {
    for (var i = 0; i < levels.length; i++) if (levels[i].value === lv) return levels[i]
    return levels[1]
  }

  property double lastToggle: 0          // a bouncing finger gives two presses: ignore the second
  function tap() {
    var now = Date.now()
    if (now - root.lastToggle < 600) return
    root.lastToggle = now
    root.toggle()
  }

  function setLevel(lv) {
    if (lv === root.level) return
    root.pending = lv
    Quickshell.execDetached(["omarkable-display", "level", lv])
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
      if (root.st.level === root.pending) root.pending = ""
    }
  }
  Timer { id: pendingTimeout; interval: 5000; onTriggered: root.pending = "" }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.glyphFor(root.level)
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
      onMoveRequested: function(dx, dy) {
        var i = ["calm", "balanced", "crisp"].indexOf(root.level) + dx
        if (dx !== 0 && i >= 0 && i < 3) root.setLevel(["calm", "balanced", "crisp"][i])
      }

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(14)

        // ---------- Hero: glyph · title/level ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight)

          Text {
            id: heroIcon
            textFormat: Text.PlainText
            text: root.glyphFor(root.level)
            color: root.bar.foreground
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
              text: "Refresh"
              textFormat: Text.PlainText
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
              width: parent.width
            }
            Text {
              text: root.info(root.level).label.toUpperCase()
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
          text: root.info(root.level).text
          textFormat: Text.PlainText
          wrapMode: Text.WordWrap
          color: root.bar.foreground
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.bodySmall
        }

        PanelSeparator { foreground: root.bar.foreground }

        PanelSectionHeader {
          text: "Refresh level"
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
        }

        Row {
          id: levelRow
          width: parent.width
          spacing: Style.space(6)
          readonly property real cellWidth: (width - spacing * (root.levels.length - 1)) / root.levels.length

          Repeater {
            model: root.levels
            Button {
              required property var modelData
              width: levelRow.cellWidth
              iconText: root.glyphFor(modelData.value)
              iconSize: Style.font.title
              text: modelData.label
              fontSize: Style.font.body
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              horizontalPadding: Style.spacing.controlPaddingX
              verticalPadding: Style.spacing.controlPaddingY + Style.space(6)
              bordered: true
              active: root.level === modelData.value
              selected: root.level === modelData.value
              onClicked: root.setLevel(modelData.value)
            }
          }
        }

        // One full-screen flash that clears all ghosting (Settings' Full refresh now, Super+Ctrl+R).
        Button {
          width: parent.width
          iconText: String.fromCodePoint(0xF0450)   // refresh
          iconSize: Style.font.title
          text: "Full refresh now"
          fontSize: Style.font.body
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          horizontalPadding: Style.spacing.controlPaddingX
          verticalPadding: Style.spacing.controlPaddingY + Style.space(6)
          bordered: true
          onClicked: {
            root.close()
            Quickshell.execDetached(["sh", "-c", "sleep 0.4; exec omarkable-refresh"])
          }
        }
      }
    }
  }
}
