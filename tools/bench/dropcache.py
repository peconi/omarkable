#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""dropcache.py DIR: drop the clean page cache of every file under DIR (posix_fadvise DONTNEED),
so the next read comes from the disk, without dropping the whole system's cache."""
import os
import sys

n = 0
for root, _dirs, files in os.walk(sys.argv[1]):
    for name in files:
        try:
            fd = os.open(os.path.join(root, name), os.O_RDONLY | os.O_NOFOLLOW)
        except OSError:
            continue
        os.posix_fadvise(fd, 0, 0, os.POSIX_FADV_DONTNEED)
        os.close(fd)
        n += 1
print('dropped cache of %d files' % n, file=sys.stderr)
