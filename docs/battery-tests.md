# Battery tests

How omarkable's battery bench measures the tablet's draw, how to run the same battery of tests again after a change (a kernel, the sleep path, a power profile, a setting) and compare the two runs phase by phase, and how to settle one switch with an A/B run. The tool is `tools/bench/battery/`; it reproduces the method of the battery2 lane of 2026-12-30 (and its sleep part, the drain and sleeppower lanes' method), whose run is the first baseline in `tools/bench/battery/results/`.

## What it measures

The tablet runs on its battery only. A phase is one setting (power profile and front light) with one workload; its result is its mean draw, a 95 % interval, the hours a full battery would last at that draw, and for a workload the energy per keystroke or page turn and the time from the key to the panel.

The measure is the fuel gauge's coulomb counter. The MAX17261's registers QH:QL (0x4D and 0x4E) are one 32-bit counter of the pack's charge, LSB 2500 / 65536 µAh (0.038 µAh): the gauge integrates every 175.8 ms conversion into it, so the delta between two readings is the charge used in between, without sampling noise. The runner reads it through i2c-dev (`/dev/i2c-1`, address 0x36, SMBus word reads only: QH, QL, QH again, retried when QH moved; it loads `i2c-dev` when the node is missing and unloads it again at the end) at each phase's start and end, and every 2 s into `gauge.log`. A phase's draw is `-delta x LSB / seconds x 3.6` mA (pack µAh per second x 3600 s/h = µA, / 1000 = mA) times the mean `voltage_now`; the delta is taken modulo 2^32, so a counter that wraps between two readings still gives the right figure. The battery2 lane checked the units live: the counter fell 47.2 µAh/s while AverageCurrent read 170 mA, so it counts pack µAh, not the driver's doubled 1S units.

Beside it, every 2 s, the runner logs the gauge's sysfs (`max1726x_battery`: `current_now`, `voltage_now`, `charge_now`, `capacity_hires`, temperature, the front light, whether a charger is online). `-current_now x voltage_now` (µA x µV of the whole 2S pack) is the trace: the measure of runs without the counter (the battery2 baseline, a tablet without i2c-dev), the shape of a phase, and the voltage for the counter's figure.

## Precision

Measured by the battery2 lane on 2026-12-30 (idle, Saver, light Off; its METHOD.md):

| Source | What limits it | A 150 s phase, 95 % | One level to +-20 mW | An A/B difference to +-20 mW |
| --- | --- | --- | --- | --- |
| `current_now` x `voltage_now`, every 2 s | sampling: the per-sample sd is 540 to 610 mW | +-75 to 155 mW (PDF page turns +-270 to 410) | about 115 min | not practical |
| `current_avg` (AverageCurrent, time constant 5.6 s) | the same samples, smoothed: no gain over the mean | as above | | |
| `power_avg` (AvgPower, time constant 720 s) | lags by minutes; only a cross-check for a long sleep | | | |
| the coulomb counter QH:QL | no sampling noise; the tablet's own variation: sd of a T s window = sqrt(K / T) mW, K about 230,000 mW² s (10 s: 197, 60 s: 62, 120 s: 39 mW) | about +-77 mW (the tablet's own waves, not the meter) | about 37 min | about 74 min per arm (15 cycles of 5 + 5 min) |

So the counter removes the meter's noise, and what is left is the tablet itself: background work, the bar's minute update, Wi-Fi traffic. Two phases measured at different times differ by that much no matter the meter. A difference between two settings is therefore measured by an A/B run: the two settings interleaved, each pair close in time, the differences averaged (next section). A phase's interval in a run (`+-95%`) comes from the counter's 30 s block means (Student's t), or from K over its length when it has fewer than three blocks; `k_mW2s` per phase and `k_mW2s_idle` per run (the median of its idle phases) are the K of that run.

Sleeps: the counter is read every 2 s and the logger is frozen while the tablet sleeps, so the last reading before `PM: suspend entry` and the first after `PM: suspend exit` bracket the sleep within one period; the awake seconds inside that bracket are taken out at the current read around them. A sleep of any length then has a figure to a fraction of a mW; what is left is the gauge's current offset, one Current LSB (0.78 mA, about 6 mW at 7.6 V): `floor_mW` in the summary, and figures under three times it are flagged `near-offset-floor`. `charge_now` (2.5 mAh steps of the pack) stays beside it as a check.

| Plan | Phases | Time | Use |
| --- | --- | --- | --- |
| `quick` | idle at Off and Medium in each profile, typing, EPUB and PDF page turns once in Balanced at Medium, the NFC chip blocked and unblocked (idle, Balanced, Off), the first phase again, a 10 min sleep | about 50 min | after every kernel, power, sleep or settings change |
| `full` | the battery2 matrix: idle in every profile at the four light steps, each workload in every profile at Off and Medium, the NFC pair, the first phase again | about 1 h 45 min | a release, or when the quick plan shows a change |
| `sleep` | two long sleeps of the product's own sleep with the Marker on its strip: its charger held on, then held off | about 8 h, overnight | after a sleep or wake change |
| `overnight` | thirteen 30 min sleeps on the owner's night stand, dark: the Bluetooth core closed asleep against awake, Wake on LAN on against off, the key light 0 against as found, as found at the start and the end (section "Overnight") | about 6 h 50 min | one unplugged night for the sleep questions |
| `--ab SWITCH` | one switch or setting, A B A B ... (next section) | from 30 min to 3 h, by the precision asked | a developer switch, or any two settings, against each other |

`tools/bench/battery/battbench.py plan tools/bench/battery/plans/quick.plan` prints a plan with its time and how many profile, light and app changes it makes.

## Plan files

One line per phase: `NAME PROFILE LIGHT WORKLOAD SETTLE MEASURE [options]`.

- PROFILE: `saver`, `balanced`, `performance` (set with `omarkable-display profile`).
- LIGHT: `off`, `low`, `medium`, `full` (0, 409, 1023 and 2047, the light panel's steps; set with `omarkable-status light-set`, then the exact raw level).
- WORKLOAD: `none` (idle on an empty workspace 9), `typing`, `epub`, `pdf`, `sleep`.
- SETTLE: seconds with the new settings and the workload already running before the measurement starts.
- MEASURE: seconds measured. With `max=S` it is the least: the phase stops once the 95 % interval of the mean (1.96 sd / sqrt n of the 2 s samples) is within `target_mw` (10 by default), at S at the latest (the battery2 lane's rule; in practice its phases ran to S).
- An awake phase: `nfc=off|on` blocks or unblocks the Marker charger's NFC chip (CTN730, its `nfc` rfkill switch) for the phase. `omarkable-marker.service` (the charging rule, which would move the switch) is stopped for the phase; the switch and the service are put back as found right after it, and by the end-of-run restore after a failure. The plans' pair `idle-balanced-off-nfc-off` and `idle-balanced-off-nfc-on` measures what the chip costs awake with the Marker docked; the record holds the switch at the phase's end and the Marker's `status` and `capacity` (a Marker that charged during `nfc-on` measures the charge, not the chip: note it with the summary).
- An epub or pdf phase: `period=S` turns a page every S seconds (2 to 600, 10 by default; 60 is a reader's pace).
- An awake phase: `lock=off` for a workload that expects the tablet to sleep while it runs (slumber). The runner holds its wake lock `omk-agent-battbench` everywhere else, and slumber's guard counts any agent's hold as a blocker, so for this phase it releases the lock, times the phase's end and its page turns with `CLOCK_BOOTTIME_ALARM` timers (they resume a suspended tablet) and takes the lock again as soon as the phase ends. The coulomb counter, read at the measure's start and end, brackets the suspends in between; the gauge log has no samples while the tablet sleeps (the summary flags the phase `lock-off`, not `gaps`). Such a phase measures a fixed MEASURE (no `max=`). The record says `wake_lock: released`, the suspend count at its end and any other `omk-agent-*` lock it found (one would keep the tablet awake and spoil the arm).
- A sleep: `pen=product|off|on` (the Marker's NFC charger during the sleep: as the product's rule decides (the reMarkable OS's, awake and asleep: on only while the docked Marker charges, from below "Charge the Marker when it is below" to 80 %, 30 min at most); held off; held on), `expect_mw=N` and `MEASURE auto`: long enough for `min_steps` (10) `charge_now` steps at the draw expected. One step is 5000 µAh of the 1S-equivalent count, 2.5 mAh of the pack, so 10 steps at 30 mW take about 6.7 h.

Lines starting with `@` hold for the whole run:

- `@min_battery PCT`: the runner refuses to start with the battery under PCT % (exit 3), and stops and puts everything back when it falls under it (checked before each phase and every 4 s of an awake phase).
- `@dark on`: the owner's night stand. Every phase must be at light 0 (the parser refuses one that is not); the runner sets the light only through its raw file (never `light-set`, which would save 0 as his level), reads it right after each sleep's wake and writes 0 again if the wake came back lit (the record's `light_at_wake`, the summary's flag `lit-at-wake`), ends with the light 0 while his saved level goes back as found (for his own next wake), and never switches the workspace.
- `@pair LABEL A1,A2 B1,B2`: the analysis reports B - A of each pair of phases (the Nth A with the Nth B), their mean and its 95 % interval (Student's t over the pairs, as an A/B run), in the summary's `pairs`. With two pairs the interval has one degree of freedom (t = 12.7): wide when the two pairs disagree, on purpose.

The plans keep the battery2 lane's phase names (`WORKLOAD-PROFILE-LIGHT`, the repeat `idle-saver-off-again`, the NFC pair with `-nfc-off` and `-nfc-on`), so any two runs compare by name. A sleep wakes at the PIN lock, so only idle phases and sleeps may follow one; the parser refuses anything else.

## Running it

From the repository on the computer, with the tablet awake, unlocked and unplugged:

```sh
tools/bench/battery/run.sh --plan quick --pdf ~/books/bench.pdf --no-wait   # add --wifi off the cable
tools/bench/battery/run.sh --status ID      # now and then; it prints the phase it is in
tools/bench/battery/run.sh --fetch ID       # once it says done or aborted
```

`run.sh` checks the plan, copies `runner.py`, `plan.py`, the plan and the books to `/tmp/omk-battbench/ID/` on the tablet and starts the runner detached (`systemd-run --unit omk-battbench-ID`), so a dropped SSH session cannot stop it. Without `--no-wait` it polls every 300 s (`--poll`) and fetches by itself. `--fetch` copies the raw data to `~/.local/state/omarkable/bench/battery/DATE-BUILD-PLAN/`, writes `summary.json` there and the same summary to `tools/bench/battery/results/DATE-BUILD-PLAN.json` (commit it), prints the table and removes the run's folder from the tablet. `--stop ID` ends a run early; the runner puts everything back first. `--wifi` uses the ssh config that holds the tablet's alias, found the way `device/omk-sync.sh --wifi` finds it (`--ssh-config FILE`, `OMK_SYNC_SSH_CONFIG`, or `git config omarkable.sshConfig FILE` once per clone), and the `IP=` line of `~/.config/omarkable/wake.conf` (or `--wifi IP`).

Books: the EPUB workload reads the tablet's own starter book (`/usr/local/share/omarkable/books/Pride and Prejudice - Jane Austen.epub`, Standard Ebooks) unless `--epub FILE` is given; the PDF workload needs `--pdf FILE` (the 2026-12-30 baseline paged a 144-page Internet Archive scan, sha256 814c62fe...). Both go to the tablet as `bench.epub` and `bench.pdf`; only their hash and size reach the summary. Use the same books for runs you want to compare; `compare` warns when the hashes differ.

`--osk-shown`: the on-screen keyboard is up; the runner hides it for the run (so the apps get the whole screen) and shows it again at the end. Without it the keyboard is left alone.

## A/B runs: one switch against another

```sh
python3 tools/bench/battery/battbench.py size --target-mw 20 --minutes 5     # how many cycles for +-20 mW
tools/bench/battery/run.sh --ab draw-once --workload typing --minutes 5 --cycles 18 --no-wait [--wifi]
tools/bench/battery/run.sh --fetch ID      # the verdict with its interval
```

`--ab SWITCH` runs one comparison instead of a plan:

- SWITCH: a developer switch by its name (`draw-once`, `flash-on-view`, `color-ink-final`, `direct-ink`, `slumber`; `omarkable-display feature list`) or `feature:NAME`: A is off, B is on, set with `omarkable-display feature off|on NAME`. `profile:X,Y` and `light:X,Y` compare two power profiles or two light steps. `display:KEY:X,Y` compares two values of any other `omarkable-display KEY VALUE` setting whose value `omarkable-display status` reports (for example `display:wake-net:off,on`); the run refuses a KEY it cannot read back, because it could not put it back.
- `--workload none|typing|epub|pdf` runs the whole time (the app opens once and stays open across the arms); `--profile` and `--light` (default Balanced, Off) hold everything else still. `--period S` sets the seconds between page turns (epub, pdf; 10 by default).
- `--ab slumber`: the B arm (slumber on) runs with `lock=off` (the plan's option above), the A arm holds the lock as usual, so B can slumber between the page turns while A stays awake. Read at a reader's pace, with nothing else holding the tablet awake: no other agent's `omk-agent-*` lock, and `--no-wait` (the poll's SSH session is a slumber blocker too; fetch afterwards):

  ```sh
  tools/bench/battery/run.sh --ab slumber --workload epub --period 60 --profile saver --minutes 5 --cycles 6 --no-wait
  ```
- The schedule: cycles of A then B, each arm `--minutes` measured after a 30 s settle that starts with the toggle (a refresh or a radio reconnect the toggle causes falls into the settle), so A B A B ... Each arm is measured by the coulomb counter's delta.
- The statistics: the difference B - A of each cycle; their mean, and its 95 % interval from their spread (Student's t with cycles - 1 degrees of freedom). The verdict: `better` (B draws less: the whole interval below 0), `worse` (above 0) or `same within noise` (the interval holds 0), always printed with the interval, so `same within noise +-20 mW` says how small a difference was ruled out. The summary also gives the run's own K (from the spread of the pairs: var(B - A) = 2 K / T), the cycles a +-20 mW run would need at that K, the median key or page-turn latency per arm (a switch may trade power for speed), and the slow drift of the A arm with the bias it puts on each pair (a warning when it is over a third of the interval).
- Restore: the switch's value is read before the first arm and put back as found at the end, after a failure and on a signal, like everything else the runner changes; `meta.json` has it under `ab.found` and the restore step in `restored`.

How long a comparison takes (K = 230,000 mW² s; `battbench.py size --target-mw D --minutes N --k K` for another K; the run's time adds the 30 s settles, and for typing the latency probe of about 35 s after each arm):

| +- on B - A (95 %) | 2 + 2 min arms | 5 + 5 min arms | minimum, sd known (z) |
| --- | --- | --- | --- |
| 100 mW | 4 cycles, about 20 min | 3 cycles, about 33 min | 3 min a side |
| 50 mW | 9 cycles, about 45 min | 5 cycles, about 55 min | 12 min a side |
| 30 mW | 19 cycles, about 1 h 35 min | 10 cycles, about 1 h 50 min | 33 min a side |
| 20 mW | 40 cycles, about 3 h 20 min | 18 cycles, about 3 h 20 min | 74 min a side (15 cycles of 5 + 5) |
| 10 mW | 151 cycles, about 12 h 35 min | 62 cycles, about 11 h 20 min | 4 h 55 min a side |

The cycle counts use Student's t, which the verdict uses; the z column is the textbook minimum with the spread known in advance. Shorter arms waste less of the run on settles only when the settle is short against them; 5 min arms are the default.

Which to use when:

- After a kernel, power, sleep or settings change: the quick plan, compared with the last baseline (differences under about 0.2 W read as `same` between two runs: it guards against regressions, it does not measure small effects).
- A release, or a quick plan that shows a change: the full plan.
- A developer switch (each one is measured alone against the baseline, the owner's rule) or two settings: an A/B run. +-50 mW (about 1 h) is enough to see a switch that costs a visible share of the idle draw; +-20 mW (about 3 h 20 min) for one that should cost nothing. An effect under about 20 mW is cheaper in a sleep: two sleeps (A, then B) of 20 min or more, each measured by the counter to the gauge's offset floor.
- The sleep draw: the sleep plan (or two sleeps in a plan of your own), measured by the counter.

## What the runner does on the tablet

`runner.py run PLAN --out DIR` (root, the tablet's python3):

1. Refuses to start when a charger is online (exit 3, `state` says so): on the cable the gauge measures the charge, not the draw.
2. Records what it finds: the profile, the light and the user's saved light level, the focused workspace and window, the open windows, Wake on LAN, auto-sleep, the lock; and a snapshot in `meta.json`: the build (`/usr/local/share/omarkable/VERSION`), the kernel and the kernel pin, the git sha the computer sent, battery percent, charge, `charge_full`, voltage and temperature, the Marker (`nfc-marker-battery` online, status, capacity, and its charger's `nfc` rfkill), Wi-Fi (rfkill, connected yes or no, power save; never the network's name), Bluetooth rfkill, the keyboard backlight. The same snapshot again at the end.
3. Holds the kernel wake lock `omk-agent-battbench` while awake (except in a `lock=off` phase and a sleep), starts the gauge logger, goes to workspace 9.
4. Per phase: the profile (only when it changes), the light, the app (opened on workspace 9 when the workload changes, closed by its own window close; omawrite saves first). It settles, measures, and writes one JSON line per phase to `phases.jsonl` (the battery2 lane's format: times, actions, the frame runs after each key, the panel bridge's update counters).
   - typing: omawrite on a scratch file, a fixed lowercase sentence at 5 keys a second and ENTER after each sentence, from a uinput keyboard named `omk-agent-battbench` (sway gives it the Type Folio's layout). After the phase, outside its energy, 5 single keys each after a quiet panel: the key latency.
   - epub, pdf: KOReader with its own config folder (seeded with copies of the user's `settings.reader.lua`, `defaults.custom.lua` and `settings/statistics.sqlite3`, so it renders with his defaults and his settings, history and reading positions are never touched), PAGEDOWN every 10 s (`period=S`, `--period S`), each turn after up to 3 s of waiting for a quiet panel. The turns are on a grid timed by a `CLOCK_BOOTTIME_ALARM` timerfd watched with `EPOLLWAKEUP`: a turn comes on time also while the tablet slumbers (the alarm resumes it, and the timer's wakeup source holds it awake through the turn and its frame times); a turn that ran past the next slot skips to the slot after it, and each turn records how late it came (`late_s`).
   - Speed: the LCDIF frame interrupts in `/proc/interrupts`, polled every 10 ms after each key; runs of frames split at gaps over 0.15 s. First frame = the time to the first frame; busy = the end of the first run for a page turn (the update's waveform), of the last run for a typed key.
   - sleep: the product's own `omarkable-display sleep SECS` (the lock, the sleep page, light off, Wake on LAN per his setting, the Marker's charger per its Settings, the RTC wakes it after SECS). The RTC's wake is a dark wake: the Sleeping page stays up, the light stays off and no lock screen is drawn; the runner's wake lock keeps it awake for the readings and the next sleep starts from there. The record's `page_at_wake` is the page the wake left up (`sleeping`, or `lock` and the flag `lock-at-wake`). The wake lock is dropped first (an agent's hold would arm Wake on LAN by itself). `pen=off` blocks the charger's `nfc` rfkill before the sleep and unblocks it after the wake; `pen=on` runs a watcher that puts it back to 0 as soon as the sleep's guard blocks it, before the kernel suspends. The product's dark charge checks (an RTC wake every 300 s while the Marker charges) show as extra suspends (`stray-wakes`). After the wake: the journal's `PM: suspend entry` and `exit` times and the wake reasons into the record.
5. Before each phase it puts the phase's profile on and notes Bluetooth's switches; after the phase it puts them back as they were, so each segment starts with Bluetooth as found. Before a Wake-on-LAN sleep, when Wi-Fi was connected at the start, it waits up to 90 s for the link (after a `wakenet=off` sleep both radio drivers come back and re-associate; Wake on LAN arms only with the link): the record's `wifi_link`, the flag `no-wifi-link` when it never came.
6. Every 4 s during a workload it looks for the PIN lock and a charger. The PIN lock during a workload stops the run (`aborted: the PIN lock came up during a workload`): keys typed into the lock would be PIN attempts. The typing never sends ENTER without looking first. A charger plugged in stops the run too.
7. At the end, on any failure and on SIGTERM, SIGINT or SIGHUP: closes its own windows only (his KOReader or terminal stay), puts back the profile, the exact raw light level and the saved level file (or its absence), the Marker charger's switch, the workspace and the focused window, drops its wake lock, removes its scratch files, records the end snapshot and what it restored, and writes `done` or `aborted: REASON` to `state`. After a sleep the PIN lock is up under the Sleeping page; the runner leaves it there (`left_locked` in `meta.json`), and once its wake lock is gone the tablet sleeps again about 30 s later, still showing Sleeping, until his own wake. `meta.json`'s `end_check` (also in the summary) is what the run left: the light and his saved level, any developer hook file, `omk_sleep_closed`, the Bluetooth switches, Wake on LAN, the switch `bt-sleep-closed`, agent wake locks, the lock screen.

## The analysis

`battbench.py analyze RAWDIR [--json OUT] [--pack-wh WH]` prints the table and writes the summary. Per phase:

- `mW`: the coulomb counter's delta over the phase (`by` = `qhql`); without the counter, the mean of the 2 s samples between the phase's start and end (`by` = `samples`). With the counter the samples' mean stays in the summary as `mW_samples` with its interval `ci95_samples_mW`.
- `+-95%`: half-width of the 95 % interval. By the counter: from its 30 s block means (Student's t), or 1.96 sqrt(K / T) with fewer than three blocks (section Precision). By the samples: the larger of the plain one (1.96 sd / sqrt n) and the one from 30 s batch means (Student's t), because samples 2 s apart are not independent and the draw comes in slow waves. The battery2 lane's own tables used the plain one.
- `h@100%`: hours from a full battery at that draw: the pack's energy over the mean. The energy comes from the gauge: `charge_full` (1S-equivalent µAh, docs/hardware.md) x 3.8 V, about 21.0 Wh in December 2026; without it, the rated 21.6 Wh. The source is in the summary (`pack_wh_source`).
- `mJ/event`: mean mW x measured seconds / keystrokes or page turns; `extra mJ`: the same over the idle phase of the same profile and light in the same run (what the action costs; a faster profile wins only if this is lower).
- `lat ms`: median first frame / busy after a key or page turn, from keys sent after a quiet panel.
- Sleeps: the drop of the coulomb counter (`by` = `qhql`; else of `charge_now`, with `capacity_hires` and `charge_now` as checks) between the last sample before each suspend entry and the first after its exit (the logger is frozen while asleep), less the awake seconds inside that window at the current read around it, over the hours asleep, x the mean voltage. `floor` is the gauge's offset, one Current LSB x the voltage (about 6 mW). `charge_now` and `charge_counter` are 1S-equivalent: pack mAh = µAh / 2 / 1000 (the driver doubles them; docs/hardware.md). By `charge_now` the interval is one step either way over the time asleep; by the counter it is the offset floor. Standby days = pack energy / sleep draw / 24.

Flags:

| Flag | Meaning |
| --- | --- |
| `noisy` | the 95 % half-width is over 10 % of the mean |
| `charger-online` | a charger was online during the phase: the phase is void |
| `light-moved` | the light read something else than the plan's step during the phase |
| `gaps` | fewer than 80 % of the samples expected (the logger stalled) |
| `locked` | the PIN lock was up at the start or the end of the phase |
| `few-events` | a workload sent fewer than half the keys or page turns it should have |
| `few-gauge-steps` | a sleep measured by `charge_now` (no counter) moved it fewer than `min_steps` steps: the figure is rough; `upper_bound_mW` is one step more |
| `near-offset-floor` | a sleep measured by the counter under three times the gauge's offset floor: below about 18 mW the offset may be a large part of it |
| `stray-wakes` | the sleep was more than one suspend (a wake in between; the figure sums the suspends) |
| `pen-switch-never-blocked` | a `pen=on` sleep in which the guard never blocked the charger (on a charger, or a build without the guard) |
| `no-suspend-found` | the journal had no suspend entry and exit for the sleep |
| `no-wifi-link` | a Wake-on-LAN sleep that started without the Wi-Fi link (it measured no Wake on LAN) |
| `lit-at-wake` | the front light read something else than 0 right after the sleep's wake (a dark run wrote 0 again) |
| `lock-at-wake` | the sleep's wake drew the lock screen instead of keeping the Sleeping page (an older display daemon, or the owner's wake) |

The run's drift: when the plan repeats a phase at the end (`NAME-again`), the difference between the two is printed. It shows how far the same setting moves within one run (battery percent, temperature, background work); in the drain lane's run the same idle state read 1613 and then 1246 mW.

`battbench.py import-legacy RAWDIR --label L` reads a run of the lanes' own scripts (`log.txt` with `phases.txt` markers, or `gauge.log` with `phases.jsonl`) without a `meta.json`.

## Comparing two runs

```sh
python3 tools/bench/battery/battbench.py compare tools/bench/battery/results/BASELINE.json tools/bench/battery/results/NEW.json
```

Per phase in both runs: B - A in mW and percent, and a mark. A difference counts as `better` (less power) or `worse` only when it is larger than both runs' 95 % intervals combined (the square root of the sum of their squares) and larger than the bigger drift of the two runs; anything inside is `same`. The baseline in `results/` (the battery2 lane's run, 2026-12-30, build v1.0.1045-6e8af50, all 35 phases) was measured by the samples; later runs are measured by the counter, with tighter intervals, so a compare against it is limited by the baseline's own intervals. A sleep with too few gauge steps in either run gets a `?`. The latency columns show the median first frame of both runs.

## Controls

Keep these the same between runs you compare, and note any difference in the commit of the summary:

- Unplugged: the runner refuses otherwise and stops when a charger appears.
- The front light: the plan sets it; nothing else should touch it (the bar's slider, the keys).
- Wi-Fi: connected as normally used, its power save per profile; no SSH, ping or screen use during a run beyond `run.sh --status` now and then (each poll is a short burst of radio and CPU).
- The Marker docked (or not) the same way, and its charge state: a charging Marker draws through the tablet's NFC charger while awake (0.3 to 0.46 W in docs/hardware.md section 8.3). Since the penstock lane the charger is off awake unless the Marker charges (the reMarkable OS's rule, `omarkable-marker.service`).
- The Type Folio attached or not; Bluetooth as found.
- Temperature: room temperature, not in the sun or on a warm laptop; the gauge's temperature is in `meta.json` and per sample.
- Battery percent: start above about 40 %, so the voltage curve and the gauge's model are in the same region.
- The same books, the same plan, the same build of the bench (the summary records the repository's git sha).

## Wi-Fi power save asleep (plan `wifips`)

What it settles: the cost of Wi-Fi power save off during a Wake-on-LAN sleep. On 2026-12-30 upstream Omarchy's charger rule left it off through an 8.6 h sleep (about 0.49 W asleep, against 89 mW for a sleep with it on the night before; docs/hardware.md, section 7, "Power save asleep with Wake on LAN"). Since lane psfix the sleep helper sets it on for every Wake-on-LAN sleep, so the off arm needs the helper's developer file (`/run/omarkable/dev-wifi-ps-sleep`, written by the runner for the phase and removed after it and by its restore).

Runbook (an unplugged session of about 1 h 25 min; the tablet is not usable meanwhile):

1. On the tablet, before: Settings > Network > Wake on LAN: On (the forcing runs only while the radio stays associated), the Marker off its charger strip (`pen=off` holds its charger off anyway), the tablet unplugged and at least 30 % charged, no agent session open. Read the build (`cat /usr/local/share/omarkable/VERSION`): it must contain lane psfix (`grep -c wifi_ps_sleep_on /usr/local/share/omarkable/bin/omarkable-settings-root` prints a number above 0).
2. From the computer: `tools/bench/battery/run.sh --plan wifips --no-wait --wifi` (the cable must be out: the runner refuses a plugged-in tablet). Note the run ID it prints.
3. Wait. The phases: 90 to 150 s idle (Balanced, light off), then a 40 min sleep with power save on, then a 40 min sleep with power save off; the RTC wakes each (`omarkable-display sleep 2400`). Do not wake it by hand: a power key press ends the sleep early and the phase measures less than 40 min.
4. `tools/bench/battery/run.sh --fetch ID` once `--status ID` says done (wake it first with `tools/wake-tablet.sh --wait 30` if it went back to sleep).
5. Read each sleep's draw from the summary (`sleep-wifips-on`, `sleep-wifips-off`: mW from the coulomb counter across the suspends) and check the display log (`/var/lib/omarkable/state/logs/user/display.log`): each sleep's JSON has `"wifi_ps"` with `"sleep": {"wlan0": "on"}` and `"off"` in turn, and `wake-net armed`. The on arm expects about 90 mW and the off arm 0.3 to 0.5 W. At 90 mW a 40 min sleep is about 3 `charge_now` steps, so the on arm rests on the coulomb counter (QH:QL), not the steps.
6. Afterwards: Settings > Power still shows his profile, `iw dev wlan0 get power_save` reads on (Balanced, Saver), and `/run/omarkable/dev-wifi-ps-sleep` is gone.
7. Put the two numbers and their difference into docs/hardware.md, section 7, "Power save asleep with Wake on LAN" (replace the ESTIMATE).

A third sleep worth one more night: plugged in at the start with power save on, unplugged mid-sleep (last night's other difference: the charger's detach is handled only at the wake).

## Sleep gap (plan `sleepgap`)

What it settles: where the 89 mW sleep goes (claude research SLEEPGAP.md). Six 40 min sleeps, interleaved so temperature and gauge drift cancel: as found, `bt=up` (Bluetooth unblocked and powered on for the sleep so the IW612's Bluetooth core can sleep), `wakenet=off` (Wake on LAN not armed for that sleep: both radio drivers out, stock's state), `kblight=0` (the folio's key light 0), as found, `bt=up`. Each option is a developer file the runner writes for its sleep and removes after it and in its restore (docs/development.md, "Key light off for a sleep and the sleep gap hooks"). Reading: as found minus `bt=up` = the Bluetooth core awake; `bt=up` minus `wakenet=off` = Wake on LAN with Bluetooth asleep; `wakenet=off` = our floor plus the folio (above about 40 mW the rest is outside the radios: the next arm is the folio detached); `kblight=0` needs a second pair for a step of a few mW (the gauge's offset, 0.78 mA, is about 6 mW).

Runbook (an unplugged session of about 4 h 20 min; the tablet is not usable meanwhile):

1. On the tablet, before: Saver (Bluetooth soft-blocked, as in the 89 mW sleep), Settings > Network > Wake on LAN: On, the Marker off its charger strip, the Type Folio attached with its key light as he uses it, the tablet unplugged and at least 50 % charged, no agent session open. The build must have lane sleepgap2 (`grep -c bt_sleep_up /usr/local/share/omarkable/bin/omarkable-settings-root` prints a number above 0).
2. From the computer: `tools/bench/battery/run.sh --plan sleepgap --no-wait --wifi`. Note the run ID.
3. Wait; the RTC wakes each sleep. Do not wake it by hand.
4. `tools/bench/battery/run.sh --fetch ID` once `--status ID` says done.
5. Each sleep's record has `bt`, `wakenet`, `kblight` and `bt_ps` (btnxpuart's `ps_state` lines from the kernel log during it: with `bt=up` the core's sleep should show there). The display log has, per sleep, `wake-net armed` or `wake-net not armed for this sleep ... says off`, `key light off (was N, bench file dev-kblight-sleep)` and the helper's answer with `"bt_sleep": {"want": "up", "done": "powered on", ...}`.
6. Afterwards: `ls /run/omarkable/dev-*-sleep` lists nothing, `rfkill` shows Bluetooth as he had it, Wake on LAN still On, the key light at his level.
7. Put the numbers into docs/hardware.md, section 7, and SLEEPGAP.md's table (replace the ESTIMATEs); `kblight-sleep-off` and a kernel fix for the closed controller (SLEEPGAP.md C1) go to the owner with them.

## Bluetooth core asleep while closed (plan `btclosed`)

What it settles: what the IW612's Bluetooth core costs through a sleep while Bluetooth is blocked, awake (btnxpuart's `omk_sleep_closed` N, every kernel before omk9) against asleep (Y, kernel patch 0012). Four 40 min sleeps, interleaved: `btclosed=0`, `btclosed=1`, `btclosed=0`, `btclosed=1`. For each phase the runner writes the parameter, then powers the blocked controller on and off once (unblock, `btmgmt power on`, block again) so the core follows the value, and records what it did in the phase's `bt_closed` (`cycle`, `back`, and the driver's `ps` lines: `Entering ps_state = 0x01 (closed)` with 1). The value found goes back after each phase and in the restore. Reading: `btclosed=0` minus `btclosed=1` = the closed core awake (SLEEPGAP.md row 1, expected 20 to 35 mW). The product switch is `bt-sleep-closed` (docs/development.md); the plan does not use it.

Runbook (an unplugged session of about 2 h 50 min; the tablet is not usable meanwhile):

1. On the tablet, before: omarkable kernel omk9 (`cat /sys/module/btnxpuart/parameters/omk_sleep_closed` prints N or Y; the runner refuses a plan with `btclosed=` on a kernel without it), Saver (Bluetooth soft-blocked, as he has it), Settings > Network > Wake on LAN: On, the Marker off its charger strip, the Type Folio attached, the tablet unplugged and at least 50 % charged, no agent session open.
2. From the computer: `tools/bench/battery/run.sh --plan btclosed --no-wait --wifi`. Note the run ID.
3. Wait; the RTC wakes each sleep. Do not wake it by hand.
4. `tools/bench/battery/run.sh --fetch ID` once `--status ID` says done.
5. Each sleep's record has `btclosed`, `bt_closed` and `bt_ps` (the `ps_state` lines during the sleep: none with 0, as on omk8). A `Not sleeping while closed (...)` line in `bt_closed.ps` means the driver's conditions were not met: that arm measured an awake core.
6. Afterwards: the parameter reads as found, `rfkill` shows Bluetooth blocked as he had it, Wake on LAN still On.
7. Put the numbers into docs/hardware.md, section 7, and SLEEPGAP.md's table; the switch's default goes to the owner with them.

## Overnight (plan `overnight`)

What it settles, in one unplugged night on the owner's night stand, the most valuable first: (1) `btclosed` 1 against 0 (the closed Bluetooth core asleep, omk9's patch 0012), (2) Wake on LAN armed against not (`wakenet=off`), (3) the key light 0 against as found, (4) as found at the start and the end (the night's drift). Thirteen 30 min sleeps, each comparison interleaved; the btclosed block runs 1 0 1 0 so that its last power cycle leaves the core awake while closed, as found, for every later sleep. Saver, light 0, the Marker's charger held off, Wake on LAN and Bluetooth as he has them. `@dark on`, `@min_battery 20` and four `@pair` lines (section "Plan files").

Runbook (about 6 h 50 min of plan, so a start at 23:00 ends near 05:50 and at 06:30 at the latest; the tablet is not usable meanwhile):

1. Before: omarkable kernel omk9 (`cat /sys/module/btnxpuart/parameters/omk_sleep_closed` prints N or Y), a build with this runner's plan support (the runner is copied from the computer, so only the product's hooks matter: lane sleepgap2's `bt_sleep_up`, lane btclosed's switch), Wake on LAN On, Bluetooth as he has it (blocked), the Marker off its charger strip, the Type Folio attached, the tablet unplugged and at least 50 % charged (the run uses about 5 %), no agent session open.
2. From the computer: `tools/bench/battery/run.sh --plan overnight --no-wait --wifi`. Note the run ID. It refuses a plugged-in tablet, a battery under 20 % and a kernel without `omk_sleep_closed`.
3. Nothing in the night: no `--status`, no ping, no SSH (each packet can wake it and split a sleep). The RTC ends each sleep; the light stays 0 and the page keeps saying Sleeping, no lock screen is drawn (an agent's test alarm is not the owner's wake: a dark wake; the runner writes 0 again after any wake that came back lit, and flags a wake that drew the lock, `lock-at-wake`).
4. In the morning: `tools/bench/battery/run.sh --fetch ID --wifi` (wake it first with `tools/wake-tablet.sh --wait 30` if it went back to sleep). The summary's `sleeps` has mW per segment, `pairs` the four deltas with their intervals, `run.end_check` what the run left.
5. A charger plugged in or the battery under 20 % stops the run at the next check (at the latest at the end of the sleep it happened in) and puts everything back; the segments done so far keep their figures and `pairs` names the missing ones.

## Pitfalls

- A run on the USB cable measures the charger, not the battery: every earlier figure taken that way (docs/hardware.md section 8) is the input power, not the draw.
- The PIN lock: an earlier lane put the lock up by starting a sleep and could not run the workloads afterwards. Start a plan with workloads unlocked; a sleep goes last.
- One idle phase is not a figure: background work (a sync, an update check, the indexer) moves the idle draw by about 0.2 W; compare like with like and look at the drift.
- `charge_now` moves in 2.5 mAh steps of the pack: a short sleep at tens of mW moves it once or not at all. Size sleeps with `auto` and `expect_mw`.
- A stray wake (for example `hs_wakeup_reason = NON-MASKABLE EVENT` from the Wi-Fi firmware) splits a sleep; the analysis sums the suspends and flags it.
- The gauge's own `power_avg` (720 s) and `current_avg` (5.6 s) do not remove the 2 s samples' noise; the bench uses the coulomb counter, and `current_now` per sample where there is none.
- Two phases of the same setting in one run differ by the tablet's own variation (the drift line, section Precision); a small effect needs an A/B run, not two phases of a plan.
- `i2c-dev`: the counter is read through `/dev/i2c-1` beside the kernel's gauge driver (word reads only). `meta.json` says `counter: qhql`, or `none` when it could not be read; such a run falls back to the samples, as the battery2 baseline does. `runner.py check` on the tablet prints a counter reading.
- KOReader keeps its state per config folder: the runner gives it a scratch one, so the reading position, and with it the page-turn cost, starts at the same place each run only when the book and the seeded settings are the same.

## After a change

1. Merge the change and deploy it (`device/omk-sync.sh`, dry run first).
2. Run the quick plan (agents: hold the tablet lock for the start and the fetch only; the run itself needs no session).
3. `--fetch`, then compare with the last baseline of the same plan in `tools/bench/battery/results/` (or with the battery2 baseline for the phases they share) and commit the summary with a line on what changed.
4. A `worse` mark on a phase that the change touches is a regression until shown otherwise; run the full plan (or the sleep plan for a sleep change) before deciding.
