#!/usr/bin/bash
# apps/defaults/install.sh: omarkable's default app set. Runs INSIDE the chroot as root; safe to run again.
# Adds upstream Omarchy's [omarchy] aarch64 repository (after Arch Linux ARM's), installs default.txt from
# Arch Linux ARM plus the "default" rows of omarchy-repo.txt from [omarchy] (Omarchy itself and Omarchy Shell,
# the session's GUI, Brave and 1Password), and sets the apps up for a GPU-less e-ink session: LazyVim for the
# session user, the GUI apps' CPU-renderer wrappers and launcher entries, upstream's Brave setup (brave-setup.sh)
# (Tailscale's setup: apps/tailscale).
# Environment:
#   OMK_DRY_RUN=1                 print the plan, change nothing
#   OMK_APP_CONFIGS_ONLY=1  configs only: no pacman, no download (an update reruns the installer so)
#   OMK_UPGRADE=1                 run the pacman transaction (pacman -Syu) even when everything is installed
#   OMK_APPS_BRAVE=1, OMK_APPS_1PASSWORD_DESKTOP=1   accepted for older callers; both are in the default set now
#   OMK_APPS_EXTRA="a b"          also install these names (ALARM names, or [omarchy] names from omarchy-repo.txt)
#   OMK_USER=omk                  the session user
# Log: /var/log/omarkable/apps-defaults.log (inside the chroot); installed list: /var/lib/omarkable/apps-defaults.list
set -euo pipefail

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
DRY=${OMK_DRY_RUN:-0}
U=${OMK_USER:-omk}
OMARCHY_KEY=40DFB630FF42BCFFB047046CF0134EE680CAC571
OMARCHY_SERVER='https://pkgs.omarchy.org/stable/$arch'
LOG=/var/log/omarkable/apps-defaults.log
LIST=/var/lib/omarkable/apps-defaults.list
GNUPG=/etc/pacman.d/gnupg

log() { printf 'omarkable-apps: %s\n' "$*" >&2; [ "$DRY" = 1 ] || printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" >> "$LOG" 2>/dev/null || true; }
die() { log "error: $*"; exit 1; }
# Configs only (OMK_APP_CONFIGS_ONLY=1, as device/omk-apply.sh reruns the installer of an app an
# update changed): a package or download step that would run is skipped and logged; files as always.
skip_fetch() { [ "${OMK_APP_CONFIGS_ONLY:-0}" = 1 ] || return 1; log "configs only: skipped $* (run this install.sh as root, online, for it)"; }
# plan "what": in a dry run print it and return 0 (skip the step); otherwise log it and return 1 (do it).
plan() { if [ "$DRY" = 1 ]; then printf 'omarkable-apps: dry run: would %s\n' "$*" >&2; return 0; fi; log "$*"; return 1; }

[ "$(id -u)" = 0 ] || die "run as root inside the chroot"
[ -f /etc/arch-release ] && command -v pacman >/dev/null || die "not an Arch Linux ARM root"
[ "$(uname -m)" = aarch64 ] || die "aarch64 only; machine is $(uname -m)"
[ -f "$HERE/default.txt" ] && [ -f "$HERE/omarchy-repo.txt" ] || die "missing $HERE/default.txt or omarchy-repo.txt"
id "$U" >/dev/null 2>&1 || die "session user $U missing (run rootfs/setup-chroot.sh first)"
[ "$DRY" = 1 ] || mkdir -p /var/log/omarkable /var/lib/omarkable

# pacman-key starts gpg-agent and dirmngr; left running they keep the chroot mounts busy.
cleanup() { gpgconf --homedir "$GNUPG" --kill all >/dev/null 2>&1 || true; [ -z "${TMPD:-}" ] || rm -rf "$TMPD"; }
trap cleanup EXIT

# Copy only when the content differs, so a rerun changes nothing (no diffutils in the base set).
same() { [ -f "$2" ] && [ "$(sha256sum < "$1")" = "$(sha256sum < "$2")" ]; }
put() { # src dst mode
  if same "$1" "$2"; then chmod "$3" "$2"; return 0; fi
  plan "install $2" && return 0
  install -D -m "$3" "$1" "$2.omk-new" && mv -f "$2.omk-new" "$2"
}
as_user() { setpriv --reuid="$U" --regid="$U" --init-groups -- env -i HOME="/home/$U" USER="$U" LOGNAME="$U" \
  PATH=/usr/local/bin:/usr/bin LANG=C.UTF-8 TERM=xterm-256color "$@"; }

# Wait for another pacman (rootfs setup, another app installer) to finish instead of failing.
wait_pacman() {
  local i=0
  while [ -e /var/lib/pacman/db.lck ]; do
    if [ "$i" -ge 600 ]; then die "pacman is locked (/var/lib/pacman/db.lck) for 10 minutes"; fi
    [ "$i" = 0 ] && log "waiting for another pacman to finish"
    sleep 5; i=$((i + 5))
  done
}

# --- 1. what to install ---
names() { sed 's/#.*//' "$1" | awk 'NF { print $1 }'; }
tier() { sed 's/#.*//' "$1" | awk -v t="$2" 'NF && $2 == t { print $1 }'; }
mapfile -t ALARM < <(names "$HERE/default.txt")
mapfile -t OMARCHY < <(tier "$HERE/omarchy-repo.txt" default)
mapfile -t OMARCHY_ALL < <(names "$HERE/omarchy-repo.txt")
extra=${OMK_APPS_EXTRA:-}
in_list() { local x n=$1; shift; for x in "$@"; do [ "$x" = "$n" ] && return 0; done; return 1; }
for n in $extra; do
  if in_list "$n" "${OMARCHY_ALL[@]}"; then OMARCHY+=("$n"); else ALARM+=("$n"); fi
done
# A base image leaves the names of packages/proprietary.txt out (tools/image/build.sh); the tablet
# adds them after its first start (omarkable-left-out runs this installer again, without the list).
if [ -n "${OMK_LEAVE_OUT:-}" ]; then
  keep=()
  for n in "${ALARM[@]}"; do in_list "$n" $OMK_LEAVE_OUT || keep+=("$n"); done
  ALARM=("${keep[@]}"); keep=()
  for n in "${OMARCHY[@]}"; do in_list "$n" $OMK_LEAVE_OUT && log "left out of this image: $n (installed on the tablet)" || keep+=("$n"); done
  OMARCHY=("${keep[@]}")
fi

missing=()
for n in "${ALARM[@]}" "${OMARCHY[@]}"; do pacman -Qq "$n" >/dev/null 2>&1 || missing+=("$n"); done

# --- 2. pacman.conf: download sandbox off (no Landlock on this kernel; rootfs does the same) ---
if ! grep -q '^DisableSandboxFilesystem' /etc/pacman.conf; then
  plan "turn off pacman's download sandbox in /etc/pacman.conf (the kernel has no Landlock)" ||
    sed -i 's/^\[options\]/[options]\nDisableSandboxFilesystem\nDisableSandboxSyscalls/' /etc/pacman.conf
fi

# --- 3. Omarchy's signing key and the [omarchy] repository ---
key_valid() { local k; k=$(gpg --homedir "$GNUPG" --no-permission-warning --batch --with-colons --list-keys "$1" 2>/dev/null) || return 1; [[ $k =~ (^|$'\n')pub:[fu]: ]]; }
if ! key_valid "$OMARCHY_KEY" && ! skip_fetch "importing Omarchy's packaging key (network)"; then
  if ! plan "import Omarchy's packaging key $OMARCHY_KEY (Web Key Directory of pkgs@omarchy.org) and sign it locally"; then
    TMPD=$(mktemp -d /var/tmp/omk-apps.XXXXXX)
    # A private keyring, like upstream: only the pinned fingerprint is exported, so a different key at the
    # WKD makes the export (and the install) fail instead of being trusted.
    if ! GNUPGHOME=$TMPD/gpg bash -c 'mkdir -m 700 "$GNUPGHOME" && gpg --batch --quiet --auto-key-locate clear,nodefault,wkd --locate-external-keys pkgs@omarchy.org >/dev/null'; then
      log "WKD lookup failed; trying keys.openpgp.org"
      GNUPGHOME=$TMPD/gpg gpg --batch --quiet --keyserver hkps://keys.openpgp.org --recv-keys "$OMARCHY_KEY" ||
        die "could not fetch Omarchy's signing key"
    fi
    GNUPGHOME=$TMPD/gpg gpg --batch --export "$OMARCHY_KEY" > "$TMPD/omarchy.gpg"
    GNUPGHOME=$TMPD/gpg gpgconf --kill all >/dev/null 2>&1 || true
    [ -s "$TMPD/omarchy.gpg" ] || die "the fetched key is not $OMARCHY_KEY"
    pacman-key --add "$TMPD/omarchy.gpg" >/dev/null
    pacman-key --lsign-key "$OMARCHY_KEY" >/dev/null
    key_valid "$OMARCHY_KEY" || die "Omarchy's key is still not trusted"
  fi
fi
if ! grep -q '^\[omarchy\]' /etc/pacman.conf; then
  if ! plan "add [omarchy] ($OMARCHY_SERVER) to /etc/pacman.conf after the Arch Linux ARM repos"; then
    cp -p /etc/pacman.conf /etc/pacman.conf.omk-before-omarchy
    cat >> /etc/pacman.conf <<EOF

# omarkable (apps/defaults): upstream Omarchy's package repository. Listed after Arch Linux ARM's repos so
# their builds win for names both carry; omarkable installs only omarchy-repo.txt's names from here.
# To remove: delete these lines, then 'pacman -Rns' the packages 'pacman -Sl omarchy | grep installed' lists.
[omarchy]
Server = $OMARCHY_SERVER
EOF
    missing+=(omarchy-keyring)
  fi
fi

# --- 4. one pacman transaction: refresh, full upgrade, install (no partial upgrades) ---
if [ "${#missing[@]}" -eq 0 ] && [ "${OMK_UPGRADE:-0}" != 1 ]; then
  log "all ${#ALARM[@]} + ${#OMARCHY[@]} packages installed"
elif skip_fetch "pacman -Syu and ${#missing[@]} missing packages: ${missing[*]}"; then
  :
elif ! plan "pacman -Syu and install ${#missing[@]} missing packages: ${missing[*]}"; then
  wait_pacman
  pacman -Sy --noconfirm
  # Sort ALARM and OMARCHY into targets (in the configured repos; [omarchy] rows as omarchy/NAME, from
  # [omarchy] only) and skipped, against one listing of the repos instead of a pacman -Si (and -Sg) per
  # name: each pacman run reads every sync database, about 0.9 s on the tablet, so the loop over about
  # 76 names took most of a minute of every install (measured 2026-12-27, docs/install-speed.md).
  repo_targets() {
    local n names onames
    names=$(pacman -Slq 2>/dev/null; pacman -Sg 2>/dev/null | awk '{ print $1 }')
    onames=$(pacman -Slq omarchy 2>/dev/null)
    for n in ${ALARM[@]+"${ALARM[@]}"}; do
      if grep -qxF -- "$n" <<< "$names"; then targets+=("$n"); else skipped+=("$n"); fi
    done
    for n in ${OMARCHY[@]+"${OMARCHY[@]}"}; do
      if grep -qxF -- "$n" <<< "$onames"; then targets+=("omarchy/$n"); else skipped+=("$n"); fi
    done
  }
  targets=() skipped=()
  repo_targets
  [ "${#skipped[@]}" -eq 0 ] || log "warning: not in the configured repos, skipped: ${skipped[*]}"
  printf '%s\n' "${skipped[@]+"${skipped[@]}"}" > /var/lib/omarkable/apps-defaults.skipped
  # The keyring first, so its keys are populated before the packages they signed are checked.
  pacman -S --needed --noconfirm omarchy/omarchy-keyring
  pacman-key --populate omarchy >/dev/null
  # (Temp files, not <(...): the chroot's fresh devtmpfs has no /dev/fd for external commands.)
  pacman -Qq | sort > /var/lib/omarkable/apps-defaults.before
  # --ask=4 lets pacman replace a conflicting installed package: Omarchy's ttf-jetbrains-mono-nerd-basic
  # replaces the base session's ttf-jetbrains-mono-nerd (same family name, fewer styles).
  pacman -Su --needed --noconfirm --ask=4 "${targets[@]}"
  added=$(pacman -Qq | sort | comm -13 /var/lib/omarkable/apps-defaults.before - | tr '\n' ' ')
  rm -f /var/lib/omarkable/apps-defaults.before
  log "added packages: ${added:-none}"
  # Drop the downloaded packages (about 1 GB). 'pacman -Scc --noconfirm' keeps them: that prompt defaults to no.
  yes | pacman -Scc >/dev/null 2>&1 || true
fi

# --- 5. app setup for a GPU-less e-ink session ---
# 5z. omarchy-settings copies Omarchy's /etc/os-release over the root's on every install and upgrade
# (its etc-overrides). omarkable runs Omarchy but is not Omarchy: rootfs/setup-chroot.sh writes
# omarkable's own /etc/os-release and installs the pacman hook that puts it back after each such
# transaction (/etc/pacman.d/hooks/zz-omarkable-os-release.hook). This only repairs a root whose base
# setup ran before that hook existed.
OSR=/usr/local/share/omarkable/os-release
if [ -f "$OSR" ] && grep -q '^ID=omarchy' /etc/os-release 2>/dev/null; then
  plan "write omarkable's /etc/os-release over Omarchy's" || sh /usr/local/share/omarkable/bin/omarkable-version --write-os-release
fi

# 5a. Tailscale's daemon, wrapper and sign-in window: apps/tailscale (runs after this installer).

# 5b. omarkable ships no Firefox (Brave is the one browser, operator 2026-12-26). Older installs put our
# low-RAM prefs into a Firefox they had; that file is ours and pacman does not own it, so it goes.
FFPREF=/usr/lib/firefox/browser/defaults/preferences/omarkable.js
if [ -f "$FFPREF" ] && grep -q '^// omarkable:' "$FFPREF"; then plan "remove $FFPREF (omarkable ships no Firefox)" || rm -f "$FFPREF"; fi

# 5c. GUI apps without a GPU: wrappers that pick the CPU renderers (Qt Quick software, GTK 4 cairo,
# Chromium/Electron without GPU on Wayland). /usr/local/bin comes first on the session's PATH.
# (zathura left the default set for Omarchy's Papers; its wrapper stays for roots that still have it.)
# The Qt no-blink shim (apps/defaults/lib/omk-qt-noblink.c): the wrappers of Omawrite, Folio and Plain,
# pinentry's preexec hook and the Omarchy Shell preload it, so a focused text field stops redrawing its
# window twice a second (apps/defaults/lib/README.md).
if [ "$(uname -m)" = aarch64 ]; then
  put "$HERE/lib/aarch64/omk-qt-noblink.so" /usr/local/lib/omarkable/omk-qt-noblink.so 0644
fi
for w in omawrite folio plain papers zathura brave 1password; do
  if [ -x "/usr/bin/$w" ]; then put "$HERE/bin/$w" "/usr/local/bin/$w" 0755
  elif [ -f "/usr/local/bin/$w" ] && grep -q '^# omarkable:' "/usr/local/bin/$w"; then
    plan "remove /usr/local/bin/$w (its app is gone)" || rm -f "/usr/local/bin/$w"
  fi
done
# The 1Password package's launcher entry runs /opt/1Password/1password by its full path, past the
# wrapper; the same entry in /usr/local/share/applications (which comes first on XDG_DATA_DIRS) runs
# the wrapper, so the app grid and Omarchy's launcher both start it with the CPU renderer. Written from
# the package's own entry on every run (only the Exec lines change), removed when the app is gone.
OPD=/usr/local/share/applications/1password.desktop
if [ -f /usr/share/applications/1password.desktop ] && [ -x /usr/bin/1password ]; then
  TMPD=${TMPD:-$(mktemp -d /var/tmp/omk-apps.XXXXXX)}
  { echo "# omarkable: the 1Password entry with Exec through /usr/local/bin/1password (apps/defaults/install.sh)"
    sed -E 's#^(Exec=)(/opt/1Password/1password|/usr/bin/1password|1password)( |$)#\1/usr/local/bin/1password\3#' /usr/share/applications/1password.desktop
  } > "$TMPD/1password.desktop"
  put "$TMPD/1password.desktop" "$OPD" 0644
elif [ -f "$OPD" ] && grep -q '^# omarkable:' "$OPD"; then
  plan "remove $OPD (1Password is gone)" || rm -f "$OPD"
fi
# Folio's D-Bus services (the file chooser portal other apps open, FileManager1) start /usr/bin/folio by
# its path, past the wrapper; the same names in /usr/local/share/dbus-1/services (first on the session
# bus's XDG_DATA_DIRS search) start the wrapper. Written from the package's own files on every run (only
# the Exec line changes), removed when Folio is gone.
for n in org.freedesktop.impl.portal.desktop.folio org.omarchy.folio.FileManager1; do
  ODS=/usr/local/share/dbus-1/services/$n.service
  if [ -f "/usr/share/dbus-1/services/$n.service" ] && [ -x /usr/bin/folio ]; then
    TMPD=${TMPD:-$(mktemp -d /var/tmp/omk-apps.XXXXXX)}
    { echo "# omarkable: Folio's $n with Exec through /usr/local/bin/folio (apps/defaults/install.sh)"
      sed -E 's#^Exec=/usr/bin/folio( |$)#Exec=/usr/local/bin/folio\1#' "/usr/share/dbus-1/services/$n.service"
    } > "$TMPD/$n.service"
    put "$TMPD/$n.service" "$ODS" 0644
  elif [ -f "$ODS" ] && grep -q '^# omarkable:' "$ODS"; then
    plan "remove $ODS (Folio is gone)" || rm -f "$ODS"
  fi
done
# pinentry-qt: Arch's /usr/bin/pinentry runs the backend by its full path and sources /etc/pinentry/preexec
# first (no package owns it); ours preloads the shim. A preexec someone else wrote stays.
PPE=/etc/pinentry/preexec
if [ -x /usr/bin/pinentry-qt ] && { [ ! -e "$PPE" ] || grep -q '^# omarkable:' "$PPE"; }; then
  put "$HERE/lib/pinentry-preexec" /etc/pinentry/preexec 0644
elif [ ! -x /usr/bin/pinentry-qt ] && [ -f "$PPE" ] && grep -q '^# omarkable:' "$PPE"; then
  plan "remove $PPE (pinentry-qt is gone)" || rm -f "$PPE"
fi

# 5d. Omarchy apps read their colors from Omarchy's current theme; give them omarkable's black-on-white one
# (once: a theme the user set up stays). The theme files are ours and replaced on every run.
for f in colors.toml neovim.lua chromium.theme; do put "$HERE/config/omarchy-theme/$f" "/usr/local/share/omarkable-theme/eink/$f" 0644; done
T=/home/$U/.local/state/omarchy/current/theme
if [ ! -e "$T" ] && [ ! -L "$T" ]; then
  plan "link $U's Omarchy theme to the omarkable e-ink theme" ||
    { as_user mkdir -p "$(dirname "$T")" && as_user ln -s /usr/local/share/omarkable-theme/eink "$T"; }
fi

# 5h. Brave is Omarchy's own brave-bin, installed above from the default list rather than by upstream's
# omarchy-install-browser, so run that installer's Brave steps here (apps/defaults/brave-setup.sh, through
# upstream's own helpers): the managed policy directory, ~/.config/brave-flags.conf with omarkable's GPU-less
# flags, a new profile's title bar, the theme's color. After 5d: a new profile's color is the e-ink theme's.
OMK_DRY_RUN="$DRY" OMK_USER="$U" bash "$HERE/brave-setup.sh" || log "warning: the Brave setup failed (apps/defaults/brave-setup.sh)"

# 5e. ALARM's libmupdf 1.28.7-2 was linked against cmark-gfm 0.29.0.gfm.13, but the repo ships gfm.14 (the
# soname carries the full version), so zathura's PDF/EPUB plugin does not load. Until ALARM rebuilds libmupdf,
# give zathura alone links from the missing names to the installed library (the zathura wrapper puts the
# directory on LD_LIBRARY_PATH); full RELRO makes the loader fail on any missing symbol, so a plugin that
# loads has every symbol it uses. The directory goes away by itself once libmupdf links again.
COMPAT=/usr/local/lib/omarkable-compat
PLUGIN=/usr/lib/zathura/libpdf-mupdf.so
if [ -e "$PLUGIN" ]; then
  gone=$(env -u LD_LIBRARY_PATH ldd "$PLUGIN" 2>/dev/null | awk '/not found/ && $1 ~ /^libcmark-gfm/ { print $1 }' | sort -u)
  if [ -z "$gone" ]; then
    if [ -d "$COMPAT" ]; then plan "remove $COMPAT (libmupdf links again)" || rm -rf "$COMPAT"; fi
  else
    for so in $gone; do
      cur=$(ls "/usr/lib/${so%%.so.*}.so."* 2>/dev/null | sort -V | tail -n 1)
      [ -n "$cur" ] || { log "warning: zathura's PDF plugin needs $so and no ${so%%.so.*} is installed"; continue; }
      [ "$(readlink "$COMPAT/$so" 2>/dev/null)" = "$cur" ] && continue
      plan "link $COMPAT/$so -> $cur (zathura only; ALARM's libmupdf wants the old soname)" ||
        { mkdir -p "$COMPAT" && ln -sfn "$cur" "$COMPAT/$so"; }
    done
    still=$(LD_LIBRARY_PATH=$COMPAT ldd "$PLUGIN" 2>/dev/null | awk '/not found/ {print $1}' | tr '\n' ' ')
    [ "$DRY" = 1 ] || [ -z "$still" ] || log "warning: zathura's PDF plugin still misses libraries: $still"
  fi
fi

# 5f. LazyVim for the session user from omarchy-nvim (plugins pre-cached), created once like upstream.
if [ -x /usr/bin/omarchy-nvim-setup ] && [ ! -e "/home/$U/.config/nvim" ]; then
  plan "set up LazyVim for $U (omarchy-nvim-setup)" || as_user omarchy-nvim-setup >/dev/null
fi
if [ -d "/home/$U/.config/nvim/lua/plugins" ] && [ ! -e "/home/$U/.config/nvim/lua/plugins/omarkable-eink.lua" ]; then
  plan "add the e-ink LazyVim settings for $U" ||
    install -o "$U" -g "$U" -m 0644 "$HERE/config/nvim-omarkable-eink.lua" "/home/$U/.config/nvim/lua/plugins/omarkable-eink.lua"
fi

# 5g. LazyVim installs its language servers and compiles its Tree-sitter parsers on the first start (measured
# on the tablet: about 700 MB RSS in some 50 processes). Do that once here at low priority, so the user's
# first nvim on the panel is quiet: open a note in a real nvim (tmux-hosted, so LazyVim's UI events fire),
# wait until nvim has had no helper process (gcc, curl, tar, ...) for 20 s or 20 minutes passed, quit it.
# OMK_APPS_NVIM_PREWARM=0 skips this.
busy() { # root pid: true while a descendant other than nvim itself runs
  ps -e -o pid=,ppid=,comm= | awk -v r="$1" '{ par[$1] = $2; cm[$1] = $3 } END { want[r] = 1; ch = 1
    while (ch) { ch = 0; for (p in par) if (!(p in want) && (par[p] in want)) { want[p] = 1; ch = 1 } }
    for (p in want) if (p != r && cm[p] != "nvim") found = 1
    exit !found }'
}
NV_MARK=/home/$U/.local/state/omarkable/nvim-prewarmed
nv_ver=$(pacman -Q omarchy-nvim 2>/dev/null | awk '{print $2}') || true
if [ "${OMK_APPS_NVIM_PREWARM:-1}" = 1 ] && [ -n "$nv_ver" ] && [ -d "/home/$U/.config/nvim" ] &&
  [ "$(cat "$NV_MARK" 2>/dev/null)" != "$nv_ver" ] && command -v tmux >/dev/null; then
  if ! plan "prewarm LazyVim for $U (language servers, Tree-sitter parsers; a few minutes)"; then
    sock=/tmp/omk-nvim-prewarm.sock
    as_user sh -c 'printf "# omarkable\n" > /tmp/omk-nvim-prewarm.md'
    as_user tmux -S "$sock" new-session -d -x 160 -y 48 "nice -n 19 nvim /tmp/omk-nvim-prewarm.md"
    root=$(as_user tmux -S "$sock" list-panes -F '#{pane_pid}')
    quiet=0 waited=0
    while [ "$waited" -lt 1200 ] && [ "$quiet" -lt 20 ]; do
      sleep 5; waited=$((waited + 5))
      if busy "$root"; then quiet=0; else quiet=$((quiet + 5)); fi
    done
    as_user tmux -S "$sock" kill-server 2>/dev/null || true
    rm -f /tmp/omk-nvim-prewarm.md "$sock"
    as_user mkdir -p "$(dirname "$NV_MARK")"
    if [ "$quiet" -ge 20 ]; then as_user sh -c "echo '$nv_ver' > '$NV_MARK'"; fi
    log "LazyVim prewarm took ${waited}s; ~/.local/share/nvim is $(du -sm "/home/$U/.local/share/nvim" | awk '{print $1}') MB"
  fi
fi

# --- 5b. Folio's TEMPORARY touch patch (omacom/folio#660): the pinned rebuild over the upstream build
# just installed (rootfs/bin/omarkable-folio-patch; it refuses any other build). Online installs only. ---
if [ "$DRY" != 1 ] && [ "${OMK_APP_CONFIGS_ONLY:-0}" != 1 ] && [ -f /usr/local/share/omarkable/bin/omarkable-folio-patch ]; then
  bash "/usr/local/share/omarkable/bin/omarkable-folio-patch" apply || log "warning: omarkable-folio-patch apply: exit $?"
fi

# --- 6. record what is installed ---
if [ "$DRY" != 1 ]; then
  for n in "${ALARM[@]}" "${OMARCHY[@]}"; do pacman -Q "$n" 2>/dev/null || echo "$n MISSING"; done > "$LIST.omk-new"
  mv -f "$LIST.omk-new" "$LIST"
  if grep -q ' MISSING$' "$LIST"; then die "not installed: $(grep ' MISSING$' "$LIST" | awk '{print $1}' | tr '\n' ' ')"; fi
fi
log "default apps ready"
