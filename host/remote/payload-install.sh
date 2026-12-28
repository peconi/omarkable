# Runs ON the tablet after manifest.sh, with OMK_EXPECT (payload id) and OMK_DIRS set by the host.
# Unpacks the tar stream on stdin next to the current payload, checks it file by file against the id
# the host computed, and only then swaps it in by rename. On any failure the old payload stays.
P=/home/root/omarkable/payload
mkdir -p /home/root/omarkable || exit 1
rm -rf "$P.new" || exit 1
mkdir "$P.new" || exit 1
if ! tar -xf - -C "$P.new"; then
  rm -rf "$P.new"
  echo "omarkable: unpacking the files failed; the previous files are kept" >&2
  exit 1
fi
# shellcheck disable=SC2086
got=$(cd "$P.new" && omk_payload_id $OMK_DIRS)
if [ "$got" != "$OMK_EXPECT" ]; then
  rm -rf "$P.new"
  echo "omarkable: the files arrived damaged (checksum mismatch); the previous files are kept" >&2
  exit 1
fi
printf '%s\n' "$got" >"$P.new/.omk-payload-id" || exit 1
# A light-mode update carries no full/: keep the installed full mode's copy, the way back into it
# (install-full.sh switch, and the reMarkable-side launcher, run payload/full/install-full.sh).
if [ -d "$P/full" ] && [ ! -e "$P.new/full" ]; then
  if ! cp -a "$P/full" "$P.new/full"; then
    rm -rf "$P.new"
    echo "omarkable: could not keep full mode's files in the payload; the previous files are kept" >&2
    exit 1
  fi
fi
rm -rf "$P.old"
if [ -d "$P" ]; then mv "$P" "$P.old" || exit 1; fi
if ! mv "$P.new" "$P"; then
  if [ -d "$P.old" ]; then mv "$P.old" "$P"; fi
  echo "omarkable: could not put the new files in place; the previous files are kept" >&2
  exit 1
fi
rm -rf "$P.old"
echo omk-payload-ok
