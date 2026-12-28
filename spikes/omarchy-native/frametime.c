// SPDX-License-Identifier: MIT
// frametime: a full-screen Wayland client that redraws every pixel each frame and reports how
// long the compositor takes to turn frames around. Each frame: fill the whole shm buffer with a
// new solid value (timed separately as "fill"), attach, damage the whole buffer, commit, and wait
// for the frame callback. The interval between callbacks is the end-to-end frame time for a
// full-screen redraw: the compositor's composite of the damaged output plus its present, capped
// below by the output's refresh (16.7 ms at 60 Hz).
//
//   frametime [frames] [warmup] [scale]   default 300 frames after 30 warm-up frames, scale 1;
//   scale 2 on a scale-2 output draws a buffer of the output's full physical size
//   frametime N W S BOX   redraw and damage only a BOX x BOX/4 pixel rectangle per frame (a few
//                         characters of typing) instead of the whole buffer
//
// Build: wayland-scanner client-header/private-code from xdg-shell.xml, then
//   cc -O2 -o frametime frametime.c xdg-shell-protocol.c -lwayland-client
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>
#include "xdg-shell-client-protocol.h"

static struct wl_compositor *compositor;
static struct wl_shm *shm;
static struct xdg_wm_base *wm_base;
static int width, height, bw, bh, configured, closed, frame_done;   // bw x bh: the buffers, fixed

struct buf { struct wl_buffer *wl; uint32_t *px; int busy; };

static double now_ms(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1e3 + t.tv_nsec / 1e6;
}

static void ping(void *d, struct xdg_wm_base *b, uint32_t serial) { (void)d; xdg_wm_base_pong(b, serial); }
static const struct xdg_wm_base_listener wm_listener = { ping };

static void reg_global(void *d, struct wl_registry *r, uint32_t name, const char *iface, uint32_t v) {
  (void)d; (void)v;
  if (!strcmp(iface, wl_compositor_interface.name)) compositor = wl_registry_bind(r, name, &wl_compositor_interface, 4);
  else if (!strcmp(iface, wl_shm_interface.name)) shm = wl_registry_bind(r, name, &wl_shm_interface, 1);
  else if (!strcmp(iface, xdg_wm_base_interface.name)) {
    wm_base = wl_registry_bind(r, name, &xdg_wm_base_interface, 1);
    xdg_wm_base_add_listener(wm_base, &wm_listener, NULL);
  }
}
static void reg_remove(void *d, struct wl_registry *r, uint32_t n) { (void)d; (void)r; (void)n; }
static const struct wl_registry_listener reg_listener = { reg_global, reg_remove };

static void xs_configure(void *d, struct xdg_surface *s, uint32_t serial) {
  (void)d; xdg_surface_ack_configure(s, serial); configured = 1;
}
static const struct xdg_surface_listener xs_listener = { xs_configure };

static void tl_configure(void *d, struct xdg_toplevel *t, int32_t w, int32_t h, struct wl_array *st) {
  (void)d; (void)t; (void)st;
  if (w > 0 && h > 0) { width = w; height = h; }
}
static void tl_close(void *d, struct xdg_toplevel *t) { (void)d; (void)t; closed = 1; }
static void tl_bounds(void *d, struct xdg_toplevel *t, int32_t w, int32_t h) { (void)d; (void)t; (void)w; (void)h; }
static void tl_caps(void *d, struct xdg_toplevel *t, struct wl_array *c) { (void)d; (void)t; (void)c; }
static const struct xdg_toplevel_listener tl_listener = { tl_configure, tl_close, tl_bounds, tl_caps };

static void buf_release(void *d, struct wl_buffer *b) { (void)b; ((struct buf *)d)->busy = 0; }
static const struct wl_buffer_listener buf_listener = { buf_release };

static void frame_cb(void *d, struct wl_callback *cb, uint32_t t) { (void)d; (void)t; wl_callback_destroy(cb); frame_done = 1; }
static const struct wl_callback_listener frame_listener = { frame_cb };

static int make_buf(struct buf *b) {
  int stride = bw * 4, size = stride * bh;
  int fd = memfd_create("frametime", MFD_CLOEXEC);
  if (fd < 0 || ftruncate(fd, size) < 0) return -1;
  b->px = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  if (b->px == MAP_FAILED) return -1;
  struct wl_shm_pool *pool = wl_shm_create_pool(shm, fd, size);
  b->wl = wl_shm_pool_create_buffer(pool, 0, bw, bh, stride, WL_SHM_FORMAT_XRGB8888);
  wl_buffer_add_listener(b->wl, &buf_listener, b);
  wl_shm_pool_destroy(pool);
  close(fd);
  b->busy = 0;
  return 0;
}

static int cmp_d(const void *a, const void *b) {
  double x = *(const double *)a, y = *(const double *)b;
  return x < y ? -1 : x > y;
}

int main(int argc, char **argv) {
  int frames = argc > 1 ? atoi(argv[1]) : 300, warmup = argc > 2 ? atoi(argv[2]) : 30;
  int scale = argc > 3 ? atoi(argv[3]) : 1, box = argc > 4 ? atoi(argv[4]) : 0;
  struct wl_display *dpy = wl_display_connect(NULL);
  if (!dpy) { fprintf(stderr, "frametime: no Wayland display\n"); return 1; }
  struct wl_registry *reg = wl_display_get_registry(dpy);
  wl_registry_add_listener(reg, &reg_listener, NULL);
  wl_display_roundtrip(dpy);
  if (!compositor || !shm || !wm_base) { fprintf(stderr, "frametime: missing globals\n"); return 1; }

  struct wl_surface *surf = wl_compositor_create_surface(compositor);
  struct xdg_surface *xs = xdg_wm_base_get_xdg_surface(wm_base, surf);
  xdg_surface_add_listener(xs, &xs_listener, NULL);
  struct xdg_toplevel *tl = xdg_surface_get_toplevel(xs);
  xdg_toplevel_add_listener(tl, &tl_listener, NULL);
  xdg_toplevel_set_title(tl, "frametime");
  xdg_toplevel_set_app_id(tl, "frametime");
  xdg_toplevel_set_fullscreen(tl, NULL);
  wl_surface_commit(surf);
  while (!configured || width == 0) {
    if (wl_display_dispatch(dpy) < 0) return 1;
    // sway answers the first configure with 0x0 (client picks); use the panel's logical size
    // at scale 2, which is what a fullscreen window gets on the spike's 2160x1620 output.
    if (configured && width == 0) { width = 1080; height = 810; }
  }
  bw = width * scale; bh = height * scale;   // later configures must not change these
  if (scale > 1) wl_surface_set_buffer_scale(surf, scale);
  struct buf bufs[2];
  if (make_buf(&bufs[0]) || make_buf(&bufs[1])) { fprintf(stderr, "frametime: shm: %s\n", strerror(errno)); return 1; }

  int total = frames + warmup;
  double *iv = calloc(total, sizeof(double)), fill_sum = 0, last = 0;
  size_t npx = (size_t)bw * bh;
  for (int i = 0; i < total && !closed; i++) {
    struct buf *b = !bufs[0].busy ? &bufs[0] : !bufs[1].busy ? &bufs[1] : NULL;
    while (!b) { wl_display_dispatch(dpy); b = !bufs[0].busy ? &bufs[0] : !bufs[1].busy ? &bufs[1] : NULL; }
    double f0 = now_ms();
    uint32_t v = (i & 1) ? 0x00ffffff : 0x00101010;   // black/white flip: every pixel changes
    int dw = box > 0 && box < bw ? box : bw, dh = box > 0 && box / 4 < bh ? box / 4 : bh;
    if (box > 0) { for (int y = 0; y < dh; y++) for (int x = 0; x < dw; x++) b->px[(size_t)(100 + y) * bw + 100 + x] = v; }
    else for (size_t p = 0; p < npx; p++) b->px[p] = v;
    if (i >= warmup) fill_sum += now_ms() - f0;
    wl_surface_attach(surf, b->wl, 0, 0);
    if (box > 0) wl_surface_damage_buffer(surf, 100, 100, dw, dh); else wl_surface_damage_buffer(surf, 0, 0, bw, bh);
    struct wl_callback *cb = wl_surface_frame(surf);
    wl_callback_add_listener(cb, &frame_listener, NULL);
    b->busy = 1;
    frame_done = 0;
    wl_surface_commit(surf);
    while (!frame_done && !closed) if (wl_display_dispatch(dpy) < 0) return 1;
    double t = now_ms();
    if (i > 0) iv[i] = t - last;
    last = t;
  }
  int n = 0;
  double *s = calloc(frames, sizeof(double)), sum = 0;
  for (int i = warmup; i < total; i++) { if (i > 0) { s[n++] = iv[i]; sum += iv[i]; } }
  qsort(s, n, sizeof(double), cmp_d);
  printf("frametime box=%d buffer %dx%d frames=%d avg=%.1fms p50=%.1fms p95=%.1fms max=%.1fms fps=%.1f client_fill_avg=%.1fms\n",
         box, bw, bh, n, sum / n, s[n / 2], s[(n * 95) / 100], s[n - 1], 1000.0 * n / sum, fill_sum / n);
  return 0;
}
