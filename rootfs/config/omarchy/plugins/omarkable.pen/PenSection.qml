// omarkable.pen: the Marker as a section of upstream's battery panel (omarchy.power), under its power
// profile row, so the bar needs no item of its own for the pen. bar/TouchBar.qml makes one of these
// in the panel's content the moment upstream builds it (upstream's Panel.qml is not changed) and
// hands it the bar's plugin API (`bar`) and a PenWatch.qml (`watch`). Upstream's parts and sizes:
// PanelSeparator and PanelSectionHeader as above the power profile row, the glyph at the title size,
// the charge as a bar as upstream draws the battery's. Hidden until a pen was ever seen.
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Column {
  id: root
  property var bar
  property var watch
  readonly property bool omkPenSection: true      // TouchBar.qml finds it by this
  readonly property color ink: bar ? bar.foreground : Commons.Color.foreground

  width: parent ? parent.width : implicitWidth
  spacing: Style.space(10)
  visible: !!watch && watch.shown

  PanelSeparator { foreground: root.ink }

  PanelSectionHeader {
    text: "PEN"                                    // upstream's headers read in capitals ("POWER PROFILE")
    foreground: root.ink
    fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
  }

  // ---------- glyph · Marker / where it is · charge ----------
  Item {
    width: parent.width
    implicitHeight: Math.max(penIcon.implicitHeight, penLabels.implicitHeight, penValue.implicitHeight)

    Text {
      id: penIcon
      textFormat: Text.PlainText
      text: root.watch ? root.watch.glyph : ""
      color: root.ink
      font.family: root.bar ? root.bar.fontFamily : Style.font.family
      font.pixelSize: Style.font.title
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
    }

    Column {
      id: penLabels
      anchors.left: penIcon.right
      anchors.leftMargin: Style.space(10)
      anchors.right: penValue.left
      anchors.rightMargin: Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(2)

      Text {
        text: "Marker"
        textFormat: Text.PlainText
        color: root.ink
        font.family: root.bar ? root.bar.fontFamily : Style.font.family
        font.pixelSize: Style.font.bodySmall
        font.bold: true
        elide: Text.ElideRight
        width: parent.width
      }
      Text {
        text: root.watch ? root.watch.statusText : ""
        textFormat: Text.PlainText
        color: root.ink
        font.family: root.bar ? root.bar.fontFamily : Style.font.family
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
        width: parent.width
      }
    }

    Text {
      id: penValue
      textFormat: Text.PlainText
      text: root.watch && root.watch.charge >= 0 ? Commons.I18n.formatNumber(root.watch.charge) + "%" : "-"
      color: root.ink
      font.family: root.bar ? root.bar.fontFamily : Style.font.family
      font.pixelSize: Style.font.title
      font.bold: true
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
    }
  }

  // ---------- the charge as a bar, as upstream's battery panel draws it ----------
  Item {
    width: parent.width
    implicitHeight: Style.space(8)

    Rectangle {
      id: track
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      height: Style.space(6)
      radius: height / 2
      color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.12)
    }
    Rectangle {
      anchors.left: track.left
      anchors.verticalCenter: track.verticalCenter
      height: track.height
      radius: track.radius
      color: root.ink
      width: Math.max(track.height, track.width * Math.max(0, root.watch ? root.watch.charge : 0) / 100)
    }
  }
}
