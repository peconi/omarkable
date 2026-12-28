// omarkable.pen: the reMarkable Marker as an Omarchy bar panel, for where upstream's battery panel
// does not run (light mode: no UPower; shell-fallbacks.json puts this item beside the battery status
// item). In full mode the pen is a section of upstream's battery panel instead (PenSection.qml, put
// there by bar/TouchBar.qml), so the bar has one battery item. The bar shows the pen glyph and the
// Marker's charge, as PenWatch.qml reads it (live from the digitizer or the holder, else the last
// value seen); a tap opens upstream's dropdown card (KeyboardPanel) with the charge as a bar, as
// upstream's battery panel draws it, and where it charges or that the value is the last one seen.
// Hidden only until a pen was ever seen.
import QtQuick
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Panel {
  id: root
  moduleName: "omarkable.pen"
  ipcTarget: "omarkable.pen"

  PenWatch {
    id: watch
    pollMs: Math.max(10, Number(setting("interval", 300))) * 1000
    fast: root.opened
  }
  readonly property bool shown: watch.shown
  readonly property int charge: watch.charge
  readonly property int labelPx: setting("fontSize", 20)
  readonly property string glyph: watch.glyph

  property double lastToggle: 0          // a bouncing finger gives two presses: ignore the second
  function tap() {
    var now = Date.now()
    if (now - root.lastToggle < 600) return
    root.lastToggle = now
    root.toggle()
  }
  onShownChanged: if (!shown) close()

  visible: shown
  implicitWidth: shown ? button.implicitWidth : 0
  implicitHeight: shown ? button.implicitHeight : 0

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.glyph
    labelText: root.charge >= 0 && !vertical ? Commons.I18n.formatNumber(root.charge) + "%" : ""
    fontSize: root.labelPx
    tooltipText: ""
    onPressed: function(b) { if (root.shown) root.tap() }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened && root.shown
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(320))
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

        // ---------- Hero: pen · title/status · charge ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight, heroValue.implicitHeight)

          Text {
            id: heroIcon
            textFormat: Text.PlainText
            text: root.glyph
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
            anchors.right: heroValue.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Text {
              text: "Marker"
              textFormat: Text.PlainText
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
              width: parent.width
            }
            Text {
              text: watch.statusText.toUpperCase()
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

          Text {
            id: heroValue
            textFormat: Text.PlainText
            text: root.charge >= 0 ? Commons.I18n.formatNumber(root.charge) + "%" : "-"
            color: root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.displayLarge
            font.bold: true
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
          }
        }

        // ---------- The charge as a bar, as upstream's battery panel draws it ----------
        Item {
          width: parent.width
          implicitHeight: Style.space(12)

          Rectangle {
            id: track
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            height: Style.space(8)
            radius: height / 2
            color: Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.12)
          }
          Rectangle {
            anchors.left: track.left
            anchors.verticalCenter: track.verticalCenter
            height: track.height
            radius: track.radius
            color: root.bar.foreground
            width: Math.max(track.height, track.width * Math.max(0, root.charge) / 100)
          }
        }

        Column {
          width: parent.width
          spacing: Style.spacing.labelGap
          InfoPair { label: "Pen"; value: watch.pen.present ? "Connected" : "Not connected" }
          InfoPair {
            label: "Holder"
            value: watch.inHolder ? (watch.holder.status === "Full" ? "Charged" : "Charging") : "Not in the holder"
          }
        }
      }
    }
  }

  component InfoPair: Row {
    property string label: ""
    property string value: ""
    width: parent.width
    spacing: Style.space(8)
    Text {
      text: label
      textFormat: Text.PlainText
      color: root.bar.foreground
      font.family: root.bar.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
    Item { width: Math.max(0, parent.width - parent.children[0].implicitWidth - parent.children[2].implicitWidth - parent.spacing * 2); height: 1 }
    Text {
      text: value
      textFormat: Text.PlainText
      color: root.bar.foreground
      font.family: root.bar.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
  }
}
