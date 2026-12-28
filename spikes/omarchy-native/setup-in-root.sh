#!/usr/bin/bash
# Runs INSIDE the spike root as root (spike-chroot.sh run /usr/bin/bash /root/spike/setup-in-root.sh).
# Turns a stock Arch Linux ARM root into upstream Omarchy's aarch64 package set, using upstream's
# own pacman configuration for aarch64 (copied from the pinned submodule into /root/spike/):
# [omarchy] first, then Omarchy's Arch Linux ARM snapshot mirror. Safe to run again.
set -euo pipefail
S=/root/spike
log() { printf 'spike: %s\n' "$*" >&2; }
trap 'gpgconf --homedir /etc/pacman.d/gnupg --kill all >/dev/null 2>&1 || true' EXIT

# 1. Upstream's aarch64 pacman.conf and mirrorlist, plus the two options reMarkable's kernel
# needs (no Landlock: pacman 7.1's download sandbox fails without them).
if ! cmp -s "$S/pacman-stable.conf" /etc/pacman.conf.omarchy 2>/dev/null; then
  cp /etc/pacman.conf /etc/pacman.conf.alarm-orig 2>/dev/null || true
  cp "$S/pacman-stable.conf" /etc/pacman.conf.omarchy
fi
sed 's/^\[options\]$/[options]\nDisableSandboxFilesystem\nDisableSandboxSyscalls/' /etc/pacman.conf.omarchy > /etc/pacman.conf
cp "$S/mirrorlist-stable" /etc/pacman.d/mirrorlist

# 2. Keyrings, the way upstream's bin/omarchy-update-keyring does it: Arch Linux ARM's from its
# keyring package (default/pacman/keys/ holds Omarchy's copy of the ALARM build key), and
# Omarchy's packaging key from Omarchy's own Web Key Directory for pkgs@omarchy.org, accepted only
# with the fingerprint pinned upstream, then signed locally.
OMARCHY_KEY=40DFB630FF42BCFFB047046CF0134EE680CAC571
if [ ! -s /etc/pacman.d/gnupg/trustdb.gpg ]; then
  pacman-key --init
  pacman-key --populate archlinuxarm
fi
for k in "$S"/keys/*.asc; do
  fpr=$(basename "$k" .asc)
  pacman-key --list-keys "$fpr" >/dev/null 2>&1 || { pacman-key --add "$k"; pacman-key --lsign-key "$fpr"; }
done
if ! pacman-key --list-keys "$OMARCHY_KEY" >/dev/null 2>&1; then
  g=$(mktemp -d)
  GNUPGHOME=$g gpg --batch --quiet --auto-key-locate clear,nodefault,wkd --locate-external-keys pkgs@omarchy.org
  GNUPGHOME=$g gpg --batch --export "$OMARCHY_KEY" > "$g/omarchy.gpg"
  GNUPGHOME=$g gpgconf --kill all 2>/dev/null || true
  [ -s "$g/omarchy.gpg" ] || { log "Omarchy's key with fingerprint $OMARCHY_KEY not found in its WKD"; exit 1; }
  pacman-key --add "$g/omarchy.gpg"
  rm -rf "$g"
fi
pacman-key --lsign-key "$OMARCHY_KEY" >/dev/null

# 3. The root runs on reMarkable's kernel: drop the Arch Linux ARM kernel, initramfs tools and
# firmware (no initramfs rebuilds on every upgrade).
drop=$(pacman -Qq | grep -E '^(linux-aarch64|linux-firmware(-.*)?|mkinitcpio(-busybox)?|uboot-.*)$' || true)
if [ -n "$drop" ]; then
  log "removing: $(echo $drop)"
  # shellcheck disable=SC2086
  pacman -Rns --noconfirm $drop || pacman -Rdd --noconfirm $drop
fi

# 4. Sync to Omarchy's snapshot (-uu: the snapshot can be older than the tarball), keyrings first.
pacman -Syy --noconfirm
pacman -S --needed --noconfirm archlinuxarm-keyring omarchy-keyring
mapfile -t want < <(grep -v '^#' "$S/packages.txt" | awk 'NF { print $1 }')
avail=(); missing=()
for p in "${want[@]}"; do
  if pacman -Si "$p" >/dev/null 2>&1 || pacman -Sg "$p" >/dev/null 2>&1; then avail+=("$p"); else missing+=("$p"); fi
done
printf '%s\n' "${missing[@]+"${missing[@]}"}" > "$S/missing-packages.txt"
log "${#avail[@]} packages available, ${#missing[@]} missing: ${missing[*]+${missing[*]}}"
log "upgrading and installing"
# --ask=4 answers yes to "remove the conflicting package?" (ALPM_QUESTION_CONFLICT_PKG): the ALARM
# tarball carries ex-vi-compat, which upstream's vi replaces. Upstream pacstraps an empty root and
# never meets this.
pacman -Suu --needed --noconfirm --ask=4 "${avail[@]}"
# Measurement tools, not part of Omarchy's set: waybar for the sway comparison session, and
# wayland-protocols to build the frametime client.
pacman -S --needed --noconfirm waybar wayland-protocols

# 5. A session user created AFTER the packages, so /etc/skel from omarchy-settings is copied in.
[ -s /etc/machine-id ] || systemd-machine-id-setup >/dev/null 2>&1 || dbus-uuidgen > /etc/machine-id
if id alarm >/dev/null 2>&1; then userdel -r alarm 2>/dev/null || userdel alarm; fi
getent group seat >/dev/null || groupadd -r seat
id omk >/dev/null 2>&1 || useradd -m -u 1000 -U -s /usr/bin/bash omk
usermod -aG wheel,video,input,seat omk
passwd -l omk >/dev/null; passwd -l root >/dev/null
pacman -Scc --noconfirm >/dev/null 2>&1 || true
pacman -Q > "$S/installed-packages.txt"
log "done: $(wc -l < "$S/installed-packages.txt") packages installed; $(du -sh / --exclude=/proc --exclude=/sys --exclude=/dev --exclude=/run 2>/dev/null | cut -f1) on disk"
