// omarkable.settings: the gear's Themes button names the current theme on its second line (Panel.qml
// beside this file). Upstream records the theme's folder in ~/.local/state/omarchy/current/theme.name
// ("tokyo-night-ink"); omarkable-theme set writes its own name for it to
// ~/.local/state/omarkable/theme/current.json ({"folder": "tokyo-night-ink", "name": "Tokyo Night"}).
// A theme picked through upstream's own picker leaves current.json behind, so its name is used only
// while its folder is the current one; otherwise the folder is spelled the way upstream's
// omarchy-theme-current spells it (title case, dashes to spaces). device/tests/test-bar-and-windows.py
// (GearMenu) runs this in node.

function spelled(folder) {
  return folder.replace(/(^|-)([a-z])/g, function(m, dash, ch) { return dash + ch.toUpperCase() }).replace(/-/g, " ")
}

// The theme's name, "" when no theme is recorded.
function name(folder, currentJson) {
  var f = String(folder || "").trim()
  if (!f) return ""
  try {
    var c = JSON.parse(currentJson || "")
    if (c && c.folder === f && c.name) return String(c.name)
  } catch (e) { }
  return spelled(f)
}

// The button's second line: "Current: Tokyo Night", "" (no line) when no theme is recorded.
function label(folder, currentJson) {
  var n = name(folder, currentJson)
  return n ? "Current: " + n : ""
}

if (typeof module !== "undefined") {
  module.exports = { name: name, label: label }
}
