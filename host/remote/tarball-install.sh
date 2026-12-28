# Runs ON the tablet with OMK_EXPECT_MD5 set by the host. Stores the root tarball from stdin under a
# temporary name, checks its MD5, and only then renames it into place.
C=/home/root/omarkable/cache
F=$C/alarm-aarch64.tar.gz
mkdir -p "$C" || exit 1
rm -f "$F.part"
if ! cat >"$F.part"; then
  rm -f "$F.part"
  echo "omarkable: copying the root tarball failed (disk full or connection lost?)" >&2
  exit 1
fi
got=$(md5sum "$F.part" | cut -d' ' -f1)
if [ "$got" != "$OMK_EXPECT_MD5" ]; then
  rm -f "$F.part"
  echo "omarkable: the root tarball arrived damaged (MD5 mismatch); nothing was replaced" >&2
  exit 1
fi
mv -f "$F.part" "$F" || exit 1
echo omk-tarball-ok
