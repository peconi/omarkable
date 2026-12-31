/* omarkable's wvkbd config (wvkbd-omarkable; rootfs/wvkbd/layout.omarkable.h). omarkable-osk sets the
 * colors and the font on the command line; the keys are drawn without rounding, so no antialiased
 * corner pixel turns gray on the e-ink panel. GPL-3.0-or-later, as wvkbd. */
#ifndef config_h_INCLUDED
#define config_h_INCLUDED

#define DEFAULT_FONT "DejaVu Sans 22"
#define DEFAULT_ROUNDING 0
#define SHIFT_SPACE_IS_TAB
static const int transparency = 255;

struct clr_scheme schemes[] = {
{
  .bg = {.bgra = {255, 255, 255, transparency}},
  .fg = {.bgra = {255, 255, 255, transparency}},
  .high = {.bgra = {0, 0, 0, transparency}},
  .swipe = {.bgra = {0, 0, 0, transparency}},
  .text = {.bgra = {0, 0, 0, transparency}},
  .text_press = {.bgra = {255, 255, 255, transparency}},
  .text_swipe = {.bgra = {255, 255, 255, transparency}},
  .font = DEFAULT_FONT,
  .rounding = DEFAULT_ROUNDING,
},
{
  .bg = {.bgra = {255, 255, 255, transparency}},
  .fg = {.bgra = {238, 238, 238, transparency}},
  .high = {.bgra = {0, 0, 0, transparency}},
  .swipe = {.bgra = {0, 0, 0, transparency}},
  .text = {.bgra = {0, 0, 0, transparency}},
  .text_press = {.bgra = {255, 255, 255, transparency}},
  .text_swipe = {.bgra = {255, 255, 255, transparency}},
  .font = DEFAULT_FONT,
  .rounding = DEFAULT_ROUNDING,
}
};

/* the layers the layer keys cycle through; the first is the one shown at start */
static enum layout_id layers[] = {
  OmkFull,
  OmkSym,
  OmkSym2,
  NumLayouts
};

static enum layout_id landscape_layers[] = {
  OmkLand,
  OmkLandSym,
  OmkLandSym2,
  NumLayouts
};

#endif // config_h_INCLUDED
