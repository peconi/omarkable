-- omarkable defaults for KOReader (apps/pen): copied to ~/.config/koreader/settings.reader.lua on
-- first start, then owned by KOReader (it rewrites this file on exit).
return {
    -- The bridge shows changes in black and white and cleans them up in gray; color pages only
    -- cost memory and CPU here.
    ["color_rendering"] = false,
    -- KOReader draws at the output's physical resolution: the panel's real 229 ppi.
    ["screen_dpi"] = 229,
    -- KOReader starts in its home folder: the books folder, with the starter library (books.sh).
    ["home_dir"] = "@HOME@/Documents/Books",
    ["lastdir"] = "@HOME@/Documents/Books",
    -- Books downloaded from a catalog (OPDS catalog in the file browser's menu) land there too.
    ["download_dir"] = "@HOME@/Documents/Books",
    -- Document defaults (omarkable-defaults.lua step 3 merges the same into an existing file):
    -- Render mode book (KOReader's own is web), left and right margins 20, top and bottom 15.
    ["copt_block_rendering_mode"] = 2,
    ["copt_h_page_margins"] = { 20, 20 },
    ["copt_t_page_margin"] = 15,
    ["copt_b_page_margin"] = 15,
}
