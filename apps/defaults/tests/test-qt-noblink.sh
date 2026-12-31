#!/usr/bin/env bash
# The Qt no-blink shim: shipped, installed, and preloaded by the wrappers of Omawrite, Folio and Plain,
# by pinentry's preexec hook (pinentry-qt) and by the Omarchy Shell. Measured behavior (full-window
# commits twice or four times a second and the CPU they cost, against none): the FireFly headless runs
# in apps/defaults/lib/README.md.
set -u
cd "$(dirname "$0")/../../.."
ROOT=$PWD
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
so=apps/defaults/lib/aarch64/omk-qt-noblink.so
sym=_ZNK11QStyleHints15cursorFlashTimeEv
# dynsym_has FILE SYMBOL: 0 when FILE's dynamic symbol table defines SYMBOL, 1 when not, 2 when no tool
# here reads ELF symbols (macOS's BSD nm does not; Xcode's objdump is llvm-objdump and does).
dynsym_has() {
  local out
  if command -v readelf >/dev/null 2>&1 && out=$(readelf --dyn-syms -W "$1" 2>/dev/null) && [ -n "$out" ]; then
    awk -v s="$2" '$8 == s && $7 != "UND" && $4 == "FUNC" { f = 1 } END { exit !f }' <<<"$out"; return
  fi
  if command -v objdump >/dev/null 2>&1 && out=$(objdump -T "$1" 2>/dev/null) && [ -n "$out" ]; then
    grep -Eq "DF \.text.*[[:space:]]$2\$" <<<"$out"; return
  fi
  if command -v llvm-nm >/dev/null 2>&1 && out=$(llvm-nm -D --defined-only "$1" 2>/dev/null) && [ -n "$out" ]; then
    grep -q " T $2\$" <<<"$out"; return
  fi
  return 2
}
if [ -f "$so" ] && file "$so" | grep -q 'ARM aarch64'; then
  dynsym_has "$so" "$sym"; r=$?
  case $r in
    0) ok "Q1 the shim is an aarch64 shared object defining QStyleHints::cursorFlashTime" ;;
    2) ok "Q1 the shim is an aarch64 shared object (SKIP its symbol: no ELF symbol reader here; run on Linux, e.g. the FireFly)" ;;
    *) bad "Q1 the shim does not define $sym" ;;
  esac
else bad "Q1 the shim is an aarch64 shared object"; fi
if grep -q 'put "$HERE/lib/aarch64/omk-qt-noblink.so" /usr/local/lib/omarkable/omk-qt-noblink.so 0644' apps/defaults/install.sh
then ok "Q2 the apps installer puts it in /usr/local/lib/omarkable"
else bad "Q2 the apps installer puts it in /usr/local/lib/omarkable"; fi
# Q3 the wrapper's own logic, with the app and the shim's path pointed at scratch copies
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
printf '#!/usr/bin/env bash\necho "LD_PRELOAD=$LD_PRELOAD QT_QUICK_BACKEND=$QT_QUICK_BACKEND"\n' > "$t/app"; chmod +x "$t/app"
: > "$t/noblink.so"
sed -e "s#/usr/local/lib/omarkable/omk-qt-noblink.so#$t/noblink.so#; s#exec /usr/bin/omawrite#exec $t/app#; 1s#.*#\#!/usr/bin/env bash#" \
  apps/defaults/bin/omawrite > "$t/w"
out=$(env -u LD_PRELOAD bash "$t/w"); out2=$(LD_PRELOAD=/x.so bash "$t/w")
if [ "$out" = "LD_PRELOAD=$t/noblink.so QT_QUICK_BACKEND=software" ] && [ "$out2" = "LD_PRELOAD=$t/noblink.so:/x.so QT_QUICK_BACKEND=software" ]
then ok "Q3 Omawrite's wrapper preloads the shim (kept first, others kept)"
else bad "Q3 Omawrite's wrapper preloads the shim: got [$out] [$out2]"; fi
rm -f "$t/noblink.so"; out=$(env -u LD_PRELOAD bash "$t/w")
[ "$out" = "LD_PRELOAD= QT_QUICK_BACKEND=software" ] && ok "Q4 without the shim installed the wrapper preloads nothing" \
  || bad "Q4 without the shim installed the wrapper preloads nothing: got [$out]"
# fn_body FILE NAME: the shell function NAME, from its first line to its own closing brace (brace depth
# back to 0), whatever the brace's indentation; a range ending at /^}/ ran on to the next function.
fn_body() {
  awk -v f="$2" 'index($0, f "()") == 1 { on = 1 } on { print; n += gsub(/\{/, "{"); n -= gsub(/\}/, "}"); if (n <= 0 && /\}/) exit }' "$1"
}
printf 'a() {\n  if x; then\n    y\n  fi\n  }\nb() {\n  LD_PRELOAD="$preload" quickshell\n}\n' > "$t/fx"
if fn_body "$t/fx" a | grep -q LD_PRELOAD; then bad "Q5a fn_body stops at the function's own (indented) closing brace"
else ok "Q5a fn_body stops at the function's own (indented) closing brace"; fi
body=$(fn_body rootfs/bin/omarkable-bar run_omarchy)
if grep -q 'LD_PRELOAD="$preload" .*' <<<"$body" && grep -q 'noblink=/usr/local/lib/omarkable/omk-qt-noblink.so' <<<"$body"
then ok "Q5 the Omarchy Shell (quickshell) starts with the shim"
else bad "Q5 the Omarchy Shell (quickshell) starts with the shim"; fi
# Q6 the shim's LD_PRELOAD clean-up (its constructor, compiled for this host): glibc splits LD_PRELOAD on
# colons AND spaces; only the shim's own entry goes, every other entry and separator stays as written.
if command -v cc >/dev/null 2>&1; then
  printf '#include "%s/apps/defaults/lib/omk-qt-noblink.c"\n#include <stdio.h>\nint main(void) { const char *p = getenv("LD_PRELOAD"); printf("[%%s]\\n", p ? p : "(unset)"); return 0; }\n' "$ROOT" > "$t/strip.c"
  if cc -o "$t/strip" "$t/strip.c" 2>"$t/cc.err"; then
    S=/usr/local/lib/omarkable/omk-qt-noblink.so
    while IFS='|' read -r in want; do
      got=$(LD_PRELOAD="$in" "$t/strip" 2>/dev/null)
      [ "$got" = "[$want]" ] && ok "Q6 strips [$in] to [$want]" || bad "Q6 strips [$in] to [$want]: got $got"
    done <<EOF
$S|(unset)
omk-qt-noblink.so|(unset)
$S:/b.so|/b.so
/a.so:$S|/a.so
/a.so $S /b.so|/a.so /b.so
/a.so  /b.so|/a.so  /b.so
/a.so:/opt/my-omk-qt-noblink.so|/a.so:/opt/my-omk-qt-noblink.so
EOF
  else bad "Q6 the shim compiles for this host: $(head -3 "$t/cc.err")"; fi
else ok "Q6 SKIP: no C compiler here"; fi
ref=$(grep -o 'apps/defaults/[A-Za-z0-9_/.-]*README[A-Za-z0-9_.-]*' apps/defaults/lib/omk-qt-noblink.c | head -1)
[ -n "$ref" ] && [ -f "$ref" ] && ok "Q7 the README the shim's source names exists ($ref)" \
  || bad "Q7 the README the shim's source names exists: [$ref]"
# Q8 check-no-vendor-files names every allowed ELF path when it refuses one
v="$t/vendor"; mkdir -p "$v/tools" "$v/x"; cp tools/check-no-vendor-files.sh "$v/tools/"; cp "$so" "$v/x/other.so"
out=$(cd "$v" && git init -q && git add -A && bash tools/check-no-vendor-files.sh 2>&1)
if grep -q 'x/other.so' <<<"$out" && grep -q 'bridge/dist' <<<"$out" && grep -q 'apps/defaults/lib/aarch64/omk-qt-noblink.so' <<<"$out"
then ok "Q8 check-no-vendor-files' refusal names every allowed ELF path"
else bad "Q8 check-no-vendor-files' refusal names every allowed ELF path: got [$out]"; fi
# Q9 Folio's and Plain's wrappers: the shim first, other entries kept, nothing without the shim, no
# renderer change (they keep Qt's own choice).
printf '#!/usr/bin/env bash\necho "LD_PRELOAD=$LD_PRELOAD QT_QUICK_BACKEND=${QT_QUICK_BACKEND:-} $*"\n' > "$t/app"
for a in folio plain; do
  if [ -f "apps/defaults/bin/$a" ]; then
    : > "$t/noblink.so"
    sed -e "s#/usr/local/lib/omarkable/omk-qt-noblink.so#$t/noblink.so#; s#exec /usr/bin/$a#exec $t/app#; 1s#.*#\#!/usr/bin/env bash#" \
      "apps/defaults/bin/$a" > "$t/w-$a"
    o1=$(env -u LD_PRELOAD -u QT_QUICK_BACKEND bash "$t/w-$a" x y); o2=$(LD_PRELOAD=/x.so env -u QT_QUICK_BACKEND bash "$t/w-$a")
    rm -f "$t/noblink.so"; o3=$(env -u LD_PRELOAD -u QT_QUICK_BACKEND bash "$t/w-$a")
  else o1="no wrapper"; o2=; o3=; fi
  if [ "$o1" = "LD_PRELOAD=$t/noblink.so QT_QUICK_BACKEND= x y" ] && [ "$o2" = "LD_PRELOAD=$t/noblink.so:/x.so QT_QUICK_BACKEND= " ] &&
     [ "$o3" = "LD_PRELOAD= QT_QUICK_BACKEND= " ]
  then ok "Q9 $a's wrapper preloads the shim (first, others kept, none without it)"
  else bad "Q9 $a's wrapper preloads the shim: got [$o1] [$o2] [$o3]"; fi
done
# Q10 the installer: the wrappers in /usr/local/bin; Folio's D-Bus services (the file chooser portal and
# FileManager1 start /usr/bin/folio by path) overridden in /usr/local/share to start the wrapper; the
# pinentry hook in /etc/pinentry/preexec.
if grep -Eq '^for w in (.* )?folio( .*)? ?;' apps/defaults/install.sh && grep -Eq '^for w in (.* )?plain( .*)? ?;' apps/defaults/install.sh
then ok "Q10a the installer puts Folio's and Plain's wrappers"
else bad "Q10a the installer puts Folio's and Plain's wrappers"; fi
if grep -q '/usr/local/share/dbus-1/services' apps/defaults/install.sh && grep -qF 's#^Exec=/usr/bin/folio( |$)#Exec=/usr/local/bin/folio\1#' apps/defaults/install.sh
then ok "Q10b the installer overrides Folio's D-Bus services to start the wrapper"
else bad "Q10b the installer overrides Folio's D-Bus services to start the wrapper"; fi
if grep -q 'put "$HERE/lib/pinentry-preexec" /etc/pinentry/preexec 0644' apps/defaults/install.sh
then ok "Q10c the installer puts pinentry's preexec hook"
else bad "Q10c the installer puts pinentry's preexec hook"; fi
# Q11 the pinentry hook itself (Arch's /usr/bin/pinentry sources it before it picks a backend)
if [ -f apps/defaults/lib/pinentry-preexec ]; then
  : > "$t/noblink.so"; sed "s#/usr/local/lib/omarkable/omk-qt-noblink.so#$t/noblink.so#" apps/defaults/lib/pinentry-preexec > "$t/pe"
  o1=$(env -u LD_PRELOAD bash -c '. "$1"; echo "[$LD_PRELOAD] [${noblink:-}]"' _ "$t/pe")
  o2=$(LD_PRELOAD=/x.so bash -c '. "$1"; echo "[$LD_PRELOAD]"' _ "$t/pe")
  rm -f "$t/noblink.so"; o3=$(env -u LD_PRELOAD bash -c '. "$1"; echo "[${LD_PRELOAD-unset}]"' _ "$t/pe")
else o1="no hook"; o2=; o3=; fi
if [ "$o1" = "[$t/noblink.so] []" ] && [ "$o2" = "[$t/noblink.so:/x.so]" ] && [ "$o3" = "[unset]" ]
then ok "Q11 pinentry's preexec preloads the shim (first, others kept, none without it, no variable left)"
else bad "Q11 pinentry's preexec preloads the shim: got [$o1] [$o2] [$o3]"; fi
exit $fail
