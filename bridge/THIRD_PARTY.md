# Third-party code and material in `bridge/`

## Vendored source

| Path | Upstream | Commit | License | Used for |
| --- | --- | --- | --- | --- |
| `third_party/quill/` (`quill.h`, `quill_c.cpp`, `vendor_probe.cpp`, `vendor_probe.h`, `clip_rect.h`, `LICENSE`) | [MaximeRivest/quill](https://github.com/MaximeRivest/quill) | `39262ee0bef69915e3ead3ac218d5973916f422a` | MIT, Copyright (c) 2026 Maxime Rivest | Reference copy, unmodified. `src/engine.c` is a C rewrite of its approach (capturing the engine's framebuffer by interposing the `QImage` external-buffer constructors, then calling `EPFramebuffer::swapBuffers`) without Qt headers. Not compiled. |

## Ideas and measurements used (no code copied)

| Source | License | What we took |
| --- | --- | --- |
| [MaximeRivest/rmpp-display-notes](https://github.com/MaximeRivest/rmpp-display-notes) (`DISPLAY-STACK.md`, `probes/region_sync_probe.cpp`) | MIT, Copyright (c) 2026 Maxime Rivest | Screen-mode numbering, update flag 0x01, the exported `EPFramebufferSwtcon::sync()` and `temperature()` symbols, measured waveform timings used to judge our own `sync()` results. |
| [MaximeRivest/android-on-remarkable-paper-pro](https://github.com/MaximeRivest/android-on-remarkable-paper-pro) (`einkbridge`) | MIT, Copyright (c) 2026 Maxime Rivest | The design: a wlr-screencopy client pushing damaged regions to the engine with ordered dithering. Its source is not published in that repository; `src/main.c` and `src/wl.c` are new code. |
| [wlr-protocols](https://gitlab.freedesktop.org/wlroots/wlr-protocols) `wlr-screencopy-unstable-v1.xml`, [Wayland](https://gitlab.freedesktop.org/wayland/wayland) core protocol | MIT-style (protocol XML notices) | Message layouts and opcodes implemented by hand in `src/wl.c`. |

`asivery/epfb-re` (GPLv3) was not consulted, to keep this directory MIT.

## Not in this repository

reMarkable's display engine `libqsgepaper.so`, its Qt build, the waveform files (`*.eink`, `ct33_*.bin`, `colortable_*.bin`) and the FPGA bitstream are proprietary. The bridge loads the engine from the user's own tablet at run time (`dlopen`); `device/collect-vendor.sh` copies it with its library closure into `/home/root/omarkable/vendor/` on the tablet for full mode. None of these files are built against, committed or shipped.
