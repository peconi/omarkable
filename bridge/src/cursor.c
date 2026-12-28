/* omarkable-panel: the mouse cursor on the panel (see cursor.h).
 * SPDX-License-Identifier: MIT */
#include "cursor.h"

#include <string.h>

void omk_cursor_init(struct omk_cursor *c) {
    memset(c, 0, sizeof *c);
}

int omk_cursor_parse(const char *word) {
    if (!word) return -1;
    if (!strcmp(word, "on")) return 1;
    if (!strcmp(word, "off")) return 0;
    return -1;
}

int omk_cursor_set(struct omk_cursor *c, int on) {
    on = on != 0;
    if (on == c->on) return 0;
    c->on = on;
    c->restart = 1;
    c->whole = 1;
    return 1;
}

void omk_cursor_restarted(struct omk_cursor *c) {
    c->restart = 0;
}

void omk_cursor_next(const struct omk_cursor *c, int want_damage, int *overlay, int *with_damage) {
    *overlay = c->on;
    *with_damage = want_damage && !c->whole;
}

void omk_cursor_frame(struct omk_cursor *c) {
    c->whole = 0;
}
