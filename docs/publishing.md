# Publishing a release to the public repository

This page is for the maintainers. Contributors do not need it: open a pull request against `main` here, as
CONTRIBUTING.md describes.

omarkable is developed in the maintainers' own repository, and every release reaches this public repository
as one new commit on top of its `main`. The public history therefore holds one commit per release plus the
pull requests merged here. No commit of the development history is ever pushed. `tools/publish-public.sh`
does the publishing; `bash tools/tests/test-publish-public.sh` tests it against a scratch repository and a
fake public remote.

## One-time setup in the development checkout

```
git remote add public https://github.com/peconi/omarkable.git
git config publish.email <your GitHub no-reply address>
```

The `origin` remote stays the development repository. `publish.name` and `publish.email` (default: the
checkout's `user.name` and `user.email`) are the author and committer of the published commits; the script
refuses an address that is not a GitHub no-reply address.

## Publishing a release

1. Gate `main` in the development checkout: `tools/test-all.sh && echo ALL GREEN`.
2. Dry run (the default): `tools/publish-public.sh`. It fetches the public `main` and builds one commit
   whose only parent is that `main` and whose tree is the development `main`'s tree (plus `NBASE`, below).
   It refuses when the public `main` shares any commit with the development history. Then it checks the
   commit in a fresh clone that holds exactly what the public repository will hold:
   - the maintainers' leak scanner with every pass (tree, binaries, image metadata and text, history,
     blobs, identities, gitleaks). Give it with `--scanner PATH` or `OMK_PUBLISH_SCANNER`; without a
     scanner nothing is published;
   - `tools/check-no-keys.sh` and `tools/check-no-vendor-files.sh`;
   - no file over 50 MB, the author and committer, no signature, no AI attribution in the message.

   It prints the commit id and its message: `omarkable 1.0.N` and a short changelog, by default the
   subjects of the development commits since the last publish, and the release it will make: tag
   `v1.0.N`, title `omarkable 1.0.N` (section "Release numbers" below).
3. Write the changelog for people (a few `- ` lines), then publish:
   `tools/publish-public.sh --changelog FILE --execute`. The push is a plain fast-forward
   (`git push public <commit>:refs/heads/main`). When the public `main` moved in between, the push is
   refused and a rerun builds on the new `main`. Right after the push it creates the GitHub release:
   `gh release create v1.0.N --target <commit> --title "omarkable 1.0.N" --notes-file FILE --latest`
   (the tag is made on GitHub, no second push). Edit the notes afterwards with `gh release edit` when
   they need more than the changelog.
   When the push went through but the release failed (gh not signed in, GitHub down), the script
   keeps the release notes in the checkout's git folder (`.git/publish-<remote>-<tag>.notes`, never
   in the tree) and prints the exact `gh release create` command to run by hand, title and notes
   file included, ready to paste. Every later run refuses with that command instead of "nothing to
   publish" until the tag exists on the public repository; then the kept notes are deleted.
4. Rebuild and redeploy the website (omarkable.org) after the release, so its hero names the new version.

The same source, changelog and public `main` always give the same commit id, so the dry run names the
commit that `--execute` pushes. The kernel repository is published the same way:
`tools/publish-public.sh --repo <kernel checkout> --version v6.12.49-omkN` (it has no version script, so
the version is given; a given version keeps its name, `omarkable-kernel v6.12.49-omkN`, and gets no GitHub
release from this script unless `--release`).

## A documentation-only publish

The README and the guides can go out between releases (new screenshots, a corrected step) without a
release: `tools/publish-public.sh --docs-only --changelog FILE` (dry run), then the same with `--execute`.
It takes `README.md` and `docs/` from the gated development `main` and everything else from the public
`main`, so code merged since the last release stays private until its release. The build number stays the
public `main`'s (NBASE), a fresh clone still says the latest release's number, and it makes no tag and no
GitHub release. Every check of a release runs on it (check-no-keys, the vendor files, the size limit, the
full leak scan, the identity, the AI-attribution check) plus one of its own: the new commit changes nothing
but `README.md`, `docs/` and `NBASE`. The next release's changelog still lists every development change
since the last release. Read the dry run's file list: a page that describes a command or setting not yet
released waits for that release. Tablets on the latest release see the new public `main` as an update
with the same number (it changes no file a tablet installs), until the next release.

## A release that ships a base image

Base images go to the two mirrors with `tools/image/publish.sh` (docs/images.md). A release that ships a
new image also carries a copy on its GitHub release: the installer's last-resort source when neither mirror
answers (`github peconi/omarkable TAG` in `host/image-mirrors.conf`). `publish-public.sh` does not do this
step. A release without a new image leaves the `github` line as it is.

1. Before publishing, set the `github` line's tag to the release that will carry the image, and gate.
2. Right after `tools/image/publish.sh` has put the image on the mirrors (so the mirrors' signed index
   names it as the newest on its channel), and once the GitHub release exists, attach the image, its
   `.sha256` and that `index.txt` and `index.txt.sig` (GitHub takes up to 2 GiB per file):

   ```
   V=v1.0.764-04ce08b TAG=v1.0.870 M=$(sed -n 's/^mirror[[:space:]]*//p' host/image-mirrors.conf | head -n 1)
   F=omarkable-base-$V-aarch64.tar.gz
   for f in index.txt index.txt.sig "$F.sha256" "$F"; do curl -fL -o "$f" "$M/$f" || break; done
   gh release upload "$TAG" -R peconi/omarkable index.txt index.txt.sig "$F.sha256" "$F"
   ```

3. Check the GitHub copy as a stranger would: in an empty folder, `curl -fL` the four files from
   `https://github.com/peconi/omarkable/releases/download/$TAG/`, then, with a fresh clone of the public
   repository, `ssh-keygen -Y verify -f <clone>/host/image-signers -I omarkable-images -n omarkable-image
   -s index.txt.sig < index.txt` (Good signature) and `shasum -a 256 -c "$F.sha256"` (OK, and the same
   sha256 as the index line).
4. Add a "Base image" section to the release notes, keeping the existing text
   (`gh release view TAG --json body -q .body > notes.md`, edit, `gh release edit TAG --notes-file notes.md`):
   the GitHub asset and both mirror URLs, the sha256, that the installer downloads it by default, and the
   source offer (the mirrors' `sources/VERSION/` folder and a written offer), so the GitHub copy carries its
   own source offer. The v1.0 release's section is the model. The offer's contact is the public repository's
   issues, as in the folder's `SOURCES.txt` (`tools/image/sources.sh offer VERSION` prints that section).

## Release numbers

A release is a build we publish; its number is the build number. The release of the build that tablets
show as omarkable 1.0.870 is tagged `v1.0.870` and titled `omarkable 1.0.870`; the published commit's
subject is the same title. The beta releases `v1.0` to `v1.0.7` (titled `omarkable v1.0.7`) keep their
names. Numbers only go up: before anything is pushed, the script refuses a tag that is not above every
numbered `v*` tag of the public remote and GitHub's Latest release, compared number by number (v1.0.870
is above v1.0.7 and v1.0.10 above v1.0.9, where a plain text sort would say otherwise), and it marks the
new release Latest. Nothing on a tablet reads release names: the updater and the installers compare
builds (train, then build number), so tablets on v1.0.7-era builds (v1.0.855) take the new releases
as ordinary updates. The website's version pill reads GitHub's Latest release tag and shows it without
its v (Version 1.0.870). Release notes say "omarkable 1.0.N" where they name a version; the whole
version (`v1.0.N-SHA7`) belongs only in details, such as the base image's file name.

## Version numbers (NBASE)

`tools/version.sh` counts commits for N in `v1.0.N`, and the public history has far fewer commits than the
development history. The published tree therefore carries `NBASE`, the number that makes the public N equal
the development N of the same source (and never lower than the public `main`'s). A build from the public
repository and a build from the development repository of the same source show the same `v1.0.N`, so a
tablet never sees an update go backwards. The development repository itself has no `NBASE`.

## Pull requests merged here

A pull request merged into the public `main` has to reach the development repository before the next
release, or that release would undo it. In the development checkout:

```
tools/publish-public.sh incoming
```

lists the public commits since the last publish, oldest last, with the command that brings each one back:
`git cherry-pick -x <commit>` (`-m 1` for a merge commit), or as a patch:
`git format-patch -1 --stdout <commit> | git am -3`. Apply them oldest first, gate, and publish as usual.
The next published commit is built on top of the public `main` that holds the pull request, so its history
and its author stay in the public repository.
