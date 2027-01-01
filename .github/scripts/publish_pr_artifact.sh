#!/usr/bin/env bash
set -euo pipefail

name=$1
markdown=$2

gh api --method PUT "repos/$GITHUB_REPOSITORY/pulls/$PULL_REQUEST/artifacts/$name" \
  -H 'X-GitHub-Api-Version: 2026-03-10' \
  -f commit_oid="$HEAD_SHA" -F body=@"$markdown" --jq '"Published \(.name), number \(.number)"'
