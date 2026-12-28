# The memory bus (busfreq) in full mode

The measurements behind docs/hardware.md section 8.3 (Memory clock) and omarkable-kernel's docs/testing.md section 6. Everything runs on the tablet, as root, in full mode, against the live session; the results of 2026-12-25 are in those sections.

| File | What it does |
| --- | --- |
| `verify.sh LABEL` | the checks after a kernel change: the kernel and its boot acknowledgement, the slot's kernel choice, busfreq (mode, `holders`, the input boost), one full refresh through the panel bridge (its counters and the LCDIF frames), the input devices and their handlers, one key injected into the Type Folio's node, Wi-Fi, USB networking, kernel warnings |
| `latency.sh LABEL` | key-to-screencopy latency for keys injected into the real Type Folio node (a kernel input handler sees them, as with a person typing), 12 keys 8 s apart, with the bus forced High and with the bus scaling; records the DRAM rail at each key (950000 uV High, 800000 uV Low) |
| `prof.sh LABEL usb-on\|usb-off\|usb-free` | `tools/hw-probe/power-sample.sh` 120 s per power profile (balanced, saver, performance; 30 s to settle) with the bus state before and after each window: the USB link up, the USB data role off (the bus scales as on battery), or the link up with `ci_hdrc_imx.busfreq_high=N` |
| `ab.sh LABEL` | the bus alone: USB data off, balanced profile, the bus forced High (`busfreq/enable` 0) and scaling (1) in turn, 120 s each, twice |
| `suspend.sh LABEL` | one deep suspend through omarkable's own sleep helper, woken by the RTC after 60 s; drops the agents' wake lock for the test and re-arms it afterwards |

Copy the scripts, `tools/hw-probe/power-sample.sh` and the latency probe from `tools/bench/gpu/` (`omk-sc-latency`, built as that README says) into one folder on the tablet and run them from there; each writes its log next to itself. `latency.sh`, `ab.sh`, `prof.sh usb-off` and `suspend.sh` switch the USB data link off for a while, so start them detached (`systemd-run --unit=omk-bench --collect bash DIR/latency.sh LABEL`) and reach the tablet over Wi-Fi meanwhile (`ssh -o HostName=<its Wi-Fi address> omk-full`).

Three traps the 2026-12-25 runs hit:

- With a USB cable to a computer the USB controller holds the bus at 3000 MT/s, so any reading over the cable shows the bus High whatever the drivers do. Read the idle state with the data role off (`echo none > /sys/class/usb_role/ci_hdrc.0-role-switch/role`), or with `busfreq_high=N`.
- A restart can start a top-up charge although the battery reads 100 %: the charger input then includes several hundred mW going into the battery. Compare power only while the battery current (`max1726x_battery/current_now`) stays within a few mA of zero.
- `suspend.sh` drops the agents' wake lock for about three minutes. The session's auto-sleep fires ten minutes after the last input and, with the lock gone, would suspend without the RTC alarm (the tablet then waits for the power key): start it soon after an input, or with auto-sleep off. Each run slept twice for 60 s, both woken by the RTC; the omk1 kernel did the same at 05:09 that night, so it comes from the sleep path, not from the omk2 changes.
