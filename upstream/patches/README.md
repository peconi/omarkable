# upstream/patches: omarkable's changes to upstream Omarchy

Empty for now. Each change omarkable needs in upstream Omarchy's own files is one patch here,
named `NNNN-area-what-it-does.patch` (four digits, then a slug), made with `git format-patch`
against the pinned commit in `upstream/omarchy`, and applied in name order. See
`docs/upstream.md` for the rules (one change per patch, generic fixes go upstream as pull
requests, a patch that upstream merged is dropped at the next bump).
