#!/bin/bash

checkout() {
  set -e

  echo "::group::Cloning $PACKAGE_NAME on ref: $PACKAGE_REF"

  if [ -z "$PACKAGE_URL" ]; then
    echo "Error: package model is invalid. Model field 'source' undefined, aborting."
    exit 1
  fi

  if [ -d "$PKG_BUILD_PATH/$PACKAGE_NAME" ]; then
    echo "Deleting existing repo, $PACKAGE_NAME"
    rm -Rfv "${PKG_BUILD_PATH:?}/$PACKAGE_NAME"
  fi

  if [ ! -d "$PKG_BUILD_PATH" ]; then
    echo "Creating build directory $PKG_BUILD_PATH"

    mkdir -p "$PKG_BUILD_PATH" || {
      echo "Error: failed to create build dir $PKG_BUILD_PATH, aborting."
      exit 1
    }
  fi

  # The commit to build: the one the manifest records for the package (see
  # build_packages() in main.sh), whatever its ref names by now. Without a
  # manifest (local-build.sh) the ref is built, which may itself be a commit
  # id (see resolve_package_ref() in main.sh).
  local commit="${PACKAGE_COMMIT:-}"

  cd "$PKG_BUILD_PATH" || exit
  if [ -z "$commit" ] && [[ "$PACKAGE_REF" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]] &&
    ! git ls-remote --exit-code "$PACKAGE_URL" "refs/heads/$PACKAGE_REF" "refs/tags/$PACKAGE_REF" >/dev/null; then
    commit="$PACKAGE_REF"
  fi

  if [ -n "$commit" ]; then
    # "git clone -b" doesn't take a commit id, and the commit may not be on
    # any branch or tag anymore: check it out after cloning, fetching it by
    # its id if the clone doesn't have it.
    echo "Checking out commit $commit"
    git clone --no-checkout "$PACKAGE_URL" "$PACKAGE_NAME"
    if ! git -C "$PACKAGE_NAME" cat-file -e "$commit^{commit}" 2>/dev/null; then
      git -C "$PACKAGE_NAME" fetch origin "$commit"
    fi
    git -C "$PACKAGE_NAME" checkout -q --detach "$commit"
    git -C "$PACKAGE_NAME" submodule update --init --recursive
  else
    git clone --recursive "$PACKAGE_URL" -b "$PACKAGE_REF" "$PACKAGE_NAME"
  fi

  cd - >/dev/null 2>&1 || exit
  echo "::endgroup::"
}

# prune_source <format> [config]
#
# Remove from the package checkout in the current directory the files that the
# <format> builder must not see: other distros' packaging (Fedora's .copr/,
# fedora/, .packit.yaml) and git metadata. Run it in stage_source(), before the
# .orig.tar.gz is made, so that the tarball and the tree debuild builds from
# never contain them, and after update_changelog(), the last step that needs
# .git.
#
# The patterns are the "remove" list of <format> in [config], by default
# $GIT_REPO_PATH/stage/source-prune.json. They are bash globs, relative to the
# checkout root, expanded with globstar, dotglob and nullglob. A match that is a
# directory is removed with everything in it. debian/ and everything in it are
# never removed. A pattern that matches nothing is a no-op.
#
# Fails, without removing anything, if <format> is empty, the config is missing
# or invalid, <format> has no "remove" list, or a pattern is absolute or has a
# ".." component. Fails if a match resolves outside the checkout (through a
# symlinked directory). A symlink that matches is removed as a link, never
# followed.
prune_source() {
  local format="${1:-}"
  local config="${2:-${GIT_REPO_PATH:-}/stage/source-prune.json}"

  if [ -z "$format" ]; then
    echo "Error: prune_source: no packaging format given (is PACKAGE_FORMAT set by the extension?), aborting." >&2
    return 1
  fi
  if [ ! -f "$config" ]; then
    echo "Error: prune_source: config $config not found, aborting." >&2
    return 1
  fi
  if ! jq -e . "$config" >/dev/null 2>&1; then
    echo "Error: prune_source: config $config is not valid JSON, aborting." >&2
    return 1
  fi
  if ! jq -e --arg f "$format" '.[$f].remove | type == "array" and all(type == "string")' "$config" >/dev/null 2>&1; then
    echo "Error: prune_source: config $config has no \"remove\" list of strings for format \"$format\", aborting." >&2
    return 1
  fi

  local -a patterns=()
  local pattern
  while IFS= read -r pattern; do
    patterns+=("$pattern")
  done < <(jq -r --arg f "$format" '.[$f].remove[]' "$config")

  for pattern in "${patterns[@]}"; do
    if [ -z "$pattern" ] || [[ "$pattern" == /* ]] || [[ "/$pattern/" == */../* ]]; then
      echo "Error: prune_source: pattern \"$pattern\" for format \"$format\" must be relative to the checkout root, without \"..\", aborting." >&2
      return 1
    fi
  done

  local root
  root=$(pwd -P)

  local saved_shopt
  saved_shopt=$(shopt -p globstar dotglob nullglob)
  shopt -s globstar dotglob nullglob

  local status=0 match parent old_ifs
  local -a matches
  for pattern in "${patterns[@]}"; do
    # Unquoted on purpose, to expand the glob. An empty IFS keeps a pattern
    # with spaces one word.
    old_ifs="$IFS"
    IFS=
    # shellcheck disable=SC2206
    matches=($pattern)
    IFS="$old_ifs"

    for match in "${matches[@]}"; do
      match="${match#./}"
      case "$match" in
        "" | . | ..) continue ;;
        debian | debian/*) continue ;;
      esac
      # Already gone with a directory removed before it.
      if [ ! -e "$match" ] && [ ! -L "$match" ]; then
        continue
      fi
      if ! parent=$(cd "$(dirname "$match")" 2>/dev/null && pwd -P) ||
        { [ "$parent" != "$root" ] && [[ "$parent" != "$root"/* ]]; }; then
        echo "Error: prune_source: $match (pattern \"$pattern\") is outside the checkout $root, aborting." >&2
        status=1
        break 2
      fi
      # debian/ reached through a symlinked directory.
      if [ "$parent" == "$root/debian" ] || [[ "$parent" == "$root/debian/"* ]]; then
        continue
      fi
      rm -rf -- "$match"
      echo "Removed $root/$match before building ($format packaging: \"$pattern\")."
    done
  done

  eval "$saved_shopt"
  return $status
}
