#!/bin/bash
# Fetch, verify and extract one reMarkable Paper Pro (ferrari) release beside the others, for
# tools/compat/stock-compat.py. Runs on the arm64 build host (the FireFly), never on the Mac or a
# tablet: the update files are 230 MB each and reMarkable's files never leave that host.
#
#   tools/compat/fetch-stock.sh VERSION [CHANNEL] [KEYREL]
#
# VERSION  e.g. 3.30.0.121
# CHANNEL  a channel as tools/compat/rm-releases.py names it (default beta): production = the bucket's
#          top level, beta = its beta/ folder, LINE = remarkable-LINE-image at the top level
#          (ct-prototype), FOLDER/production or FOLDER/LINE = a key in that folder
# KEYREL   an extracted release whose swupdate key checks the new sw-description (default: the
#          newest one under $OMK_STOCK_DIR that has it)
# Writes $OMK_STOCK_DIR/VERSION/{swu,root,FILELIST.tsv,CAPS.txt,rootfs.ext4.verity} and the download
# under $OMK_STOCK_DIR/dl. Needs sudo for the read-only loop mount (the extraction keeps owners and
# modes in FILELIST.tsv). Exit 0 extracted (or already there), 3 the signature or a payload hash
# failed (nothing extracted), 2 usage, 1 anything else.
set -euo pipefail
V=${1:-}
CH=${2:-beta}
case $V in '' | *[!0-9.]*) echo "usage: fetch-stock.sh VERSION [production|beta] [KEYREL]" >&2; exit 2 ;; esac
case $CH in
  production) PREFIX=''; LINE=production ;;
  beta) PREFIX='beta/'; LINE=production ;;
  */*) PREFIX=${CH%%/*}/; LINE=${CH#*/} ;;
  *) PREFIX=''; LINE=$CH ;;
esac
case $PREFIX$LINE in *[!a-zA-Z0-9._/-]* | */*/* | *..*) echo "bad channel '$CH'" >&2; exit 2 ;; esac
D0=${OMK_STOCK_DIR:-$HOME/stock}
BUCKET=${OMK_STOCK_BUCKET:-https://remarkable-software.s3.us-east-2.amazonaws.com}
N=remarkable-$LINE-image-$V-ferrari-public.swu
D=$D0/$V
if [ -d "$D/root/etc" ] && [ -f "$D/FILELIST.tsv" ]; then echo "already extracted: $D"; exit 0; fi
KEYREL=${3:-}
if [ -z "$KEYREL" ]; then
  KEYREL=$(cd "$D0" && ls -d [0-9]*.[0-9]*.[0-9]*.[0-9]* 2>/dev/null | grep -vx "$V" | sort -t. -k1,1n -k2,2n -k3,3n -k4,4n \
    | while read -r r; do [ -f "$r/root/usr/share/swupdate/swupdate-payload-key-pub.pem" ] && echo "$r"; done | tail -n 1 || true)
fi
KEY=$D0/$KEYREL/root/usr/share/swupdate/swupdate-payload-key-pub.pem
[ -n "$KEYREL" ] && [ -f "$KEY" ] || { echo "no extracted release with reMarkable's swupdate key under $D0" >&2; exit 1; }
mkdir -p "$D0/dl" "$D/swu" "$D/root" "$D/mnt"
cd "$D0/dl"
if [ ! -f "$N" ]; then
  echo "download $PREFIX$N"
  curl -fsS -o "$N.part" "$BUCKET/$PREFIX$N"
  mv "$N.part" "$N"
fi
sha256sum "$N" > "$N.sha256"
cd "$D/swu"
cpio -idm --no-absolute-filenames --quiet < "$D0/dl/$N"
if ! openssl dgst -sha256 -verify "$KEY" -signature sw-description.sig sw-description >/dev/null 2>&1; then
  echo "SIGNATURE FAILED: sw-description of $V does not verify with the swupdate key of $KEYREL" >&2; exit 3
fi
echo "signature: Verified OK with the swupdate key of $KEYREL"
python3 - <<'PY' || exit 3
import re, hashlib, os, sys
s = open('sw-description').read()
bad = 0
for fn, sha in sorted(set(re.findall(r'filename\s*=\s*"([^"]+)";[^}]*?sha256\s*=\s*"([0-9a-f]{64})"', s, re.S))):
    h = hashlib.sha256(open(fn, 'rb').read()).hexdigest() if os.path.exists(fn) else 'MISSING'
    print(f"payload {fn}: {'OK' if h == sha else 'MISMATCH'}")
    bad += h != sha
sys.exit(1 if bad else 0)
PY
cd "$D"
gz=$(ls swu/*.ext4.verity.gz)
rm -f rootfs.ext4.verity   # a run cut off after the chmod below left it read-only
nice -n 10 gunzip -c "$gz" > rootfs.ext4.verity
chmod 0444 rootfs.ext4.verity
sudo -n mount -o ro,loop,noload rootfs.ext4.verity mnt
trap 'sudo -n umount "$D/mnt" || true' EXIT
sudo -n find mnt -xdev -printf "%M\t%u:%g\t%s\t/%P\t%l\n" > FILELIST.tsv.part
sudo -n getcap -r mnt > CAPS.txt || true
sudo -n tar -C mnt --xattrs -cf - . | tar -C root -xf - --no-same-owner
chmod -R a-w root
mv FILELIST.tsv.part FILELIST.tsv
grep -E '^IMG_VERSION=' root/etc/os-release
echo "extracted: $D ($(wc -l < FILELIST.tsv) entries)"
