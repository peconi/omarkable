---
name: Bug report
about: Tell us what went wrong on your tablet and how to reproduce it.
title: ""
labels: ""
---

<!-- For a security problem, use the Security tab's "Report a vulnerability" option or email hello@omarkable.org privately. -->

## Tablet model

<!-- omarkable supports the 11.8-inch color reMarkable Paper Pro. -->

## reMarkable OS version

<!-- On the reMarkable side, look under Settings > General > Help > About. -->

## omarkable version

<!-- Include the full version, such as v1.0.612-3eae645. Find it in the OS row on the About this tablet screen (fastfetch). -->
<!-- You can also run `omarkable-version` in the omarkable terminal or `omarkable --version` on the reMarkable side in light mode. -->

## Mode

<!-- Light or full? -->

## Kernel (full mode)

<!-- If you know it, tell us whether you use omarkable's kernel or reMarkable's. Run `omarkable-kernel status` in full mode to check. -->

## What you did

<!-- List the steps in order so we can try them too. -->

1.

## What you expected

<!-- What should have happened? -->

## What happened

<!-- Describe what you saw. Include any error message. -->

## Command output and logs

<!-- Paste the command and its output below. For the installer, include output with `--verbose`. -->
<!-- Light mode logs are in `/home/root/omarkable/state/logs/`. -->
<!-- In full mode, check `/var/log/omarkable/session.log` and `journalctl -b`. -->
<!-- From the reMarkable side, run `sh /home/root/omarkable/payload/full/install-full.sh status` to check full mode's state. -->
<!-- Section 10 of docs/recovery.md explains how to read the logs. -->

```

```

## Before posting

<!-- Never attach `/home/root/.config/remarkable/xochitl.conf`, anything from `/var/lib/iwd` or anything from `~/.config/omarkable/rmsync/`. They contain tokens or passwords. -->

- [ ] I removed secrets and personal data from the report, logs and screenshots, including Wi-Fi names, device identifiers and all IP addresses except `10.11.99.1`.
