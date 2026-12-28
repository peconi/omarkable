# shellcheck shell=bash
# The Arch Linux ARM aarch64 root tarball: download once into the host cache (resumable), verify it
# against the published MD5, and stream it to the tablet unless the tablet's copy already matches.
# Sourced by install-omarchy.sh. Needs host/common.sh and host/ssh.sh.

OMK_ALARM_NAME=ArchLinuxARM-aarch64-latest.tar.gz
OMK_ALARM_URL=http://os.archlinuxarm.org/os/$OMK_ALARM_NAME
OMK_DEV_TARBALL=/home/root/omarkable/cache/alarm-aarch64.tar.gz
OMK_TARBALL=
OMK_TARBALL_MD5=

omk_cache_setup() {
  OMK_CACHE=${XDG_CACHE_HOME:-$HOME/.cache}/omarkable
  OMK_TARBALL=$OMK_CACHE/$OMK_ALARM_NAME
}

# omk_fetch_published_md5: print the MD5 that archlinuxarm.org publishes next to the tarball.
omk_fetch_published_md5() {
  local out sum name
  out=$(curl -q -fsSL --connect-timeout 20 --max-time 60 --retry 2 "$OMK_ALARM_URL.md5" 2>"$OMK_TMP/md5.err") || return 1
  read -r sum name <<<"$out"
  omk_is_hex "$sum" 32 || return 1
  if [ -n "$name" ] && [ "$name" != "$OMK_ALARM_NAME" ]; then return 1; fi
  printf '%s\n' "$sum"
}

omk_save_md5() {
  printf '%s  %s\n' "$1" "$OMK_ALARM_NAME" >"$OMK_TARBALL.md5"
}

# omk_curl_resume PART: up to three curl runs, each resuming where the previous one stopped.
omk_curl_resume() {
  local part=$1 attempt=0 rc=0 progress=-sS
  if [ -t 2 ]; then progress=--progress-bar; fi
  while [ "$attempt" -lt 3 ]; do
    attempt=$((attempt + 1))
    curl -q -fL "$progress" --connect-timeout 20 --retry 3 --retry-delay 5 -C - -o "$part" "$OMK_ALARM_URL"
    rc=$?
    [ "$rc" -eq 0 ] && return 0
    omk_warn "the download stopped (curl exit code $rc); resuming (attempt $attempt of 3)"
    sleep 2
  done
  return "$rc"
}

omk_download_now() {
  local part=$OMK_TARBALL.part md5=$1 have resumed=0 round
  mkdir -p "$OMK_CACHE" || return 1
  for round in 1 2; do
    if [ -f "$part" ]; then
      resumed=1
      have=$(omk_md5 "$part") || have=
      if [ "$have" = "$md5" ]; then break; fi
      omk_info "resuming the earlier partial download ($(omk_human_kb $(($(wc -c <"$part") / 1024))) so far)"
    fi
    omk_curl_resume "$part"
    have=$(omk_md5 "$part" 2>/dev/null) || have=
    [ "$have" = "$md5" ] && break
    if [ "$round" = 1 ] && [ "$resumed" = 1 ]; then
      # The partial file may belong to an older upload of "latest": start over once.
      omk_warn "the resumed download does not match the published MD5; downloading it again from the start"
      rm -f "$part"
      resumed=0
      continue
    fi
    rm -f "$part"
    return 1
  done
  mv -f "$part" "$OMK_TARBALL" || return 1
  omk_save_md5 "$md5"
}

# omk_download_tarball: step "download". Sets OMK_TARBALL and OMK_TARBALL_MD5.
omk_download_tarball() {
  local md5 have saved_sum
  omk_cache_setup
  if md5=$(omk_fetch_published_md5); then
    omk_ok "published MD5 of $OMK_ALARM_NAME: $md5"
  elif [ -f "$OMK_TARBALL" ] && [ -f "$OMK_TARBALL.md5" ] && read -r saved_sum _ <"$OMK_TARBALL.md5" &&
    omk_is_hex "$saved_sum" 32; then
    md5=$saved_sum
    omk_warn "could not reach os.archlinuxarm.org; using the copy downloaded earlier (MD5 $md5)"
  elif [ "$OMK_DRY_RUN" = 1 ]; then
    omk_warn "could not fetch $OMK_ALARM_URL.md5; a real run would stop here (check this computer's internet)"
    return 0
  else
    omk_die "$OMK_E_DOWNLOAD" "could not download the checksum file $OMK_ALARM_URL.md5" \
      "Check this computer's internet connection and rerun." \
      "curl said: $(tail -n 1 "$OMK_TMP/md5.err" 2>/dev/null)"
  fi
  OMK_TARBALL_MD5=$md5
  if [ -f "$OMK_TARBALL" ]; then
    omk_info "checking the copy in $(omk_tilde "$OMK_CACHE") ..."
    have=$(omk_md5 "$OMK_TARBALL") || have=
    if [ "$have" = "$md5" ]; then
      omk_ok "already downloaded and verified ($(omk_tilde "$OMK_TARBALL"))"
      if ! grep -q "^$md5 " "$OMK_TARBALL.md5" 2>/dev/null; then
        omk_do "save the checksum next to the download" omk_save_md5 "$md5"
      fi
      return 0
    fi
    omk_info "the cached copy is outdated or damaged; a fresh download is needed"
    omk_do "remove the outdated copy $(omk_tilde "$OMK_TARBALL")" rm -f "$OMK_TARBALL" ||
      omk_die "$OMK_E_DOWNLOAD" "could not remove $(omk_tilde "$OMK_TARBALL")"
  fi
  omk_info "Downloading $OMK_ALARM_URL (about 800 MB, once; it is kept in $(omk_tilde "$OMK_CACHE"))."
  omk_info "The MD5 check guards against a damaged download; the server offers no HTTPS for this file."
  if ! omk_do "download the tarball (resumable) into $(omk_tilde "$OMK_CACHE") and check it against the published MD5" \
    omk_download_now "$md5"; then
    omk_die "$OMK_E_DOWNLOAD" "the download failed or does not match the published MD5." \
      "Check this computer's internet connection and rerun; a partial download resumes where it stopped."
  fi
  [ "$OMK_DRY_RUN" = 1 ] || omk_ok "downloaded and verified $(omk_tilde "$OMK_TARBALL")"
}

omk_device_tarball_md5() {
  omk_remote_ro "md5sum $OMK_DEV_TARBALL 2>/dev/null || true" 2>/dev/null | awk 'length($1) == 32 { print $1; exit }'
}

omk_push_tarball_now() {
  local script
  script=$(printf 'OMK_EXPECT_MD5=%s\n' "$OMK_TARBALL_MD5"; cat "$OMK_REPO/host/remote/tarball-install.sh")
  omk_ssh_key -T "$script" <"$OMK_TARBALL" >"$OMK_TMP/tarball.out" 2>"$OMK_TMP/tarball.err" &&
    grep -q '^omk-tarball-ok' "$OMK_TMP/tarball.out"
}

# omk_device_tarball: step "copy the tarball". Skips the copy when the tablet's MD5 already matches.
omk_device_tarball() {
  local have
  if [ -z "$OMK_TARBALL_MD5" ]; then
    omk_info "[dry-run] skipped: the published MD5 is unknown in this dry run"
    return 0
  fi
  have=$(omk_device_tarball_md5)
  if [ "$have" = "$OMK_TARBALL_MD5" ]; then
    omk_ok "the tablet already has this root tarball (MD5 matches); not copying it again"
    return 0
  fi
  if [ "$OMK_DRY_RUN" != 1 ] && [ ! -f "$OMK_TARBALL" ]; then
    omk_die "$OMK_E_DOWNLOAD" "the tarball $(omk_tilde "$OMK_TARBALL") is missing."
  fi
  omk_info "Copying the root tarball to $OMK_DEV_TARBALL (about a minute over USB) ..."
  if ! omk_do "copy the root tarball to $OMK_DEV_TARBALL and check its MD5 on the tablet" omk_push_tarball_now; then
    omk_die "$OMK_E_PAYLOAD" "copying the root tarball to the tablet failed." \
      "The tablet said: $(tail -n 2 "$OMK_TMP/tarball.err" 2>/dev/null | tr '\n' ' ')" \
      "Nothing was replaced on the tablet. Check the cable and free space, then rerun."
  fi
  [ "$OMK_DRY_RUN" = 1 ] || omk_ok "copied and verified on the tablet (MD5 $OMK_TARBALL_MD5)"
}
