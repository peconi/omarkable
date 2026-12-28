-- omarkable: e-ink settings for LazyVim. Created once by apps/defaults/install.sh; edit or delete freely.
-- No animations or smooth scrolling (each frame is a panel refresh), no blinking cursor. The light
-- colorscheme comes from the omarkable e-ink theme (~/.local/state/omarchy/current/theme/neovim.lua).
vim.g.snacks_animate = false
vim.opt.guicursor = "n-v-c-sm:block,i-ci-ve:ver25,r-cr-o:hor20,a:blinkon0"
return {
  { "folke/snacks.nvim", opts = { scroll = { enabled = false }, animate = { enabled = false } } },
}
