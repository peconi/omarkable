// omarkable: the bar's battery figure read from the fuel gauge itself (the battery's power_supply
// folder in sysfs: `capacity`, the whole percent UPower and omarkable-status show, and `status`), for
// BatteryWatch.qml. UPower's figure is only the fallback (no such supply, an unreadable file).
//
// Why: the bar's battery text stayed at 79 % for hours while the gauge, and omarkable-status battery,
// went from 70 % down to 50 % (battery study, 2026-12-30). The bar had only UPower's DisplayDevice,
// which follows the gauge only through UPower's own poll (30 s of awake time) and its D-Bus change
// signal; when that chain stops, nothing in the bar reads the battery again. The gauge's files are the
// battery itself, so the bar now reads them:
//   - on every change UPower reports (BatteryWatch's Connections: event-driven, a charger plugged in
//     shows at once), and
//   - on the minute, at the same instant as the bar's clock (upstream's WallClock arms its next tick
//     with msUntilNextTick(now, 60000), this with the same boundary), so both timers expire in one
//     wakeup of the shell: no wakeup of its own, and the figure is never more than a minute old.
// The minute timer runs on CLOCK_MONOTONIC like the clock's, so it does not fire while the tablet
// sleeps; Quickshell's FileView reads the files only when asked (sysfs has no change events).

var SUPPLY = "/sys/class/power_supply/max1726x_battery"
var STEP_MS = 60000

// Milliseconds to the next minute boundary of epoch time, as upstream's clock Model.msUntilNextTick.
function msToNextTick(nowMs, step) {
  var s = step > 0 ? step : STEP_MS
  var r = s - (Math.floor(Number(nowMs)) % s)
  return isFinite(r) && r > 0 ? r : s
}

// The gauge's `capacity` (whole percent, 0 to 100) as a fraction; NaN when it is no such number.
function capacityFraction(text) {
  var s = String(text === undefined || text === null ? "" : text).trim()
  if (!/^[0-9]+(\.[0-9]+)?$/.test(s)) return NaN
  var v = Number(s)
  return v >= 0 && v <= 100 ? v / 100 : NaN
}

// The power_supply `status` word as BatteryWatch's state names (UPower maps them the same way:
// "Not charging" is its pending-charge); "" when unknown.
function statusState(text) {
  var s = String(text === undefined || text === null ? "" : text).trim()
  if (s === "Charging") return "charging"
  if (s === "Discharging") return "discharging"
  if (s === "Full") return "fully-charged"
  if (s === "Not charging") return "pending-charge"
  return ""
}

// What the bar shows: the gauge's charge and state, each falling back to UPower's when the gauge's
// file gives nothing usable.
function reading(capText, statusText, upFraction, upState) {
  var f = capacityFraction(capText)
  var st = statusState(statusText)
  return {
    gauge: isFinite(f),
    fraction: isFinite(f) ? f : Math.max(0, Math.min(1, Number(upFraction) || 0)),
    state: st || String(upState || "unknown")
  }
}

if (typeof module !== "undefined") {
  module.exports = {
    SUPPLY: SUPPLY,
    STEP_MS: STEP_MS,
    msToNextTick: msToNextTick,
    capacityFraction: capacityFraction,
    statusState: statusState,
    reading: reading
  }
}
