#!/usr/bin/env bash
# Offline tests for the install-speed changes in the light-mode package steps (docs/install-speed.md):
# rootfs/setup-chroot.sh and apps/defaults/install.sh sort their wanted names against ONE listing of
# the repositories (pacman -Slq and pacman -Sg) instead of a pacman -Si (and -Sg) per name. Each
# pacman run reads every sync database, about 0.9 s on the tablet (measured 2026-12-27), so the old
# loops cost about 30 s and 45 s of every fresh install. The sorting must stay exactly what the per-name
# checks gave: a package or group in the repos is wanted, anything else is skipped, and (setup-chroot)
# a name only another installed package provides is kept as it is.
# Run: bash tools/tests/test-install-speed.sh
# shellcheck disable=SC2034  # want, ALARM, OMARCHY are read by the evaluated functions
set -u
REPO=$(cd "$(dirname "$0")/../.." && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/omk-speed-test.XXXXXX") || exit 1
trap 'rm -rf "$work"' EXIT
pass=0; fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && sed 's/^/     | /' "$2"; }

# A pacman stand-in with two repos: core (foot sway gcc) and omarchy (omarchy-shell brave-bin), one
# group (base-devel), one installed provider: ttf-jetbrains-mono-nerd-basic provides
# ttf-jetbrains-mono-nerd. Every call is logged.
fb=$work/bin; mkdir -p "$fb"; log=$work/pacman.log
cat > "$fb/pacman" <<EOF
#!/usr/bin/env bash
echo "pacman \$*" >> "$log"
core="foot sway gcc ttf-jetbrains-mono-nerd"; omarchy="omarchy-shell brave-bin ttf-jetbrains-mono-nerd-basic"
case "\$1" in
  -Slq) case "\${2:-}" in
          omarchy) printf '%s\n' \$omarchy ;;
          core) printf '%s\n' \$core ;;
          '') printf '%s\n' \$core \$omarchy ;;
          *) exit 1 ;;
        esac ;;
  -Sg) if [ -z "\${2:-}" ]; then echo base-devel; elif [ "\$2" = base-devel ]; then echo "base-devel gcc"; else exit 1; fi ;;
  -Si) n=\${2#*/}; r=\${2%%/*}; [ "\$r" = "\$2" ] && r=
       for x in \$core; do [ "\$x" = "\$n" ] && { [ -z "\$r" ] || [ "\$r" = core ]; } && exit 0; done
       for x in \$omarchy; do [ "\$x" = "\$n" ] && { [ -z "\$r" ] || [ "\$r" = omarchy ]; } && exit 0; done
       exit 1 ;;
  -Q) case "\$2" in foot) echo "foot 1.0-1" ;; ttf-jetbrains-mono-nerd) echo "ttf-jetbrains-mono-nerd-basic 3.0-1" ;; *) exit 1 ;; esac ;;
  -T) case "\$2" in foot | ttf-jetbrains-mono-nerd) exit 0 ;; *) echo "\$2"; exit 127 ;; esac ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$fb/pacman"
count() { grep -c -E "^pacman $1( |\$)" "$log" || true; }

# --- rootfs/setup-chroot.sh: sort_wanted fills avail, missing and kept
sc=$REPO/rootfs/setup-chroot.sh
: > "$log"
out=$( PATH="$fb:$PATH"; eval "$(sed -n '/^sort_wanted()/,/^}/p' "$sc")"
  want=(foot sway nosuch base-devel ttf-jetbrains-mono-nerd omarchy-shell); avail=(); missing=(); kept=()
  sort_wanted && echo "avail=${avail[*]}|missing=${missing[*]}|kept=${kept[*]}" ) 2>&1
if [ "$out" = "avail=foot sway base-devel omarchy-shell|missing=nosuch|kept=ttf-jetbrains-mono-nerd" ]; then
  ok "setup-chroot: sort_wanted sorts like the per-name pacman -Si/-Sg checks (packages, groups, missing, provided)"
else bad "setup-chroot: sort_wanted gave '$out'" "$log"; fi
si=$(count -Si); sl=$(count -Slq); sg=$(count -Sg)
if [ "$si" = 0 ] && [ "$sl" = 1 ] && [ "$sg" -le 1 ]; then ok "setup-chroot: one repo listing, no pacman -Si per name"
else bad "setup-chroot: pacman -Si $si times, -Slq $sl, -Sg $sg" "$log"; fi
if grep -q '^sort_wanted$' "$sc" && ! grep -q 'pacman -Si "$p"' "$sc"; then ok "setup-chroot: the install path calls sort_wanted"
else bad "setup-chroot: the install path does not call sort_wanted (or still runs pacman -Si per name)"; fi

# --- apps/defaults/install.sh: repo_targets fills targets and skipped
di=$REPO/apps/defaults/install.sh
: > "$log"
out=$( PATH="$fb:$PATH"; eval "$(sed -n '/^ *repo_targets() {/,/^  }$/p' "$di")"
  ALARM=(foot nosuch base-devel gcc); OMARCHY=(omarchy-shell gone brave-bin); targets=(); skipped=()
  repo_targets && echo "targets=${targets[*]}|skipped=${skipped[*]}" ) 2>&1
if [ "$out" = "targets=foot base-devel gcc omarchy/omarchy-shell omarchy/brave-bin|skipped=nosuch gone" ]; then
  ok "apps/defaults: repo_targets sorts like the per-name checks ([omarchy] names as omarchy/NAME)"
else bad "apps/defaults: repo_targets gave '$out'" "$log"; fi
si=$(count -Si); sl=$(count -Slq); sg=$(count -Sg)
if [ "$si" = 0 ] && [ "$sl" -ge 1 ] && [ "$sl" -le 2 ] && [ "$sg" -le 1 ]; then ok "apps/defaults: one or two repo listings, no pacman -Si per name"
else bad "apps/defaults: pacman -Si $si times, -Slq $sl, -Sg $sg" "$log"; fi
# An [omarchy] name is taken from [omarchy] only: a name only Arch Linux ARM carries is skipped there.
out=$( PATH="$fb:$PATH"; eval "$(sed -n '/^ *repo_targets() {/,/^  }$/p' "$di")"
  ALARM=(); OMARCHY=(sway); targets=(); skipped=(); repo_targets && echo "targets=${targets[*]-}|skipped=${skipped[*]-}" ) 2>&1
if [ "$out" = "targets=|skipped=sway" ]; then ok "apps/defaults: an [omarchy] row missing from [omarchy] is skipped, not taken from ALARM"
else bad "apps/defaults: [omarchy] row taken from elsewhere: '$out'"; fi
if grep -q '^  repo_targets$' "$di" && ! grep -q 'pacman -Si "$n"' "$di"; then ok "apps/defaults: the install path calls repo_targets"
else bad "apps/defaults: the install path does not call repo_targets (or still runs pacman -Si per name)"; fi

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" = 0 ]
