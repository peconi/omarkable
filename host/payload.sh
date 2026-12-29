# shellcheck shell=bash
# The omarkable payload (device/, rootfs/, bridge/dist/, bridge/device/, branding/dist/, apps/, and full/ in full mode): push it
# to /home/root/omarkable/payload with tar over ssh, skip it when the tablet already has the same files,
# and run the tablet-side installers. Sourced by install-omarchy.sh.

OMK_DEV_HOME=/home/root/omarkable
OMK_LOCAL_PAYLOAD_ID=

# omk_payload_dirs MODE: set OMK_PAYLOAD_DIRS to the payload folders present in this checkout, plus
# the file VERSION at the payload root when it exists (omk_payload_version writes it).
omk_payload_dirs() {
  local d list="device rootfs bridge/dist bridge/device branding/dist apps"
  [ "$1" = full ] && list="$list full"
  OMK_PAYLOAD_DIRS=
  OMK_PAYLOAD_MISSING=
  for d in $list; do
    if [ -d "$OMK_REPO/$d" ]; then
      OMK_PAYLOAD_DIRS="${OMK_PAYLOAD_DIRS:+$OMK_PAYLOAD_DIRS }$d"
    else
      OMK_PAYLOAD_MISSING="${OMK_PAYLOAD_MISSING:+$OMK_PAYLOAD_MISSING }$d"
    fi
  done
  if [ -f "$OMK_REPO/VERSION" ]; then OMK_PAYLOAD_DIRS="${OMK_PAYLOAD_DIRS:+$OMK_PAYLOAD_DIRS }VERSION"; fi
}

# omk_version_short VERSION: what users see, the build number (v1.0.612-3eae645[-dirty] -> 1.0.612);
# anything else as it is. The whole line stays in the payload's VERSION file and --verbose.
omk_version_short() {
  case $1 in v[0-9]*.[0-9]*.[0-9]*-[0-9a-f]*) local v=${1%%-*}; printf '%s\n' "${v#v}" ;; *) printf '%s\n' "$1" ;; esac
}

# omk_payload_version: OMK_VERSION is the version this copy installs (vTRAIN.N-SHA7). In a git
# checkout tools/version.sh works it out (-dirty with uncommitted changes) and writes it to VERSION
# at the repo root (ignored by git), which goes into the payload: the tablet has no .git, and every
# omarkable program there reads that file. A copy without .git (a release) brings its VERSION file.
# A dry run writes nothing; it only names the version.
omk_payload_version() {
  OMK_VERSION=
  if [ -f "$OMK_REPO/tools/version.sh" ]; then
    if [ "$OMK_DRY_RUN" = 1 ]; then
      OMK_VERSION=$("${BASH:-bash}" "$OMK_REPO/tools/version.sh" 2>/dev/null) || OMK_VERSION=
    else
      OMK_VERSION=$("${BASH:-bash}" "$OMK_REPO/tools/version.sh" --write "$OMK_REPO/VERSION" 2>/dev/null) || OMK_VERSION=
      # No version for a checkout: never ship the VERSION an earlier run left behind.
      if [ -z "$OMK_VERSION" ] && [ -e "$OMK_REPO/.git" ]; then rm -f "$OMK_REPO/VERSION"; fi
    fi
  elif [ -f "$OMK_REPO/VERSION" ]; then
    OMK_VERSION=$(head -n 1 "$OMK_REPO/VERSION")
  fi
}

# omk_check_payload_local MODE: the files this mode needs exist in the checkout.
omk_check_payload_local() {
  local need
  case $1 in
    light) need=device/install-light.sh ;;
    uninstall) need= ;;
    full) need=device/install-light.sh ;;
    *) need= ;;
  esac
  case $1 in
    light | full)
      omk_payload_version
      if [ -n "$OMK_VERSION" ]; then
        omk_dirty=""; case $OMK_VERSION in *-dirty) omk_dirty=" (a build of a modified tree)" ;; esac
        omk_ok "omarkable version to install: $(omk_version_short "$OMK_VERSION")$omk_dirty"
        omk_verbose "the whole version: $OMK_VERSION"
      else
        omk_info "omarkable version: unknown (not a git checkout and no VERSION file); the tablet shows it as unknown"
      fi
      ;;
  esac
  omk_payload_dirs "$1"
  if [ "$1" = full ] && [ ! -f "$OMK_REPO/full/install-full.sh" ]; then
    omk_die "$OMK_E_FULL_NOT_READY" "this copy of omarkable has no full/install-full.sh: full mode is not ready yet in this copy." \
      "Update your copy (git pull), or use light mode: ./install-omarchy-light.sh"
  fi
  if [ -n "$need" ] && [ ! -f "$OMK_REPO/$need" ]; then
    omk_die "$OMK_E_PAYLOAD" "this copy of omarkable has no $need, so there is nothing to install yet." \
      "Update your copy (git pull) or download a release, then rerun."
  fi
  if [ -n "$OMK_PAYLOAD_DIRS" ]; then
    omk_ok "omarkable files to install: $OMK_PAYLOAD_DIRS"
  fi
  if [ -n "$OMK_PAYLOAD_MISSING" ]; then
    omk_warn "not in this copy (skipped): $OMK_PAYLOAD_MISSING"
  fi
}

omk_local_payload_id() {
  # shellcheck disable=SC2086
  sh -c '. "$1/host/remote/manifest.sh" && cd "$1" && shift && omk_payload_id "$@"' omk "$OMK_REPO" $OMK_PAYLOAD_DIRS
}

omk_device_payload_id() {
  {
    cat "$OMK_REPO/host/remote/manifest.sh"
    printf 'cd %s/payload 2>/dev/null && omk_payload_id %s\n' "$OMK_DEV_HOME" "$OMK_PAYLOAD_DIRS"
  } | omk_remote_script 2>/dev/null | awk 'length($1) == 64 { print $1; exit }'
}

omk_tar_flags() {
  # Files land on the tablet owned by root; no macOS metadata or extended attributes in the stream.
  # (No `| grep -q` here: under pipefail an early grep exit can turn a match into a miss.)
  case $(tar --version 2>/dev/null) in
    *bsdtar*) OMK_TAR_FLAGS=(--uid 0 --gid 0 --uname root --gname root --no-xattrs --no-mac-metadata --exclude .DS_Store) ;;
    *) OMK_TAR_FLAGS=(--owner=0 --group=0 --numeric-owner --exclude=.DS_Store) ;;
  esac
}

omk_push_payload_now() {
  local script
  omk_tar_flags
  script=$(printf "OMK_EXPECT=%s\nOMK_DIRS='%s'\n" "$OMK_LOCAL_PAYLOAD_ID" "$OMK_PAYLOAD_DIRS"
    cat "$OMK_REPO/host/remote/manifest.sh" "$OMK_REPO/host/remote/payload-install.sh")
  # shellcheck disable=SC2086
  (cd "$OMK_REPO" && COPYFILE_DISABLE=1 tar "${OMK_TAR_FLAGS[@]}" -cf - $OMK_PAYLOAD_DIRS) |
    omk_ssh_key -T "$script" >"$OMK_TMP/payload.out" 2>"$OMK_TMP/payload.err" &&
    grep -q '^omk-payload-ok' "$OMK_TMP/payload.out"
}

# omk_push_payload: step "copy the omarkable files". Sets OMK_PAYLOAD_CURRENT=1 when the tablet holds
# exactly this checkout's payload afterwards.
omk_push_payload() {
  local dev_id
  OMK_PAYLOAD_CURRENT=0
  OMK_LOCAL_PAYLOAD_ID=$(omk_local_payload_id)
  omk_is_hex "$OMK_LOCAL_PAYLOAD_ID" 64 || omk_die "$OMK_E_PAYLOAD" "could not checksum the omarkable files in $OMK_REPO."
  dev_id=$(omk_device_payload_id)
  if [ "$dev_id" = "$OMK_LOCAL_PAYLOAD_ID" ]; then
    omk_ok "the tablet already has these omarkable files; not copying them again"
    OMK_PAYLOAD_CURRENT=1
    return 0
  fi
  if ! omk_do "copy $OMK_PAYLOAD_DIRS to $OMK_DEV_HOME/payload on the tablet (checked file by file before it replaces the old copy)" \
    omk_push_payload_now; then
    omk_die "$OMK_E_PAYLOAD" "copying the omarkable files to the tablet failed." \
      "The tablet said: $(tail -n 2 "$OMK_TMP/payload.err" 2>/dev/null | tr '\n' ' ')" \
      "The previous files on the tablet were kept. Check the cable and rerun."
  fi
  if [ "$OMK_DRY_RUN" != 1 ]; then
    OMK_PAYLOAD_CURRENT=1
    omk_ok "copied and checked the omarkable files on the tablet"
  fi
}

# omk_run_device_script REL_PATH [EXTRA_ENV]: run payload/REL_PATH on the tablet with OMK_YES and
# OMK_DRY_RUN from our flags. Under --dry-run the tablet script runs in its own dry-run mode, and only
# when the tablet already holds this exact payload (a dry run never copies files). Returns its status.
omk_run_device_script() {
  local rel=$1 extra=${2:-} envs="" tty=-T
  if [ "$OMK_YES" = 1 ]; then envs="OMK_YES=1 "; fi
  if [ "$OMK_DRY_RUN" = 1 ]; then envs="${envs}OMK_DRY_RUN=1 "; fi
  if [ -n "$extra" ]; then envs="${envs}$extra "; fi
  if [ "$OMK_DRY_RUN" = 1 ] && [ "$OMK_PAYLOAD_CURRENT" != 1 ]; then
    omk_info "[dry-run] would run: ${envs}sh $OMK_DEV_HOME/payload/$rel"
    omk_info "[dry-run] (its own dry run is skipped: the tablet does not hold these files yet)"
    return 0
  fi
  if [ -t 0 ] && [ -t 1 ]; then tty=-t; fi
  omk_info "running on the tablet: ${envs}sh $OMK_DEV_HOME/payload/$rel"
  omk_info "------------------------------------------------------------ tablet output"
  omk_ssh_key "$tty" "${envs}sh $OMK_DEV_HOME/payload/$rel"
  local rc=$?
  omk_info "------------------------------------------------------------ end of tablet output"
  return "$rc"
}
