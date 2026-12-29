#!/usr/bin/bash
# apps/defaults/brave-setup.sh: upstream Omarchy's own Brave setup, plus omarkable's flags for a GPU-less
# 2 GB e-ink tablet. Runs INSIDE the root as root (apps/defaults/install.sh, step 5h); safe to run again.
#
# Brave is Omarchy's own brave-bin from the [omarchy] repository, installed from omarkable's default list, so
# upstream's `omarchy-install-browser brave` never runs. This runs that installer's Brave steps in its order,
# through upstream's own helpers and commands as they ship, without the package add (already done):
#   1. the managed policy directory /etc/brave/policies/managed: browser_policy_setup_dir from
#      $OMARCHY_PATH/install/helpers/browser-policy.sh (omarchy.json; Memory Saver at 8 GiB of RAM or less;
#      recommended/omarchy.json)
#   2. the flags file ~/.config/brave-flags.conf (copy_chromium_flags): upstream's config/chromium-flags.conf
#      when the file is missing (a file the user has stays his), then omarchy-install-chromium-copy-url,
#      omarchy-install-chromium-ytdlp, omarchy-install-video-decode and omarchy-install-camera as the user;
#      then omarkable's flags below, each appended once when missing
#   3. the system title bar for a Brave profile that does not exist yet (seed_system_title_bar)
#   4. the Widevine link (link_widevine_cdm), skipped when no CDM is installed: no package ships one for aarch64
#   5. the theme's color in color.json (omarchy-theme-set-browser): upstream's helper reads it from the user's
#      current theme and upstream's privileged half, omarchy-theme-set-browser-policy, writes it (root here, so
#      no sudo). Every theme switch repeats this: omarchy-theme-set runs omarchy-theme-set-browser.
#   6. omarchy-lifecycle-dispatch post-install brave, as the user (a no-op on omarkable's platform)
# device/tests/test-app-defaults.py (BraveIntegration) checks upstream's step list against this file.
# Then omarkable's own step:
#   7. the 1Password extension, ready the first time Brave opens (owner, 2026-12-29: downloading it in Brave
#      takes a long time on the tablet). Its CRX comes from Google's Chrome Web Store update service at install
#      time (never shipped: packages/proprietary.txt), is checked as Chromium checks a CRX (crx3-verify.py:
#      the 1Password id, its developer signature and the Web Store's publisher signature), and is offered to
#      Brave through an external-extensions file, so Brave installs it from the local file at its first start
#      (about 7 s on the tablet instead of minutes of download) as a normal extension the user can remove
#      (removed, it stays removed). A profile that already has the extension, and no file of ours yet (the
#      user installed it himself), keeps its Brave as it is: nothing is written. Without a download (configs
#      only, the image's leave-out, offline) the file names the Web Store's update URL instead, so Brave fetches
#      it itself; the next full run puts the local CRX in. The file is never removed once written: Brave would
#      uninstall an extension its external provider no longer lists.
#
# Environment: OMK_USER (omk), OMARCHY_PATH (/usr/share/omarchy), OMK_DRY_RUN=1 (print the plan, change nothing),
# OMK_APP_CONFIGS_ONLY=1 (no download), OMK_LEAVE_OUT (names of packages/proprietary.txt an image leaves out)
# Test hooks: OMK_BRAVE_AS_CALLER=1 (the user steps run as the caller, in the caller's HOME, without root;
# then also OMK_BRAVE_EXT_ROOT, a scratch root for step 7's system paths, and OMK_CRX_PUBLISHER_SHA256);
# OMARCHY_OPT_PATH (upstream's own: where brave-bin and WidevineCdm live, default /opt)
set -euo pipefail
HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)

U=${OMK_USER:-omk}
OP=${OMARCHY_PATH:-/usr/share/omarchy}
# upstream's helpers read it under set -u (browser-policy.sh's default policy files); install.sh has no session env
export OMARCHY_PATH="$OP"
DRY=${OMK_DRY_RUN:-0}
OPT=${OMARCHY_OPT_PATH:-/opt}
POLICY_DIR=/etc/brave/policies/managed
# omarkable's flags: no GPU (none Brave can use), at most two renderer processes for 2 GB of RAM, and no
# smooth scrolling or window animations (every frame is an e-ink refresh). /usr/local/bin/brave passes them
# too; here they also reach a Brave started past the wrapper.
OMK_FLAGS="--disable-gpu --renderer-process-limit=2 --disable-smooth-scrolling --wm-window-animations-disabled"
OMK_NOTE="# omarkable: no GPU, 2 GB of RAM, e-ink (apps/defaults/brave-setup.sh adds these lines when missing)"

log() { printf 'omarkable-brave: %s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }

if [ "${OMK_BRAVE_AS_CALLER:-0}" = 1 ]; then
  UH=$HOME
  as_user() { env HOME="$UH" OMARCHY_PATH="$OP" "$@"; }
else
  [ "$(id -u)" = 0 ] || die "run as root (apps/defaults/install.sh does)"
  UH=/home/$U
  as_user() { setpriv --reuid="$U" --regid="$U" --init-groups -- env -i HOME="$UH" USER="$U" LOGNAME="$U" \
    PATH=/usr/local/bin:/usr/bin LANG=C.UTF-8 OMARCHY_PATH="$OP" "$@"; }
fi

BP=$OP/install/helpers/browser-policy.sh
[ -f "$BP" ] || { log "no $BP (Omarchy is not installed): skipped"; exit 0; }
[ -d "$OPT/brave-bin" ] || { log "Brave is not installed ($OPT/brave-bin): skipped"; exit 0; }
CONF=$UH/.config/brave-flags.conf
PREFS=$UH/.config/BraveSoftware/Brave-Browser/Default/Preferences
THEME=$UH/.local/state/omarchy/current/theme/chromium.theme

if [ "$DRY" = 1 ]; then
  log "dry run: would set Brave up as omarchy-install-browser brave does: $POLICY_DIR, $CONF (upstream's flags and omarkable's), a new profile's title bar, the theme color; the 1Password extension ready at Brave's first start (/usr/share/chromium/extensions)"
  exit 0
fi

# shellcheck source=/dev/null
source "$BP"

# 1. setup_chromium_policy_directory
browser_policy_setup_dir "$POLICY_DIR"
log "policy directory $POLICY_DIR set up (upstream's browser_policy_setup_dir)"

# 2. copy_chromium_flags, then omarkable's flags
if [ ! -f "$CONF" ]; then
  as_user mkdir -p "$UH/.config"
  as_user cp -f "$OP/config/chromium-flags.conf" "$CONF"
  log "flags: $CONF from upstream's config/chromium-flags.conf"
fi
for c in omarchy-install-chromium-copy-url omarchy-install-chromium-ytdlp omarchy-install-video-decode omarchy-install-camera; do
  as_user "$c" || log "warning: $c failed"
done
add_line() { # line: append it, starting a new line first when the file does not end in one (as upstream's append_line)
  # shellcheck disable=SC2016
  as_user sh -c 'if [ -s "$2" ] && [ -n "$(tail -c 1 "$2")" ]; then echo >> "$2"; fi; printf "%s\n" "$1" >> "$2"' sh "$1" "$CONF"
}
noted=0
for f in $OMK_FLAGS; do
  grep -qxF -- "$f" "$CONF" && continue
  if [ "$noted" = 0 ] && ! grep -qxF -- "$OMK_NOTE" "$CONF"; then add_line "$OMK_NOTE"; fi
  noted=1
  add_line "$f"
  log "flags: added $f"
done

# 3. seed_system_title_bar BraveSoftware/Brave-Browser (only a profile that does not exist yet)
if [ ! -e "$PREFS" ]; then
  as_user mkdir -p "$(dirname "$PREFS")"
  # shellcheck disable=SC2016
  as_user sh -c 'printf "%s\n" "$1" > "$2"' sh '{"browser":{"custom_chrome_frame":false}}' "$PREFS"
  log "title bar: a new profile starts on the system title bar"
fi

# 4. link_widevine_cdm brave-bin
cdm=$OPT/WidevineCdm/chromium
if [ -d "$cdm" ] && [ ! -e "$OPT/brave-bin/WidevineCdm" ]; then
  ln -sfn "$cdm" "$OPT/brave-bin/WidevineCdm"
  log "widevine: linked $OPT/brave-bin/WidevineCdm"
elif [ ! -d "$cdm" ]; then
  log "widevine: no Widevine CDM in $cdm (no package ships one for aarch64): skipped"
fi

# 5. omarchy-theme-set-browser: the color from the user's current theme, written by the privileged half
hex=$BROWSER_POLICY_DEFAULT_COLOR
if [ -f "$THEME" ]; then hex=$(browser_policy_theme_hex "$(cat "$THEME")"); fi
if omarchy-theme-set-browser-policy "${hex#\#}" < /dev/null; then log "theme color: $hex"
else log "warning: omarchy-theme-set-browser-policy ${hex#\#} failed"; fi

# 6. the platform's post-install hook
as_user omarchy-lifecycle-dispatch post-install brave || log "warning: omarchy-lifecycle-dispatch post-install brave failed"
log "Brave set up as omarchy-install-browser brave does, with omarkable's flags"

# 7. the 1Password extension from a local, verified CRX (see the header)
XR=''
if [ "${OMK_BRAVE_AS_CALLER:-0}" = 1 ]; then
  # the test mode never writes the system paths: only into the scratch root it names
  [ -n "${OMK_BRAVE_EXT_ROOT:-}" ] || { log "1password extension: test mode without OMK_BRAVE_EXT_ROOT: skipped"; exit 0; }
  XR=$OMK_BRAVE_EXT_ROOT
else
  unset OMK_CRX_PUBLISHER_SHA256
fi
EXT_ID=aeblfdkhhhdcdjpifhhbdiojplfjncoa   # 1Password's Chrome Web Store id (support.1password.com, the store page)
EXT_DIR=$XR/usr/share/chromium/extensions # Brave reads external-extension files here (the path is in its binary)
CRX_DIR=$XR/usr/local/lib/omarkable/brave-extensions
CRX=$CRX_DIR/$EXT_ID.crx
EXT_JSON=$EXT_DIR/$EXT_ID.json
WEBSTORE=https://clients2.google.com/service/update2/crx
# A run stopped mid-download or mid-write (a killed install, Ctrl+C) leaves no partial CRX (18 MB on the
# small system slot) or half-written file in the system paths.
ext_cleanup() { rm -f "$CRX.omk-dl" "$EXT_JSON.omk-new" 2>/dev/null || true; }
trap ext_cleanup EXIT
trap 'ext_cleanup; trap - EXIT; exit 129' HUP
trap 'ext_cleanup; trap - EXIT; exit 130' INT
trap 'ext_cleanup; trap - EXIT; exit 143' TERM
write_json() { # TEXT: the external-extensions file, atomically, root's and readable
  mkdir -p "$EXT_DIR" && chmod 0755 "$EXT_DIR"
  printf '%s\n' "$1" > "$EXT_JSON.omk-new" && chmod 0644 "$EXT_JSON.omk-new" && mv -f "$EXT_JSON.omk-new" "$EXT_JSON"
}
ext_fetch() { # download the CRX from the Web Store, verify it, install it; print its version
  local maj tmp out
  maj=$(timeout 30 "$OPT/brave-bin/brave" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 | cut -d. -f1) || maj=''
  case $maj in '' | *[!0-9]*) maj=159 ;; esac
  mkdir -p "$CRX_DIR" && chmod 0755 "$CRX_DIR"
  tmp=$CRX.omk-dl
  rm -f "$tmp"
  if ! curl -fsSL --retry 3 --retry-all-errors --connect-timeout 20 --max-time 1800 -o "$tmp" \
      "$WEBSTORE?response=redirect&os=linux&arch=arm64&os_arch=aarch64&prod=chromiumcrx&prodchannel=stable&prodversion=$maj.0.0.0&acceptformat=crx3&x=id%3D$EXT_ID%26installsource%3Dondemand%26uc"; then
    rm -f "$tmp"; log "1password extension: the download from the Chrome Web Store failed"; return 1
  fi
  if ! out=$(python3 "$HERE/crx3-verify.py" "$tmp" "$EXT_ID"); then
    rm -f "$tmp"; log "1password extension: the downloaded CRX failed its check, not used"; return 1
  fi
  chmod 0644 "$tmp" && mv -f "$tmp" "$CRX" || { rm -f "$tmp"; log "1password extension: could not put the CRX in place"; return 1; }
  printf '%s\n' "${out#* }"
}
has_ext() { # the session user's Brave profiles (any of them) already hold the extension
  local d
  for d in "$UH"/.config/BraveSoftware/Brave-Browser/*/Extensions/"$EXT_ID"; do [ -d "$d" ] && return 0; done
  return 1
}
leave=0
for n in ${OMK_LEAVE_OUT:-}; do [ "$n" = "$EXT_ID.crx" ] && leave=1; done
if [ ! -e "$EXT_JSON" ] && has_ext; then
  log "1password extension: the user's Brave already has it (installed by him): his Brave stays as it is"
elif grep -qF "\"external_crx\": \"${CRX#"$XR"}\"" "$EXT_JSON" 2>/dev/null && [ -f "$CRX" ]; then
  log "1password extension: Brave installs it from $CRX (kept)"
elif [ "$leave" = 1 ] || [ "${OMK_APP_CONFIGS_ONLY:-0}" = 1 ] || ! ver=$(ext_fetch); then
  [ "$leave" = 1 ] && log "1password extension: left out of this image (installed on the tablet by omarkable-left-out)"
  [ "${OMK_APP_CONFIGS_ONLY:-0}" = 1 ] && log "configs only: skipped the 1password extension download (run apps/defaults/install.sh as root, online, for it)"
  if [ ! -e "$EXT_JSON" ]; then
    write_json "{\"external_update_url\": \"$WEBSTORE\"}"
    log "1password extension: Brave fetches it from the Chrome Web Store at its next start ($EXT_JSON)"
  fi
else
  write_json "{\"external_crx\": \"${CRX#"$XR"}\", \"external_version\": \"$ver\"}"
  log "1password extension $ver: verified, Brave installs it from $CRX at its next start"
fi
