#!/usr/bin/env bash
# tools/tests/test-image.sh: the base image tools against fakes (docs/images.md): the signed index
# (tools/image/index.sh: add, sign, verify, pick), the publisher (tools/image/publish.sh) against two
# fake rsync-only mirrors behind a fake rsync (dry run, both mirrors, a corrupt upload, a mirror down,
# mirrors that disagree, no shell command on a mirror) and over plain ssh with one plain command per
# call (a fake of the mirror account's forced command, with and without the file verbs, and a stock server
# that must get the same lines), with the method detected (rsync tried first), the audit (tools/image/audit.sh: a clean tree passes, each kind of per-device or
# personal data fails it, the leak scanner's pattern format), and the installer side (host/image.sh:
# mirror fallback on a missing index, a bad signature or a corrupt download, the pick by channel and
# reMarkable OS, GitHub as the last-resort source against a fake github.com that redirects). Runs on macOS and Linux, bash 3.2 or newer; needs ssh-keygen and curl (file:// URLs).
set -u
REPO=$(cd "$(dirname "$0")/../.." && pwd -P)
W=$(mktemp -d "${TMPDIR:-/tmp}/omk-image-test.XXXXXX") || exit 1
W=$(cd "$W" && pwd -P)
trap 'rm -rf "$W"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && [ -f "$2" ] && sed 's/^/     | /' "$2" | tail -n 25; }
IDX=$REPO/tools/image/index.sh PUB=$REPO/tools/image/publish.sh AUD=$REPO/tools/image/audit.sh
sha() { (sha256sum "$1" 2>/dev/null || shasum -a 256 "$1") | cut -d' ' -f1; }
size() { wc -c <"$1" | tr -d ' '; }

# ---- a signing key and its allowed signers file (made here; never the project's real key)
ssh-keygen -q -t ed25519 -N '' -C test -f "$W/key" </dev/null || { echo "ssh-keygen failed" >&2; exit 1; }
printf 'omarkable-images namespaces="omarkable-image" %s\n' "$(cut -d' ' -f1,2 "$W/key.pub")" >"$W/signers"
ssh-keygen -q -t ed25519 -N '' -C other -f "$W/other" </dev/null
printf 'omarkable-images namespaces="omarkable-image" %s\n' "$(cut -d' ' -f1,2 "$W/other.pub")" >"$W/other-signers"

# ---- a fake build output
mkbuild() {   # dir version -> archive, build record, audit report
  local d=$1 v=$2 f
  mkdir -p "$d"; f=omarkable-base-$v-aarch64.tar.gz
  printf 'fake base image %s\n' "$v" >"$d/$f"
  printf 'version=%s\nchannel=stable\nfile=%s\nsha256=%s\nsize=%s\ntree_kib=2400000\nbuilt_utc=2026-12-27T21:00:00Z\n' "$v" "$f" "$(sha "$d/$f")" "$(size "$d/$f")" >"$d/build-$v.env"
  printf 'AUDIT OK: no per-device or personal data found\n' >"$d/audit-$v.txt"
}
mkbuild "$W/out" v1.0.600-aaaaaaa
mkbuild "$W/out" v1.0.612-bbbbbbb

# ---- 1. index: add, replace, sign, verify, tamper, pick
I=$W/index.txt
bash "$IDX" add "$I" "$W/out/build-v1.0.600-aaaaaaa.env" --tested-os 3.29.1.0 >/dev/null 2>&1
bash "$IDX" add "$I" "$W/out/build-v1.0.612-bbbbbbb.env" --tested-os 3.29.1.0,3.30.0.0 --min-os 3.29.1.0 >/dev/null 2>&1
bash "$IDX" add "$I" "$W/out/build-v1.0.612-bbbbbbb.env" --tested-os 3.29.1.0,3.30.0.0 --min-os 3.29.1.0 >/dev/null 2>&1
if [ "$(grep -c '^image ' "$I")" = 2 ] && grep -q '^format=1$' "$I" && grep -q 'version=v1.0.612-bbbbbbb channel=stable file=omarkable-base-v1.0.612-bbbbbbb-aarch64.tar.gz sha256=' "$I" \
   && grep -q 'min_remarkable_os=3.29.1.0 tested_remarkable_os=3.29.1.0,3.30.0.0' "$I"; then
  ok "index add: one line per image, the same version replaced, every field (version, channel, file, sha256, size, created, min and tested OS)"
else bad "index add" "$I"; fi
bash "$IDX" sign "$I" "$W/key" >"$W/o1" 2>&1
if [ -s "$I.sig" ] && grep -q '^signed_utc=20' "$I" && bash "$IDX" verify "$I" "$W/signers" >/dev/null 2>&1; then ok "index sign and verify (ssh-keygen -Y, namespace omarkable-image)"; else bad "index sign/verify" "$W/o1"; fi
if ! bash "$IDX" verify "$I" "$W/other-signers" >/dev/null 2>&1; then ok "index verify refuses a signature by a key not in the signers file"; else bad "verify accepted another key"; fi
cp "$I" "$W/tampered.txt"; cp "$I.sig" "$W/tampered.txt.sig"; sed -i.b 's/size=[0-9]*/size=1/' "$W/tampered.txt"
if ! bash "$IDX" verify "$W/tampered.txt" "$W/signers" >/dev/null 2>&1; then ok "index verify refuses a changed index"; else bad "verify accepted a tampered index"; fi
p1=$(bash "$IDX" pick "$I" stable 3.29.1.0 2>/dev/null); p2=$(bash "$IDX" pick "$I" stable 3.30.0.0 2>/dev/null)
p3=$(bash "$IDX" pick "$I" stable 3.31.0.0 2>/dev/null); p4=$(bash "$IDX" pick "$I" stable 3.31.0.0 --allow-untested 2>/dev/null)
p5=$(bash "$IDX" pick "$I" beta 3.29.1.0 2>/dev/null); p6=$(bash "$IDX" pick "$I" stable 3.28.0.0 --allow-untested 2>/dev/null)
case "$p1|$p2|$p3|$p5|$p6" in
  *v1.0.612-bbbbbbb*'|'*v1.0.612-bbbbbbb*'|||') ok "index pick: the highest version tested on the tablet's OS; none for an untested OS, another channel, or an OS older than min" ;;
  *) bad "index pick gave '$p1' '$p2' '$p3' '$p5' '$p6'" ;;
esac
case $p4 in *v1.0.612-bbbbbbb*) ok "index pick --allow-untested takes an image whose min OS is not newer" ;; *) bad "pick --allow-untested gave '$p4'" ;; esac
printf 'format=1\nimage version=v9.9.9-zzzzzzz channel=stable file=../evil sha256=%064d size=1 tested_remarkable_os=3.29.1.0\n' 0 >"$W/evil.txt"
if ! bash "$IDX" pick "$W/evil.txt" stable 3.29.1.0 >/dev/null 2>&1; then ok "index pick skips a line with a path in its file name"; else bad "pick took ../evil"; fi

# ---- 2. publish: two fake rsync-only mirrors (a fake rsync maps HOST:/PATH to a local folder)
mkdir -p "$W/fakebin" "$W/mirrors/mirror-a" "$W/mirrors/mirror-b"
REAL_RSYNC=rsync; [ -x /opt/homebrew/bin/rsync ] && REAL_RSYNC=/opt/homebrew/bin/rsync
cat >"$W/fakebin/rsync" <<FAKE
#!/bin/sh
# fake rsync for rsync-only mirrors: HOST:/PATH becomes \$FAKE_MIRRORS/HOST/PATH; -e is dropped.
# FAKE_RSYNC_DOWN=HOST refuses that host; FAKE_RSYNC_CORRUPT=HOST stores other bytes for an upload to it;
# --delay-updates together with --partial-dir discards the files and exits 0 (what rrsync does).
# FAKE_RSYNC_NONE="HOST ...": a server without rsync (the remote shell finds no rsync).
echo "rsync \$*" >> "\$FAKE_RSYNC_LOG"
host= dry=0 delay=0 partial=0 uploads=0 src= dest=
for a in "\$@"; do
  case \$a in -n) dry=1 ;; --delay-updates) delay=1 ;; --partial-dir=*) partial=1 ;; esac
done
[ "\$delay\$partial" = 11 ] && exit 0
set -- "\$@" ENDMARK
while [ "\$1" != ENDMARK ]; do
  a=\$1; shift
  case \$a in
    -e) shift; continue ;;
    *:/*) host=\${a%%:*}; [ "\$host" = "\${FAKE_RSYNC_DOWN:-}" ] && { echo "ssh: connect to host \$host: Connection refused" >&2; exit 255; }
          case " \${FAKE_RSYNC_NONE:-} " in *" \$host "*) printf 'sh: 1: rsync: not found\\nrsync: connection unexpectedly closed (0 bytes received so far) [Receiver]\\n' >&2; exit 12 ;; esac
          a=\$FAKE_MIRRORS/\$host/\${a#*:/}
          [ "\$dry" = 0 ] && case \$a in */) uploads=1; dest=\$a ;; esac ;;
    -*) ;;
    *) src=\$a ;;
  esac
  set -- "\$@" "\$a"
done
shift
$REAL_RSYNC "\$@"; rc=\$?
if [ "\$rc" = 0 ] && [ "\$uploads" = 1 ] && [ "\$host" = "\${FAKE_RSYNC_CORRUPT:-}" ]; then
  echo corrupt > "\$dest\$(basename "\$src")"
fi
exit \$rc
FAKE
chmod +x "$W/fakebin/rsync"
printf 'target mirror-a mirror-a.example:/images method=rsync\ntarget mirror-b mirror-b.example:/images method=rsync\nssh_config /dev/null\nsign_key %s\n' "$W/key" >"$W/publish.conf"
export FAKE_RSYNC_LOG=$W/rsync.log FAKE_MIRRORS=$W/mirrors
A=$W/mirrors/mirror-a.example/images B=$W/mirrors/mirror-b.example/images
mkdir -p "$A" "$B"
pubrun() { OMK_PUBLISH_RSYNC=$W/fakebin/rsync bash "$PUB" --config "$W/publish.conf" --tested-os 3.29.1.0 "$@"; }
: >"$FAKE_RSYNC_LOG"
pubrun "$W/out" v1.0.600-aaaaaaa >"$W/p0" 2>&1; rc=$?
if [ $rc = 0 ] && grep -q 'dry run: nothing was changed' "$W/p0" && [ -z "$(find "$A" "$B" -type f)" ] && ! grep -q -- '--partial-dir' "$FAKE_RSYNC_LOG"; then
  ok "publish: a dry run by default, nothing uploaded"
else bad "publish dry run (rc=$rc)" "$W/p0"; fi
pubrun --execute "$W/out" v1.0.600-aaaaaaa >"$W/p1" 2>&1; rc=$?
f=omarkable-base-v1.0.600-aaaaaaa-aarch64.tar.gz
if [ $rc = 0 ] && cmp -s "$W/out/$f" "$A/$f" && cmp -s "$W/out/$f" "$B/$f" && cmp -s "$A/index.txt" "$B/index.txt" \
   && bash "$IDX" verify "$A/index.txt" "$W/signers" >/dev/null 2>&1 && grep -q 'version=v1.0.600-aaaaaaa' "$B/index.txt"; then
  ok "publish --execute: the image on both mirrors, verified, then the same signed index on both (rsync only)"
else bad "publish to two mirrors (rc=$rc)" "$W/p1"; fi
up=$(grep -n -- "--partial-dir=.rsync-partial .*/$f mirror-b.example:/images/" "$FAKE_RSYNC_LOG" | head -n 1 | cut -d: -f1)
ix=$(grep -n -- "--delay-updates .*index.txt .*index.txt.sig mirror-a.example:/images/" "$FAKE_RSYNC_LOG" | head -n 1 | cut -d: -f1)
if [ -n "$up" ] && [ -n "$ix" ] && [ "$up" -lt "$ix" ] && grep -q -- "-rtc -n -i .*$f mirror-a.example:/images/$f" "$FAKE_RSYNC_LOG" \
   && ! grep -q -- '--delay-updates.*--partial-dir\|--partial-dir.*--delay-updates' "$FAKE_RSYNC_LOG" && ! grep -qE 'sha256sum|cat >| mv ' "$FAKE_RSYNC_LOG"; then
  ok "publish: images verified by checksum (rsync -c -n) before the index, the index and signature in one --delay-updates rsync, no shell command on a mirror"
else bad "publish order (upload $up, index $ix)" "$FAKE_RSYNC_LOG"; fi
cp "$A/index.txt" "$W/idx-before"
FAKE_RSYNC_CORRUPT=mirror-b.example pubrun --execute "$W/out" v1.0.612-bbbbbbb >"$W/p2" 2>&1; rc=$?
if [ $rc != 0 ] && grep -q 'mirror-b: the upload does not match; no index was changed' "$W/p2" && cmp -s "$W/idx-before" "$A/index.txt" && cmp -s "$W/idx-before" "$B/index.txt"; then
  ok "publish: a corrupt upload on the second mirror stops the run; neither index changes"
else bad "publish with a corrupt upload (rc=$rc)" "$W/p2"; fi
FAKE_RSYNC_DOWN=mirror-b.example pubrun --execute "$W/out" v1.0.612-bbbbbbb >"$W/p3" 2>&1; rc=$?
if [ $rc != 0 ] && grep -q 'mirror-b (mirror-b.example:/images) does not answer' "$W/p3" && cmp -s "$W/idx-before" "$A/index.txt"; then
  ok "publish: a mirror that does not answer stops the run before any upload"
else bad "publish with a mirror down (rc=$rc)" "$W/p3"; fi
cp "$B/index.txt" "$W/idx-b"; echo "format=1" >"$B/index.txt"
pubrun --execute "$W/out" v1.0.612-bbbbbbb >"$W/p4" 2>&1; rc=$?
if [ $rc != 0 ] && grep -q 'the targets hold different indexes' "$W/p4"; then ok "publish: refuses mirrors whose indexes differ"; else bad "publish with differing indexes (rc=$rc)" "$W/p4"; fi
cp "$W/idx-b" "$B/index.txt"
printf 'AUDIT FAILED: 1 finding(s)\n' >"$W/out/audit-v1.0.612-bbbbbbb.txt"
pubrun --execute "$W/out" v1.0.612-bbbbbbb >"$W/p5" 2>&1; rc=$?
if [ $rc != 0 ] && grep -q 'does not end in AUDIT OK' "$W/p5"; then ok "publish: refuses an image without a clean audit"; else bad "publish without a clean audit (rc=$rc)" "$W/p5"; fi
printf 'AUDIT OK: no per-device or personal data found\n' >"$W/out/audit-v1.0.612-bbbbbbb.txt"
pubrun --execute "$W/out" v1.0.612-bbbbbbb >"$W/p6" 2>&1; rc=$?
if [ $rc = 0 ] && [ "$(grep -c '^image ' "$A/index.txt")" = 2 ] && cmp -s "$A/index.txt" "$B/index.txt"; then
  ok "publish: a second image joins the index the mirrors already hold"
else bad "publish a second image (rc=$rc)" "$W/p6"; fi

# ---- 2b. publish over plain ssh: one plain command per ssh call, no shell (the mirror account's forced command; the
# fake below plays it), the same lines on a stock server (the fake runs them with sh), the file verbs (cat > PATH,
# sha256sum, mv) only where the server runs them, and the method detected with rsync tried first.
cat >"$W/fakebin/ssh" <<'FAKE'
#!/usr/bin/env python3
# fake ssh. FAKE_SSH_DOWN=HOST: connection refused. FAKE_SSH_RRSYNC="HOST ...": refuses every command (rrsync).
# FAKE_SSH_CP="HOST ...": the CP forced command: ONE plain command per call, no shell; allowed: true, test -e P,
# mkdir [-p] D, rm [-rf] P, ls [-l|-la|-1] [P], tar -xf - [-C D] (opt v, z); with FAKE_SSH_FILEVERBS=1 also
# cat > P, cat P, sha256sum P (printing the absolute path, as CP's does), mv [-f] A B, chmod 644 FILE...,
# chmod 755 DIR... Anything else, and any shell syntax even quoted, is refused (rc 1, a REFUSED line in the log).
# Paths must be absolute below FAKE_CP_ROOT. FAKE_SSH_STRICT=1: a fork with a strict umask (cat > writes 0600,
# mkdir makes 0700). FAKE_UPLOAD_CORRUPT=HOST stores other bytes for every image (omarkable-base-*) written there.
# Other hosts: a stock server, whose login shell (sh -c) runs the command.
import hashlib, os, shlex, shutil, subprocess, sys, tempfile
a = sys.argv[1:]
i = 0
while i < len(a) and a[i].startswith('-'):
    i += 2 if a[i] in ('-o', '-F', '-l', '-i', '-p') else 1
host, cmd = a[i], ' '.join(a[i + 1:])
def log(s):
    with open(os.environ['FAKE_RSYNC_LOG'], 'a') as f:
        f.write(s + '\n')
log('ssh %s %s' % (host, cmd))
env = os.environ.get
if host == env('FAKE_SSH_DOWN'):
    sys.stderr.write('ssh: connect to host %s: Connection refused\n' % host); sys.exit(255)
if host in env('FAKE_SSH_RRSYNC', '').split():
    sys.stderr.write('/usr/bin/rrsync: SSH_ORIGINAL_COMMAND is not set or not an rsync command\n'); sys.exit(1)
if host not in env('FAKE_SSH_CP', '').split():
    os.execvp('sh', ['sh', '-c', cmd])
def refuse(why):
    log('REFUSED %s %s (%s)' % (host, cmd, why))
    sys.stderr.write('omarkable-push: refused: %s\n' % why); sys.exit(1)
fv = env('FAKE_SSH_FILEVERBS') == '1'
strict = env('FAKE_SSH_STRICT') == '1'
corrupt = host == env('FAKE_UPLOAD_CORRUPT')
root = os.path.realpath(env('FAKE_CP_ROOT'))
bad = set(';&|<>$`(){}[]*?~#\\\n')
if fv and cmd.startswith('cat > '):
    if any(c in bad for c in cmd[6:]): refuse('no shell syntax')
    w = ['cat>'] + shlex.split(cmd[6:])
else:
    if any(c in bad for c in cmd): refuse('no shell here, so no shell syntax')
    w = shlex.split(cmd)
if not w: sys.exit(0)
def P(p):
    if not p.startswith('/'): refuse('absolute paths only')
    r = os.path.normpath(p)
    if r != root and not r.startswith(root + '/'): refuse('outside the folder')
    return r
prog, args = w[0], w[1:]
if prog == 'true' and not args: sys.exit(0)
if prog == 'test' and len(args) == 2 and args[0] == '-e': sys.exit(0 if os.path.lexists(P(args[1])) else 1)
if prog == 'mkdir' and args:
    for d in [x for x in args if x != '-p']:
        r = P(d); new = not os.path.isdir(r)
        os.makedirs(r, exist_ok=True)
        if strict and new: os.chmod(r, 0o700)
    sys.exit(0)
if prog == 'rm' and args and all(x in ('-r', '-f', '-rf', '-fr', '-R') for x in args if x.startswith('-')):
    for p in [x for x in args if not x.startswith('-')]:
        r = P(p)
        if os.path.isdir(r) and not os.path.islink(r): shutil.rmtree(r)
        elif os.path.lexists(r): os.unlink(r)
    sys.exit(0)
if prog == 'ls' and all(x in ('-l', '-la', '-1', '-a') for x in args if x.startswith('-')):
    sys.exit(subprocess.call(['ls'] + [x if x.startswith('-') else P(x) for x in args]))
if prog == 'tar' and len(args) in (2, 4) and args[0].startswith('-x') and args[0].endswith('f') \
        and set(args[0][2:-1]) <= set('vz') and args[1] == '-' and (len(args) == 2 or args[2] == '-C'):
    dest = P(args[3]) if len(args) == 4 else root
    tmp = tempfile.mkdtemp(dir=dest)
    rc = subprocess.call(['tar', '-x' + ('z' if 'z' in args[0] else '') + 'f', '-', '-C', tmp])
    for d, _, fs in os.walk(tmp):
        for f in fs:
            src = os.path.join(d, f); dst = os.path.join(dest, os.path.relpath(src, tmp))
            if corrupt and f.startswith('omarkable-base-'):
                with open(src, 'wb') as o: o.write(b'corrupt\n')
            os.makedirs(os.path.dirname(dst), exist_ok=True); os.replace(src, dst); os.chmod(dst, 0o644)
    shutil.rmtree(tmp); sys.exit(rc)
if fv and prog == 'cat>' and len(args) == 1:
    data = sys.stdin.buffer.read()
    with open(P(args[0]), 'wb') as o: o.write(b'corrupt\n' if corrupt and 'omarkable-base-' in args[0] else data)
    if strict: os.chmod(P(args[0]), 0o600)
    sys.exit(0)
if fv and prog == 'cat' and len(args) == 1:
    r = P(args[0])
    if not os.path.isfile(r): sys.stderr.write('cat: %s: No such file or directory\n' % args[0]); sys.exit(1)
    with open(r, 'rb') as f: sys.stdout.buffer.write(f.read())
    sys.exit(0)
if fv and prog == 'sha256sum' and len(args) == 1:
    r = P(args[0])
    if not os.path.isfile(r): sys.stderr.write('sha256sum: %s: No such file or directory\n' % args[0]); sys.exit(1)
    with open(r, 'rb') as f: print('%s  %s' % (hashlib.sha256(f.read()).hexdigest(), r))
    sys.exit(0)
if fv and prog == 'mv' and len([x for x in args if x != '-f']) == 2:
    s, d = [P(x) for x in args if x != '-f']
    if not os.path.lexists(s): sys.stderr.write('mv: cannot stat %s\n' % s); sys.exit(1)
    os.replace(s, d); sys.exit(0)
if fv and prog == 'chmod' and len(args) >= 2 and args[0] in ('644', '0644', '755', '0755'):
    for p in args[1:]:
        r = P(p)
        if not os.path.lexists(r): sys.stderr.write('chmod: %s: No such file or directory\n' % p); sys.exit(1)
        if os.path.isdir(r) != args[0].endswith('755'): refuse('chmod 644 takes files, chmod 755 folders')
    for p in args[1:]: os.chmod(P(p), 0o755 if args[0].endswith('755') else 0o644)
    sys.exit(0)
refuse('%s is not allowed' % prog)
FAKE
chmod +x "$W/fakebin/ssh"
export FAKE_CP_ROOT=$W
mkbuild "$W/out" v1.0.620-ccccccc
CA=$W/mirrors/cp-a.example/images CB=$W/mirrors/cp-b.example/images CC=$W/mirrors/cp-c.example/images CD=$W/mirrors/cp-d.example/images
SA=$W/stock-a/images SB=$W/stock-b/images
cpconf() {   # file, then per target: NAME DIR [extra options]
  local out=$1; shift; : >"$out"
  while [ $# -ge 2 ]; do printf 'target %s %s.example:/images ssh_path=%s %s\n' "$1" "$1" "$2" "${3:-}" >>"$out"; shift 3; done
  printf 'ssh_config /dev/null\nsign_key %s\n' "$W/key" >>"$out"
}
cpconf "$W/cp-ab.conf" cp-a "$CA" '' cp-b "$CB" ''
cpconf "$W/cp-ab-url.conf" cp-a "$CA" "url=file://$CA" cp-b "$CB" "url=file://$CB"
cpconf "$W/cp-cd.conf" cp-c "$CC" '' cp-d "$CD" ''
cpconf "$W/stock.conf" stock-a "$SA" '' stock-b "$SB" ''
cppub() { OMK_PUBLISH_SSH=$W/fakebin/ssh OMK_PUBLISH_RSYNC=$W/fakebin/rsync bash "$PUB" --tested-os 3.29.1.0 --config "$@"; }
shell_free() {   # every ssh command is one plain command, chmod only as chmod 644 /FILE or chmod 755 /DIR; the CP fake refused nothing but the file verbs it does not run yet
  local badchmod
  badchmod=$(grep -E '^ssh [^ ]* chmod( |$)' "$FAKE_RSYNC_LOG" | grep -vE '^ssh [^ ]* chmod (644|755) /[^ ]+$')
  [ -z "$badchmod" ] && ! grep '^REFUSED' "$FAKE_RSYNC_LOG" | grep -v -e 'omk-probe-' -e '(cat is not allowed)$' -e '(sha256sum is not allowed)$' -e '(mv is not allowed)$' | grep -q . && ! grep -E '^ssh ' "$FAKE_RSYNC_LOG" | sed 's/^ssh [^ ]* cat > /ssh h cat /' | grep -q '[;&|<>$`(){}*?~#\\]' \
    && ! grep -qE '^ssh [^ ]* (echo|sh|bash|cp|printf)( |$)|^scp|^sftp' "$FAKE_RSYNC_LOG"
}
lno() { grep -n -x -F "$1" "$FAKE_RSYNC_LOG" | head -n 1 | cut -d: -f1; }   # line number of an exact log line
fmode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
f=omarkable-base-v1.0.600-aaaaaaa-aarch64.tar.gz
: >"$FAKE_RSYNC_LOG"
FAKE_SSH_CP="cp-a.example cp-b.example" FAKE_RSYNC_NONE="cp-a.example cp-b.example" cppub "$W/cp-ab.conf" --ssh --execute "$W/out" v1.0.600-aaaaaaa >"$W/s1" 2>&1; rc=$?
if [ $rc = 0 ] && grep -q 'cp-a (ssh) cp-b (ssh)' "$W/s1" && cmp -s "$W/out/$f" "$CA/$f" && cmp -s "$W/out/$f" "$CB/$f" && cmp -s "$CA/index.txt" "$CB/index.txt" \
   && bash "$IDX" verify "$CB/index.txt" "$W/signers" >/dev/null 2>&1 && shell_free && grep -q "^ssh cp-a.example tar -xf - -C $CA\$" "$FAKE_RSYNC_LOG" \
   && grep -q 'SKIP.*cp-b.*sha256sum' "$W/s1" && ! grep -q -- '--partial-dir' "$FAKE_RSYNC_LOG" && ! grep -q '^ssh [^ ]* chmod' "$FAKE_RSYNC_LOG"; then
  ok "publish --ssh on a one-command server without the file verbs (CP today): tar streams, verify SKIPPED with a reason, the same signed index on both, no shell syntax, echo, chmod or scp"
else bad "publish --ssh, CP without file verbs (rc=$rc)" "$W/s1"; fi
: >"$FAKE_RSYNC_LOG"
FAKE_SSH_CP="cp-c.example cp-d.example" FAKE_SSH_FILEVERBS=1 FAKE_SSH_STRICT=1 FAKE_RSYNC_NONE="cp-c.example cp-d.example" cppub "$W/cp-cd.conf" --ssh --execute "$W/out" v1.0.600-aaaaaaa >"$W/s2" 2>&1; rc=$?
up=$(lno "ssh cp-d.example cat > $CD/$f.partial")
ix=$(lno "ssh cp-c.example mv -f $CC/index.txt.partial $CC/index.txt")
sg=$(lno "ssh cp-c.example mv -f $CC/index.txt.sig.partial $CC/index.txt.sig")
dm=$(lno "ssh cp-c.example chmod 755 $CC") ic=$(lno "ssh cp-c.example cat > $CC/$f.partial")
rb=$(lno "ssh cp-c.example sha256sum $CC/$f.partial") fm=$(lno "ssh cp-c.example chmod 644 $CC/$f.partial") mvi=$(lno "ssh cp-c.example mv -f $CC/$f.partial $CC/$f")
xm=$(lno "ssh cp-c.example chmod 644 $CC/index.txt.partial") sm=$(lno "ssh cp-c.example chmod 644 $CC/index.txt.sig.partial")
modes=$(for p in "$CC" "$CD"; do fmode "$p"; for n in "$f" index.txt index.txt.sig; do fmode "$p/$n"; done; done | tr '\n' ' ')
if [ $rc = 0 ] && cmp -s "$W/out/$f" "$CC/$f" && cmp -s "$W/out/$f" "$CD/$f" && cmp -s "$CC/index.txt" "$CD/index.txt" && bash "$IDX" verify "$CD/index.txt" "$W/signers" >/dev/null 2>&1 \
   && shell_free && [ -z "$(find "$CC" "$CD" -name '*.partial' -o -name 'omk-probe*')" ] && [ -n "$rb" ] && [ -n "$mvi" ] \
   && [ -n "$up" ] && [ -n "$ix" ] && [ -n "$sg" ] && [ "$up" -lt "$ix" ] && [ "$ix" -lt "$sg" ] && ! grep -q SKIP "$W/s2"; then
  ok "publish --ssh with the file verbs: cat > NAME.partial, sha256sum read back, mv -f into place (index.txt, then its signature), every image before any index"
else bad "publish --ssh, CP with file verbs (rc=$rc, up $up ix $ix sig $sg)" "$W/s2"; fi
if [ $rc = 0 ] && [ -n "$dm" ] && [ -n "$ic" ] && [ "$dm" -lt "$ic" ] && [ -n "$fm" ] && [ "$rb" -lt "$fm" ] && [ "$fm" -lt "$mvi" ] \
   && [ -n "$xm" ] && [ -n "$sm" ] && [ "$xm" -lt "$ix" ] && [ "$sm" -lt "$sg" ] && [ "$modes" = "755 644 644 644 755 644 644 644 " ]; then
  ok "publish --ssh on a strict umask (0600 files, 0700 folders): chmod 755 DIR and chmod 644 NAME.partial, each its own call before the rename; everything served 0755/0644"
else bad "publish --ssh, chmod on a strict umask (dir $dm<$ic, file $rb<$fm<$mvi, index $xm<$ix, sig $sm<$sg, modes $modes)" "$W/s2"; fi
grep '^ssh cp-c.example ' "$FAKE_RSYNC_LOG" | sed "s#$CC#DIR#g; s#omk-probe-[0-9]*#omk-probe-N#g; s#^ssh [^ ]* ##" >"$W/lines-cp"
: >"$FAKE_RSYNC_LOG"
FAKE_RSYNC_NONE="stock-a.example stock-b.example" cppub "$W/stock.conf" --ssh --execute "$W/out" v1.0.600-aaaaaaa >"$W/s3" 2>&1; rc=$?
grep '^ssh stock-a.example ' "$FAKE_RSYNC_LOG" | sed "s#$SA#DIR#g; s#omk-probe-[0-9]*#omk-probe-N#g; s#^ssh [^ ]* ##" >"$W/lines-stock"
if [ $rc = 0 ] && cmp -s "$W/out/$f" "$SB/$f" && cmp -s "$SA/index.txt" "$SB/index.txt" && [ -s "$W/lines-cp" ] && cmp -s "$W/lines-cp" "$W/lines-stock"; then
  ok "publish --ssh: a stock server's login shell gets exactly the lines the one-command server ran"
else bad "publish --ssh on a stock server (rc=$rc)" "$W/s3"; diff "$W/lines-cp" "$W/lines-stock" | head -n 10; fi
cp "$CC/index.txt" "$W/sidx"
FAKE_SSH_CP="cp-c.example cp-d.example" FAKE_SSH_FILEVERBS=1 FAKE_RSYNC_NONE="cp-c.example cp-d.example" FAKE_UPLOAD_CORRUPT=cp-d.example \
  cppub "$W/cp-cd.conf" --ssh --execute "$W/out" v1.0.612-bbbbbbb >"$W/s4" 2>&1; rc=$?
if [ $rc != 0 ] && grep -q 'cp-d: the upload does not match; no index was changed' "$W/s4" && cmp -s "$W/sidx" "$CC/index.txt" && cmp -s "$W/sidx" "$CD/index.txt" \
   && [ ! -e "$CD/omarkable-base-v1.0.612-bbbbbbb-aarch64.tar.gz" ]; then
  ok "publish --ssh: a corrupt upload is never renamed into place and no index changes"
else bad "publish --ssh, corrupt upload (rc=$rc)" "$W/s4"; fi
: >"$FAKE_RSYNC_LOG"
FAKE_SSH_CP="cp-a.example cp-b.example" FAKE_RSYNC_NONE="cp-a.example cp-b.example" cppub "$W/cp-ab.conf" --ssh --execute "$W/out" v1.0.612-bbbbbbb >"$W/s5" 2>&1; rc=$?
if [ $rc != 0 ] && grep -q 'cp-a: cannot read index.txt' "$W/s5" && [ "$(grep -c '^image ' "$CA/index.txt")" = 1 ]; then
  ok "publish --ssh: an index that cannot be read (no cat PATH, no url=) stops the run before any upload"
else bad "publish --ssh, unreadable index (rc=$rc)" "$W/s5"; fi
: >"$FAKE_RSYNC_LOG"
FAKE_SSH_CP="cp-a.example cp-b.example" FAKE_RSYNC_NONE="cp-a.example cp-b.example" cppub "$W/cp-ab-url.conf" --ssh --execute "$W/out" v1.0.612-bbbbbbb >"$W/s6" 2>&1; rc=$?
if [ $rc = 0 ] && [ "$(grep -c '^image ' "$CA/index.txt")" = 2 ] && cmp -s "$CA/index.txt" "$CB/index.txt" && grep -q "^ssh cp-a.example test -e $CA/index.txt\$" "$FAKE_RSYNC_LOG" \
   && grep -q 'cp-b: .* verified over HTTPS' "$W/s6" && shell_free; then
  ok "publish --ssh with url=: test -e, then the index and the verification over HTTPS where the server has no cat or sha256sum"
else bad "publish --ssh with url= (rc=$rc)" "$W/s6"; fi
cp "$CA/index.txt" "$W/sidx"
FAKE_SSH_CP="cp-a.example cp-b.example" FAKE_RSYNC_NONE="cp-a.example cp-b.example" FAKE_UPLOAD_CORRUPT=cp-b.example \
  cppub "$W/cp-ab-url.conf" --ssh --execute "$W/out" v1.0.620-ccccccc >"$W/s7" 2>&1; rc=$?
if [ $rc != 0 ] && grep -q 'cp-b: the upload does not match; no index was changed' "$W/s7" && cmp -s "$W/sidx" "$CA/index.txt" && cmp -s "$W/sidx" "$CB/index.txt"; then
  ok "publish --ssh: the HTTPS check catches a corrupt tar upload; no index changes"
else bad "publish --ssh, corrupt tar upload with url= (rc=$rc)" "$W/s7"; fi
# detection: rsync first (rsync --list-only), then ssh HOST true; never echo
cpconf "$W/auto.conf" cp-e "$W/mirrors/cp-e.example/images" '' stock-a "$W/stock-x/images" ''
: >"$FAKE_RSYNC_LOG"
FAKE_SSH_CP=cp-e.example FAKE_RSYNC_NONE=stock-a.example cppub "$W/auto.conf" "$W/out" v1.0.620-ccccccc >"$W/s8" 2>&1; rc=$?
l1=$(grep -n -- '^rsync .*--list-only .*stock-a.example:/images/' "$FAKE_RSYNC_LOG" | head -n 1 | cut -d: -f1); l2=$(grep -n '^ssh stock-a.example true$' "$FAKE_RSYNC_LOG" | head -n 1 | cut -d: -f1)
if [ $rc = 0 ] && grep -q 'cp-e (rsync) stock-a (ssh)' "$W/s8" && [ -n "$l1" ] && [ -n "$l2" ] && [ "$l1" -lt "$l2" ] && ! grep -q '^ssh cp-e.example' "$FAKE_RSYNC_LOG" && shell_free; then
  ok "publish auto: rsync is tried first (rsync --list-only) and preferred; ssh HOST true only where rsync does not answer"
else bad "publish auto-detect (rc=$rc)" "$W/s8"; fi
FAKE_RSYNC_NONE=stock-a.example FAKE_SSH_DOWN=stock-a.example cppub "$W/auto.conf" "$W/out" v1.0.620-ccccccc >"$W/s9" 2>&1; rc=$?
if [ $rc != 0 ] && grep -q 'stock-a (stock-a.example:/images) does not answer' "$W/s9"; then ok "publish auto: a target that answers neither rsync nor ssh stops the run"; else bad "publish auto, target down (rc=$rc)" "$W/s9"; fi
: >"$FAKE_RSYNC_LOG"
sed 's/ method=rsync//' "$W/publish.conf" >"$W/publish-auto.conf"
FAKE_SSH_RRSYNC="mirror-a.example mirror-b.example" OMK_PUBLISH_SSH=$W/fakebin/ssh OMK_PUBLISH_RSYNC=$W/fakebin/rsync bash "$PUB" --config "$W/publish-auto.conf" --tested-os 3.29.1.0 "$W/out" v1.0.612-bbbbbbb >"$W/s10" 2>&1; rc=$?
if [ $rc = 0 ] && grep -q 'mirror-a (rsync) mirror-b (rsync)' "$W/s10" && ! grep -q '^ssh ' "$FAKE_RSYNC_LOG"; then ok "publish auto: an rsync-only (rrsync) account gets rsync without any ssh command"; else bad "publish auto-detect rsync (rc=$rc)" "$W/s10"; fi
OMK_PUBLISH_SSH=$W/fakebin/ssh OMK_PUBLISH_RSYNC=$W/fakebin/rsync bash "$PUB" --rsync --config "$W/stock.conf" --tested-os 3.29.1.0 "$W/out" v1.0.612-bbbbbbb >"$W/s11" 2>&1
if grep -q 'stock-a (rsync) stock-b (rsync)' "$W/s11"; then ok "publish --rsync forces rsync for every target"; else bad "publish --rsync" "$W/s11"; fi

# ---- 3. audit
T=$W/tree
mkclean() {
  rm -rf "$T"; mkdir -p "$T/etc/ssh" "$T/etc/pacman.d/gnupg" "$T/usr/bin" "$T/var/log/journal" "$T/home/omk/.config" "$T/root" "$T/var/lib/omarkable/state"
  : >"$T/etc/machine-id"; echo omarkable >"$T/etc/hostname"; echo 'set number' >"$T/home/omk/.config/nvim.conf"; printf '#!/bin/sh\n' >"$T/usr/bin/tool"
}
mkclean
bash "$AUD" "$T" >"$W/a0" 2>&1; rc=$?
if [ $rc = 0 ] && grep -q '^AUDIT OK' "$W/a0" && grep -q 'patterns: none given' "$W/a0"; then ok "audit: a clean tree passes (and says when no pattern file was given)"; else bad "audit clean tree (rc=$rc)" "$W/a0"; fi
a_red() {   # name setup-command -> the audit must fail with a finding of that kind
  mkclean; eval "$2"
  bash "$AUD" "$T" >"$W/a1" 2>&1; local rc=$?
  if [ $rc = 1 ] && grep -q "^FINDING	$1" "$W/a1"; then ok "audit fails on $1"; else bad "audit did not fail on $1 (rc=$rc)" "$W/a1"; fi
}
a_red machine-id 'echo 0123456789abcdef0123456789abcdef > "$T/etc/machine-id"'
a_red ssh-host-key 'echo k > "$T/etc/ssh/ssh_host_ed25519_key"'
a_red pacman-keyring 'echo k > "$T/etc/pacman.d/gnupg/pubring.gpg"'
a_red authorized-keys 'mkdir -p "$T/root/.ssh"; echo k > "$T/root/.ssh/authorized_keys"'
a_red private-key-block 'printf -- "-----BEGIN %s PRIVATE KEY-----\nx\n" OPENSSH > "$T/home/omk/.config/k"'
a_red wifi 'mkdir -p "$T/var/lib/iwd"; echo "[Security]" > "$T/var/lib/iwd/net.psk"'
a_red daemon-state 'echo x > "$T/var/lib/omarkable/state/session.conf"'
a_red log 'echo boot > "$T/var/log/pacman.log"'
a_red history 'echo ls > "$T/root/.bash_history"'
a_red remarkable-file 'mkdir -p "$T/usr/share/remarkable"; echo w > "$T/usr/share/remarkable/x.eink"'
a_red personal-app-data 'mkdir -p "$T/home/omk/.config/rmapi"; echo token > "$T/home/omk/.config/rmapi/rmapi.conf"'
printf '# id\tflags\tregex\tdescription\nname-test\tiw\tjohndoe\towner name\nlan-test\t-\t192\\.168\\.77\\.[0-9]+\thome LAN\n' >"$W/patterns.tsv"
printf '# id\tfield\tregex\treason\nlan-test\tloc\t^/etc/allowed\\.conf:[0-9]+$\tdocumented example\n' >"$W/allow.tsv"
mkclean; echo 'owner JohnDoe' >"$T/home/omk/.config/notes"
bash "$AUD" --patterns "$W/patterns.tsv" "$T" >"$W/a2" 2>&1; rc=$?
if [ $rc = 1 ] && grep -q '^FINDING	pattern:name-test	/home/omk/.config/notes' "$W/a2"; then ok "audit: a leak-scanner pattern in a text file fails it (TAB format, i and w flags)"; else bad "audit pattern in text (rc=$rc)" "$W/a2"; fi
mkclean; mkdir -p "$T/home/omk/johndoe-files"
bash "$AUD" --patterns "$W/patterns.tsv" "$T" >"$W/a3" 2>&1; rc=$?
if [ $rc = 1 ] && grep -q '^FINDING	pattern:name-test	file name /home/omk/johndoe-files' "$W/a3"; then ok "audit: a pattern in a file name fails it"; else bad "audit pattern in a name (rc=$rc)" "$W/a3"; fi
mkclean; echo 'gw 192.168.77.1' >"$T/etc/allowed.conf"
bash "$AUD" --patterns "$W/patterns.tsv" --allow "$W/allow.tsv" "$T" >"$W/a4" 2>&1; rc=$?
if [ $rc = 0 ]; then ok "audit: the allow list covers a documented match"; else bad "audit allow list (rc=$rc)" "$W/a4"; fi
printf 'name-test\tline\tcredits: made by JohnDoe$\tthe public credit line\n' >>"$W/allow.tsv"
mkclean; echo 'credits: made by JohnDoe' >"$T/etc/credits"; mkdir -p "$T/usr/local/lib/x/site-packages/p"; echo 'gw 192.168.77.9' >"$T/usr/local/lib/x/site-packages/p/t.py"
bash "$AUD" --patterns "$W/patterns.tsv" --allow "$W/allow.tsv" "$T" >"$W/a6" 2>&1; rc=$?
echo 'by JohnDoe again' >"$T/etc/other"
bash "$AUD" --patterns "$W/patterns.tsv" --allow "$W/allow.tsv" "$T" >"$W/a7" 2>&1; rc7=$?
if [ $rc = 0 ] && [ $rc7 = 1 ] && grep -q '^FINDING	pattern:name-test	/etc/other' "$W/a7"; then ok "audit: a line rule covers exactly its line; third-party site-packages are left out"; else bad "audit line rule (rc=$rc, $rc7)" "$W/a7"; fi
mkclean; (cd "$T" && tar -czf "$W/clean.tar.gz" .)
bash "$AUD" "$W/clean.tar.gz" >"$W/a5" 2>&1; rc=$?
if [ $rc = 0 ] && grep -q '^AUDIT OK' "$W/a5"; then ok "audit: unpacks and checks an archive"; else bad "audit of an archive (rc=$rc)" "$W/a5"; fi

# ---- 4. the installer side: mirrors with fallback, signature, download check
H=$W/host; mkdir -p "$H/m1" "$H/m2" "$H/m3" "$H/cache" "$H/tmp"
mkbuild "$H/src" v1.0.612-bbbbbbb
cp "$I" "$H/m2/index.txt"; bash "$IDX" sign "$H/m2/index.txt" "$W/key" >/dev/null 2>&1
cp "$H/src/omarkable-base-v1.0.612-bbbbbbb-aarch64.tar.gz" "$H/m2/"
cp "$H/m2/index.txt" "$H/m3/index.txt"; bash "$IDX" sign "$H/m3/index.txt" "$W/other" >/dev/null 2>&1   # signed by a stranger
hostrun() {   # shell code run with host/common.sh, host/ssh.sh and host/image.sh loaded
  (
    export HOME=$H XDG_CACHE_HOME=$H/cache
    # shellcheck disable=SC2034  # read by the sourced host scripts
    OMK_REPO=$REPO OMK_TMP=$H/tmp OMK_DRY_RUN=0 OMK_YES=1 OMK_VERBOSE=0 OMK_DEV_OS=${OMK_DEV_OS:-3.29.1.0} OMK_IMAGE_SIGNERS=$W/signers
    # shellcheck source=host/common.sh
    . "$REPO/host/common.sh"; . "$REPO/host/ssh.sh"; . "$REPO/host/download.sh"; . "$REPO/host/image.sh"
    eval "$1"
  )
}
# the image line in m2 points at the real archive of build v1.0.612 in $H/src (same bytes as $W/out's)
OMK_IMAGE_MIRRORS="file://$H/m1 file://$H/m3 file://$H/m2" hostrun 'omk_image_probe && echo "base=$OMK_IMAGE_BASE" && echo "ver=$(omk_idx_field "$OMK_IMAGE_LINE" version)"' >"$W/h1" 2>&1; rc=$?
if [ $rc = 0 ] && grep -q "^base=file://$H/m2$" "$W/h1" && grep -q '^ver=v1.0.612-bbbbbbb$' "$W/h1" && grep -q 'signature does not verify' "$W/h1"; then
  ok "installer: a mirror without an index and one with a stranger's signature are skipped; the next mirror's signed index is used"
else bad "installer mirror fallback (rc=$rc)" "$W/h1"; fi
OMK_IMAGE_MIRRORS="file://$H/m1 file://$H/m3" hostrun 'omk_image_probe || echo "why=$OMK_IMAGE_WHY"' >"$W/h2" 2>&1
if grep -q '^why=' "$W/h2"; then ok "installer: no usable mirror means no image (the tablet method is offered)"; else bad "installer without a usable mirror" "$W/h2"; fi
OMK_IMAGE_MIRRORS="" hostrun 'omk_image_probe || echo "why=$OMK_IMAGE_WHY"' >"$W/h3" 2>&1
if grep -q '^why=no image mirrors are configured' "$W/h3"; then ok "installer: no mirror configured, no image"; else bad "installer with no mirrors" "$W/h3"; fi
mkdir -p "$H/m4"; cp "$H/m2/index.txt" "$H/m2/index.txt.sig" "$H/m4/"; echo corrupt >"$H/m4/omarkable-base-v1.0.612-bbbbbbb-aarch64.tar.gz"
OMK_IMAGE_MIRRORS="file://$H/m4 file://$H/m2" hostrun 'omk_image_probe && omk_image_download && echo "file=$OMK_IMAGE_FILE"' >"$W/h4" 2>&1; rc=$?
f=$H/cache/omarkable/images/omarkable-base-v1.0.612-bbbbbbb-aarch64.tar.gz
if [ $rc = 0 ] && grep -q "^file=$f$" "$W/h4" && cmp -s "$f" "$H/m2/omarkable-base-v1.0.612-bbbbbbb-aarch64.tar.gz" && grep -q "file://$H/m4: .* does not match the signed index; trying the next mirror" "$W/h4"; then
  ok "installer: a download that does not match the signed index falls back to the other mirror; the cache holds the checked file"
else bad "installer download fallback (rc=$rc)" "$W/h4"; fi
OMK_IMAGE_MIRRORS="file://$H/m2" OMK_DEV_OS=3.31.0.0 hostrun 'omk_image_probe || echo "why=$OMK_IMAGE_WHY"' >"$W/h5" 2>&1
if grep -q 'no stable image for reMarkable OS 3.31.0.0' "$W/h5"; then ok "installer: no image for an untested reMarkable OS"; else bad "installer untested OS" "$W/h5"; fi
# ---- 4a. the download's speed (docs/install-speed.md section 9): omk_image_speed BYTES SECONDS gives the
# size, time and rate for the ok line; omk_image_speed_warn prints one warning when a download big enough
# to judge (100 MB or more) ran under 10 MB/s. The mirrors deliver 30 to 45 MB/s on a home link; one
# install on 2026-12-28 took 538 s for the 1409 MB image (2.6 MB/s), a network blip nobody saw.
sp() { hostrun "omk_image_speed $1 $2; echo \"speed=\$OMK_IMAGE_SPEED\"; omk_image_speed_warn"; }
s1=$(sp 1409106729 538 2>&1) s2=$(sp 1409106729 36 2>&1) s3=$(sp 5000000 2 2>&1) s4=$(sp 1409106729 0 2>&1) s5=$(sp 1000000000 100 2>&1)
if [ "$s1" = "speed=1409 MB in 538 s, 2.6 MB/s
  warning: the download ran at 2.6 MB/s, much slower than usual; check your network" ] &&
  [ "$s2" = "speed=1409 MB in 36 s, 39.1 MB/s" ] && [ "$s3" = "speed=5 MB in 2 s, 2.5 MB/s" ] &&
  [ "$s4" = "speed=1409 MB in 0 s, 1409.1 MB/s" ] && [ "$s5" = "speed=1000 MB in 100 s, 10.0 MB/s" ]; then
  ok "omk_image_speed: size, time and MB/s; a warning only under 10 MB/s and only for 100 MB or more; 0 s counts as 1"
else bad "omk_image_speed: [$s1] [$s2] [$s3] [$s4] [$s5]"; fi
# the download times itself with omk_image_clock (a fake clock here: 7 s per curl) and puts it in its ok line
rm -f "$f" "$H/clk"
OMK_IMAGE_MIRRORS="file://$H/m2" hostrun 'omk_image_clock() { local c; c=$(cat "$HOME/clk" 2>/dev/null || echo 100); echo $((c + 7)) >"$HOME/clk"; echo "$c"; }
  omk_image_probe && omk_image_download' >"$W/h6" 2>&1; rc=$?
if [ $rc = 0 ] && grep -q "ok: downloaded and checked omarkable-base-v1.0.612-bbbbbbb-aarch64.tar.gz (0 MB in 7 s, 0.0 MB/s; sha256 and size from the signed index)$" "$W/h6" &&
  ! grep -q 'warning' "$W/h6" && cmp -s "$f" "$H/m2/omarkable-base-v1.0.612-bbbbbbb-aarch64.tar.gz"; then
  ok "installer: the image download's ok line carries its size, time and MB/s"
else bad "installer download speed line (rc=$rc)" "$W/h6"; fi
# ---- 4b. GitHub as the last-resort source: `github OWNER/REPO TAG` in the mirrors file becomes
# URL/OWNER/REPO/releases/download/TAG, tried after every mirror, with the same signature and sha256
# checks. A fake github.com (python3) answers a release download with a redirect to the asset, as
# GitHub does, and logs every request.
G=$W/gh; GA=$G/assets/testowner/omarkable
mkdir -p "$GA/v1.0" "$GA/v9.bad" "$GA/v9.corrupt"
cp "$H/m2/index.txt" "$H/m2/index.txt.sig" "$H/m2/omarkable-base-v1.0.612-bbbbbbb-aarch64.tar.gz" "$GA/v1.0/"
cp "$H/m3/index.txt" "$H/m3/index.txt.sig" "$H/m2/omarkable-base-v1.0.612-bbbbbbb-aarch64.tar.gz" "$GA/v9.bad/"   # a stranger's signature
cp "$H/m2/index.txt" "$H/m2/index.txt.sig" "$GA/v9.corrupt/"; echo corrupt >"$GA/v9.corrupt/omarkable-base-v1.0.612-bbbbbbb-aarch64.tar.gz"
cat >"$W/ghfake.py" <<'PY'
import http.server, os, sys
root, portfile, logfile = sys.argv[1:4]
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass
    def do_HEAD(self):
        self.do_GET()
    def do_GET(self):
        with open(logfile, 'a') as f:
            f.write('%s %s\n' % (self.command, self.path))
        p = self.path.split('?')[0].strip('/').split('/')
        if len(p) == 6 and p[2:5] == ['releases', 'latest', 'download'] and '..' not in p:
            lt = os.path.join(root, 'latest-tag')
            tag = open(lt).read().strip() if os.path.isfile(lt) else ''
            self.send_response(302 if tag else 404)
            if tag:
                self.send_header('Location', '/%s/%s/releases/download/%s/%s' % (p[0], p[1], tag, p[5]))
            self.send_header('Content-Length', '0')
            self.end_headers()
            return
        if len(p) == 6 and p[2:4] == ['releases', 'download'] and '..' not in p:
            self.send_response(302)
            self.send_header('Location', '/assets/%s/%s/%s/%s' % (p[0], p[1], p[4], p[5]))
            self.send_header('Content-Length', '0')
            self.end_headers()
            return
        f = os.path.join(root, *p)
        if p[0] != 'assets' or '..' in p or not os.path.isfile(f):
            self.send_response(404); self.send_header('Content-Length', '0'); self.end_headers(); return
        data = open(f, 'rb').read()
        start = 0
        r = self.headers.get('Range', '')
        if r.startswith('bytes=') and r[6:].endswith('-') and r[6:-1].isdigit():
            start = int(r[6:-1])
        self.send_response(206 if start else 200)
        self.send_header('Content-Length', str(len(data) - start))
        self.end_headers()
        if self.command == 'GET':
            self.wfile.write(data[start:])
s = http.server.ThreadingHTTPServer(('127.0.0.1', 0), H)
with open(portfile + '.tmp', 'w') as f:
    f.write(str(s.server_address[1]))
os.rename(portfile + '.tmp', portfile)
s.serve_forever()
PY
python3 "$W/ghfake.py" "$G" "$W/ghport" "$W/gh.log" >"$W/ghfake.err" 2>&1 &
GHPID=$!
trap 'kill "$GHPID" 2>/dev/null; wait "$GHPID" 2>/dev/null; rm -rf "$W"' EXIT
i=0; while [ ! -s "$W/ghport" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
GHURL=http://127.0.0.1:$(cat "$W/ghport" 2>/dev/null)
GHREL=$GHURL/testowner/omarkable/releases/download
gf=omarkable-base-v1.0.612-bbbbbbb-aarch64.tar.gz cf=$H/cache/omarkable/images/omarkable-base-v1.0.612-bbbbbbb-aarch64.tar.gz
ghrun() {   # CONF-LINES... -- shell code: hostrun with that mirrors file, the fake GitHub and an empty cache
  local c=$W/gh.conf; : >"$c"
  while [ "$1" != -- ]; do printf '%s\n' "$1" >>"$c"; shift; done; shift
  rm -f "$H/cache/omarkable/images/"*
  OMK_IMAGE_CONF=$c OMK_IMAGE_GITHUB_URL=$GHURL hostrun "unset OMK_IMAGE_MIRRORS; $1"
}
ghrun "github testowner/omarkable v9.corrupt" -- 'omk_image_probe && echo "base=$OMK_IMAGE_BASE" && omk_image_download && echo downloaded' >"$W/g1" 2>&1; rc=$?
if [ $rc != 0 ] && grep -q "^base=$GHREL/v9.corrupt$" "$W/g1" && ! grep -q '^downloaded' "$W/g1" && [ ! -e "$cf" ] && grep -q 'does not match the signed index' "$W/g1"; then
  ok "installer, GitHub source: an asset that does not match the signed index is refused (the same sha256 and size check)"
else bad "installer, GitHub source with a corrupt asset (rc=$rc)" "$W/g1"; fi
ghrun "github testowner/omarkable v9.bad" -- 'omk_image_probe || echo "why=$OMK_IMAGE_WHY"' >"$W/g2" 2>&1
if grep -q "^why=$GHREL/v9.bad: the index signature does not verify" "$W/g2"; then
  ok "installer, GitHub source: an index signed by a stranger is refused (the same signature check)"
else bad "installer, GitHub source with a stranger's signature" "$W/g2"; fi
: >"$W/gh.log"
ghrun "github testowner/omarkable v1.0" "mirror file://$H/m1" "mirror file://$H/m3" "channel stable" -- 'omk_image_config; echo "list=$OMK_IMAGE_MIRRORS"; omk_image_probe && echo "base=$OMK_IMAGE_BASE" && omk_image_download && echo "file=$OMK_IMAGE_FILE"' >"$W/g3" 2>&1; rc=$?
gl=$(sed -n 's/^list=//p' "$W/g3"); set -f; set -- $gl; set +f
if [ $rc = 0 ] && [ "$*" = "file://$H/m1 file://$H/m3 $GHREL/v1.0" ] && grep -q "^base=$GHREL/v1.0$" "$W/g3" && grep -q "^file=$cf$" "$W/g3" \
   && cmp -s "$cf" "$GA/v1.0/$gf" && grep -q "^GET /testowner/omarkable/releases/download/v1.0/index.txt$" "$W/gh.log" \
   && grep -q "^GET /testowner/omarkable/releases/download/v1.0/index.txt.sig$" "$W/gh.log" && grep -q "^GET /assets/testowner/omarkable/v1.0/$gf$" "$W/gh.log"; then
  ok "installer: GitHub comes after every mirror (whatever the line order); when the mirrors fail, the release's signed index and asset are used through GitHub's redirect"
else bad "installer, GitHub as the last resort (rc=$rc, list '$*')" "$W/g3"; fi
ghrun "github testowner v1.0" "github testowner/omarkable/x v1.0" "github testowner/omarkable ../v1.0" "github testowner/omarkable v1/0" "github testowner/omarkable" -- 'omk_image_probe || echo "why=$OMK_IMAGE_WHY"' >"$W/g4" 2>&1
g4=$(for l in "github testowner v1.0" "github testowner/omarkable/x v1.0" "github testowner/omarkable ../v1.0" "github testowner/omarkable v1/0" "github testowner/omarkable" "github .x/omarkable v1.0" "github testowner/omarkable v1.0 extra"; do
  ghrun "$l" -- 'omk_image_config; echo "[$OMK_IMAGE_MIRRORS]"'; done 2>&1 | tr -d ' ' | sort -u)
if grep -q '^why=no image mirrors are configured' "$W/g4" && [ "$g4" = "[]" ]; then ok "installer: a malformed github line (no OWNER/REPO, a path in the tag, no tag, extra words) gives no source"
else bad "installer, malformed github lines gave '$g4'" "$W/g4"; fi
ghrun "github testowner/omarkable v1.0" -- 'OMK_IMAGE_MIRRORS=""; omk_image_probe || echo "why=$OMK_IMAGE_WHY"' >"$W/g5" 2>&1
if grep -q '^why=no image mirrors are configured' "$W/g5"; then ok "installer: OMK_IMAGE_MIRRORS=\"\" still means no source at all (GitHub included: the on-tablet method)"
else bad "installer, OMK_IMAGE_MIRRORS empty with a github line" "$W/g5"; fi
rl=$(hostrun 'unset OMK_IMAGE_MIRRORS OMK_IMAGE_CONF OMK_IMAGE_GITHUB_URL; omk_image_config; echo "$OMK_IMAGE_MIRRORS"' 2>&1); set -f; set -- $rl; set +f
rlast=; for w in "$@"; do rlast=$w; done
if [ $# -ge 3 ] && [ "$rlast" = "https://github.com/peconi/omarkable/releases/latest/download" ]; then
  ok "host/image-mirrors.conf: the public repository's Latest release (https://github.com/peconi/omarkable/releases/latest/download, every release carries its image) is the last source, after the mirrors"
else bad "host/image-mirrors.conf GitHub source: '$rl'"; fi
echo v1.0 >"$G/latest-tag"; : >"$W/gh.log"
ghrun "github testowner/omarkable latest" "mirror file://$H/m1" -- 'omk_image_config; echo "list=$OMK_IMAGE_MIRRORS"; omk_image_probe && echo "base=$OMK_IMAGE_BASE" && omk_image_download && echo "file=$OMK_IMAGE_FILE"' >"$W/g6" 2>&1; rc=$?
if [ $rc = 0 ] && grep -q "^base=$GHURL/testowner/omarkable/releases/latest/download$" "$W/g6" && grep -q "^file=$cf$" "$W/g6" && cmp -s "$cf" "$GA/v1.0/$gf" \
   && grep -q "^GET /testowner/omarkable/releases/latest/download/index.txt.sig$" "$W/gh.log" && grep -q "^GET /testowner/omarkable/releases/download/v1.0/$gf$" "$W/gh.log"; then
  ok "installer: github OWNER/REPO latest reads GitHub's Latest release (releases/latest/download, redirected to its assets), with the same checks"
else bad "installer, github latest (rc=$rc)" "$W/g6"; fi
if grep -q '^omarkable-images namespaces="omarkable-image" ssh-ed25519 AAAA' "$REPO/host/image-signers" && ! grep -q 'PRIVATE' "$REPO/host/image-signers"; then
  ok "host/image-signers pins one public key for the omarkable-image namespace (no private key)"
else bad "host/image-signers"; fi
if ! grep -q '^mirror ' "$REPO/host/image-mirrors.conf" || grep -q '^mirror https://' "$REPO/host/image-mirrors.conf"; then ok "host/image-mirrors.conf lists only https mirrors (or none yet)"; else bad "host/image-mirrors.conf has a non-https mirror"; fi
# The archive keeps every file's real owner: the first image was packed with --owner=0 --group=0, which
# made /home/omk root's on the tablet (a temporary home at the first start) and dropped package groups.
if grep -q -- '--numeric-owner' "$REPO/tools/image/build.sh" && ! grep -E -- '--(owner|group)=' "$REPO/tools/image/build.sh" | grep -v '^ *#' | grep -q .; then
  ok "tools/image/build.sh packs numeric owners and never forces them to root (--owner/--group)"
else bad "tools/image/build.sh forces the archive's owners (--owner= or --group=)"; fi

# ---- the source offer (tools/image/sources.sh), the owner check (owners.py), what an image leaves out
S=$W/srcoffer; mkdir -p "$S/tree/var/lib/pacman/local" "$S/sync" "$S/dbs"
mkpkg() {   # name version base license url
  local d=$S/tree/var/lib/pacman/local/$1-$2
  mkdir -p "$d"; printf '%%NAME%%\n%s\n\n%%VERSION%%\n%s\n\n%%BASE%%\n%s\n\n%%URL%%\n%s\n\n%%LICENSE%%\n%s\n\n' "$1" "$2" "$3" "$5" "$4" > "$d/desc"
}
mkpkg bash 5.3.20-1 bash GPL-3.0-or-later https://www.gnu.org/software/bash/
mkpkg libfoo 2:1.0-3.1 foo 'LGPL-2.1-or-later WITH x' https://foo.example/
mkpkg omawrite 0.7.9-1 omawrite MIT https://github.com/omacom/omawrite
mkpkg hand 1.0-1 hand MIT https://hand.example/
for r in core:bash-5.3.20-1 extra:libfoo-2:1.0-3.1 omarchy:omawrite-0.7.9-1; do
  mkdir -p "$S/dbs/${r%%:*}/${r#*:}"; : > "$S/dbs/${r%%:*}/${r#*:}/desc"
  (cd "$S/dbs/${r%%:*}" && tar -czf "$S/sync/${r%%:*}.db" .)
done
bash "$REPO/tools/image/sources.sh" manifest "$S/tree" "$S/sync" "$S/m.txt" --image test.tar.gz >"$W/so1" 2>&1; rc=$?
m=$S/m.txt
if [ $rc = 0 ] && grep -q '^image=test.tar.gz$' "$m" && [ "$(grep -c '^package ' "$m")" = 4 ] \
  && grep -q '^package name=bash version=5.3.20-1 base=bash repo=core license=GPL-3.0-or-later upstream=https://www.gnu.org/software/bash/ source=https://sources.archlinux.org/sources/packages/bash-5.3.20-1.src.tar.gz packaging=https://gitlab.archlinux.org/archlinux/packaging/packages/bash/-/archive/5.3.20-1/bash-5.3.20-1.tar.gz$' "$m" \
  && grep -q '^package name=libfoo .* repo=extra license=LGPL-2.1-or-later_WITH_x .*source=https://sources.archlinux.org/sources/packages/foo-2%3A1.0-3.src.tar.gz packaging=https://gitlab.archlinux.org/archlinux/packaging/packages/foo/-/archive/2-1.0-3/foo-2-1.0-3.tar.gz alarm=https://github.com/archlinuxarm/PKGBUILDs/tree/master/extra/foo$' "$m" \
  && grep -q '^package name=omawrite .* repo=omarchy .*packaging=https://github.com/omacom/omarchy-pkgs/tree/master/pkgbuilds/omawrite$' "$m" \
  && grep -q '^package name=hand .* repo=local .* source=https://hand.example/ packaging=none$' "$m"; then
  ok "sources.sh manifest: every package with its repository, license and source URLs (Arch's sources archive and git tag, Arch Linux ARM's changes for a fractional pkgrel, omarchy-pkgs, epochs)"
else bad "sources.sh manifest (rc=$rc)" "$W/so1"; fi
# fetch, against file:// copies of the servers
F=$S/srv; mkdir -p "$F/src" "$F/git/foo/-/archive/2-1.0-3" "$F/cl/archlinuxarm/PKGBUILDs/tar.gz/refs/heads" "$F/cl/omacom/omarchy-pkgs/tar.gz/refs/heads" "$S/a/top/extra/foo" "$S/o/top/pkgbuilds/omawrite"
echo bash-src > "$F/src/bash-5.3.20-1.src.tar.gz"; echo foo-git > "$F/git/foo/-/archive/2-1.0-3/foo-2-1.0-3.tar.gz"
echo 'pkgname=foo' > "$S/a/top/extra/foo/PKGBUILD"; echo 'pkgname=omawrite' > "$S/o/top/pkgbuilds/omawrite/PKGBUILD"
(cd "$S/a" && tar -czf "$F/cl/archlinuxarm/PKGBUILDs/tar.gz/refs/heads/master" top); (cd "$S/o" && tar -czf "$F/cl/omacom/omarchy-pkgs/tar.gz/refs/heads/master" top)
sed "s#https://sources.archlinux.org/sources/packages#file://$F/src#; s#https://gitlab.archlinux.org/archlinux/packaging/packages#file://$F/git#; s#foo-2%3A1.0-3#foo-2:1.0-3#" "$m" > "$S/mf.txt"
OMK_SOURCES_CODELOAD=file://$F/cl bash "$REPO/tools/image/sources.sh" fetch "$S/mf.txt" "$S/out" >"$W/so2" 2>&1; rc=$?
rep=$S/out/fetch-report.txt
if [ $rc = 1 ] && grep -q 'fetched 3 of 4 package bases' "$W/so2" && grep -q $'^ok\tcore\tbash\t5.3.20-1\tcomplete source package$' "$rep" \
  && grep -q $'^ok\textra\tfoo\t2:1.0-3.1\tpackaging tree (Arch Linux git) + Arch Linux ARM.s changes$' "$rep" \
  && grep -q $'^ok\tomarchy\tomawrite' "$rep" && grep -q $'^MISSING\tlocal\thand' "$rep" \
  && [ -f "$S/out/extra/foo-2_1.0-3.1/packaging/PKGBUILD" ] && [ -f "$S/out/omarchy/omawrite-0.7.9-1/packaging/PKGBUILD" ] \
  && grep -q ' core/bash-5.3.20-1/bash-5.3.20-1.src.tar.gz$' "$S/out/SHA256SUMS"; then
  ok "sources.sh fetch: the sources into one folder per package base with SHA256SUMS and a report; what it cannot find is MISSING and the exit is 1"
else bad "sources.sh fetch (rc=$rc)" "$W/so2"; fi
OMK_SOURCES_CODELOAD=file://$F/nowhere bash "$REPO/tools/image/sources.sh" fetch "$S/mf.txt" "$S/out" --only bash,omawrite >"$W/so3" 2>&1
if grep -q 'fetched 0 of 0 package bases' "$W/so3"; then ok "sources.sh fetch: a rerun skips what it already has"; else bad "sources.sh fetch rerun" "$W/so3"; fi
# the written offer of a sources folder (its SOURCES.txt): requests go to the public repository's issues,
# named in one place (omarkable has no mail address), as in the release notes' offer
bash "$REPO/tools/image/sources.sh" offer v9.9.9-abc1234 --date 2026-12-28 >"$W/so4" 2>&1; rc=$?
bash "$REPO/tools/image/sources.sh" offer v9.9.9-abc1234 --date 28.12.2026 >"$W/so5" 2>&1; rc5=$?
if [ $rc = 0 ] && [ "$(head -n 1 "$W/so4")" = 'Written offer' ] \
  && tr '\n' ' ' < "$W/so4" | tr -s ' ' | grep -q 'three years from 2026-12-28, .* To ask, open an issue at https://github.com/peconi/omarkable/issues with the image version (v9.9.9-abc1234) and the package names\. ' \
  && ! grep -q '@' "$W/so4" && ! awk 'length > 98 || (NR > 1 && !/^  [^ ]/) || / $/' "$W/so4" | grep -q . \
  && [ "$(grep -c 'github\.com/peconi/omarkable/issues' "$REPO/tools/image/sources.sh")" = 1 ] \
  && ! grep -rqI 'hello@omarkable' "$REPO/tools/image" "$REPO/docs/images.md" "$REPO/docs/publishing.md" \
  && [ $rc5 = 2 ] && grep -q 'YYYY-MM-DD' "$W/so5"; then
  ok "sources.sh offer: the written offer sends requests to the GitHub issues (one place in sources.sh, no mail address), 98 columns; a bad --date is refused"
else bad "sources.sh offer (rc=$rc, bad date rc=$rc5)" "$W/so4"; fi
# owners.py on archives made with explicit owners
python3 - "$S" <<'PYEOF'
import gzip, io, sys, tarfile
s = sys.argv[1]
mt = gzip.compress(b"#mtree\n/set type=file uid=0 gid=0 mode=644\n./.PKGINFO time=1\n./usr/bin/x time=1 mode=755\n./usr/bin/w gid=5 mode=2755\n./usr/bin/gone time=1\n")
def make(name, home_uid, w_gid):
    with tarfile.open(s + "/" + name, "w:gz", format=tarfile.GNU_FORMAT) as t:
        def add(path, data=None, uid=0, gid=0, d=False):
            i = tarfile.TarInfo(path); i.uid, i.gid = uid, gid
            if d: i.type = tarfile.DIRTYPE; t.addfile(i)
            else: i.size = len(data); t.addfile(i, io.BytesIO(data))
        add("./etc/passwd", b"root:x:0:0::/root:/bin/bash\nomk:x:1000:1000::/home/omk:/bin/bash\n")
        add("./home/omk", uid=home_uid, gid=1000, d=True)
        add("./home/omk/.bashrc", b"x", uid=1000, gid=1000)
        add("./usr/bin/x", b"x"); add("./usr/bin/w", b"w", gid=w_gid)
        add("./var/lib/pacman/local/x-1-1/mtree", mt)
make("good.tar.gz", 1000, 5); make("bad.tar.gz", 0, 0)
PYEOF
python3 "$REPO/tools/image/owners.py" "$S/good.tar.gz" >"$W/ow1" 2>&1; rc1=$?
python3 "$REPO/tools/image/owners.py" "$S/bad.tar.gz" >"$W/ow2" 2>&1; rc2=$?
if [ $rc1 = 0 ] && grep -q '^OWNERS OK' "$W/ow1" && grep -q 'checked: 2 packaged paths in 1 package records, 2 entries under /home/omk' "$W/ow1" \
  && [ $rc2 = 1 ] && grep -q 'OWNERS FAILED: 2 difference' "$W/ow2" && grep -q $'^DIFF\t/home/omk: owner 0, omk is 1000$' "$W/ow2" \
  && grep -q $'^DIFF\t/usr/bin/w: 0:0 in the image, 0:5 in its package$' "$W/ow2"; then
  ok "owners.py: packaged paths keep their package's owner and /home/omk is omk's; a root-owned image fails"
else bad "owners.py (rc=$rc1/$rc2)" "$W/ow2"; fi
# omarkable-left-out: the apps' own installers again, without the leave-out list
L=$W/leftout; mkdir -p "$L/var/lib/omarkable" "$L/usr/local/share/omarkable/apps/defaults" "$L/usr/local/share/omarkable/apps/doom"
printf '# left out\npackage claude-code defaults LicenseRef-claude-code\npackage 1password defaults LicenseRef-1Password-Proprietary\nfile doom1.wad doom id-shareware\n' > "$L/var/lib/omarkable/image-left-out.txt"
for a in defaults doom; do printf '#!/bin/bash\necho "%s leave=${OMK_LEAVE_OUT-unset}" >> "%s/ran"\necho "%s direct=${OMARCHY_ALLOW_DIRECT_PACMAN-unset}" >> "%s/ran-direct"\nexit ${FAIL_%s:-0}\n' "$a" "$L" "$a" "$L" "$a" > "$L/usr/local/share/omarkable/apps/$a/install.sh"; done
OMK_ROOT=$L bash "$REPO/rootfs/bin/omarkable-left-out" --check >"$W/lo1" 2>&1; rc1=$?
OMK_ROOT=$L FAIL_doom=1 OMK_LEAVE_OUT=x bash "$REPO/rootfs/bin/omarkable-left-out" --yes >"$W/lo2" 2>&1; rc2=$?
kept=0; [ -f "$L/var/lib/omarkable/image-left-out.txt" ] && kept=1
OMK_ROOT=$L OMK_LEAVE_OUT=x bash "$REPO/rootfs/bin/omarkable-left-out" --yes >"$W/lo3" 2>&1; rc3=$?
OMK_ROOT=$L bash "$REPO/rootfs/bin/omarkable-left-out" --check >"$W/lo4" 2>&1; rc4=$?
if [ $rc1 = 1 ] && grep -q 'claude-code .*license LicenseRef-claude-code' "$W/lo1" && [ $rc2 = 1 ] && [ $kept = 1 ] && grep -q 'not finished: doom' "$W/lo2" \
  && [ $rc3 = 0 ] && [ "$(grep -c '^defaults leave=unset$' "$L/ran")" = 2 ] && [ "$(grep -c '^doom leave=unset$' "$L/ran")" = 2 ] \
  && [ -f "$L/var/lib/omarkable/image-left-out.done" ] && [ $rc4 = 0 ] && grep -q 'nothing left out' "$W/lo4"; then
  ok "omarkable-left-out: lists what the image left out, runs each app's installer once without OMK_LEAVE_OUT, keeps the list until all succeed"
else bad "omarkable-left-out (rc=$rc1/$rc2/$rc3/$rc4)" "$W/lo2"; fi
# the installers run after the first start, when Omarchy (and its pacman hook that refuses a direct
# system upgrade, "Woah partner...") is already installed: their pacman transaction must be let through
# (an image install on 1.0.1290 left 1Password, its CLI and Claude Code out, 2027-01-01)
if [ "$(grep -c '^defaults direct=1$' "$L/ran-direct")" = 2 ] && ! grep -q 'direct=unset' "$L/ran-direct"; then
  ok "omarkable-left-out: the apps' installers run with OMARCHY_ALLOW_DIRECT_PACMAN=1 (Omarchy's hook refused their pacman -Su)"
else bad "omarkable-left-out: installers without OMARCHY_ALLOW_DIRECT_PACMAN=1" "$L/ran-direct"; fi
# An install on the tablet writes no image-left-out.txt: --check compared only that list and said
# "nothing left out" while the slot had no tailscale, github-cli or 1password-cli (97dda21). It now
# also compares the default app set with pacman's local database; a name the defaults installer found
# in no repository (apps-defaults.skipped) and an optional row do not count.
LD=$W/leftout-set; mkdir -p "$LD/var/lib/omarkable" "$LD/usr/local/share/omarkable/apps/defaults" "$LD/var/lib/pacman/local/neovim-0.11-1"
printf 'neovim\ngithub-cli   # gh\ntailscale\nnot-in-repos\n' > "$LD/usr/local/share/omarkable/apps/defaults/default.txt"
printf '1password-cli  default  # op\nherdr  optional\n' > "$LD/usr/local/share/omarkable/apps/defaults/omarchy-repo.txt"
printf 'not-in-repos\n' > "$LD/var/lib/omarkable/apps-defaults.skipped"
printf '#!/bin/bash\necho ran >> "%s/ran"\n[ -n "${HALF:-}" ] && exit 0\nfor p in github-cli tailscale 1password-cli; do mkdir -p "%s/var/lib/pacman/local/$p-1.0-1"; done\n' "$LD" "$LD" > "$LD/usr/local/share/omarkable/apps/defaults/install.sh"
OMK_ROOT=$LD bash "$REPO/rootfs/bin/omarkable-left-out" --check >"$W/ls1" 2>&1; ls1=$?
OMK_ROOT=$LD HALF=1 bash "$REPO/rootfs/bin/omarkable-left-out" --yes >"$W/ls2" 2>&1; ls2=$?
OMK_ROOT=$LD bash "$REPO/rootfs/bin/omarkable-left-out" --yes >"$W/ls3" 2>&1; ls3=$?
OMK_ROOT=$LD bash "$REPO/rootfs/bin/omarkable-left-out" --check >"$W/ls4" 2>&1; ls4=$?
if [ $ls1 = 1 ] && grep -q 'package  github-cli .*app defaults' "$W/ls1" && grep -q 'package  tailscale ' "$W/ls1" \
  && grep -q 'package  1password-cli ' "$W/ls1" && ! grep -q 'herdr\|not-in-repos\|neovim' "$W/ls1" \
  && [ $ls2 = 1 ] && grep -q 'still not installed: github-cli tailscale 1password-cli' "$W/ls2" \
  && [ $ls3 = 0 ] && [ "$(grep -c '^ran$' "$LD/ran")" = 2 ] && [ ! -e "$LD/var/lib/omarkable/image-left-out.done" ] \
  && [ $ls4 = 0 ] && grep -q 'nothing left out' "$W/ls4"; then
  ok "omarkable-left-out: without image-left-out.txt, --check names the default set's missing packages (not skipped or optional ones), --yes runs the defaults installer and fails while one is still missing"
else bad "omarkable-left-out: the default set against the installed packages (rc=$ls1/$ls2/$ls3/$ls4)" "$W/ls1"; fi
# A reinstall that kept full mode's data (the reMarkable's own update, or an uninstall without REMOVE
# DATA, then an install) finds the earlier install's /opt/1Password and /usr/lib/claude-code on the
# data partition, bound in the new slot whose pacman never installed them: pacman refused them
# ("1password: /opt/1Password/1password exists in filesystem", 3.30 reinstall 2027-01-01). The fake
# installer below refuses the same way while a file of a package it installs is there and unowned.
L2=$W/leftout-stale
mkdir -p "$L2/var/lib/omarkable" "$L2/usr/local/share/omarkable/apps/defaults" "$L2/usr/lib/omarkable/full" \
  "$L2/opt/1Password/locales" "$L2/usr/lib/claude-code" "$L2/usr/lib/openai-codex" "$L2/opt/brave-bin" "$L2/usr/bin" \
  "$L2/var/lib/pacman/local/brave-bin-1.85-1" "$L2/var/lib/pacman/local/1password-cli-2.44.0-1"
cp "$REPO/full/lib/data-apps.txt" "$L2/usr/lib/omarkable/full/data-apps.txt"
printf 'package claude-code defaults LicenseRef-claude-code\npackage 1password defaults LicenseRef-1Password-Proprietary\npackage 1password-cli defaults custom\n' > "$L2/var/lib/omarkable/image-left-out.txt"
stale_seed() {
  printf 'old\n' > "$L2/opt/1Password/1password"; printf 'old\n' > "$L2/opt/1Password/only-in-the-old-version"
  printf 'old\n' > "$L2/opt/1Password/locales/en.pak"; printf 'old\n' > "$L2/opt/1Password/.hidden-old"
  printf 'old\n' > "$L2/usr/lib/claude-code/claude"
}
stale_seed
printf 'codex\n' > "$L2/usr/lib/openai-codex/codex"; printf 'brave\n' > "$L2/opt/brave-bin/brave"; printf 'op\n' > "$L2/usr/bin/op"
cat > "$L2/usr/local/share/omarkable/apps/defaults/install.sh" <<EOF
#!/bin/bash
R=$L2
for pair in 1password:/opt/1Password/1password claude-code:/usr/lib/claude-code/claude; do
  p=\${pair%%:*} f=\${pair#*:}
  ls -d "\$R/var/lib/pacman/local/\$p"-[0-9]* >/dev/null 2>&1 && continue
  [ -e "\$R\$f" ] && { echo "error: failed to commit transaction (conflicting files)"; echo "\$p: \$f exists in filesystem"; exit 1; }
done
[ "\${FAIL_STALE:-0}" = 1 ] && { echo "error: failed retrieving file (network)"; exit 1; }
for pair in 1password-8.12.50-1:/opt/1Password/1password claude-code-2.1.358-1:/usr/lib/claude-code/claude; do
  mkdir -p "\$R/var/lib/pacman/local/\${pair%%:*}"; printf 'new\n' > "\$R\${pair#*:}"
done
exit 0
EOF
sum_tree() { (cd "$1" && find . -print | LC_ALL=C sort | while IFS= read -r f; do if [ -f "$f" ]; then printf '%s %s\n' "$f" "$(cat "$f")"; else printf '%s\n' "$f"; fi; done); }
before=$(sum_tree "$L2/opt/1Password"; sum_tree "$L2/usr/lib/claude-code")
OMK_ROOT=$L2 FAIL_STALE=1 bash "$REPO/rootfs/bin/omarkable-left-out" --yes >"$W/lo5" 2>&1; rc5=$?
after=$(sum_tree "$L2/opt/1Password"; sum_tree "$L2/usr/lib/claude-code")
OMK_ROOT=$L2 bash "$REPO/rootfs/bin/omarkable-left-out" --yes >"$W/lo6" 2>&1; rc6=$?
if [ $rc5 = 1 ] && [ "$before" = "$after" ] && grep -q 'failed retrieving file' "$W/lo5" && grep -q 'put back' "$W/lo5" \
  && [ $rc6 = 0 ] && [ "$(cat "$L2/opt/1Password/1password")" = new ] && [ "$(cat "$L2/usr/lib/claude-code/claude")" = new ] \
  && [ "$(ls -A "$L2/opt/1Password")" = 1password ] && [ "$(ls -A "$L2/usr/lib/claude-code")" = claude ] \
  && grep -q '/opt/1Password holds files no package owns' "$W/lo6" && grep -q '/usr/lib/claude-code holds files no package owns' "$W/lo6" \
  && [ "$(cat "$L2/usr/lib/openai-codex/codex")" = codex ] && [ "$(cat "$L2/opt/brave-bin/brave")" = brave ] && [ "$(cat "$L2/usr/bin/op")" = op ] \
  && [ -f "$L2/var/lib/omarkable/image-left-out.done" ]; then
  ok "omarkable-left-out: an earlier install's copy in a data-apps directory of a package it installs (no package owns it) is moved aside, deleted after success and put back unchanged after a failure; other apps untouched"
else bad "omarkable-left-out: stale data-apps copies (rc=$rc5/$rc6)" "$W/lo6"; fi
# Only directories of the packages left out, only when that package is not installed, never outside
# the data-apps list: a light-mode root (no data-apps.txt) and an installed package are left alone.
L3=$W/leftout-light; mkdir -p "$L3/var/lib/omarkable" "$L3/usr/local/share/omarkable/apps/defaults" "$L3/opt/1Password"
printf 'package 1password defaults LicenseRef-1Password-Proprietary\n' > "$L3/var/lib/omarkable/image-left-out.txt"
printf 'x\n' > "$L3/opt/1Password/1password"; printf '#!/bin/bash\nexit 0\n' > "$L3/usr/local/share/omarkable/apps/defaults/install.sh"
OMK_ROOT=$L3 bash "$REPO/rootfs/bin/omarkable-left-out" --yes >"$W/lo7" 2>&1; rc7=$?
L4=$W/leftout-owned; mkdir -p "$L4/var/lib/omarkable" "$L4/usr/local/share/omarkable/apps/defaults" "$L4/opt/1Password" \
  "$L4/usr/lib/omarkable/full" "$L4/var/lib/pacman/local/1password-8.12.50-1"
cp "$REPO/full/lib/data-apps.txt" "$L4/usr/lib/omarkable/full/data-apps.txt"
printf 'package 1password defaults LicenseRef-1Password-Proprietary\n' > "$L4/var/lib/omarkable/image-left-out.txt"
printf 'x\n' > "$L4/opt/1Password/1password"; printf '#!/bin/bash\nexit 0\n' > "$L4/usr/local/share/omarkable/apps/defaults/install.sh"
OMK_ROOT=$L4 bash "$REPO/rootfs/bin/omarkable-left-out" --yes >"$W/lo8" 2>&1; rc8=$?
if [ $rc7 = 0 ] && [ "$(cat "$L3/opt/1Password/1password")" = x ] && ! grep -q 'no package owns' "$W/lo7" \
  && [ $rc8 = 0 ] && [ "$(ls -A "$L4/opt/1Password")" = 1password ] && ! grep -q 'no package owns' "$W/lo8"; then
  ok "omarkable-left-out: without full mode's data-apps.txt (light mode), or when the package is installed, nothing is moved"
else bad "omarkable-left-out: moved files without data-apps.txt (rc=$rc7)" "$W/lo7"; fi
# Full mode on a tablet with a reMarkable passcode: the computer's installer runs this before the
# passcode is typed on full mode's first screen, while the data partition (pacman's downloads, the
# large apps) is closed, and it failed (bootalign2 F3). It keeps the job for after the unlock instead
# (omarkable-storage after-unlock add), says so plainly and exits 0; with the files open (or a tablet
# without a passcode) it installs as before.
LK=$W/leftout-locked; mkdir -p "$LK/var/lib/omarkable" "$LK/usr/bin" "$LK/usr/local/share/omarkable/apps/defaults"
printf 'package 1password defaults LicenseRef-1Password-Proprietary\n' > "$LK/var/lib/omarkable/image-left-out.txt"
printf '#!/bin/bash\necho ran >> "%s/ran"\n' "$LK" > "$LK/usr/local/share/omarkable/apps/defaults/install.sh"
printf '#!/bin/sh\necho "storage $*" >> "%s/storage-calls"\ncase $1 in locked) [ -f "%s/locked" ] ;; after-unlock) echo "Your files are locked. This runs after you unlock with your reMarkable passcode." ;; esac\n' \
  "$LK" "$LK" > "$LK/usr/bin/omarkable-storage"; chmod +x "$LK/usr/bin/omarkable-storage"
: > "$LK/locked"
OMK_ROOT=$LK bash "$REPO/rootfs/bin/omarkable-left-out" --yes >"$W/lo-locked" 2>&1; rcl=$?
ranl=no; [ -e "$LK/ran" ] && ranl=yes; [ -f "$LK/var/lib/omarkable/image-left-out.txt" ] || ranl=list-gone
rm -f "$LK/locked"
OMK_ROOT=$LK bash "$REPO/rootfs/bin/omarkable-left-out" --yes >"$W/lo-open" 2>&1; rco=$?
if [ $rcl = 0 ] && [ $ranl = no ] && grep -qx 'Your files are locked. This runs after you unlock with your reMarkable passcode.' "$W/lo-locked" \
  && [ "$(grep -c '^storage after-unlock add left-out$' "$LK/storage-calls")" = 1 ] \
  && [ $rco = 0 ] && [ "$(cat "$LK/ran")" = ran ] && [ -f "$LK/var/lib/omarkable/image-left-out.done" ]; then
  ok "omarkable-left-out: while full mode's files are locked (reMarkable passcode not typed) it keeps the job for after the unlock, says so and exits 0; with them open it installs as before"
else bad "omarkable-left-out: locked files (rc=$rcl/$rco ran=$ranl)" "$W/lo-locked"; fi
# An install that wrote into the directory and then failed (pacman stopped midway): the earlier copy
# stays aside (never mixed with the new files), and the next run that installs the package deletes it.
L5=$W/leftout-partial; mkdir -p "$L5/var/lib/omarkable" "$L5/usr/local/share/omarkable/apps/defaults" "$L5/opt/1Password" "$L5/usr/lib/omarkable/full"
cp "$REPO/full/lib/data-apps.txt" "$L5/usr/lib/omarkable/full/data-apps.txt"
printf 'package 1password defaults LicenseRef-1Password-Proprietary\n' > "$L5/var/lib/omarkable/image-left-out.txt"
printf 'old\n' > "$L5/opt/1Password/1password"
printf '#!/bin/bash\nprintf "partial\\n" > %s/opt/1Password/partial\n[ "${FAIL_PART:-0}" = 1 ] && exit 1\nmkdir -p %s/var/lib/pacman/local/1password-8.12.50-1; printf "new\\n" > %s/opt/1Password/1password\n' "$L5" "$L5" "$L5" > "$L5/usr/local/share/omarkable/apps/defaults/install.sh"
OMK_ROOT=$L5 FAIL_PART=1 bash "$REPO/rootfs/bin/omarkable-left-out" --yes >"$W/lo9" 2>&1; rc9=$?
kept9=$(cat "$L5"/opt/1Password/.omarkable-earlier-install.*/1password 2>/dev/null)
OMK_ROOT=$L5 bash "$REPO/rootfs/bin/omarkable-left-out" --yes >"$W/lo10" 2>&1; rc10=$?
if [ $rc9 = 1 ] && [ "$kept9" = old ] && grep -q "copy stays in /opt/1Password/.omarkable-earlier-install" "$W/lo9" \
  && [ $rc10 = 0 ] && [ "$(ls -A "$L5/opt/1Password" | LC_ALL=C sort | tr '\n' ' ')" = "1password partial " ] \
  && [ "$(cat "$L5/opt/1Password/1password")" = new ] && grep -q "copy is deleted (1password is installed)" "$W/lo10"; then
  ok "omarkable-left-out: an install that wrote into the directory and failed keeps the earlier copy aside; the run that installs the package deletes it"
else bad "omarkable-left-out: partial install (rc=$rc9/$rc10)" "$W/lo10"; fi
# build.sh: the native builder, the leave-out default and its list, the manifest and owner steps
pr=$REPO/packages/proprietary.txt
okpr=1
while read -r kind name app _lic; do
  case $kind in
    package) grep -qE "^$name +default" "$REPO/apps/defaults/omarchy-repo.txt" && [ "$app" = defaults ] || okpr=0 ;;
    file) cat "$REPO/apps/$app/"*.sh | grep -q "${name%.*}" || okpr=0 ;;
    *) okpr=0 ;;
  esac
done < <(sed 's/#.*//' "$pr" | awk NF)
if [ $okpr = 1 ] && [ "$(sed 's/#.*//' "$pr" | awk NF | wc -l | tr -d ' ')" = 4 ] && ! sed 's/#.*//' "$pr" | grep -qi 'doom' && grep -q 'PROPRIETARY=${OMK_IMAGE_PROPRIETARY:-leave-out}' "$REPO/tools/image/build.sh" \
  && grep -q 'BUILDER=native' "$REPO/tools/image/build.sh" && grep -q 'extra=(OMK_LEAVE_OUT="$leave")' "$REPO/tools/image/build.sh" \
  && grep -q 'tools/image/sources.sh" manifest' "$REPO/tools/image/build.sh" && grep -q 'tools/image/owners.py' "$REPO/tools/image/build.sh" \
  && grep -q 'OMK_LEAVE_OUT' "$REPO/apps/defaults/install.sh" && ! grep -q 'OMK_LEAVE_OUT' "$REPO/apps/doom/install.sh" \
  && grep -q '^  omk_full_left_out$' "$REPO/host/full.sh"; then
  ok "build.sh leaves packages/proprietary.txt out by default (third-party packages we may not pass on; DOOM1.WAD stays in the image), runs natively on arm64, writes the sources manifest and the owner report; the installer runs omarkable-left-out after the first start"
else bad "build.sh leave-out, native builder or the source and owner steps"; fi

# ---- DOOM in the image: omarkable's pinned Chocolate Doom build (tools/image/doom.sh) and its source beside the image
D=$W/doomimg; mkdir -p "$D/work/doom" "$D/out" "$D/tree/usr/local/lib/omarkable/doom/3.1.1"
printf 'fake chocolate-doom\n' > "$D/work/doom/chocolate-doom-linux-arm64"
printf 'fake source tarball\n' > "$D/work/doom/chocolate-doom-3.1.1.tar.gz"
{ echo 'CHOCO_VER=3.1.1'; echo "CHOCO_SRC_SHA256=$(sha "$D/work/doom/chocolate-doom-3.1.1.tar.gz")"
  echo "CHOCO_BIN_SHA256=$(sha "$D/work/doom/chocolate-doom-linux-arm64")"; echo 'CHOCO_ASSET=chocolate-doom-linux-arm64'; } > "$D/pins"
DS=$REPO/tools/image/doom.sh
OMK_DOOM_PINS=$D/pins bash "$DS" find "$D/work" >"$W/dm1" 2>&1; rc1=$?
OMK_DOOM_PINS=$D/pins OMK_DOOM_BIN=$D/work/doom/chocolate-doom-linux-arm64 bash "$DS" find "$D/nowhere" >"$W/dm2" 2>&1; rc2=$?
mkdir -p "$D/bad/doom"; printf 'another build\n' > "$D/bad/doom/chocolate-doom-linux-arm64"; cp "$D/work/doom/chocolate-doom-3.1.1.tar.gz" "$D/bad/doom/"
OMK_DOOM_PINS=$D/pins bash "$DS" find "$D/bad" >"$W/dm3" 2>&1; rc3=$?
mkdir -p "$D/nosrc/doom"; cp "$D/work/doom/chocolate-doom-linux-arm64" "$D/nosrc/doom/"
OMK_DOOM_PINS=$D/pins bash "$DS" find "$D/nosrc" >"$W/dm4" 2>&1; rc4=$?
OMK_DOOM_PINS=$D/pins bash "$DS" find "$D/empty" >"$W/dm5" 2>&1; rc5=$?
if [ $rc1 = 0 ] && grep -qx "bin=$D/work/doom/chocolate-doom-linux-arm64" "$W/dm1" && grep -qx "src=$D/work/doom/chocolate-doom-3.1.1.tar.gz" "$W/dm1" \
  && [ $rc2 = 0 ] && grep -qx "src=$D/work/doom/chocolate-doom-3.1.1.tar.gz" "$W/dm2" \
  && [ $rc3 = 1 ] && grep -q 'DOOM: .*does not match' "$W/dm3" && ! grep -q '^bin=' "$W/dm3" \
  && [ $rc4 = 1 ] && grep -q 'DOOM: no source tarball' "$W/dm4" && [ $rc5 = 1 ] && grep -q 'DOOM: no Chocolate Doom binary' "$W/dm5"; then
  ok "doom.sh find: the pinned build in WORK/doom (or OMK_DOOM_BIN) with its source tarball beside it; another build, a missing source or no binary is refused with a DOOM: line"
else bad "doom.sh find (rc=$rc1/$rc2/$rc3/$rc4/$rc5)" "$W/dm3"; fi
printf 'format=1\npackage name=bash version=5.3-1 base=bash repo=core license=GPL\n' > "$D/out/sources-v1.txt"
OMK_DOOM_PINS=$D/pins bash "$DS" record "$D/tree" "" "$D/out" "$D/out/sources-v1.txt" >"$W/dr0" 2>&1; rc0=$?
printf 'fake chocolate-doom\n' > "$D/tree/usr/local/lib/omarkable/doom/3.1.1/chocolate-doom"
OMK_DOOM_PINS=$D/pins bash "$DS" record "$D/tree" "" "$D/out" "$D/out/sources-v1.txt" >"$W/dr1" 2>&1; rc1=$?
OMK_DOOM_PINS=$D/pins bash "$DS" record "$D/tree" "$D/work/doom/chocolate-doom-3.1.1.tar.gz" "$D/out" "$D/out/sources-v1.txt" >"$W/dr2" 2>&1; rc2=$?
OMK_DOOM_PINS=$D/pins bash "$DS" record "$D/tree" "$D/work/doom/chocolate-doom-3.1.1.tar.gz" "$D/out" "$D/out/sources-v1.txt" >"$W/dr3" 2>&1; rc3=$?
if [ $rc0 = 0 ] && [ $rc1 = 1 ] && grep -q 'DOOM: .*no source tarball' "$W/dr1" && [ $rc2 = 0 ] && [ $rc3 = 0 ] \
  && cmp -s "$D/out/chocolate-doom-3.1.1.tar.gz" "$D/work/doom/chocolate-doom-3.1.1.tar.gz" \
  && [ "$(grep -c '^app name=chocolate-doom ' "$D/out/sources-v1.txt")" = 1 ] && grep -q '^package name=bash ' "$D/out/sources-v1.txt" \
  && grep -qx "app name=chocolate-doom version=3.1.1 app=doom license=GPL-2.0-or-later upstream=https://www.chocolate-doom.org/ source=chocolate-doom-3.1.1.tar.gz sha256=$(sha "$D/work/doom/chocolate-doom-3.1.1.tar.gz") build=apps/doom/build.sh" "$D/out/sources-v1.txt"; then
  ok "doom.sh record: an image with Chocolate Doom gets its source tarball beside the sources manifest and one app line in it; without the tarball it fails, without the binary it adds nothing"
else bad "doom.sh record (rc=$rc0/$rc1/$rc2/$rc3)" "$W/dr2"; fi
OMK_SOURCES_CODELOAD=file://$D/nowhere bash "$REPO/tools/image/sources.sh" fetch "$D/out/sources-v1.txt" "$D/fetched" --only chocolate-doom >"$W/df1" 2>&1; rc1=$?
printf 'tampered\n' > "$D/out/chocolate-doom-3.1.1.tar.gz"
OMK_SOURCES_CODELOAD=file://$D/nowhere bash "$REPO/tools/image/sources.sh" fetch "$D/out/sources-v1.txt" "$D/fetched2" --only chocolate-doom >"$W/df2" 2>&1; rc2=$?
if [ $rc1 = 0 ] && cmp -s "$D/fetched/omarkable/chocolate-doom-3.1.1/chocolate-doom-3.1.1.tar.gz" "$D/work/doom/chocolate-doom-3.1.1.tar.gz" \
  && grep -q "^ok	omarkable	chocolate-doom	3.1.1	" "$D/fetched/fetch-report.txt" && grep -q 'omarkable/chocolate-doom-3.1.1/chocolate-doom-3.1.1.tar.gz' "$D/fetched/SHA256SUMS" \
  && [ $rc2 = 1 ] && grep -q "^MISSING	omarkable	chocolate-doom	" "$D/fetched2/fetch-report.txt"; then
  ok "sources.sh fetch: an app line's source tarball (next to the manifest) is copied in after its sha256 check; a changed file is MISSING"
else bad "sources.sh fetch of an app line (rc=$rc1/$rc2)" "$W/df1"; fi
if grep -q 'tools/image/doom.sh" find' "$REPO/tools/image/build.sh" && grep -q 'tools/image/doom.sh" record' "$REPO/tools/image/build.sh" \
  && grep -q 'rm -f "$R/var/tmp/omk-doom-bin"' "$REPO/tools/image/build.sh" && grep -q 'doom_source=' "$REPO/tools/image/build.sh"; then
  ok "build.sh: DOOM gets the pinned build (doom.sh find) and the image's sources the Chocolate Doom tarball (doom.sh record); the binary's copy leaves the root"
else bad "build.sh: the DOOM binary and its source in the image"; fi

# ---- the estimate shown before the method question (host/image.sh omk_image_minutes): the download at an
# assumed 10 MB/s, the copy to the tablet at the measured 9 MB/s and the measured 11 minutes on the tablet
# (the v1.0.736 image of 1409 MB: 12.9 minutes measured with it already on the computer, 2026-12-28)
est() { bash -c '. "$1/host/image.sh"; OMK_IMAGE_LINE="image version=v1 file=f size=$2"; omk_image_minutes' _ "$REPO" "$1"; }
e1=$(est 1409076790) e2=$(est 1809017553)
if [ "$e1" = 15 ] && [ "$e2" = 17 ]; then
  ok "omk_image_minutes: 15 minutes for the 1409 MB image, 17 for 1809 MB (download, copy, 11 minutes on the tablet)"
else bad "omk_image_minutes: $e1 and $e2 minutes (want 15 and 17)"; fi

# ---- 5. a reMarkable release joins an image's tested list (index.sh tested, publish.sh --add-tested-os),
# and the base image of a release in one command (tools/image/release.sh: bake on a fake builder from a
# fresh clone of a fake public repository, publish to the fake rsync mirrors, attach to a fake GitHub
# release, verify as a user; add-tested-os)
I5=$W/index5.txt; cp "$I" "$I5"; cp "$I.sig" "$I5.sig"
bash "$IDX" tested "$I5" 3.31.0.5 >"$W/t1" 2>&1; rc=$?
l612=$(grep 'version=v1.0.612-bbbbbbb' "$I5"); l600=$(grep 'version=v1.0.600-aaaaaaa' "$I5")
if [ $rc = 0 ] && case $l612 in *' tested_remarkable_os=3.29.1.0,3.30.0.0,3.31.0.5 '*) true ;; *) false ;; esac && case $l600 in *' tested_remarkable_os=3.29.1.0 '*) true ;; *) false ;; esac \
   && grep -q '^signed_utc=unsigned$' "$I5" && [ ! -e "$I5.sig" ] && [ "$(grep -c '^image ' "$I5")" = 2 ]; then
  ok "index tested: the OS joins the newest stable image's tested list, the other image unchanged, the signature removed"
else bad "index tested (rc=$rc)" "$W/t1"; fi
cp "$I5" "$W/i5a"; bash "$IDX" tested "$I5" 3.31.0.5 >/dev/null 2>&1; bash "$IDX" tested "$I5" 3.31.0.5 --image v1.0.600-aaaaaaa >/dev/null 2>&1
if cmp -s <(grep v1.0.612 "$W/i5a") <(grep v1.0.612 "$I5") && grep -q 'version=v1.0.600-aaaaaaa .* tested_remarkable_os=3.29.1.0,3.31.0.5 ' "$I5"; then
  ok "index tested: listed once (a second run changes nothing); --image names another image"
else bad "index tested twice or --image" "$I5"; fi
bash "$IDX" tested "$I5" 3.31 >/dev/null 2>&1; r1=$?; bash "$IDX" tested "$I5" '3.31.0.5;x' >/dev/null 2>&1; r2=$?; bash "$IDX" tested "$I5" 3.31.0.6 --image v9.9.9-zzzzzzz >/dev/null 2>&1; r3=$?
printf 'format=1\nsigned_utc=unsigned\nimage version=v1.0.5-ccccccc channel=stable file=f sha256=%064d size=1 tested_remarkable_os= sources=x\n' 0 >"$W/i5e"
bash "$IDX" tested "$W/i5e" 3.31.0.5 >/dev/null 2>&1
if grep -q ' tested_remarkable_os=3.31.0.5 ' "$W/i5e"; then ok "index tested: an empty tested list gets the OS alone (no leading comma)"; else bad "index tested, empty list" "$W/i5e"; fi
if [ "$r1$r2$r3" = 221 ]; then ok "index tested: refuses a malformed OS version (exit 2) and an image the index does not hold (exit 1)"; else bad "index tested refusals: $r1 $r2 $r3"; fi
# publish.sh --add-tested-os against the fake rsync mirrors (they hold the index of section 2)
cp "$A/index.txt" "$W/a-before"; : >"$FAKE_RSYNC_LOG"
OMK_PUBLISH_RSYNC=$W/fakebin/rsync bash "$PUB" --config "$W/publish.conf" --add-tested-os 3.31.0.5 >"$W/t2" 2>&1; rc=$?
if [ $rc = 0 ] && cmp -s "$W/a-before" "$A/index.txt" && grep -q 'dry run: nothing was changed' "$W/t2"; then ok "publish --add-tested-os: a dry run changes no index"; else bad "publish --add-tested-os dry run (rc=$rc)" "$W/t2"; fi
FAKE_RSYNC_DOWN=mirror-b.example OMK_PUBLISH_RSYNC=$W/fakebin/rsync bash "$PUB" --execute --config "$W/publish.conf" --add-tested-os 3.31.0.5 >"$W/t3" 2>&1; rc=$?
if [ $rc != 0 ] && cmp -s "$W/a-before" "$A/index.txt"; then ok "publish --add-tested-os: a mirror down changes no index"; else bad "publish --add-tested-os with a mirror down (rc=$rc)" "$W/t3"; fi
OMK_PUBLISH_RSYNC=$W/fakebin/rsync bash "$PUB" --execute --config "$W/publish.conf" --add-tested-os 3.31.0.5 >"$W/t4" 2>&1; rc=$?
if [ $rc = 0 ] && grep -q 'version=v1.0.612-bbbbbbb .* tested_remarkable_os=3.29.1.0,3.31.0.5 ' "$A/index.txt" && cmp -s "$A/index.txt" "$B/index.txt" \
   && bash "$IDX" verify "$A/index.txt" "$W/signers" >/dev/null 2>&1 && [ "$(grep -c '^image ' "$A/index.txt")" = 2 ] \
   && grep -q -- '--delay-updates .*index.txt .*index.txt.sig mirror-b.example:/images/' "$FAKE_RSYNC_LOG" && ! grep -q 'omarkable-base-.*--partial-dir\|--partial-dir.*omarkable-base-' "$FAKE_RSYNC_LOG"; then
  ok "publish --add-tested-os: the same signed index with the OS added goes to both mirrors in one --delay-updates rsync each; no image is uploaded"
else bad "publish --add-tested-os (rc=$rc)" "$W/t4"; fi

# release.sh: a fake builder (ssh runs the command here), a fake public repository with a fake build.sh
RB=$W/rb; mkdir -p "$RB/bin" "$RB/work/doom" "$RB/dir" "$RB/cache"
printf '#!/bin/bash\nwhile [ $# -gt 0 ]; do case $1 in -o | -F) shift 2 ;; -*) shift ;; *) break ;; esac; done\nh=$1; shift\necho "ssh $h $*" >> "%s/ssh.log"\n[ "$h" = "${FAKE_BUILDER_DOWN:-}" ] && exit 255\nexec bash -c "$*"\n' "$RB" >"$RB/bin/ssh"
printf '#!/bin/sh\n[ "$1" = -n ] && shift\nexec "$@"\n' >"$RB/bin/sudo"
cat >"$RB/bin/gh" <<GHF
#!/bin/bash
echo "gh \$*" >> "$RB/gh.log"
tag=\$3
case "\$1 \$2" in
  "release view") [ "\$tag" = -R ] && { cat "$G/latest-tag"; exit 0; }; cat "$GA/\$tag.notes" 2>/dev/null || echo "- the changelog" ;;
  "release edit") cp "\$7" "$GA/\$tag.notes" ;;
  "release upload") shift 3; [ "\$1" = -R ] && shift 2; [ "\$1" = --clobber ] && shift
    mkdir -p "$GA/\$tag" && cp "\$@" "$GA/\$tag/" ;;
  *) exit 1 ;;
esac
GHF
chmod +x "$RB/bin/ssh" "$RB/bin/sudo" "$RB/bin/gh"
PR=$RB/pubsrc; mkdir -p "$PR/tools/image"
printf '#!/bin/bash\necho "v1.0.900-$(git rev-parse --short=7 HEAD)"\n' >"$PR/tools/version.sh"
printf '#!/bin/bash\nexit 0\n' >"$PR/tools/image/doom.sh"
mkdir -p "$PR/full"; printf '# the keep list\nsway\nseatd\npath /usr/local/bin\npath /usr/local\n?quickshell\nclaude-code\npath? /usr/local/lib/omarkable/koreader\n' >"$PR/full/keep.txt"
cat >"$PR/tools/image/build.sh" <<'FB'
#!/bin/bash
# fake build.sh: the outputs of a clean build (FAKE_BUILD_FAIL=1: a failed build); records its environment
while [ $# -gt 0 ]; do case $1 in --work) w=$2; shift ;; --version) v=$2; shift ;; esac; shift; done
[ "${FAKE_BUILD_FAIL:-0}" = 1 ] && { echo "build: apps failed"; exit 1; }
o=$w/out f=omarkable-base-$v-aarch64.tar.gz; mkdir -p "$o"
echo "patterns=${OMK_AUDIT_PATTERNS:-none} allow=${OMK_AUDIT_ALLOW:-none} sde=$SOURCE_DATE_EPOCH pat_there=$([ -s "${OMK_AUDIT_PATTERNS:-/nonexistent}" ] && echo yes)" >"$w/build-env.txt"
# a tiny base tree: sway installed (FAKE_BUILD_NOSWAY=1: not), claude-code left out, /usr/local/bin there
t=$w/tree; rm -rf "$t"; mkdir -p "$t/var/lib/pacman/local/seatd-0.9-1" "$t/usr/local/bin" "$t/var/lib/omarkable"
echo x >"$t/var/lib/pacman/local/seatd-0.9-1/desc"
[ "${FAKE_BUILD_NOSWAY:-0}" = 1 ] || { mkdir -p "$t/var/lib/pacman/local/sway-1.11-2"; echo x >"$t/var/lib/pacman/local/sway-1.11-2/desc"; }
printf '# left out\npackage claude-code defaults LicenseRef-claude-code\n' >"$t/var/lib/omarkable/image-left-out.txt"
printf 'fake base image %s\n' "$v" >"$t/usr/local/bin/omarkable-version"
tar -C "$t" -czf "$o/$f" .
s=$( (sha256sum "$o/$f" 2>/dev/null || shasum -a 256 "$o/$f") | cut -d' ' -f1); n=$(wc -c <"$o/$f" | tr -d ' ')
printf '%s  %s\n' "$s" "$f" >"$o/$f.sha256"
printf 'version=%s\nchannel=stable\nfile=%s\nsha256=%s\nsize=%s\ntree_kib=2400000\nbuilt_utc=2027-01-01T08:00:00Z\n' "$v" "$f" "$s" "$n" >"$o/build-$v.env"
echo 'AUDIT OK: no per-device or personal data found' >"$o/audit-$v.txt"
echo 'package name=bash version=5.3-1' >"$o/sources-$v.txt"; echo 'OWNERS OK' >"$o/owners-$v.txt"
echo "build: phase apps: 1 s"
FB
printf '#!/bin/bash\n[ "$1" = fetch ] || exit 2\nmkdir -p "$3/core/bash-5.3-1" "$3/.cache/tree" && echo cache >"$3/.cache/tree/x" && echo src >"$3/core/bash-5.3-1/packaging.tar.gz" && echo "x  core/bash-5.3-1/packaging.tar.gz" >"$3/SHA256SUMS"\n' >"$PR/tools/image/sources.sh"
chmod +x "$PR/tools/version.sh" "$PR/tools/image/"*.sh
git -C "$PR" init -q && git -C "$PR" add -A && git -C "$PR" -c user.name=t -c user.email=t@t commit -q -m public
PSHA=$(git -C "$PR" rev-parse HEAD) PV=v1.0.900-$(git -C "$PR" rev-parse --short=7 HEAD)
printf 'secret-pattern\tx\n' >"$RB/patterns.tsv"
sed "s#^target mirror-a .*#target mirror-a mirror-a.example:/images method=rsync url=file://$A#; s#^target mirror-b .*#target mirror-b mirror-b.example:/images method=rsync url=file://$B#" "$W/publish.conf" >"$RB/publish.conf"
printf 'builder fakebuilder\nbuilder_work %s\nbuilder_dir %s\naudit_patterns %s\ngithub_repo testowner/omarkable\n' "$RB/work" "$RB/dir" "$RB/patterns.tsv" >>"$RB/publish.conf"
REL=$REPO/tools/image/release.sh
relrun() {
  env PATH="$RB/bin:$PATH" OMK_PUBLISH_CONF=$RB/publish.conf OMK_RELEASE_SSH=$RB/bin/ssh OMK_PUBLISH_GH=$RB/bin/gh OMK_PUBLISH_RSYNC=$W/fakebin/rsync \
    OMK_RELEASE_POLL=0 OMK_RELEASE_TIMEOUT=60 XDG_CACHE_HOME=$RB/cache OMK_IMAGE_MIRRORS="file://$A file://$B" OMK_IMAGE_GITHUB_URL=$GHURL \
    OMK_IMAGE_SIGNERS=$W/signers bash "$REL" "$@"
}
cp "$A/index.txt" "$W/a-before"
relrun all --sha "$PSHA" --tag v1.0.900 --version "$PV" --repo-url "$PR" >"$W/r0" 2>&1; rc=$?
if [ $rc = 0 ] && grep -q 'plan: bake' "$W/r0" && cmp -s "$W/a-before" "$A/index.txt" && [ ! -e "$RB/dir/build.log" ]; then ok "release.sh all: without --execute only the plan (setup checked, nothing built or changed)"
else bad "release.sh all dry run (rc=$rc)" "$W/r0"; fi
relrun all --execute --sha "$PSHA" --tag v1.0.900 --version v1.0.900-0000000 --repo-url "$PR" >"$W/r1" 2>&1; rc=$?
if [ $rc = 1 ] && grep -q "the public clone says $PV, the release is v1.0.900-0000000" "$W/r1" && [ ! -e "$RB/dir/build.log" ] && cmp -s "$W/a-before" "$A/index.txt" && [ ! -e "$RB/dir/private" ]; then
  ok "release.sh: a public clone whose version is not the release's is refused before any build; the private patterns are removed"
else bad "release.sh version mismatch (rc=$rc)" "$W/r1"; fi
FAKE_BUILD_FAIL=1 relrun all --execute --sha "$PSHA" --tag v1.0.900 --version "$PV" --tested-os 3.29.1.0 --repo-url "$PR" >"$W/r2" 2>&1; rc=$?
if [ $rc = 1 ] && grep -q 'bake: the build failed' "$W/r2" && cmp -s "$W/a-before" "$A/index.txt" && [ ! -e "$RB/dir/private" ]; then
  ok "release.sh: a failed build stops the release before any upload; no index changes; the private patterns are removed"
else bad "release.sh failed build (rc=$rc)" "$W/r2"; fi
: >"$FAKE_RSYNC_LOG"
FAKE_BUILD_NOSWAY=1 relrun all --execute --sha "$PSHA" --tag v1.0.900 --version "$PV" --tested-os 3.29.1.0 --repo-url "$PR" >"$W/r2b" 2>&1; rc=$?
if [ $rc = 1 ] && grep -q 'keep-check: kept package sway is not in the image (nor in its image-left-out.txt)' "$W/r2b" && grep -q 'bake: the image lacks what full mode' "$W/r2b" \
   && cmp -s "$W/a-before" "$A/index.txt" && ! grep -q -- '--partial-dir' "$FAKE_RSYNC_LOG"; then
  ok "release.sh: an image without a package full mode's keep list requires is refused before any upload (a tablet would refuse it: 'kept package ... is missing')"
else bad "release.sh keep-check in bake (rc=$rc)" "$W/r2b"; fi
: >"$FAKE_RSYNC_LOG"; rm -rf "$GA/v1.0.900"
rc=$(OMK_IMAGE_MIN_OS=3.26.0 relrun all --sha "$PSHA" --tag v1.0.900 --version "$PV" --repo-url "$PR" >/dev/null 2>&1; echo $?)
if [ "$rc" = 2 ]; then ok "release.sh: a malformed OMK_IMAGE_MIN_OS is refused (exit 2)"; else bad "release.sh: OMK_IMAGE_MIN_OS=3.26.0 (rc=$rc)"; fi
OMK_IMAGE_MIN_OS=3.26.0.68 relrun all --execute --sha "$PSHA" --tag v1.0.900 --version "$PV" --tested-os 3.29.1.0 --repo-url "$PR" >"$W/r3" 2>&1; rc=$?
PF=omarkable-base-$PV-aarch64.tar.gz
if [ $rc = 0 ] && grep -q "done: $PV is on every mirror and on v1.0.900, verified" "$W/r3" && cmp -s "$A/$PF" "$RB/cache/omarkable/release-images/$PV/$PF" && cmp -s "$B/$PF" "$A/$PF" \
   && grep -q "^image version=$PV channel=stable .* tested_remarkable_os=3.29.1.0 sources=file://$A/sources/$PV/" "$A/index.txt" && cmp -s "$A/index.txt" "$B/index.txt" \
   && [ -s "$A/sources/$PV/SOURCES.txt" ] && grep -q 'written offer' "$B/sources/$PV/SOURCES.txt" && [ -s "$B/sources/$PV/core/bash-5.3-1/packaging.tar.gz" ] && [ -s "$A/$PF.sha256" ] \
   && cmp -s "$GA/v1.0.900/index.txt" "$A/index.txt" && cmp -s "$GA/v1.0.900/index.txt.sig" "$A/index.txt.sig" && cmp -s "$GA/v1.0.900/$PF" "$A/$PF" && [ -s "$GA/v1.0.900/$PF.sha256" ]; then
  ok "release.sh all --execute: baked from the public clone, the image and its sources on both mirrors, the signed index switched, the same four files on the GitHub release, verified"
else bad "release.sh all --execute (rc=$rc)" "$W/r3"; fi
if grep -q "^image version=$PV .* min_remarkable_os=3.26.0.68 tested_remarkable_os=3.29.1.0 " "$A/index.txt" && grep -q "publish: min_remarkable_os=3.26.0.68" "$W/r3"; then
  ok "release.sh all: OMK_IMAGE_MIN_OS offers the image to older capable releases (min_remarkable_os), the tested list unchanged"
else bad "release.sh all: min_remarkable_os from OMK_IMAGE_MIN_OS" "$A/index.txt"; fi
if grep -q 'keep-check: every kept package is in the image or left out on purpose (1 left out: claude-code), every kept path is there' "$W/r3" && grep -q 'keep-check: optional (?) packages not in this image: quickshell' "$W/r3"; then
  ok "release.sh keep-check: kept packages installed or left out on purpose (claude-code), paths there, a missing ? package reported"
else bad "release.sh keep-check report" "$W/r3"; fi
if grep -q '^- the changelog$' "$GA/v1.0.900.notes" && grep -q "^## Base image$" "$GA/v1.0.900.notes" && grep -q "^- file://$B/$PF$" "$GA/v1.0.900.notes" \
   && grep -q "sources/$PV/" "$GA/v1.0.900.notes" && grep -q 'github.com/peconi/omarkable/issues' "$GA/v1.0.900.notes" && grep -q "release edit v1.0.900 -R testowner/omarkable --notes-file" "$RB/gh.log"; then
  ok "release.sh github: the release notes keep the changelog and gain a Base image section (the mirrors, the sha256, the sources and the written offer)"
else bad "release.sh github: the release notes" "$GA/v1.0.900.notes"; fi
if grep -q "pat_there=yes" "$RB/work/build-env.txt" && grep -q "patterns=$RB/dir/private/patterns.tsv" "$RB/work/build-env.txt" && [ ! -e "$RB/dir/private" ] \
   && ! grep -q secret-pattern "$W/r3" "$RB/dir/build.log" && grep -q "sudo -n env SOURCE_DATE_EPOCH=" "$RB/dir/launch.sh"; then
  ok "release.sh bake: build.sh ran under sudo with the private audit patterns, which were removed after; they never reach a log"
else bad "release.sh bake: the audit patterns" "$RB/work/build-env.txt"; fi
src=$(grep -n -- "--partial-dir=.rsync-partial --exclude=.cache --delete --delete-excluded .*sources/$PV/ mirror-b.example:/images/sources/$PV/" "$FAKE_RSYNC_LOG" | head -n 1 | cut -d: -f1)
idx=$(grep -n -- "--delay-updates .*index.txt .*index.txt.sig mirror-a.example:/images/" "$FAKE_RSYNC_LOG" | head -n 1 | cut -d: -f1)
if [ -n "$src" ] && [ -n "$idx" ] && [ "$src" -lt "$idx" ] && grep -q -- "-rtc -n -i --exclude=.cache .*sources/$PV/ mirror-a.example:/images/sources/$PV/" "$FAKE_RSYNC_LOG" \
   && [ ! -e "$A/sources/$PV/.cache" ] && [ -s "$A/sources/$PV/core/bash-5.3-1/packaging.tar.gz" ]; then
  ok "release.sh: the sources (without sources.sh's .cache) and the .sha256 are on every mirror, verified, before the index switches"
else bad "release.sh order (sources $src, index $idx)" "$FAKE_RSYNC_LOG"; fi
echo corrupt >"$GA/v1.0.900/$PF"
relrun verify --version "$PV" --tag v1.0.900 >"$W/r4" 2>&1; rc=$?
if [ $rc = 1 ] && grep -q "releases/download/v1.0.900: the image does not match the index" "$W/r4"; then ok "release.sh verify: a GitHub asset that does not match the signed index fails the check"
else bad "release.sh verify, corrupt GitHub asset (rc=$rc)" "$W/r4"; fi
cp "$A/$PF" "$GA/v1.0.900/$PF"
relrun verify --version "$PV" --tag v1.0.900 --os 3.25.0.1 >"$W/r5" 2>&1; rc=$?
if [ $rc = 1 ] && grep -q "the installer's pick for reMarkable OS 3.25.0.1 (untested, offered after the prompt) is '', not $PV" "$W/r5"; then ok "release.sh verify: an OS below the image's min_remarkable_os, which the installer would not pick it for, fails the check"
else bad "release.sh verify, OS below min_remarkable_os (rc=$rc)" "$W/r5"; fi
# The installer offers an image to an untested release at or above its min_remarkable_os after its
# prompt (host/image.sh omk_image_probe: allow=1 for a capable or --allow-untested-os release), so
# verify --os passes there too and says so (release10: --os 3.26.0.68 failed on v1.0.1355, min 3.26.0.68)
relrun verify --version "$PV" --tag v1.0.900 --os 3.26.0.68 >"$W/r5m" 2>&1; rc=$?
if [ $rc = 0 ] && grep -q "the pick for reMarkable OS 3.26.0.68 (untested, offered after the prompt) is $PV" "$W/r5m"; then ok "release.sh verify --os: an untested OS equal to min_remarkable_os passes (untested, offered after the prompt), as the installer picks"
else bad "release.sh verify, OS = min_remarkable_os (rc=$rc)" "$W/r5m"; fi
relrun verify --version "$PV" --tag v1.0.900 --os 3.31.0.9 >"$W/r5n" 2>&1; rc=$?
if [ $rc = 0 ] && grep -q "the pick for reMarkable OS 3.31.0.9 (untested, offered after the prompt) is $PV" "$W/r5n"; then ok "release.sh verify --os: a newer untested OS passes (untested, offered after the prompt)"
else bad "release.sh verify, newer untested OS (rc=$rc)" "$W/r5n"; fi
relrun verify --version "$PV" --tag v1.0.900 --os 3.29.1.0 >"$W/r5t" 2>&1; rc=$?
if [ $rc = 0 ] && grep -q "the pick for reMarkable OS 3.29.1.0 is $PV" "$W/r5t" && ! grep -q untested "$W/r5t"; then ok "release.sh verify --os: a tested OS passes without the untested note"
else bad "release.sh verify, tested OS (rc=$rc)" "$W/r5t"; fi
relrun verify --version "$PV" --tag v1.0.900 --os 3.31.0.5 >"$W/r5o" 2>&1; rc=$?
if [ $rc = 1 ] && grep -q "the installer's pick for reMarkable OS 3.31.0.5 is 'v1.0.612-bbbbbbb', not $PV" "$W/r5o"; then ok "release.sh verify --os: an OS another image is tested on still needs the tested pick (no untested fallback)"
else bad "release.sh verify, OS tested on another image (rc=$rc)" "$W/r5o"; fi
relrun carry --execute --tag v1.0.901 >"$W/r5b" 2>&1; rc=$?
if [ $rc = 0 ] && cmp -s "$GA/v1.0.901/$PF" "$A/$PF" && cmp -s "$GA/v1.0.901/index.txt" "$A/index.txt" && cmp -s "$GA/v1.0.901/index.txt.sig" "$A/index.txt.sig" \
   && [ "$(cut -d' ' -f1 "$GA/v1.0.901/$PF.sha256")" = "$(sha "$A/$PF")" ] && grep -q "No new base image for this release: the assets carry $PF" "$GA/v1.0.901.notes"; then
  ok "release.sh carry: a release without a new image carries the newest image, its .sha256 and the mirrors' index on GitHub (the Latest release always serves an image)"
else bad "release.sh carry (rc=$rc)" "$W/r5b"; fi
mv "$RB/cache/omarkable/release-images/$PV" "$RB/cache.away"
relrun carry --execute --tag v1.0.902 >"$W/r5c" 2>&1; rc=$?
if [ $rc = 0 ] && cmp -s "$GA/v1.0.902/$PF" "$A/$PF" && cmp -s "$GA/v1.0.902/index.txt" "$A/index.txt"; then ok "release.sh carry: without a local copy the image is downloaded from the first mirror and checked"
else bad "release.sh carry, download (rc=$rc)" "$W/r5c"; fi
mv "$RB/cache.away" "$RB/cache/omarkable/release-images/$PV"
echo v1.0.901 >"$G/latest-tag"
cp "$A/index.txt" "$W/a-before"
relrun add-tested-os 3.31.0.9 >"$W/r6" 2>&1; rc=$?
if [ $rc = 0 ] && cmp -s "$W/a-before" "$A/index.txt"; then ok "release.sh add-tested-os: without --execute nothing changes"; else bad "release.sh add-tested-os dry run (rc=$rc)" "$W/r6"; fi
relrun add-tested-os 3.31.0.9 --execute >"$W/r7" 2>&1; rc=$?
if [ $rc = 0 ] && grep -q "^image version=$PV .* tested_remarkable_os=3.29.1.0,3.31.0.9 " "$A/index.txt" && cmp -s "$A/index.txt" "$B/index.txt" && cmp -s "$GA/v1.0.900/index.txt" "$A/index.txt" \
   && cmp -s "$GA/v1.0.900/index.txt.sig" "$A/index.txt.sig" && cmp -s "$GA/v1.0.901/index.txt" "$A/index.txt" && cmp -s "$GA/v1.0.901/index.txt.sig" "$A/index.txt.sig" && bash "$IDX" verify "$A/index.txt" "$W/signers" >/dev/null 2>&1 && grep -q "the pick for reMarkable OS 3.31.0.9 is $PV" "$W/r7" \
   && grep -q 'version=v1.0.612-bbbbbbb .* tested_remarkable_os=3.29.1.0,3.31.0.5 ' "$A/index.txt"; then
  ok "release.sh add-tested-os OS --execute: the newest image lists OS on both mirrors, on its GitHub release and on the Latest release, signed again, and the installer picks it for OS"
else bad "release.sh add-tested-os (rc=$rc)" "$W/r7"; fi
FAKE_BUILDER_DOWN=fakebuilder relrun check >"$W/r8" 2>&1; rc=$?
if [ $rc = 2 ] && grep -q 'the builder fakebuilder does not answer' "$W/r8"; then ok "release.sh check: a builder that does not answer is a setup error"; else bad "release.sh check, builder down (rc=$rc)" "$W/r8"; fi

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" = 0 ]
