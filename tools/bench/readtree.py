#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""readtree.py DIR: read every regular file under DIR once (1 MiB reads); prints files and bytes."""
import os
import sys

files = total = 0
buf = bytearray(1 << 20)
for root, _dirs, names in os.walk(sys.argv[1]):
    for name in names:
        try:
            fd = os.open(os.path.join(root, name), os.O_RDONLY | os.O_NOFOLLOW)
        except OSError:
            continue
        with os.fdopen(fd, 'rb', buffering=0) as f:
            while True:
                k = f.readinto(buf)
                if not k:
                    break
                total += k
        files += 1
print('read %d files, %d bytes' % (files, total))
