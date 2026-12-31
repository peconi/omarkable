#!/usr/bin/env bash
# apps/discord/tests/test-discord.sh: Discord (discordo) for omarkable, no tablet needed (bash 3.2
# or later, Mac or Linux).
#   1. omarkable-discord's window: own app id, black on white at the bar's text size, no bell
#   2. its configuration choice: omarkable's e-ink file unless the user has their own
#   3. the first start's notice (Discord's terms): q closes without discordo, Enter goes on once
#   4. the installer is opt-in, checks the binary's sha256, keeps an installed copy current and
#      removes it again (into a scratch root)
#   5. the pins (commit, binary sha256, release URL; build.sh reads the same pins) and the tile
#   6. the e-ink configuration: no colors, no dim text, no image previews, no typing redraws
# Exit 0 when every check passed.
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
APP=${OMK_DISCORD_APP:-$HERE}
DC=$APP/bin/omarkable-discord
T=$(mktemp -d "${TMPDIR:-/tmp}/omk-discord-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '     %s\n' "$2"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got [$2], want [$3]"; fi; }
has() { if printf '%s\n' "$2" | grep -qx -- "$3"; then ok "$1"; else bad "$1" "no line [$3] in: $(printf '%s' "$2" | tr '\n' ' ')"; fi; }
hasnt() { if printf '%s\n' "$2" | grep -qx -- "$3"; then bad "$1" "line [$3] present"; else ok "$1"; fi; }
contains() { case $2 in *"$3"*) ok "$1";; *) bad "$1" "[$3] not in: $2";; esac; }

export HOME=$T/home XDG_CONFIG_HOME=$T/home/.config XDG_STATE_HOME=$T/home/.local/state
mkdir -p "$HOME"
SHIPPED=$T/shipped.toml; : > "$SHIPPED"
# a stand-in busctl (the keyring check): answers unless a case says otherwise; the host's own never runs
mkdir -p "$T/fakebin"; printf '#!/bin/sh\nexit 0\n' > "$T/fakebin/busctl"; chmod +x "$T/fakebin/busctl"
export PATH="$T/fakebin:$PATH" DBUS_SESSION_BUS_ADDRESS=unix:abstract=omk-discord-test XDG_RUNTIME_DIR=$T/no-runtime-dir
export OMK_DISCORD_CONFIG=$SHIPPED

# 1. the window
c=$(bash "$DC" --command)
eq "window: foot" "$(printf '%s\n' "$c" | head -n 1)" foot
has "window: own app id" "$c" org.omarkable.discord
has "window: title Discord" "$c" Discord
has "window: 15 pt = 20 px, the bar's status text" "$c" "main.font=JetBrainsMono Nerd Font:size=15"
has "window: no system bell" "$c" bell.system=no
hasnt "window: not full screen" "$c" --fullscreen
hasnt "window: the normal light colors" "$c" main.initial-color-theme=dark
eq "window: runs the helper's --run last" "$(printf '%s\n' "$c" | tail -n 1)" --run

# 2. the configuration file
eq "config: omarkable's e-ink file by default" "$(bash "$DC" --config)" "$SHIPPED"
mkdir -p "$XDG_CONFIG_HOME/discordo"; echo 'mouse = false' > "$XDG_CONFIG_HOME/discordo/config.toml"
eq "config: the user's own file wins" "$(bash "$DC" --config)" "$XDG_CONFIG_HOME/discordo/config.toml"
rm -rf "$XDG_CONFIG_HOME/discordo"

# 3. the first start's notice, with a fake discordo that records its arguments
printf '#!/bin/sh\nprintf "%%s\\n" "$@" > "%s/args"\necho DISCORDO\n' "$T" > "$T/discordo"; chmod +x "$T/discordo"
export OMK_DISCORDO=$T/discordo
out=$(printf 'q' | bash "$DC" --run 2>&1); rc=$?
eq "notice: q closes (exit 0)" "$rc" 0
contains "notice: names Discord's Terms of Service" "$out" "Terms of Service"
contains "notice: says an account can be banned" "$out" "ban"
contains "notice: the QR login steps" "$out" "Scan QR Code"
[ ! -e "$T/args" ] && ok "notice: q runs no discordo" || bad "notice: q ran discordo"
[ ! -e "$XDG_STATE_HOME/omarkable/discord-notice-accepted" ] && ok "notice: q leaves it unaccepted" || bad "notice: q marked it accepted"
out=$(printf '\n' | bash "$DC" --run 2>&1); rc=$?
eq "notice: Enter runs discordo" "$rc" 0
contains "notice: then discordo" "$out" DISCORDO
eq "discordo gets the configuration path" "$(tr '\n' ' ' < "$T/args")" "-config-path $SHIPPED "
[ -e "$XDG_STATE_HOME/omarkable/discord-notice-accepted" ] && ok "notice: Enter is remembered" || bad "notice: not remembered"
rm -f "$T/args"
out=$(bash "$DC" --run < /dev/null 2>&1)
case $out in *"Terms of Service"*) bad "second start: no notice" "$out";; *) ok "second start: no notice";; esac
[ -e "$T/args" ] && ok "second start: discordo directly" || bad "second start: discordo not run"

# 3b. a keyring that does not answer: a message instead of a blank window that waits forever
printf '#!/bin/sh\nexit 1\n' > "$T/fakebin/busctl"
rm -f "$T/args"
out=$(echo k | PATH=$T/fakebin:$PATH bash "$DC" --run 2>&1); rc=$?
eq "no keyring: exit 1" "$rc" 1
contains "no keyring: says so" "$out" "keyring (Secret Service) does not answer"
[ ! -e "$T/args" ] && ok "no keyring: discordo not started" || bad "no keyring: discordo started"
printf '#!/bin/sh\nexit 0\n' > "$T/fakebin/busctl"
out=$(PATH=$T/fakebin:$PATH bash "$DC" --run < /dev/null 2>&1)
[ -e "$T/args" ] && ok "keyring answers: discordo starts" || bad "keyring answers: discordo not started" "$out"
# 3b2. the keyring's bus: the user bus first, else the session's own; discordo gets the one that answers
printf '#!/bin/sh\nprintf "%%s\\n" "$DBUS_SESSION_BUS_ADDRESS" > "%s/bus"\n' "$T" > "$T/discordo"
mkdir -p "$T/rt"; python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$T/rt/bus"
# a stand-in busctl that answers only on the bus named in $T/live
printf '#!/bin/sh\n[ "$DBUS_SESSION_BUS_ADDRESS" = "$(cat %s/live)" ]\n' "$T" > "$T/fakebin/busctl"
echo "unix:path=$T/rt/bus" > "$T/live"
DBUS_SESSION_BUS_ADDRESS=unix:path=/run/session-only XDG_RUNTIME_DIR="$T/rt" bash "$DC" --run < /dev/null > /dev/null 2>&1
eq "bus: the user bus when its keyring answers" "$(cat "$T/bus" 2>/dev/null)" "unix:path=$T/rt/bus"
echo "unix:abstract=/tmp/sess" > "$T/live"; rm -f "$T/bus"
DBUS_SESSION_BUS_ADDRESS=unix:abstract=/tmp/sess XDG_RUNTIME_DIR="$T/rt" bash "$DC" --run < /dev/null > /dev/null 2>&1
eq "bus: else the session's own bus" "$(cat "$T/bus" 2>/dev/null)" "unix:abstract=/tmp/sess"
printf '#!/bin/sh\nexit 0\n' > "$T/fakebin/busctl"
printf '#!/bin/sh\nprintf "%%s\\n" "$@" > "%s/args"\necho DISCORDO\n' "$T" > "$T/discordo"
# 3c. the notice fits a half-width window (folded to the terminal's columns)
rm -f "$XDG_STATE_HOME/omarkable/discord-notice-accepted"
printf '#!/bin/sh\necho 40\n' > "$T/fakebin/tput"; chmod +x "$T/fakebin/tput"
out=$(printf 'q' | PATH=$T/fakebin:$PATH bash "$DC" --run 2>&1)
long=$(printf '%s\n' "$out" | awk 'length > 40' | wc -l | tr -d ' ')
eq "notice: no line wider than the window" "$long" 0
contains "notice: still names the terms in a narrow window" "$out" "Terms of"

# 4. the installer, into a scratch root
I=$APP/install.sh
R=$T/root; mkdir -p "$R"
inst() { env OMK_ROOT="$R" "$@" bash "$I" 2>&1; }
out=$(inst); rc=$?
eq "installer: not asked, exit 0" "$rc" 0
contains "installer: not asked, says it is opt-in" "$out" "opt-in"
contains "installer: not asked, names the terms" "$out" "terms"
eq "installer: not asked, installs nothing" "$(find "$R" -type f | wc -l | tr -d ' ')" 0
echo not-discordo > "$T/wrong"
out=$(inst OMK_APPS_DISCORD=1 OMK_DISCORDO_BIN="$T/wrong"); rc=$?
[ "$rc" != 0 ] && ok "installer: a binary with the wrong sha256 is refused" || bad "installer: wrong binary accepted"
contains "installer: says checksum mismatch" "$out" "checksum mismatch"
[ ! -e "$R/usr/local/lib/omarkable/discordo" ] && ok "installer: nothing of the wrong binary kept" || bad "installer: wrong binary kept"
out=$(inst OMK_APPS_DISCORD=1 OMK_APP_CONFIGS_ONLY=1); rc=$?
eq "installer: asked, configs only, exit 0" "$rc" 0
contains "installer: configs only skips the download" "$out" "configs only: skipped downloading discordo"
for f in usr/local/bin/omarkable-discord usr/local/share/omarkable/discord/config.toml usr/local/share/applications/org.omarkable.discord.desktop; do
  [ -f "$R/$f" ] && ok "installer: /$f" || bad "installer: /$f missing"
done
[ -x "$R/usr/local/bin/omarkable-discord" ] && ok "installer: the helper is executable" || bad "installer: helper not executable"
out=$(inst OMK_APP_CONFIGS_ONLY=1); rc=$?
eq "installer: rerun without asking (installed already), exit 0" "$rc" 0
case $out in *opt-in*) bad "installer: an installed copy is kept current, not refused" "$out";; *) ok "installer: an installed copy is kept current";; esac
case $out in *"install $R"*) bad "installer: an unchanged rerun copies nothing" "$out";; *) ok "installer: an unchanged rerun copies nothing";; esac
out=$(env OMK_ROOT="$R" bash "$I" --remove 2>&1); rc=$?
eq "installer: --remove, exit 0" "$rc" 0
eq "installer: --remove leaves no file" "$(find "$R" -type f | wc -l | tr -d ' ')" 0
out=$(inst OMK_DRY_RUN=1 OMK_APPS_DISCORD=1 OMK_APP_CONFIGS_ONLY=1)
eq "installer: a dry run writes nothing" "$(find "$R" -type f | wc -l | tr -d ' ')" 0

# 5. pins and the tile
ver=$(sed -n 's/^DISCORDO_VER=//p' "$I")
case $ver in 20[0-9][0-9].[0-9]*.[0-9]*-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ok "discordo version pinned ($ver)";; *) bad "discordo version" "$ver";; esac
commit=$(sed -n 's/^DISCORDO_COMMIT=//p' "$I")
printf '%s' "$commit" | grep -qE '^[0-9a-f]{40}$' && ok "DISCORDO_COMMIT is a full commit" || bad "DISCORDO_COMMIT" "$commit"
case $ver in *-"$(printf '%s' "$commit" | cut -c1-7)") ok "the version names the commit";; *) bad "version and commit differ" "$ver $commit";; esac
v=$(sed -n 's/^DISCORDO_BIN_SHA256=//p' "$I")
printf '%s' "$v" | grep -qE '^[0-9a-f]{64}$' && ok "DISCORDO_BIN_SHA256 is a SHA-256" || bad "DISCORDO_BIN_SHA256" "$v"
grep -q '^DISCORDO_URL=https://github.com/[^ ]*/releases/download/discordo-\$DISCORDO_VER/\$DISCORDO_ASSET$' "$I" && ok "the binary comes from a release, by version" || bad "DISCORDO_URL"
B=$APP/build.sh
grep -q 'pin DISCORDO_COMMIT' "$B" && grep -q 'pin DISCORDO_BIN_SHA256' "$B" && ok "build.sh reads install.sh's pins" || bad "build.sh has its own pins"
grep -q -- "-tags no_voice -trimpath -buildvcs=false -ldflags='-s -w -buildid='" "$B" && ok "build.sh: the reproducible flags" || bad "build.sh flags"
grep -q 'CGO_ENABLED=0 GOOS=linux GOARCH=arm64' "$B" && ok "build.sh: static aarch64" || bad "build.sh target"
g=$(sed -n 's/^GO_SHA256_linux_amd64=//p' "$B")
printf '%s' "$g" | grep -qE '^[0-9a-f]{64}$' && ok "build.sh: Go is checksum-pinned" || bad "build.sh Go pin" "$g"
D=$APP/org.omarkable.discord.desktop
grep -qx 'Exec=omarkable-discord' "$D" && ok "tile opens omarkable-discord" || bad "tile Exec"
grep -qx 'Name=Discord' "$D" && ok "tile is named Discord" || bad "tile Name"
grep -qx 'TryExec=discordo' "$D" && ok "tile only while discordo is installed" || bad "tile TryExec"
grep -qx 'X-omarkable-app=discord' "$D" && ok "tile is marked as omarkable's" || bad "tile marker"
G=$HERE/../../rootfs/lib/omarkable_grid.py  # the grid's UI module (rootfs/bin/omarkable-grid is its per-tap client)
grep -q '("discord", "discord")' "$G" && grep -q '"discord": g(0x' "$G" && ok "the grid draws Discord's mark" || bad "grid glyph for discord"

# 6. the e-ink configuration
C=$APP/config.toml
grep -nE '"dim"' "$C" >/dev/null && bad "config: no dim (gray) text" "$(grep -nE '"dim"' "$C")" || ok "config: no dim (gray) text"
grep -nE '\{[^}]*(foreground|background|underline_color) *=' "$C" >/dev/null && bad "config: no colors" "$(grep -nE '\{[^}]*(foreground|background|underline_color) *=' "$C")" || ok "config: no colors"
sec() { awk -v s="[$1]" '$0 == s {on=1; next} /^\[/ {on=0} on' "$C"; }
has "config: no typing redraws" "$(sec typing_indicator)" "receive = false"
has "config: no avatars" "$(sec ui.messages_list.avatars)" "preview = false"
has "config: no attachment previews" "$(sec ui.messages_list.attachments)" "preview = false"
has "config: black-and-white code blocks" "$(sec markdown)" 'theme = "bw"'
for s in title footer border guilds_tree members_tree scroll_bar messages_list messages_list.embeds autocomplete dialog help; do
  grep -qx "\[theme.$s\]" "$C" && ok "config: theme.$s set (discordo's default has dim or color)" || bad "config: theme.$s missing"
done

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]
