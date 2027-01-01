#!/usr/bin/env bash
# tools/image/publish.sh: publish a base image to every configured mirror, in a pair or more
# (docs/images.md). Dry run by default: prints each step; --execute does it.
#
#   tools/image/publish.sh [--execute] [--rsync | --ssh] [--config FILE] --tested-os V[,V...] [--min-os V] [--sources URL] OUTDIR VERSION
#   tools/image/publish.sh [--execute] [--rsync | --ssh] [--config FILE] --add-tested-os OS [--image VERSION]
#        no upload of an image: the mirrors' current index with reMarkable OS OS added to an image's
#        tested list (tools/image/index.sh tested; default the newest stable image), signed again and
#        switched on every target exactly as step 3 below (the compat watcher's release after its
#        device start; tools/image/release.sh add-tested-os also refreshes the GitHub copy)
#
# OUTDIR holds what tools/image/build.sh made: omarkable-base-VERSION-aarch64.tar.gz, build-VERSION.env
# and audit-VERSION.txt (which must end in AUDIT OK). The config is private and never in the
# repository (default ~/.config/omarkable/publish.conf, or OMK_PUBLISH_CONF):
#   target NAME HOST:/PATH [method=auto|rsync|ssh] [ssh_path=/ABS/PATH] [url=https://...]
#                               one line per mirror. method: rsync (every step one rsync), ssh (one plain
#                               command per ssh call, no shell: what a forced-command account runs, and the
#                               same lines on any stock server), or auto (the default): rsync when
#                               `rsync --list-only HOST:PATH/` answers (preferred on purpose: resumable,
#                               checksums on the server), else ssh when `ssh HOST true` does. --rsync or
#                               --ssh forces one method for every target.
#                               ssh_path: the folder as plain commands name it, when it differs from PATH
#                               (an rrsync account roots rsync at its folder; plain commands take absolute
#                               paths); default PATH. url: the folder's public URL; the ssh method reads the
#                               index and checks uploads over it where the server runs no cat or sha256sum
#   ssh_config FILE             optional: ssh and rsync's ssh run with -F FILE (aliases and keys)
#   rsync PROGRAM               optional: the rsync to use (default /opt/homebrew/bin/rsync on macOS,
#                               whose options match the servers' rsync; Apple's openrsync differs)
#   sign_key FILE               the index signing key (ssh-keygen ed25519)
# rsync (nothing runs on a mirror but rsync):
#   1. every target's index.txt is pulled; they must be the same (or all absent);
#   2. the image goes to every target (rsync -rt --chmod=D755,F644 --partial-dir=.rsync-partial: a
#      temporary name, renamed when complete), then is verified there without a download
#      (rsync -rtc -n -i prints nothing when the remote bytes match);
#   3. only when every target holds the image: the new index (made from the targets' current one,
#      signed) and its signature go to every target in ONE rsync with --delay-updates (never together
#      with --partial-dir: through rrsync that discards the files and still exits 0), then are verified
#      the same way.
# ssh (each line one ssh call running one plain command with absolute paths; no echo, no scp, no shell syntax):
#   1. the index: test -e DIR/index.txt, then cat DIR/index.txt (or a GET of url/index.txt);
#   2. once per target, a tiny probe file shows whether the server runs the file verbs (cat > PATH,
#      sha256sum PATH, chmod 644 FILE, mv -f) and is removed again (rm -f);
#   3. with them: mkdir -p DIR, chmod 755 DIR, cat > DIR/NAME.partial < FILE, sha256sum DIR/NAME.partial read
#      back (only its first field: the server may print the path absolute), chmod 644 DIR/NAME.partial, then
#      mv -f into place (one rename: the atomic switch); index.txt and index.txt.sig the same way, renamed one
#      call each (index.txt first). The .partial name stays even where cat > PATH is atomic itself, because a
#      stock server writes cat > PATH in place; the chmod calls make a server with a strict umask serve the files.
#      Without them (a server that has not added them yet): a tar stream (tar -xf - -C DIR) under the final
#      names, checked with sha256sum where it runs, else over url=, else with rsync -c -n where rsync
#      answers, else the check is SKIPPED with a message.
#   Tar streams take the account's umask: 022 gives 0644 and 0755, what a web server reads.
# Any failure stops the run before an index changes. One transfer at a time per target; times kept.
set -u -o pipefail
REPO=$(cd "$(dirname "$0")/../.." && pwd -P)
# shellcheck source=host/image.sh
. "$REPO/host/image.sh"
die() { printf 'publish: %s\n' "$*" >&2; exit "${2:-1}"; }
say() { printf 'publish: %s\n' "$*"; }

FORCE='' EXECUTE=0 CONF=${OMK_PUBLISH_CONF:-$HOME/.config/omarkable/publish.conf} TESTED='' MIN='' SRC='' ADDOS='' IMGV=''
args=()
while [ $# -gt 0 ]; do
  case $1 in
    --execute) EXECUTE=1 ;;
    --rsync) FORCE=rsync ;;
    --ssh) FORCE=ssh ;;
    --config) CONF=${2:-}; shift ;;
    --tested-os) TESTED=${2:-}; shift ;;
    --min-os) MIN=${2:-}; shift ;;
    --sources) SRC=${2:-}; shift ;;
    --add-tested-os) ADDOS=${2:-}; [ -n "$ADDOS" ] || die "--add-tested-os needs a reMarkable OS version" 2; shift ;;
    --image) IMGV=${2:-}; shift ;;
    -h | --help) sed -n '2,/^set -u/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    -*) die "unknown option $1" 2 ;;
    *) args+=("$1") ;;
  esac
  shift
done
if command -v sha256sum >/dev/null 2>&1; then SHA=(sha256sum); else SHA=(shasum -a 256); fi
lsha() { "${SHA[@]}" "$1" | cut -d' ' -f1; }
if [ -n "$ADDOS" ]; then
  [ ${#args[@]} = 0 ] || die "--add-tested-os takes no OUTDIR or VERSION (--image VERSION names the image)" 2
  [ -z "$TESTED$MIN$SRC" ] || die "--add-tested-os does not go with --tested-os, --min-os or --sources" 2
  [ -f "$CONF" ] || die "no publish config at $CONF (private; see docs/images.md)" 2
else
[ -z "$IMGV" ] || die "--image goes with --add-tested-os only" 2
[ ${#args[@]} = 2 ] || die "give OUTDIR and VERSION (--help)" 2
OUTDIR=${args[0]} VERSION=${args[1]}
[ -n "$TESTED" ] || die "--tested-os is required (the reMarkable OS versions this image was tested on)" 2
[ -f "$CONF" ] || die "no publish config at $CONF (private; see docs/images.md)" 2

name=omarkable-base-$VERSION-aarch64.tar.gz
img=$OUTDIR/$name env=$OUTDIR/build-$VERSION.env audit=$OUTDIR/audit-$VERSION.txt
[ -f "$img" ] && [ -f "$env" ] || die "no $name with build-$VERSION.env in $OUTDIR"
grep -q '^AUDIT OK' "$audit" 2>/dev/null || die "$audit does not end in AUDIT OK; an image is published only after a clean audit"
sha=$(sed -n 's/^sha256=//p' "$env" | head -n 1)
got=$(lsha "$img")
[ "$got" = "$sha" ] || die "$img has sha256 $got, the build record says $sha"
fi

cval() { sed -n "s/^$1[[:space:]]\{1,\}//p" "$CONF" | head -n 1; }
key=$(cval sign_key); key=${key/#\~/$HOME}
[ -n "$key" ] && [ -f "$key" ] || die "the config names no sign_key file"
sshcfg=$(cval ssh_config); sshcfg=${sshcfg/#\~/$HOME}
RSYNC=${OMK_PUBLISH_RSYNC:-$(cval rsync)}
if [ -z "$RSYNC" ]; then if [ -x /opt/homebrew/bin/rsync ]; then RSYNC=/opt/homebrew/bin/rsync; else RSYNC=rsync; fi; fi
names=() dests=() meths=() spaths=() urls=()
while read -r kw n d rest; do
  [ "$kw" = target ] || continue
  case $d in *:/*) ;; *) die "target $n: DEST must be HOST:/PATH" 2 ;; esac
  case $n$d in *[!A-Za-z0-9._/@:-]*) die "target $n: unexpected characters" 2 ;; esac
  m='' sp='' u=''
  set -f
  for o in $rest; do
    case $o in
      method=*) m=${o#method=} ;;
      auto | rsync | ssh) m=$o ;;
      ssh_path=*) sp=${o#ssh_path=} ;;
      url=*) u=${o#url=} ;;
      *) die "target $n: unknown option $o" 2 ;;
    esac
  done
  set +f
  m=${FORCE:-${m:-auto}}
  case $m in auto | rsync | ssh) ;; *) die "target $n: method must be auto, rsync or ssh" 2 ;; esac
  sp=${sp:-${d#*:}}; sp=${sp%/}
  case $sp in /*) ;; *) die "target $n: ssh_path must be an absolute path" 2 ;; esac
  case $sp in *[!A-Za-z0-9._/@-]*) die "target $n: ssh_path: plain characters only (one plain command per call)" 2 ;; esac
  case $u in '' | https://* | http://* | file:///*) ;; *) die "target $n: url must start with https://" 2 ;; esac
  case $u in *[!A-Za-z0-9._/@:%+-]*) die "target $n: url: unexpected characters" 2 ;; esac
  names+=("$n") dests+=("${d%/}") meths+=("$m") spaths+=("$sp") urls+=("${u%/}")
done <"$CONF"
[ ${#names[@]} -ge 1 ] || die "the config lists no target"
[ ${#names[@]} -ge 2 ] || say "warning: only one target; omarkable publishes to a pair of mirrors"
SSH=${OMK_PUBLISH_SSH:-ssh}
rs=("$RSYNC") sshc=("$SSH" -o BatchMode=yes)
if [ -n "$sshcfg" ]; then rs+=(-e "ssh -F $sshcfg -o BatchMode=yes"); sshc+=(-F "$sshcfg"); fi
tv=$(tar --version 2>/dev/null)
case $tv in *bsdtar*) tarc=(env COPYFILE_DISABLE=1 tar --no-xattrs --no-mac-metadata) ;; *) tarc=(tar) ;; esac   # no AppleDouble files from a Mac
hostof() { printf '%s' "${dests[$1]%%:*}"; }
rcmd() { "${sshc[@]}" "$(hostof "$1")" "$2"; }   # i "ONE plain command" (ssh method)

W=$(mktemp -d "${TMPDIR:-/tmp}/omk-publish.XXXXXX") || exit 1
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/new"

# detection: rsync first (preferred), then ssh HOST true
rsync_answers() {   # i: rsync runs for this account (it lists the folder, or says the folder is not there yet)
  local out
  out=$("${rs[@]}" --list-only "${dests[$1]}/" </dev/null 2>&1) && return 0
  case $out in *'failed: No such file or directory'*) return 0 ;; esac
  return 1
}
rsok=() fv=()
for i in "${!names[@]}"; do
  rsok[i]=0 fv[i]=''
  case ${meths[$i]} in
    auto)
      if rsync_answers "$i"; then meths[i]=rsync
      elif rcmd "$i" true </dev/null >/dev/null 2>&1; then meths[i]=ssh
      else die "${names[$i]} (${dests[$i]}) does not answer (neither rsync --list-only nor ssh true)"; fi ;;
    ssh) if rsync_answers "$i"; then rsok[i]=1; fi ;;   # for the rsync -c -n check when the server has no sha256sum
  esac
done

run() {   # description, then the command (only with --execute)
  local d=$1; shift
  if [ "$EXECUTE" = 1 ]; then say "$d"; "$@"; else say "would: $d"; fi
}
# same_on i LOCAL REMOTE_NAME: 0 the mirror holds exactly the local bytes, 1 it does not, 2 cannot tell (ssh to a
# server without sha256sum, no url= and no rsync). rsync and sha256sum compare on the server, without a download.
same_on() {
  local out want
  if [ "${meths[$1]}" = ssh ]; then
    want=$(lsha "$2")
    out=$(rcmd "$1" "sha256sum ${spaths[$1]}/$3" </dev/null 2>/dev/null | awk 'NR == 1 && length($1) == 64 { print $1 }')
    if [ -n "$out" ]; then
      [ "$out" = "$want" ] && return 0
      say "${names[$1]}: $3 reads back as $out on the mirror"; return 1
    fi
    if [ "${fv[$1]}" = 1 ]; then say "${names[$1]}: $3 is not on the mirror"; return 1; fi
    if [ -n "${urls[$1]}" ]; then
      out=$(curl -fsS -m 7200 "${urls[$1]}/$3" 2>/dev/null | "${SHA[@]}" | cut -d' ' -f1) || { say "${names[$1]}: $3 is not served at ${urls[$1]}/$3"; return 1; }
      if [ "$out" = "$want" ]; then say "${names[$1]}: $3 verified over HTTPS (${urls[$1]})"; return 0; fi
      say "${names[$1]}: $3 is served with sha256 $out (${urls[$1]})"; return 1
    fi
    if [ "${rsok[$1]}" = 1 ]; then
      out=$("${rs[@]}" -rtc -n -i "$2" "${dests[$1]}/$3" 2>&1) || { say "${names[$1]}: rsync check failed: $(printf '%s' "$out" | tail -n 1)"; return 1; }
      if [ -z "$out" ]; then say "${names[$1]}: $3 verified with rsync -c -n"; return 0; fi
      say "${names[$1]}: $3 differs on the mirror ($out)"; return 1
    fi
    say "SKIP ${names[$1]}: $3 not verified on the mirror: the server does not run sha256sum (yet), the target has no url= for an HTTPS check and no rsync"
    return 2
  fi
  out=$("${rs[@]}" -rtc -n -i "$2" "${dests[$1]}/$3" 2>&1) || { say "${names[$1]}: rsync failed: $(printf '%s' "$out" | tail -n 1)"; return 1; }
  [ -z "$out" ] || { say "${names[$1]}: $3 differs on the mirror ($out)"; return 1; }
}
staged() { if [ "${meths[$1]}" = ssh ] && [ "${fv[$1]}" = 1 ]; then printf '%s.partial' "$2"; else printf '%s' "$2"; fi; }
how() {
  case ${meths[$1]}:${fv[$1]} in
    rsync:*) printf 'rsync: a temporary name until complete' ;;
    ssh:1) printf 'ssh: cat > NAME.partial, read back, chmod 644, mv -f' ;;
    ssh:0) printf 'ssh: a tar stream under the final name; the server runs no cat > PATH or mv' ;;
    *) printf 'ssh: cat > NAME.partial and mv -f where the server runs them, else a tar stream' ;;
  esac
}
ihow() {
  case ${meths[$1]}:${fv[$1]} in
    rsync:*) printf 'one rsync, --delay-updates' ;;
    ssh:1) printf 'ssh: .partial files, read back, chmod 644, mv -f index.txt, then the signature' ;;
    *) printf 'ssh: one tar stream, index.txt then the signature' ;;
  esac
}
upload() {   # i LOCAL: to NAME (rsync: a temporary name; ssh: NAME.partial, or a tar stream under NAME)
  local n; n=$(basename "$2")
  if [ "${meths[$1]}" = ssh ]; then
    rcmd "$1" "mkdir -p ${spaths[$1]}" </dev/null || return 1
    if [ "${fv[$1]}" = 1 ]; then
      rcmd "$1" "chmod 755 ${spaths[$1]}" </dev/null || return 1   # a strict umask made it 0700
      rcmd "$1" "cat > ${spaths[$1]}/$n.partial" <"$2"; return
    fi
    "${tarc[@]}" -C "$(dirname "$2")" -cf - "$n" | rcmd "$1" "tar -xf - -C ${spaths[$1]}"
    return
  fi
  "${rs[@]}" -rt --chmod=D755,F644 --partial-dir=.rsync-partial "$2" "${dests[$1]}/"
}
place() {   # i NAME: ssh with the file verbs makes NAME.partial 0644, then renames it into place; nothing to do otherwise
  if [ "${meths[$1]}" = ssh ] && [ "${fv[$1]}" = 1 ]; then
    rcmd "$1" "chmod 644 ${spaths[$1]}/$2.partial" </dev/null && rcmd "$1" "mv -f ${spaths[$1]}/$2.partial ${spaths[$1]}/$2" </dev/null
  fi
}
upload_index() {   # i: index.txt and index.txt.sig
  local p=${spaths[$1]}
  if [ "${meths[$1]}" = ssh ]; then
    if [ "${fv[$1]}" = 1 ]; then
      rcmd "$1" "cat > $p/index.txt.partial" <"$W/new/index.txt" && rcmd "$1" "cat > $p/index.txt.sig.partial" <"$W/new/index.txt.sig" || return 1
      same_on "$1" "$W/new/index.txt" index.txt.partial && same_on "$1" "$W/new/index.txt.sig" index.txt.sig.partial || return 1
      rcmd "$1" "chmod 644 $p/index.txt.partial" </dev/null && rcmd "$1" "chmod 644 $p/index.txt.sig.partial" </dev/null || return 1
      rcmd "$1" "mv -f $p/index.txt.partial $p/index.txt" </dev/null && rcmd "$1" "mv -f $p/index.txt.sig.partial $p/index.txt.sig" </dev/null
      return
    fi
    "${tarc[@]}" -C "$W/new" -cf - index.txt index.txt.sig | rcmd "$1" "tar -xf - -C $p"
    return
  fi
  "${rs[@]}" -rt --chmod=D755,F644 --delay-updates "$W/new/index.txt" "$W/new/index.txt.sig" "${dests[$1]}/"
}
read_index() {   # i -> $W/cur.i/index.txt when there is one; prints none, a sha256, or "error: MESSAGE"
  local out rc p
  mkdir -p "$W/cur.$1"
  if [ "${meths[$1]}" = ssh ]; then
    p=${spaths[$1]}
    rcmd "$1" "test -e $p/index.txt" </dev/null >/dev/null 2>"$W/err.$1"; rc=$?
    case $rc in
      0) ;;
      1) echo none; return 0 ;;
      *) echo "error: ${names[$1]} (${dests[$1]}) does not answer: $(tail -n 1 "$W/err.$1")"; return 1 ;;
    esac
    if rcmd "$1" "cat $p/index.txt" </dev/null >"$W/cur.$1/index.txt" 2>"$W/err.$1"; then :
    elif [ -n "${urls[$1]}" ] && curl -fsS -m 60 -o "$W/cur.$1/index.txt" "${urls[$1]}/index.txt" 2>"$W/err.$1"; then :
    elif [ -n "${urls[$1]}" ]; then echo "error: ${names[$1]}: cannot read index.txt (no cat PATH on the server, and ${urls[$1]}/index.txt failed: $(tail -n 1 "$W/err.$1"))"; return 1
    else echo "error: ${names[$1]}: cannot read index.txt (the server does not run cat PATH and the target has no url=)"; return 1; fi
    lsha "$W/cur.$1/index.txt"; return 0
  fi
  out=$("${rs[@]}" -t "${dests[$1]}/index.txt" "$W/cur.$1/" 2>&1); rc=$?
  case $rc in
    0) lsha "$W/cur.$1/index.txt" ;;
    23) echo none ;;   # the file is not there yet (a new mirror)
    *) case $out in   # rrsync (an rsync-only account) refuses a missing path with code 12
         *'No such file or directory'*) echo none ;;
         *) echo "error: ${names[$1]} (${dests[$1]}) does not answer: $(printf '%s' "$out" | tail -n 1)"; return 1 ;;
       esac ;;
  esac
}
probe_verbs() {   # i: fv[i]=1 when the server runs cat > PATH, sha256sum PATH, chmod 644 and mv -f (a tiny probe file, removed again)
  local p=${spaths[$1]} n=omk-probe-$$ h=''
  fv[$1]=0
  rcmd "$1" "mkdir -p $p" </dev/null >/dev/null 2>&1 || return 1
  if rcmd "$1" "cat > $p/$n.partial" <"$W/probe" >/dev/null 2>&1; then
    h=$(rcmd "$1" "sha256sum $p/$n.partial" </dev/null 2>/dev/null | awk 'NR == 1 { print $1 }')   # first field only
  fi
  if [ "$h" = "$(lsha "$W/probe")" ] && rcmd "$1" "chmod 644 $p/$n.partial" </dev/null >/dev/null 2>&1 \
     && rcmd "$1" "mv -f $p/$n.partial $p/$n.txt" </dev/null >/dev/null 2>&1; then fv[$1]=1; fi
  rcmd "$1" "rm -f $p/$n.partial $p/$n.txt" </dev/null >/dev/null 2>&1
  return 0
}

# 1. every target answers and holds the same index (or none)
if [ -n "$ADDOS" ]; then say "index: add reMarkable OS $ADDOS to ${IMGV:-the newest stable image}'s tested list on ${#names[@]} target(s): $(for i in "${!names[@]}"; do printf '%s (%s) ' "${names[$i]}" "${meths[$i]}"; done)"
else say "image $name ($sha) to ${#names[@]} target(s): $(for i in "${!names[@]}"; do printf '%s (%s) ' "${names[$i]}" "${meths[$i]}"; done)"; fi
ref='unset'
for i in "${!names[@]}"; do
  s=$(read_index "$i") || die "${s#error: }"
  if [ "$ref" = unset ]; then ref=$s; elif [ "$s" != "$ref" ]; then die "the targets hold different indexes; fix that first (nothing was changed)"; fi
done
[ -z "$ADDOS" ] || [ "$ref" != none ] || die "no target holds an index yet: nothing to add $ADDOS to"
if [ "$ref" = none ]; then say "every target answers; no index yet"; else say "every target answers and holds the same index ($(grep -c '^image ' "$W/cur.0/index.txt") image(s))"; fi
if [ "$EXECUTE" = 1 ]; then
  printf 'omarkable publish probe\n' >"$W/probe"
  for i in "${!names[@]}"; do
    [ "${meths[$i]}" = ssh ] || continue
    probe_verbs "$i" || die "${names[$i]}: mkdir -p ${spaths[$i]} failed; nothing was changed"
    if [ "${fv[$i]}" = 1 ]; then say "${names[$i]}: the server runs cat > PATH, sha256sum, chmod and mv: uploads go to NAME.partial, are read back, made 0644, then renamed"
    else say "${names[$i]}: the server runs no cat > PATH, sha256sum, chmod or mv (yet): uploads go up as tar streams under their final names"; fi
  done
fi

# 2. the image on every target, then verified there (none with --add-tested-os)

for i in $([ -n "$ADDOS" ] || echo "${!names[@]}"); do
  if same_on "$i" "$img" "$name" >/dev/null 2>&1; then say "${names[$i]}: already holds $name"; continue; fi
  st=$(staged "$i" "$name")
  run "${names[$i]}: upload $name ($(how "$i"))" upload "$i" "$img" || die "${names[$i]}: upload failed; no index was changed"
  if [ "$EXECUTE" = 1 ]; then
    say "${names[$i]}: verify $st there"
    same_on "$i" "$img" "$st"; rc=$?
    if [ $rc = 1 ]; then
      [ "$st" = "$name" ] || rcmd "$i" "rm -f ${spaths[$i]}/$st" </dev/null >/dev/null 2>&1
      die "${names[$i]}: the upload does not match; no index was changed"
    fi
    place "$i" "$name" || die "${names[$i]}: chmod 644 $st or mv -f $st $name failed; no index was changed"
  else
    say "would: ${names[$i]}: verify $name there (rsync -c -n or sha256sum on the mirror; ssh without them: over url=, or SKIPPED)"
  fi
done
if [ "$EXECUTE" = 1 ] && [ -z "$ADDOS" ]; then   # once more where the check runs on the server (rsync, sha256sum): every target holds it
  for i in "${!names[@]}"; do
    [ "${meths[$i]}" = rsync ] || [ "${fv[$i]}" = 1 ] || continue
    same_on "$i" "$img" "$name" || die "${names[$i]} does not hold $name with the right bytes; no index was changed"
  done
fi

# 3. the signed index, made from the targets' current one, to every target (rsync: one run each)
[ "$ref" = none ] || cp "$W/cur.0/index.txt" "$W/new/index.txt"
idxargs=(--tested-os "$TESTED")
[ -n "$MIN" ] && idxargs+=(--min-os "$MIN")
[ -n "$SRC" ] && idxargs+=(--sources "$SRC")
if [ -n "$ADDOS" ]; then
  bash "$REPO/tools/image/index.sh" tested "$W/new/index.txt" "$ADDOS" ${IMGV:+--image "$IMGV"} >"$W/tested.out" 2>&1 || die "$(cat "$W/tested.out")"
  say "$(sed 's/; sign it before publishing//' "$W/tested.out")"
else
bash "$REPO/tools/image/index.sh" add "$W/new/index.txt" "$env" "${idxargs[@]}" >/dev/null || die "could not make the new index"
fi
bash "$REPO/tools/image/index.sh" sign "$W/new/index.txt" "$key" >/dev/null || die "could not sign the new index"
for i in "${!names[@]}"; do
  run "${names[$i]}: index.txt and index.txt.sig ($(ihow "$i"))" upload_index "$i" || die "${names[$i]}: index upload failed"
  if [ "$EXECUTE" = 1 ]; then
    for f in index.txt index.txt.sig; do
      same_on "$i" "$W/new/$f" "$f"; [ $? = 1 ] && die "${names[$i]}: $f does not match after the upload; rerun"
    done
  fi
done
if [ "$EXECUTE" = 1 ]; then
  if [ -n "$ADDOS" ]; then say "published the index with $ADDOS tested to ${names[*]}"; else
  say "published $name to ${names[*]}; the index lists $(grep -c '^image ' "$W/new/index.txt") image(s)"; fi
else
  say "dry run: nothing was changed. Rerun with --execute to publish."
fi
