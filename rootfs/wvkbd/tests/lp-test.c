/* lp-test.c: off-screen test of omarkable's wvkbd patch 0001-longpress. keyboard.c and drw.c as built
 * (LAYOUT=omarkable, patched), with libwayland-client's proxy calls wrapped (-Wl,--wrap): the virtual
 * keyboard's key events are recorded, everything else is dropped. Drives kbd_press_key /
 * kbd_release_key / kbd_longpress_fire as wvkbd's touch handlers and its timer would.
 * Prints "OK n checks" or the first failure (exit 1). */
#include "proto/virtual-keyboard-unstable-v1-client-protocol.h"
#include <linux/input-event-codes.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/timerfd.h>
#include "keyboard.h"
#include "drw.h"
#include "config.h"   /* keyboard.h already includes LAYOUT */

static int fake_vkbd;
static uint32_t keys[256][2];
static int nkeys, checks;

struct wl_proxy *
__wrap_wl_proxy_marshal_flags(struct wl_proxy *p, uint32_t opcode, const struct wl_interface *iface,
                              uint32_t version, uint32_t flags, ...)
{
    if (p == (struct wl_proxy *)&fake_vkbd && opcode == ZWP_VIRTUAL_KEYBOARD_V1_KEY && nkeys < 256) {
        va_list ap;
        va_start(ap, flags);
        va_arg(ap, uint32_t);                    /* time */
        keys[nkeys][0] = va_arg(ap, uint32_t);   /* key */
        keys[nkeys][1] = va_arg(ap, uint32_t);   /* state */
        nkeys++;
        va_end(ap);
    }
    return NULL;
}
uint32_t __wrap_wl_proxy_get_version(struct wl_proxy *p) { return 1; }
int __wrap_wl_proxy_add_listener(struct wl_proxy *p, void (**i)(void), void *d) { return 0; }
void __wrap_wl_proxy_destroy(struct wl_proxy *p) {}

#define CHECK(c, ...) do { checks++; if (!(c)) { printf("FAIL: " __VA_ARGS__); printf("\n"); exit(1); } } while (0)

/* the long-press timer's time left in ms (0 = not armed) */
static long
timer_ms(int fd)
{
    struct itimerspec t;
    if (timerfd_gettime(fd, &t) < 0)
        return -1;
    return t.it_value.tv_sec * 1000 + t.it_value.tv_nsec / 1000000;
}

/* the timer ran out: as main.c's poll loop, which reads the expired one-shot timer and fires */
static void
expire(struct kbd *kb)
{
    struct itimerspec off = {{0, 0}, {0, 0}};
    timerfd_settime(kb->longpress_fd, 0, &off, NULL);
    kbd_longpress_fire(kb);
}

static struct key *
find(struct layout *l, const char *label)
{
    for (struct key *k = l->keys; k->type != Last; k++)
        if (k->label && !strcmp(k->label, label))
            return k;
    printf("no key %s\n", label);
    exit(2);
}

int
main(void)
{
    static struct kbd kb;
    static struct drw ctx;
    static struct drwsurf surf, popup;
    /* wvkbd's main() gives each surface its two buffers; drwsurf_resize sets them up (shm memory, a
     * cairo surface each; the wl_shm calls go to the wrapped proxy functions) */
    static struct drwbuf bufs[4];
    surf.ctx = popup.ctx = &ctx;
    surf.back_buffer = &bufs[0];
    surf.display_buffer = &bufs[1];
    popup.back_buffer = &bufs[2];
    popup.display_buffer = &bufs[3];
    kb.surf = &surf;
    kb.popup_surf = &popup;
    kb.layouts = layouts;
    kb.layers = (enum layout_id *)&layers;
    kb.landscape_layers = (enum layout_id *)&landscape_layers;
    kb.schemes = schemes;
    kb.scale = 1;
    kb.vkbd = (struct zwp_virtual_keyboard_v1 *)&fake_vkbd;
    kb.longpress_ms = 300;
    /* wvkbd's own timer (main.c polls it and calls kbd_longpress_fire); the test reads how it was
     * armed and fires it itself */
    kb.longpress_fd = timerfd_create(CLOCK_MONOTONIC, TFD_NONBLOCK);
    if (kb.longpress_fd < 0) {
        printf("no timerfd\n");
        return 2;
    }
    for (size_t i = 0; i < sizeof(schemes) / sizeof(schemes[0]); i++)
        schemes[i].font_description = pango_font_description_from_string(schemes[i].font);
    kbd_init(&kb, (struct layout *)&layouts, NULL, NULL);
    kb.w = 1620; kb.h = 560;
    kbd_resize(&kb, layouts, NumLayouts);
    setvbuf(stdout, NULL, _IONBF, 0);
    struct layout *full = &layouts[OmkFull];
    struct key *e = find(full, "e"), *w = find(full, "w"), *shift = find(full, "⇧");

    /* a quick tap on a key with alternates: nothing on touch-down (the 300 ms timer runs), the letter
     * on release (the timer stopped), no layer */
    nkeys = 0;
    kbd_press_key(&kb, e, 1000);
    CHECK(nkeys == 0, "e typed on touch-down (%d events)", nkeys);
    CHECK(timer_ms(kb.longpress_fd) > 250 && timer_ms(kb.longpress_fd) <= 300,
          "touch-down on e: the timer is not armed for 300 ms (%ld ms)", timer_ms(kb.longpress_fd));
    kbd_release_key(&kb, 1100);
    CHECK(timer_ms(kb.longpress_fd) == 0, "the timer still runs after the tap (%ld ms)", timer_ms(kb.longpress_fd));
    CHECK(nkeys == 2 && keys[0][0] == KEY_E && keys[0][1] == 1 && keys[1][0] == KEY_E && keys[1][1] == 0,
          "tap e: %d events", nkeys);
    CHECK(kb.layout == full, "tap e changed the layer");

    /* 50 quick taps: 50 letters, never a layer change */
    nkeys = 0;
    for (int i = 0; i < 50; i++) {
        kbd_press_key(&kb, e, 2000 + 10 * i);
        kbd_release_key(&kb, 2005 + 10 * i);
    }
    CHECK(nkeys == 100 && kb.layout == full, "50 taps: %d events", nkeys);

    /* a key without alternates types on press as before, and has no long press: no timer, and a
     * timer firing meanwhile (a stale one) changes nothing */
    nkeys = 0;
    kbd_press_key(&kb, w, 3000);
    CHECK(nkeys == 1 && keys[0][0] == KEY_W, "w not typed on press");
    CHECK(timer_ms(kb.longpress_fd) == 0, "w armed the long-press timer");
    kbd_longpress_fire(&kb);
    CHECK(nkeys == 1 && kb.layout == full, "a hold on w did something (%d events)", nkeys);
    kbd_release_key(&kb, 3400);
    CHECK(nkeys == 2 && keys[1][0] == KEY_W && keys[1][1] == 0 && kb.layout == full, "w release");

    /* held 300 ms: nothing typed, the e alternates show; the next tap types one and returns */
    nkeys = 0;
    kbd_press_key(&kb, e, 4000);
    expire(&kb);
    CHECK(nkeys == 0, "hold e typed something (%d)", nkeys);
    CHECK(kb.layout == &layouts[AccE], "hold e did not show the e alternates");
    kbd_release_key(&kb, 4400);
    CHECK(nkeys == 0 && kb.layout == &layouts[AccE], "lifting after the hold changed something");
    struct key *eacute = find(&layouts[AccE], "é");
    kbd_press_key(&kb, eacute, 5000);
    CHECK(timer_ms(kb.longpress_fd) == 0, "an alternate armed a long press");
    kbd_release_key(&kb, 5050);
    CHECK(nkeys == 2 && keys[0][1] == 1 && keys[1][1] == 0, "é: %d events", nkeys);
    CHECK(kb.layout == full, "after é the letters did not come back");

    /* Shift: a tap latches it as before; a hold of 300 ms latches Caps Lock instead */
    kbd_press_key(&kb, shift, 6000);
    kbd_release_key(&kb, 6050);
    CHECK((kb.mods & Shift) && !(kb.mods & CapsLock), "shift tap");
    kbd_press_key(&kb, w, 6100);
    kbd_release_key(&kb, 6150);
    CHECK(!(kb.mods & Shift), "shift did not unlatch after a letter");
    kbd_press_key(&kb, shift, 7000);
    CHECK(timer_ms(kb.longpress_fd) > 250, "touch-down on Shift: no long-press timer");
    expire(&kb);
    kbd_release_key(&kb, 7400);
    CHECK(!(kb.mods & Shift) && (kb.mods & CapsLock), "shift hold: mods %d", kb.mods);
    kbd_press_key(&kb, w, 7500);
    kbd_release_key(&kb, 7550);
    CHECK(kb.mods & CapsLock, "caps lock did not stay");

    /* off (no --longpress): e types on press exactly as wvkbd 0.21.1 */
    kb.longpress_ms = 0;
    nkeys = 0;
    kbd_press_key(&kb, e, 8000);
    CHECK(nkeys == 1 && keys[0][0] == KEY_E, "longpress off: e not typed on press");
    kbd_release_key(&kb, 8050);
    printf("OK %d checks\n", checks);
    return 0;
}
