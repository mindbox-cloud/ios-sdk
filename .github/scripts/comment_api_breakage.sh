#!/usr/bin/env bash
set -euo pipefail

marker='<!-- public-api-check -->'
longest_comment=60000
comments=repos/$GITHUB_REPOSITORY/issues/$PULL_REQUEST/comments
run_url=$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID

result=$(sed 's/<details open>/<details>/' "$REPORT")
if [ "${#result}" -gt "$longest_comment" ]; then
  result=$(sed '/<details/,$d' <<< "$result")$'\n\nThe list of all changed declarations does not fit here, read it in the job summary.'
fi
comment=$(printf '%s\n%s\n\nChecked %s, [job summary](%s).' "$marker" "$result" "$HEAD_SHA" "$run_url")

posted=$(gh api "$comments" --paginate --jq ".[] | select(.user.login == \"github-actions[bot]\" and (.body | startswith(\"$marker\"))) | .id")
if [ -n "$posted" ]; then
  gh api --method PATCH "repos/$GITHUB_REPOSITORY/issues/comments/$posted" --raw-field body="$comment" --jq .html_url
else
  gh api "$comments" --raw-field body="$comment" --jq .html_url
fi
