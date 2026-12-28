# shellcheck shell=bash
# reMarkable's update files (.swu) for reMarkable-clean-wipe.sh --image FILE: the check reMarkable's
# own updater makes, done here before the file reaches the tablet: reMarkable's RSA signature over
# sw-description (verified with the public key read from the tablet), the release and hardware it
# names, and the sha256 of every part it lists. omarkable downloads no reMarkable software: the file
# is one the user obtained from reMarkable, and by default the tablet's own updater gets the release
# from reMarkable's update service itself. Sourced after host/common.sh. bash 3.2 compatible; BSD
# and GNU tools. The OMK_SWU_* variables are read by the script that sources this file.
# shellcheck disable=SC2034

# omk_swu_release FILE: the release the file's sw-description names (unchecked until omk_swu_check).
omk_swu_release() {
  head -c 16384 "$1" 2>/dev/null | tr -d '\000' | sed -n 's/^[[:space:]]*version = "\([0-9.]*\)";.*/\1/p' | head -n 1
}
# omk_ver_lt A B: whether release A is older than release B (four numeric fields).
omk_ver_lt() {
  awk -v a="$1" -v b="$2" 'BEGIN { na = split(a, x, "."); nb = split(b, y, "."); for (i = 1; i <= 4; i++) { p = (i <= na) ? x[i] + 0 : 0; q = (i <= nb) ? y[i] + 0 : 0; if (p < q) exit 0; if (p > q) exit 1 } exit 1 }'
}

omk_file_size() { wc -c <"$1" 2>/dev/null | tr -d ' '; }
# omk_sha256_fast: SHA-256 of stdin with openssl (macOS's shasum is a Perl script, about ten times
# slower on a 230 MB image), else the usual tool.
omk_sha256_fast() {
  local out
  if omk_have openssl; then
    out=$(openssl dgst -sha256 2>/dev/null) || return 1
    out=${out##*= }
    omk_is_hex "$out" 64 || return 1
    printf '%s\n' "$out"
  else
    omk_sha256_stdin
  fi
}
omk_file_sha() { omk_sha256_fast <"$1"; }

# --- reading the .swu (a cpio archive, newc format, as swupdate writes it) ---

# omk_swu_hdr FILE OFFSET: the entry header at OFFSET into SWU_NAME, SWU_SIZE, SWU_DATA (where its
# data starts) and SWU_NEXT (the next header). Returns 1 for anything that is not a newc header.
omk_swu_hdr() {
  local f=$1 off=$2 h fs ns
  # tail -c +N seeks in a regular file; head stops after the header (tail's SIGPIPE does not count).
  h=$(tail -c +"$((off + 1))" "$f" 2>/dev/null | head -c 110)
  [ "${#h}" -eq 110 ] || return 1
  case $h in 070701* | 070702*) ;; *) return 1 ;; esac
  fs=${h:54:8} ns=${h:94:8}
  case $fs$ns in *[!0-9a-fA-F]*) return 1 ;; esac
  SWU_SIZE=$((16#$fs))
  ns=$((16#$ns))
  [ "$ns" -ge 2 ] && [ "$ns" -le 256 ] || return 1
  SWU_NAME=$(tail -c +"$((off + 111))" "$f" 2>/dev/null | head -c "$((ns - 1))")
  SWU_DATA=$(((off + 110 + ns + 3) / 4 * 4))
  SWU_NEXT=$(((SWU_DATA + SWU_SIZE + 3) / 4 * 4))
}

# omk_swu_index FILE: every entry into SWU_NAMES[i], SWU_OFFS[i], SWU_SIZES[i], up to the trailer.
omk_swu_index() {
  local f=$1 off=0 n=0 total
  total=$(omk_file_size "$f")
  SWU_NAMES=() SWU_OFFS=() SWU_SIZES=()
  while :; do
    omk_swu_hdr "$f" "$off" || return 1
    [ "$SWU_NAME" = 'TRAILER!!!' ] && break
    [ $((SWU_DATA + SWU_SIZE)) -le "$total" ] || return 1
    SWU_NAMES[n]=$SWU_NAME SWU_OFFS[n]=$SWU_DATA SWU_SIZES[n]=$SWU_SIZE
    n=$((n + 1))
    [ "$n" -le 64 ] || return 1
    off=$SWU_NEXT
  done
  [ "$n" -ge 3 ]
}

# omk_swu_sha FILE INDEX: sha256 of one entry's data. The tail is cut by head after SIZE bytes (a
# SIGPIPE for tail, so only the printed hash counts, never the pipeline's status).
omk_swu_sha() {
  local f=$1 i=$2
  tail -c +"$((SWU_OFFS[i] + 1))" "$f" 2>/dev/null | head -c "${SWU_SIZES[i]}" | omk_sha256_fast
}

# omk_swu_extract FILE INDEX OUT
omk_swu_extract() {
  tail -c +"$((SWU_OFFS[$2] + 1))" "$1" 2>/dev/null | head -c "${SWU_SIZES[$2]}" >"$3"
  [ "$(omk_file_size "$3")" = "${SWU_SIZES[$2]}" ]
}

# omk_swu_check FILE PUBKEY VERSION: the checks reMarkable's updater makes, before the image leaves
# this computer. Prints one ok line per check; on failure sets OMK_SWU_ERROR and returns 1.
omk_swu_check() {
  local f=$1 pub=$2 want=$3 d=$OMK_TMP/swu i name sha got found ver
  OMK_SWU_ERROR=
  mkdir -p "$d" || { OMK_SWU_ERROR="cannot create $d"; return 1; }
  if ! omk_swu_index "$f"; then OMK_SWU_ERROR="it is not a reMarkable update image (no readable cpio archive)"; return 1; fi
  if [ "${SWU_NAMES[0]}" != sw-description ] || [ "${SWU_NAMES[1]}" != sw-description.sig ]; then
    OMK_SWU_ERROR="its first entries are not sw-description and sw-description.sig"
    return 1
  fi
  omk_swu_extract "$f" 0 "$d/sw-description" && omk_swu_extract "$f" 1 "$d/sw-description.sig" ||
    { OMK_SWU_ERROR="cannot read its sw-description"; return 1; }
  if ! openssl dgst -sha256 -verify "$pub" -signature "$d/sw-description.sig" "$d/sw-description" >"$d/verify.out" 2>&1 ||
    ! grep -q '^Verified OK' "$d/verify.out"; then
    OMK_SWU_ERROR="reMarkable's signature does not verify with the tablet's update key (openssl: $(head -n 1 "$d/verify.out"))"
    return 1
  fi
  omk_ok "reMarkable's signature verifies with the tablet's own update key (RSA, SHA-256, as swupdate checks it)"
  ver=$(sed -n 's/^[[:space:]]*version = "\([^"]*\)";.*/\1/p' "$d/sw-description" | head -n 1)
  if [ "$ver" != "$want" ]; then OMK_SWU_ERROR="the signed sw-description says release '$ver', not $want"; return 1; fi
  if ! grep -q '^[[:space:]]*ferrari = {' "$d/sw-description" || ! grep -q 'hardware-compatibility: \[ "1.0" \]' "$d/sw-description"; then
    OMK_SWU_ERROR="the signed sw-description has no entry for the Paper Pro (ferrari, hardware 1.0)"
    return 1
  fi
  omk_ok "signed for release $ver, reMarkable Paper Pro (ferrari, hardware 1.0)"
  awk '
    /filename[[:space:]]*=/ { s = $0; sub(/^[^"]*"/, "", s); sub(/".*$/, "", s); fn = s }
    /sha256[[:space:]]*=/ { s = $0; sub(/^[^"]*"/, "", s); sub(/".*$/, "", s); if (fn != "") print fn, s; fn = "" }
  ' "$d/sw-description" | sort -u >"$d/parts"
  [ -s "$d/parts" ] || { OMK_SWU_ERROR="the signed sw-description lists no parts"; return 1; }
  while read -r name sha; do
    if awk -v n="$name" 'BEGIN { c = 0 } $1 == n { c++ } END { exit c == 1 }' "$d/parts"; then
      OMK_SWU_ERROR="the signed sw-description lists $name with two different sha256 values"
      return 1
    fi
    found=
    i=0
    while [ "$i" -lt "${#SWU_NAMES[@]}" ]; do
      if [ "${SWU_NAMES[i]}" = "$name" ]; then found=$i; break; fi
      i=$((i + 1))
    done
    if [ -z "$found" ]; then OMK_SWU_ERROR="the part $name named in sw-description is missing"; return 1; fi
    got=$(omk_swu_sha "$f" "$found")
    if [ "$got" != "$sha" ]; then OMK_SWU_ERROR="the part $name does not match its signed sha256 (got ${got:-nothing})"; return 1; fi
  done <"$d/parts"
  omk_ok "every part matches the sha256 in the signed sw-description ($(wc -l <"$d/parts" | tr -d ' ') parts: $(cut -d' ' -f1 "$d/parts" | tr '\n' ' ' | sed 's/ $//'))"
}
