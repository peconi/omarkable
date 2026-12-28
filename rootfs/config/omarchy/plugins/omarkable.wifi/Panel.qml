// omarkable.wifi: Wi-Fi as an Omarchy bar panel, driven by iwd. Upstream's own Wi-Fi panel
// (omarchy.network) reads NetworkManager, and NetworkManager over iwd deleted iwd's saved network
// whenever iwd restarted under it (apps/barpanels/install.sh, OMK_BARPANELS_NM), so full mode runs iwd
// alone and this plugin gives it upstream's look and touch: the hero with the network in use and the
// on/off switch, signal, security and addresses, the networks in range (known first, then others),
// tap to join (a password row under the network, the on-screen keyboard while the Type Folio is off),
// tap the network in use to leave it, Forget on a saved network (a second tap confirms), saved
// networks out of range, Scan, and Network settings (Settings > Network).
//
// Everything goes through the root helper's Wi-Fi rows, the same ones Settings uses
// (`sudo -n omarkable-settings-root wifi status | list [--no-scan] | known | connect SSID |
// forget SSID | disconnect | on | off`, rootfs/bin/omarkable-settings-root): iwd's D-Bus API, the
// password on the helper's stdin, never on a command line. The bar's glyph comes from
// `omarkable-status wifi` (no root, cheap) at the entry's interval (60 s; the saver profile five
// times slower); the panel reads the helper while it is open. Built from upstream's qs.Ui parts like
// omarkable's other plugins; the e-ink themes draw no fills, so the network in use is marked in bold
// with a "Connected" line, not by a fill.
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Panel {
  id: root
  moduleName: "omarkable.wifi"
  ipcTarget: "omarkable.wifi"

  readonly property var helper: ["sudo", "-n", "/usr/local/bin/omarkable-settings-root", "wifi"]
  property var st: ({})                 // wifi status: enabled, state, ssid, strength, rssi, security, ip, gateway
  property var nets: []                 // networks in range: ssid, strength, secured, security, active, saved
  property var known: []                // saved networks: ssid, security, in_range
  property bool loaded: false           // the helper has answered once since the panel opened
  property string helperError: ""
  property bool scanning: false
  property string barGlyph: ""
  property string actionKind: ""        // connect | disconnect | forget | power
  property string actionSsid: ""
  property string failureSsid: ""
  property string failureText: ""
  property string passwordSsid: ""      // the network whose password row is open
  property string passwordText: ""
  property bool revealed: false
  property string forgetAsk: ""         // the network whose Forget waits for its second tap
  property bool oskShown: false         // this panel showed the on-screen keyboard
  readonly property bool busy: actionKind !== ""
  readonly property bool wifiOn: st.enabled === true
  readonly property bool connected: st.state === "connected" && !!st.ssid
  readonly property int pollMs: Math.max(5, Number(setting("interval", 60))) * 1000
  readonly property string offGlyph: String.fromCodePoint(0xF092E)   // wifi_strength_off

  // upstream's Model.wifiIconFor: outline, then one to four bars
  function wifiIcon(strength) {
    var s = Number(strength || 0)
    var icons = [0xF092F, 0xF091F, 0xF0922, 0xF0925, 0xF0928]
    return String.fromCodePoint(icons[s >= 60 ? 4 : s >= 50 ? 3 : s >= 40 ? 2 : s >= 15 ? 1 : 0])
  }
  readonly property string heroGlyph: !wifiOn ? offGlyph : connected ? wifiIcon(st.strength) : String.fromCodePoint(0xF092F)

  function securityLabel(kind) {
    if (kind === "open") return "Open"
    if (kind === "psk") return "WPA Personal"
    if (kind === "8021x") return "WPA Enterprise"
    return kind || "--"
  }

  // Known networks first, then the others; in each the one in use first, then by signal (upstream's order).
  readonly property var rows: {
    var k = [], o = []
    for (var i = 0; i < nets.length; i++) (nets[i].saved ? k : o).push(nets[i])
    var by = function(a, b) { return (b.active ? 1 : 0) - (a.active ? 1 : 0) || b.strength - a.strength }
    return k.sort(by).concat(o.sort(by))
  }
  readonly property var away: {
    var r = []
    for (var i = 0; i < known.length; i++) if (!known[i].in_range) r.push(known[i])
    return r
  }
  function sectionTitle(index) {
    var n = rows[index]
    if (!n) return ""
    if (n.saved && index === 0) return "KNOWN NETWORKS"
    if (!n.saved && (index === 0 || rows[index - 1].saved)) return "OTHER NETWORKS"
    return ""
  }

  property double lastToggle: 0          // a bouncing finger gives two presses: ignore the second
  function tap() {
    var now = Date.now()
    if (now - root.lastToggle < 600) return
    root.lastToggle = now
    root.toggle()
  }

  // ---------- reading ----------
  // The bar's glyph: while the panel is open the helper's status (an iw read during a scan once came
  // back empty and the bar showed Wi-Fi off under an open panel that said connected), else the
  // cheap status item.
  function refreshBar() {
    if (root.opened) { root.barGlyph = root.heroGlyph; return }
    if (!barProc.running) barProc.running = true
  }
  function refresh(scan) {
    if (!statusProc.running) statusProc.running = true
    if (!knownProc.running) knownProc.running = true
    if (!listProc.running) {
      listProc.command = root.helper.concat(["list", "--no-scan"])
      listProc.running = true
    }
    if (scan) root.scan()
  }
  function refreshLight() {
    if (!statusProc.running) statusProc.running = true
    if (!listProc.running && !scanProc.running) {
      listProc.command = root.helper.concat(["list", "--no-scan"])
      listProc.running = true
    }
  }
  function scan() {
    if (scanProc.running || !root.wifiOn) return
    root.scanning = true
    scanProc.running = true
  }
  function parse(text, fallback) {
    try { return JSON.parse(String(text || "").trim()) } catch (e) { return fallback }
  }
  // A list is replaced only when the helper's answer changed: a new model rebuilds every row, which
  // on e-ink redraws the card and drops a tap that lands meanwhile.
  property string netsJson: ""
  property string knownJson: ""
  property string stJson: ""
  function takeNets(text) {
    var j = String(text || "").trim()
    if (j === "" || j === root.netsJson) return
    var l = root.parse(j, null)
    if (l) { root.netsJson = j; root.nets = l }
  }
  function takeKnown(text) {
    var j = String(text || "").trim()
    if (j === "" || j === root.knownJson) return
    var l = root.parse(j, null)
    if (l) { root.knownJson = j; root.known = l }
  }

  Process {
    id: barProc
    command: ["omarkable-status", "wifi"]
    // A read started just before the panel opened never replaces the helper's glyph under it.
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: { if (!root.opened) root.barGlyph = String(text || "").trim() } }
  }
  Process {
    id: statusProc
    command: root.helper.concat(["status"])
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var j = String(text || "").trim()
        var s = root.parse(j, null)
        if (!s) return
        root.helperError = ""
        root.loaded = true
        if (j !== root.stJson) { root.stJson = j; root.st = s }
      }
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: if (String(text || "").trim() !== "") root.helperError = String(text).trim().split("\n").pop()
    }
  }
  Process {
    id: listProc
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.takeNets(text) }
  }
  Process {
    id: scanProc
    command: root.helper.concat(["list"])
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.takeNets(text) }
    onExited: { root.scanning = false; if (!knownProc.running) knownProc.running = true }
  }
  Process {
    id: knownProc
    command: root.helper.concat(["known"])
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.takeKnown(text) }
  }

  // ---------- acting ----------
  property string pendingSecret: ""
  Process {
    id: actionProc
    stdinEnabled: true
    onStarted: {
      // the password goes to the helper's stdin (one line), never into its arguments
      write(root.pendingSecret + "\n")
      root.pendingSecret = ""
    }
    stderr: StdioCollector { id: actionErr; waitForEnd: true }
    onExited: function(code) {
      var kind = root.actionKind, ssid = root.actionSsid
      root.actionKind = ""
      root.actionSsid = ""
      if (code !== 0) {
        var msg = String(actionErr.text || "").trim().split("\n").pop().replace(/^omarkable-settings-root: (wifi: )?/, "")
        root.failureSsid = ssid
        root.failureText = code === 5 ? "Wrong password" : code === 4 ? "Password needed" : (msg || "Failed")
        failureTimer.restart()
        if (kind === "connect" && (code === 4 || code === 5)) root.openPassword(ssid)
      } else if (kind === "connect") {
        root.closePassword()
      }
      root.refresh(false)
      root.refreshBar()
      settle.restart()
    }
  }
  Timer { id: failureTimer; interval: 10000; onTriggered: { root.failureSsid = ""; root.failureText = "" } }
  Timer { id: settle; interval: 3000; onTriggered: { root.refresh(false); root.refreshBar() } }   // DHCP lands a moment later
  Timer { id: forgetTimer; interval: 4000; onTriggered: root.forgetAsk = "" }

  function act(kind, ssid, args, secret) {
    if (root.busy) return
    root.forgetAsk = ""
    root.failureSsid = ""
    root.failureText = ""
    root.actionKind = kind
    root.actionSsid = ssid || ""
    root.pendingSecret = secret || ""
    actionProc.command = root.helper.concat(args)
    actionProc.running = true
  }
  function setPower(on) { act("power", "", [on ? "on" : "off"]) }
  function connectTo(n) { act("connect", n.ssid, ["connect", n.ssid]) }
  function submitPassword() {
    if (root.passwordSsid === "" || root.passwordText.length < 8) return
    var ssid = root.passwordSsid, pw = root.passwordText
    root.passwordText = ""
    act("connect", ssid, ["connect", ssid], pw)
  }
  function forget(ssid) {
    if (root.forgetAsk !== ssid) {   // first tap asks, a second tap within 4 s forgets
      root.forgetAsk = ssid
      forgetTimer.restart()
      return
    }
    act("forget", ssid, ["forget", ssid])
  }
  function tapRow(n) {
    if (root.busy || !n) return
    if (n.active) { act("disconnect", n.ssid, ["disconnect"]); return }
    if (n.secured && !n.saved && n.security !== "8021x") { openPassword(n.ssid); return }
    connectTo(n)
  }

  // The password row; with the Type Folio off (rM_Keyboard exists only while it is attached) the
  // on-screen keyboard comes up for it and goes again when the row closes.
  function openPassword(ssid) {
    if (root.passwordSsid !== ssid) { root.passwordText = ""; root.revealed = false }
    root.passwordSsid = ssid
    if (!folioProc.running) folioProc.running = true
  }
  function closePassword() {
    root.passwordSsid = ""
    root.passwordText = ""
    root.revealed = false
    if (root.oskShown) { Quickshell.execDetached(["omarkable-osk", "hide"]); root.oskShown = false }
  }
  // Omarchy 3's Wi-Fi TUI on the same iwd (apps/nettui): the row under the buttons shows once impala is
  // installed and iwd runs (full mode), checked each time the panel opens.
  property bool tuiReady: false
  Process {
    id: tuiProc
    command: ["sh", "-c", "command -v impala >/dev/null && systemctl is-active -q iwd"]
    onExited: function(code) { root.tuiReady = code === 0 }
  }
  Process {
    id: folioProc
    command: ["sh", "-c", "grep -q rM_Keyboard /proc/bus/input/devices"]
    onExited: function(code) {
      if (code !== 0 && root.passwordSsid !== "" && !root.oskShown) {
        Quickshell.execDetached(["omarkable-osk", "show"])
        root.oskShown = true
      }
    }
  }

  // While the panel is open its status and list are read every 10 s (each read is a root helper
  // run); closed, only the bar's cheap glyph at the entry's interval.
  Timer { interval: root.opened ? 10000 : root.pollMs; running: true; repeat: true
          onTriggered: { root.refreshBar(); if (root.opened && !root.busy) root.refreshLight() } }
  Component.onCompleted: refreshBar()
  onOpenedChanged: {
    if (opened) {
      root.loaded = false
      root.forgetAsk = ""
      root.refresh(true)
      tuiProc.running = true
    } else {
      root.closePassword()
      root.refreshBar()
    }
  }
  onStChanged: if (root.opened) root.barGlyph = root.heroGlyph

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.barGlyph || root.offGlyph
    dimmed: root.barGlyph === "" || root.barGlyph === String.fromCodePoint(0xF092D)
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
      blocked: root.passwordSsid !== ""   // the password field owns the keys while it is open
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "r" || t === "R") root.scan()
        else if (t === "w" || t === "W") root.setPower(!root.wifiOn)
      }

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(12)

        // ---------- Hero: network icon · network + state · on/off ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight, powerSwitch.implicitHeight)

          Text {
            id: heroIcon
            textFormat: Text.PlainText
            text: root.heroGlyph
            color: root.bar.foreground
            opacity: root.wifiOn ? 1.0 : 0.5
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.display
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
          }

          ToggleSwitch {
            id: powerSwitch
            checked: root.wifiOn
            busy: root.actionKind === "power"
            trackHeight: Math.round(Style.font.body * 1.6)
            foreground: root.bar.foreground
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            onToggled: root.setPower(!root.wifiOn)
          }

          Column {
            id: heroLabels
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.heroTitleInset(heroIcon.width)
            anchors.right: powerSwitch.left
            anchors.rightMargin: Style.space(12)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Text {
              width: parent.width
              textFormat: Text.PlainText
              text: root.actionKind === "connect" ? root.actionSsid
                : root.connected ? root.st.ssid
                : root.wifiOn ? "Wi-Fi" : "Wi-Fi off"
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
            }
            Text {
              width: parent.width
              textFormat: Text.PlainText
              text: {
                if (root.actionKind === "connect") return "CONNECTING"
                if (root.actionKind === "power") return root.wifiOn ? "TURNING OFF" : "TURNING ON"
                if (!root.loaded && root.helperError === "") return "READING"
                if (root.helperError !== "") return "UNAVAILABLE"
                if (!root.wifiOn) return "OFF"
                if (root.connected) return "CONNECTED"
                if (root.st.state === "connecting") return "CONNECTING"
                return "NOT CONNECTED"
              }
              color: Qt.darker(root.bar.foreground, 1.4)
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 1.2
              elide: Text.ElideRight
            }
          }

          MouseArea {   // the whole row turns Wi-Fi on and off, a larger target than the switch
            anchors.fill: parent
            z: -1
            enabled: !root.busy
            onClicked: root.setPower(!root.wifiOn)
          }
        }

        Text {
          visible: root.helperError !== ""
          width: parent.width
          text: root.helperError
          textFormat: Text.PlainText
          wrapMode: Text.WordWrap
          color: root.bar.foreground
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.bodySmall
        }

        // ---------- The connection: signal, security, addresses ----------
        // Upstream's label/value grid, two columns so an address or "WPA Personal" is never cut.
        GridLayout {
          visible: root.connected
          width: parent.width
          columns: 2
          columnSpacing: Style.space(20)
          rowSpacing: Style.spacing.labelGap

          InfoLabel { text: "Signal" }
          InfoValue { text: root.st.rssi ? (root.st.strength + " %, " + root.st.rssi + " dBm") : "--" }
          InfoLabel { text: "Security" }
          InfoValue { text: root.securityLabel(root.st.security) }
          InfoLabel { text: "IP address" }
          InfoValue { text: root.st.ip || "--" }
          InfoLabel { text: "Gateway" }
          InfoValue { text: root.st.gateway || "--" }
        }

        // ---------- Networks in range ----------
        PanelSeparator { visible: root.wifiOn; foreground: root.bar.foreground }

        PanelSectionHeader {
          visible: root.wifiOn && (root.scanning || root.rows.length === 0)
          text: root.scanning ? "SCANNING" : "NO NETWORKS IN RANGE"
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
        }

        ListView {
          id: list
          visible: root.wifiOn && root.rows.length > 0
          width: parent.width
          height: Math.min(contentHeight, Style.space(300))
          spacing: Style.space(4)
          clip: true
          boundsBehavior: Flickable.StopAtBounds
          flickDeceleration: 100000          // e-ink: a drag scrolls, no kinetic glide afterwards
          interactive: contentHeight > height
          model: root.wifiOn ? root.rows : []

          delegate: Item {
            required property var modelData
            required property int index
            readonly property string sectionTitle: root.sectionTitle(index)
            width: ListView.view.width
            height: rowColumn.implicitHeight

            Column {
              id: rowColumn
              width: parent.width
              spacing: Style.space(4)
              topPadding: index > 0 && sectionTitle !== "" ? Style.space(8) : 0

              PanelSectionHeader {
                visible: sectionTitle !== ""
                text: sectionTitle
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                height: visible ? implicitHeight : 0
              }
              NetworkRow { width: parent.width; net: modelData }
            }
          }
        }

        // ---------- Saved networks out of range ----------
        PanelSectionHeader {
          visible: root.away.length > 0
          text: root.wifiOn ? "SAVED, NOT IN RANGE" : "SAVED NETWORKS"
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
        }
        Repeater {
          model: root.away
          NetworkRow {
            required property var modelData
            width: column.width
            net: ({ ssid: modelData.ssid, strength: 0, secured: modelData.security !== "open",
                    security: modelData.security, active: false, saved: true, away: true })
          }
        }

        PanelSeparator { foreground: root.bar.foreground }

        Row {
          id: actions
          width: parent.width
          spacing: Style.space(6)
          readonly property real cellWidth: (width - spacing) / 2

          Button {
            width: actions.cellWidth
            enabled: root.wifiOn && !root.scanning
            iconText: String.fromCodePoint(0xF0450)   // refresh
            iconSize: Style.font.title
            text: root.scanning ? "Scanning" : "Scan"
            fontSize: Style.font.body
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            horizontalPadding: Style.spacing.controlPaddingX
            verticalPadding: Style.spacing.controlPaddingY + Style.space(6)
            bordered: true
            onClicked: root.scan()
          }
          Button {
            width: actions.cellWidth
            iconText: String.fromCodePoint(0xF0493)   // cog
            iconSize: Style.font.title
            text: "Network settings"
            fontSize: Style.font.body
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            horizontalPadding: Style.spacing.controlPaddingX
            verticalPadding: Style.spacing.controlPaddingY + Style.space(6)
            bordered: true
            onClicked: {
              root.close()
              Quickshell.execDetached(["omarkable-grid", "wifi"])
            }
          }
        }

        Button {
          visible: root.tuiReady
          width: parent.width
          iconText: String.fromCodePoint(0xF018D)   // console
          text: "Open in terminal (impala)"
          fontSize: Style.font.bodySmall
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          horizontalPadding: Style.spacing.controlPaddingX
          verticalPadding: Style.spacing.controlPaddingY
          onClicked: {
            root.close()
            Quickshell.execDetached(["omarkable-nettui", "wifi"])
          }
        }
      }
    }
  }

  // One network: its signal, name and state; the lock for a password network; Forget for a saved
  // one that is not in use (upstream's rule); the password row under it while it is open.
  component NetworkRow: Item {
    id: row
    property var net: ({})
    readonly property bool isActive: !!net.active
    readonly property bool isBusy: root.busy && root.actionSsid === net.ssid
    readonly property bool isFailed: root.failureSsid !== "" && root.failureSsid === net.ssid
    readonly property bool isPasswordOpen: root.passwordSsid !== "" && root.passwordSsid === net.ssid
    readonly property bool canForget: !!net.saved && !net.active
    readonly property bool asking: root.forgetAsk === net.ssid
    readonly property string statusText: {
      if (isBusy && root.actionKind === "connect") return "Connecting"
      if (isBusy && root.actionKind === "disconnect") return "Disconnecting"
      if (isBusy && root.actionKind === "forget") return "Forgetting"
      if (isFailed) return root.failureText
      if (isActive) return "Connected"
      if (net.away) return "Saved"
      if (net.security === "8021x" && !net.saved) return "Enterprise: set up in Network settings"
      return ""
    }
    implicitHeight: body.implicitHeight + (isPasswordOpen ? pw.implicitHeight + Style.space(6) : 0)

    Item {
      id: body
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      implicitHeight: Math.max(icon.implicitHeight, info.implicitHeight, right.implicitHeight) + Style.spacing.rowPaddingX

      MouseArea {
        anchors.fill: parent
        enabled: !root.busy && !row.net.away && !row.isPasswordOpen
        onClicked: root.tapRow(row.net)
      }

      Text {
        id: icon
        textFormat: Text.PlainText
        text: row.net.away ? String.fromCodePoint(0xF092F) : root.wifiIcon(row.net.strength)
        color: root.bar.foreground
        opacity: row.net.away ? 0.45 : 1.0
        font.family: root.bar.fontFamily
        font.pixelSize: Style.font.title
        anchors.left: parent.left
        anchors.leftMargin: Style.space(10)
        anchors.verticalCenter: parent.verticalCenter
      }

      Row {
        id: right
        anchors.right: parent.right
        anchors.rightMargin: Style.space(6)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(4)

        Text {
          visible: !!row.net.secured && !row.canForget
          textFormat: Text.PlainText
          text: String.fromCodePoint(0xF033E)   // lock
          color: Qt.darker(root.bar.foreground, 1.4)
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.subtitle
          anchors.verticalCenter: parent.verticalCenter
        }
        Button {
          visible: row.canForget
          enabled: !root.busy
          iconText: row.asking ? "" : String.fromCodePoint(0xF0159)   // close-circle
          iconSize: Style.font.subtitle
          text: row.asking ? "Forget?" : ""
          fontSize: Style.font.bodySmall
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          horizontalPadding: Style.space(8)
          verticalPadding: Style.space(6)
          bordered: row.asking
          selected: row.asking
          onClicked: root.forget(row.net.ssid)
        }
      }

      Column {
        id: info
        anchors.left: icon.right
        anchors.leftMargin: Style.space(10)
        anchors.right: right.left
        anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(1)

        Text {
          width: parent.width
          textFormat: Text.PlainText
          text: row.net.ssid || "Hidden network"
          color: root.bar.foreground
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.body
          font.bold: row.isActive
          elide: Text.ElideRight
        }
        Text {
          width: parent.width
          visible: row.statusText !== ""
          textFormat: Text.PlainText
          text: row.statusText
          color: root.bar.foreground
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.caption
          font.bold: row.isFailed
          elide: Text.ElideRight
        }
      }
    }

    // ---------- the password row ----------
    Item {
      id: pw
      visible: row.isPasswordOpen
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: body.bottom
      anchors.topMargin: Style.space(6)
      anchors.leftMargin: Style.space(10)
      implicitHeight: Math.max(field.implicitHeight, pwActions.implicitHeight)

      TextField {
        id: field
        anchors.left: parent.left
        anchors.right: pwActions.left
        anchors.rightMargin: Style.space(6)
        anchors.verticalCenter: parent.verticalCenter
        password: true
        revealed: root.revealed
        placeholderText: "Password"
        foreground: root.bar.foreground
        horizontalPadding: Style.spacing.controlGap
        verticalPadding: Style.spacing.controlPaddingY + Style.space(4)
        enabled: !root.busy
        text: row.isPasswordOpen ? root.passwordText : ""
        onTextChanged: if (row.isPasswordOpen && text !== root.passwordText) root.passwordText = text
        onAccepted: root.submitPassword()
        Keys.onEscapePressed: root.closePassword()
        onVisibleChanged: if (visible) Qt.callLater(forceActiveFocus)
      }

      Row {
        id: pwActions
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(2)

        PanelActionButton {
          iconText: String.fromCodePoint(root.revealed ? 0xF0209 : 0xF0208)   // eye-off, eye
          tooltipText: root.revealed ? "Hide password" : "Show password"
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          onClicked: root.revealed = !root.revealed
        }
        PanelActionButton {
          iconText: String.fromCodePoint(0xF030C)   // keyboard
          tooltipText: "On-screen keyboard"
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          onClicked: Quickshell.execDetached(["omarkable-osk", "toggle"])
        }
        PanelActionButton {
          enabled: root.passwordText.length >= 8 && !root.busy
          iconText: String.fromCodePoint(0xF012C)   // check
          tooltipText: "Connect"
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          onClicked: root.submitPassword()
        }
        PanelActionButton {
          iconText: "\u2715"
          fontSize: Style.font.bodySmall
          tooltipText: "Cancel"
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          onClicked: root.closePassword()
        }
      }
    }
  }

  component InfoLabel: Text {
    textFormat: Text.PlainText
    color: root.bar.foreground
    font.family: root.bar.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  component InfoValue: Text {
    Layout.fillWidth: true
    horizontalAlignment: Text.AlignRight
    textFormat: Text.PlainText
    color: root.bar.foreground
    font.family: root.bar.fontFamily
    font.pixelSize: Style.font.bodySmall
    elide: Text.ElideRight
  }
}
