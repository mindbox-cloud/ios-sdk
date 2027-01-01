#!/usr/bin/env bash
set -euo pipefail

cd "$1"
git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
git add --all
# Swift Package Manager clones every branch, so this one stays a single commit.
git commit --amend --reset-author -m "CI history"
git push --force-with-lease=ci-history:origin/ci-history origin HEAD:ci-history
