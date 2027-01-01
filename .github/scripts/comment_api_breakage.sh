#!/usr/bin/env bash
set -euo pipefail

marker='<!-- public-api-check -->'
comments=repos/$GITHUB_REPOSITORY/issues/$PULL_REQUEST/comments
run_url=$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID
artifacts_url=$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/pull/$PULL_REQUEST/artifacts

publish_changes() {
  local page
  page=$(mktemp)
  {
    printf '<!doctype html>\n<meta charset="utf-8">\n<title>Public API changes</title>\n'
    printf '<style>:root{color-scheme:light dark}pre{white-space:pre-wrap;overflow-wrap:anywhere}'
    printf 'ins,del{display:block;text-decoration:none}ins{background:#2da44e33}del{background:#cf222e33}</style>\n<pre>'
    sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' "$CHANGES" \
      | sed -e 's|^+.*|<ins>&</ins>|' -e 's|^-.*|<del>&</del>|' \
      | tr -d '\n'
    printf '</pre>\n'
  } > "$page"
  gh api --method PUT "repos/$GITHUB_REPOSITORY/pulls/$PULL_REQUEST/artifacts/public-api-changes" \
    -H 'X-GitHub-Api-Version: 2026-03-10' \
    -f type=embedded_html -f commit_oid="$HEAD_SHA" -F body=@"$page" --jq .number
}

result=$(sed '/<details/,$d' "$REPORT")
if [ -s "$CHANGES" ]; then
  list="$run_url"
  if number=$(publish_changes); then
    list=$artifacts_url/$number
  fi
  result+=$'\n\n'"[All changes of public declarations]($list). Look there for an added \`@MainActor\`, a lost \`@objc\` or a raised minimum iOS version: the check does not see them."
fi
comment=$(printf '%s\n%s\n\nChecked %s, [job summary](%s).' "$marker" "$result" "$HEAD_SHA" "$run_url")

posted=$(gh api "$comments" --paginate --jq ".[] | select(.user.login == \"github-actions[bot]\" and (.body | startswith(\"$marker\"))) | .id")
if [ -n "$posted" ]; then
  gh api --method PATCH "repos/$GITHUB_REPOSITORY/issues/comments/$posted" --raw-field body="$comment" --jq .html_url
else
  gh api "$comments" --raw-field body="$comment" --jq .html_url
fi
