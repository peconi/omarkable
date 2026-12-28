# Runs ON the tablet (POSIX sh, BusyBox tools; no install(1)). Reads one public key line on stdin and
# appends it to root's authorized_keys unless it is already there: /home/root/.ssh on the reMarkable
# side, /root/.ssh in full mode (ID=omarkable). Never rewrites the file, so other keys stay intact.
# Prints omk-key-added or omk-key-present.
umask 077
if grep -q '^ID=omarkable' /etc/os-release 2>/dev/null; then d=/root/.ssh; else d=/home/root/.ssh; fi
f=$d/authorized_keys
IFS= read -r k || exit 3
case $k in
  *PRIVATE*) echo "omarkable: refusing an unexpected key line" >&2; exit 3 ;;
  "ssh-ed25519 "* | "ssh-rsa "* | "ecdsa-sha2-"* | "sk-ssh-ed25519@openssh.com "* | "sk-ecdsa-sha2-nistp256@openssh.com "* | \
    "ssh-mldsa44-ed25519 "*) ;;
  *) echo "omarkable: refusing an unexpected key line" >&2; exit 3 ;;
esac
mkdir -p "$d" || exit 1
chmod 700 "$d" || exit 1
if [ -f "$f" ] && grep -qxF "$k" "$f"; then echo omk-key-present; exit 0; fi
# A last line without a newline would merge with ours and break both keys.
if [ -s "$f" ] && [ -n "$(tail -c 1 "$f")" ]; then printf '\n' >>"$f" || exit 1; fi
printf '%s\n' "$k" >>"$f" || exit 1
chmod 600 "$f" || exit 1
if grep -qxF "$k" "$f"; then echo omk-key-added; else echo "omarkable: the key did not land in $f" >&2; exit 1; fi
