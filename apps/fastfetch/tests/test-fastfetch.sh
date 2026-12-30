#!/usr/bin/env bash
# apps/fastfetch/tests/test-fastfetch.sh: checks for apps/fastfetch that need no tablet.
# Runs on the Mac, on Linux and inside the chroot (bash 3.2 or later):
#   1. the committed mark is branding/dist's (both styles), the text logo and the config are what
#      their generators write (skipped without rsvg-convert / python3)
#   2. omarkable-sysinfo against a fake Paper Pro sysfs/procfs, and against an unknown board
#   3. the fastfetch wrapper leaves fastfetch alone off a terminal and with logo/config options
#   4. the sixel renderer writes a well-formed image of the requested size, in ink and accent
#   5. the colors: theme palette names only (never a fixed color), and About is a color app
# Exit 0 when every check passed.
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
REPO=$(cd "$HERE/../.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/omk-fastfetch-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '     %s\n' "$2"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got [$2], want [$3]"; fi; }

# --- 1. generated files ---
if [ -d "$REPO/branding/dist" ]; then
  for m in "$REPO/branding/dist/mark-accent.svg" "$REPO/branding/dist/style2/mark-accent.svg"; do
    if [ -f "$m" ]; then
      if cmp -s "$m" "$HERE/logo/mark-accent.svg"; then ok "logo/mark-accent.svg = ${m#"$REPO"/}"; else bad "logo/mark-accent.svg differs from ${m#"$REPO"/} (copy it again)"; fi
    fi
  done
fi
if command -v rsvg-convert >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
  OMK_FASTFETCH_MARK=$HERE/logo/mark-accent.svg python3 "$HERE/bin/omarkable-fastfetch-logo" text --size 30 > "$T/mark.txt"
  if cmp -s "$T/mark.txt" "$HERE/logo/mark.txt"; then ok "logo/mark.txt is the generator's output"; else bad "logo/mark.txt is stale (run: omarkable-fastfetch-logo text --size 30 > logo/mark.txt)"; fi
  eq "text logo is 15 rows" "$(wc -l < "$HERE/logo/mark.txt" | tr -d ' ')" 15
  # The dog-ear and the wink in fastfetch's logo color 2 ($2), the rest in color 1 ($1); a $ of its own
  # would be $$, and no line may end in a switch (fastfetch counts the width without them).
  eq "text logo: dog-ear and wink in color 2" "$(grep -c '\$2' "$HERE/logo/mark.txt" | tr -d ' ')" 8
  eq "text logo: no other \$ sequences" "$(sed 's/\$[12]//g' "$HERE/logo/mark.txt" | grep -c '\$' | tr -d ' ')" 0
  eq "text logo: 30 columns wide without the switches" "$(python3 -c 'import sys; print(max(len(l.rstrip("\n").replace("$1", "").replace("$2", "")) for l in open(sys.argv[1], encoding="utf-8")))' "$HERE/logo/mark.txt")" 30
  # 4. sixel: header with raster attributes, 570 / 6 = 95 bands, terminator.
  OMK_FASTFETCH_MARK=$HERE/logo/mark-accent.svg python3 "$HERE/bin/omarkable-fastfetch-logo" sixel 570 --ink 000000 --out "$T/m.six"
  head=$(head -c 40 "$T/m.six" | tr -d '\033')
  case $head in 'P0;1;0q"1;1;570;570#1;2;0;0;0'*) ok "sixel header and raster size";; *) bad "sixel header" "$head";; esac
  eq "sixel bands" "$(tr -cd '-' < "$T/m.six" | wc -c | tr -d ' ')" 95
  eq "sixel terminator" "$(tail -c 2 "$T/m.six" | od -An -c | tr -d ' ')" '033\'
  eq "sixel without an accent: one color" "$(grep -c '#2' "$T/m.six" | tr -d ' ')" 0
  # With the theme's green (the omarkable theme's terminal color 2) the dog-ear and wink get register 2.
  OMK_FASTFETCH_MARK=$HERE/logo/mark-accent.svg python3 "$HERE/bin/omarkable-fastfetch-logo" sixel 570 --ink 000000 --accent 4f6e2f --out "$T/a.six"
  head=$(head -c 60 "$T/a.six" | tr -d '\033')
  case $head in 'P0;1;0q"1;1;570;570#1;2;0;0;0#2;2;30;43;18#1'*) ok "sixel with accent: two color registers";; *) bad "sixel with accent: registers" "$head";; esac
  eq "sixel with accent: bands" "$(tr -cd '-' < "$T/a.six" | wc -c | tr -d ' ')" 95
  n2=$(tr -cd '#' < "$T/a.six" | wc -c | tr -d ' ')
  if [ "$n2" -gt 97 ]; then ok "sixel with accent: accent runs in the dog-ear and wink bands ($n2 color selections)"; else bad "sixel with accent: no accent runs" "$n2"; fi
  eq "sixel with the accent = ink: one color" "$(OMK_FASTFETCH_MARK=$HERE/logo/mark-accent.svg python3 "$HERE/bin/omarkable-fastfetch-logo" sixel 60 --ink 000000 --accent 000000 | grep -c '#2' | tr -d ' ')" 0
else
  echo "skip generated-logo and sixel checks (no rsvg-convert or python3)"
fi
if command -v python3 >/dev/null 2>&1; then
  cp "$HERE/config/config.jsonc" "$T/config.before"
  python3 "$HERE/tools/make-config.py" >/dev/null
  if cmp -s "$T/config.before" "$HERE/config/config.jsonc"; then ok "config.jsonc is make-config.py's output"; else bad "config.jsonc was stale (regenerated now; commit it)"; fi
  if python3 - "$HERE/config/config.jsonc" <<'EOF'
import json, sys
text = "".join(l for l in open(sys.argv[1], encoding="utf-8") if not l.lstrip().startswith("//"))
c = json.loads(text)
cmds = [m["text"].split()[1] for m in c["modules"] if isinstance(m, dict) and m.get("type") == "command"]
assert c["logo"]["source"] == "/usr/local/lib/omarkable/fastfetch/logo.txt"
assert set(cmds) <= set("tablet soc gpu display light battery pen keyboard wifi emmc os build mode kernel theme installed".split()), cmds
assert cmds.index("build") == cmds.index("os") + 1, cmds  # the Build details line right under the OS line
os_row = [m for m in c["modules"] if isinstance(m, dict) and m.get("text", "").endswith(" os")]
assert len(os_row) == 1 and os_row[0].get("outputColor") == "1", os_row
# Colors: the theme's terminal palette by name only, so a theme change recolors it (the paper variant's
# palette is near-black: clean ink on paper), never gray text (dithered dots on the panel) or a fixed
# color, and only through fastfetch's own settings (it drops them when its output is piped).
import re
PALETTE = {"default", "green", "blue", "magenta", "1"}
assert c["logo"]["color"] == {"1": "default", "2": "green"}, c["logo"]["color"]
mods = [m for m in c["modules"] if isinstance(m, dict)]
rows = [m for m in mods if m.get("type") not in ("custom", "colors")]
assert all(m.get("keyColor") in PALETTE - {"default", "1"} for m in rows), [m.get("key") for m in rows if not m.get("keyColor")]
assert {m["keyColor"] for m in rows} == {"green", "blue", "magenta"}
assert all(m.get("outputColor", "default") in PALETTE for m in rows)
assert set(c["display"]["color"].values()) == {"default"}
boxes = [m for m in mods if m.get("type") == "custom" and m["format"][:1] in "\u250c\u2514"]
assert [m.get("outputColor") for m in boxes] == ["green"] * 2 + ["blue"] * 2 + ["magenta"] * 2, boxes
heads = [m["format"] for m in boxes if m["format"].startswith("\u250c")]
assert all(re.fullmatch(r"\u250c\u2500+\{#1\}[A-Za-z /]+\{#22\}\u2500+\u2510", h) for h in heads), heads
text = json.dumps(c, ensure_ascii=False)
assert "\x1b" not in text and "\\u001b" not in text, "an escape sequence: piped output would keep it"
assert not re.search(r"\{#(?!1\}|22\})|#[0-9a-fA-F]{6}|\b(white|black|light_|bright_)", text), "a fixed, gray or bright color"
colors = [m for m in mods if m.get("type") == "colors"]
assert len(colors) == 1 and colors[0]["symbol"] == "block" and colors[0]["block"]["range"] == [1, 6], colors
assert c["modules"][-1] is colors[0], "the color blocks come last"
EOF
  then ok "config.jsonc parses, only calls known omarkable-sysinfo fields, the OS row (version) is bold, palette colors only"; else bad "config.jsonc"; fi
  # The credits under the boxes (the owner, 2026-12-26, worded with Astra): who developed and ported it
  # with his X address, then his work and his app as typeable addresses (e-ink cannot click), each line
  # centered in the boxes' width and no wider than it; the About window is tall enough for every row.
  rows=$(sed -n 's/.*--window-size-chars=[0-9]*x\([0-9]*\).*/\1/p' "$HERE/bin/omarkable-about")
  crow=$(sed -n 's/.* \([0-9][0-9]*\) rows hold every row.*/\1/p' "$HERE/bin/omarkable-about")
  eq "the About window's comment names the rows it opens with" "${crow:-none}" "${rows:-0}"
  if python3 - "$HERE/config/config.jsonc" "${rows:-0}" <<'EOF'
import json, sys
text = "".join(l for l in open(sys.argv[1], encoding="utf-8") if not l.lstrip().startswith("//"))
mods = json.loads(text)["modules"]
fmt = [m.get("format", "") if isinstance(m, dict) else m for m in mods]
line = "Project by Petar Smilajkov (Peconi) \u00b7 x.com/peconi"
i = [f.strip() for f in fmt].index(line)
assert "Age / Uptime" in fmt[i - 5] and fmt[i - 1] == "break", fmt[i - 5:i]
assert fmt[i + 1].strip() == "Please also check out 1PodcastApp.com & CloudPropeller.com", fmt[i + 1]
assert fmt[i + 2] == "break", fmt[i + 2]
assert not any("Sponsored" in f for f in fmt), "nobody sponsors it: the old sponsor line is gone"
width = len(fmt[i - 2])
for f in fmt[i:i + 2]:
    assert len(f) <= width and abs((width - len(f.strip())) - 2 * (len(f) - len(f.lstrip()))) <= 1, repr(f)
assert "\x1b" not in "".join(fmt), "no escape sequences: fastfetch output is piped too"
assert len(mods) + 2 <= int(sys.argv[2]), (len(mods), sys.argv[2])
EOF
  then ok "About shows the credit lines (developer and port, his work and app) under the boxes; the window holds every row"
  else bad "About lacks the two credit lines under the boxes (centered, within the boxes' width), or the window is too short for it"; fi
fi
# neofetch is fastfetch while the real one is missing (install.sh step 2b; it runs only as root in a root).
if grep -q 'ln -sfn fastfetch "$BIN/neofetch"' "$HERE/install.sh" && grep -q '\[ -e /usr/bin/neofetch \]' "$HERE/install.sh"; then
  ok "install.sh links neofetch to fastfetch unless the real neofetch is installed"
else
  bad "install.sh has no neofetch link to fastfetch"
fi

# --- 2. omarkable-sysinfo on a fake Paper Pro ---
S=$T/sys P=$T/proc RT=$T/root
mkdir -p "$S/devices/soc0" "$S/devices/system/cpu/cpu0/cpufreq" "$S/class/backlight/rm_frontlight" \
  "$S/class/power_supply/max1726x_battery" "$S/class/power_supply/max77963-charger" \
  "$S/class/power_supply/elants-marker-battery" "$S/class/net/wlan0/wireless" "$S/class/net/wlan0/device" \
  "$S/block/mmcblk0/device" "$S/class/drm" "$P/device-tree" "$P/bus/input" "$P/self" "$RT/usr/lib"
printf 'reMarkable Ferrari\0' > "$P/device-tree/model"
echo i.MX8MM > "$S/devices/soc0/soc_id"
for i in 0 1 2 3; do printf 'processor\t: %s\nCPU implementer\t: 0x41\nCPU part\t: 0xd03\n\n' "$i"; done > "$P/cpuinfo"
echo 1800000 > "$S/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq"
echo 1734 > "$S/class/backlight/rm_frontlight/actual_brightness"
echo 2047 > "$S/class/backlight/rm_frontlight/max_brightness"
echo 87 > "$S/class/power_supply/max1726x_battery/capacity"
echo Discharging > "$S/class/power_supply/max1726x_battery/status"
echo 0 > "$S/class/power_supply/max77963-charger/online"
echo Unknown > "$S/class/power_supply/max77963-charger/status"
echo 0 > "$S/class/power_supply/elants-marker-battery/present"
echo 0 > "$S/class/power_supply/elants-marker-battery/capacity"
printf 'N: Name="Elan touch input"\nN: Name="rM_Keyboard"\n' > "$P/bus/input/devices"
printf 'DRIVER=wlan_sdio\nSDIO_ID=0471:0205\nSDIO_INFO1=NXP WiFi Device\n' > "$S/class/net/wlan0/device/uevent"
echo up > "$S/class/net/wlan0/operstate"
echo 122314752 > "$S/block/mmcblk0/size"
echo MMC > "$S/block/mmcblk0/device/type"
echo TY2964 > "$S/block/mmcblk0/device/name"
echo '22 1 254:2 /root/omarkable/root / rw,relatime shared:1 - ext4 /dev/mapper/home-encrypted-disk rw' > "$P/self/mountinfo"
printf 'NAME="Arch Linux ARM"\nID=archarm\n' > "$RT/usr/lib/os-release"
si() { OMK_SYSFS=$S OMK_PROCFS=$P OMK_ROOTDIR=$RT HOME=$T/home PATH=/usr/bin:/bin bash "$HERE/bin/omarkable-sysinfo" "$@"; }
eq "tablet" "$(si tablet)" "reMarkable Paper Pro"
eq "soc" "$(si soc)" "NXP i.MX 8M Mini, 4x Cortex-A53 @ 1.80 GHz"
eq "gpu (no driver)" "$(si gpu)" "Vivante GC600, not used (software rendering)"
eq "display" "$(si display)" '11.8" Gallery 3 color e-ink, 2160x1620, 229 ppi'
eq "front light (bar rounding)" "$(si light)" "84%"
eq "battery on battery" "$(si battery)" "87%, on battery"
echo 1 > "$S/class/power_supply/max77963-charger/online"; echo Full > "$S/class/power_supply/max77963-charger/status"
echo 100 > "$S/class/power_supply/max1726x_battery/capacity"
eq "battery full on USB" "$(si battery)" "100%, full, on USB power"
echo Charging > "$S/class/power_supply/max1726x_battery/status"
eq "battery charging" "$(si battery)" "100%, charging"
eq "pen absent" "$(si pen)" "Marker not connected"
echo 1 > "$S/class/power_supply/elants-marker-battery/present"; echo 64 > "$S/class/power_supply/elants-marker-battery/capacity"
echo Discharging > "$S/class/power_supply/elants-marker-battery/status"
eq "pen present" "$(si pen)" "Marker 64%"
eq "keyboard attached" "$(si keyboard)" "reMarkable Type Folio"
printf 'N: Name="Elan touch input"\n' > "$P/bus/input/devices"
eq "keyboard detached" "$(si keyboard)" "Type Folio not attached"
eq "wifi" "$(si wifi)" "NXP IW612, Wi-Fi 6, connected"
echo down > "$S/class/net/wlan0/operstate"
eq "wifi down" "$(si wifi)" "NXP IW612, Wi-Fi 6, not connected"
eq "emmc" "$(si emmc)" "58.32 GiB eMMC (TY2964)"
eq "os without a version file" "$(si os)" "omarkable (version unknown) on Arch Linux ARM"
eq "build without a version file is empty" "$(si build)" ""
mkdir -p "$RT/usr/local/share/omarkable"; echo v1.0.612-3eae645 > "$RT/usr/local/share/omarkable/VERSION"
eq "os with the version file (tools/version.sh's line)" "$(si os)" "omarkable 1.0.612 on Arch Linux ARM"
echo v1.0.613-0abcdef-dirty > "$RT/usr/local/share/omarkable/VERSION"
eq "os with a dirty build's version: the number only" "$(si os)" "omarkable 1.0.613 on Arch Linux ARM"
eq "build: the details line keeps the whole version, -dirty included" "$(si build)" "v1.0.613-0abcdef-dirty"
eq "mode light (root is a bind of a subdirectory)" "$(si mode)" "light, beside the stock reMarkable OS"
echo '22 1 179:2 / / rw,relatime shared:1 - ext4 /dev/mmcblk0p2 rw' > "$P/self/mountinfo"
eq "mode full (booted root)" "$(si mode)" "full, on the spare system slot"
# Full mode's state/ is copied from light mode, installed marker included: the slot still says full.
mkdir -p "$RT/var/lib/omarkable/state" "$RT/usr/lib/omarkable/full"
echo "light ArchLinuxARM-aarch64 md5" > "$RT/var/lib/omarkable/state/installed"
: > "$RT/usr/lib/omarkable/full/boot-ok"
eq "mode full with light mode's copied marker" "$(si mode)" "full, on the spare system slot"
rm -f "$RT/usr/lib/omarkable/full/boot-ok" "$RT/var/lib/omarkable/state/installed"
mkdir -p "$T/home/.local/state/omarchy/current"
ln -s /usr/local/share/omarkable-theme/eink "$T/home/.local/state/omarchy/current/theme"
eq "theme (no omarkable-brand)" "$(si theme)" "omarkable e-ink"
eq "unknown field is refused" "$(si nosuch 2>/dev/null; echo "rc=$?")" "rc=2"
# An unknown board: its own model name, and no Paper Pro rows.
printf 'Some Board\0' > "$P/device-tree/model"
echo i.MX8MP > "$S/devices/soc0/soc_id"
eq "other board: tablet" "$(si tablet)" "Some Board"
eq "other board: no display row" "$(si display)" ""
eq "other board: no gpu row" "$(si gpu)" ""
eq "other board: soc" "$(si soc)" "NXP i.MX 8M Plus, 4x Cortex-A53 @ 1.80 GHz"
eq "nothing on stderr" "$(si all 2>&1 >/dev/null)" ""

# --- 5. About is a color app: its own app id, floating, in omarkable-display's color app list ---
app=$(sed -n 's/^APP_ID=\([^ ]*\).*/\1/p' "$HERE/bin/omarkable-about")
eq "About's app id" "$app" omarkable-fastfetch
if [ -f "$REPO/rootfs/bin/omarkable-display" ]; then
  if grep "^COLOR_APP_LIST = " "$REPO/rootfs/bin/omarkable-display" | tr '",' '  ' | tr ' ' '\n' | grep -x "$app" >/dev/null; then
    ok "omarkable-display lists $app as a color app (in color at every color level)"
  else bad "omarkable-display's COLOR_APP_LIST lacks $app"; fi
  if grep -qx "for_window \[app_id=\"$app\"\] floating enable" "$REPO/rootfs/config/sway/config"; then ok "the session floats $app"; else bad "rootfs/config/sway/config does not float $app"; fi
fi
# install.sh pre-renders the omarkable theme's dog-ear colors: its terminal color 2, color and paper.
if [ -x "$REPO/rootfs/bin/omarkable-theme" ] || [ -f "$REPO/rootfs/bin/omarkable-theme" ]; then
  want=""
  for v in color paper; do
    g=$(python3 "$REPO/rootfs/bin/omarkable-theme" palette omarkable "$v" 2>/dev/null | sed -n 's/^green = "#\([0-9a-f]*\)"$/\1/p')
    want="$want${want:+ }$g"
  done
  eq "install.sh ACCENTS = the omarkable theme's color 2 (color, paper)" "$(sed -n 's/^ACCENTS="\(.*\)"$/\1/p' "$HERE/install.sh")" "$want"
fi
# The wrapper asks foot for its color 2 (OSC 4) beside its ink, and names the image after both.
if grep -q "printf '.*\\\\e\]4;2;?" "$HERE/bin/fastfetch" && grep -q -- '--accent "\$acc"' "$HERE/bin/fastfetch" && grep -q 'mark-\$px-\$ink-\$acc' "$HERE/bin/fastfetch"; then
  ok "wrapper asks for the terminal's color 2 and renders the accent with it"
else bad "wrapper does not ask for color 2 / pass --accent"; fi

# --- 3. the wrapper passes through ---
mkdir -p "$T/fakebin"
printf '#!/bin/sh\necho "ARGS:$*"\n' > "$T/fakebin/fastfetch"
chmod +x "$T/fakebin/fastfetch"
sed "s#^REAL=.*#REAL=$T/fakebin/fastfetch#" "$HERE/bin/fastfetch" > "$T/wrapper"
eq "wrapper off a terminal" "$(bash "$T/wrapper" -s os < /dev/null)" "ARGS:-s os"
eq "wrapper with --logo" "$(bash "$T/wrapper" --logo none < /dev/null)" "ARGS:--logo none"
eq "wrapper with OMK_FASTFETCH_IMAGE=0" "$(OMK_FASTFETCH_IMAGE=0 bash "$T/wrapper" --pipe false)" "ARGS:--pipe false"

# A new foot window's first command starts before the window has its size: on the tablet (About,
# Medium) foot first said 40x104 cells of 39x18 px and about 80 ms later 39x109 cells of 35x15 px,
# and a mark sized for the first answer (570 px over 32 columns) is wider than its 32 columns at
# 15 px, so the text clipped it. The wrapper waits until the window size reads the same twice.
# A fake terminal (a pty) answers the wrapper's questions with whatever cell size it has right now.
NB=""
for b in bash /opt/homebrew/bin/bash /usr/local/bin/bash /usr/bin/bash; do
  command -v "$b" >/dev/null 2>&1 && [ "$("$b" -c 'echo ${BASH_VERSINFO[0]}' 2>/dev/null || echo 0)" -ge 4 ] && { NB=$(command -v "$b"); break; }
done
if [ -z "$NB" ] || ! command -v python3 >/dev/null 2>&1; then
  echo "skip the wrapper in a fake terminal (needs bash 4 or later and python3)"
else
  mkdir -p "$T/lib" "$T/fhome"
  printf '#!/bin/sh\nexit 1\n' > "$T/lib/omarkable-fastfetch-logo"; chmod +x "$T/lib/omarkable-fastfetch-logo"
  for px in 510 570; do echo sixel > "$T/lib/mark-$px-000000-000000.sixel"; done
  sed -e "s#^REAL=.*#REAL=$T/fakebin/fastfetch#" -e "s#^LIB=.*#LIB=$T/lib#" "$HERE/bin/fastfetch" > "$T/wrapper-tty"
  cat > "$T/fake-tty.py" <<'PY'
import fcntl, os, re, select, struct, sys, termios, time
bash, wrapper, mode = sys.argv[1:4]
def winsz(fd, rows, cols, ch, cw):
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, cols * cw, rows * ch))
first, final = (40, 104, 39, 18), (39, 109, 35, 15)
m, s = os.openpty()
winsz(s, *first)
pid = os.fork()
if pid == 0:
    os.setsid()
    fcntl.ioctl(s, termios.TIOCSCTTY, 0)
    for fd in (0, 1, 2):
        os.dup2(s, fd)
    os.close(m)
    os.execve(bash, [bash, wrapper], {"PATH": "/usr/bin:/bin", "TERM": "foot", "HOME": sys.argv[4]})
os.close(s)
start, cur, out, buf, flips = time.monotonic(), first, b"", b"", 0
while True:
    now = time.monotonic() - start
    if mode == "settles" and cur == first and now > 0.05:
        cur = final; winsz(m, *cur)
    if mode == "flaps" and now > 0.04 * (flips + 1):   # never settles: a new size every 40 ms
        flips += 1; cur = final if cur == first else first; winsz(m, *cur)
    r, _, _ = select.select([m], [], [], 0.01)
    if r:
        try:
            data = os.read(m, 4096)
        except OSError:
            break
        if not data:
            break
        out += data; buf += data
        rows, cols, ch, cw = cur
        if b"\x1b[16t" in buf: os.write(m, b"\x1b[6;%d;%dt" % (ch, cw))
        if b"\x1b[14t" in buf: os.write(m, b"\x1b[4;%d;%dt" % (rows * ch, cols * cw))
        if b"\x1b[c" in buf: os.write(m, b"\x1b[?62;4;22c"); buf = b""
    if now > 8:
        break
os.waitpid(pid, 0)
t = re.search(rb"ARGS:[^\r\n]*", out)
print("%s %.1f" % (t.group(0).decode() if t else "no-run", time.monotonic() - start))
PY
  # one run, red or green alike, can see the second size only if it reads after about 50 ms
  got=$(python3 "$T/fake-tty.py" "$NB" "$T/wrapper-tty" settles "$T/fhome" 2>&1)
  case $got in
    *"--logo $T/lib/mark-510-000000-000000.sixel --logo-width 34 --logo-height 15"*) ok "a new window: the wrapper waits for the settled size, the mark fits its 34 columns" ;;
    *) bad "a new window: the wrapper sized the mark for the settled terminal (510 px, 34 columns of 15 px)" "$got" ;;
  esac
  got=$(python3 "$T/fake-tty.py" "$NB" "$T/wrapper-tty" flaps "$T/fhome" 2>&1)
  secs=${got##* }
  case $got in
    ARGS:*) if [ "${secs%%.*}" -lt 3 ]; then ok "a size that never settles: the wrapper still draws, within about a second ($secs s)"
            else bad "a size that never settles: the wrapper waited ${secs} s"; fi ;;
    *) bad "a size that never settles: the wrapper still draws" "$got" ;;
  esac
fi

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
