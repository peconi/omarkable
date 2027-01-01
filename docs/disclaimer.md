# Disclaimer: use omarkable at your own risk

**omarkable comes "as is" with no warranty of any kind. You use it at your own risk. The omarkable contributors are not responsible for a tablet that no longer starts, damage to your tablet, lost notebooks or other data, any effect on your tablet's warranty or on support from reMarkable, or any other loss caused by using omarkable. Most problems can be undone, but recovery is not guaranteed. Back up your notebooks before you turn on Developer Mode or install omarkable.**

## No warranty

omarkable is released under the MIT License. There is no promise that it will work, meet your needs or be free of defects. The authors and copyright holders are not liable for claims, damage or loss arising from the software or its use. The [LICENSE](../LICENSE) file contains the binding terms.

Developer Mode and third-party system software may affect your tablet's warranty.

You are responsible for your tablet and the data on it.

## Why most problems can be undone

- Light mode leaves the reMarkable system unchanged. Its files live in `/home/root/omarkable`. A restart returns you to the reMarkable OS.
- Full mode writes to the spare system slot after making and verifying a backup of that slot. The reMarkable OS stays on the other slot.
- If full mode does not confirm a successful first start, the tablet automatically returns to the reMarkable OS at the next restart. After a successful start, three failed starts in a row trigger the same fallback.

## Uninstall and recovery

The uninstaller, `./uninstall-omarchy.sh`, can remove either mode or both. For full mode, it puts the reMarkable OS back on the spare slot and puts the automatic-update setting back as it was. It also removes the one startup file the full installer adds to the reMarkable system for the Type Folio shortcut, and checks that the reMarkable system is back as it was.

Uninstalling leaves Developer Mode on and the installer's SSH key on the tablet. It also keeps full mode's home folder unless you explicitly ask to delete it.

If an install or uninstall is interrupted, rerun the same command. Each step checks what is already done.

If neither system starts, reMarkable's USB recovery tool is the last resort. It reinstalls the reMarkable OS and turns Developer Mode off. Its `restore` option keeps notebooks where possible. Its `reset` option erases the tablet.

See [Recovery](recovery.md) for instructions.

## What can still go wrong

- omarkable is early software. A bug or a hardware fault can leave your tablet unable to start.
- A dead battery or a pulled cable can cut a write off halfway.
- A reMarkable update may change how the tablet works internally. On a reMarkable OS version omarkable has not been tested on, the installer checks what omarkable needs from it, refuses when something is missing and says so when it goes on ([compat.md](compat.md)).
- With automatic updates on, a reMarkable update replaces full mode's system. Your notebooks are unaffected by that replacement.
- The recovery steps may not cover changes you make beyond these instructions, such as editing system files, running undocumented commands or overriding an installer refusal.
- Restoring the reMarkable OS does not guarantee that you can recover lost data.

## Before you install

1. **Turning on Developer Mode erases the tablet once.** Before you turn it on, make sure your notebooks have synced to the reMarkable cloud or that you have exported them to your computer.
2. Read [Recovery](recovery.md) so you know how to get back to the reMarkable OS.
3. Charge your tablet to at least 30% or connect it to a charger.
4. Start with light mode. Run the installer with `--dry-run` first to see what it would do without making changes.

## Independent project

omarkable is an independent community project. It is not affiliated with, endorsed by or sponsored by reMarkable AS, the Omarchy project or the Omacom Foundation.

omarkable installs through reMarkable's Developer Mode without an exploit or a jailbreak. Neither the repository nor any omarkable download contains reMarkable files or binaries or any of reMarkable's proprietary code.
