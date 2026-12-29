// omarkable.localsend: LocalSend's receiver as an Omarchy bar panel. The bar shows the send glyph
// (dimmed while the receiver is off) and what omarkable-localsend status reports (a request waiting,
// a file arriving or just received); a tap opens upstream's dropdown card (KeyboardPanel) with Accept and Decline while a
// request waits, the receiver's switch, and a button for LocalSend's window (the terminal that sends
// files and lists devices). Hidden when LocalSend is not installed (status prints nothing).
// omarkable-localsend status lines: "LS off", "LS? <request>", "LS <- <file>", "LS msg <text>",
// "LS <received or error>", "LS" (apps/localsend/bin/omarkable-localsend).
import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Panel {
  id: root
  moduleName: "omarkable.localsend"
  ipcTarget: "omarkable.localsend"

  property string line: ""                // the status line, "" = LocalSend not installed
  readonly property bool shown: line !== ""
  readonly property bool off: line === "LS off"
  readonly property bool waiting: line.indexOf("LS? ") === 0
  readonly property bool receiving: line.indexOf("LS <- ") === 0
  readonly property string detail: {
    if (waiting) return line.slice(4)
    if (receiving) return line.slice(6)
    if (line.indexOf("LS msg ") === 0) return "Message: " + line.slice(7)
    if (!off && line.length > 3) return line.slice(3)
    return ""
  }
  readonly property string stateText: off ? "Off" : waiting ? "Request waiting" : receiving ? "Receiving"
    : detail !== "" ? "Received" : "Ready to receive"
  readonly property int labelPx: setting("fontSize", 20)
  readonly property int pollMs: Math.max(5, Number(setting("interval", 60))) * 1000
  readonly property string glyph: String.fromCodePoint(0xF048A)   // nf-md-send

  property double lastToggle: 0          // a bouncing finger gives two presses: ignore the second
  function tap() {
    var now = Date.now()
    if (now - root.lastToggle < 600) return
    root.lastToggle = now
    root.toggle()
  }

  function refresh() { if (!statusProc.running) statusProc.running = true }
  function run(args) {
    Quickshell.execDetached(["omarkable-localsend"].concat(args))
    again.restart()
  }

  Process {
    id: statusProc
    command: ["omarkable-localsend", "status"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.line = String(text || "").trim().split("\n")[0]
    }
  }
  Timer { id: again; interval: 1500; onTriggered: root.refresh() }
  Timer { interval: root.opened ? 3000 : root.pollMs; running: true; repeat: true; onTriggered: root.refresh() }
  Component.onCompleted: refresh()
  onOpenedChanged: if (opened) refresh()
  onShownChanged: if (!shown) close()

  visible: shown
  implicitWidth: shown ? button.implicitWidth : 0
  implicitHeight: shown ? button.implicitHeight : 0

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.glyph
    // Off is the icon at upstream's dimmed opacity alone, no word beside it (the owner, 2026-12-29:
    // "remove prefix/words, we just need icon opacity to be the indicator").
    labelText: vertical ? "" : root.waiting ? "?" : root.receiving ? "..." : ""
    fontSize: root.labelPx
    dimmed: root.off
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
    contentWidth: panel.fittedContentWidth(Style.space(340))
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

        // ---------- Hero: glyph · title/state ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight)

          Text {
            id: heroIcon
            textFormat: Text.PlainText
            text: root.glyph
            color: root.bar.foreground
            opacity: root.off ? 0.45 : 1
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
              text: "LocalSend"
              textFormat: Text.PlainText
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
              width: parent.width
            }
            Text {
              text: root.stateText.toUpperCase()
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
          visible: text !== ""
          width: parent.width
          text: root.detail
          textFormat: Text.PlainText
          wrapMode: Text.WordWrap
          color: root.bar.foreground
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.body
        }

        // ---------- A request waits: answer it here ----------
        Row {
          id: answerRow
          visible: root.waiting
          width: parent.width
          spacing: Style.space(6)
          readonly property real cellWidth: (width - spacing) / 2

          Button {
            width: answerRow.cellWidth
            text: "Accept"
            fontSize: Style.font.body
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            verticalPadding: Style.spacing.controlPaddingY + Style.space(6)
            bordered: true
            active: true
            onClicked: root.run(["accept"])
          }
          Button {
            width: answerRow.cellWidth
            text: "Decline"
            fontSize: Style.font.body
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            verticalPadding: Style.spacing.controlPaddingY + Style.space(6)
            bordered: true
            onClicked: root.run(["decline"])
          }
        }

        PanelSeparator { foreground: root.bar.foreground }

        // ---------- The receiver: on or off ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(recvLabels.implicitHeight, recvSwitch.implicitHeight)

          Column {
            id: recvLabels
            anchors.left: parent.left
            anchors.right: recvSwitch.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.spacing.labelGap

            Text {
              text: "Receive files"
              textFormat: Text.PlainText
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.body
              font.bold: true
              width: parent.width
              elide: Text.ElideRight
            }
            Text {
              text: "Phones and computers on this network can send to the tablet; files go to Downloads."
              textFormat: Text.PlainText
              wrapMode: Text.WordWrap
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.bodySmall
              width: parent.width
            }
          }

          ToggleSwitch {
            id: recvSwitch
            checked: !root.off
            trackHeight: Math.round(Style.font.body * 1.6)
            foreground: root.bar.foreground
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            onToggled: root.run([root.off ? "start" : "stop"])
          }

          MouseArea {
            anchors.fill: parent
            z: -1
            onClicked: root.run([root.off ? "start" : "stop"])
          }
        }

        // LocalSend's window: send files, list devices, answer with a pairing (P).
        Button {
          width: parent.width
          iconText: root.glyph
          iconSize: Style.font.title
          text: "Open LocalSend"
          fontSize: Style.font.body
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          horizontalPadding: Style.spacing.controlPaddingX
          verticalPadding: Style.spacing.controlPaddingY + Style.space(6)
          bordered: true
          onClicked: {
            root.close()
            root.run(["open"])
          }
        }
      }
    }
  }
}
