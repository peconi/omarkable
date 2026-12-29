// omarkable.frontlight: the front light as an Omarchy bar panel. The bar shows the light's state in its
// glyph (Light.js: a solid sun when off, half filled in between, hollow at full) and its level only
// when the panel's "Show % in status bar" is on (off by default; omarkable-display bar-light-pct,
// session.conf OMK_BAR_LIGHT_PCT, read back from the daemon's state file); a tap opens upstream's dropdown card (KeyboardPanel) with a slider and four steps, built from
// upstream's own panel parts (qs.Ui: Panel, BarIconButton, PanelSlider, Button), so it looks and
// behaves like Omarchy's panels (Escape or a tap outside closes it, Tab moves to the next panel).
//
// Why not upstream's omarchy.monitor (brightness): it lists displays from Hyprland (hyprctl monitors)
// and adds a text-size slider that writes ~/.config/omarchy/shell.toml, which omarkable's Menu text
// setting owns. The Paper Pro's front light is the backlight rm_frontlight (0 to 2047, the AW99703
// LED driver; docs/hardware.md); omarkable-status light-set writes it (the session user is in its
// group) and the panel reads actual_brightness back.
import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Light.js" as Light

Panel {
  id: root
  moduleName: "omarkable.frontlight"
  ipcTarget: "omarkable.frontlight"

  readonly property string light: "/sys/class/backlight/rm_frontlight"
  property int level: -1                 // percent, -1 while unknown (no front light)
  readonly property bool present: level >= 0
  readonly property int labelPx: setting("fontSize", 20)
  readonly property int pollMs: Math.max(5, Number(setting("interval", 60))) * 1000
  readonly property var steps: [
    { label: "Off", value: 0 }, { label: "Low", value: 20 }, { label: "Medium", value: 50 }, { label: "Full", value: 100 }
  ]
  readonly property string glyph: String.fromCodePoint(0xF00DF)   // nf-md-brightness_6 (the panel's hero)

  // Show % in status bar: the saved choice (omarkable-display's state file), or the one just tapped
  // until the daemon's file says the same (at most 5 s), so the bar changes at once.
  property var st: ({})
  property var pendingPct: undefined
  readonly property bool showPct: pendingPct !== undefined ? pendingPct
    : (st.bar_light_pct === "on" ? true : false)
  function setShowPct(on) {
    root.pendingPct = on
    Quickshell.execDetached(["omarkable-display", "bar-light-pct", on ? "on" : "off"])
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
      if (root.pendingPct !== undefined && (root.st.bar_light_pct === "on") === root.pendingPct) root.pendingPct = undefined
    }
  }
  Timer { id: pendingTimeout; interval: 5000; onTriggered: root.pendingPct = undefined }

  // A finger that bounces on the glass gives two presses; the second would close the panel again.
  property double lastToggle: 0
  function tap() {
    var now = Date.now()
    if (now - root.lastToggle < 600) return
    root.lastToggle = now
    root.toggle()
  }

  // A poll reloads both files; the level is taken when a load has finished (onLoaded). Reading
  // text() right after reload() gave the previous poll's value: on the tablet the bar's icon showed
  // the light one poll late (half filled a minute after the light went to full).
  function read() {
    cur.reload()
    max.reload()
  }
  function take() {
    var c = parseInt(String(cur.text()).trim(), 10), m = parseInt(String(max.text()).trim(), 10)
    root.level = (isFinite(c) && isFinite(m) && m > 0) ? Math.round(c * 100 / m) : -1
  }

  function setLevel(p) {
    p = Math.max(0, Math.min(100, Math.round(p)))
    root.level = p
    Quickshell.execDetached(["omarkable-status", "light-set", String(p)])
    settle.restart()
  }

  function label(p) { return p <= 0 ? "off" : Commons.I18n.formatNumber(p) + "%" }

  FileView { id: cur; path: root.light + "/actual_brightness"; printErrors: false; onLoaded: root.take(); onLoadFailed: root.take() }
  FileView { id: max; path: root.light + "/max_brightness"; printErrors: false; onLoaded: root.take() }
  // The LED driver ramps for 640 ms; read the level it settled on.
  Timer { id: settle; interval: 900; onTriggered: root.read() }
  Timer { interval: root.opened ? 5000 : root.pollMs; running: true; repeat: true; onTriggered: root.read() }
  Component.onCompleted: read()
  onOpenedChanged: if (opened) read()

  visible: present
  implicitWidth: present ? button.implicitWidth : 0
  implicitHeight: present ? button.implicitHeight : 0

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: Light.glyph(root.level)
    labelText: root.present && !vertical ? Light.label(root.level, root.showPct, Commons.I18n.formatNumber) : ""
    fontSize: root.labelPx
    tooltipText: ""
    onPressed: function(b) { if (root.present) root.tap() }

    // Off: the hollow sun's round middle filled in the glyph's own ink (Light.js), centered on the
    // glyph's painted middle as upstream's BarIconButton reports it.
    Rectangle {
      readonly property real d: Math.round(button.glyphPaintedWidth * Light.DISC)
      visible: root.present && Light.disc(root.level) && d > 0
      width: d
      height: d
      radius: d / 2
      antialiasing: true
      x: Math.round(button.width / 2 + button.opticalCenterErrorX + button.labelExtent / 2 - d / 2)
      y: Math.round(button.height / 2 + button.opticalCenterErrorY - d / 2)
      color: button.active && button.useActiveColor ? button.activeColor : button.foreground
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened && root.present
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(340))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      anchors.fill: parent
      implicitHeight: column.implicitHeight
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onMoveRequested: function(dx, dy) { if (dx !== 0) root.setLevel(root.level + dx * 10) }

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(14)

        // ---------- Hero: glyph · title/status · level ----------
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
              text: "Front light"
              textFormat: Text.PlainText
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
              width: parent.width
            }
            Text {
              text: (root.level > 0 ? "On" : "Off").toUpperCase()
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
            text: Commons.I18n.formatNumber(Math.round(slider.dragging ? slider.liveValue : Math.max(0, root.level))) + "%"
            color: root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.displayLarge
            font.bold: true
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
          }
        }

        // ---------- Brightness slider: set on release (each write is one LED ramp) ----------
        PanelSlider {
          id: slider
          width: parent.width
          bar: root.bar
          minimum: 0
          maximum: 100
          step: 10
          integer: true
          tickCount: 5
          // A bigger knob and track than a mouse needs: a finger or the pen drags it on the panel.
          knobSize: Math.max(18, Math.round(Style.spacing.controlHeight * 0.6))
          trackHeight: Math.max(6, Math.round(Style.spacing.controlHeight * 0.18))
          value: Math.max(0, root.level)
          onReleased: function(v) { root.setLevel(v) }
        }

        PanelSeparator { foreground: root.bar.foreground }

        PanelSectionHeader {
          text: "Steps"
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
        }

        Row {
          id: stepRow
          width: parent.width
          spacing: Style.space(6)
          readonly property real cellWidth: (width - spacing * (root.steps.length - 1)) / root.steps.length

          Repeater {
            model: root.steps
            Button {
              required property var modelData
              width: stepRow.cellWidth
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

        PanelSeparator { foreground: root.bar.foreground }

        // ---------- Show % in status bar (the owner, 2026-12-29: at the bottom, under Steps) ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(pctLabel.implicitHeight, pctSwitch.implicitHeight)

          Text {
            id: pctLabel
            text: "Show % in status bar"
            textFormat: Text.PlainText
            color: root.bar.foreground
            font.family: root.bar.fontFamily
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
            checked: root.showPct
            trackHeight: Math.round(Style.font.body * 1.6)
            foreground: root.bar.foreground
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            onToggled: root.setShowPct(!root.showPct)
          }

          MouseArea {
            anchors.fill: parent
            z: -1
            onClicked: root.setShowPct(!root.showPct)
          }
        }
      }
    }
  }
}
