# Runs on the host AND on the tablet (POSIX sh), so both compute the same payload id.
# omk_manifest DIR...: sorted lines "<sha256>  <path>" per file, "x <path>" per executable file and
# "l <path> <target>" per symlink, run from the payload root.
omk_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi
}
omk_manifest() {
  for omk_d in "$@"; do
    # A single file (VERSION, the version tools/version.sh wrote at the payload root).
    if [ -f "$omk_d" ] && [ ! -L "$omk_d" ]; then
      omk_h=$(omk_sha256 <"$omk_d") || omk_h=unreadable
      printf '%s  %s\n' "${omk_h%% *}" "$omk_d"
      continue
    fi
    if [ ! -d "$omk_d" ]; then
      printf 'missing %s\n' "$omk_d"
      continue
    fi
    find "$omk_d" -type f ! -name .omk-payload-id ! -name .DS_Store | LC_ALL=C sort | while IFS= read -r omk_f; do
      omk_h=$(omk_sha256 <"$omk_f") || omk_h=unreadable
      printf '%s  %s\n' "${omk_h%% *}" "$omk_f"
      if [ -x "$omk_f" ]; then printf 'x %s\n' "$omk_f"; fi
    done
    find "$omk_d" -type l | LC_ALL=C sort | while IFS= read -r omk_f; do
      printf 'l %s %s\n' "$omk_f" "$(readlink "$omk_f")"
    done
  done
}
# omk_payload_id DIR...: SHA-256 of the manifest.
omk_payload_id() {
  omk_manifest "$@" | omk_sha256 | cut -d' ' -f1
}
