#!/bin/sh
# SPDX-License-Identifier: MIT
# full/tests/test-resolv-link.sh: the full-mode root resolves names through systemd-resolved's stub.
# An install from a base image shipped the installer chroot's plain copy of /etc/resolv.conf (the
# install network's name servers); off that network rmapi failed with "lookup ...: i/o timeout"
# (2026-12-29). Checks the installer's unmount (stage_resolv_link) and the configs-only re-apply that
# every update runs (setup-chroot.sh resolv_stub_link), on scratch trees.
here=$(cd "$(dirname "$0")" && pwd); repo=$here/../..
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }
W=$(mktemp -d "${TMPDIR:-/tmp}/omk-resolv.XXXXXX"); trap 'rm -rf "$W"' EXIT
stale='# This is /run/systemd/resolve/resolv.conf managed by man:systemd-resolved(8).
nameserver 192.168.1.1
nameserver 2001:db8::1
search home.example'
fn=$(sed -n '/^stage_resolv_link() {/,/^}/p' "$repo/full/install-full.sh")
[ -n "$fn" ] && ok "install-full.sh has stage_resolv_link" || bad "install-full.sh has stage_resolv_link"
mkdir -p "$W/stage/etc"; printf '%s\n' "$stale" > "$W/stage/etc/resolv.conf"
sh -c "$fn"'
stage_resolv_link "$1"' sh "$W/stage" 2>/dev/null
[ "$(readlink "$W/stage/etc/resolv.conf" 2>/dev/null)" = ../run/systemd/resolve/stub-resolv.conf ] \
  && ok "the installer's unmount puts the stub link back over its plain copy" \
  || bad "the installer's unmount puts the stub link back over its plain copy"
fn=$(sed -n '/^resolv_stub_link() {/,/^}/p' "$repo/rootfs/setup-chroot.sh")
[ -n "$fn" ] && ok "setup-chroot.sh has resolv_stub_link" || bad "setup-chroot.sh has resolv_stub_link"
run() { sh -c "$fn"'
resolv_stub_link "$1" "$2"' sh "$@" >/dev/null 2>&1; readlink "$1/resolv.conf" 2>/dev/null || echo plain; }
mkdir -p "$W/a/etc" "$W/run"; : > "$W/run/stub"
printf '%s\n' "$stale" > "$W/a/etc/resolv.conf"
[ "$(run "$W/a/etc" "$W/run/stub")" = ../run/systemd/resolve/stub-resolv.conf ] \
  && ok "a re-apply replaces a stale copy of resolved's list with the stub link" \
  || bad "a re-apply replaces a stale copy of resolved's list with the stub link"
rm -f "$W/a/etc/resolv.conf"; printf '%s\n' "$stale" > "$W/a/etc/resolv.conf"
[ "$(run "$W/a/etc" "$W/run/none")" = plain ] && ok "no stub (an install chroot): the copy stays" \
  || bad "no stub (an install chroot): the copy stays"
printf 'nameserver 9.9.9.9\n' > "$W/a/etc/resolv.conf"
[ "$(run "$W/a/etc" "$W/run/stub")" = plain ] && ok "a resolv.conf the user wrote himself stays" \
  || bad "a resolv.conf the user wrote himself stays"
ln -sfn /run/systemd/resolve/resolv.conf "$W/a/etc/resolv.conf"
[ "$(run "$W/a/etc" "$W/run/stub")" = /run/systemd/resolve/resolv.conf ] && ok "an existing link stays" \
  || bad "an existing link stays"
[ "$fails" = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
