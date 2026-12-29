// omarkable: "Show % in status bar" at the bottom of upstream's battery panel (the owner, 2026-12-29:
// "add the same toggle to the bottom of Battery panel too, so that way users who do not care about
// seeing % get more real estate"). TouchBar.qml puts it in the panel's content Column, as the pen
// section, and keeps it last; upstream's Panel.qml is not changed. The choice is omarkable-display's
// bar-battery-pct (session.conf OMK_BAR_BATTERY_PCT, on by default); under 5 % the bar shows the
// percent whatever it says.
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Column {
  id: root
  property var bar
  property bool checked: true
  signal toggled()
  readonly property bool omkPctRow: true          // TouchBar.qml finds it by this
  readonly property color ink: bar ? bar.foreground : Commons.Color.foreground

  width: parent ? parent.width : implicitWidth
  spacing: Style.space(14)

  PanelSeparator { foreground: root.ink }

  Item {
    width: parent.width
    implicitHeight: Math.max(pctLabel.implicitHeight, pctSwitch.implicitHeight)

    Text {
      id: pctLabel
      text: "Show % in status bar"
      textFormat: Text.PlainText
      color: root.ink
      font.family: root.bar ? root.bar.fontFamily : Style.font.family
      font.pixelSize: Style.font.body
      font.bold: true
      elide: Text.ElideRight
      anchors.left: parent.left
      anchors.right: pctSwitch.left
      anchors.rightMargin: Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
    }

    ToggleSwitch {
      id: pctSwitch
      checked: root.checked
      trackHeight: Math.round(Style.font.body * 1.6)
      foreground: root.ink
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      onToggled: root.toggled()
    }

    MouseArea {
      anchors.fill: parent
      z: -1
      onClicked: root.toggled()
    }
  }
}
