#!/usr/bin/bash
# typing.sh SECONDS: runs INSIDE the spike root through session.sh exec. Types into the focused
# window (a terminal) through the virtual-keyboard protocol for SECONDS: 100 ms between keys,
# about 10 characters a second (a fast typist), no Enter. Clears the line at the end (Ctrl+U).
set -u
end=$((SECONDS + ${1:-30}))
n=0
while [ "$SECONDS" -lt "$end" ]; do
  wtype -d 100 "the quick brown fox jumps over the lazy dog "
  n=$((n + 44))
done
wtype -M ctrl -k u -m ctrl
echo "typed $n characters"
