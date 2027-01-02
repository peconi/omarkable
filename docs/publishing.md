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
   A release then ships its base image (section "The base image of every release" below); the release is
   finished only when that step says `release v1.0.N is complete`.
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

## The base image of every release

Every significant release ships a fresh base image of its own version (owner decisions, 2027-01-01:
images are not big, and an image install then starts from the release instead of updating itself from an
old image; a really small change may go without one, below). The release command does it by default: when the tree has `tools/image/release.sh`, `tools/publish-public.sh --execute`
runs, right after the push and the GitHub release,

```
tools/image/release.sh all --execute --sha <the published commit> --tag v1.0.N --version v1.0.N-SHA7 --repo-url <the public URL>
```

which, in order, stops at the first failure:

1. bake: on the arm64 builder (`builder HOST` in the private `~/.config/omarkable/publish.conf`), a fresh
   clone of the PUBLIC repository at the published commit (its `tools/version.sh --strict` must say the
   release's version), then `sudo tools/image/build.sh all` with the leak scanner's private patterns
   (`audit_patterns`, `audit_allow`: copied for the build, removed after, never in a log) and
   `tools/image/sources.sh fetch`; the image, its records and the sources folder come back to this
   computer (`~/.cache/omarkable/release-images/VERSION`) and are checked against the build record, the
   audit (`AUDIT OK`) and the public commit's `full/keep.txt` (`release.sh keep-check`: every kept package
   installed or named in the image's `image-left-out.txt`, every kept path there; the `?` packages it
   lacks are reported, because a tablet whose light root has one refuses the image: `kept package NAME is
   missing`). About 15 minutes natively.
2. publish: `SOURCES.txt` (what the folder holds and the written offer, `sources.sh offer`), the image's
   `.sha256` and `sources/VERSION/` to every mirror, verified (`rsync -rtc -n -i`), then
   `tools/image/publish.sh --execute`: the image on every mirror, verified there, then the signed index,
   switched last. The index line says `tested_remarkable_os` = the newest image's list (it carries over;
   a new reMarkable release joins it with `add-tested-os` below, after its device start), or
   `--tested-os` when given to release.sh.
   Its `min_remarkable_os` (the oldest release the installer offers the image to) is the first tested
   release, unless `--min-os V` or `OMK_IMAGE_MIN_OS=V` names an older one the code supports: those
   releases then install from the image too, after the untested-release question. For example
   `OMK_IMAGE_MIN_OS=3.26.0.68 tools/publish-public.sh --execute` (the oldest release checked).
3. github: the mirrors' `index.txt` and `index.txt.sig` (their signature checked) with the image and its
   `.sha256` as assets of the release (`gh release upload --clobber`). The installer's last resort is
   `github peconi/omarkable latest` in `host/image-mirrors.conf`: GitHub's Latest release. Every release
   carries an image there: its own, or with `--no-image` the newest one carried over (below), so the line
   never changes between releases. While a release waits for its image (a failed step, below), its
   Latest release has none and only the mirrors serve one until `image` finishes it.
4. verify, as a user's computer: every mirror of `host/image-mirrors.conf` and the release serve the same
   index with a good signature (`host/image-signers`), the installer's pick for the image's first tested
   reMarkable OS is the new image, and the image downloaded from the first mirror and from GitHub has the
   index's sha256 and size (the other mirrors: its size).

The dry run checks the setup first (`release.sh check`: the config, the builder answers, the signing key,
the targets with `url=`, the audit patterns, gh) and refuses the release when it is not ready.

A release is not finished without its image. When the image step fails after the push (a build error, a
mirror down), the script exits 1, the checkout records the release as waiting (`publish.public.pendingImage`),
and every later publish refuses with the command that finishes it:

```
tools/publish-public.sh image        # bakes, publishes, attaches and verifies the waiting release's image
```

When the GitHub release itself failed, create it first with the printed `gh release create` command,
then run `image`. Each step of `release.sh` also runs by itself (`bake`, `publish`, `github`, `verify`;
`--help`), for example to verify a published image again: `tools/image/release.sh verify --version
v1.0.N-SHA7 --tag v1.0.N`. `--os OS` checks the installer's pick for another reMarkable OS: for a release no image is tested on, the
pick an untested release gets after the installer's `Continue? [Y/n]` (an image whose `min_remarkable_os` is
not newer), and the line says `untested, offered after the prompt`.

A really small release (a one-line fix, notes) may go without a new image:
`tools/publish-public.sh --no-image "a one-line fix" --execute`. The reason is required; the release notes
get a line `No new base image for this release (small change: REASON)`, and the image ledger beside the
checkout's git data (`.git/publish-public-images.ledger`, never in the tree) gets `TAG no-image REASON`,
as it gets `TAG image VERSION` for every release that shipped one. Its GitHub release still carries the
newest image, its `.sha256` and the mirrors' index (`tools/image/release.sh carry`: the image downloaded
from the first mirror and checked against the signed index, a Base image section in the notes), so the
installer's last resort always serves one. Image installs then take the newest image and update themselves. A documentation-only publish (`--docs-only`) makes no release and never
builds an image. The kernel repository has no `tools/image/release.sh` and bakes nothing.

Future option, not in use: once the project is stable, images may move to dot releases only (a new
train or minor version); until then every significant release ships one.

### A new reMarkable release: one command after its device start

The build host's watcher (`tools/compat/watch-stock.sh`, docs/compat.md) reports a new reMarkable release
that passes the compat check with the command to run once it has started on a tablet:

```
tools/image/release.sh add-tested-os 3.30.0.121             # dry run: prints the steps
tools/image/release.sh add-tested-os 3.30.0.121 --execute   # does it
```

It adds the release to the newest stable image's `tested_remarkable_os` (`--image VERSION` names another)
in the mirrors' index (`tools/image/index.sh tested`), signs it again and switches it on every mirror
(`tools/image/publish.sh --add-tested-os`: the same checks and order as a publish, no image uploaded),
replaces the index on the GitHub release that carries the image and on the Latest release, and checks that the installer now picks
that image for the new release. Installs on that release then take the image without
`--allow-untested-os`.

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

A good pull request can also be merged on GitHub right before the release that ships it, so its author
shows as a merged contributor: cherry-pick its commits into the development repository first, with `-x`
and their authorship (fixes go on top as separate commits), gate and merge as usual, then merge the pull
request on GitHub with a merge commit and publish on top of it. The publish checks both sides:

- every public commit since the last publish must be in the release: named by a `cherry picked from
  commit` line in the development history (a merge cherry-picked with `-m 1` counts for every commit it
  merged) or holding the same change. One that is not would be undone by the release, so the publish
  refuses and names it; bring it back with `incoming`.
- the leak scan's identity findings on commits that were already on the public `main` before the release
  (the contributor's address, GitHub as the committer of its merge) are public already: the publish names
  them and goes on. The release commit's own identity and every other finding still refuse.
