#!/usr/bin/bash
# tablet-profile.sh: runs INSIDE the spike root as the spike user, through session.sh exec (so it
# reaches the running Hyprland and Omarchy Shell). Applies the operator's tablet look on top of
# upstream's defaults, only through upstream's user-override files (no patch to Omarchy):
#   - Omarchy's own "white" theme (white like reMarkable's UI)
#   - Hyprland (~/.config/hypr/looknfeel.lua, loaded after Omarchy's defaults): no window
#     borders, no rounding, no animations, blur or shadows, no colour-management pass
#   - Omarchy Shell (~/.config/omarchy/shell.json): the bar floats on the background (no bar
#     background), only tablet-relevant items, idle screensaver and auto-lock off (an animated
#     screensaver is wrong on e-ink; light mode's launcher owns locking)
set -euo pipefail
look=$HOME/.config/hypr/looknfeel.lua
if ! grep -q 'spike: tablet profile' "$look" 2>/dev/null; then
  cat >> "$look" <<'EOF'

-- spike: tablet profile (operator: a tablet, not a desktop; no borders, no animations)
hl.config({
  general = { border_size = 0, gaps_in = 6, gaps_out = 12 },
  decoration = { rounding = 0, blur = { enabled = false }, shadow = { enabled = false } },
  animations = { enabled = false },
  render = { cm_enabled = false },
})
EOF
fi

python3 - <<'PYEOF'
import json, os
src = "/usr/share/omarchy/config/omarchy/shell.json"
dst = os.path.expanduser("~/.config/omarchy/shell.json")
cfg = json.load(open(src))
cfg["idle"] = {"screensaver": 0, "lock": 0}
bar = cfg["bar"]
bar["background"] = "none"
keep_right = {"omarchy.tray", "omarchy.network", "omarchy.power"}
bar["layout"]["right"] = [w for w in bar["layout"]["right"] if w.get("id") in keep_right]
bar["layout"]["centerEnd"] = [w for w in bar["layout"]["centerEnd"] if w.get("id") == "omarchy.weather"]
os.makedirs(os.path.dirname(dst), exist_ok=True)
json.dump(cfg, open(dst, "w"), indent=2)
print("wrote", dst, "right:", [w["id"] for w in bar["layout"]["right"]])
PYEOF

omarchy-theme-set white || echo "tablet-profile: omarchy-theme-set white failed" >&2
if [ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then hyprctl reload >/dev/null; fi
omarchy-restart-shell >/dev/null 2>&1 || echo "tablet-profile: shell restart failed" >&2
