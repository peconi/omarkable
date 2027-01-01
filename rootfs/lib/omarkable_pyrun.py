#!/usr/bin/python3 -I
"""omarkable_pyrun.py: run a large Python script from bytecode compiled at install, not compiled again.

  omarkable_pyrun.py SCRIPT [ARG ...]      run SCRIPT as __main__ with these arguments, exactly as
                                           `SCRIPT ARG ...` would (its own #!/usr/bin/python3 -I)
  omarkable_pyrun.py --compile SCRIPT ...  write SCRIPT's bytecode (setup-chroot.sh, as root)

Python compiles a script it runs (as opposed to a module it imports) at every start and never keeps
the result: 0.16 s of the lock screen's start for the 2086-line omarkable-firstrun-ui on the tablet.
setup-chroot.sh compiles it once with --compile into __pycache__ beside this file (share/lib, which
the session user cannot write) as a checked-hash .pyc (PEP 552): the file holds a hash of the exact
source bytes it came from. A run uses that bytecode only when all of these hold:
  - the file is there, a regular file owned by root or by this user, not writable by group or others;
  - it is this Python's (cache tag in the name, magic number inside) and a checked-hash .pyc;
  - its hash is the hash of the script's source as it is now (any change to the script, an update that
    did not compile again, a copy from another tree: the hash differs);
  - it loads as a code object.
Anything else is today's path: the script's source compiled in memory. A run never writes the cache.
"""
import importlib.util
import marshal
import os
import stat
import sys
import types

CACHE = os.path.join(os.path.dirname(os.path.realpath(__file__)), "__pycache__")
MAX_PYC = 8 << 20
FLAGS_CHECKED_HASH = b"\x03\x00\x00\x00"  # PEP 552: hash-based, check the source


def cache_path(script):
    """SCRIPT's bytecode file (None when this Python keeps no bytecode: no cache tag)."""
    tag = sys.implementation.cache_tag
    return os.path.join(CACHE, "%s.%s.pyc" % (os.path.basename(script), tag)) if tag else None


def cached_code(source, cfile):
    """The code object in CFILE when it is a trusted checked-hash .pyc of exactly SOURCE, else None."""
    if not cfile or sys.flags.optimize:
        return None
    try:
        fd = os.open(cfile, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
    except OSError:
        return None
    try:
        st = os.fstat(fd)
        if not (stat.S_ISREG(st.st_mode) and st.st_uid in (0, os.geteuid())
                and not st.st_mode & 0o022 and st.st_size <= MAX_PYC):
            return None
        with os.fdopen(fd, "rb") as f:
            fd = None
            data = f.read(MAX_PYC + 1)
    except OSError:
        return None
    finally:
        if fd is not None:
            os.close(fd)
    if len(data) < 16 or data[:4] != importlib.util.MAGIC_NUMBER or data[4:8] != FLAGS_CHECKED_HASH \
            or data[8:16] != importlib.util.source_hash(source):
        return None
    try:
        code = marshal.loads(data[16:])
    except (EOFError, ValueError, TypeError):
        return None
    return code if isinstance(code, types.CodeType) else None


def compile_script(script):
    """Write SCRIPT's checked-hash .pyc (atomically, mode 0644) and return its path."""
    import py_compile
    cfile = cache_path(script)
    if not cfile:
        raise OSError("this Python keeps no bytecode (no cache tag)")
    os.makedirs(CACHE, mode=0o755, exist_ok=True)
    py_compile.compile(script, cfile=cfile, dfile=script, doraise=True, optimize=0,
                       invalidation_mode=py_compile.PycInvalidationMode.CHECKED_HASH)
    os.chmod(cfile, 0o644)
    return cfile


def run(script, args):
    """Run SCRIPT as __main__ (what `python3 -I SCRIPT ARGS` does), from its bytecode when it is current."""
    with open(script, "rb") as f:
        source = f.read()
    code = cached_code(source, cache_path(script))
    if code is None:
        code = compile(source, script, "exec", dont_inherit=True)
    main = types.ModuleType("__main__")
    main.__dict__.update(__file__=script, __cached__=None)
    sys.modules["__main__"] = main
    sys.argv[:] = [script] + list(args)
    exec(code, main.__dict__)


def main(argv):
    if len(argv) >= 2 and argv[0] == "--compile":
        for script in argv[1:]:
            print(compile_script(script))
        return 0
    if not argv or argv[0].startswith("-"):
        print("usage: omarkable_pyrun.py SCRIPT [ARG ...] | --compile SCRIPT ...", file=sys.stderr)
        return 2
    run(argv[0], argv[1:])
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
