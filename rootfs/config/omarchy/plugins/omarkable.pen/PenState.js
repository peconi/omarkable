// omarkable.pen: what the bar's pen item shows (Panel.qml beside this file). The Marker's charge
// comes from the digitizer (elants-marker-battery) while it reports the pen near the screen, else
// from the holder (nfc-marker-battery) while the pen charges in it. Out of the holder and away from
// the screen neither knows the pen (present 0; the digitizer may keep an old capacity), and the item
// used to vanish: now it shows the last value it saw, kept in ~/.local/state/omarkable/pen.json,
// and the dropdown says so. device/tests/test-display.py (PenNeverVanishes) runs this in node.

// pen, holder: {present, capacity, status} as read from sysfs; last: parseLast's record or null.
// Returns {source: "pen" | "holder" | "last" | "none", charge (-1 when unknown), shown}.
function choose(pen, holder, last) {
  var p = pen || {}, h = holder || {}
  if (p.present && p.capacity >= 0) return { source: "pen", charge: p.capacity, shown: true }
  var inHolder = !!h.present && (h.status === "Charging" || h.status === "Full")
  if (inHolder && h.capacity >= 0) return { source: "holder", charge: h.capacity, shown: true }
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

// The dropdown's status line.
function status(choice, last, inHolder, holderStatus) {
  var c = choice || {}
  if (c.source === "holder" || (c.source !== "pen" && inHolder))
    return holderStatus === "Full" ? "Charged in its holder" : "Charging in its holder"
  if (c.source === "last") return "Last seen " + c.charge + "%, out of holder"
  return "Connected"
}

if (typeof module !== "undefined") {
  module.exports = { choose: choose, remember: remember, parseLast: parseLast, status: status }
}
