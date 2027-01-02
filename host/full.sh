# shellcheck shell=bash
# Full mode from this computer: build omarkable's system on the tablet, write it to the spare A/B
# system slot, start it, and wait for it over USB, by driving full/install-full.sh on the tablet
# (its plan ids and typed phrases are the safety interface, docs/full-mode.md). Also the shared
# pieces the uninstaller needs. Sourced by install-omarchy.sh and uninstall-omarchy.sh after
# host/common.sh, host/ssh.sh, host/device.sh, host/download.sh and host/payload.sh.

OMK_FULL_SCRIPT=$OMK_DEV_HOME/payload/full/install-full.sh
# How long to wait for a restart (full mode starting, or the reMarkable OS coming back).
# --wait overrides it.
OMK_BOOT_WAIT_SECS=${OMK_BOOT_WAIT_SECS:-420}
# The kernel full mode starts: omarkable (the pinned release in full/kernel-pin.env, the default) or
# stock (reMarkable's own, byte for byte). --kernel sets it.
OMK_KERNEL=omarkable
OMK_KERNEL_LOCAL_DIR=
OMK_KERNEL_TAG=

# omk_q ARG: ARG single-quoted for the tablet's shell.
omk_q() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }

# omk_full_run ARGS...: run install-full.sh ARGS on the tablet, show its output and keep it in
# $OMK_TMP/full.out. Returns the script's exit status (255 when ssh lost the connection).
omk_full_run() {
  local remote="sh $OMK_FULL_SCRIPT" a rc
  for a in "$@"; do remote="$remote $(omk_q "$a")"; done
  omk_info "running on the tablet: sh $OMK_FULL_SCRIPT $*"
  omk_info "------------------------------------------------------------ tablet output"
  omk_ssh_key -T "$remote" </dev/null 2>&1 | tee "$OMK_TMP/full.out"
  rc=${PIPESTATUS[0]}
  omk_info "------------------------------------------------------------ end of tablet output"
  return "$rc"
}

# omk_full_value KEY: the last KEY=value line of the last install-full.sh output.
omk_full_value() { sed -n "s/^$1=//p" "$OMK_TMP/full.out" | tail -n 1; }

# omk_full_slot: the target slot letter from the last plan (target_slot=b (/dev/mmcblk0p3)).
omk_full_slot() { sed -n 's/^target_slot=\([ab]\) .*/\1/p' "$OMK_TMP/full.out" | tail -n 1; }

# omk_keep_awake on|off: a kernel wake lock on the reMarkable side while long steps run (the stock
# software deep-sleeps an idle tablet after about 20 minutes, which drops USB). It expires by
# itself after 3 hours.
omk_keep_awake_now() {
  if [ "$1" = on ]; then
    omk_remote_ro '[ -w /sys/power/wake_lock ] && echo "omarkable-install 10800000000000" > /sys/power/wake_lock; true' >/dev/null 2>&1
  else
    omk_remote_ro '[ -w /sys/power/wake_unlock ] && echo omarkable-install > /sys/power/wake_unlock; true' >/dev/null 2>&1
  fi
}
omk_keep_awake() {
  [ "$OMK_DRY_RUN" = 1 ] && return 0
  [ "$OMK_TABLET_OS" = stock ] || return 0
  omk_keep_awake_now "$1" || true
}

# omk_full_check: read full mode's boot state (host/remote/full-check.sh) into OMK_FULL_*.
omk_full_check() {
  OMK_FULL_OS_ID='' OMK_FULL_ROOT_PART='' OMK_FULL_ERRCNT='' OMK_FULL_BOOT_OK=0 OMK_FULL_PANEL=0 OMK_FULL_KREL=''
  omk_ssh_target full
  omk_remote_script <"$OMK_REPO/host/remote/full-check.sh" >"$OMK_TMP/fullcheck.out" 2>"$OMK_TMP/fullcheck.err" || return 1
  grep -q '^omk-full-check-end' "$OMK_TMP/fullcheck.out" || return 1
  local line
  while IFS= read -r line; do
    case $line in
      os_id=*) OMK_FULL_OS_ID=${line#*=} ;;
      root_part=*) OMK_FULL_ROOT_PART=${line#*=} ;;
      errcnt=*) OMK_FULL_ERRCNT=${line#*=} ;;
      boot_ok=*) OMK_FULL_BOOT_OK=${line#*=} ;;
      panel_ready=*) OMK_FULL_PANEL=${line#*=} ;;
      kernel_release=*) OMK_FULL_KREL=${line#*=} ;;
    esac
  done <"$OMK_TMP/fullcheck.out"
  return 0
}

# ---- omarkable's own kernel (the default; --kernel stock leaves it out)
# The pinned release (full/kernel-pin.env) of github.com/peconi/omarkable-kernel: downloaded once
# over plain https from the release into ~/.cache/omarkable/kernel/<tag> (gh release download only
# as a fallback, for a copy of the repository that is not public), or taken from OMK_KERNEL_DIR,
# and checked against every size and sha256 in the pin before it goes anywhere. The files are
# never part of this repository; on the tablet they go to full/kernel/<tag>.
omk_kernel_pin() { sed -n "s/^$1=//p" "$OMK_REPO/full/kernel-pin.env" 2>/dev/null | head -n 1; }

# omk_kernel_file_ok FILE SHA256 BYTES
omk_kernel_file_ok() {
  [ -f "$1" ] || return 1
  [ "$(wc -c <"$1" | tr -d ' ')" = "$3" ] || return 1
  [ "$(omk_sha256_stdin <"$1")" = "$2" ]
}

omk_kernel_files_ok() {
  omk_kernel_file_ok "$OMK_KERNEL_LOCAL_DIR/$(omk_kernel_pin OMK_KERNEL_FITIMAGE)" "$(omk_kernel_pin OMK_KERNEL_FITIMAGE_SHA256)" "$(omk_kernel_pin OMK_KERNEL_FITIMAGE_BYTES)" &&
    omk_kernel_file_ok "$OMK_KERNEL_LOCAL_DIR/$(omk_kernel_pin OMK_KERNEL_MODULES)" "$(omk_kernel_pin OMK_KERNEL_MODULES_SHA256)" "$(omk_kernel_pin OMK_KERNEL_MODULES_BYTES)"
}

# omk_kernel_url: where the release's files are, for plain https.
omk_kernel_url() { printf 'https://github.com/%s/releases/download/%s/' "$(omk_kernel_pin OMK_KERNEL_REPO)" "$OMK_KERNEL_TAG"; }

# omk_kernel_download_now: curl first (each file to NAME.part, renamed when complete); when that
# fails and gh is installed, gh release download (a fallback that also works for a private fork).
omk_kernel_download_now() {
  local repo fit mod n ok=1
  repo=$(omk_kernel_pin OMK_KERNEL_REPO) fit=$(omk_kernel_pin OMK_KERNEL_FITIMAGE) mod=$(omk_kernel_pin OMK_KERNEL_MODULES)
  mkdir -p "$OMK_KERNEL_LOCAL_DIR" || return 1
  : >"$OMK_TMP/kernel-dl.out"
  for n in "$fit" "$mod"; do
    if curl -q -fsSL --connect-timeout 20 --retry 3 --retry-delay 5 -o "$OMK_KERNEL_LOCAL_DIR/$n.part" "$(omk_kernel_url)$n" 2>>"$OMK_TMP/kernel-dl.out"; then
      mv -f "$OMK_KERNEL_LOCAL_DIR/$n.part" "$OMK_KERNEL_LOCAL_DIR/$n" || ok=0
    else
      rm -f "$OMK_KERNEL_LOCAL_DIR/$n.part"
      ok=0
      break
    fi
  done
  [ "$ok" = 1 ] && return 0
  if omk_have gh; then
    omk_info "the https download failed ($(tail -n 1 "$OMK_TMP/kernel-dl.out" 2>/dev/null)); trying gh release download"
    gh release download "$OMK_KERNEL_TAG" -R "$repo" -p "$fit" -p "$mod" -D "$OMK_KERNEL_LOCAL_DIR" --clobber >>"$OMK_TMP/kernel-dl.out" 2>&1 && return 0
  fi
  # no empty folders left in the cache (find: the installer needs no rmdir on the host)
  find "$(dirname "$OMK_KERNEL_LOCAL_DIR")" -depth -type d -empty -delete 2>/dev/null
  return 1
}

# omk_kernel_host: step 1 of a full install; for omarkable's kernel sets OMK_KERNEL_TAG and
# OMK_KERNEL_LOCAL_DIR.
omk_kernel_host() {
  if [ "$OMK_KERNEL" != omarkable ]; then
    omk_ok "kernel: reMarkable's own (--kernel stock)"
    return 0
  fi
  if [ ! -f "$OMK_REPO/full/kernel-pin.env" ]; then
    if [ "${OMK_KERNEL_GIVEN:-0}" != 1 ]; then
      omk_warn "this copy of omarkable has no full/kernel-pin.env, so full mode gets reMarkable's own kernel (update your copy with git pull for omarkable's)."
      OMK_KERNEL=stock
      return 0
    fi
    omk_die "$OMK_E_FULL_NOT_READY" "this copy of omarkable has no full/kernel-pin.env, so it cannot install omarkable's kernel." \
      "Update your copy (git pull), or install with reMarkable's kernel (--kernel stock)."
  fi
  local repo n
  OMK_KERNEL_TAG=$(omk_kernel_pin OMK_KERNEL_TAG) repo=$(omk_kernel_pin OMK_KERNEL_REPO)
  for n in "$OMK_KERNEL_TAG" "$(omk_kernel_pin OMK_KERNEL_FITIMAGE)" "$(omk_kernel_pin OMK_KERNEL_MODULES)"; do
    case $n in '' | */* | .*) omk_die "$OMK_E_FULL_NOT_READY" "full/kernel-pin.env is malformed (a name is empty or has a slash)." ;; esac
  done
  omk_cache_setup
  OMK_KERNEL_LOCAL_DIR=${OMK_KERNEL_DIR:-$OMK_CACHE/kernel/$OMK_KERNEL_TAG}
  if omk_kernel_files_ok; then
    omk_ok "kernel: omarkable's $OMK_KERNEL_TAG ($(omk_kernel_pin OMK_KERNEL_RELEASE)), checked against full/kernel-pin.env in $(omk_tilde "$OMK_KERNEL_LOCAL_DIR")"
    return 0
  fi
  if [ -n "${OMK_KERNEL_DIR:-}" ]; then
    omk_die "$OMK_E_DOWNLOAD" "the kernel files in $OMK_KERNEL_DIR are missing or do not match full/kernel-pin.env." \
      "Expected $(omk_kernel_pin OMK_KERNEL_FITIMAGE) and $(omk_kernel_pin OMK_KERNEL_MODULES) of the release $OMK_KERNEL_TAG of github.com/$repo."
  fi
  omk_info "Downloading omarkable's kernel $OMK_KERNEL_TAG from github.com/$repo (about 18 MB, once; kept in $(omk_tilde "$OMK_KERNEL_LOCAL_DIR"))."
  if ! omk_do "download $(omk_kernel_pin OMK_KERNEL_FITIMAGE) and $(omk_kernel_pin OMK_KERNEL_MODULES) from $(omk_kernel_url), then check both against full/kernel-pin.env" \
    omk_kernel_download_now; then
    omk_die "$OMK_E_DOWNLOAD" "could not download omarkable's kernel from $(omk_kernel_url)" "$(tail -n 2 "$OMK_TMP/kernel-dl.out" 2>/dev/null | tr '\n' ' ')" \
      "Check this computer's internet connection and rerun, or install with reMarkable's kernel (--kernel stock), or put the files in a folder and rerun with OMK_KERNEL_DIR=that-folder."
  fi
  [ "$OMK_DRY_RUN" = 1 ] && return 0
  if ! omk_kernel_files_ok; then
    omk_die "$OMK_E_DOWNLOAD" "the downloaded kernel files do not match full/kernel-pin.env (size or sha256); nothing was copied to the tablet." \
      "Remove $(omk_tilde "$OMK_KERNEL_LOCAL_DIR") and rerun; if it happens again, the release and the pin disagree: report it."
  fi
  omk_ok "downloaded and checked omarkable's kernel $OMK_KERNEL_TAG"
}

# omk_kernel_push_now NAME SHA256: one kernel file to the tablet, renamed into place only when its
# sha256 there matches.
omk_kernel_push_now() {
  local d=$OMK_DEV_HOME/full/kernel/$OMK_KERNEL_TAG
  omk_ssh_key -T "mkdir -p '$d' && cat > '$d/$1.part' && [ \"\$(sha256sum '$d/$1.part' | cut -d' ' -f1)\" = '$2' ] && mv -f '$d/$1.part' '$d/$1' && echo omk-kernel-file-ok" \
    <"$OMK_KERNEL_LOCAL_DIR/$1" >"$OMK_TMP/kpush.out" 2>"$OMK_TMP/kpush.err" && grep -q '^omk-kernel-file-ok' "$OMK_TMP/kpush.out"
}

# omk_kernel_push: the kernel files to $OMK_DEV_HOME/full/kernel/<tag>, where install-full.sh reads them.
omk_kernel_push() {
  [ "$OMK_KERNEL" = omarkable ] || return 0
  local d=$OMK_DEV_HOME/full/kernel/$OMK_KERNEL_TAG name sha have pair
  for pair in "OMK_KERNEL_FITIMAGE OMK_KERNEL_FITIMAGE_SHA256" "OMK_KERNEL_MODULES OMK_KERNEL_MODULES_SHA256"; do
    name=$(omk_kernel_pin "${pair% *}") sha=$(omk_kernel_pin "${pair#* }")
    have=$(omk_remote_ro "sha256sum '$d/$name' 2>/dev/null || true" 2>/dev/null | awk 'length($1) == 64 { print $1; exit }')
    if [ "$have" = "$sha" ]; then
      omk_ok "the tablet already has $name of $OMK_KERNEL_TAG (sha256 matches)"
      continue
    fi
    if [ "$OMK_DRY_RUN" != 1 ] && [ ! -f "$OMK_KERNEL_LOCAL_DIR/$name" ]; then
      omk_die "$OMK_E_DOWNLOAD" "the kernel file $(omk_tilde "$OMK_KERNEL_LOCAL_DIR/$name") is missing."
    fi
    if ! omk_do "copy $name to $d on the tablet (renamed into place after its sha256 matched there)" omk_kernel_push_now "$name" "$sha"; then
      omk_die "$OMK_E_PAYLOAD" "copying $name to the tablet failed." \
        "The tablet said: $(tail -n 2 "$OMK_TMP/kpush.err" 2>/dev/null | tr '\n' ' ')" "Nothing was installed. Check the cable and free space, then rerun."
    fi
    [ "$OMK_DRY_RUN" = 1 ] || omk_ok "copied $name to the tablet and checked it"
  done
}

# omk_kernel_report: after the boot acknowledgement, which kernel full mode runs.
omk_kernel_report() {
  local want
  if [ "$OMK_KERNEL" = omarkable ]; then want=$(omk_kernel_pin OMK_KERNEL_RELEASE); else want=; fi
  if [ -n "$want" ] && [ "$OMK_FULL_KREL" = "$want" ]; then
    omk_ok "full mode runs omarkable's kernel $OMK_FULL_KREL ($OMK_KERNEL_TAG)"
  elif [ -n "$want" ]; then
    omk_warn "full mode runs the kernel ${OMK_FULL_KREL:-?}, not omarkable's $want; check: omarkable-kernel status (on the tablet)"
  else
    omk_ok "full mode runs reMarkable's kernel ${OMK_FULL_KREL:-?}"
  fi
}

omk_full_logs_hint() {
  omk_info "Logs of the last full-mode start, once full mode answers:"
  omk_info "  ssh -i $(omk_tilde "$OMK_KEY") -o HostKeyAlias=$OMK_FULL_ALIAS -o UserKnownHostsFile=~/.ssh/omarkable_known_hosts root@$OMK_HOST \\"
  omk_info "    journalctl -b -u omarkable-boot-ok -u omarkable-session"
  omk_info "What to do in every failure state: docs/recovery.md"
}

# omk_full_wait_boot: after the switch, wait for full mode with its pinned key, then for its boot
# acknowledgement (omarkable-boot-ok clears the slot's error counter once SSH, the USB network and
# the panel work; without it the tablet goes back to the reMarkable OS by itself).
omk_full_wait_boot() {
  local secs=$OMK_BOOT_WAIT_SECS start now
  omk_info "waiting up to $secs seconds for full mode to answer over USB with its own SSH identity ($OMK_FULL_ALIAS)"
  if ! omk_wait_for_system full "$secs"; then
    if omk_alive stock; then
      omk_ssh_target stock
      omk_die "$OMK_E_FULL_BOOT" "full mode did not start: the tablet runs the reMarkable OS again." \
        "Either the restart did not happen (the switch's 90-second watchdog then put the reMarkable slot back)," \
        "or full mode failed to start and the bootloader's automatic fallback returned to the reMarkable OS." \
        "Nothing is lost: omarkable stays installed on its slot. Read the state with:" \
        "  ssh root@$OMK_HOST sh $OMK_FULL_SCRIPT status" \
        "and see docs/recovery.md (\"Full mode does not start\")."
    fi
    omk_die "$OMK_E_FULL_BOOT" "the tablet does not answer at $OMK_HOST after the restart." \
      "If the screen stays dark: the bootloader returns to the reMarkable OS by itself after a failed start;" \
      "a start that hangs is restarted by the watchdog or after 10 minutes. Wait, then connect again." \
      "If it never comes back: hold the power button for 10 seconds. Every case: docs/recovery.md."
  fi
  omk_ok "full mode answers at $OMK_HOST"
  start=$(date +%s)
  while :; do
    if omk_full_check && [ "$OMK_FULL_OS_ID" = omarkable ] && [ "$OMK_FULL_BOOT_OK" = 1 ] && [ "$OMK_FULL_ERRCNT" = 0 ]; then
      omk_ok "boot acknowledged: root_$OMK_FULL_ROOT_PART runs omarkable, its error counter is 0 (the slot stays selected)"
      return 0
    fi
    now=$(date +%s)
    if [ $((now - start)) -ge "$secs" ]; then
      omk_full_logs_hint
      omk_die "$OMK_E_FULL_BOOT" "full mode started but did not acknowledge the start within $secs seconds (panel ready: $OMK_FULL_PANEL, error counter: ${OMK_FULL_ERRCNT:-?})." \
        "Without the acknowledgement it restarts after 10 minutes and the tablet returns to the reMarkable OS."
    fi
    sleep 5
  done
}

# ---------------------------------------------------------------- full mode's bootloader (alignux)
# Each slot starts through its own eMMC boot partition; after a reMarkable update full mode's holds the
# previous release's bootloader, whose key store refuses the reMarkable passcode (docs/bootloader-align.md).
# Before FULL the installer reads `install-full.sh bootloader status` and, when the two differ and the
# tablet offers the copy (a pinned imx-boot whose guards pass), asks once, default yes. Right before the
# switch it runs the reviewed `bootloader align` (plan, then execute with its plan id and phrase, read
# back). The answer to this question is the consent; the typed ALIGN stays for the manual command.
# --bootloader-align yes|no|ask (OMK_BOOTLOADER_ALIGN); a run with --yes copies only with yes.
# When the tablet's switch would refuse full mode's area as it is (bootloader_target_known=no: an imx-boot
# omarkable does not list, a reMarkable release before 3.26 or a torn one) and the copy is declined, the
# installer stops before FULL, so nothing is written for a switch that cannot happen (review bootcheck5 M1).
# The same when the tablet does not offer the copy (bootloader_align_offer_code unpinned or source-check)
# and the area is unknown; the chord's outdated installer (chord-outdated) goes on (review bootcheck6).
OMK_BOOTLOADER_ALIGN=${OMK_BOOTLOADER_ALIGN:-ask}
OMK_BA_DO=
OMK_BA_CLEAR_NO=
OMK_BA_NOOFFER=
omk_ba_value() { sed -n "s/^$1=//p" "$OMK_TMP/bootloader.out" | tail -n 1; }
omk_full_bootloader_choice() {
  OMK_BA_STOP=
  omk_full_bootloader_decide
  [ "$OMK_BA_STOP" = 1 ] || return 0
  [ "$OMK_BA_DO" = yes ] && return 0
  if [ "$OMK_BA_NOOFFER" = 1 ]; then
    local hint
    case $(omk_ba_value bootloader_align_offer_code) in
      unpinned) hint="Update omarkable (a newer one may list this reMarkable release's bootloader), or copy it by hand on the reMarkable side: \`sh $OMK_FULL_SCRIPT bootloader align\` (docs/bootloader-align.md). Then run this installer again." ;;
      *) hint="On the reMarkable side, \`sh $OMK_FULL_SCRIPT bootloader status\` names the reason. Fix it, then run this installer again." ;;
    esac
    omk_die "$OMK_E_DECLINED" "stopped. Nothing was written to a slot or a boot partition. The tablet won't start full mode with its current bootloader (u-boot $(omk_ba_value bootloader_target | sed -n 's/.* u-boot=\([^ ]*\).*/\1/p')), and omarkable does not copy your reMarkable OS's here: $(omk_ba_value bootloader_align_offer_reason)." "$hint"
  fi
  # review bootcheck6 L1, L2: the payload and the image may be on the tablet by now (not a slot or a boot
  # partition), and the reason is the unfinished write when there is one, not an unknown bootloader
  local why
  case $(omk_ba_value bootloader_write_unfinished) in
    '') why="The tablet won't start full mode with its current bootloader (u-boot $(omk_ba_value bootloader_target | sed -n 's/.* u-boot=\([^ ]*\).*/\1/p')). omarkable doesn't recognize it. It doesn't match your reMarkable OS's bootloader, one omarkable saved, or a reMarkable release omarkable lists." ;;
    updater) why="A reMarkable update changed full mode's boot partition during an earlier run and may not have finished, so the tablet won't start full mode through it." ;;
    restore) why="An earlier \`bootloader restore\` did not finish writing to full mode's boot partition, so the tablet won't start full mode through it." ;;
    align) why="An earlier bootloader copy did not finish writing to full mode's boot partition, so the tablet won't start full mode through it." ;;
    *) why="An earlier write to full mode's boot partition did not finish, so the tablet won't start full mode through it." ;;
  esac
  omk_die "$OMK_E_DECLINED" "stopped. Nothing was written to a slot or a boot partition. $why" \
    "Run this installer again and answer yes to the bootloader question. If you use \`--yes\` or answered no earlier, add \`--bootloader-align=yes\`. Or run \`sh $OMK_FULL_SCRIPT bootloader align\` on the reMarkable side (it also turns on automatic copying), then run this installer again."
}
omk_full_bootloader_decide() {
  local aligned setting offer why src tgt known unfinished bcmd
  OMK_BA_DO=
  OMK_BA_CLEAR_NO=
  OMK_BA_NOOFFER=
  if ! omk_ssh_key -T "sh $OMK_FULL_SCRIPT bootloader status" </dev/null >"$OMK_TMP/bootloader.out" 2>&1; then
    why=$(sed -n 's/^BLOCKED: //p' "$OMK_TMP/bootloader.out" | head -n 1)
    omk_info "Full mode's bootloader: not checked (${why:-the tablet could not report it}); full mode starts through its own."
    return 0
  fi
  aligned=$(omk_ba_value bootloader_aligned)
  setting=$(omk_ba_value bootloader_setting)
  offer=$(omk_ba_value bootloader_align_offer)
  why=$(omk_ba_value bootloader_align_offer_reason)
  src=$(omk_ba_value bootloader_source | sed -n 's/.* u-boot=\([^ ]*\).*/\1/p')
  tgt=$(omk_ba_value bootloader_target | sed -n 's/.* u-boot=\([^ ]*\).*/\1/p')
  known=$(omk_ba_value bootloader_target_known)
  unfinished=$(omk_ba_value bootloader_write_unfinished)
  case $aligned:$unfinished in
    yes:)
      omk_ok "full mode's bootloader is the reMarkable OS's already (u-boot ${src:-unknown})"
      omk_full_bootloader_keep_decide "$setting"
      return 0 ;;
    yes:align)
      # review bootcheck5 L1: the copy's last byte landed, its marker did not go (power lost); the earlier
      # yes stands, and bootloader align reads the area back before it clears the marker
      OMK_BA_DO=clear
      # review bootcheck6 M1: this run's explicit no stands after the clear (a no recorded on the tablet
      # after the copy started is kept by the tablet itself)
      [ "$OMK_BOOTLOADER_ALIGN" = no ] && OMK_BA_CLEAR_NO=1
      omk_info "An earlier bootloader copy was marked unfinished, possibly because the tablet lost power. The copy is complete and matches your reMarkable OS's bootloader (u-boot ${src:-unknown}). omarkable will check it again and clear the mark before restarting."
      return 0 ;;
    yes:*)
      bcmd="align\` (it also turns on automatic copying; \`bootloader setting no\` turns that off again)"
      case $unfinished in
        restore) why="An earlier \`bootloader restore\` did not finish writing to full mode's boot partition."; bcmd="restore\`" ;;
        updater) why="A reMarkable update changed full mode's boot partition during an earlier run and may not have finished." ;;
        *) why="An earlier write to full mode's boot partition did not finish." ;;
      esac
      omk_die "$OMK_E_DECLINED" "stopped. Nothing was written to a slot or a boot partition. $why The tablet won't start full mode with that bootloader." \
        "On the reMarkable side, run \`sh $OMK_FULL_SCRIPT bootloader $bcmd, then run this installer again." ;;
    no:*) ;;
    *) omk_info "Full mode's bootloader: not checked (the tablet could not report it); full mode starts through its own."; return 0 ;;
  esac
  omk_say ""
  omk_say "Full mode's bootloader (u-boot ${tgt:-unknown}) is not your reMarkable OS's (u-boot ${src:-unknown})."
  if [ "$offer" != yes ]; then
    omk_warn "it is not copied: ${why:-the tablet did not offer the copy}"
    # review bootcheck6 owner choice 1: not offered, and the switch would refuse full mode's area as it is:
    # stop before FULL (the install would overwrite the spare slot for a switch that cannot happen). The
    # tablet's reason code decides, not its text: only the chord's outdated installer goes on (this install
    # puts the new one where the chord runs it).
    if [ "$known" = no ] && [ "$(omk_ba_value bootloader_align_offer_code)" != chord-outdated ]; then
      OMK_BA_STOP=1; OMK_BA_NOOFFER=1; return 0
    fi
    omk_info "With a reMarkable passcode, full mode can't open your files then (it starts with a temporary home; no try is spent)."
    omk_info "To copy it later: on the reMarkable side, sh $OMK_FULL_SCRIPT bootloader align (docs/bootloader-align.md)."
    return 0
  fi
  # offered, and the switch would refuse the area as it is: every answer but yes stops before FULL
  [ "$known" = no ] && OMK_BA_STOP=1
  case $OMK_BOOTLOADER_ALIGN in
    yes) OMK_BA_DO=yes; omk_ok "it will be copied before the restart (--bootloader-align=yes)"; return 0 ;;
    no) OMK_BA_DO=no; omk_info "not copied (--bootloader-align=no); later switches keep full mode's own."; return 0 ;;
  esac
  if [ "$setting" = yes ]; then OMK_BA_DO=yes; omk_ok "it will be copied before the restart (you chose this before)"; return 0; fi
  if [ "$setting" = no ]; then
    omk_info "not copied: you chose no before (or ran bootloader restore); --bootloader-align=yes copies it."
    return 0
  fi
  if [ "$OMK_YES" = 1 ]; then
    omk_info "not copied: --yes does not answer this question; --bootloader-align=yes copies it"
    return 0
  fi
  omk_say "  Full mode will start through the same bootloader as your reMarkable OS, so your reMarkable passcode works."
  omk_say "  omarkable saves the current one first, checks every byte, and \`bootloader restore\` puts it back."
  omk_say "  Yes also turns on automatic copying. Each switch to full mode copies the reMarkable OS's bootloader if the two differ, as they do after a reMarkable update. To stop automatic copying later, run \`bootloader setting ask\` over SSH on the reMarkable side. This leaves the bootloader you just copied in place."
  while :; do
    if ! omk_ask "Use the same bootloader as your reMarkable OS for full mode? [Y/n]:"; then
      omk_info "not copied: no answer; --bootloader-align=yes copies it"
      return 0
    fi
    case $(omk_lower "$OMK_ANSWER") in
      '' | y | yes) OMK_BA_DO=yes; return 0 ;;
      n | no) OMK_BA_DO=no; omk_info "not copied; --bootloader-align=yes copies it at a later install."; return 0 ;;
      *) omk_info "type y or n" ;;
    esac
  done
}

# omk_full_bootloader_keep_decide SETTING: the two areas are equal already (after the wipe, which leaves the
# aligned one in place, or an earlier copy), so nothing is copied now; but with no choice recorded (the wipe
# removed it with full/), the next reMarkable update would leave full mode on the older bootloader, and the
# first install after it asked nothing (freshuser2 F1). Ask once, default yes, and record the answer right
# before the switch (omk_full_bootloader_apply). --yes does not answer it: only --bootloader-align=yes or =no.
omk_full_bootloader_keep_decide() {
  case $1 in yes | no) return 0 ;; esac
  case $OMK_BOOTLOADER_ALIGN in
    yes) OMK_BA_DO=setting-yes; omk_ok "automatic copying will be on (--bootloader-align=yes): each switch to full mode copies the reMarkable OS's bootloader if the two differ"; return 0 ;;
    no) OMK_BA_DO=setting-no; omk_info "automatic copying will be off (--bootloader-align=no): after a reMarkable update, full mode keeps its current bootloader"; return 0 ;;
  esac
  if [ "$OMK_YES" = 1 ]; then
    omk_info "automatic copying is off: --yes skips this question, so the setting stays ask; --bootloader-align=yes turns it on"
    return 0
  fi
  omk_say "  Full mode and the reMarkable OS have matching bootloaders now. A reMarkable update replaces only the reMarkable OS's bootloader. With the older one, full mode may reject your reMarkable passcode and fail to open your files."
  omk_say "  If you choose yes, each switch to full mode copies the reMarkable OS's bootloader if the two differ. omarkable saves full mode's bootloader first. \`bootloader restore\` puts it back. To stop automatic copying later, run \`bootloader setting ask\` over SSH on the reMarkable side."
  while :; do
    if ! omk_ask "Keep full mode on the reMarkable OS's bootloader after future reMarkable updates? [Y/n]:"; then
      omk_info "automatic copying is off: no answer, so the setting stays ask; --bootloader-align=yes turns it on"
      return 0
    fi
    case $(omk_lower "$OMK_ANSWER") in
      '' | y | yes) OMK_BA_DO=setting-yes; return 0 ;;
      n | no) OMK_BA_DO=setting-no; return 0 ;;
      *) omk_info "type y or n" ;;
    esac
  done
}

# omk_full_bootloader_apply SLOT: right before the switch (full mode is installed, the FULL was typed).
omk_full_bootloader_apply() {
  local plan_id phrase pinned
  case $OMK_BA_DO in
    no)
      if omk_full_run bootloader setting no; then omk_ok "later switches keep full mode's own bootloader (your choice)"
      else omk_warn "could not record your choice on the tablet; later switches ask nothing and copy nothing"; fi
      return 0 ;;
    setting-yes)
      if omk_full_run bootloader setting yes; then omk_ok "automatic copying is on. Each switch to full mode copies the reMarkable OS's bootloader if the two differ."
      else omk_warn "could not record your choice on the tablet; the setting stays ask (no automatic copying). On the reMarkable side: sh $OMK_FULL_SCRIPT bootloader setting yes"; fi
      return 0 ;;
    setting-no)
      if omk_full_run bootloader setting no; then omk_ok "automatic copying is off. After a reMarkable update, full mode keeps its current bootloader. Use --bootloader-align=yes to turn automatic copying on."
      else omk_warn "could not record your choice on the tablet; the setting stays ask (no automatic copying)"; fi
      return 0 ;;
    yes | clear) ;;
    *) return 0 ;;
  esac
  if ! omk_full_run bootloader align; then
    if [ "$OMK_BA_DO" = clear ]; then omk_warn "the unfinished mark on full mode's bootloader was not cleared (the BLOCKED lines above say why)."
    else omk_warn "full mode's bootloader was not copied (the BLOCKED lines above say why); full mode starts through its own."; fi
    return 0
  fi
  grep -q '^NOTHING_TO_DO' "$OMK_TMP/full.out" && { omk_ok "full mode's bootloader is the reMarkable OS's already"; return 0; }
  pinned=$(omk_full_value bootloader_source_pinned)
  plan_id=$(omk_full_value PLAN_ID)
  phrase=$(sed -n 's/.*--confirm "\(ALIGN boot[01]\)".*/\1/p' "$OMK_TMP/full.out" | tail -n 1)
  if [ "$OMK_BA_DO" = clear ]; then
    # nothing is copied then: the plan (its id covers this line) must still read the two areas equal
    if [ "$(omk_full_value bootloader_aligned)" != yes ]; then
      omk_warn "full mode's bootloader changed since the check, so its unfinished mark was not cleared; nothing was written."
      return 0
    fi
  elif [ -z "$pinned" ] || [ "$pinned" = no ]; then
    omk_warn "full mode's bootloader was not copied: the reMarkable OS's is not one omarkable lists byte for byte (full/lib/imx-boot.sha256)."
    omk_info "Update omarkable and run this installer again, or copy it by hand: sh $OMK_FULL_SCRIPT bootloader align"
    return 0
  fi
  [ -n "$plan_id" ] && [ -n "$phrase" ] || { omk_warn "full mode's bootloader was not copied: the tablet's plan names no plan id or phrase."; return 0; }
  if ! omk_full_run bootloader align --execute --plan-id "$plan_id" --confirm "$phrase" || ! grep -q '^OMK_BOOTLOADER_DONE' "$OMK_TMP/full.out"; then
    omk_die "$OMK_E_DEVICE" "the bootloader copy did not finish (the message is above); the boot selection was not touched, the tablet still starts the reMarkable OS." \
      "omarkable is installed on root_$1. On the reMarkable side: sh $OMK_FULL_SCRIPT bootloader status, then run this installer again."
  fi
  if [ "$OMK_BA_DO" = clear ]; then
    omk_ok "Full mode's bootloader matches your reMarkable OS's bootloader. omarkable verified the copy and cleared the unfinished mark."
    if [ "$OMK_BA_CLEAR_NO" = 1 ]; then
      if omk_full_run bootloader setting no; then omk_ok "automatic copying stays off (--bootloader-align=no)"
      else omk_warn "could not record --bootloader-align=no on the tablet, so automatic copying is on; on the reMarkable side, sh $OMK_FULL_SCRIPT bootloader setting no turns it off"; fi
    fi
    return 0
  fi
  omk_ok "full mode starts through the reMarkable OS's bootloader (the previous one is saved; the way back: sh $OMK_FULL_SCRIPT bootloader restore)"
}

# omk_full_auto_update: the reMarkable's automatic updates. Sets OMK_AU_ARG (off, keep or empty
# when they are off already). Typed, never answered by --yes; OMK_AUTO_UPDATE=off|keep for scripts.
omk_full_auto_update() {
  OMK_AU_ARG=
  if [ "$OMK_DEV_AUTO_UPDATE" = false ]; then
    omk_ok "the reMarkable's automatic updates are off already"
    return 0
  fi
  omk_info "The reMarkable's automatic updates are on. Its updater installs every new release into its spare system"
  omk_info "slot, which is the slot full mode uses: the next automatic update would erase omarkable's system."
  omk_info "Recommended: switch them off (the reMarkable setting [General] AutoUpdate; the old value is recorded and"
  omk_info "./uninstall-omarchy.sh --full puts it back). Updates by hand in the reMarkable's settings still work."
  if [ "$OMK_DRY_RUN" = 1 ]; then
    omk_info "[dry-run] a real run asks you to type OFF (recommended) or KEEP; this dry run shows the plan with OFF"
    OMK_AU_ARG=off
    return 0
  fi
  omk_info "--yes does not answer this question."
  omk_typed_answer OMK_AUTO_UPDATE "Type OFF to switch them off, or KEEP to leave them on:" ||
    omk_die "$OMK_E_DECLINED" "stopped: no answer about the reMarkable's automatic updates. Nothing was changed."
  case $(omk_lower "$OMK_ANSWER") in
    off) OMK_AU_ARG=off ;;
    keep)
      OMK_AU_ARG=keep
      omk_warn "the reMarkable's automatic updates stay on; the next one erases omarkable's slot"
      ;;
    *) omk_die "$OMK_E_DECLINED" "stopped: type OFF or KEEP. Nothing was changed." ;;
  esac
}

# omk_full_methods: the ways to install full mode, each with its estimated time (owner decision
# 2026-12-27, docs/install-speed.md, docs/images.md), then the choice. Sets OMK_METHOD:
#   image   download the latest signed base image for this tablet's reMarkable OS from the image
#           mirrors (host/image.sh), then only the per-device steps run on the tablet
#   tablet  build the system on the tablet from light mode's (today's path)
# The default is image whenever a mirror answers with a good signature and an image for this
# tablet; offline, with no mirror configured or no image for its OS, the tablet method is offered.
# --method image|tablet chooses without a question (OMK_METHOD=image|tablet for scripts).
OMK_METHOD=${OMK_METHOD:-}
omk_full_methods() {
  local t2 img=0 want=$OMK_METHOD
  # Measured on the test tablet (docs/install-speed.md section 8; again on 2026-12-29 with 1.0.1290):
  # light mode 15.9 minutes, then the whole full install 13.5 (its image build on the tablet 7.1); a fresh
  # tablet 28.8 and 31 minutes (2026-12-28, 2027-01-01). Backing up the spare slot first took 5 to 14
  # minutes on its own (304 s for an omarkable root_a, 830 s in another run: qpath, freshuser2).
  if [ "$OMK_DEV_INSTALLED" = 1 ]; then t2="about 14 minutes with light mode already installed; backing up the spare slot first adds about 5 to 14"
  else t2="about 30 minutes on a fresh tablet, or about 14 with light mode already installed; backing up the spare slot first adds about 5 to 14"; fi
  if [ "$want" != tablet ] && omk_image_probe; then img=1; fi
  omk_say ""
  omk_say "Install methods (estimated times for this tablet over the USB-C cable):"
  if [ "$img" = 1 ]; then
    omk_say "  1) Download the base image: about $(omk_image_minutes) minutes (omarkable $(omk_version_short "$(omk_idx_field "$OMK_IMAGE_LINE" version)"), $(($(omk_idx_field "$OMK_IMAGE_LINE" size) / 1000000)) MB"
    omk_say "     from $OMK_IMAGE_BASE), plus the update to the current version when the tablet has internet."
  else
    if [ "$want" = tablet ]; then omk_say "  1) Download the base image: not checked (--method tablet)."
    else omk_say "  1) Download the base image: not available now (${OMK_IMAGE_WHY:-no mirror answered})."; fi
  fi
  omk_say "  2) Install on the tablet: $t2."
  case $want in
    image) [ "$img" = 1 ] || omk_die "$OMK_E_DOWNLOAD" "--method image: no base image is available (${OMK_IMAGE_WHY:-no mirror answered})." \
      "Rerun without --method (or with --method tablet) to install on the tablet." ;;
    tablet) ;;
    '')
      if [ "$img" != 1 ]; then want=tablet
      elif [ "$OMK_YES" = 1 ]; then want=image
      elif omk_ask "Choose 1 or 2 [1]:"; then
        case $(omk_lower "$OMK_ANSWER") in '' | 1 | image) want=image ;; 2 | tablet) want=tablet ;; *) omk_usage_error "unknown choice '$OMK_ANSWER' (type 1 or 2)" ;; esac
      else want=image; fi ;;
  esac
  OMK_METHOD=$want
  if [ "$OMK_METHOD" = image ]; then omk_ok "method: download the base image"; else omk_ok "method: install on the tablet"; fi
}

# omk_full_image: the base image from the mirrors to the tablet (method image).
omk_full_image() {
  if ! omk_image_download; then
    omk_die "$OMK_E_DOWNLOAD" "the base image could not be downloaded from any mirror, or it did not match the signed index." \
      "Nothing was changed on the tablet. Rerun, or install on the tablet: --method tablet"
  fi
  if ! omk_image_push; then
    omk_die "$OMK_E_PAYLOAD" "copying the base image to the tablet failed." \
      "The tablet said: $(tail -n 2 "$OMK_TMP/ipush.err" 2>/dev/null | tr '\n' ' ')" "Nothing was installed. Check the cable and free space, then rerun."
  fi
  [ "$OMK_DRY_RUN" = 1 ] || omk_ok "copied the base image to the tablet and checked it"
}

# omk_full_post_update: after the first start of an image install, bring the system current with
# omarkable's updater and the package update, only when the tablet has internet; never fatal.
omk_full_post_update() {
  [ "${OMK_POST_UPDATE:-1}" = 1 ] || return 0
  omk_ssh_target full
  if ! omk_remote_ro 'ping -c 1 -W 5 1.1.1.1 >/dev/null 2>&1 || curl -fsS --max-time 10 -o /dev/null https://pkgs.omarchy.org/' >/dev/null 2>&1; then
    omk_info "full mode has no internet now; later, on the tablet: omarkable update, then omarkable update --system"
    omk_remote_ro 'test -f /var/lib/omarkable/image-left-out.txt' >/dev/null 2>&1 \
      && omk_info "the apps the base image leaves out come later too, online: sudo omarkable-left-out"
    return 0
  fi
  # Started from here, the system update runs as root: the package update only (pacman -Syu); Omarchy's
  # own steps wait for the owner's next Omarchy menu > Update > Omarchy (docs/update.md, f5b).
  omk_info "bringing full mode current: omarkable update --yes, then omarkable update --system --yes (started from here it runs as root: the package update only; Omarchy's own steps wait for your next Omarchy menu > Update > Omarchy)"
  omk_remote_ro 'omarkable update --yes' 2>&1 | sed 's/^/  | /' || omk_warn "omarkable update did not finish; run it later on the tablet"
  omk_remote_ro 'omarkable update --system --yes' 2>&1 | tail -n 20 | sed 's/^/  | /' || omk_warn "the package update did not finish; run it later on the tablet: omarkable update --system"
  omk_full_left_out
  return 0
}

# omk_full_left_out: the apps a base image leaves out (third-party software we may not pass on:
# 1Password, Claude Code; packages/proprietary.txt), installed on the tablet from their official sources by
# the apps' own installers (omarkable-left-out). Never fatal.
omk_full_left_out() {
  omk_remote_ro 'test -f /var/lib/omarkable/image-left-out.txt' >/dev/null 2>&1 || return 0
  omk_info "installing what the base image leaves out (not under a free license) from the official sources: omarkable-left-out"
  omk_remote_ro 'omarkable-left-out --yes' 2>&1 | tail -n 20 | sed 's/^/  | /' \
    || omk_warn "omarkable-left-out did not finish; run it later on the tablet: sudo omarkable-left-out"
  return 0
}

# omk_full_backup_choice HOLDS SLOT: sets OMK_BACKUP_ARG to keep or skip. A backup of the spare slot
# is not needed when it holds a reMarkable release: the reMarkable OS stays on the other slot,
# and the uninstaller rebuilds the spare slot from it. It is offered for an exact copy back, and
# skipped by default (--yes skips it); anything else in the slot is always backed up (the tablet
# enforces that too). OMK_BACKUP=keep|skip answers it for scripts.
OMK_BACKUP_ARG=keep
omk_full_backup_choice() {
  OMK_BACKUP_ARG=keep
  if [ "$1" != stock ]; then
    omk_info "root_$2 does not hold a plain reMarkable release (${1:-unknown}); it is backed up before the write"
    return 0
  fi
  omk_say ""
  omk_say "root_$2 holds a reMarkable OS release. A backup of it is not needed: the reMarkable OS"
  omk_say "stays on the other slot, and the uninstaller rebuilds root_$2 from it. Keep an exact copy only if you"
  omk_say "want precisely this release back in root_$2 later (about 2 more minutes, a few hundred MB in /home)."
  case ${OMK_BACKUP:-} in
    keep | skip) OMK_BACKUP_ARG=$OMK_BACKUP; omk_info "backup: $OMK_BACKUP (OMK_BACKUP)"; return 0 ;;
  esac
  OMK_BACKUP_ARG=skip
  if [ "$OMK_YES" != 1 ] && omk_ask "Keep an exact copy of root_$2 first? [y/N]:"; then
    case $(omk_lower "$OMK_ANSWER") in y | yes) OMK_BACKUP_ARG=keep ;; esac
  fi
  if [ "$OMK_BACKUP_ARG" = skip ]; then omk_info "backup: skipped (the uninstaller rebuilds root_$2 from the reMarkable slot)"; fi
  return 0
}

# omk_full_install_light: full mode copies light mode's system, so light mode comes first.
omk_full_install_light() {
  omk_info "Light mode is not installed yet. Full mode is built from light mode's system, so it is installed first"
  omk_info "(about 4 GB in /home/root/omarkable; the stock reMarkable system is not changed)."
  if [ "$OMK_DRY_RUN" = 1 ]; then
    omk_info "[dry-run] would install light mode first (./install-omarchy-light.sh), then continue"
    return 0
  fi
  omk_confirm "Install light mode now?" || omk_die "$OMK_E_DECLINED" "stopped at your request. Nothing was installed."
  omk_check_space "$OMK_NEED_KB_LIGHT" "light mode"
  omk_download_tarball
  omk_device_tarball
  omk_payload_dirs light
  omk_push_payload
  omk_write_device_state
  if ! omk_run_device_script device/install-light.sh; then
    omk_die "$OMK_E_DEVICE" "the light-mode installer on the tablet reported a failure (its message is above)." \
      "The stock reMarkable OS is unchanged. Fix what it reported and run this installer again."
  fi
  omk_run_probe
  [ "$OMK_DEV_INSTALLED" = 1 ] || omk_die "$OMK_E_DEVICE" "light mode did not finish installing; run ./install-omarchy-light.sh first."
  omk_ok "light mode is installed"
}

# omk_full_storage SLOT: full mode's home on the reMarkable's data partition (/home/omarkable,
# docs/storage.md): install-full.sh storage, its plan, then the plan id and the phrase HOME root_SLOT
# (the typed FULL covers it, like the other phrases). A refusal leaves the home in the slot.
omk_full_storage() {
  local plan_id
  if ! omk_full_run storage; then
    omk_warn "the home stays in the system slot (the BLOCKED lines above say why); later, in full mode: sudo omarkable-storage setup"
    return 0
  fi
  if grep -q '^NOTHING_TO_DO:' "$OMK_TMP/full.out"; then
    omk_ok "full mode's home is already in /home/omarkable on the data partition"
    return 0
  fi
  plan_id=$(omk_full_value PLAN_ID)
  if omk_full_run storage --execute --plan-id "$plan_id" --confirm "HOME root_$1" && grep -q '^OMK_STORAGE_DONE' "$OMK_TMP/full.out"; then
    omk_ok "full mode's home is /home/omarkable/full-home/omk on the reMarkable's data partition (48 GB; the uninstaller keeps it unless you choose otherwise)"
  else
    omk_warn "the home stays in the system slot (the message is above); later, in full mode: sudo omarkable-storage setup"
  fi
}

# omk_full_launcher: the way back from the reMarkable OS without a computer (Ctrl + Alt + the
# reMarkable key twice on the Type Folio runs the switch, docs/stock-launcher.md), installed with its
# startup unit on the running reMarkable root so it lasts across reMarkable starts: install-full.sh
# launcher install --persist, its plan, then the plan id and the phrase STARTUP root_<running slot>
# (the typed FULL covers it, like the other phrases). OMK_STOCK_LAUNCHER=0 leaves it out. A refusal
# only warns: full mode works without it (the power menu goes to the reMarkable side, this installer
# or install-full.sh switch comes back).
omk_full_launcher() {
  local plan_id run
  if [ "${OMK_STOCK_LAUNCHER:-1}" = 0 ]; then
    omk_info "OMK_STOCK_LAUNCHER=0: no launcher on the reMarkable side (later, there: sh $OMK_FULL_SCRIPT launcher install --persist)"
    return 0
  fi
  set -- launcher install --persist
  [ -n "$OMK_AU_ARG" ] && set -- "$@" --auto-update "$OMK_AU_ARG"
  if ! omk_full_run "$@"; then
    omk_warn "no launcher on the reMarkable side (the BLOCKED lines above say why); full mode works without it"
    return 0
  fi
  plan_id=$(omk_full_value PLAN_ID)
  run=$(sed -n 's/^running_slot=\([ab]\) target_slot=[ab]$/\1/p' "$OMK_TMP/full.out" | tail -n 1)
  case $run in a | b) ;; *) omk_warn "the launcher's plan names no running slot; it was not installed"; return 0 ;; esac
  if omk_full_run "$@" --execute --plan-id "$plan_id" --confirm "STARTUP root_$run" && grep -q '^OMK_LAUNCHER_INSTALLED' "$OMK_TMP/full.out"; then
    omk_ok "in the reMarkable OS, Ctrl + Alt + the reMarkable key held twice within 5 s starts omarkable (the startup unit is on root_$run)"
  else
    omk_warn "the launcher was not installed (the message is above; what it wrote was taken back); full mode works without it"
  fi
}

# omk_full_storage_running: full mode runs; offer to move a home that is still in the slot.
omk_full_storage_running() {
  local st
  st=$(omk_remote_ro 'command -v omarkable-storage >/dev/null 2>&1 && omarkable-storage status 2>/dev/null | sed -n "s/^state=\([a-z]*\).*/\1/p"' 2>/dev/null | tail -n 1)
  case $st in
    data) omk_ok "full mode's home is on the reMarkable's data partition"; return 0 ;;
    '') omk_info "This full mode has no omarkable-storage yet; its home stays in the system slot (device/omk-sync.sh brings it)."; return 0 ;;
  esac
  omk_say ""
  omk_say "Full mode keeps its home in the 4 GB system slot. omarkable-storage can move it to the reMarkable's 48 GB data"
  omk_say "partition (into /home/omarkable, nothing else there is touched); the plan:"
  omk_remote_ro 'omarkable-storage setup' 2>&1 | tee "$OMK_TMP/storage.out" | sed 's/^/  | /'
  local plan_id; plan_id=$(sed -n 's/^PLAN_ID=//p' "$OMK_TMP/storage.out" | tail -n 1)
  [ -n "$plan_id" ] || return 0
  if [ "$OMK_DRY_RUN" = 1 ]; then omk_info "[dry-run] a real run asks you to type HOME here"; return 0; fi
  if omk_typed HOME OMK_CONFIRM_HOME "Type HOME to move it now (the desktop restarts), or press Enter to keep it in the slot:"; then
    omk_remote_ro "omarkable-storage setup --execute --plan-id $(omk_q "$plan_id") --confirm 'HOME root_$OMK_FULL_ROOT_PART'" 2>&1 | sed 's/^/  | /'
    omk_info "To free the old copy in the slot afterwards (it checks the reMarkable sync first): sudo omarkable-storage free-old"
  else
    omk_info "kept in the slot; later: sudo omarkable-storage setup (in full mode)"
  fi
}

# omk_full_already_running: the tablet runs full mode; check its acknowledgement and say how to update.
omk_full_already_running() {
  if omk_full_check && [ "$OMK_FULL_OS_ID" = omarkable ]; then
    omk_ok "omarkable full mode is installed and running on root_$OMK_FULL_ROOT_PART (boot acknowledged: $([ "$OMK_FULL_BOOT_OK" = 1 ] && echo yes || echo not yet); kernel ${OMK_FULL_KREL:-?})"
  else
    omk_die "$OMK_E_FULL_BOOT" "the tablet answers with full mode's SSH identity, but its state could not be read." \
      "ssh said: $(tail -n 1 "$OMK_TMP/fullcheck.err" 2>/dev/null)"
  fi
  omk_full_storage_running
  omk_say ""
  omk_say "Nothing to do. To install a newer omarkable in full mode: on the tablet, choose Reboot into reMarkable in"
  omk_say "the power menu (or run omarkable-reboot-to-remarkable), then run this installer again."
  omk_say "To change the kernel of the installed system: omarkable-kernel status, then omarkable-kernel set stock|omarkable"
  omk_say "on the tablet (docs/full-mode.md section 14)."
}

# omk_kernel_match_tablet: after the probe (which read the tablet's stock kernel). omarkable's kernel is
# built from reMarkable's source of one stock kernel (the pin's OMK_KERNEL_STOCK_RELEASE), and
# install-full.sh refuses it beside any other. On a release with another stock kernel, full mode gets
# reMarkable's own, unless the user asked for omarkable's by name: then it stops with the reason.
omk_kernel_match_tablet() {
  [ "$OMK_KERNEL" = omarkable ] || return 0
  local pin_krel; pin_krel=$(omk_kernel_pin OMK_KERNEL_STOCK_RELEASE)
  [ -n "${OMK_DEV_KREL:-}" ] && [ -n "$pin_krel" ] && [ "$OMK_DEV_KREL" != "$pin_krel" ] || return 0
  if [ "${OMK_KERNEL_GIVEN:-0}" = 1 ]; then
    omk_die "$OMK_E_FULL_NOT_READY" "omarkable's kernel $(omk_kernel_pin OMK_KERNEL_TAG) is built from reMarkable's source for OS $(omk_kernel_pin OMK_KERNEL_STOCK_OS) (kernel $pin_krel); this tablet runs kernel $OMK_DEV_KREL (reMarkable OS ${OMK_DEV_OS:-unknown})." \
      "Install with reMarkable's own kernel (--kernel stock) until an omarkable kernel built from this release's source is out. Nothing was changed."
  fi
  omk_warn "omarkable's kernel $(omk_kernel_pin OMK_KERNEL_TAG) is built for reMarkable OS $(omk_kernel_pin OMK_KERNEL_STOCK_OS) (kernel $pin_krel); this tablet runs kernel $OMK_DEV_KREL, so full mode gets reMarkable's own kernel."
  OMK_KERNEL=stock
  omk_ok "kernel: reMarkable's own (this release's)"
}

omk_main_full() {
  OMK_STEP_TOTAL=14
  omk_step "Checking this computer"
  omk_check_host_tools
  omk_check_payload_local full
  omk_kernel_host
  omk_connect_and_check full
  if [ "$OMK_TABLET_OS" = full ]; then
    omk_full_already_running
    return 0
  fi
  omk_kernel_match_tablet
  if [ "$OMK_KEY_READY" != 1 ]; then
    omk_say ""
    omk_say "Dry run finished (without key login the rest needs the tablet)."
    return 0
  fi

  omk_full_methods
  omk_step "Light mode (the on-tablet method builds full mode from its system)"
  if [ "$OMK_METHOD" = image ]; then
    omk_ok "not needed: the base image replaces it"
  elif [ "$OMK_DEV_INSTALLED" = 1 ]; then
    omk_ok "light mode is installed"
  else
    omk_full_install_light
  fi
  if [ "$OMK_METHOD" = tablet ] && [ "$OMK_DEV_SESSION" = 1 ]; then
    omk_die "$OMK_E_DEVICE" "a light-mode session is running on the tablet; its files would change during the copy." \
      "End it first: ssh root@$OMK_HOST $OMK_DEV_HOME/bin/omarkable stop    (or restart the tablet), then run this again."
  fi

  omk_say ""
  omk_say "Full mode will:"
  if [ "$OMK_METHOD" = image ]; then
    omk_say "  - add this tablet's own pieces to the base image (reMarkable's files from the running slot, a new"
    omk_say "    SSH host key, machine-id and pacman keyring, your Wi-Fi and SSH key; under $OMK_DEV_HOME/full);"
  else
    omk_say "  - build omarkable's system from light mode's (on the tablet, under $OMK_DEV_HOME/full);"
  fi
  omk_say "  - write omarkable to the tablet's spare system slot (the inactive A/B slot only; you choose whether"
  omk_say "    to keep a copy of what it holds now);"
  omk_say "  - keep the reMarkable OS on the other slot as the way back, and restart into omarkable"
  if [ "$OMK_KERNEL" = omarkable ]; then
    omk_say "    with omarkable's own kernel $OMK_KERNEL_TAG (reMarkable's stays in the slot as the way back to it;"
    omk_say "    a start that fails falls back to the reMarkable OS)."
  else
    omk_say "    with reMarkable's own kernel (--kernel stock; leave it out for omarkable's)."
  fi
  omk_say "  It asks you to type FULL before anything is written to a slot. --yes does not answer that."

  omk_step "The reMarkable's automatic updates"
  omk_full_auto_update

  omk_step "Copying the omarkable files to the tablet (with full/)"
  omk_payload_dirs full
  omk_push_payload
  omk_kernel_push
  local prep=(prepare --kernel "$OMK_KERNEL")
  if [ "$OMK_METHOD" = image ]; then
    omk_full_image
    prep=(prepare --from-image "$OMK_IMAGE_REMOTE" --kernel "$OMK_KERNEL")
    omk_step "Adding this tablet's own pieces to the base image (about 6 minutes; writes only under $OMK_DEV_HOME/full)"
  else
    omk_step "Building full mode's system image on the tablet (about 7 minutes, allow up to 30; writes only under $OMK_DEV_HOME/full)"
  fi
  if [ "$OMK_DRY_RUN" = 1 ]; then
    if [ "$OMK_PAYLOAD_CURRENT" = 1 ]; then omk_full_run "${prep[@]}" || true; else omk_info "[dry-run] would run: sh $OMK_FULL_SCRIPT ${prep[*]} --execute"; fi
    omk_info "[dry-run] then: plan, the bootloader question (only when full mode's differs from the reMarkable OS's), the typed FULL, install (backup, write, read back), the reMarkable-side launcher, the bootloader copy (on yes), switch (restart), wait for full mode"
    omk_say ""
    omk_say "Dry run finished. Nothing was changed."
    return 0
  fi
  omk_confirm "Build it now?" || omk_die "$OMK_E_DECLINED" "stopped at your request. Nothing was changed."
  # The key record and your own keys go in first: the image takes root's logins and state/ along.
  omk_keys_step
  omk_keep_awake on
  local prc=0
  omk_full_run "${prep[@]}" --execute || prc=$?
  if [ "$prc" = 7 ]; then
    # install-full.sh prepare's own code for a size refusal: the packages to remove are named above.
    omk_die "$OMK_E_TOOBIG" "The full-mode system is too large for its slot. Remove the packages listed above and run the install again." \
      "Nothing outside $OMK_DEV_HOME/full was changed; the tablet still runs the reMarkable OS."
  fi
  if [ "$prc" != 0 ]; then
    omk_die "$OMK_E_DEVICE" "building full mode's image failed on the tablet (its message is above)." \
      "Nothing outside $OMK_DEV_HOME/full was changed; the tablet still runs the reMarkable OS. Fix it and rerun."
  fi

  omk_step "The plan for the spare slot"
  set -- plan --kernel "$OMK_KERNEL"
  [ -n "$OMK_AU_ARG" ] && set -- "$@" --auto-update "$OMK_AU_ARG"
  if ! omk_full_run "$@"; then
    omk_die "$OMK_E_DEVICE" "the tablet refused the plan (the BLOCKED lines above say why). Nothing was written to a slot."
  fi
  local plan_id slot
  plan_id=$(omk_full_value PLAN_ID)
  slot=$(omk_full_slot)
  case $slot in a | b) ;; *) omk_die "$OMK_E_DEVICE" "the plan names no target slot; nothing was written." ;; esac
  omk_full_backup_choice "$(omk_full_value target_holds)" "$slot"
  if [ "$OMK_BACKUP_ARG" = skip ]; then
    set -- "$@" --backup skip
    if ! omk_full_run "$@"; then
      omk_die "$OMK_E_DEVICE" "the tablet refused the plan without the backup (the BLOCKED lines above say why). Nothing was written to a slot."
    fi
    plan_id=$(omk_full_value PLAN_ID)
  fi
  omk_full_bootloader_choice
  omk_say ""
  omk_say "The plan above writes omarkable to root_$slot (the spare slot); the reMarkable OS stays on the other one."
  if [ "$OMK_BACKUP_ARG" = skip ]; then
    omk_say "This replaces what root_$slot holds now (no copy is kept, as chosen). --yes does not answer this question."
  else
    omk_say "This replaces what root_$slot holds now (it is backed up first). --yes does not answer this question."
  fi
  if ! omk_typed FULL OMK_CONFIRM_FULL "Type FULL (in capitals) and press Enter to continue:"; then
    omk_die "$OMK_E_DECLINED" "stopped: FULL was not typed. Nothing was written to a slot."
  fi

  if [ "$OMK_BACKUP_ARG" = skip ]; then
    omk_step "Writing omarkable to root_$slot and checking the result (about 3 minutes)"
  else
    omk_step "Backing up root_$slot, writing omarkable to it and checking the result (about 8 to 17 minutes)"
  fi
  if ! omk_full_run "$@" --execute --plan-id "$plan_id" --confirm "ERASE root_$slot"; then
    omk_die "$OMK_E_DEVICE" "writing the slot failed (the message is above); the tablet still starts the reMarkable OS." \
      "root_$slot may be incomplete; running this installer again rewrites it. docs/recovery.md has the details."
  fi
  local hostkey
  hostkey=$(omk_remote_ro "sed -n 's/^host_key_ed25519=//p' $OMK_DEV_HOME/full/state/installed-root_$slot.env" 2>/dev/null | tail -n 1)
  omk_pin_full_key "$hostkey"

  omk_step "Your files on the reMarkable's data partition (full mode's home in /home/omarkable)"
  omk_full_storage "$slot"

  omk_step "The way back from the reMarkable OS (Ctrl + Alt + the reMarkable key twice)"
  omk_full_launcher

  omk_step "Starting full mode (the tablet restarts)"
  omk_full_bootloader_apply "$slot"
  set -- switch
  [ -n "$OMK_AU_ARG" ] && set -- "$@" --auto-update "$OMK_AU_ARG"
  if ! omk_full_run "$@"; then
    omk_die "$OMK_E_DEVICE" "the tablet refused the switch (the BLOCKED lines above say why); it still starts the reMarkable OS." \
      "omarkable is installed on root_$slot; run this installer again once the reason is fixed."
  fi
  plan_id=$(omk_full_value PLAN_ID)
  omk_keep_awake off
  omk_full_run "$@" --execute --plan-id "$plan_id" --confirm "BOOT root_$slot" || true
  if ! grep -q '^OMK_FULL_REBOOT_QUEUED' "$OMK_TMP/full.out"; then
    omk_die "$OMK_E_DEVICE" "the switch did not complete (the message is above); the boot selection was rolled back." \
      "The tablet keeps starting the reMarkable OS. omarkable stays installed on root_$slot."
  fi
  omk_ok "the tablet restarts into omarkable full mode (root_$slot)"

  omk_step "Waiting for full mode over USB"
  omk_full_wait_boot
  omk_ssh_alias_apply_pending
  omk_kernel_report
  [ "$OMK_METHOD" = image ] && omk_full_post_update
  omk_write_host_state
  omk_say ""
  omk_say "omarkable full mode is running on root_$slot."
  omk_say "Log in over USB with full mode's own SSH identity:"
  omk_say "  ssh -i $(omk_tilde "$OMK_KEY") -o HostKeyAlias=$OMK_FULL_ALIAS -o UserKnownHostsFile=~/.ssh/omarkable_known_hosts root@$OMK_HOST"
  omk_say "Back to the reMarkable OS: Reboot into reMarkable in the power menu. For good: ./uninstall-omarchy.sh --full"
  omk_print_key_note
}
