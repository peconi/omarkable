# shellcheck shell=bash
# The tablet key, made visible, and the owner's own SSH keys. Sourced by install-omarchy.sh after
# host/ssh.sh (it needs omk_ssh_key, OMK_KEY, OMK_TABLET_OS).
#
# - The installer's key (~/.ssh/omarkable_ed25519 unless --key) is how the owner gets root on the
#   tablet, for example to reset a forgotten PIN (`omarkable pin reset`). Every install records its
#   name and fingerprint on the tablet (state/install.env: the lock screen's Forgot PIN? lines read
#   the name) and in ~/.config/omarkable/tablet.env, and ends by naming it. When this computer has the
#   `ssh omarkable` alias (host/ssh.sh), the record says so too (OMK_SSH_ALIAS, OMK_SSH_ALIAS_MODE), and
#   the lock screen of that mode shows `ssh omarkable ...`.
# - --add-key FILE also offers to record FILE as the owner's key (OMK_SSH_OWNER_KEY_HINT and
#   _FINGERPRINT, kept by later installs): the Forgot PIN? lines then name that key.
# - Own keys: the public keys found in ~/.ssh (id_ed25519, id_ecdsa, their -sk FIDO forms,
#   id_mldsa44_ed25519, id_rsa when 3072 bits or more) and those ssh-agent offers (ssh-add -L) are
#   listed with type, size and comment, and each is added to root's authorized_keys on the tablet only
#   when the owner answers y (default no). --yes never adds one. Never a private key, never unasked.

# omk_key_fingerprint PUBFILE: SHA256:... of a public key file (empty when ssh-keygen cannot read it).
omk_key_fingerprint() {
  ssh-keygen -lf "$1" 2>/dev/null </dev/null | awk 'NR == 1 { print $2 }'
}

# omk_key_hint: the key as the owner finds it again: ~/.ssh/NAME under the home folder, else the file
# name alone (the tablet never gets a full path from this computer).
omk_key_hint() {
  case $OMK_KEY in
    "$HOME"/*) omk_tilde "$OMK_KEY" ;;
    *) basename "$OMK_KEY" ;;
  esac
}

# The record on the tablet: state/install.env (mode 0644, the lock screen reads it as the session
# user). stdin: the kind (install: the installer's key and the alias; owner: the owner's key), then
# NAME=VALUE lines, already reduced to a safe character set. A kind replaces only its own lines.
# shellcheck disable=SC2016
OMK_INSTALL_RECORD_SCRIPT='umask 022
if grep -q "^ID=omarkable" /etc/os-release 2>/dev/null; then d=/var/lib/omarkable/state; else d=/home/root/omarkable/state; fi
IFS= read -r kind || exit 3
case $kind in install) own="^OMK_SSH_(KEY_|ALIAS)" ;; owner) own="^OMK_SSH_OWNER_KEY_" ;; *) exit 3 ;; esac
mkdir -p "$d" || exit 1
f=$d/install.env
{ [ -f "$f" ] && grep -Ev "$own" "$f"
  grep -E "$own[A-Z_]*=" | grep -v "[^A-Za-z0-9_.~/@+:=-]" || true; } >"$f.omk" && chmod 644 "$f.omk" && mv -f "$f.omk" "$f" || exit 1
echo omk-record-ok'

# omk_record_now KIND NAME=VALUE...: write the record's KIND lines on the running system.
omk_record_now() {
  printf '%s\n' "$@" | omk_ssh_key -T "$OMK_INSTALL_RECORD_SCRIPT" >"$OMK_TMP/record.out" 2>"$OMK_TMP/record.err" &&
    grep -q '^omk-record-ok' "$OMK_TMP/record.out"
}

omk_record_key_on_tablet_now() {
  local hint fp amode
  hint=$(omk_key_hint | tr -cd 'A-Za-z0-9._~/@+-')
  fp=$(omk_key_fingerprint "$OMK_KEY.pub" | tr -cd 'A-Za-z0-9:+/=')
  # A full install records the alias it will point at full mode once full mode runs (the record goes
  # into the image); light mode's Forgot PIN? help then names the key file, which still works.
  amode=${OMK_SSH_ALIAS_PENDING:-$(omk_ssh_alias_mode)}
  if [ -n "$amode" ]; then
    omk_record_now install "OMK_SSH_KEY_HINT=$hint" "OMK_SSH_KEY_FINGERPRINT=$fp" "OMK_SSH_ALIAS=$OMK_SSH_ALIAS" "OMK_SSH_ALIAS_MODE=$amode"
  else
    omk_record_now install "OMK_SSH_KEY_HINT=$hint" "OMK_SSH_KEY_FINGERPRINT=$fp"
  fi
}

omk_record_key_on_tablet() {
  if omk_do "record the tablet key's name and fingerprint on the tablet (state/install.env)" omk_record_key_on_tablet_now; then
    [ "$OMK_DRY_RUN" = 1 ] || omk_ok "recorded the tablet key's name on the tablet (the lock screen's Forgot PIN? help shows it)"
  else
    omk_warn "could not record the key's name on the tablet; its Forgot PIN? help names $(omk_tilde "$HOME/.ssh/omarkable_ed25519")"
  fi
}

# omk_pubkey_ok LINE: a public key line of a type the tablet can use (no options, no private key).
omk_pubkey_ok() {
  case $1 in
    *PRIVATE*) return 1 ;;
    "ssh-ed25519 AAAA"* | "ecdsa-sha2-nistp"*" AAAA"* | "sk-ssh-ed25519@openssh.com AAAA"* | \
      "sk-ecdsa-sha2-nistp256@openssh.com AAAA"* | "ssh-mldsa44-ed25519 AAAA"* | "ssh-rsa AAAA"*) return 0 ;;
  esac
  return 1
}

# omk_own_keys_find: the candidate public keys, one "SOURCE<TAB>LINE" per line in $OMK_TMP/own-keys,
# deduplicated by key, without the installer's own key and RSA keys under 3072 bits. Those RSA keys go
# to $OMK_TMP/own-keys.small: they are named with the reason and the --add-key command, never skipped
# silently (omk_own_keys_small_note).
omk_own_keys_find() {
  local f line blob bits seen="" mine="" out=$OMK_TMP/own-keys n=0
  : >"$out"
  : >"$OMK_TMP/own-keys.small"
  [ -f "$OMK_KEY.pub" ] && mine=$(awk 'NR == 1 { print $2 }' "$OMK_KEY.pub")
  {
    for f in id_ed25519 id_ecdsa id_ed25519_sk id_ecdsa_sk id_mldsa44_ed25519 id_rsa; do
      [ -f "$HOME/.ssh/$f.pub" ] || continue
      IFS= read -r line <"$HOME/.ssh/$f.pub" || [ -n "$line" ] || continue
      # shellcheck disable=SC2088
      printf '~/.ssh/%s.pub\t%s\n' "$f" "$line"
    done
    if [ -n "${SSH_AUTH_SOCK:-}" ] && omk_have ssh-add; then
      ssh-add -L 2>/dev/null </dev/null | while IFS= read -r line; do printf 'ssh-agent\t%s\n' "$line"; done
    fi
  } >"$OMK_TMP/own-keys.all"
  while IFS="$(printf '\t')" read -r f line; do
    omk_pubkey_ok "$line" || continue
    blob=$(printf '%s\n' "$line" | awk '{ print $2 }')
    [ -n "$blob" ] && [ "$blob" != "$mine" ] || continue
    case " $seen " in *" $blob "*) continue ;; esac
    seen="$seen $blob"
    printf '%s\n' "$line" >"$OMK_TMP/own-key.pub"
    if [ "${line%% *}" = ssh-rsa ]; then
      bits=$(ssh-keygen -lf "$OMK_TMP/own-key.pub" 2>/dev/null </dev/null | awk 'NR == 1 { print $1 }')
      case $bits in '' | *[!0-9]*) bits=0 ;; esac
      if [ "$bits" -lt 3072 ]; then
        printf '%s\t%s\n' "$f" "$line" >>"$OMK_TMP/own-keys.small"
        continue
      fi
    fi
    printf '%s\t%s\n' "$f" "$line" >>"$out"
    n=$((n + 1))
  done <"$OMK_TMP/own-keys.all"
  rm -f "$OMK_TMP/own-keys.all" "$OMK_TMP/own-key.pub"
  [ "$n" -gt 0 ]
}

# omk_own_keys_small_note: one line per RSA key under 3072 bits that omk_own_keys_find left out: why,
# and the command that adds it anyway (--add-key takes a key the owner names, whatever its size).
omk_own_keys_small_note() {
  local f line how
  [ -s "$OMK_TMP/own-keys.small" ] || return 0
  while IFS="$(printf '\t')" read -r f line; do
    case $f in
      ssh-agent) how="save it to a .pub file and run ./install-omarchy.sh --add-key FILE.pub" ;;
      *) how="run ./install-omarchy.sh --add-key $f" ;;
    esac
    omk_info "The installer does not offer $f ($(omk_describe_key "$line")) because RSA keys under 3072 bits are weaker. To add it anyway, $how"
  done <"$OMK_TMP/own-keys.small"
}

# omk_rsa_small_note LINE: the note for an RSA key under 3072 bits the owner named (--add-key FILE).
omk_rsa_small_note() {
  local bits
  [ "${1%% *}" = ssh-rsa ] || return 0
  printf '%s\n' "$1" >"$OMK_TMP/small.pub"
  bits=$(ssh-keygen -lf "$OMK_TMP/small.pub" 2>/dev/null </dev/null | awk 'NR == 1 { print $1 }')
  rm -f "$OMK_TMP/small.pub"
  case $bits in '' | *[!0-9]*) return 0 ;; esac
  [ "$bits" -lt 3072 ] || return 0
  omk_info "This RSA key has $bits bits. An ed25519 key or an RSA key with at least 3072 bits is safer. The installer adds this key because you named it."
}

# omk_describe_key LINE: "TYPE BITS-bit COMMENT (SHA256:...)" for the question.
omk_describe_key() {
  local l
  printf '%s\n' "$1" >"$OMK_TMP/describe.pub"
  l=$(ssh-keygen -lf "$OMK_TMP/describe.pub" 2>/dev/null </dev/null | head -n 1)
  rm -f "$OMK_TMP/describe.pub"
  if [ -n "$l" ]; then
    # 256 SHA256:abc comment words (ED25519)
    printf '%s\n' "$l" | awk '{ t = $NF; gsub(/[()]/, "", t); c = ""; for (i = 3; i < NF; i++) c = c (c == "" ? "" : " ") $i
      if (c == "" || c == "no comment") c = "(no comment)"; printf "%s %s-bit %s (%s)\n", t, $1, c, $2 }'
  else
    printf '%s\n' "$1" | awk '{ c = ""; for (i = 3; i <= NF; i++) c = c (c == "" ? "" : " ") $i; printf "%s %s\n", $1, c }'
  fi
}

# omk_add_pubkey LINE: append one public key to root's authorized_keys on the running system.
omk_add_pubkey_now() {
  printf '%s\n' "$1" | omk_ssh_key -T "$(cat "$OMK_REPO/host/remote/key-install.sh")" >"$OMK_TMP/addkey.out" 2>"$OMK_TMP/addkey.err" &&
    grep -qE '^omk-key-(added|present)' "$OMK_TMP/addkey.out"
}

omk_add_pubkey() {
  local what
  what=$(omk_describe_key "$1")
  if omk_do "add your key $what to root's logins on the tablet" omk_add_pubkey_now "$1"; then
    if [ "$OMK_DRY_RUN" != 1 ]; then
      if grep -q '^omk-key-present' "$OMK_TMP/addkey.out"; then omk_ok "already on the tablet: $what"
      else omk_ok "added to the tablet: $what"; fi
    fi
    return 0
  fi
  omk_warn "could not add $what: $(tail -n 1 "$OMK_TMP/addkey.err" 2>/dev/null)"
  return 1
}

# omk_offer_own_keys: list the owner's own public keys and add each one only on a y.
omk_offer_own_keys() {
  local f line what added=0
  if ! omk_own_keys_find; then
    omk_own_keys_small_note
    omk_verbose "no own public keys to offer in ~/.ssh or ssh-agent"
    return 0
  fi
  omk_say ""
  omk_say "Your own SSH keys can log in as root on the tablet too (besides $(omk_key_hint)):"
  while IFS="$(printf '\t')" read -r f line; do
    omk_say "  $f: $(omk_describe_key "$line")"
  done <"$OMK_TMP/own-keys"
  omk_own_keys_small_note
  if [ "$OMK_YES" = 1 ]; then
    omk_info "--yes never adds your own keys; add them later with ./install-omarchy.sh --add-key"
    return 0
  fi
  if [ "$OMK_DRY_RUN" = 1 ]; then
    omk_info "[dry-run] would ask about each one (default no)"
    return 0
  fi
  exec 3<&0
  while IFS="$(printf '\t')" read -r f line; do
    what=$(omk_describe_key "$line")
    omk_ask "Add $f ($what) to the tablet? [y/N]" <&3 || { omk_info "no answer: not added"; break; }
    case $(omk_lower "$OMK_ANSWER") in
      y | yes) omk_add_pubkey "$line" && added=$((added + 1)) ;;
      *) omk_info "not added: $f" ;;
    esac
  done <"$OMK_TMP/own-keys"
  exec 3<&-
  [ "$added" = 0 ] || [ "$OMK_TABLET_OS" = full ] ||
    omk_info "full mode, when you install it, takes these keys along (they are root's logins on the reMarkable side)"
}

# omk_keys_step: after the install was confirmed: the `ssh omarkable` alias on this computer, the
# record on the tablet (which says whether the alias is there), then the own keys.
omk_keys_step() {
  [ "$OMK_KEY_READY" = 1 ] || return 0
  if [ "$OMK_MODE" = full ]; then omk_ssh_alias_offer full later; else omk_ssh_alias_offer light; fi
  omk_record_key_on_tablet
  omk_offer_own_keys
}

# omk_print_key_note: the last lines of every install.
omk_print_key_note() {
  omk_say "Your tablet key: $(omk_tilde "$OMK_KEY") (keep it; it is how you get root on the tablet, e.g. to reset a forgotten PIN)"
  if [ -n "$(omk_ssh_alias_mode)" ]; then
    omk_say "  Forgot the PIN: ssh $OMK_SSH_ALIAS omarkable pin reset"
  else
    omk_say "  Forgot the PIN: ssh -i $(omk_tilde "$OMK_KEY") root@$OMK_USB_HOST omarkable pin reset"
  fi
}

# omk_owner_key_hint PUBFILE: the private half's name as the owner finds it (~/.ssh/NAME under the
# home folder, else the file name alone).
omk_owner_key_hint() {
  local priv=${1%.pub}
  case $priv in
    "$HOME"/*) omk_tilde "$priv" ;;
    *) basename "$priv" ;;
  esac
}

# omk_offer_owner_record PUBFILE: --add-key FILE asks whether the lock screen's Forgot PIN? lines name
# this key (Enter or --yes = yes, no answer = no).
omk_offer_owner_record() {
  local hint fp
  hint=$(omk_owner_key_hint "$1" | tr -cd 'A-Za-z0-9._~/@+-')
  fp=$(omk_key_fingerprint "$1" | tr -cd 'A-Za-z0-9:+/=')
  [ -n "$hint" ] || return 0
  if [ "$OMK_YES" = 1 ]; then
    omk_say "  Name $hint in the lock screen's Forgot PIN? help as your key? [Y/n] yes (--yes)"
  elif [ "$OMK_DRY_RUN" = 1 ]; then
    omk_info "[dry-run] would ask whether the lock screen's Forgot PIN? help names $hint (default yes)"
    return 0
  else
    omk_ask "Name $hint in the lock screen's Forgot PIN? help as your key? [Y/n]" || { omk_info "no answer: not recorded"; return 0; }
    case $(omk_lower "$OMK_ANSWER") in
      '' | y | yes) ;;
      *) omk_info "not recorded; the Forgot PIN? help keeps naming the key it named before"; return 0 ;;
    esac
  fi
  if omk_do "record $hint as your key on the tablet (state/install.env)" omk_record_now owner \
    "OMK_SSH_OWNER_KEY_HINT=$hint" "OMK_SSH_OWNER_KEY_FINGERPRINT=$fp"; then
    [ "$OMK_DRY_RUN" = 1 ] || omk_ok "the lock screen's Forgot PIN? help names $hint"
  else
    omk_warn "could not record $hint on the tablet; the Forgot PIN? help keeps naming the key it named before"
  fi
}

# --add-key [FILE]: add FILE (a public key) or offer the keys found, on the system the tablet runs.
omk_main_addkey() {
  local line
  # shellcheck disable=SC2034
  OMK_STEP_TOTAL=3
  omk_step "Checking this computer"
  omk_check_host_tools
  omk_step "Connecting to the tablet"
  omk_ssh_setup
  omk_wait_for_tablet
  omk_ensure_ssh_key
  omk_step "Adding keys ($OMK_TABLET_OS side: root's authorized_keys there)"
  if [ "$OMK_KEY_READY" != 1 ]; then
    omk_info "[dry-run] skipped: no key login yet"
    return 0
  fi
  # --add-key --ssh-alias: the alias for the system the tablet runs now, without a reinstall.
  if [ "$OMK_SSH_ALIAS_WANT" = 1 ]; then
    if [ "$OMK_TABLET_OS" = full ]; then omk_ssh_alias_offer full; else omk_ssh_alias_offer light; fi
    [ -z "$OMK_ADD_KEY_FILE" ] || omk_record_key_on_tablet
  fi
  if [ -n "$OMK_ADD_KEY_FILE" ]; then
    case $OMK_ADD_KEY_FILE in
      *.pub) ;;
      *) [ -f "$OMK_ADD_KEY_FILE.pub" ] && omk_die "$OMK_E_USAGE" "$OMK_ADD_KEY_FILE looks like a private key; give its public half: $OMK_ADD_KEY_FILE.pub" ;;
    esac
    [ -f "$OMK_ADD_KEY_FILE" ] || omk_die "$OMK_E_USAGE" "no such file: $OMK_ADD_KEY_FILE"
    if grep -q 'PRIVATE KEY' "$OMK_ADD_KEY_FILE"; then
      omk_die "$OMK_E_USAGE" "$OMK_ADD_KEY_FILE is a private key; it never leaves this computer. Give its .pub file."
    fi
    IFS= read -r line <"$OMK_ADD_KEY_FILE" || [ -n "$line" ] || omk_die "$OMK_E_USAGE" "$OMK_ADD_KEY_FILE is empty"
    omk_pubkey_ok "$line" || omk_die "$OMK_E_USAGE" "$OMK_ADD_KEY_FILE is not an ed25519, ecdsa, FIDO, mldsa44-ed25519 or RSA public key"
    omk_add_pubkey "$line" || omk_die "$OMK_E_AUTH" "adding the key failed."
    omk_rsa_small_note "$line"
    omk_offer_owner_record "$OMK_ADD_KEY_FILE"
  else
    omk_record_key_on_tablet
    if ! omk_own_keys_find; then
      if [ -s "$OMK_TMP/own-keys.small" ]; then omk_own_keys_small_note
      else omk_say "No public keys found in ~/.ssh or ssh-agent. Give one: ./install-omarchy.sh --add-key FILE.pub"; fi
      return 0
    fi
    omk_offer_own_keys
  fi
  omk_print_key_note
}
