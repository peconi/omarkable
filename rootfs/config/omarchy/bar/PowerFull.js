// omarkable: what upstream's battery panel (shell/plugins/panels/power/Panel.qml, omarchy.power)
// shows in its header and its two right-hand rows, with one difference: a full battery held at
// about 98 % on its charger reads as full, not as a charge limit holding it. TouchBar.qml binds the
// panel's header text and those two InfoPairs to these functions; `p` is the panel itself (its
// batteryInfo, chargeThresholdActive, discharging, batteryFull, batteryFlowIdle, heroStatusText and
// reading()), `t` the shell's I18n.t.
//
// Why: the Paper Pro's charger stops at about 98 % and UPower then reports fully-charged (or
// pending-charge, or a charge at 0.1 W) under 99 %. Upstream's Model.js chargeThresholdActive takes
// each of those for a charge limit holding the battery, whatever the battery has, so the panel read
// "THRESHOLD", "Charge limit -" and "Battery state Holding" on a tablet that has no charge limit.
// omarkable's omarchy-battery-status (apps/barpanels) reports such a battery as fully-charged at 98 %
// or more with a charger online; with that state, no charge limit (no threshold, limit_supported not
// 1) and upstream's threshold reading on, the panel shows upstream's own full state: FULLY CHARGED,
// "Time to full -", "Charging -". Everything else is upstream's expression unchanged (a real charge
// limit, charging, discharging); apps/barpanels/tests/test_barpanels.py checks that upstream's
// Panel.qml at the pin still binds these rows exactly so.

// On battery, as omarkable reads it. UPower 1.91.6 takes the Marker holder's supply
// (nfc-marker-battery: sysfs type Wireless, online 1) for line power: it does not know the type, so it
// guesses line power from the online file and a system scope (the driver reports none; UPower reads
// type, scope and online from sysfs only, so no udev rule or hwdb entry changes that), and OnBattery
// stays false while the tablet runs on its battery: the panel said CHARGING (INJECTING ELECTRONS)
// unplugged. omarchy-battery-status --shell adds a line "charger offline" when no Mains or USB supply
// is online (the holder's Wireless one does not count); then the panel reads on battery.
function onBattery(p) {
  var info = (p && p.batteryInfo) || {}
  return !!(p && (p.discharging || info.charger === "offline"))
}

// The panel's values with that correction: p itself when UPower already agrees, else what upstream's
// panel computes on battery (no charge limit holding, not full, its on-battery phrases).
function view(p, t) {
  if (!p || p.discharging || !onBattery(p)) return p
  var phrases = p.onBatteryPhrases || []
  return {
    batteryInfo: p.batteryInfo, reading: p.reading, discharging: true, chargeThresholdActive: false,
    batteryFull: false, batteryFlowIdle: false, batteryFraction: p.batteryFraction,
    heroStatusText: phrases.length ? phrases[(p.phraseIndex || 0) % phrases.length]
      : (t ? t("power.onBattery") : "On battery")
  }
}

// Upstream's battery glyphs off the charger (Model.js batteryIcon's defaultIcons), by tenths.
var ON_BATTERY_ICONS = ["\u{F007A}", "\u{F007B}", "\u{F007C}", "\u{F007D}", "\u{F007E}", "\u{F007F}",
  "\u{F0080}", "\u{F0081}", "\u{F0082}", "\u{F0079}"]

// The glyph upstream's panel shows (`icon`, its batteryIcon()), or the on-battery one when corrected.
function batteryIcon(p, icon) {
  if (!icon || view(p) === p) return icon
  var i = Math.max(0, Math.min(9, Math.floor(Number(p.batteryFraction || 0) * 10)))
  return ON_BATTERY_ICONS[i]
}

function heldFull(p) {
  var info = (p && p.batteryInfo) || {}
  return !!(p && p.chargeThresholdActive && !p.discharging && info.state === "fully-charged"
    && !info.threshold && info.limit_supported !== "1")
}

// The header reads full whenever omarchy-battery-status says fully-charged (heldFull is one case of
// it), also while UPower still reports a charge above upstream's 0.2 W (98 % or more on the charger,
// not draining 0.5 W or more): upstream sees no charge limit there and shows one of its rotating
// charging phrases ("HOARDING JOULES") above its own "Time to full Fully charged". The rows stay
// upstream's.
function wrapperFull(p) {
  var info = (p && p.batteryInfo) || {}
  return !!(p && !p.discharging && info.state === "fully-charged" && !info.threshold
    && info.limit_supported !== "1")
}

function heroText(p, t) {
  p = view(p, t)
  return (wrapperFull(p) ? t("power.fullyCharged") : String(p.heroStatusText || "")).toUpperCase()
}

// The row upstream labels Charge limit, Time left or Time to full.
function flowLabel(p, t) {
  p = view(p, t)
  if (heldFull(p)) return t("power.timeToFull")
  return p.chargeThresholdActive ? t("power.chargeLimit") : (p.discharging ? t("power.timeLeft") : t("power.timeToFull"))
}

function flowValue(p) {
  p = view(p)
  if (heldFull(p)) return "-"
  return p.chargeThresholdActive ? (p.reading(p.batteryInfo.threshold) || "-") : (p.batteryFlowIdle ? "-" : (p.batteryInfo.time || "\u2014"))
}

// The row upstream labels Battery state, Discharging or Charging.
function rateLabel(p, t) {
  p = view(p, t)
  if (heldFull(p)) return t("power.charging")
  return p.chargeThresholdActive ? t("power.batteryState") : (p.discharging ? t("power.discharging") : t("power.charging"))
}

function rateValue(p, t) {
  p = view(p, t)
  if (heldFull(p)) return "-"
  return p.chargeThresholdActive ? t("power.holding") : (p.batteryFull ? "-" : p.reading(p.batteryInfo.rate))
}

if (typeof module !== "undefined") {
  module.exports = {
    onBattery: onBattery,
    view: view,
    batteryIcon: batteryIcon,
    heldFull: heldFull,
    wrapperFull: wrapperFull,
    heroText: heroText,
    flowLabel: flowLabel,
    flowValue: flowValue,
    rateLabel: rateLabel,
    rateValue: rateValue
  }
}
