#!/usr/bin/bash
# Runs INSIDE the omarkable root as root: the light-mode chroot (install-light.sh calls it through
# omk-chroot run) or the booted full-mode root (device/omk-apply.sh, the dev loop).
# Brings a stock Arch Linux ARM root to the omarkable base session. Safe to run again.
#   setup-chroot.sh                 everything: keyring, packages (pacman -Syu), users, configs
#   setup-chroot.sh --configs-only  no pacman at all: users, sudoers, identity, time zone, configs
#                                   (OMK_SETUP_CONFIGS_ONLY=1 does the same)
set -euo pipefail
CONFIGS_ONLY=${OMK_SETUP_CONFIGS_ONLY:-0}
[ "${1:-}" = --configs-only ] && CONFIGS_ONLY=1

S=/usr/local/share/omarkable
U=omk
UID_OMK=1000
log() { printf 'omarkable-chroot: %s\n' "$*" >&2; }

mkdir -p /var/lib/omarkable
rm -f /var/lib/omarkable/setup-ok

# Another installer (an app's install.sh) may be running pacman in this root: wait for its lock
# instead of failing with "unable to lock database" (up to 15 minutes).
wait_pacman_lock() {
  local i=0 p mine
  while [ -e /var/lib/pacman/db.lck ]; do
    # Only a pacman in THIS root counts (other roots on the tablet run their own).
    mine=""
    for p in $(pgrep -x pacman 2>/dev/null); do [ "$(readlink "/proc/$p/root")" = / ] && mine=$p; done
    if [ -z "$mine" ]; then
      log "removing a stale pacman lock (no pacman runs)"; rm -f /var/lib/pacman/db.lck; break
    fi
    [ "$i" = 0 ] && log "waiting for another pacman in this root to finish"
    i=$((i + 1)); [ "$i" -lt 180 ] || { log "pacman stays locked; giving up"; return 1; }
    sleep 5
  done
}
# pacman-key starts gpg-agent and dirmngr; left running they keep the chroot mounts busy.
trap 'gpgconf --homedir /etc/pacman.d/gnupg --kill all >/dev/null 2>&1 || true' EXIT

# A booted full-mode root (the slot the tablet started) has the full-mode overlay; the light chroot never does.
is_full_root() { [ -x /usr/lib/omarkable/full/boot-ok ]; }

if [ "$CONFIGS_ONLY" != 1 ]; then
# 1. pacman: upstream Omarchy's aarch64 configuration for its stable channel (Omarchy's tested snapshot
# of Arch Linux ARM on its own mirror, and its own packages), rendered from upstream's templates by
# omarkable-pacman (docs/update.md). The chroot root is a self-bind mount, so CheckSpace works.
# reMarkable's kernel has no Landlock, and pacman 7.1's download sandbox then fails ("Landlock is not
# supported by the kernel", "switching to sandbox user 'alpm' failed"): omarkable-pacman turns it off.
bash "$S/bin/omarkable-pacman" apply

# 2. keyring
if [ ! -s /etc/pacman.d/gnupg/trustdb.gpg ]; then
  log "initializing the pacman keyring"
  pacman-key --init
  pacman-key --populate archlinuxarm
fi
# Omarchy's packaging key: the stable channel's [omarchy] repository signs packages the first transaction
# below takes (expat, wlroots0.20), so the key is trusted before it. Without it a fresh root failed with
# 'signature from "Omarchy <pkgs@omarchy.org>" is unknown trust' (docs/update.md).
bash "$S/bin/omarkable-pacman" keyring

# 3. The chroot runs on reMarkable's kernel: drop the ALARM kernel, its initramfs tools and firmware
# (saves space and keeps upgrades from rebuilding an initramfs nobody boots).
drop=$(pacman -Qq | grep -E '^(linux-aarch64|linux-firmware(-.*)?|mkinitcpio(-busybox)?|uboot-.*)$' || true)
if [ -n "$drop" ]; then
  log "removing kernel and firmware packages: $(echo $drop)"
  # shellcheck disable=SC2086
  pacman -Rns --noconfirm $drop || pacman -Rdd --noconfirm $drop
fi

# 4. Upgrade everything, then install the base session (one transaction: no partial upgrade).
mapfile -t want < <(sed 's/#.*//' "$S/packages.txt" | awk 'NF { print $1 }')
log "refreshing package databases"
wait_pacman_lock
pacman -Sy --noconfirm
# Omarchy's own keyring package with it, as upstream installs it first (its keys signed locally below).
keyrings=()
pacman -Si omarchy/omarchy-keyring >/dev/null 2>&1 && keyrings+=(omarchy/omarchy-keyring)
pacman -S --needed --noconfirm archlinuxarm-keyring "${keyrings[@]}"
[ "${#keyrings[@]}" -eq 0 ] || pacman-key --populate omarchy >/dev/null
# Sort the wanted names against ONE listing of the repositories' package and group names: a
# pacman -Si (and -Sg) per name read every sync database each time, about 0.9 s a run on the tablet,
# about 30 s per install (measured 2026-12-27, docs/install-speed.md). -Si and -Slq both match names
# exactly (no provides), so the sorting is the same.
sort_wanted() {
  local p names
  names=$(pacman -Slq 2>/dev/null; pacman -Sg 2>/dev/null | awk '{ print $1 }')
  for p in "${want[@]}"; do
    if grep -qxF -- "$p" <<< "$names"; then
      # An update: a listed package another installed package provides was replaced on purpose
      # (apps/defaults installs Omarchy's ttf-jetbrains-mono-nerd-basic, which provides and conflicts
      # with ttf-jetbrains-mono-nerd). Asking for the listed one again made pacman ask to remove the
      # installed one, --noconfirm said no, and every light-mode update failed here.
      # pacman -Q NAME also answers with an installed provider of NAME (and its own name), so compare.
      if [ "$(pacman -Q "$p" 2>/dev/null | cut -d' ' -f1)" != "$p" ] && pacman -T "$p" >/dev/null 2>&1; then
        kept+=("$p"); continue
      fi
      avail+=("$p")
    else
      missing+=("$p")
    fi
  done
}
avail=()
missing=()
kept=()
sort_wanted
printf '%s\n' "${missing[@]+"${missing[@]}"}" > /var/lib/omarkable/missing-packages
if [ "${#missing[@]}" -gt 0 ]; then log "not in the Arch Linux ARM repos, skipped: ${missing[*]}"; fi
if [ "${#kept[@]}" -gt 0 ]; then log "provided by other installed packages, kept as they are: ${kept[*]}"; fi
log "upgrading and installing ${#avail[@]} packages"
# sway's package gives /usr/bin/sway a file capability (realtime priority); the reMarkable's /home
# refuses it in this root, so pacman prints "Failed to set capabilities on file 'usr/bin/sway':
# Operation not supported" and "error: command failed to execute correctly". Said before it shows.
if ! pacman -Q sway >/dev/null 2>&1; then
  log "note: sway's package will print \"Failed to set capabilities ... error: command failed to execute correctly\": harmless here (the tablet's filesystem has no file capabilities in this root; sway runs without realtime priority)"
fi
pacman -Su --needed --noconfirm "${avail[@]}"

# 4b. wvkbd (touch keyboard) is not in the Arch Linux ARM repos: omarkable's prebuilt package of it
# (below), else build the pinned release from source into /usr/local, then remove the build tools
# again. Optional: a failure only warns.
# $S/wvkbd/build-wvkbd.sh builds wvkbd's own layout (wvkbd-mobintl, the keyboard by default) and
# omarkable's (wvkbd-omarkable, the developer switch osk-layout: rootfs/wvkbd) from the same tarball;
# wvkbd-omarkable is built again when its three layout files changed (their sha256 kept beside it).
# Both are built with omarkable's TEMPORARY patches for the pinned version (rootfs/wvkbd/patches/
# <version>, owner-approved; none for another version), whose list goes to WVKBD_PATCHES for
# omarkable-osk; a changed patch builds both again too.
WVKBD_VER=0.21.1
WVKBD_SHA256=b49506ef1f03247bbd62347c4a50c9312ac1205f1015dd0babbcaaac37ed5c12
WVKBD_STAMP=/usr/local/lib/omarkable/wvkbd-omarkable.sha256
WVKBD_PATCHES=/usr/local/lib/omarkable/wvkbd-patches
wvkbd_layout_sha() {
  cat "$S/wvkbd/layout.omarkable.h" "$S/wvkbd/keymap.omarkable.h" "$S/wvkbd/config.omarkable.h" \
    "$S/wvkbd/patches/$WVKBD_VER"/*.patch 2>/dev/null | sha256sum | cut -d' ' -f1
}
build_wvkbd() {
  local tools=(gcc make pkgconf wayland-protocols patch) added=() t src=/tmp/omk-wvkbd
  for t in "${tools[@]}"; do pacman -Q "$t" >/dev/null 2>&1 || added+=("$t"); done
  [ "${#added[@]}" -eq 0 ] || pacman -S --needed --noconfirm --asdeps "${added[@]}" || return 1
  rm -rf "$src" && mkdir -p "$src"
  curl -fsSL -o "$src/w.tar.gz" "https://github.com/jjsullivan5196/wvkbd/archive/refs/tags/v$WVKBD_VER.tar.gz" &&
    WVKBD_VER=$WVKBD_VER WVKBD_SHA256=$WVKBD_SHA256 bash "$S/wvkbd/build-wvkbd.sh" "$src/w.tar.gz" "$src/out" &&
    install -m 0755 "$src/out/wvkbd-mobintl" /usr/local/bin/wvkbd-mobintl &&
    install -m 0755 "$src/out/wvkbd-omarkable" /usr/local/bin/wvkbd-omarkable &&
    install -D -m 0644 "$src/out/wvkbd-patches" "$WVKBD_PATCHES" &&
    install -D -m 0644 /dev/null "$WVKBD_STAMP" && wvkbd_layout_sha > "$WVKBD_STAMP"
  local rc=$?
  rm -rf "$src"
  [ "${#added[@]}" -eq 0 ] || pacman -Rns --noconfirm "${added[@]}" >/dev/null || true
  return "$rc"
}
if ! command -v wvkbd-mobintl >/dev/null 2>&1 || ! command -v wvkbd-omarkable >/dev/null 2>&1 ||
   [ "$(cat "$WVKBD_STAMP" 2>/dev/null)" != "$(wvkbd_layout_sha)" ]; then
  # omarkable's prebuilt package of exactly this build first (rootfs/bin/omarkable-wvkbd-pkg, the one
  # the update path installs: sha256-pinned, no compiler); built from source when it cannot be had
  # or no longer matches the layout files and patches here
  if [ -f "$S/bin/omarkable-wvkbd-pkg" ] && bash "$S/bin/omarkable-wvkbd-pkg" apply >/dev/null &&
     command -v wvkbd-omarkable >/dev/null 2>&1 && [ "$(cat "$WVKBD_STAMP" 2>/dev/null)" = "$(wvkbd_layout_sha)" ]; then
    log "wvkbd $WVKBD_VER: omarkable's prebuilt package (wvkbd-mobintl and wvkbd-omarkable)"
  else
    log "building wvkbd $WVKBD_VER from source (not packaged for aarch64): wvkbd-mobintl and wvkbd-omarkable"
    build_wvkbd || log "warning: wvkbd build failed; the on-screen keyboard is unavailable"
  fi
fi
# Drop the downloaded packages. 'pacman -Scc --noconfirm' keeps them all: that prompt defaults to no.
yes | pacman -Scc >/dev/null 2>&1 || true
else
  log "configs only: no pacman"
fi

# dbus and GTK want a machine id (no systemd boots this root, so nothing else makes one).
[ -s /etc/machine-id ] || systemd-machine-id-setup >/dev/null 2>&1 || dbus-uuidgen > /etc/machine-id

# 4c. Locale: en_US.UTF-8 like Omarchy's default install (waybar's clock and other C++ programs
# reject an unknown locale name). C.UTF-8 stays the fallback if generating it fails.
if ! locale -a 2>/dev/null | grep -qix 'en_us.utf8'; then
  sed -i 's/^#\(en_US.UTF-8 UTF-8\)/\1/' /etc/locale.gen
  grep -q '^en_US.UTF-8 UTF-8' /etc/locale.gen || echo 'en_US.UTF-8 UTF-8' >> /etc/locale.gen
  locale-gen >/dev/null || log "warning: locale-gen failed; the session uses C.UTF-8"
fi
if locale -a 2>/dev/null | grep -qix 'en_us.utf8'; then
  echo 'LANG=en_US.UTF-8' > /etc/locale.conf
else
  echo 'LANG=C.UTF-8' > /etc/locale.conf
fi

# 4d. Host name inside the session: the launcher starts the session in its own UTS namespace named
# omarkable (the stock OS keeps its own); hosts entry so sudo and others resolve it.
echo omarkable > /etc/hostname
grep -q '[[:space:]]omarkable$' /etc/hosts || printf '127.0.1.1        omarkable\n' >> /etc/hosts

# 5. Users: remove ALARM's default user (known password), lock root, add the session user.
if id alarm >/dev/null 2>&1; then userdel -r alarm 2>/dev/null || userdel alarm; fi
# Full mode keeps root's password field "*" (no password login, but sshd accepts keys); "passwd -l"
# would make it "!*", and sshd (no PAM here) then refuses even key logins: the only way in over USB.
is_full_root || passwd -l root >/dev/null
getent group seat >/dev/null || groupadd -r seat
# The stock OS lets group 500 (xochitl) write the front light; the same gid here lets the session
# user change the brightness.
getent group frontlight >/dev/null || groupadd -g 500 frontlight 2>/dev/null || true
if ! id "$U" >/dev/null 2>&1; then
  useradd -m -u "$UID_OMK" -U -s /usr/bin/bash "$U"
fi
usermod -aG wheel,video,input,seat "$U"
getent group frontlight >/dev/null && usermod -aG frontlight "$U"
# systemd's rfkill group owns /dev/rfkill (0664): the session user moves the Bluetooth switch from the
# bar's panel and the Omarchy menu (upstream's omarchy-bluetooth-power; on Omarchy logind's uaccess
# gives a seat user that, and omarkable's session has no logind seat).
getent group rfkill >/dev/null && usermod -aG rfkill "$U"
# The session user's password is the PIN's hash once the first-run wizard set one (omarkable-firstrun-root
# `chpasswd -e`; sudo then asks for it: /etc/sudoers.d/20-omarkable-firstrun, after 10-omarkable). This
# step runs on every install AND every configs-only re-apply (each `omarkable update`, each dev-loop
# sync), so it must never lock a set PIN: an older build's `passwd -l` here turned the hash into
# "!$6$...", and with the PIN rule in place no password opened sudo any more. Lock only a password that
# was never set (an empty field: a login without a password); "!" or "*" is already no login. A PIN hash
# an older build locked that way is unlocked again while the PIN rule asks for it.
# Names: a booted full-mode root resolves through systemd-resolved's stub (127.0.0.53), which follows
# the network the tablet is on. A plain copy of resolved's uplink list in /etc/resolv.conf (the
# installer's chroot copy, left behind by an install from a base image) names the name servers of the
# network the tablet was installed on; programs that read the file themselves (rmapi, every static Go
# program) then fail on any other network: "dial tcp: lookup ...: i/o timeout" off the owner's home
# Wi-Fi on 2026-12-29 while the browser worked. Only a copy carrying resolved's own header is
# replaced, and only while resolved's stub exists (the booted root, never an install chroot).
resolv_stub_link() { # ETC-DIR STUB-FILE
  [ -e "$2" ] && [ -f "$1/resolv.conf" ] && [ ! -L "$1/resolv.conf" ] || return 0
  grep -q 'man:systemd-resolved' "$1/resolv.conf" || return 0
  ln -sfn ../run/systemd/resolve/stub-resolv.conf "$1/.resolv.conf.omk" && mv -f "$1/.resolv.conf.omk" "$1/resolv.conf" \
    && echo "resolv.conf: a stale copy of another network's name servers replaced by systemd-resolved's stub"
}
is_full_root && resolv_stub_link /etc /run/systemd/resolve/stub-resolv.conf

session_user_password() { # USER SHADOW PIN-RULE
  local pw
  pw=$(awk -F: -v u="$1" '$1 == u { print $2; exit }' "$2")
  case $pw in
    '') passwd -l "$1" >/dev/null ;;
    '!$'*) if [ -f "$3" ]; then usermod -U "$1" >/dev/null && echo "setup-chroot: $1's PIN works for sudo again (an older update had locked it)"; fi ;;
  esac
  return 0
}
session_user_password "$U" /etc/shadow /etc/sudoers.d/20-omarkable-firstrun
# v0: passwordless sudo for the session user; the first-run wizard (PIN) replaces this file.
install -m 0440 /dev/stdin /etc/sudoers.d/10-omarkable <<'EOF'
# omarkable v0: the session user may run anything as root without a password.
# The first-run wizard replaces this with a PIN-protected rule.
omk ALL=(ALL:ALL) NOPASSWD: ALL
EOF
# The Settings screen's root helper (fixed keys and values, Wi-Fi, power-off request) without the
# PIN; sorts after the first-run wizard's 20-omarkable-firstrun, so it wins for this one command.
install -m 0440 /dev/stdin /etc/sudoers.d/30-omarkable-settings <<'EOF'
# omarkable Settings screen (omarkable-grid settings): its root helper needs no PIN.
omk ALL=(root) NOPASSWD: /usr/local/bin/omarkable-settings-root, /usr/local/share/omarkable/bin/omarkable-settings-root
EOF
# Updates (omarkable-update): the session user may CHECK for one without the PIN (the bar's daily
# check and the update menu's Check row); installing, rolling back and packages still ask for it.
install -m 0440 /dev/stdin /etc/sudoers.d/31-omarkable-update <<'EOF'
omk ALL=(root) NOPASSWD: /usr/local/bin/omarkable-update check, /usr/local/bin/omarkable-update check --quiet --auto
EOF

# 6. System-wide e-ink defaults (ours, replaced on every install).
install -D -m 0644 "$S/config/fontconfig/local.conf" /etc/fonts/local.conf
# omarkable's icon font: omarkable's mark at U+100000, family "omarkable", which the Omarchy menu's
# Update > omarkable row names in iconFont the way upstream's Omarchy row names its own logo font
# (tools/make-icon-font.py). fc-cache so the shell finds it at its next start without a full rescan.
install -D -m 0644 "$S/fonts/omarkable.ttf" /usr/share/fonts/omarkable/omarkable.ttf
command -v fc-cache >/dev/null && { fc-cache -s /usr/share/fonts/omarkable >/dev/null 2>&1 || true; }
install -D -m 0644 "$S/config/gtk-3.0/settings.ini" /etc/gtk-3.0/settings.ini
# zathura (out of the default set, kept where it is installed): a white page surround and black on
# white bars instead of its near-black defaults; a user's ~/.config/zathura/zathurarc comes after it.
install -D -m 0644 "$S/config/zathura/zathurarc" /etc/zathurarc
# tmux: hooks that source the theme's light tmux lines after the user's ~/.config/tmux/tmux.conf
# (upstream's, whose label and selection are black on dark blue on the e-ink palette; omarkable-theme).
install -D -m 0644 "$S/config/tmux/tmux.conf" /etc/tmux.conf
install -D -m 0644 "$S/config/profile.d/omarkable.sh" /etc/profile.d/omarkable.sh
# Palm rejection: the pen and the touch screen in one libinput device group (docs/pen.md). Used by
# the booted root's own udev (full mode); light mode runs the stock OS's udev, which never reads it.
install -D -m 0644 "$S/config/udev/91-omarkable-pen-touch.rules" /etc/udev/rules.d/91-omarkable-pen-touch.rules
# The default terminal for xdg-terminal-exec (the Omarchy menu's install, remove and setup rows open
# their terminal through it): foot. A user's ~/.config/xdg-terminals.list (Omarchy's Setup >
# Defaults > Terminal writes one) comes first.
printf 'foot.desktop\n' | install -D -m 0644 /dev/stdin /etc/xdg/xdg-terminals.list
# sudo's own mode for its drop-in directory (a copied overlay can leave 0755; pacman then warns).
[ -d /etc/sudoers.d ] && chmod 0750 /etc/sudoers.d
# 6b. Identity: omarkable runs Arch Linux ARM and Omarchy's software but is neither. /etc/os-release
# says omarkable (ID_LIKE=arch); /usr/lib/os-release stays Arch Linux ARM's (package filesystem). The
# pacman hook puts this file back after omarchy-settings copies Omarchy's over it. omarkable-version
# writes it from $S/os-release plus the version in $S/VERSION (VERSION, VERSION_ID, BUILD_ID), only
# when it differs. (No cmp: diffutils is not in the full-mode slot.)
if [ -f "$S/os-release" ]; then
  sh "$S/bin/omarkable-version" --write-os-release || log "warning: /etc/os-release not written"
fi
install -D -m 0644 "$S/config/pacman/zz-omarkable-os-release.hook" /etc/pacman.d/hooks/zz-omarkable-os-release.hook
# Omarchy's backgrounds converted for the panel ahead of time after the picture package changes
# (omarkable-theme backgrounds kick: a detached prebuild as the session user; docs/rootfs.md "Backgrounds").
install -D -m 0644 "$S/config/pacman/zz-omarkable-backgrounds.hook" /etc/pacman.d/hooks/zz-omarkable-backgrounds.hook
# Folio's TEMPORARY touch patch (omacom/folio#660): after folio changes, omarkable-folio-patch re-checks
# it (drops it once folio is newer or carries the fix; docs/app-integration.md, the Folio row).
install -D -m 0644 "$S/config/pacman/zz-omarkable-folio-patch.hook" /etc/pacman.d/hooks/zz-omarkable-folio-patch.hook
# Omarchy's own boot hooks rebuild an initramfs and boot images for Omarchy's bootloaders after
# upgrades. omarkable boots reMarkable's kernel from the stock fitImage (full mode) or none at all
# (light mode): switch them off with /dev/null links of the same name (pacman's documented override).
for h in 90-omarchy-boot-splash.hook 91-omarchy-initcpio-rebuild.hook; do
  [ "$(readlink "/etc/pacman.d/hooks/$h" 2>/dev/null)" = /dev/null ] || ln -sfn /dev/null "/etc/pacman.d/hooks/$h"
done
# 6c. Time zone: OMK_TIMEZONE from state/session.conf (the full-mode installer records the stock OS's
# zone there when it can read one), else America/New_York until the first-run wizard asks.
# A missing session.conf is fine (no recorded zone): never let the read fail the script under pipefail.
tz=$( { sed -n 's/^[[:space:]]*OMK_TIMEZONE=["'"'"']\{0,1\}\([A-Za-z0-9_+\/-]*\).*/\1/p' /var/lib/omarkable/state/session.conf 2>/dev/null || true; } | tail -n 1)
tz=${tz:-America/New_York}
case $tz in /* | *..*) tz=America/New_York ;; esac
if [ -f "/usr/share/zoneinfo/$tz" ]; then
  [ "$(readlink /etc/localtime 2>/dev/null)" = "../usr/share/zoneinfo/$tz" ] || ln -sfn "../usr/share/zoneinfo/$tz" /etc/localtime
else
  log "warning: time zone $tz is not in /usr/share/zoneinfo; /etc/localtime unchanged"
fi
# Per-session output and input settings, rewritten by the launcher before sway starts.
[ -e /etc/omarkable/session.conf ] || install -D -m 0644 /dev/null /etc/omarkable/session.conf
# Autostart snippets from apps (sway syntax); the placeholder keeps the glob from matching nothing.
install -D -m 0644 "$S/config/sway/autostart.d/00-readme.conf" /etc/omarkable/autostart.d/00-readme.conf
for f in "$S"/bin/*; do ln -sfn "$f" "/usr/local/bin/$(basename "$f")"; done
# share/lib's Python modules (the grid's UI, which the small omarkable-grid client imports) compiled to
# bytecode here, as root: the session user cannot write in the share, and an uncompiled module is
# compiled again at every import (0.25 s for the grid's on an A55 core, more on battery).
if [ -d "$S/lib" ] && command -v python3 >/dev/null 2>&1; then
  python3 -m compileall -q "$S/lib" >/dev/null || log "warning: python3 -m compileall $S/lib failed (the grid compiles at each start)"
  # The lock screen's UI is a script, which Python never caches: share/lib's runner keeps its bytecode
  # (a checked-hash .pyc, used only while it matches the script's source) for omarkable-lock.
  if [ -f "$S/lib/omarkable_pyrun.py" ]; then
    python3 -I "$S/lib/omarkable_pyrun.py" --compile "$S/bin/omarkable-firstrun-ui" >/dev/null ||
      log "warning: compiling omarkable-firstrun-ui failed (the lock screen compiles it at each start)"
  fi
fi
# Shims for upstream commands that need a stand-in in this session (hyprctl on sway, systemd-cat
# without journald); each runs the real command where that one works.
for f in "$S"/shims/*; do [ -f "$f" ] && ln -sfn "$f" "/usr/local/bin/$(basename "$f")"; done
# Links to helpers and shims that are gone from the payload.
for l in /usr/local/bin/*; do
  [ -L "$l" ] && [ ! -e "$l" ] && case "$(readlink "$l")" in "$S"/*) rm -f "$l" ;; esac
done
# Desktop entries for the launcher (fuzzel): omarkable's own, plus NoDisplay overrides that hide
# package entries which are noise here (same name in /usr/local/share wins over /usr/share).
mkdir -p /usr/local/share/applications
for f in /usr/local/share/applications/*.desktop; do
  [ -e "$f" ] && grep -q '^X-omarkable=true' "$f" && rm -f "$f"
done
for f in "$S"/applications/*.desktop; do
  [ -f "$f" ] && { cat "$f"; echo "X-omarkable=true"; } > "/usr/local/share/applications/$(basename "$f")"
done
# Light-mode state (the stock side's state/) is bind-mounted here by omk-chroot; in full mode it is
# a plain directory with the same file names.
mkdir -p /var/lib/omarkable/state
# Booted (full) mode: the session as a system service. Installed, not enabled: light mode never
# boots this root; the full-mode installer enables it.
install -D -m 0644 "$S/systemd/omarkable-session.service" /usr/lib/systemd/system/omarkable-session.service

# 7. The user's own config files include ours; created once, never overwritten.
user_file() { # dst, content on stdin
  if [ -e "$1" ]; then cat > /dev/null; return 0; fi
  install -D -o "$U" -g "$U" -m 0644 /dev/stdin "$1"
}
H=/home/$U
user_file "$H/.config/sway/config" <<EOF
# Your sway settings. omarkable's defaults (Omarchy-style bindings, e-ink theme) come first;
# add or override below. Defaults: $S/config/sway/config
include $S/config/sway/config
EOF
user_file "$H/.config/foot/foot.ini" <<EOF
# Your foot settings; omarkable's e-ink defaults are included first.
[main]
include=$S/config/foot/foot.ini
EOF
chown -R "$U:$U" "$H/.config"
# The e-ink theme's terminal colors, included by our foot.ini (omarkable-theme rewrites the file).
user_file "$H/.local/state/omarkable/theme/foot.ini" <<EOF
# omarkable-theme writes the current theme's terminal colors here.
EOF
chown "$U:$U" "$H/.local" "$H/.local/state" "$H/.local/state/omarkable" "$H/.local/state/omarkable/theme"
mkdir -p "$H/Pictures" && chown "$U:$U" "$H/Pictures"

fc-cache -s >/dev/null 2>&1 || true
date '+%F %T' > /var/lib/omarkable/setup-ok
log "chroot setup done"
