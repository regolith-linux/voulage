# Source Pruning

Regolith package repos keep the packaging of every distro on one branch:
`debian/` for Debian and Ubuntu, and `.copr/`, `fedora/` and `.packit.yaml`
for Fedora. Fedora packages are not built by voulage. COPR builds them from
the same branch, and the Fedora packaging reads `debian/`, so it stays in the
repo.

Before the Debian builder makes a package's `.orig.tar.gz`, it removes the
files a Debian build must not see from the checkout. If it didn't, a repo that
gains `fedora/` without a version bump would produce an `.orig.tar.gz` that
differs from the one already published under the same name.

## Config: `stage/source-prune.json`

```json
{
  "deb": {
    "remove": [".copr", "fedora", ".packit.yaml", ".github", "**/.git*"]
  }
}
```

The file is keyed by packaging format. Each format has a `remove` list of bash
glob patterns, relative to the root of the package checkout. They are expanded
with `globstar`, `dotglob` and `nullglob`, so `**/` matches at any depth,
including the root, and `*` matches dot files.

- A match that is a directory is removed with everything in it.
- `debian/` and everything in it are never removed, whatever the patterns say.
- A pattern that matches nothing is a no-op. Each removal is logged.
- A symlink that matches is removed as a link. Its target is not touched.
- The build fails if the config is missing or isn't valid JSON, if the
  format has no `remove` list of strings, or if a pattern is empty, absolute
  or contains `..`. These are checked before anything is removed.
- The build also fails if a match resolves outside the checkout, through a
  symlinked directory.

## How a build selects its format

Each builder extension declares the format it builds near its top.
`ext-debian.sh` has:

```bash
PACKAGE_FORMAT=deb
```

`stage_source()` in `ext-debian.sh` calls `prune_source "$PACKAGE_FORMAT"`
(defined in `ext-git.sh`) in the package checkout. That happens after
`update_changelog()`, the last step that reads `.git`, and before the
`.orig.tar.gz` is made. This applies to `main.sh` and `local-build.sh` alike.
The distro and codename play no part, so Debian and Ubuntu builds use the same
list.

Extensions that don't call `prune_source` don't prune: `ext-rpm.sh`,
`ext-arch.sh` and `ext-tester.sh`.

## Adding a pattern

Add it to the format's `remove` list, then:

1. Check the packages in the package models for real upstream files the
   pattern would match. Removing those would change the package, and the
   `.orig.tar.gz` of an already published version.
2. Run `.github/scripts/tests/test-prune-source.sh`.

## Adding a format

A new builder extension sets its own `PACKAGE_FORMAT`, adds a key with its
`remove` list to `stage/source-prune.json`, and calls
`prune_source "$PACKAGE_FORMAT"` before it packages the source.
