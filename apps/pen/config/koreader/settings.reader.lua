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
}
