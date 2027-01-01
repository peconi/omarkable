#!/bin/sh
# Offline tests: no keyboard input reaches a text console (virtual terminal) in full mode, so nothing
# typed on the tablet (a PIN on the lock screen) can reach `login` and land in the journal as a login
# name (docs/full-mode.md, "Keyboards and the text consoles"). Found on the owner's tablet 2026-12-31:
# keys sent to the lock screen right after a reboot also reached getty@tty1, which logged two failed
# logins. Checks: every VT getty masked (install and update), logind spawns none, the session locks the
# VT (keyboard off, graphics, input flushed, switching locked) before seatd and after its teardown, the
# update stops a running VT getty, and the serial getty (recovery over a serial cable) stays.
# Run: sh full/tests/test-ttyleak.sh   (OMK_REPO_UNDER_TEST=DIR tests another checkout)
set -u
here=$(cd "$(dirname "$0")" && pwd -P)
repo=${OMK_REPO_UNDER_TEST:-$(cd "$here/../.." && pwd -P)}
ov=$repo/full/overlay
session=$ov/usr/lib/omarkable/full/session
guard=$ov/usr/lib/omarkable/full/vt-guard
apply=$repo/device/omk-apply.sh
work=$(mktemp -d "${TMPDIR:-/tmp}/omk-ttyleak-test.XXXXXX") || exit 1
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
pass=0; fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && [ -f "$2" ] && sed 's/^/     | /' "$2" | tail -n 30; return 0; }
lno() { n=$(grep -n -F -- "$2" "$1" 2>/dev/null | sed -n '1s/:.*//p'); echo "${n:-0}"; }

# ================================================================ 1. no getty on any VT
masks=$(sed -n 's/^OMK_MASK_IN_FULL="\(.*\)"$/\1/p' "$repo/full/install-full.sh")
missing=
for u in getty@.service getty@tty1.service autovt@.service; do
  case " $masks " in *" $u "*) ;; *) missing="$missing $u" ;; esac
done
if [ -z "$missing" ]; then ok "install and update mask every VT getty: getty@.service, getty@tty1.service, autovt@.service"
else bad "OMK_MASK_IN_FULL lacks:$missing"; fi
case " $masks " in
  *" serial-getty@.service "* | *" getty.target "*) bad "OMK_MASK_IN_FULL masks the serial getty or getty.target (recovery over a serial cable)" ;;
  *) ok "the serial getty and getty.target stay (a serial cable is no tablet keyboard)" ;;
esac
en=$(sed -n 's/^OMK_ENABLE_IN_FULL="\(.*\)"$/\1/p' "$repo/full/install-full.sh")
case " $en " in *getty*|*autovt*) bad "OMK_ENABLE_IN_FULL enables a getty: $en" ;; *) ok "no getty among the units full mode enables" ;; esac
if grep -rIl -E 'agetty|getty@tty|autovt@tty' "$ov/etc/systemd" >/dev/null 2>&1; then
  bad "a unit or drop-in in the overlay starts a VT getty: $(grep -rIl -E 'agetty|getty@tty|autovt@tty' "$ov/etc/systemd")"
else ok "no unit or drop-in in the overlay starts a VT getty"; fi

# logind: no getty spawned on a VT switch (NAutoVTs) and none kept reserved (ReserveVT, 6 by default)
lv() { cat "$ov"/etc/systemd/logind.conf.d/*.conf 2>/dev/null | sed -n "s/^$1=//p" | tail -n 1; }
if [ "$(lv NAutoVTs)" = 0 ] && [ "$(lv ReserveVT)" = 0 ]; then ok "logind: NAutoVTs=0 and ReserveVT=0 (no getty spawned or reserved on any VT)"
else bad "logind: NAutoVTs=[$(lv NAutoVTs)] ReserveVT=[$(lv ReserveVT)]"; fi

# ================================================================ 2. vt-guard against a fake kernel
cat > "$work/harness.py" <<'EOF'
import importlib.machinery, importlib.util, os, struct, sys, io, contextlib, termios
path, case, dev = sys.argv[1], sys.argv[2], sys.argv[3]
os.environ["OMK_VT_DEV"] = dev
loader = importlib.machinery.SourceFileLoader("vtguard", path)
spec = importlib.util.spec_from_loader("vtguard", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
fdname = {}
real_open = os.open
def fake_open(p, flags, *a):
    fd = real_open(p, os.O_RDONLY)
    fdname[fd] = os.path.basename(p); return fd
m.os.open = fake_open
def no_read(*a): raise AssertionError("vt-guard read from a tty")
m.os.read = no_read
calls = []
ACTIVE = int(os.environ.get("FAKE_ACTIVE", "1"))
def fake_ioctl(fd, req, arg=0):
    calls.append("%s %#x %s" % (fdname.get(fd, fd), req, arg if isinstance(arg, int) else "buf"))
    if os.environ.get("FAKE_FAIL") == "%#x" % req: raise OSError(1, "Operation not permitted")
    if req == m.VT_GETSTATE: return struct.pack("HHH", ACTIVE, 0, 0)
    if req in (m.KDGKBMODE, m.KDGETMODE): return struct.pack("i", 4 if req == m.KDGKBMODE else 1)
    return 0
m.ioctl = fake_ioctl
m.tcflush = lambda fd, q: calls.append("%s tcflush %s" % (fdname.get(fd, fd), "in" if q == termios.TCIFLUSH else q))
out = io.StringIO()
with contextlib.redirect_stdout(out):
    rc = m.main(["vt-guard", case])
print("rc", rc); print("\n".join(calls)); print(out.getvalue())
sys.exit(rc)
EOF
g() {   # case active [fail-request]: runs vt-guard with fake ttys tty0, tty1, tty3
  d=$work/dev; rm -rf "$d"; mkdir -p "$d"; : > "$d/tty0"; : > "$d/tty1"; : > "$d/tty3"
  FAKE_ACTIVE=$2 FAKE_FAIL=${3:-} python3 "$work/harness.py" "$guard" "$1" "$d" > "$work/g.out" 2>&1
}
if [ -f "$guard" ] && g lock 3 \
   && grep -qx 'rc 0' "$work/g.out" \
   && grep -qx 'tty1 0x4b45 4' "$work/g.out" && grep -qx 'tty1 0x4b3a 1' "$work/g.out" && grep -qx 'tty1 tcflush in' "$work/g.out" \
   && grep -qx 'tty3 0x4b45 4' "$work/g.out" && grep -qx 'tty3 0x4b3a 1' "$work/g.out" && grep -qx 'tty3 tcflush in' "$work/g.out" \
   && grep -qx 'tty0 0x560b 0' "$work/g.out"; then
  ok "vt-guard lock: tty1 and the active VT get keyboard off (K_OFF), graphics, input flushed; VT switching locked"
else bad "vt-guard lock: the ioctls" "$work/g.out"; fi
if [ -f "$guard" ] && g lock 1 && grep -qx 'rc 0' "$work/g.out" && ! grep -q '^tty3' "$work/g.out" \
   && [ "$(grep -c '^tty1 0x4b45 4$' "$work/g.out")" = 1 ]; then
  ok "vt-guard lock: active VT 1 is locked once"
else bad "vt-guard lock: active VT 1" "$work/g.out"; fi
if [ -f "$guard" ] && ! g lock 1 0x4b45 && grep -qx 'rc 1' "$work/g.out" \
   && grep -qx 'tty1 0x4b3a 1' "$work/g.out" && grep -qx 'tty1 tcflush in' "$work/g.out" && grep -qx 'tty0 0x560b 0' "$work/g.out"; then
  ok "vt-guard lock: a VT whose keyboard cannot be turned off fails (exit 1), never a silent pass; the other steps still run"
else bad "vt-guard lock: a failed KDSKBMODE" "$work/g.out"; fi
d=$work/novt; rm -rf "$d"; mkdir -p "$d"
if [ -f "$guard" ] && python3 "$work/harness.py" "$guard" lock "$d" > "$work/g.out" 2>&1 && grep -qx 'rc 0' "$work/g.out" \
   && grep -q 'no virtual terminals' "$work/g.out"; then
  ok "vt-guard lock: a kernel without VTs has nothing to guard (exit 0)"
else bad "vt-guard lock: no /dev/tty0" "$work/g.out"; fi
if [ -f "$guard" ] && g status 1 && grep -qx 'tty1 keyboard=off display=graphics' "$work/g.out"; then
  ok "vt-guard status: names each guarded VT's keyboard and display mode"
else bad "vt-guard status" "$work/g.out"; fi
if [ -x "$guard" ] && head -n 1 "$guard" | grep -qx '#!/usr/bin/env python3'; then ok "vt-guard is executable (python3)"
else bad "vt-guard is missing or not executable"; fi

# ================================================================ 3. the session locks the VT around seatd
s_guard=$(lno "$session" 'vt_guard &'); s_seatd=$(lno "$session" '/usr/bin/seatd -g seat')
if [ "$s_guard" -gt 0 ] && [ "$s_seatd" -gt "$s_guard" ] && grep -q '^VT_GUARD=/usr/lib/omarkable/full/vt-guard$' "$session"; then
  ok "session: locks the VT before seatd starts (line $s_guard < $s_seatd), in the background (no start delay)"
else bad "session: the VT lock before seatd (guard line $s_guard, seatd line $s_seatd)"; fi
# The teardown: seatd hands the VT back in text mode with the keyboard on when sway ends, so the
# teardown locks it again after seatd is gone (TERM, then KILL).
fn=$(sed -n '/^vt_guard() {/,/^}/p; /^teardown() {/,/^}/p' "$session")
mkdir -p "$work/td"; FAKE=$work/td; export FAKE; : > "$FAKE/calls"
printf '#!/bin/sh\necho "vt-guard $*" >> "$FAKE/calls"\n' > "$work/td/fake-guard"; chmod +x "$work/td/fake-guard"
sh -c "
LOGS=$work/td; VT_GUARD=$work/td/fake-guard; GONE_TICKS=1; PANEL_PID=; SWAY_PID=; SEATD_PID=; WARM_PID=
log() { :; }; timeout() { :; }; stop_portals() { :; }; wait_gone() { :; }
kill() { echo \"kill \$*\" >> \"\$FAKE/calls\"; }
end_desktop_sessions() { echo \"end_desktop_sessions \$*\" >> \"\$FAKE/calls\"; }
$fn
SEATD_PID=4242
teardown" > "$work/td/out" 2>&1
k=$(lno "$FAKE/calls" 'kill -KILL 4242'); e=$(lno "$FAKE/calls" 'end_desktop_sessions KILL'); v=$(lno "$FAKE/calls" 'vt-guard lock')
if [ "$v" -gt 0 ] && [ "$v" -gt "$k" ] && [ "$v" -gt "$e" ] && [ "$k" -gt 0 ]; then
  ok "session teardown: locks the VT again after seatd is gone (seatd turns the keyboard back on as it ends)"
else bad "session teardown: vt-guard after seatd (kill line $k, end line $e, guard line $v)" "$FAKE/calls"; fi

# ================================================================ 4. the update stops a running VT getty
fn=$(sed -n '/^stop_vt_gettys() {/,/^}/p' "$apply")
mkdir -p "$work/up/bin"; FAKE=$work/up; export FAKE; : > "$FAKE/calls"
cat > "$work/up/bin/systemctl" <<'EOF'
#!/bin/sh
echo "systemctl $*" >> "$FAKE/calls"
case "$*" in
  "list-units --plain --no-legend --state=active getty@* autovt@*")
    printf 'getty@tty1.service loaded active running Getty on tty1\nautovt@tty6.service loaded active running Getty on tty6\nserial-getty@ttymxc0.service loaded active running Serial Getty on ttymxc0\n' ;;
esac
exit 0
EOF
printf '#!/bin/sh\necho "vt-guard $*" >> "$FAKE/calls"\n' > "$work/up/fake-guard"; chmod +x "$work/up/bin/systemctl" "$work/up/fake-guard"
PATH="$work/up/bin:$PATH" bash -c "log() { echo \"log \$*\" >> \"\$FAKE/calls\"; }
$fn
VT_GUARD=$work/up/fake-guard stop_vt_gettys" > "$work/up/out" 2>&1
if [ -n "$fn" ] && grep -qx 'systemctl stop getty@tty1.service autovt@tty6.service' "$FAKE/calls" \
   && ! grep -q 'stop.*serial-getty' "$FAKE/calls" && grep -qx 'vt-guard lock' "$FAKE/calls" \
   && [ "$(lno "$FAKE/calls" 'vt-guard lock')" -gt "$(lno "$FAKE/calls" 'systemctl stop')" ]; then
  ok "update: stops the running VT gettys (never the serial one), then locks the VT (systemd's TTYReset turns it back to text)"
else bad "update: stop_vt_gettys" "$FAKE/calls"; fi
m=$(lno "$apply" 'omk_mask_units / $OMK_MASK_IN_FULL'); c=$(grep -n -x '      stop_vt_gettys' "$apply" | sed -n '1s/:.*//p'); c=${c:-0}
if [ "$m" -gt 0 ] && [ "$c" -gt "$m" ]; then ok "update: stop_vt_gettys runs after the masks are in place"
else bad "update: stop_vt_gettys call (mask loop line $m, call line $c)"; fi

echo "test-ttyleak: $pass passed, $fail failed"
[ "$fail" = 0 ]
