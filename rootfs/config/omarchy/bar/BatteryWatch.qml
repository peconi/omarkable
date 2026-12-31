// omarkable: the battery's charge and state for the bar's battery glyph (TouchBar.qml binds upstream's
// battery button to PowerFull.barGlyph and barLabel with `fraction` and `state`). Read from the fuel
// gauge itself (the Paper Pro's max1726x_battery in sysfs) on each change UPower reports and on the bar
// clock's minute; UPower's DisplayDevice is the fallback (BatteryGauge.js says why: the bar stayed at
// 79 % for hours while the battery went down to 50 %). A file of its own so the UPower module is loaded
// only where upstream's battery widget runs (full mode); light mode has no UPower on its bus.
// `state` is the battery's own state, never UPower's on-battery (PowerFull.js says why).
import QtQuick
import Quickshell.Io
import Quickshell.Services.UPower
import "BatteryGauge.js" as Gauge

QtObject {
  id: root

  property string supply: Gauge.SUPPLY
  readonly property var device: UPower.displayDevice
  readonly property bool upPresent: !!(device && device.isPresent)
  readonly property real upFraction: upPresent ? Math.max(0, Math.min(1, device.percentage)) : 0
  readonly property string upState: {
    if (!upPresent) return "unknown"
    var s = device.state
    if (s === UPowerDeviceState.Charging) return "charging"
    if (s === UPowerDeviceState.FullyCharged) return "fully-charged"
    if (s === UPowerDeviceState.PendingCharge) return "pending-charge"
    if (s === UPowerDeviceState.Discharging) return "discharging"
    if (s === UPowerDeviceState.PendingDischarge) return "pending-discharge"
    if (s === UPowerDeviceState.Empty) return "empty"
    return "unknown"
  }

  // The gauge's last reading ({gauge, fraction, state}, BatteryGauge.reading); read() refreshes it.
  property var gauge: ({ gauge: false, fraction: 0, state: "" })
  readonly property bool present: upPresent || gauge.gauge
  readonly property real fraction: gauge.gauge ? gauge.fraction : upFraction
  readonly property string state: gauge.gauge && gauge.state ? gauge.state : upState

  // A refresh reloads both files; the reading is taken when a load has finished (onLoaded), as the front
  // light panel does: text() right after reload() still held the previous load on the tablet, one refresh
  // behind. A file that fails to load counts as unreadable (UPower's figure).
  function read() {
    root.capFile.reload()
    root.statusFile.reload()
    root.tick.arm()
  }
  function take() {
    root.gauge = Gauge.reading(String(root.capFile.text() || ""), String(root.statusFile.text() || ""),
                               root.upFraction, root.upState)
  }

  property FileView capFile: FileView {
    path: root.supply + "/capacity"; printErrors: false; onLoaded: root.take(); onLoadFailed: root.take()
  }
  property FileView statusFile: FileView {
    path: root.supply + "/status"; printErrors: false; onLoaded: root.take(); onLoadFailed: root.take()
  }
  // Event-driven for the state only: a charger plugged in or out reads the gauge at once (the bolt). A new
  // percentage waits for the minute tick below: UPower's figure has decimals and changes at each of its
  // polls (every 30 s), so reading on it drew the bar's percent off the clock's minute, and on the panel
  // every bar change is a burst of display frames of its own (waveform plus the engine's tail, about
  // 300 LCDIF frames): on the charger that was a second burst every minute or so (nightbugs, 2026-12-30).
  property Connections upower: Connections {
    target: root.device
    ignoreUnknownSignals: true
    function onStateChanged() { root.read() }
  }
  // On the minute, at the bar clock's own tick: one wakeup for both (BatteryGauge.msToNextTick).
  property Timer tick: Timer {
    repeat: false
    function arm() {
      interval = Gauge.msToNextTick(Date.now(), Gauge.STEP_MS)
      restart()
    }
    onTriggered: root.read()
  }
  Component.onCompleted: read()
}
