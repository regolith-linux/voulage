#!/usr/bin/env bash
#
# Tests for prune_source() in ext-git.sh, which removes the files the Debian
# build must not see (Fedora packaging, git metadata) from a package checkout
# before stage_source() in ext-debian.sh makes the .orig.tar.gz.
#
# Each case creates a throwaway package checkout under a temporary directory,
# runs prune_source() in it (in a subshell, never in the current directory)
# with the real stage/source-prune.json or a test config, and checks which
# files are left.
#
# Requires: bash, git, jq, tar
#
# Usage: .github/scripts/tests/test-prune-source.sh

set -e

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../../.." && pwd)

# keep the user's git configuration out of the fixtures
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME="test" GIT_AUTHOR_EMAIL="test@example.com"
export GIT_COMMITTER_NAME="test" GIT_COMMITTER_EMAIL="test@example.com"

WORK_DIR=$(mktemp -d)
WORK_DIR=$(cd "$WORK_DIR" && pwd -P)
trap 'rm -rf "$WORK_DIR"' EXIT

# shellcheck source=SCRIPTDIR/../ext-git.sh
source "$SCRIPT_DIR/../ext-git.sh"
set +e

# The real config, where main.sh and local-build.sh find it.
# shellcheck disable=SC2034 # read by prune_source() in ext-git.sh
GIT_REPO_PATH="$REPO_ROOT"
REAL_CONFIG="$REPO_ROOT/stage/source-prune.json"

FAILED=0

pass() {
  echo -e "\033[0;32mPASS\033[0m: $1"
}

fail() {
  echo -e "\033[0;31mFAIL\033[0m: $1"
  FAILED=1
}

# run_prune <dir> <prune_source args...>: run prune_source in <dir>, which
# must be a fixture under $WORK_DIR. Its output goes to $OUTPUT.
run_prune() {
  local dir=$1
  shift
  case "$(cd "$dir" 2>/dev/null && pwd -P)" in
    "$WORK_DIR"/?*) ;;
    *)
      echo "test error: refusing to prune $dir, not a fixture under $WORK_DIR" >&2
      exit 2
      ;;
  esac
  OUTPUT=$(cd "$dir" && prune_source "$@" 2>&1)
}

# make_checkout <dir>: a package git checkout with upstream files, debian/,
# Fedora packaging and git metadata.
make_checkout() {
  local dir=$1

  mkdir -p "$dir"/{src/sub,debian/source,.copr,fedora,.github/workflows}
  echo 'int main(void) { return 0; }' > "$dir/src/main.c"
  echo 'upstream' > "$dir/README.md"
  echo 'build/' > "$dir/.gitignore"
  echo '*.o' > "$dir/src/sub/.gitignore"
  echo '3.0 (quilt)' > "$dir/debian/source/format"
  echo 'debian-only' > "$dir/debian/.gitignore"
  echo 'srpm:' > "$dir/.copr/Makefile"
  echo 'Name: pkg' > "$dir/fedora/pkg.spec"
  echo 'jobs: []' > "$dir/.packit.yaml"
  echo 'on: push' > "$dir/.github/workflows/ci.yml"
  git -C "$dir" init -q
  git -C "$dir" add -A
  git -C "$dir" commit -q -m "fixture"
}

assert_gone() {
  local dir=$1 path=$2
  if [ -e "$dir/$path" ] || [ -L "$dir/$path" ]; then
    fail "$CASE: $path should be removed"
    return 1
  fi
}

assert_kept() {
  local dir=$1 path=$2
  if [ ! -e "$dir/$path" ] && [ ! -L "$dir/$path" ]; then
    fail "$CASE: $path should be kept"
    return 1
  fi
}

#### Cases

CASE="deb removes Fedora packaging and git metadata, keeps upstream and debian/"
dir="$WORK_DIR/full"
make_checkout "$dir"
if run_prune "$dir" deb; then
  ok=0
  for p in .copr fedora .packit.yaml .github .git .gitignore src/sub/.gitignore; do
    assert_gone "$dir" "$p" || ok=1
  done
  for p in src/main.c README.md debian/source/format debian/.gitignore; do
    assert_kept "$dir" "$p" || ok=1
  done
  [ $ok -eq 0 ] && pass "$CASE"
else
  fail "$CASE: prune_source failed: $OUTPUT"
fi

CASE="each removal is logged"
if grep -q "Removed .*/fedora before building" <<< "$OUTPUT" &&
  grep -q "Removed .*/src/sub/.gitignore before building" <<< "$OUTPUT"; then
  pass "$CASE"
else
  fail "$CASE: output was: $OUTPUT"
fi

CASE="a checkout without the files is a no-op"
dir="$WORK_DIR/plain"
mkdir -p "$dir/debian" "$dir/src"
echo 'x' > "$dir/src/a.c"
echo 'y' > "$dir/debian/control"
if run_prune "$dir" deb && [ -z "$OUTPUT" ] &&
  [ -f "$dir/src/a.c" ] && [ -f "$dir/debian/control" ]; then
  pass "$CASE"
else
  fail "$CASE: output was: $OUTPUT"
fi

CASE="the shell options are restored"
before=$(shopt -p globstar dotglob nullglob)
after=$(cd "$WORK_DIR/plain" && prune_source deb >/dev/null 2>&1; shopt -p globstar dotglob nullglob)
if [ "$before" == "$after" ]; then
  pass "$CASE"
else
  fail "$CASE: before: $before, after: $after"
fi

CASE="the .orig.tar.gz content does not change for a package without Fedora files"
# The .orig.tar.gz of a checkout with Fedora files, pruned, must have the same
# content as the one stage_source() made, before prune_source() existed, from
# the same checkout without them.
make_orig() {
  local parent=$1 name=$2 out=$3
  (cd "$parent" && tar --force-local -c -z -f "$out" --exclude .git\* --exclude debian "$name")
}
old="$WORK_DIR/orig-old/pkg"
new="$WORK_DIR/orig-new/pkg"
make_checkout "$old"
rm -rf "$old/.copr" "$old/fedora" "$old/.packit.yaml"
make_checkout "$new"
make_orig "$WORK_DIR/orig-old" pkg "$WORK_DIR/old.orig.tar.gz"
run_prune "$new" deb
make_orig "$WORK_DIR/orig-new" pkg "$WORK_DIR/new.orig.tar.gz"
mkdir -p "$WORK_DIR/x-old" "$WORK_DIR/x-new"
tar -xzf "$WORK_DIR/old.orig.tar.gz" -C "$WORK_DIR/x-old"
tar -xzf "$WORK_DIR/new.orig.tar.gz" -C "$WORK_DIR/x-new"
if diff_out=$(diff -r --no-dereference "$WORK_DIR/x-old/pkg" "$WORK_DIR/x-new/pkg"); then
  pass "$CASE"
else
  fail "$CASE: $diff_out"
fi

CASE="the Debian extension declares PACKAGE_FORMAT=deb, which the config has"
format=$(grep -E '^PACKAGE_FORMAT=' "$SCRIPT_DIR/../ext-debian.sh" | cut -d= -f2)
if [ "$format" == "deb" ] && jq -e '.deb.remove | length > 0' "$REAL_CONFIG" >/dev/null; then
  pass "$CASE"
else
  fail "$CASE: PACKAGE_FORMAT=$format"
fi

CASE="a pattern never removes debian/ or anything in it"
dir="$WORK_DIR/debian-guard"
make_checkout "$dir"
config="$WORK_DIR/debian-guard.json"
echo '{"deb": {"remove": ["debian", "debian/source", "**/format", "src"]}}' > "$config"
if run_prune "$dir" deb "$config" &&
  assert_kept "$dir" debian/source/format && assert_kept "$dir" debian/.gitignore &&
  assert_gone "$dir" src; then
  pass "$CASE"
fi

CASE="a match in debian/ through a symlinked directory is kept"
dir="$WORK_DIR/debian-link"
mkdir -p "$dir/debian"
echo 'keep me' > "$dir/debian/control"
ln -s debian "$dir/pkg"
config="$WORK_DIR/debian-link.json"
echo '{"deb": {"remove": ["pkg/control"]}}' > "$config"
if run_prune "$dir" deb "$config" && assert_kept "$dir" debian/control; then
  pass "$CASE"
fi

CASE="a symlink that matches is removed as a link, its target is kept"
dir="$WORK_DIR/symlink"
target="$WORK_DIR/symlink-target"
mkdir -p "$dir/debian" "$target"
echo 'keep me' > "$target/file"
ln -s "$target" "$dir/fedora"
if run_prune "$dir" deb && assert_gone "$dir" fedora && [ -f "$target/file" ]; then
  pass "$CASE"
else
  fail "$CASE: output was: $OUTPUT"
fi

CASE="a match through a symlinked directory fails, nothing is removed"
dir="$WORK_DIR/symlink-dir"
target="$WORK_DIR/symlink-dir-target"
mkdir -p "$dir/debian" "$target/fedora"
echo 'keep me' > "$target/fedora/file"
ln -s "$target" "$dir/link"
config="$WORK_DIR/symlink-dir.json"
echo '{"deb": {"remove": ["link/fedora"]}}' > "$config"
if ! run_prune "$dir" deb "$config" && [ -f "$target/fedora/file" ] &&
  grep -q "outside the checkout" <<< "$OUTPUT"; then
  pass "$CASE"
else
  fail "$CASE: output was: $OUTPUT"
fi

# expect_failure <case> <config json, or "" for no config file> <format> <message>
expect_failure() {
  local name=$1 json=$2 format=$3 message=$4
  local dir
  dir=$(mktemp -d "$WORK_DIR/fail.XXXXXX")
  local config="$dir.json"
  CASE=$name
  make_checkout "$dir"
  if [ -n "$json" ]; then
    echo "$json" > "$config"
  fi
  if run_prune "$dir" "$format" "$config"; then
    fail "$CASE: prune_source should fail"
  elif ! grep -q "$message" <<< "$OUTPUT"; then
    fail "$CASE: expected \"$message\", output was: $OUTPUT"
  elif [ ! -d "$dir/fedora" ] || [ ! -d "$dir/.git" ]; then
    fail "$CASE: files were removed before failing"
  else
    pass "$CASE"
  fi
}

expect_failure "an empty format fails" \
  '{"deb": {"remove": ["fedora"]}}' "" "no packaging format given"
expect_failure "a missing config fails" \
  "" deb "not found"
expect_failure "an invalid config fails" \
  '{"deb": ' deb "not valid JSON"
expect_failure "a format with no key in the config fails" \
  '{"deb": {"remove": ["fedora"]}}' rpm 'no "remove" list'
expect_failure "a remove list that is not strings fails" \
  '{"deb": {"remove": [1]}}' deb 'no "remove" list'
expect_failure "an absolute pattern fails" \
  '{"deb": {"remove": ["fedora", "/etc"]}}' deb "must be relative"
expect_failure "a pattern with .. fails" \
  '{"deb": {"remove": ["fedora", "src/../../x"]}}' deb "must be relative"
expect_failure "an empty pattern fails" \
  '{"deb": {"remove": ["fedora", ""]}}' deb "must be relative"

if [ $FAILED -ne 0 ]; then
  echo "Some tests failed."
  exit 1
fi
echo "All tests passed."
