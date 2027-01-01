#!/usr/bin/env bash
set -euo pipefail

if [ $# -ne 2 ]; then
  echo "usage: $0 <checkout of the release tag> <pod name>" >&2
  exit 64
fi

readonly PODSPEC_DIR="$1"
readonly POD_NAME="$2"
readonly REPO_NAME="mindbox-specs"
readonly REPO_URL="https://github.com/mindbox-cloud/Specs.git"
readonly REPO_DIR="${CP_REPOS_DIR:-$HOME/.cocoapods/repos}/$REPO_NAME"
readonly CDN_URL="https://cdn.cocoapods.org/"

CHECKED_OUT_COMMIT="$(git -C "$PODSPEC_DIR" rev-parse 'HEAD^{commit}')"
readonly CHECKED_OUT_COMMIT

tag_commit() {
  git -C "$PODSPEC_DIR" fetch --quiet --depth=1 origin "refs/tags/$1" &&
    git -C "$PODSPEC_DIR" rev-parse 'FETCH_HEAD^{commit}'
}

if [ -d "$REPO_DIR" ]; then
  pod repo update "$REPO_NAME"
else
  pod repo add "$REPO_NAME" "$REPO_URL"
fi

podspec="$PODSPEC_DIR/$POD_NAME.podspec"
version="$(pod ipc spec "$podspec" | ruby -rjson -e 'puts JSON.parse(STDIN.read).fetch("version")')"
if [ "$(tag_commit "$version")" != "$CHECKED_OUT_COMMIT" ]; then
  echo "$PODSPEC_DIR is not at tag $version; publish from the release tag." >&2
  exit 1
fi
if [ -d "$REPO_DIR/$POD_NAME/$version" ]; then
  echo "$POD_NAME $version is already in $REPO_URL, skipping."
  exit 0
fi
pod repo push "$REPO_NAME" "$podspec" --use-json --allow-warnings --sources="$REPO_NAME,$CDN_URL"
