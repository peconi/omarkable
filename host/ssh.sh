# shellcheck shell=bash
# SSH to the tablet: options, host-key pinning, waiting for the tablet, the one-time key bootstrap.
# Sourced by install-omarchy.sh. Needs host/common.sh.

OMK_USB_HOST=10.11.99.1
OMK_HOST=${OMK_HOST:-$OMK_USB_HOST}
OMK_KEY=${OMK_KEY:-}
OMK_WAIT_SECS=${OMK_WAIT_SECS:-180}
OMK_PASSWORD_TRIES=3
# Full mode answers at the same address with its own SSH host key. It is kept in the same
# known_hosts file under this name (ssh's HostKeyAlias), so each system's key is checked strictly
# and neither replaces the other.
OMK_FULL_ALIAS=omarkable-full
OMK_TABLET_OS=stock
OMK_SSH_OS=(-o StrictHostKeyChecking=accept-new)

# omk_ssh_setup: decide key, known_hosts file and the base options every ssh call uses.
omk_ssh_setup() {
  OMK_KEY_DEFAULT=0
  [ -n "$OMK_KEY" ] || { OMK_KEY=$HOME/.ssh/omarkable_ed25519; OMK_KEY_DEFAULT=1; }
  OMK_KNOWN_HOSTS=$HOME/.ssh/omarkable_known_hosts
  OMK_KH_USE=$OMK_KNOWN_HOSTS
  if [ "$OMK_DRY_RUN" = 1 ]; then
    # A dry run must not pin anything: use a throwaway copy of the pinned keys.
    OMK_KH_USE=$OMK_TMP/known_hosts
    if [ -f "$OMK_KNOWN_HOSTS" ]; then
      cp "$OMK_KNOWN_HOSTS" "$OMK_KH_USE" || omk_die "$OMK_E_GENERIC" "cannot read $OMK_KNOWN_HOSTS"
    else
      : >"$OMK_KH_USE"
    fi
  fi
  # -F /dev/null: ignore ~/.ssh/config and /etc/ssh/ssh_config so a user's Host * rules (proxies,
  # control masters, other keys) cannot change what we do. accept-new pins the tablet's host key on
  # the first connection (over the cable) into our own known_hosts file and refuses a changed one.
  OMK_SSH_BASE=(-F /dev/null
    -o "UserKnownHostsFile=$OMK_KH_USE" -o GlobalKnownHostsFile=/dev/null
    -o StrictHostKeyChecking=accept-new -o HashKnownHosts=no
    -o ServerAliveInterval=15 -o ServerAliveCountMax=4 -o LogLevel=ERROR)
  # Post-quantum key exchange first: the hybrids this computer's ssh knows go to the head of its own
  # defaults (the ^ form), so an older tablet side still finds a classic one (docs/install.md).
  local kex
  kex=$(omk_ssh_kex_pref)
  [ -z "$kex" ] || OMK_SSH_BASE+=(-o "KexAlgorithms=$kex")
  OMK_SSH_KEYAUTH=(-o BatchMode=yes -o IdentitiesOnly=yes -o PasswordAuthentication=no
    -o KbdInteractiveAuthentication=no -o ConnectTimeout=10 -i "$OMK_KEY")
}

# omk_ssh_kex_pref: "^mlkem768x25519-sha256,..." with the post-quantum hybrid key exchanges this ssh
# supports (ssh -Q kex), when it also takes the ^ form (ssh -G checks the option without connecting);
# empty otherwise, and ssh keeps its defaults.
omk_ssh_kex_pref() {
  local have want list=""
  have=$(ssh -Q kex 2>/dev/null </dev/null) || return 0
  for want in mlkem768x25519-sha256 sntrup761x25519-sha512 sntrup761x25519-sha512@openssh.com; do
    if grep -qxF "$want" <<<"$have"; then list=${list:+$list,}$want; fi
  done
  [ -n "$list" ] || return 0
  ssh -F /dev/null -G -o "KexAlgorithms=^$list" omk-kex-check >/dev/null 2>&1 </dev/null || return 0
  printf '^%s' "$list"
}

# omk_ssh_target stock|full: which system the next ssh calls expect. ssh uses the first value it
# gets for an option, so these come before OMK_SSH_BASE: full mode is checked against its own pinned
# key (HostKeyAlias) with StrictHostKeyChecking=yes, never pinned on first use.
omk_ssh_target() {
  if [ "$1" = full ]; then
    OMK_SSH_OS=(-o "HostKeyAlias=$OMK_FULL_ALIAS" -o StrictHostKeyChecking=yes)
  else
    OMK_SSH_OS=(-o StrictHostKeyChecking=accept-new)
  fi
}

# omk_ssh_key TTYFLAG COMMAND: run COMMAND on the tablet with our key (-T normally, -t for prompts).
omk_ssh_key() {
  # shellcheck disable=SC2029
  ssh "${OMK_SSH_OS[@]}" "${OMK_SSH_BASE[@]}" "${OMK_SSH_KEYAUTH[@]}" "$1" "root@$OMK_HOST" "$2"
}

# omk_remote_ro COMMAND: a read-only command; stdin closed so it cannot swallow our answers.
omk_remote_ro() {
  omk_ssh_key -T "$1" </dev/null
}

# omk_remote_script: run the POSIX sh script on our stdin on the tablet (`sh -s`).
omk_remote_script() {
  omk_ssh_key -T 'sh -s'
}

omk_known_host_present() {
  [ -f "$OMK_KH_USE" ] || return 1
  awk -v h="${1:-$OMK_HOST}" '{ n = split($1, a, ","); for (i = 1; i <= n; i++) if (a[i] == h) f = 1 } END { exit !f }' "$OMK_KH_USE"
}

# omk_alive stock|full: one key-login probe of that system. Sets OMK_SSH_STATE (ok, hostkey, ...).
omk_alive() {
  omk_ssh_target "$1"
  omk_ssh_key -T 'echo omk-alive' </dev/null >"$OMK_TMP/alive.out" 2>"$OMK_TMP/alive.err"
  if grep -q '^omk-alive' "$OMK_TMP/alive.out"; then
    OMK_SSH_STATE=ok
    return 0
  fi
  omk_ssh_classify "$OMK_TMP/alive.err"
  return 1
}

omk_other_system() { if [ "$1" = full ]; then echo stock; else echo full; fi; }

# omk_wait_for_system stock|full SECONDS: wait until that system answers with its own pinned key
# (0 = one try). While the tablet restarts nothing answers, and the system it is leaving can still
# answer for a few seconds with the other key; both mean "not yet". A key that is neither pinned
# one stops the wait (exit code 5). Returns 1 when the time is up; leaves OMK_SSH_OS on SYSTEM.
omk_wait_for_system() {
  local sys=$1 secs=$2 start now other
  other=$(omk_other_system "$sys")
  start=$(date +%s)
  while :; do
    if omk_alive "$sys"; then
      OMK_TABLET_OS=$sys
      return 0
    fi
    if [ "$OMK_SSH_STATE" = hostkey ] && omk_known_host_present "$OMK_FULL_ALIAS" && omk_known_host_present &&
      ! omk_alive "$other" && [ "$OMK_SSH_STATE" = hostkey ]; then
      omk_die "$OMK_E_AUTH" "the device at $OMK_HOST answers with an SSH identity that is neither the reMarkable OS's nor full mode's (both pinned in ~/.ssh/omarkable_known_hosts)." \
        "If nothing else can answer at $OMK_HOST, see docs/recovery.md (\"SSH identity\")."
    fi
    omk_verbose "waiting for $sys: $OMK_SSH_STATE"
    now=$(date +%s)
    [ $((now - start)) -ge "$secs" ] && { omk_ssh_target "$sys"; return 1; }
    sleep 3
  done
}

# omk_pin_full_key "ssh-ed25519 AAAA...": pin full mode's host key under OMK_FULL_ALIAS, replacing an
# earlier one. The key comes from the slot's install marker, read over the stock connection that is
# itself pinned, so full mode is never trusted on first use.
omk_pin_full_key_now() {
  local f=$OMK_KNOWN_HOSTS
  mkdir -p "$(dirname "$f")" || return 1
  { [ -f "$f" ] && awk -v a="$OMK_FULL_ALIAS" '$1 != a' "$f"; printf '%s %s\n' "$OMK_FULL_ALIAS" "$1"; } >"$f.omk" &&
    chmod 600 "$f.omk" && mv -f "$f.omk" "$f"
}
omk_pin_full_key() {
  case $1 in
    "ssh-ed25519 AAAA"*) ;;
    *) omk_die "$OMK_E_DEVICE" "the full-mode install recorded no SSH host key for the slot." "Run the installer again (it rebuilds the image with a key)." ;;
  esac
  omk_do "pin full mode's SSH identity in ~/.ssh/omarkable_known_hosts as $OMK_FULL_ALIAS" omk_pin_full_key_now "$1" ||
    omk_die "$OMK_E_GENERIC" "could not write $(omk_tilde "$OMK_KNOWN_HOSTS")"
  if [ "$OMK_DRY_RUN" != 1 ]; then
    omk_ok "pinned full mode's SSH identity as $OMK_FULL_ALIAS (read from the slot over the pinned connection)"
  fi
}
omk_unpin_full_key_now() {
  local f=$OMK_KNOWN_HOSTS
  [ -f "$f" ] || return 0
  awk -v a="$OMK_FULL_ALIAS" '$1 != a' "$f" >"$f.omk" && chmod 600 "$f.omk" && mv -f "$f.omk" "$f"
}

# omk_ssh_classify ERRFILE: set OMK_SSH_STATE from ssh's stderr.
omk_ssh_classify() {
  local f=$1
  if grep -q 'REMOTE HOST IDENTIFICATION HAS CHANGED' "$f" || grep -q 'Host key verification failed' "$f"; then
    OMK_SSH_STATE=hostkey
  elif grep -q 'Enable developer mode' "$f"; then
    OMK_SSH_STATE=devmode
  elif grep -q 'Permission denied' "$f"; then
    OMK_SSH_STATE=denied
  elif grep -q 'Connection refused' "$f"; then
    OMK_SSH_STATE=refused
  elif grep -qi 'could not resolve' "$f"; then
    OMK_SSH_STATE=resolve
  elif grep -qiE 'timed out|no route to host|network is unreachable|host is down|connection reset|closed by remote|Connection closed' "$f"; then
    OMK_SSH_STATE=noanswer
  else
    OMK_SSH_STATE=other
  fi
}

omk_die_hostkey() {
  omk_die "$OMK_E_AUTH" "the tablet's SSH identity is not the one this computer pinned earlier." \
    "That is expected after a factory reset, a reMarkable OS update or reinstall, or turning Developer Mode on again." \
    "It can also mean that another device answers at $OMK_HOST." \
    "If you did reset or update the tablet, forget the old identity and run the installer again:" \
    "  ssh-keygen -R $OMK_HOST -f ~/.ssh/omarkable_known_hosts"
}

# omk_full_answers_keyless: with no key file, one probe that checks only the host key against full
# mode's pin (it never logs in): true when full mode answers with its own pinned identity.
omk_full_answers_keyless() {
  ssh -o "HostKeyAlias=$OMK_FULL_ALIAS" -o StrictHostKeyChecking=yes "${OMK_SSH_BASE[@]}" \
    -o BatchMode=yes -o PubkeyAuthentication=no -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no \
    -o ConnectTimeout=5 -T "root@$OMK_HOST" 'echo omk-alive' </dev/null >"$OMK_TMP/keyless.out" 2>"$OMK_TMP/keyless.err"
  grep -q '^omk-alive' "$OMK_TMP/keyless.out" && return 0
  omk_ssh_classify "$OMK_TMP/keyless.err"
  [ "$OMK_SSH_STATE" = denied ]
}

# omk_die_nokey: full mode answers with its pinned identity, but the key file is not here (exit 19).
omk_die_nokey() {
  local name hint
  name=$(omk_tilde "$OMK_KEY")
  if [ "$OMK_KEY_DEFAULT" = 1 ]; then
    hint="If your key has another name, name it with --key FILE (for example --key ~/.ssh/id_ed25519)."
  else
    hint="Check the --key value: --key FILE names the private key file (not the .pub one)."
  fi
  omk_die "$OMK_E_NOKEY" "the key $name is not on this computer." \
    "The tablet runs omarkable full mode (it answers with full mode's pinned SSH identity), and full mode takes only a key login." \
    "$hint" \
    "No key left: go back to the reMarkable OS (Reboot into reMarkable in omarkable's power menu) and run this again;" \
    "there it makes a new key with the tablet's password (docs/recovery.md, \"SSH identity\")."
}

omk_die_devmode() {
  omk_die "$OMK_E_UNREACHABLE" "the tablet answers, but it refuses SSH logins: Developer Mode is off." \
    "Turn it on: on the tablet, Settings > General > Paper tablet > Software > Advanced > Developer mode." \
    "WARNING: turning it on erases the tablet. Sync your notebooks to the reMarkable cloud first." \
    "Then connect the tablet again and rerun this installer."
}

omk_hint_connect() {
  omk_info "Connect the tablet to this computer with a USB-C cable that carries data (some cables only charge),"
  omk_info "and wake it up (press the power button once). It must be in Developer Mode:"
  omk_info "  Settings > General > Paper tablet > Software > Advanced > Developer mode"
  omk_info "  (turning it on erases the tablet once; sync your notebooks first)."
  omk_info "On a Mac the tablet shows up as a new USB network device a few seconds after you plug it in."
}

# omk_wait_for_tablet: poll until SSH on the tablet answers (any login answer counts), up to
# OMK_WAIT_SECS seconds. Pins the host key on the first answer.
omk_wait_for_tablet() {
  local err=$OMK_TMP/reach.err out=$OMK_TMP/reach.out start now waited hinted=0 had_pin=0 first=1
  local auth
  if omk_known_host_present; then had_pin=1; fi
  if [ "$OMK_HOST" != "$OMK_USB_HOST" ] && [ "$had_pin" = 0 ]; then
    omk_warn "--host $OMK_HOST is not the USB cable address: the tablet's identity will be trusted on first use over the network."
  fi
  start=$(date +%s)
  while :; do
    if [ -f "$OMK_KEY" ]; then
      auth=(-o BatchMode=yes -o IdentitiesOnly=yes -i "$OMK_KEY")
    else
      auth=(-o BatchMode=yes -o PubkeyAuthentication=no)
    fi
    ssh "${OMK_SSH_BASE[@]}" "${auth[@]}" -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no \
      -o ConnectTimeout=5 -T "root@$OMK_HOST" 'echo omk-alive' </dev/null >"$out" 2>"$err"
    if grep -q '^omk-alive' "$out"; then
      OMK_SSH_STATE=ok
    else
      omk_ssh_classify "$err"
    fi
    omk_verbose "probe state: $OMK_SSH_STATE"
    case $OMK_SSH_STATE in
      ok | denied) break ;;
      hostkey)
        # Full mode answers with its own key; that is not a changed identity when it is pinned.
        # Without the key file, check full mode's pin alone first: a missing key is not a changed identity.
        if omk_known_host_present "$OMK_FULL_ALIAS"; then
          if [ -f "$OMK_KEY" ] && omk_alive full; then
            OMK_TABLET_OS=full
            OMK_SSH_STATE=ok
            break
          fi
          if [ ! -f "$OMK_KEY" ] && omk_full_answers_keyless; then omk_die_nokey; fi
        fi
        omk_die_hostkey
        ;;
      devmode | refused) omk_die_devmode ;;
      resolve) omk_die "$OMK_E_UNREACHABLE" "cannot resolve the host name $OMK_HOST." "Check the --host value." ;;
    esac
    now=$(date +%s)
    waited=$((now - start))
    if [ "$waited" -ge "$OMK_WAIT_SECS" ]; then
      [ "$first" = 1 ] || printf '\n'
      omk_die "$OMK_E_UNREACHABLE" "the tablet does not answer at $OMK_HOST." \
        "1. Connect it with a USB-C data cable and wake it up (press the power button once)." \
        "2. Check that Developer Mode is on: Settings > General > Paper tablet > Software > Advanced > Developer mode." \
        "   (Turning it on erases the tablet once; sync your notebooks to the reMarkable cloud first.)" \
        "3. Try another cable or USB port; some cables only charge." \
        "Last answer from ssh: $(tail -n 1 "$err" 2>/dev/null)"
    fi
    if [ "$first" = 1 ]; then
      omk_info "Waiting for the tablet at $OMK_HOST ... (Ctrl-C to stop)"
      omk_hint_connect
      first=0
      hinted=1
    elif [ "$waited" -ge 30 ] && [ "$hinted" = 1 ]; then
      omk_info "Still waiting after 30 seconds. If the tablet is connected and awake, Developer Mode is probably off,"
      omk_info "or the cable only charges. Waiting up to $OMK_WAIT_SECS seconds in total."
      hinted=2
    fi
    sleep 3
  done
  if [ "$OMK_TABLET_OS" = full ]; then
    omk_ok "the tablet answers at $OMK_HOST and runs omarkable full mode (its own pinned SSH identity, $OMK_FULL_ALIAS)"
    return 0
  fi
  OMK_TABLET_OS=stock
  omk_ssh_target stock
  omk_ok "the tablet answers at $OMK_HOST"
  if [ "$had_pin" = 0 ] && omk_known_host_present; then
    if [ "$OMK_DRY_RUN" = 1 ]; then
      omk_info "[dry-run] its SSH identity was not pinned yet; a real run pins it in ~/.ssh/omarkable_known_hosts"
    else
      omk_ok "pinned the tablet's SSH identity in ~/.ssh/omarkable_known_hosts (first connection)"
    fi
  fi
}

omk_key_works() {
  [ -f "$OMK_KEY" ] || return 1
  omk_remote_ro 'echo omk-key-ok' >"$OMK_TMP/keycheck.out" 2>"$OMK_TMP/keycheck.err"
  grep -q '^omk-key-ok' "$OMK_TMP/keycheck.out"
}

omk_create_key() {
  local dir
  dir=$(dirname "$OMK_KEY")
  if [ ! -d "$dir" ]; then
    mkdir -p "$dir" && chmod 700 "$dir" || return 1
  fi
  ssh-keygen -q -t ed25519 -N '' -C omarkable -f "$OMK_KEY" </dev/null || return 1
  [ -f "$OMK_KEY" ] && [ -f "$OMK_KEY.pub" ]
}

omk_write_askpass() {
  # The helper holds no secret: it prints the password ssh's environment carries for one login.
  OMK_ASKPASS=$OMK_TMP/askpass.sh
  # shellcheck disable=SC2016
  printf '%s\n' '#!/bin/sh' 'printf "%s\n" "$OMK_ASKPASS_SECRET"' >"$OMK_ASKPASS" && chmod 700 "$OMK_ASKPASS"
}

# omk_password_login: one login with the password in OMK_SECRET, installing the key. The password
# reaches ssh only through the askpass helper's environment: never argv, never a file, never a log.
omk_password_login() {
  OMK_ASKPASS_SECRET=$OMK_SECRET SSH_ASKPASS=$OMK_ASKPASS SSH_ASKPASS_REQUIRE=force DISPLAY=${DISPLAY:-omarkable:0} \
    ssh "${OMK_SSH_BASE[@]}" -o BatchMode=no -o PubkeyAuthentication=no -o IdentitiesOnly=yes \
    -o PreferredAuthentications=password,keyboard-interactive -o NumberOfPasswordPrompts=1 -o ConnectTimeout=10 \
    -T "root@$OMK_HOST" "$(cat "$OMK_REPO/host/remote/key-install.sh")" <"$OMK_KEY.pub"
}

omk_bootstrap_key_interactive() {
  local tries=0 out=$OMK_TMP/keyinst.out err=$OMK_TMP/keyinst.err
  omk_write_askpass || omk_die "$OMK_E_GENERIC" "cannot write a helper in $OMK_TMP"
  omk_info "The tablet needs its root password once, so this computer's key can be added. It is never stored."
  omk_info "Find it on the tablet: Settings > General > Help > About > Copyrights and licenses."
  omk_info "The General Information section there shows the user (root) and the password."
  while [ "$tries" -lt "$OMK_PASSWORD_TRIES" ]; do
    tries=$((tries + 1))
    if ! omk_read_secret "Type the tablet's root password (hidden) and press Enter: "; then
      OMK_SECRET=
      omk_die "$OMK_E_AUTH" "no password was entered." "Run the installer again in a terminal and type the password when asked."
    fi
    if [ -z "$OMK_SECRET" ]; then
      omk_warn "the password was empty (attempt $tries of $OMK_PASSWORD_TRIES)"
      continue
    fi
    omk_password_login >"$out" 2>"$err"
    OMK_SECRET=
    if grep -q '^omk-key-added' "$out"; then
      omk_ok "password accepted; added your key to the tablet"
      return 0
    fi
    if grep -q '^omk-key-present' "$out"; then
      omk_ok "password accepted; your key was already on the tablet"
      return 0
    fi
    omk_ssh_classify "$err"
    case $OMK_SSH_STATE in
      denied) omk_warn "that password did not work (attempt $tries of $OMK_PASSWORD_TRIES). Check it on the tablet and type it again." ;;
      hostkey) omk_die_hostkey ;;
      devmode) omk_die_devmode ;;
      *) omk_die "$OMK_E_AUTH" "adding the key on the tablet failed." "ssh said: $(tail -n 2 "$err" 2>/dev/null | tr '\n' ' ')" ;;
    esac
  done
  OMK_SECRET=
  unset OMK_SECRET
  omk_die "$OMK_E_AUTH" "the tablet refused the password $OMK_PASSWORD_TRIES times." \
    "Read it again on the tablet: Settings > General > Help > About > Copyrights and licenses (General Information)." \
    "It changes when the tablet is reset. Then run the installer again."
}

# omk_ensure_ssh_key: step 3. Afterwards OMK_KEY_READY=1 when key login works (always, outside dry-run).
omk_ensure_ssh_key() {
  OMK_KEY_READY=0
  if [ ! -f "$OMK_KEY" ]; then
    omk_info "No key at $(omk_tilde "$OMK_KEY") yet."
    omk_do "create the SSH key $(omk_tilde "$OMK_KEY") (ed25519, used only for the tablet)" omk_create_key ||
      omk_die "$OMK_E_AUTH" "could not create the key $(omk_tilde "$OMK_KEY")."
    if [ "$OMK_DRY_RUN" = 1 ]; then
      omk_info "[dry-run] would then ask for the tablet's root password once and add the key"
      omk_info "[dry-run] the tablet checks below are skipped: without the key this run cannot log in"
      return 0
    fi
    omk_ok "created $(omk_tilde "$OMK_KEY")"
  elif [ ! -f "$OMK_KEY.pub" ]; then
    omk_do "rebuild $(omk_tilde "$OMK_KEY.pub") from the private key" \
      sh -c 'ssh-keygen -y -f "$1" >"$1.pub"' omk "$OMK_KEY" </dev/null ||
      omk_die "$OMK_E_AUTH" "could not rebuild $(omk_tilde "$OMK_KEY.pub")."
  fi
  if omk_key_works; then
    omk_ok "key login works ($(omk_tilde "$OMK_KEY")); no password needed"
    OMK_KEY_READY=1
    return 0
  fi
  omk_ssh_classify "$OMK_TMP/keycheck.err"
  case $OMK_SSH_STATE in
    hostkey) omk_die_hostkey ;;
    devmode) omk_die_devmode ;;
    denied | other) ;;
    *) omk_die "$OMK_E_UNREACHABLE" "the tablet stopped answering at $OMK_HOST." "Check the cable and rerun." ;;
  esac
  if [ "$OMK_TABLET_OS" = full ]; then
    omk_die "$OMK_E_AUTH" "full mode accepts only the SSH keys the reMarkable OS had when full mode was installed." \
      "Use that key (--key FILE), or go back to the reMarkable OS (docs/recovery.md) and install again."
  fi
  if [ "$OMK_DRY_RUN" = 1 ]; then
    omk_info "[dry-run] would ask for the tablet's root password once and add $(omk_tilde "$OMK_KEY.pub") to /home/root/.ssh/authorized_keys"
    omk_info "[dry-run] the tablet checks below are skipped: without the key this run cannot log in"
    return 0
  fi
  omk_bootstrap_key_interactive
  if ! omk_key_works; then
    omk_die "$OMK_E_AUTH" "the key was added but logging in with it still fails." \
      "If $(omk_tilde "$OMK_KEY") has a passphrase, load it first with: ssh-add $(omk_tilde "$OMK_KEY")" \
      "ssh said: $(tail -n 1 "$OMK_TMP/keycheck.err" 2>/dev/null)"
  fi
  omk_ok "key login works now; the password will not be asked again"
  OMK_KEY_READY=1
}

# The `ssh omarkable` alias: a marked Host block at the top of ~/.ssh/config that the installer offers
# (asked, default yes; --yes adds it only with --ssh-alias) and the uninstaller removes. It reaches the
# tablet over the cable with the tablet key and checks the identity the installer pinned in
# ~/.ssh/omarkable_known_hosts (full mode's under OMK_FULL_ALIAS, the reMarkable OS's under
# 10.11.99.1), never the entry ~/.ssh/known_hosts may hold for 10.11.99.1 from an earlier SSH login to
# the reMarkable OS: the same address with another host key, which stops a plain
# `ssh root@10.11.99.1` with "REMOTE HOST IDENTIFICATION HAS CHANGED". The block comes first because
# ssh takes the first value it finds for an option; its closing `Host *` hands the lines below it back
# to every host, so the rest of the file means what it meant before.
OMK_SSH_ALIAS=omarkable
OMK_SSH_ALIAS_BEGIN='# >>> omarkable ssh alias'
OMK_SSH_ALIAS_END='# <<< omarkable ssh alias'
OMK_SSH_ALIAS_WANT=0

omk_ssh_config_file() { printf '%s/.ssh/config' "$HOME"; }

# omk_ssh_config_path PATH: PATH as ssh_config takes it (~/ under the home folder, quoted with spaces).
omk_ssh_config_path() {
  local p=$1
  # shellcheck disable=SC2088
  case $p in "$HOME"/*) p="~/${p#"$HOME"/}" ;; esac
  case $p in *' '*) printf '"%s"' "$p" ;; *) printf '%s' "$p" ;; esac
}

# omk_ssh_alias_block light|full: the block for that mode's system.
omk_ssh_alias_block() {
  local name=$OMK_USB_HOST
  [ "$1" = full ] && name=$OMK_FULL_ALIAS
  printf '%s (%s mode): added by install-omarchy.sh, removed by uninstall-omarchy.sh\n' "$OMK_SSH_ALIAS_BEGIN" "$1"
  printf 'Host %s\n' "$OMK_SSH_ALIAS"
  printf '  HostName %s\n  User root\n' "$OMK_USB_HOST"
  printf '  IdentityFile %s\n  IdentitiesOnly yes\n' "$(omk_ssh_config_path "$OMK_KEY")"
  printf '  UserKnownHostsFile %s\n' "$(omk_ssh_config_path "$HOME/.ssh/omarkable_known_hosts")"
  printf '  HostKeyAlias %s\n  StrictHostKeyChecking yes\n' "$name"
  printf '# (the next line gives the lines below back to every host)\nHost *\n%s\n' "$OMK_SSH_ALIAS_END"
}

# omk_ssh_alias_strip FILE: FILE without the block.
omk_ssh_alias_strip() {
  # A begin line without its end line keeps everything (nothing of the owner's is ever lost).
  awk -v b="$OMK_SSH_ALIAS_BEGIN" -v e="$OMK_SSH_ALIAS_END" '
    !skip && index($0, b) == 1 { skip = 1; held = $0 "\n"; next }
    skip && $0 == e { skip = 0; held = ""; next }
    skip { held = held $0 "\n"; next }
    { print }
    END { if (skip) printf "%s", held }' "$1"
}

# omk_ssh_alias_mode: light or full for the block in ~/.ssh/config; empty without one.
omk_ssh_alias_mode() {
  local f
  f=$(omk_ssh_config_file)
  [ -f "$f" ] || return 0
  awk -v b="$OMK_SSH_ALIAS_BEGIN" 'index($0, b) == 1 { if ($0 ~ /\(full mode\)/) print "full"; else print "light"; exit }' "$f"
}

# omk_ssh_alias_foreign: ~/.ssh/config names a host omarkable outside the block (the owner's own).
omk_ssh_alias_foreign() {
  local f
  f=$(omk_ssh_config_file)
  [ -f "$f" ] || return 1
  omk_ssh_alias_strip "$f" | awk -v a="$OMK_SSH_ALIAS" '
    tolower($1) == "host" { for (i = 2; i <= NF; i++) if ($i == a) f = 1 } END { exit !f }'
}

omk_ssh_alias_write_now() {
  local f new
  f=$(omk_ssh_config_file)
  [ ! -L "$f" ] || return 3
  [ -d "${f%/*}" ] || mkdir -m 700 "${f%/*}" || return 1
  new=$f.omk.$$
  { omk_ssh_alias_block "$1"; if [ -f "$f" ]; then omk_ssh_alias_strip "$f"; fi; } >"$new" || { rm -f "$new"; return 1; }
  if [ -f "$f" ] && [ "$(cat "$new")" = "$(cat "$f")" ]; then
    rm -f "$new"
    return 0
  fi
  chmod 600 "$new" && mv -f "$new" "$f"
}

omk_ssh_alias_remove_now() {
  local f new
  f=$(omk_ssh_config_file)
  [ -n "$(omk_ssh_alias_mode)" ] || return 0
  [ ! -L "$f" ] || return 3
  new=$f.omk.$$
  omk_ssh_alias_strip "$f" >"$new" || { rm -f "$new"; return 1; }
  if [ -s "$new" ]; then chmod 600 "$new" && mv -f "$new" "$f"; else rm -f "$new" "$f"; fi
}

# omk_ssh_alias_offer light|full [later]: add or update the block. An existing block follows the mode
# just installed without a question (the owner said yes once); a new one is asked (Enter = yes, no
# answer = no), and --yes adds it only with --ssh-alias. Only for the cable's address. With `later`
# (the full install, before its build) only the decision is made: OMK_SSH_ALIAS_PENDING holds the mode
# and omk_ssh_alias_apply_pending writes the block once full mode answers. Until then the block stays
# as it was, so a refused or failed install leaves `ssh omarkable` reaching what it reached before
# (pointed at full mode early, it failed with a host key warning while the reMarkable OS ran).
OMK_SSH_ALIAS_PENDING=
omk_ssh_alias_offer() {
  local mode=$1 cur f
  f=$(omk_tilde "$(omk_ssh_config_file)")
  [ "$OMK_HOST" = "$OMK_USB_HOST" ] || { omk_verbose "no ssh alias: the tablet is not at $OMK_USB_HOST"; return 0; }
  if omk_ssh_alias_foreign; then
    omk_info "$f has its own Host $OMK_SSH_ALIAS; left as it is (docs/guide/troubleshooting.md, \"I forgot my PIN\")"
    return 0
  fi
  cur=$(omk_ssh_alias_mode)
  if [ -z "$cur" ] && [ "$OMK_SSH_ALIAS_WANT" != 1 ]; then
    if [ "$OMK_YES" = 1 ]; then
      omk_info "--yes leaves $f alone; --ssh-alias adds \"ssh $OMK_SSH_ALIAS\" (a marked Host block) too"
      return 0
    fi
    if [ "$OMK_DRY_RUN" = 1 ]; then
      omk_info "[dry-run] would ask whether to add \"ssh $OMK_SSH_ALIAS\" to $f (default yes)"
      return 0
    fi
    omk_say ""
    omk_say "\"ssh $OMK_SSH_ALIAS\" can reach the tablet over the cable with its key and pinned identity (for example"
    omk_say "\"ssh $OMK_SSH_ALIAS omarkable pin reset\"), whatever ~/.ssh/known_hosts holds for $OMK_USB_HOST."
    omk_ask "Add it to $f (a marked Host block; the uninstaller removes it)? [Y/n]" || { omk_info "no answer: not added"; return 0; }
    case $(omk_lower "$OMK_ANSWER") in
      '' | y | yes) ;;
      *) omk_info "not added; ./install-omarchy.sh --ssh-alias adds it later"; return 0 ;;
    esac
  fi
  if [ "${2:-}" = later ]; then
    OMK_SSH_ALIAS_PENDING=$mode
    omk_verbose "\"ssh $OMK_SSH_ALIAS\" follows $mode mode once it runs"
    return 0
  fi
  omk_ssh_alias_write "$mode"
}

# omk_ssh_alias_apply_pending: write the block omk_ssh_alias_offer MODE later decided on.
omk_ssh_alias_apply_pending() {
  [ -n "$OMK_SSH_ALIAS_PENDING" ] || return 0
  omk_ssh_alias_write "$OMK_SSH_ALIAS_PENDING"
  OMK_SSH_ALIAS_PENDING=
}

omk_ssh_alias_write() {
  local mode=$1 f rc=0
  f=$(omk_tilde "$(omk_ssh_config_file)")
  omk_do "add the Host $OMK_SSH_ALIAS block ($mode mode) to $f" omk_ssh_alias_write_now "$mode" || rc=$?
  case $rc in
    0) [ "$OMK_DRY_RUN" = 1 ] || omk_ok "\"ssh $OMK_SSH_ALIAS\" reaches the tablet's $mode mode over the cable ($f)" ;;
    3) omk_warn "$f is a symbolic link; not changed. Add this block to the file it points to yourself:"
      omk_ssh_alias_block "$mode" | while IFS= read -r line; do omk_say "    $line"; done ;;
    *) omk_warn "could not write $f; \"ssh $OMK_SSH_ALIAS\" was not added" ;;
  esac
}

# omk_ssh_alias_remove MODE: the uninstaller takes the block away when it removed the mode the block
# reaches (light or full) or everything (all).
omk_ssh_alias_remove() {
  local cur f rc=0
  cur=$(omk_ssh_alias_mode)
  [ -n "$cur" ] || return 0
  [ "$1" = all ] || [ "$1" = "$cur" ] || return 0
  f=$(omk_tilde "$(omk_ssh_config_file)")
  omk_do "remove the Host $OMK_SSH_ALIAS block from $f" omk_ssh_alias_remove_now || rc=$?
  case $rc in
    0) [ "$OMK_DRY_RUN" = 1 ] || omk_ok "removed \"ssh $OMK_SSH_ALIAS\" from $f" ;;
    3) omk_warn "$f is a symbolic link; remove the block between the '# >>> omarkable ssh alias' lines yourself" ;;
    *) omk_warn "could not change $f; remove the block between the '# >>> omarkable ssh alias' lines yourself" ;;
  esac
}
