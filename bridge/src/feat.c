/* omarkable-panel: developer switches for stock-like screen behavior (src/feat.h).
 * SPDX-License-Identifier: MIT */
#include "feat.h"

#include <stdio.h>
#include <string.h>

#define US_PER_MS 1000LL

const char *const omk_feat_names[OMK_FEAT_N] = {"draw-once", "flash-on-view", "color-ink-final"};

void omk_feat_init(struct omk_feat *f) {
    memset(f, 0, sizeof *f);
    f->again_ms = 300;
    f->near_px = 32;
    f->hold_ms = 300;
    f->view_user_ms = 3000;
    f->view_quiet_ms = 600;
    f->view_max_ms = 4000;
    f->view_gap_ms = 3000;
    f->ink_after_ms = 1000;
}

int omk_feat_index(const char *name) {
    if (!name) return -1;
    for (int i = 0; i < OMK_FEAT_N; i++) {
        const char *a = omk_feat_names[i], *b = name;
        for (; *a && *b; a++, b++) {
            char c = *b >= 'A' && *b <= 'Z' ? (char)(*b - 'A' + 'a') : *b == '_' ? '-' : *b;
            if (c != *a) break;
        }
        if (!*a && !*b) return i;
    }
    return -1;
}

int omk_feat_set(struct omk_feat *f, const char *name, int on) {
    int i = omk_feat_index(name);
    if (i < 0) return -1;
    f->on[i] = on ? 1 : 0;
    if (i == OMK_FEAT_FLASH_ON_VIEW && !on) f->view_pending = 0;
    if (i == OMK_FEAT_DRAW_ONCE && !on) f->t_interactive = 0;
    if (i == OMK_FEAT_COLOR_INK_FINAL && !on) f->t_ink = 0;
    return 0;
}

void omk_feat_words(const struct omk_feat *f, char *buf, size_t n) {
    size_t len = 0;
    if (!n) return;
    buf[0] = 0;
    for (int i = 0; i < OMK_FEAT_N && len < n; i++)
        len += (size_t)snprintf(buf + len, n - len, "%s%s=%d", i ? " " : "", omk_feat_names[i], f->on[i]);
}

/* Did an earlier frame (not this one) change r's area, or right beside it, within again_ms? */
static int changed_again(const struct omk_feat *f, struct omk_rect r, long long now) {
    struct omk_rect g = {r.x - f->near_px, r.y - f->near_px, r.w + 2 * f->near_px, r.h + 2 * f->near_px};
    for (int i = 0; i < f->n_recent; i++) {
        struct omk_rect p = f->recent[i];
        long long t = f->t_recent[i];
        if (t >= now || now - t >= (long long)f->again_ms * US_PER_MS) continue;
        if (g.x < p.x + p.w && p.x < g.x + g.w && g.y < p.y + p.h && p.y < g.y + g.h) return 1;
    }
    return 0;
}

static void remember(struct omk_feat *f, struct omk_rect r, long long now) {
    int i = f->n_recent < OMK_FEAT_RECENT ? f->n_recent++ : 0;
    if (i == 0 && f->n_recent == OMK_FEAT_RECENT) /* full: replace the oldest */
        for (int j = 1; j < OMK_FEAT_RECENT; j++)
            if (f->t_recent[j] < f->t_recent[i]) i = j;
    f->recent[i] = r;
    f->t_recent[i] = now;
}

int omk_feat_key_class(int code) {
    switch (code) {
    case 57:  /* KEY_SPACE */
    case 102: /* KEY_HOME */
    case 103: /* KEY_UP */
    case 104: /* KEY_PAGEUP */
    case 105: /* KEY_LEFT */
    case 106: /* KEY_RIGHT */
    case 107: /* KEY_END */
    case 108: /* KEY_DOWN */
    case 109: /* KEY_PAGEDOWN */
        return OMK_KEY_NAV;
    case 29: case 97:   /* KEY_LEFTCTRL, KEY_RIGHTCTRL */
    case 42: case 54:   /* KEY_LEFTSHIFT, KEY_RIGHTSHIFT */
    case 56: case 100:  /* KEY_LEFTALT, KEY_RIGHTALT */
    case 125: case 126: /* KEY_LEFTMETA, KEY_RIGHTMETA */
    case 58:            /* KEY_CAPSLOCK */
        return OMK_KEY_MOD;
    default:
        return OMK_KEY_TYPE;
    }
}

int omk_feat_ink_again(const struct omk_feat *f, struct omk_rect r, long long now) {
    if (!f->on[OMK_FEAT_COLOR_INK_FINAL] || f->ink_mono || !f->t_ink || now < f->t_ink ||
        now - f->t_ink >= (long long)f->ink_after_ms * US_PER_MS || r.w <= 0 || r.h <= 0)
        return 0;
    struct omk_rect a = f->ink_area;
    return r.x >= a.x - f->near_px && r.y >= a.y - f->near_px && r.x + r.w <= a.x + a.w + f->near_px &&
           r.y + r.h <= a.y + a.h + f->near_px;
}

/* color-ink-final: the ink just drawn, for the app's redraw of it (omk_feat_ink_again). */
static void ink_note(struct omk_feat *f, struct omk_rect r, long long now) {
    if (f->t_ink && now >= f->t_ink && now - f->t_ink < (long long)f->ink_after_ms * US_PER_MS) {
        struct omk_rect a = f->ink_area;
        int x0 = a.x < r.x ? a.x : r.x, y0 = a.y < r.y ? a.y : r.y;
        int x1 = a.x + a.w > r.x + r.w ? a.x + a.w : r.x + r.w, y1 = a.y + a.h > r.y + r.h ? a.y + a.h : r.y + r.h;
        f->ink_area = (struct omk_rect){x0, y0, x1 - x0, y1 - y0};
    } else {
        f->ink_area = r;
    }
    f->t_ink = now;
}

enum omk_feat_push omk_feat_plan(struct omk_feat *f, const struct omk_feat_in *in, struct omk_rect r,
                                 long long now) {
    enum omk_feat_push k = in->pen && in->small ? OMK_PUSH_PEN : OMK_PUSH_FAST; /* today's rule */
    if (f->on[OMK_FEAT_COLOR_INK_FINAL] && !f->ink_mono && k == OMK_PUSH_PEN && in->color) {
        k = OMK_PUSH_INK;
        f->ink_pushes++;
        ink_note(f, r, now);
    } else if (in->color && !in->finger && !in->key && omk_feat_ink_again(f, r, now)) {
        /* the app's redraw of the color ink just drawn (a large stroke box, after the lift) */
        k = OMK_PUSH_REINK;
        f->ink_again++;
    } else if (f->on[OMK_FEAT_DRAW_ONCE] && in->automatic) {
        /* Direct evidence of an interaction restarts the hold; a change inside the hold stays fast
         * without extending it, so the hold always ends hold_ms after the last real interaction. A page
         * replaced right after a page-turning key is a one-off (a reader's page turn), not typing. */
        int turn = in->key && in->nav && in->page;
        int busy = in->pen || in->finger || (in->key && !turn) || changed_again(f, r, now);
        if (busy) f->t_interactive = now;
        else if (f->t_interactive && now - f->t_interactive < (long long)f->hold_ms * US_PER_MS) busy = 1;
        if (!busy) {
            k = OMK_PUSH_FINAL;
            f->final_pushes++;
            if (turn) f->nav_finals++;
        }
    }
    remember(f, r, now);
    return k;
}

int omk_feat_view(struct omk_feat *f, long long now, long long t_input) {
    if (!f->on[OMK_FEAT_FLASH_ON_VIEW]) return 0;
    f->views++;
    if (t_input <= 0 || t_input > now || now - t_input > (long long)f->view_user_ms * US_PER_MS) {
        f->views_ignored++;
        return 0;
    }
    /* A second view change while one waits starts the wait again: flash the view the user ends on. */
    f->view_pending = 1;
    f->t_view = f->t_frame = now;
    return 1;
}

void omk_feat_view_frame(struct omk_feat *f, long long now) {
    if (f->view_pending) f->t_frame = now;
}

/* When the pending view flash may come: the screen quiet, and the gap since the last flash. */
static long long view_at(const struct omk_feat *f) {
    long long at = (f->t_frame > f->t_view ? f->t_frame : f->t_view) + (long long)f->view_quiet_ms * US_PER_MS;
    if (f->t_flash) {
        long long gap = f->t_flash + (long long)f->view_gap_ms * US_PER_MS;
        if (gap > at) at = gap;
    }
    return at;
}

int omk_feat_view_due(struct omk_feat *f, long long now, int blocked) {
    if (!f->on[OMK_FEAT_FLASH_ON_VIEW] || !f->view_pending) return 0;
    long long give_up = f->t_view + (long long)f->view_max_ms * US_PER_MS;
    if (now >= view_at(f) && !blocked) return 1;
    if (now >= give_up) {
        f->view_pending = 0; /* a flash this late would come at an idle moment */
        f->views_dropped++;
    }
    return 0;
}

void omk_feat_view_done(struct omk_feat *f, long long now) {
    f->view_pending = 0;
    f->t_flash = now;
    f->view_flashes++;
}

int omk_feat_view_next_ms(const struct omk_feat *f, long long now) {
    if (!f->on[OMK_FEAT_FLASH_ON_VIEW] || !f->view_pending) return -1;
    long long at = view_at(f), give_up = f->t_view + (long long)f->view_max_ms * US_PER_MS;
    if (give_up < at) at = give_up;
    if (at <= now) return 0;
    return (int)((at - now + US_PER_MS - 1) / US_PER_MS);
}

int omk_feat_idle_full_ok(const struct omk_feat *f) { return !f->on[OMK_FEAT_FLASH_ON_VIEW]; }
