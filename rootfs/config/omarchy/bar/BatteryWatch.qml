// omarkable: the battery's charge and state as UPower reads them from the fuel gauge (the Paper Pro's
// max1726x), for the bar's battery glyph (TouchBar.qml binds upstream's battery button to
// PowerFull.barGlyph and barLabel with these). A file of its own so the UPower module is loaded only
// where upstream's battery widget runs (full mode); light mode has no UPower on its bus.
// `state` is the battery's own state, never UPower's on-battery (PowerFull.js says why).
import QtQuick
import Quickshell.Services.UPower

QtObject {
  readonly property var device: UPower.displayDevice
  readonly property bool present: !!(device && device.isPresent)
  readonly property real fraction: present ? Math.max(0, Math.min(1, device.percentage)) : 0
  readonly property string state: {
    if (!present) return "unknown"
    var s = device.state
    if (s === UPowerDeviceState.Charging) return "charging"
    if (s === UPowerDeviceState.FullyCharged) return "fully-charged"
    if (s === UPowerDeviceState.PendingCharge) return "pending-charge"
    if (s === UPowerDeviceState.Discharging) return "discharging"
    if (s === UPowerDeviceState.PendingDischarge) return "pending-discharge"
    if (s === UPowerDeviceState.Empty) return "empty"
    return "unknown"
  }
}
