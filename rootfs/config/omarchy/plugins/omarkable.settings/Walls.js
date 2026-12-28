// omarkable.settings: the gear's Wallpaper row (Panel.qml beside this file). `omarkable-theme
// background list` prints the current theme's backgrounds in the order `background next` cycles
// them, the current one marked with "*":
//   "* /home/u/.config/omarchy/backgrounds/omarkable/sea.png\tready\tyours"   (the user's pictures)
//   "  2-mark\tready\tThe mark\tCC0"                                           (the theme's)
//   "  3-wave\tnot made yet\tGreat Wave\tPublic domain"
// Only the ready ones are in the cycle (bg_cycle). device/tests/test-display.py (SettingsMenu) runs
// this in node.

// The list's text as {items: [{key, name}], index (-1 when the current one is not in the cycle)}.
function parse(text) {
  var items = [], index = -1
  var lines = String(text || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var ln = lines[i]
    if (ln.length < 3 || (ln[0] !== "*" && ln[0] !== " ") || ln[1] !== " ") continue
    var f = ln.slice(2).split("\t")
    if (f.length < 3 || f[1] !== "ready" || !f[0]) continue
    var key = f[0], name
    if (f[2] === "yours") name = key.replace(/^.*\//, "").replace(/\.[A-Za-z0-9]+$/, "")
    else name = f[2] || key.replace(/^[0-9]+-/, "")
    if (ln[0] === "*") index = items.length
    items.push({ key: key, name: name })
  }
  return { items: items, index: index }
}

// The cycle position after one step (dir +1 or -1), as `background next` and `prev` pick it: from
// a current one outside the cycle both go to the first.
function step(w, dir) {
  var n = w && w.items ? w.items.length : 0
  if (n === 0) return -1
  if (w.index < 0) return 0
  return ((w.index + dir) % n + n) % n
}

// "3/7 Name", or what to say when there is nothing to cycle.
function label(w) {
  var n = w && w.items ? w.items.length : 0
  if (n === 0) return "None ready yet"
  if (w.index < 0) return "Not in cycle"
  return (w.index + 1) + "/" + n + " " + w.items[w.index].name
}

if (typeof module !== "undefined") {
  module.exports = { parse: parse, step: step, label: label }
}
