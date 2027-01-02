# Updates

Two things update on the tablet, each with its own row in Omarchy menu > **Update**:

- **Omarchy**: Omarchy itself and every system package (Arch Linux ARM and Omarchy's packages from Omarchy's mirrors), with Omarchy's own update, `omarchy update`, exactly as on any Omarchy computer.
- **omarkable**: omarkable's own files (the tablet's settings, apps, bar, themes and tools), with `omarkable update`.

Neither replaces the other; run both from time to time. There is no Packages row: a plain `pacman -Syu` is refused by Omarchy's update guard, which points to `omarchy update`.

How to keep omarkable current. On the tablet, an update pushed from a computer over Wi-Fi and a rollback and back ran in full mode; the check from the tablet against the public repository, and light mode, are new in v1.0 ([Updates](../update.md), [Testing](../testing.md)).

## From the tablet

1. Open the Omarchy menu (the omarkable mark at the top left of the bar), then **Update** > **omarkable** (second row, with the omarkable mark, right below Omarchy's own row with Omarchy's logo). Settings > Update > **Update now** opens the same menu.
2. Tap **Check for updates**. Expected: "update available: vOLD -> vNEW" or "up to date". Changes to the README and the guides alone (published between releases) are not updates: the check says "up to date" and the version stays.
3. Tap **Changelog** to read what changed, then **Update now to vNEW**. Type your PIN if you set one. Expected: "Updated to vNEW". If the desktop needs a restart, it restarts by itself (full mode). The restart closes open windows; KOReader comes back by itself on the book it had open (at its saved page), or at its library when no book was open.

From a terminal, the same: `omarkable update` (add `--yes` to skip the question).

If the tablet cannot reach the repository (no internet, or GitHub asks for a login), the check says so: update from a computer instead (below).

An update also installs the on-screen keyboard's program, a ready-made build of wvkbd, when the tablet does not have it yet: it is downloaded from omarkable's releases and checked against the sha256 the update carries, and nothing is compiled on the tablet. An updated tablet gets the new keyboard, the smoother screen and direct ink in Xournal++ just as a new install has them ([How the screen draws](display-and-power.md#how-the-screen-draws)); nothing to turn on.

## Settings > Update

The gear at the top right of the bar, then System Settings and the **Update** tab (or `omarkable-grid settings update`). It has a section for each:

- **omarkable**: the installed version (omarkable 1.0.N, N the build number; the Details row under it adds the commit) and channel and what the last check found. **Check for updates** checks right there (no PIN needed); **Update now** opens the update menu above; **Roll back to vOLD** appears once there is a version to go back to and opens the rollback, which asks before it changes anything; **Daily check** On or Off (on by default: it only shows a notice on the bar when a newer build exists, stays quiet offline, and nothing installs by itself).
- **Omarchy**: the installed Omarchy version and its channel (from Omarchy's own `omarchy-version` and `omarchy-version-channel`), when the last full system update ran (pacman's log) and what the last check found. **Check** runs Omarchy's own check (`omarchy-update-available`, the one Omarchy's bar uses) and counts the packages waiting (`checkupdates`); it installs nothing. **Update Omarchy** opens Omarchy's own update in a terminal, exactly like Omarchy menu > Update > Omarchy (next section). A system update can take a while on the tablet, half an hour or more when many packages changed: keep it charging.

## From a computer

With a checkout of omarkable on your computer:

```sh
./install-omarchy.sh --update
```

It finds the tablet over the USB-C cable, or on Wi-Fi at the address it remembered from the last time, shows the route and the versions, asks, and installs. The first time, connect the cable. Expected last line: `Version: vOLD -> vNEW (route: USB)`.

## Channels

The channel is the line of development you follow: `main` by default, or a branch or release name. Menu > **Switch channel**, or `omarkable-update channel NAME`. A name the repository does not have is refused.

## Omarchy and the system packages

1. Open the Omarchy menu, then **Update** > **Omarchy** (or type `omarchy update` in a terminal).
2. Answer **Yes** to start. Type your PIN if you set one. Expected: the packages download and install, then "Updated" lines; nothing to do when everything is current.
3. If it asks to reboot because "the kernel was updated", answer **No**: omarkable's kernel does not come from these packages (full mode keeps its own, light mode runs the reMarkable's), so that question always appears here and never means a new kernel. Reboot only when it names another reason.

`omarkable update --system` and the omarkable menu's **Update Omarchy and system packages** run the same `omarchy update`.

When the computer's installer updates the tablet, or the update waits for your reMarkable passcode and runs right after you unlock, nobody is there to type your PIN. Then only the system packages are updated, and a notice says "Omarchy's update is not finished". The notice says how many packages changed, or that they were already current when pacman had nothing to do. Omarchy's own steps (its migrations and your hooks) run the next time you open the Omarchy menu, then **Update** > **Omarchy**, as in the steps above.

**System packages channel** picks Omarchy's stable (the default, its tested snapshot), rc or edge.

Omarchy's own check asks for 10 GiB free, which full mode's 4 GiB system never has; omarkable's version of that check asks for what an update here needs: 500 MiB on the system and 2 GiB where the downloads go, which in full mode is the reMarkable's data partition. If it says there is not enough room, it says where and how to make some.

## A new kernel

Full mode on omarkable's own kernel only. An update can bring a newer kernel (1.0.1205 brought v6.12.49-omk8: a sleeping tablet keeps charging at full current, and Battery care can hold the battery while the charger runs the tablet). The update never installs it by itself; it says that a new kernel is waiting. Then, in a terminal:

```
omarkable update --kernel
```

It downloads the kernel from its GitHub release, checks it, shows the plan and asks you to type `KERNEL root_b`, then restarts the tablet into the new kernel. A kernel that does not come up falls back to the reMarkable OS by itself. Without internet, copy it from a computer with `./install-omarchy-full.sh` instead. Details: [Updates](../update.md), section 7.

## Going back

Menu > **Roll back to 1.0.OLD** (or `omarkable update --rollback`) returns to the version before the last update. Doing it again returns to the newer one.

## Automatic check

Menu > **Automatic check: turn on**. Once a day it checks, and a small update glyph appears in the bar when there is something new. It never installs by itself.
