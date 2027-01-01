#!/bin/sh
# Offline tests for two ways a full-mode prepare stopped on a user's tablet (3.30.0.121, --kernel stock):
#  1. masks: Arch's systemd install scriptlet runs `systemctl enable getty@.service`, which leaves
#     /etc/systemd/system/autovt@.service -> /usr/lib/systemd/system/getty@.service in every Arch root.
#     systemctl mask refuses a unit that is already a link or a file there (systemd 262 on the FireFly:
#     "Failed to mask unit: File '.../autovt@.service' already exists and is a symlink to
#     /usr/lib/systemd/system/getty@.service"), and the system config step hid that error, so prepare
#     stopped with no reason. Every persistent mask (installer, base image, update, simulator) goes
#     through omk_mask_units, and every failing step names itself with its command's error.
#  2. the size budget: a light-mode root can carry packages omarkable does not know (grok-cli, about
#     200 MiB in /usr/lib). The budget is checked as soon as the stage's packages are final, and a stage
#     over it is refused with the measured size, the budget, the biggest packages installed by name that
#     neither omarkable nor Omarchy installs and the command that removes enough of them.
# The fake systemctl below does what systemd 262's does for mask and enable on a --root tree (checked
# against the real one on the FireFly). OMK_TEST_REAL_SYSTEMCTL=1 uses the real systemctl instead.
# Run: sh full/tests/test-stage-steps.sh
# shellcheck disable=SC2034  # variables the sourced functions read
set -u
here=$(cd "$(dirname "$0")" && pwd -P)
full=${OMK_FULL_UNDER_TEST:-$here/..}
repo=$(cd "$full/.." && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/omk-stage-steps.XXXXXX") || exit 1
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
pass=0; fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && [ -f "$2" ] && sed 's/^/     | /' "$2"; }

# ---- fake systemctl (mask / enable on --root=DIR; FAKE_SYSTEMCTL_FAIL makes every call fail)
bin=$work/bin; mkdir -p "$bin"
cat > "$bin/systemctl" <<'EOF'
#!/bin/sh
echo "systemctl $*" >> "$FAKE_CALLS"
if [ -n "${FAKE_SYSTEMCTL_FAIL:-}" ]; then echo "$FAKE_SYSTEMCTL_FAIL" >&2; exit 1; fi
root=
case $1 in --root=*) root=${1#--root=}; shift ;; esac
verb=$1; shift
rc=0
case $verb in
  mask)
    for u in "$@"; do
      p=$root/etc/systemd/system/$u
      if [ -L "$p" ] && [ "$(readlink "$p")" = /dev/null ]; then continue; fi
      if [ -L "$p" ]; then echo "Failed to mask unit: File '$p' already exists and is a symlink to $(readlink "$p")" >&2; rc=1; continue; fi
      if [ -e "$p" ]; then echo "Failed to mask unit: File '$p' already exists" >&2; rc=1; continue; fi
      mkdir -p "${p%/*}" && ln -s /dev/null "$p" && echo "Created symlink '$p' -> '/dev/null'." >&2
    done ;;
  enable) : ;;
  *) echo "fake systemctl: $verb not faked" >&2; rc=1 ;;
esac
exit $rc
EOF
chmod +x "$bin/systemctl"
[ "${OMK_TEST_REAL_SYSTEMCTL:-0}" = 1 ] || PATH=$bin:$PATH
export PATH FAKE_CALLS=$work/calls

# ---- the functions under test, from the installer and its libraries
OMK_EXECUTE=1
# shellcheck disable=SC1091
. "$full/lib/omk-slot.sh"
# shellcheck disable=SC1091
. "$full/lib/omk-storage.sh"
eval "$(grep -E '^OMK_(MASK_IN_FULL|MASK_GENERATORS|ENABLE_IN_FULL|USER_MASK_IN_FULL|USER_UNMASK_IN_FULL)="' "$full/install-full.sh")"
for f in do_user_masks do_system_config_base do_size_check early_size_check stage_user_pkgs stage_size_report; do
  sed -n "/^$f() *{/,/^}/p" "$full/install-full.sh"
done > "$work/funcs.sh"
# shellcheck disable=SC1091
. "$work/funcs.sh"
do_pacman_guard() { :; }   # its own tests are in test-install-full.sh

# An Arch root as its systemd package leaves it: getty@.service in /usr/lib, the alias link in /etc
mkroot() {   # dir
  mkdir -p "$1/etc/systemd/system/getty.target.wants" "$1/usr/lib/systemd/system" "$1/usr/share/zoneinfo"
  printf '[Unit]\nDescription=Getty on %%I\n[Install]\nAlias=autovt@.service\nWantedBy=getty.target\nDefaultInstance=tty1\n' \
    > "$1/usr/lib/systemd/system/getty@.service"
  ln -s /usr/lib/systemd/system/getty@.service "$1/etc/systemd/system/autovt@.service"
  ln -s /usr/lib/systemd/system/getty@.service "$1/etc/systemd/system/getty.target.wants/getty@tty1.service"
  printf 'root:!:19000::::::\n' > "$1/etc/shadow"
}
sum_of() { cksum < "$1" | cut -d' ' -f1; }

# ================================================================ 1. masks
# 1a. the system config step on a stage with Arch's autovt@.service link
R=$work/r1; mkroot "$R"; g0=$(sum_of "$R/usr/lib/systemd/system/getty@.service"); : > "$FAKE_CALLS"
if do_system_config_base "$R" > "$work/1a.out" 2>&1 && [ "$(readlink "$R/etc/systemd/system/autovt@.service")" = /dev/null ] \
   && [ "$(readlink "$R/etc/systemd/system/getty@.service")" = /dev/null ] && [ "$(readlink "$R/etc/systemd/system/getty@tty1.service")" = /dev/null ] \
   && [ "$(sum_of "$R/usr/lib/systemd/system/getty@.service")" = "$g0" ] && [ ! -L "$R/usr/lib/systemd/system/getty@.service" ]; then
  ok "system config: masks autovt@.service where Arch's systemd left it as a link to getty@.service; /usr/lib untouched"
else bad "system config on an Arch root with the autovt@.service link" "$work/1a.out"; fi
for u in $OMK_MASK_IN_FULL; do
  [ "$(readlink "$R/etc/systemd/system/$u")" = /dev/null ] || { bad "system config: $u is not masked" "$work/1a.out"; u=FAILED; break; }
done
[ "$u" = FAILED ] || ok "system config: every unit of OMK_MASK_IN_FULL is a link to /dev/null"

# 1b. a unit file of the owner's in /etc is moved aside (kept), not deleted; a mask already there is kept
R=$work/r2; mkroot "$R"; printf '[Unit]\nDescription=mine\n' > "$R/etc/systemd/system/getty@tty1.service"
ln -s /dev/null "$R/etc/systemd/system/sleep.target"; : > "$FAKE_CALLS"
if omk_mask_units "$R" getty@tty1.service sleep.target autovt@.service > "$work/1b.out" 2>&1 \
   && [ "$(readlink "$R/etc/systemd/system/getty@tty1.service")" = /dev/null ] \
   && grep -q 'Description=mine' "$R/var/lib/omarkable/unit-backup/getty@tty1.service" \
   && [ "$(readlink "$R/etc/systemd/system/sleep.target")" = /dev/null ] && ! grep -q 'sleep.target' "$FAKE_CALLS" \
   && grep -q 'removed the link .*autovt@.service -> /usr/lib/systemd/system/getty@.service' "$work/1b.out"; then
  ok "omk_mask_units: a unit file in /etc is kept in var/lib/omarkable/unit-backup, a mask is left alone, a removed link is reported"
else bad "omk_mask_units with a file, a mask and a link" "$work/1b.out"; fi
# 1c. a second run changes nothing and calls no systemctl
: > "$FAKE_CALLS"
if omk_mask_units "$R" getty@tty1.service sleep.target autovt@.service > "$work/1c.out" 2>&1 && [ ! -s "$FAKE_CALLS" ] && [ ! -s "$work/1c.out" ]; then
  ok "omk_mask_units: a second run over masked units is silent and runs no systemctl"
else bad "omk_mask_units second run" "$work/1c.out"; fi
# 1d. a failing systemctl: the system config step fails and shows systemctl's own error
R=$work/r3; mkroot "$R"; : > "$FAKE_CALLS"
# (a subshell each: a variable set before a function call stays set after it in some shells)
if (FAKE_SYSTEMCTL_FAIL="Failed to mask unit: simulated refusal 4711"; export FAKE_SYSTEMCTL_FAIL; do_system_config_base "$R") > "$work/1d.out" 2>&1; then
  bad "system config succeeded although systemctl failed" "$work/1d.out"
elif grep -q 'simulated refusal 4711' "$work/1d.out" && grep -q 'mask.*failed (exit 1)' "$work/1d.out"; then
  ok "system config: a failing systemctl mask stops the step and prints systemctl's error"
else bad "system config: systemctl's error is not shown" "$work/1d.out"; fi
# 1e. enable failing is loud too
R=$work/r4; mkroot "$R"
cat > "$work/enable-fails" <<'EOF'
#!/bin/sh
case $* in *" enable "*) echo "Failed to enable unit: simulated 815" >&2; exit 1 ;; esac
exec "$REAL_FAKE" "$@"
EOF
mkdir -p "$work/bin2"; cp "$work/enable-fails" "$work/bin2/systemctl"; chmod +x "$work/bin2/systemctl"
if (PATH=$work/bin2:$PATH REAL_FAKE=$bin/systemctl; export PATH REAL_FAKE; do_system_config_base "$R") > "$work/1e.out" 2>&1; then
  bad "system config succeeded although enable failed" "$work/1e.out"
elif grep -q 'simulated 815' "$work/1e.out"; then ok "system config: a failing systemctl enable prints systemctl's error"
else bad "system config: enable's error is not shown" "$work/1e.out"; fi

# 1h. a name that systemctl would read as an option is refused before anything changes
: > "$FAKE_CALLS"
if omk_mask_units "$R" -x.service > "$work/1h.out" 2>&1; then bad "omk_mask_units took '-x.service'" "$work/1h.out"
elif [ ! -s "$FAKE_CALLS" ] && grep -q "not a unit name: '-x.service'" "$work/1h.out"; then ok "omk_mask_units: refuses a name starting with '-' (an option to systemctl) and runs nothing"
else bad "omk_mask_units: '-x.service'" "$work/1h.out"; fi

# 1f. a failing step stops the run with its own name (omk_write), and the next step never runs
steps() {
  omk_write "step one: copy" true || return 1
  omk_write "step two: system config" sh -c 'echo "why it failed" >&2; exit 3' || return 1
  omk_write "step three: never" touch "$work/step3" || return 1
}
if steps > "$work/1f.out" 2>&1; then bad "a failing step did not stop the run" "$work/1f.out"
elif grep -q '^FAILED (exit 3): step two: system config$' "$work/1f.out" && grep -q 'why it failed' "$work/1f.out" && [ ! -e "$work/step3" ]; then
  ok "a failing step stops the run and names itself (FAILED (exit 3): step two ...) under its command's error"
else bad "a failing step is not named" "$work/1f.out"; fi

# 1g. every persistent mask (installer, base image, update, simulator) goes through omk_mask_units;
#     only the stock OS's runtime masks (/run, nothing there to collide with) call systemctl mask directly
grep -n 'systemctl[^|;]* mask' "$full/install-full.sh" "$full/lib/omk-storage.sh" "$repo/device/omk-apply.sh" "$repo/tools/sim/vm/omk-sim-vm.sh" 2>/dev/null \
  | grep -v -- '--runtime' | grep -v '^[^:]*:[0-9]*: *#' > "$work/1g.out"
if [ ! -s "$work/1g.out" ] && grep -q 'omk_mask_units "$t" $OMK_MASK_IN_FULL' "$full/install-full.sh" \
   && grep -q 'omk_mask_units / $OMK_MASK_IN_FULL' "$repo/device/omk-apply.sh" && grep -q 'omk_mask_units "$R" $OMK_MASK_IN_FULL' "$repo/tools/sim/vm/omk-sim-vm.sh"; then
  ok "installer, update (omk-apply) and simulator mask through omk_mask_units; no other persistent systemctl mask"
else bad "a persistent systemctl mask bypasses omk_mask_units" "$work/1g.out"; fi
if grep -q 'die "could not mask full mode.s units: $mask_out"' "$repo/device/omk-apply.sh" \
   && ! grep -q 'systemctl mask "$u" >/dev/null 2>&1' "$repo/device/omk-apply.sh"; then
  ok "update: a failed mask stops the update with systemctl's error (no silent '&& log')"
else bad "update: the mask failure is still silent"; fi

# ================================================================ 2. the size budget
# A stage over the budget because of a package a user installed by name (grok-cli).
S=$work/stage; OMK_STAGE=$work; OMK_PAYLOAD=$work/payload; OMK_SLIM_PKGS=$work/slim-packages.txt
OMK_DATA_APPS=$full/lib/data-apps.txt; OMK_FULL_PKGS="iwd e2fsprogs"
mkdir -p "$S/usr/lib/grok-cli" "$S/var/lib/pacman/local" "$OMK_PAYLOAD/rootfs" "$OMK_PAYLOAD/apps/defaults" "$S/usr/share/omarchy/install"
printf 'sway\nfoot  # terminal\n' > "$OMK_PAYLOAD/rootfs/packages.txt"
printf 'btop\n' > "$OMK_PAYLOAD/apps/defaults/default.txt"
printf 'hyprland\n' > "$S/usr/share/omarchy/install/omarchy-base.packages"
printf '?texinfo\n' > "$OMK_SLIM_PKGS"
pkg() {   # name version size_bytes reason(0 explicit, 1 dependency)
  d=$S/var/lib/pacman/local/$1-$2; mkdir -p "$d"
  { printf '%%NAME%%\n%s\n\n%%VERSION%%\n%s\n\n%%SIZE%%\n%s\n\n' "$1" "$2" "$3"; [ "$4" = 1 ] && printf '%%REASON%%\n1\n\n'; } > "$d/desc"
}
pkg sway 1.11-1 9000000 0; pkg foot 1.2-1 2000000 0; pkg btop 1.4-1 3000000 0; pkg hyprland 0.5-1 60000000 0
pkg texinfo 7.0-1 9000000 0; pkg iwd 3.0-1 4000000 0; pkg 1password 8.11-1 400000000 0
pkg grok-cli 0.9-1 209715200 0; pkg nodejs 24-1 80000000 1; pkg ripgrep-all 0.10-1 52428800 0; pkg tiny-tool 1-1 1048576 0
# Fresh install test 2026-12-29: the list was padded with 0-7 MiB packages of the base system, the
# keyring among them. Never named: anything under 8 MiB, anything another package depends on (by name
# or by what it provides), and the base system and pacman's own (archlinuxarm-keyring above the floor).
pkgdep() {   # name deps... : add a %DEPENDS% block to NAME's desc
  _n=$1; shift; _d=$(ls -d "$S/var/lib/pacman/local/$_n"-* | head -n 1)
  { printf '%%DEPENDS%%\n'; for _x in "$@"; do echo "$_x"; done; echo; } >> "$_d/desc"
}
pkgprov() { _d=$(ls -d "$S/var/lib/pacman/local/$1"-* | head -n 1); printf '%%PROVIDES%%\n%s\n\n' "$2" >> "$_d/desc"; }
pkg archlinuxarm-keyring 20260101-1 9437184 0; pkg mpv 0.40-1 7340032 0; pkg which 2.21-1 40000 0
pkg bigbase 1-1 20971520 0; pkg base 3-2 0 0; pkgdep base bigbase 'glibc>=2.40'
pkg libfoo-git 1-1 20971520 0; pkgprov libfoo-git 'libfoo=1.2'; pkg needs-foo 1-1 1000 1; pkgdep needs-foo 'libfoo>=1'
dd if=/dev/zero of="$S/usr/lib/grok-cli/blob" bs=1024 count=3072 2>/dev/null
OMK_MAX_USED_BYTES=2097152   # 2 MiB: the 3 MiB stage is over
slot_extra_kb() { echo 1024; }
if early_size_check "$S" > "$work/2a.out" 2>&1; then bad "a stage over the budget passed the early check" "$work/2a.out"
elif grep -q 'does not fit its slot: 4 MiB measured (3 MiB in the stage + 1 MiB still to come), the budget is 2 MiB: 3 MiB over' "$work/2a.out" \
   && grep -q '^    *200 MiB  grok-cli$' "$work/2a.out" && grep -q '^    *50 MiB  ripgrep-all$' "$work/2a.out" \
   && grep -q 'pacman -Rns grok-cli$' "$work/2a.out" \
   && ! grep -Eq '  (sway|foot|btop|hyprland|texinfo|iwd|1password|nodejs|archlinuxarm-keyring|mpv|which|bigbase|base|libfoo-git|tiny-tool)$' "$work/2a.out" \
   && [ "$(grep -n 'grok-cli$' "$work/2a.out" | head -n 1 | cut -d: -f1)" -lt "$(grep -n 'ripgrep-all$' "$work/2a.out" | head -n 1 | cut -d: -f1)" ]; then
  ok "budget: refused with the measured size, the budget, the user's own packages largest first (not omarkable's, Omarchy's, data-apps' or dependencies) and the removal command"
else bad "budget: the refusal does not say what to remove" "$work/2a.out"; fi
# the removal command names only as many packages as the overage needs (3 MiB: grok-cli alone)
if grep -q 'sudo env OMARCHY_ALLOW_DIRECT_PACMAN=1 pacman -Rns grok-cli$' "$work/2a.out"; then
  ok "budget: the fix command removes only as many of the largest as needed"
else bad "budget: fix command" "$work/2a.out"; fi
# a size refusal is its own exit code of prepare (7), which the host tells apart from other failures
if early_size_check "$S" >/dev/null 2>&1; then :; fi
if [ "${too_big:-0}" = 1 ] && grep -q '"\$too_big" = 1' "$full/install-full.sh" && grep -q '7 full mode.s system does not fit its slot' "$full/install-full.sh"; then
  ok "budget: prepare exits 7 on a size refusal (documented in the header)"
else bad "budget: no own exit code for a size refusal"; fi
# the final check says the same
if do_size_check "$S" > "$work/2b.out" 2>&1; then bad "a stage over the budget passed the final check" "$work/2b.out"
elif grep -q 'pacman -Rns grok-cli$' "$work/2b.out" && grep -q 'Nothing was written to a slot' "$work/2b.out"; then
  ok "budget: the final check gives the same report"
else bad "budget: final check report" "$work/2b.out"; fi
# a stage that fits passes quietly
OMK_MAX_USED_BYTES=104857600
if early_size_check "$S" > "$work/2c.out" 2>&1 && ! grep -q 'does not fit' "$work/2c.out"; then ok "budget: a stage that fits passes"
else bad "budget: a fitting stage was refused" "$work/2c.out"; fi
# the final check says how much room is left for packages added in light mode (fresh install test:
# 376 MiB on 1.0.1290, nothing said it)
if do_size_check "$S" > "$work/2c2.out" 2>&1 && grep -Eq '^You have 9[0-9] MiB left for packages you add in light mode before installing full mode.$' "$work/2c2.out"; then
  ok "budget: the final check says the room left for the user's own packages"
else bad "budget: no room line" "$work/2c2.out"; fi
# without omarkable's own package list the report says it cannot tell the packages apart (never
# names omarkable's own packages as the user's)
mv "$OMK_PAYLOAD/rootfs/packages.txt" "$work/packages.txt.away"; OMK_MAX_USED_BYTES=2097152
if early_size_check "$S" > "$work/2d.out" 2>&1; then bad "a stage over the budget passed" "$work/2d.out"
elif grep -q 'cannot be listed' "$work/2d.out" && ! grep -Eq '  (sway|foot)$' "$work/2d.out" && ! grep -q 'pacman -Rns' "$work/2d.out"; then
  ok "budget: with omarkable's package list missing, the report says so and names no package to remove"
else bad "budget: report without the package list" "$work/2d.out"; fi
mv "$work/packages.txt.away" "$OMK_PAYLOAD/rootfs/packages.txt"
# the early check runs in both prepare paths right after the data-apps move, before the stock pieces
for fn in prepare_steps prepare_steps_from_image; do
  body=$(sed -n "/^$fn() *{/,/^}/p" "$full/install-full.sh")
  a=$(printf '%s\n' "$body" | grep -n 'do_data_apps "$R"' | head -n 1 | cut -d: -f1)
  e=$(printf '%s\n' "$body" | grep -n 'early_size_check "$R"' | head -n 1 | cut -d: -f1)
  c=$(printf '%s\n' "$body" | grep -n 'do_copy_stock "$R"' | head -n 1 | cut -d: -f1)
  if [ -n "$a" ] && [ -n "$e" ] && [ -n "$c" ] && [ "$a" -lt "$e" ] && [ "$e" -lt "$c" ]; then
    ok "$fn: the budget is checked right after the data-apps move, before the reMarkable pieces"
  else bad "$fn: early_size_check is not between do_data_apps ($a) and do_copy_stock ($c): $e"; fi
done

echo "test-stage-steps: $pass passed, $fail failed"
[ "$fail" = 0 ]
