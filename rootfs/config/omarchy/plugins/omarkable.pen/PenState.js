// omarkable.pen: what the bar's pen item shows (Panel.qml beside this file). The Marker's charge
// comes from the digitizer (elants-marker-battery) while it reports the pen near the screen, else
// from the holder (nfc-marker-battery) while the pen charges in it. Out of the holder and away from
// the screen neither knows the pen (present 0; the digitizer may keep an old capacity), and the item
// used to vanish: now it shows the last value it saw, kept in ~/.local/state/omarkable/pen.json,
// and the dropdown says so. In the holder with no charge due, the Marker daemon (omarkable-marker)
// keeps the holder's NFC chip off, so its supply reads present 0 as well: the holder's own record,
// /run/omarkable/marker.json (the Hall switch's docked, the rule's charging, its last reading pct),
// says the pen is in its holder. device/tests/test-display.py (PenNeverVanishes) runs this in node.

// pen, holder: {present, capacity, status} as read from sysfs; last: parseLast's record or null;
// dock: parseDock's record or null (no record: light mode, or the daemon not running).
// Returns {source: "pen" | "holder" | "dock" | "last" | "none", charge (-1 when unknown), shown}.
function choose(pen, holder, last, dock) {
  var p = pen || {}, h = holder || {}, d = dock || {}
  if (p.present && p.capacity >= 0) return { source: "pen", charge: p.capacity, shown: true }
  var inHolder = !!h.present && (h.status === "Charging" || h.status === "Full")
  if (inHolder && h.capacity >= 0) return { source: "holder", charge: h.capacity, shown: true }
  // Docked (the Hall switch, as the daemon last saw it) with the chip off: the daemon's own reading,
  // else the last value seen. With neither, the pen is not known: hidden, as with no pen at all.
  if (d.docked === true) {
    var charge = d.pct >= 0 ? d.pct : (last && last.charge >= 0 ? last.charge : -1)
    if (charge >= 0) return { source: "dock", charge: charge, shown: true }
  }
  if (last && last.charge >= 0) return { source: "last", charge: last.charge, shown: true }
  return { source: "none", charge: -1, shown: false }
}

// The record to keep after a live reading (nowMs: Date.now()), or null when nothing new to write.
function remember(choice, last, nowMs) {
  if (!choice || (choice.source !== "pen" && choice.source !== "holder")) return null
  if (last && last.charge === choice.charge && last.from === choice.source) return null
  return { charge: choice.charge, from: choice.source, at: Math.floor(nowMs / 1000) }
}

// pen.json's text as a record, or null for anything but a charge of 0 to 100.
function parseLast(text) {
  var r
  try { r = JSON.parse(String(text || "")) } catch (e) { return null }
  if (!r || typeof r.charge !== "number" || r.charge !== Math.floor(r.charge) || r.charge < 0 || r.charge > 100)
    return null
  return { charge: r.charge, from: String(r.from || ""), at: Number(r.at) || 0 }
}

// marker.json's text (omarkable-settings-root's marker_state_save) as {docked, charging, pct (-1 when
// unknown)}, or null when it holds no docked state.
function parseDock(text) {
  var r
  try { r = JSON.parse(String(text || "")) } catch (e) { return null }
  if (!r || typeof r !== "object" || Array.isArray(r) || typeof r.docked !== "boolean") return null
  var pct = typeof r.pct === "number" && r.pct === Math.floor(r.pct) && r.pct >= 0 && r.pct <= 100 ? r.pct : -1
  return { docked: r.docked, charging: r.charging === true, pct: pct }
}

// The dropdown's status line.
function status(choice, last, inHolder, holderStatus, dock) {
  var c = choice || {}
  if (c.source === "holder" || (c.source !== "pen" && inHolder))
    return holderStatus === "Full" ? "Charged in its holder" : "Charging in its holder"
  if (c.source === "dock") return dock && dock.charging ? "Charging in its holder" : "In its holder, not charging"
  if (c.source === "last") return "Last seen " + c.charge + "%, out of holder"
  return "Connected"
}

// The light-mode dropdown's Holder line (Panel.qml).
function holderLine(holder, dock) {
  var h = holder || {}, d = dock || {}
  if (h.present && h.status === "Full") return "Charged"
  if (h.present && h.status === "Charging") return "Charging"
  if (d.docked === true) return d.charging ? "Charging" : "In the holder, not charging"
  return "Not in the holder"
}

if (typeof module !== "undefined") {
  module.exports = { choose: choose, remember: remember, parseLast: parseLast, parseDock: parseDock,
                     status: status, holderLine: holderLine }
}
