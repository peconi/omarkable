#!/bin/sh
# apps/defaults/tests/measure-apps.sh: open the default apps off-screen and measure their memory.
# Runs on the tablet's STOCK side as root (BusyBox sh). It starts its own headless sway as the session user
# with a private XDG_RUNTIME_DIR (never the panel session's socket, so a running panel session is not
# touched), opens each app, waits, takes a grim screenshot, and sums RSS and PSS over the app's process
# tree. TUIs run in a private tmux server. Leaves nothing running.
# Usage: sh measure-apps.sh [NAME ...]   (default: every installed one of the list below)
#   GUI: brave brave-signin omawrite zathura-pdf zathura-epub 1password
#   TUI: nvim aerc yazi lazygit btop claude codex
# Env: OMK_SETTLE=40 (seconds before measuring), OMK_OUT=/home/root/omarkable/state/apps-measure
set -eu
OMK_HOME=/home/root/omarkable
R=$OMK_HOME/root
OUT=${OMK_OUT:-$OMK_HOME/state/apps-measure}
SETTLE=${OMK_SETTLE:-40}
U=omk
UIDN=1000
RTI=/run/user/$UIDN/omk-apptest   # inside the chroot
TI=/tmp/omk-apptest               # inside the chroot
URL1=https://example.com/
URL2=https://github.com/login
APPS_ALL="brave brave-signin omawrite zathura-pdf zathura-epub 1password nvim aerc yazi lazygit btop claude codex"

[ "$(id -u)" = 0 ] || { echo "run as root on the tablet" >&2; exit 1; }
[ -d "$R/usr" ] || { echo "no chroot at $R" >&2; exit 1; }
mounted_here=0
grep -q " $R/proc " /proc/mounts || { "$OMK_HOME/bin/omk-chroot" mount; mounted_here=1; }
mkdir -p "$OUT" "$R$RTI" "$R$TI"
chown "$UIDN:$UIDN" "$R$RTI" "$R$TI"
chmod 700 "$R$RTI"

as_user() {
  chroot "$R" /usr/bin/setpriv --reuid=$U --regid=$U --init-groups -- /usr/bin/env -i HOME=/home/$U USER=$U \
    LOGNAME=$U PATH=/usr/local/bin:/usr/bin LANG=C.UTF-8 TERM=xterm-256color XDG_RUNTIME_DIR=$RTI \
    WAYLAND_DISPLAY=wayland-1 XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=sway NO_AT_BRIDGE=1 GTK_A11Y=none "$@"
}
# The same in the background: a simple command, so $! is the app's own pid (setsid then makes it the
# session leader without forking, because a background job of a non-interactive shell leads no group).
bg_user() { # log cmd...
  _log=$1; shift
  chroot "$R" /usr/bin/setpriv --reuid=$U --regid=$U --init-groups -- /usr/bin/env -i HOME=/home/$U USER=$U \
    LOGNAME=$U PATH=/usr/local/bin:/usr/bin LANG=C.UTF-8 TERM=xterm-256color XDG_RUNTIME_DIR=$RTI \
    WAYLAND_DISPLAY=wayland-1 XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=sway NO_AT_BRIDGE=1 GTK_A11Y=none \
    WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_HEADLESS_OUTPUTS=1 WLR_LIBINPUT_NO_DEVICES=1 \
    /usr/bin/setsid "$@" > "$_log" 2>&1 < /dev/null &
}
memavail() { awk '/^MemAvailable:/ {print int($2/1024)}' /proc/meminfo; }
# pids of the given pids and all their descendants (nvim's TUI, for one, runs its editor server as a
# detached child)
sess_pids() {
  for st in /proc/[0-9]*/stat; do sed 's/^\([0-9]*\) .*) [A-Za-z] \([0-9]*\) .*/\1 \2/' "$st" 2>/dev/null; done |
    awk -v roots="$*" '{ par[$1] = $2 } END { n = split(roots, r, " "); ch = 0
      for (i = 1; i <= n; i++) if (r[i] in par) { want[r[i]] = 1; ch = 1 }
      while (ch) { ch = 0; for (p in par) if (!(p in want) && (par[p] in want)) { want[p] = 1; ch = 1 } }
      for (p in want) print p }'
}
# "rss_mib pss_mib nprocs" summed over a process tree
sess_mem() {
  rss=0; pss=0; n=0
  for p in $(sess_pids "$@"); do
    r=$(awk '/^VmRSS:/ {print $2}' "/proc/$p/status" 2>/dev/null || echo 0)
    s=$(awk '/^Pss:/ {print $2}' "/proc/$p/smaps_rollup" 2>/dev/null || echo 0)
    rss=$((rss + ${r:-0})); pss=$((pss + ${s:-0})); n=$((n + 1))
  done
  echo "$((rss / 1024)) $((pss / 1024)) $n"
}
kill_sess() {
  for p in $(sess_pids "$1"); do kill "$p" 2>/dev/null || true; done
  i=0; while [ -n "$(sess_pids "$1")" ] && [ $i -lt 20 ]; do sleep 0.5; i=$((i + 1)); done
  for p in $(sess_pids "$1"); do kill -9 "$p" 2>/dev/null || true; done
}
have() { chroot "$R" /usr/bin/test -x "/usr/bin/$1"; }   # inside: /usr/bin/1password is an absolute link

# --- test files: a Markdown note, a git repo, a public-domain EPUB and PDF ---
printf '# omarkable\n\nA note written on e-ink.\n\n- one\n- two\n' > "$R$TI/note.md"
if [ ! -d "$R$TI/repo/.git" ]; then
  as_user sh -c "mkdir -p $TI/repo && cd $TI/repo && git init -q && cp $TI/note.md . && git add . && git -c user.name=t -c user.email=t@t commit -qm init" || true
fi
[ -s "$R$TI/book.epub" ] || as_user curl -fsSL -o "$TI/book.epub" https://www.gutenberg.org/cache/epub/1342/pg1342-images-3.epub || true
[ -s "$R$TI/doc.pdf" ] || as_user curl -fsSL -o "$TI/doc.pdf" https://www.rfc-editor.org/rfc/rfc9110.pdf || true
chown -R "$UIDN:$UIDN" "$R$TI" 2>/dev/null || true   # browser profiles hold dangling lock links

# --- private headless sway ---
cat > "$R$TI/sway.conf" <<'EOF'
output * mode 2160x1620 scale 2
default_border pixel 3
EOF
chown "$UIDN:$UIDN" "$R$TI/sway.conf"
rm -f "$R$RTI"/wayland-* 2>/dev/null || true
bg_user "$OUT/sway.log" /usr/bin/sway -c "$TI/sway.conf"
SWAY=$!
i=0; while [ ! -S "$R$RTI/wayland-1" ] && [ $i -lt 40 ]; do sleep 0.5; i=$((i + 1)); done
[ -S "$R$RTI/wayland-1" ] || { echo "sway did not start; see $OUT/sway.log" >&2; kill $SWAY 2>/dev/null; exit 1; }
cleanup() {
  kill_sess "$SWAY" 2>/dev/null || true
  as_user tmux -S "$RTI/tmux.sock" kill-server 2>/dev/null || true
  [ "$mounted_here" = 1 ] && "$OMK_HOME/bin/omk-chroot" umount >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

gui_cmd() {
  case "$1" in
    brave) echo "brave --user-data-dir=$TI/brave-profile --no-first-run $URL1" ;;
    brave-signin) echo "brave --user-data-dir=$TI/brave-profile --no-first-run $URL2" ;;
    omawrite) echo "omawrite $TI/note.md" ;;
    zathura-pdf) echo "zathura $TI/doc.pdf" ;;
    zathura-epub) echo "zathura $TI/book.epub" ;;
    1password) echo "1password" ;;
  esac
}
tui_cmd() {
  case "$1" in
    nvim) echo "nvim $TI/note.md" ;;
    aerc) echo "aerc" ;;
    yazi) echo "yazi $TI" ;;
    lazygit) echo "lazygit -p $TI/repo" ;;
    btop) echo "btop" ;;
    claude) echo "claude" ;;
    codex) echo "codex" ;;
  esac
}
bin_of() { case "$1" in brave*) echo brave ;; zathura*) echo zathura ;; *) echo "$1" ;; esac; }

for d in ff-profile ff-home; do mkdir -p "$R$TI/$d" && chown "$UIDN:$UIDN" "$R$TI/$d"; done
echo "app kind rss_mib pss_mib procs memavail_before memavail_during start_s"
for a in ${*:-$APPS_ALL}; do
  b=$(bin_of "$a")
  have "$b" || { echo "$a skipped (not installed)"; continue; }
  sync; m0=$(memavail)
  if c=$(gui_cmd "$a") && [ -n "$c" ]; then
    kind=gui
    t0=$(date +%s)
    # shellcheck disable=SC2086
    bg_user "$OUT/$a.log" $c
    sid=$!
    sleep "$SETTLE"
    set -- $(sess_mem "$sid"); m1=$(memavail)
    as_user grim "$TI/$a.png" 2>/dev/null && cp "$R$TI/$a.png" "$OUT/$a.png" || true
    echo "$a $kind $1 $2 $3 $m0 $m1 $(( $(date +%s) - t0 ))"
    kill_sess "$sid"
  else
    kind=tui
    c=$(tui_cmd "$a")
    as_user tmux -S "$RTI/tmux.sock" new-session -d -s "m$$" -x 120 -y 40 "$c"
    sid=$(as_user tmux -S "$RTI/tmux.sock" list-panes -t "m$$" -F '#{pane_pid}')
    tty=$(as_user tmux -S "$RTI/tmux.sock" list-panes -t "m$$" -F '#{pane_tty}')
    sleep "$SETTLE"
    # Everything on the pane's terminal plus descendants (the pane's first pid may have exec'd or forked).
    roots="$sid $(chroot "$R" /usr/bin/ps -t "${tty#/dev/}" -o pid= 2>/dev/null | tr '\n' ' ')"
    # shellcheck disable=SC2086
    set -- $(sess_mem $roots); m1=$(memavail)
    as_user tmux -S "$RTI/tmux.sock" capture-pane -p -t "m$$" > "$OUT/$a.txt" 2>/dev/null || true
    echo "$a $kind $1 $2 $3 $m0 $m1 -"
    as_user tmux -S "$RTI/tmux.sock" kill-session -t "m$$" 2>/dev/null || true
    kill_sess "$sid"
  fi
  sleep 3
done
set -- $(sess_mem "$SWAY")
echo "sway-headless (measuring compositor) $1 MiB RSS"
