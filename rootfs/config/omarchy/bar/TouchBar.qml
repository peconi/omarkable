// omarkable: makes Omarchy Shell's bar safe for a finger and a pen. A custom bar module (shell.json:
// "type": "qml", "source": this file) that draws nothing.
//
// Upstream's bar (shell/plugins/bar/Bar.qml) lays a MouseArea over every widget (modulePointer) and
// one over its empty middle (CenterGestureArea) for editing with a mouse: a press that moves more
// than Style.space(4) (4 logical px at the tablet's font base, under 1 mm) drags the widget, a drag
// away from the bar removes it, and either is written to ~/.config/omarchy/shell.json. A finger
// always moves that much, so on the tablet a tap on the menu button started a drag instead of a click
// (the panel only flashed the drag's ghost), and the top-edge swipe that opens the menu, started on
// the bar, removed the widget under the finger for good (left, center and centerEnd emptied on
// 2026-12-25). Upstream has no setting to turn editing off, so this module switches those two areas
// off (enabled = false): a press then reaches the widget's own MouseArea, which clicks on release
// whatever the finger did in between, and nothing can move or remove a widget, with a mouse either.
// The areas are found by their properties (dragThreshold and suppressClick, both upstream's names);
// device/tests/test-display.py checks that upstream's Bar.qml at the pin still has them. Slots are
// made again when the layout changes, so the walk repeats every few seconds (it touches no pixels).
//
// The same walk gives the bar's clock a fixed size: upstream's clock label is a WidgetButton whose
// fontSize follows [font] base-size (Style.font.body), and Menu text keeps the base small for the
// menus (13 at Medium: 2.2 mm capitals at Interface size Large, half the workspace numbers). The
// clock's button gets the workspace numbers' 24 logical px instead (3.9 mm at Large), whatever Menu
// text says; "clockFontSize" in this module's shell.json entry changes it. Upstream's battery widget
// (omarchy.power) shows its percentage the same way, at the size of the other status items' numbers
// (20 logical px, as the omarkable plugins and the command items set it; "statusFontSize" changes it).
//
// Upstream's battery panel (omarchy.power) marks the current power profile with its Button's
// `active`, which upstream draws only as a fill; the e-ink themes draw no fills (selected-fill-alpha
// 0) and mark a choice with `selected` (a 3 px border and bold text), so the panel's power-profile
// row showed no current profile on the tablet. The walk binds `selected` to `active` on that
// panel's buttons (the profile row is the panel's only use of `active`), so the mark follows the
// profile wherever it changes: the panel itself, Settings, a power profile set by a tool. The
// panel's content exists once it has opened, so while a panel is open its buttons are looked for
// twice a second as well.
//
// The same panel's header and its two right-hand rows follow bar/PowerFull.js (beside this file):
// the Paper Pro's charger stops at about 98 % and UPower then says fully-charged (or pending-charge,
// or charging at 0.1 W) under 99 %, which upstream takes for a charge limit holding the battery, so
// the panel read THRESHOLD, "Charge limit -" and "Battery state Holding" on a tablet with no charge
// limit. With omarchy-battery-status saying fully-charged (apps/barpanels: 98 % or more, a charger
// online) and no charge limit, those read upstream's own full state (FULLY CHARGED, "Time to full -",
// "Charging -"); otherwise upstream's expressions, as PowerFull.js repeats them. The header is the
// Text showing the panel's heroStatusText, the rows the InfoPairs (label, value, valueColor) whose
// label is one of upstream's labels for them; each is bound once, when the walk first meets it.
//
// The clock's room. The weather sits left of the clock (shell.json's centerBegin, the operator's
// call of 2026-12-26: the right section has the many status icons, the left has room), and the clock
// stays centered. Upstream centers the clock group (centerBegin, center and centerEnd) on the bar
// whatever the sections beside it hold, and the tablet's right section (the
// status items with their numbers) is wide enough to reach into it: on the panel the LocalSend glyph
// sat between the clock and the weather glyph, touching both (2026-12-25, landscape at Medium). The
// walk now keeps the group out of the right section: while upstream's centered place would overlap
// it, the group moves left (a Translate on upstream's CenterSections, so input and the panels'
// anchors move with it) until it ends where the right section begins, never over the left section;
// where even that does not fit (Large in landscape with the tablet's status items, or wider status
// items) the weather glyph steps out of the bar until there is room again and the clock alone ends
// there; where the clock alone does not fit either (the tablet in portrait: its workspaces and its
// status items already meet at Medium) the clock steps out too, rather than drawing over its
// neighbors, and both come back once the bar has room. Where the left section reaches past the
// middle (the simulator in portrait at Large) the group is centered between the sections. The
// weather's slot is the icon
// slot of the other bar icons (upstream gives it the narrower status slot), so the clock, the
// weather and the right section's first glyph have the same spacing as the bar's other icons.
//
// Where the sections themselves meet (the tablet in portrait at Medium: the workspace numbers ran
// into the status items, the dimmed 5 touching LocalSend's arrow), or where the clock would have to
// step out between them, the workspaces module (bar/SwayWorkspaces.qml, found by its `compact`
// property) is told to leave its empty numbers out; they come back once the full row fits beside
// the clock and the status items again (its full width is the one from while it was shown in
// full). The freed room keeps the clock in the bar (the tablet in portrait at Medium, 2026-12-26).
//
// The pen in the battery panel. The bar had a battery item and a pen item side by side, and with
// LocalSend, refresh, color, Bluetooth, Wi-Fi and the front light beside them the right section ran
// out of room. Where upstream's battery panel runs (full mode), the pen is a section of that panel,
// under its power profile row: the Marker's charge and where it is (live, charging in its holder, or
// the last value seen), from plugins/omarkable.pen (PenWatch.qml reads it, PenSection.qml draws it),
// and the bar keeps one battery item. Upstream's Panel.qml is not changed: the section is made in the
// panel's content Column (the one holding the power profile row) the moment upstream's loader builds
// the content, so it is there in the first frame of the first open. The watch is made only once the
// walk meets upstream's battery widget; light mode, which has no such panel, keeps the pen's own bar
// item (shell-fallbacks.json). "penInterval" in this module's shell.json entry is the pen's poll in
// seconds while the panel is closed (every 10 s while it is open).
import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import "PowerFull.js" as PowerFull

Item {
  id: root
  property var bar
  property string moduleName
  property var settings

  implicitWidth: 0
  implicitHeight: 0

  property int disabled: 0
  property var powerPanels: []          // upstream's battery Panel items, found by the walk
  property var inkPanels: []            // upstream's panels whose gray labels get full ink (battery, network)
  property var markedButtons: []        // their buttons whose `selected` follows `active`
  property var heldItems: []            // the battery panel's header and rows bound to PowerFull.js
  property var sections: null           // upstream's active CenterSections (the centered clock group)
  property var leftList: null           // upstream's ModuleLists of the left and right sections
  property var rightList: null
  property var shift: null              // the Translate this module puts on the sections
  property real weatherWidth: 0         // the centerEnd list's width while it was shown
  property bool weatherOut: false
  property real clockWidth: 0           // the center box's width while it was shown
  property bool clockOut: false
  property var workspaces: null         // the SwayWorkspaces module (its compact switch)
  property real workspacesFull: 0       // its width with every number shown
  property var penWatch: null           // plugins/omarkable.pen/PenWatch.qml, made with the first battery widget
  property var penPanels: []            // battery panels' KeyboardPanels whose content gets the pen section
  property var penSection: null         // the PenSection.qml component
  property bool penBroken: false        // the pen's files failed to load: do not try again every walk
  // The bar's battery item (PowerFull.barGlyph, barLabel): the fuel gauge's charge and state through
  // UPower (BatteryWatch.qml, made with the first battery widget), the percent as the user chose it
  // in the panel's "Show % in status bar" (BarPercentRow.qml, kept last in the panel).
  property var batteryWatch: null
  property var pctRow: null             // the BarPercentRow.qml component
  property bool pctBroken: false
  property var st: ({})                 // omarkable-display's state file
  property var pendingPct: undefined    // the choice just tapped, until the state file says the same
  readonly property bool showBatteryPct: pendingPct !== undefined ? pendingPct
    : PowerFull.showPercent(st, "bar_battery_pct", true)
  readonly property int clockPx: settings && settings.clockFontSize ? settings.clockFontSize : 24
  readonly property int statusPx: settings && settings.statusFontSize ? settings.statusFontSize : 20
  readonly property int penPollMs: Math.max(10, Number(settings && settings.penInterval ? settings.penInterval : 300)) * 1000
  readonly property string penDir: Qt.resolvedUrl("../plugins/omarkable.pen/")

  function penComponent(file) {
    var c = Qt.createComponent(root.penDir + file)
    if (c.status !== Component.Ready) {
      console.warn("omarkable TouchBar: " + file + ": " + c.errorString())
      root.penBroken = true
      return null
    }
    return c
  }

  // The battery panel's content Column: upstream's `column`, the positioner holding the power profile row.
  function contentColumn(content) {
    var kids = (content && content.children) || []
    for (var i = 0; i < kids.length; i++) {
      var k = kids[i]
      if (k && ("spacing" in k) && ("populate" in k) && ("move" in k) && (k.children || []).length >= 3) return k
    }
    return null
  }

  function addPen(panelItem, content) {
    var col = contentColumn(content)
    if (!col || !root.penWatch) return
    var kids = col.children || []
    for (var i = 0; i < kids.length; i++) if (kids[i] && kids[i].omkPenSection) return
    if (!root.penSection) root.penSection = penComponent("PenSection.qml")
    if (!root.penSection) return
    root.penSection.createObject(col, { bar: panelItem.bar, watch: root.penWatch })
  }

  function penPanel(panelItem) {
    if (root.penBroken || !panelItem || !("batteryInfo" in panelItem)) return
    if (!root.penWatch) {
      var w = penComponent("PenWatch.qml")
      if (!w) return
      root.penWatch = w.createObject(root, { pollMs: Qt.binding(function() { return root.penPollMs }) })
    }
    var data = panelItem.data || []
    for (var i = 0; i < data.length; i++) {
      var d = data[i]
      if (!d || !("loadedContent" in d)) continue
      if (root.penPanels.indexOf(d) < 0) {
        root.penPanels = root.penPanels.concat([d])
        var kp = d
        kp.loadedContentChanged.connect(function() {
          if (kp.loadedContent) { root.addPen(panelItem, kp.loadedContent); root.addPct(panelItem, kp.loadedContent) }
        })
        root.penWatch.fast = Qt.binding(function() { return !!panelItem.opened })
      }
      if (d.loadedContent) addPen(panelItem, d.loadedContent)
    }
  }

  function watchBattery() {
    if (root.batteryWatch || root.pctBroken) return root.batteryWatch
    var c = Qt.createComponent(Qt.resolvedUrl("BatteryWatch.qml"))
    if (c.status !== Component.Ready) {
      console.warn("omarkable TouchBar: BatteryWatch.qml: " + c.errorString())
      root.pctBroken = true
      return null
    }
    root.batteryWatch = c.createObject(root)
    return root.batteryWatch
  }

  function setBatteryPct(on) {
    root.pendingPct = on
    Quickshell.execDetached(["omarkable-display", "bar-battery-pct", on ? "on" : "off"])
    pctTimeout.restart()
  }

  // "Show % in status bar" at the bottom of the battery panel's content Column, below the pen
  // section: made once, and made again at the end when something was added after it.
  function addPct(panelItem, content) {
    var col = contentColumn(content)
    if (!col || root.pctBroken) return
    var kids = col.children || []
    var last = kids.length ? kids[kids.length - 1] : null
    for (var i = 0; i < kids.length; i++) {
      if (kids[i] && kids[i].omkPctRow) {
        if (kids[i] === last) return
        kids[i].destroy()
      }
    }
    if (!root.pctRow) {
      var c = Qt.createComponent(Qt.resolvedUrl("BarPercentRow.qml"))
      if (c.status !== Component.Ready) {
        console.warn("omarkable TouchBar: BarPercentRow.qml: " + c.errorString())
        root.pctBroken = true
        return
      }
      root.pctRow = c
    }
    var row = root.pctRow.createObject(col, { bar: panelItem.bar })
    if (!row) return
    row.checked = Qt.binding(function() { return root.showBatteryPct })
    row.toggled.connect(function() { root.setBatteryPct(!root.showBatteryPct) })
  }

  function pctPanel(panelItem) {
    if (root.pctBroken || !panelItem || !("batteryInfo" in panelItem)) return
    var data = panelItem.data || []
    for (var i = 0; i < data.length; i++) {
      var d = data[i]
      if (d && ("loadedContent" in d) && d.loadedContent) addPct(panelItem, d.loadedContent)
    }
  }

  FileView {
    id: stateFile
    path: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/omarkable-display.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      try { root.st = JSON.parse(text()) } catch (e) { }
      if (root.pendingPct !== undefined && PowerFull.showPercent(root.st, "bar_battery_pct", true) === root.pendingPct)
        root.pendingPct = undefined
    }
  }
  Timer { id: pctTimeout; interval: 5000; onTriggered: root.pendingPct = undefined }

  function isEditArea(o) {
    return o && ("dragThreshold" in o) && ("suppressClick" in o) && ("enabled" in o)
  }

  // Upstream's WidgetButton, found by its properties like the edit areas above.
  function isLabelButton(o) {
    return o && ("labelWidth" in o) && ("fontSize" in o) && ("pressFeedbackButtons" in o)
  }

  function sizeLabel(item, px) {
    if (!item) return
    if (isLabelButton(item)) {
      if (item.fontSize !== px) item.fontSize = px
      return
    }
    var kids = item.children || []
    for (var i = 0; i < kids.length; i++) sizeLabel(kids[i], px)
  }

  // Upstream's Button, found by its properties.
  function isChoiceButton(o) {
    return o && ("active" in o) && ("selected" in o) && ("bordered" in o) && ("iconText" in o)
  }

  function markChoices(item, depth) {
    if (!item || depth > 60) return
    if (isChoiceButton(item) && root.markedButtons.indexOf(item) < 0) {
      var b = item
      b.selected = Qt.binding(function() { return b.active })
      root.markedButtons = root.markedButtons.concat([b])
    }
    var kids = item.children || []
    for (var i = 0; i < kids.length; i++) markChoices(kids[i], depth + 1)
  }

  // The panel's card is its KeyboardPanel, a window of its own in the Panel's data list; its
  // content is the KeyboardPanel's loadedContent.
  function markPanel(panelItem) {
    var data = (panelItem && panelItem.data) || []
    for (var i = 0; i < data.length; i++) {
      var d = data[i]
      if (d && ("loadedContent" in d) && d.loadedContent) markChoices(d.loadedContent, 0)
    }
  }

  // Upstream's InfoPair (a Row with a label and a value) and the battery panel's header Text.
  function isInfoPair(o) {
    return !!o && ("label" in o) && ("value" in o) && ("valueColor" in o)
  }

  function holdTexts(p, item, depth) {
    if (!item || depth > 60) return
    if (root.heldItems.indexOf(item) < 0) {
      var o = item
      var t = function(k) { return I18n.t(k) }
      var FLOW = [t("power.chargeLimit"), t("power.timeLeft"), t("power.timeToFull")]
      var RATE = [t("power.batteryState"), t("power.discharging"), t("power.charging")]
      var bound = true
      if (isInfoPair(o) && FLOW.indexOf(o.label) >= 0) {
        o.label = Qt.binding(function() { return PowerFull.flowLabel(p, t) })
        o.value = Qt.binding(function() { return PowerFull.flowValue(p) })
      } else if (isInfoPair(o) && RATE.indexOf(o.label) >= 0) {
        o.label = Qt.binding(function() { return PowerFull.rateLabel(p, t) })
        o.value = Qt.binding(function() { return PowerFull.rateValue(p, t) })
      } else if (!isInfoPair(o) && ("textFormat" in o) && ("elide" in o) && o.text !== ""
                 && o.text === String(p.heroStatusText || "").toUpperCase()) {
        o.text = Qt.binding(function() { return PowerFull.heroText(p, t) })
      } else if (!isInfoPair(o) && ("textFormat" in o) && o.text !== "" && typeof p.batteryIcon === "function"
                 && o.text === p.batteryIcon()) {
        // the header's battery glyph: the on-battery one when PowerFull.js corrects UPower
        o.text = Qt.binding(function() { return PowerFull.batteryIcon(p, p.batteryIcon()) })
      } else {
        bound = false
      }
      if (bound) root.heldItems = root.heldItems.concat([o])
    }
    var kids = item.children || []
    for (var i = 0; i < kids.length; i++) holdTexts(p, kids[i], depth + 1)
  }

  function holdPanel(panelItem) {
    if (!panelItem || !("batteryInfo" in panelItem) || !("heroStatusText" in panelItem)) return
    // the bar's own battery glyph and percent (upstream's BarIconButton): the battery's own state and
    // charge (BatteryWatch.qml), the percent as chosen in the panel and always under 5 %
    var kids = panelItem.children || []
    for (var k = 0; k < kids.length; k++) {
      var b = kids[k]
      if (b && ("labelText" in b) && ("text" in b) && root.heldItems.indexOf(b) < 0
          && typeof panelItem.batteryIcon === "function" && b.text === panelItem.batteryIcon()) {
        var w = root.watchBattery()
        if (w) {
          var bb = b
          bb.text = Qt.binding(function() { return PowerFull.barGlyph(w.fraction, w.state) })
          bb.labelText = Qt.binding(function() {
            return bb.vertical ? "" : PowerFull.barLabel(w.fraction, root.showBatteryPct, Commons.I18n.formatNumber)
          })
        } else {
          b.text = Qt.binding(function() { return PowerFull.batteryIcon(panelItem, panelItem.batteryIcon()) })
        }
        root.heldItems = root.heldItems.concat([b])
      }
    }
    var data = panelItem.data || []
    for (var i = 0; i < data.length; i++) {
      var d = data[i]
      if (d && ("loadedContent" in d) && d.loadedContent) holdTexts(panelItem, d.loadedContent, 0)
    }
  }

  // Upstream's InfoLabel (the battery panel's "Battery size", "Charge limit", "Screen on"; the network
  // panel's "Ping", "IP address"): a Text at a fixed opacity of 0.6, which the e-ink panel draws as a
  // dither of dots. Found by a Text's properties and that value; such labels get full ink like the
  // values beside them. Glyphs dimmed for an off state use other values and stay as they are.
  function isDimLabel(o) {
    return !!o && ("textFormat" in o) && ("elide" in o) && ("wrapMode" in o) && (typeof o.opacity === "number")
      && Math.abs(o.opacity - 0.6) < 0.001
  }

  function inkLabels(item, depth) {
    if (!item || depth > 60) return
    if (isDimLabel(item)) item.opacity = 1
    var kids = item.children || []
    for (var i = 0; i < kids.length; i++) inkLabels(kids[i], depth + 1)
  }

  function inkPanel(panelItem) {
    var data = (panelItem && panelItem.data) || []
    for (var i = 0; i < data.length; i++) {
      var d = data[i]
      if (d && ("loadedContent" in d) && d.loadedContent) inkLabels(d.loadedContent, 0)
    }
  }

  // Upstream's ModuleList (its region) and CenterSections, found by their properties.
  function regionOf(o) {
    return (o && ("region" in o) && ("keys" in o) && ("listRows" in o)) ? String(o.region) : ""
  }
  function isSections(o) {
    return o && ("besideRight" in o) && ("active" in o) && ("pool" in o) && !("region" in o)
  }

  function isWorkspaces(o) {
    return o && ("compact" in o) && ("hideEmpty" in o) && ("count" in o)
  }

  function slotTo(item, px) {
    if (!item) return
    if (("slotSize" in item) && ("labelText" in item)) {
      if (item.slotSize !== px) item.slotSize = px
      return
    }
    var kids = item.children || []
    for (var i = 0; i < kids.length; i++) slotTo(kids[i], px)
  }

  function weatherSlot(lists) {
    for (var i = 0; i < lists.length; i++) {
      var kids = (lists[i] && lists[i].children) || []
      for (var j = 0; j < kids.length; j++) {
        var k = kids[j]
        if (k && ("widgetKey" in k) && k.moduleName === "omarchy.weather") return k
      }
    }
    return null
  }

  function fit() {
    var s = root.sections
    if (!s || !s.parent || s.width <= 0) return
    var kids = s.children || []
    var begin = null, end = null, box = null
    for (var i = 0; i < kids.length; i++) {
      var k = kids[i], r = regionOf(k)
      if (r === "centerBegin") begin = k
      else if (r === "centerEnd") end = k
      else if (k && ("crossSize" in k) && ("extent" in k)) box = k
    }
    if (!box) return
    // A hidden list makes no slots, so its width is 0 while it is out: the widths from while it was shown.
    if (box.visible && box.width > 0) root.clockWidth = box.width
    if (root.clockWidth <= 0) return
    var base = s.parent
    var rl = root.rightList, ll = root.leftList
    var rightX = rl && rl.visible && rl.width > 0 ? rl.mapToItem(base, 0, 0).x : base.width
    var leftEnd = ll && ll.visible && ll.width > 0 ? ll.mapToItem(base, ll.width, 0).x : 0
    // The weather's slot (upstream's ModuleSlot of omarchy.weather): left of the clock in centerBegin
    // (omarkable's layout since 2026-12-26) or right of it in centerEnd (upstream's place). Without a
    // slot of its own (a list that holds only the weather) the centerEnd list stands for it.
    var wslot = weatherSlot([begin, end])
    var wInBegin = !!wslot && wslot.parent === begin
    var wItem = wslot || end
    if (wItem && wItem.visible && wItem.width > 0) root.weatherWidth = wItem.width
    var beginAll = begin && begin.visible ? begin.width : 0
    var base = beginAll - (wInBegin && wslot.visible ? wslot.width : 0)   // centerBegin without the weather
    // The sections meet, or the clock has no room between them: the workspaces' empty numbers step
    // out (they matter less than the clock), and back once the full row fits beside the clock.
    var ws = root.workspaces
    var need = root.clockWidth + base
    if (ws && ll && ll.visible && rl && rl.visible && rl.width > 0) {
      if (!ws.compact) {
        if (ws.implicitWidth > 0) root.workspacesFull = ws.implicitWidth
        if (leftEnd + need > rightX) { ws.compact = true; Qt.callLater(root.fit); return }
      } else if (leftEnd + Math.max(0, root.workspacesFull - ws.implicitWidth) + need <= rightX) {
        ws.compact = false; Qt.callLater(root.fit); return
      }
    } else if (ws && ws.compact) {
      ws.compact = false
    }
    var room = rightX - leftEnd
    var clockOut = root.clockWidth + base > room
    var out = !!wItem && (clockOut || root.clockWidth + base + root.weatherWidth > room)
    if (wItem && out !== root.weatherOut) {
      root.weatherOut = out
      if (wslot) wslot.visible = !out      // a slot in upstream's GridLayout: hidden, it takes no room
      else if (out) end.visible = false
      else { var e = end; e.visible = Qt.binding(function() { return e.listRows.length > 0 }) }
    }
    if (clockOut !== root.clockOut) {
      root.clockOut = clockOut
      box.visible = !clockOut              // upstream's CenterBox has no binding of its own on it
    }
    var wW = out ? 0 : root.weatherWidth
    var beginW = base + (wInBegin ? wW : 0)
    var w = root.clockWidth + beginW + (wInBegin ? 0 : wW)
    // Where upstream puts the group: the box centered on the sections, which fill the bar.
    var left0 = Math.round((s.width - root.clockWidth) / 2) - beginW
    var dx = 0
    if (!clockOut) {
      if (left0 + w > rightX) dx = rightX - (left0 + w)
      if (left0 + dx < leftEnd) dx = Math.round((leftEnd + rightX - w) / 2) - left0
    }
    dx = Math.round(dx)
    if (!root.shift) {
      if (dx === 0) return
      root.shift = Qt.createQmlObject("import QtQuick; Translate {}", s)
      s.transform = [root.shift]
    }
    if (root.shift.x !== dx) root.shift.x = dx
  }

  // Again at once when the bar turns or a section beside the group grows or shrinks (LocalSend's
  // item coming and going, a number getting a digit), not only at the next walk.
  Connections {
    target: root.sections
    function onWidthChanged() { Qt.callLater(root.fit) }
  }
  Connections {
    target: root.rightList
    function onWidthChanged() { Qt.callLater(root.fit) }
    function onVisibleChanged() { Qt.callLater(root.fit) }
  }
  Connections {
    target: root.leftList
    function onWidthChanged() { Qt.callLater(root.fit) }
  }

  function walk(item) {
    if (!item) return
    if (isEditArea(item) && item.enabled) {
      item.enabled = false
      root.disabled++
    }
    var region = regionOf(item)
    if (region === "left") root.leftList = item
    else if (region === "right") root.rightList = item
    if (isSections(item) && item.active && !item.besideRight && root.sections !== item) root.sections = item
    if (isWorkspaces(item) && root.workspaces !== item) root.workspaces = item
    if (item.moduleName === "omarchy.weather") slotTo(item, Style.bar.iconSlot)
    if (item.moduleName === "omarchy.clock") sizeLabel(item, root.clockPx)
    if (item.moduleName === "omarchy.power") {
      sizeLabel(item, root.statusPx)
      if (root.powerPanels.indexOf(item) < 0) root.powerPanels = root.powerPanels.concat([item])
      markPanel(item)
      holdPanel(item)
      penPanel(item)
      pctPanel(item)
    }
    var INK_PANELS = ["omarchy.power", "omarchy.network"]
    if (INK_PANELS.indexOf(item.moduleName) >= 0) {
      if (root.inkPanels.indexOf(item) < 0) root.inkPanels = root.inkPanels.concat([item])
      inkPanel(item)
    }
    var kids = item.children || []
    for (var i = 0; i < kids.length; i++) walk(kids[i])
  }

  function scan() {
    var top = root
    while (top.parent) top = top.parent
    walk(top)
    fit()
  }

  Component.onCompleted: Qt.callLater(scan)

  Timer {
    interval: 3000
    running: true
    repeat: true
    onTriggered: root.scan()
  }

  Timer {
    interval: 500
    running: !!(root.bar && root.bar.activePopout) && (root.powerPanels.length > 0 || root.inkPanels.length > 0)
    repeat: true
    triggeredOnStart: true
    onTriggered: {
      for (var i = 0; i < root.powerPanels.length; i++) {
        root.markPanel(root.powerPanels[i])
        root.holdPanel(root.powerPanels[i])
        root.pctPanel(root.powerPanels[i])
      }
      for (i = 0; i < root.inkPanels.length; i++) root.inkPanel(root.inkPanels[i])
    }
  }
}
