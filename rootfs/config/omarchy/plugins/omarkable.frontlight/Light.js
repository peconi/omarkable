// omarkable.frontlight: what the bar shows for the front light. The owner (2026-12-29): "Front light
// should show fully dark if light is off, current half filled if on at something other than full,
// and white (no fill) if light is at Full ... That way without % sign at a glance I know if light is
// ON or off." Upstream's own sun glyphs (Material Design Icons, as Omarchy's brightness panel): the
// hollow one (brightness-5) at full, the half-filled one (brightness-6) in between; for off the hollow
// one gets a solid disc over its round middle, drawn in the glyph's own ink by Panel.qml (MDI has no
// sun with a solid middle). The hole is 0.53 of the glyph's painted width, its solid ring reaches out
// to 0.77 of it (measured on the Nerd Font glyph), so a disc of 0.62 fills the hole and ends inside the
// ring whatever the rounding. The percent beside it only when the user turned Show % in status bar on
// (off by default: the icon already says off, dimmed or full).
// `level` is the light in percent, -1 while unknown.

var HOLLOW = "\u{F00DE}"     // nf-md-brightness_5
var HALF = "\u{F00DF}"       // nf-md-brightness_6
var DISC = 0.62

function fill(level) {
  var l = Number(level)
  if (!isFinite(l) || l < 0) return "none"
  return l <= 0 ? "full" : (l >= 100 ? "none" : "half")
}

function glyph(level) {
  return fill(level) === "half" ? HALF : HOLLOW
}

// The solid middle drawn over the hollow glyph: only while the light is off.
function disc(level) {
  return Number(level) === 0
}

function label(level, show, fmt) {
  var l = Number(level)
  if (!show || !isFinite(l) || l < 0) return ""
  var n = Math.round(Math.min(100, l))
  return (typeof fmt === "function" ? fmt(n) : String(n)) + "%"
}

if (typeof module !== "undefined") {
  module.exports = { HOLLOW: HOLLOW, HALF: HALF, DISC: DISC, fill: fill, glyph: glyph, disc: disc, label: label }
}
