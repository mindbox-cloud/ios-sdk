#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/../.."

modules=(Mindbox MindboxNotifications MindboxLogger)
if [ -n "${WORK:-}" ]; then
  mkdir -p "$WORK"
  work=$(cd "$WORK" && pwd)
else
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
fi

report() {
  tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}" "${REPORT:-/dev/null}"
}

fail_as_not_run() {
  echo "::error title=Public API check did not run::$1"
  printf '## Public API check did not run\n\n%s This says nothing about the API itself.\n' "$1" | report
  exit 2
}

last_stable_release() {
  local version
  version=$(git show HEAD:SDKVersionProvider/SDKVersionProvider.swift | sed -nE 's/.*sdkVersion = "([0-9]+\.[0-9]+\.[0-9]+).*/\1/p')
  { git tag --list | grep -xE '[0-9]+\.[0-9]+\.[0-9]+'; echo "$version"; } \
    | sort -V \
    | awk -v version="$version" '$0 == version { found = previous } { previous = $0 } END { print found }'
}

build() {
  local ref=$1 dir=$2
  mkdir -p "$dir/source"
  git archive "$ref" | tar -x -C "$dir/source"
  rm -rf "$dir/source/Mindbox.xcodeproj"
  (
    cd "$dir/source"
    xcodebuild build \
      -quiet \
      -scheme Mindbox-Package \
      -destination 'generic/platform=iOS Simulator' \
      -derivedDataPath "$dir/derived" \
      ARCHS=arm64 \
      COMPILER_INDEX_STORE_ENABLE=NO
  ) || fail_as_not_run "$ref does not build with $(xcodebuild -version | head -n 1)."
}

describe_api() {
  local ref=$1 dir=$2 module
  local target_arguments=(
    -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)"
    -target "arm64-apple-ios$(xcrun --sdk iphonesimulator --show-sdk-version)-simulator"
    -I "$dir/derived/Build/Products/Debug-iphonesimulator"
  )
  grep -oE '\.iOS\([^)]*\)' "$dir/source/Package.swift" | sed 's/^/Minimum version: /' > "$dir/signatures.txt"
  for module in "${modules[@]}"; do
    xcrun swift-api-digester -dump-sdk -abort-on-module-fail -module "$module" "${target_arguments[@]}" -o "$dir/$module.json" \
      || fail_as_not_run "swift-api-digester cannot read $module of $ref."
    mkdir -p "$dir/symbols/$module"
    xcrun swift-symbolgraph-extract -module-name "$module" "${target_arguments[@]}" \
      -minimum-access-level public -skip-synthesized-members -output-dir "$dir/symbols/$module" \
      || fail_as_not_run "swift-symbolgraph-extract cannot read $module of $ref."
    jq -r --arg module "$module" '
      def availability:
        .domain + (
          [del(.domain, .message, .renamed) | to_entries[]
            | " " + .key + (.value | if type == "object" then " \(.major).\(.minor // 0).\(.patch // 0)" else "" end)]
          | join("")
        );
      def other_module: sub("^c:objc\\(cs\\)"; "") | sub("^s:"; "$s");
      def implicit: IN("Swift.Copyable", "Swift.Escapable", "Swift.SendableMetatype");
      def conditions:
        {sameType: " == ", superclass: ": ", conformance: ": "} as $signs
        | [.swiftConstraints[]? | select("Swift.\(.rhs)" | implicit | not) | .lhs + $signs[.kind] + .rhs]
        | if length > 0 then " where " + (sort | join(", ")) else "" end;
      (.symbols | map({key: .identifier.precise, value: (.pathComponents | join("."))}) | from_entries) as $paths
      | ([.relationships[]
        | select(.kind == "conformsTo" or .kind == "inheritsFrom")
        | ($paths[.source] // (.source | other_module)) as $source
        | (.targetFallback // $paths[.target] // (.target | other_module)) as $target
        | select($target | implicit | not)
        | "\($module) \($source): \(if .kind == "conformsTo" then "conforms to" else "inherits from" end) \($target)\(conditions)"] | unique[]),
      (.symbols[]
      | "\($module) \(.pathComponents | join(".")): \([.declarationFragments[].spelling] | join("") | gsub("\\s+"; " "))"
        + ([.availability[]? | " [\(availability)]"] | join("")))
    ' "$dir/symbols/$module"/*.json | xcrun swift-demangle -simplified | LC_ALL=C sort >> "$dir/signatures.txt"
  done
}

baseline=${1:-$(last_stable_release)}
version=${2:-HEAD}
stage=${3:-all}
git rev-parse --quiet --verify "$baseline^{commit}" > /dev/null || fail_as_not_run "There is no commit '$baseline' to compare with."
git rev-parse --quiet --verify "$version^{commit}" > /dev/null || fail_as_not_run "There is no commit '$version' to check."
accepted=.github/accepted-api-breakages.txt
accepted_url=https://github.com/mindbox-cloud/ios-sdk/edit/${GITHUB_HEAD_REF:-${GITHUB_REF_NAME:-develop}}/$accepted

if [[ $stage =~ ^(all|old)$ ]]; then
  build "$baseline" "$work/old"
  describe_api "$baseline" "$work/old"
fi
if [[ $stage =~ ^(all|new)$ ]]; then
  build "$version" "$work/new"
  describe_api "$version" "$work/new"
fi
[[ $stage =~ ^(all|compare)$ ]] || exit 0

echo "Comparing the public API of $(git rev-parse --short "$version^{commit}") with $baseline"

breakages=
for module in "${modules[@]}"; do
  status=0
  output=$(xcrun swift-api-digester -diagnose-sdk -compiler-style-diags -error-on-abi-breakage -ignore-spi-group Internal \
    -breakage-allowlist-path "$accepted" \
    -input-paths "$work/old/$module.json" -input-paths "$work/new/$module.json" 2>&1) || status=$?
  found=$(sed -nE 's/^.*(API breakage: .*)$/\1/p' <<< "$output" | sed -E 's/ \[#[a-z-]+\]$//' | sort -u)
  if [ "$status" -ne 0 ] && [ -z "$found" ]; then
    echo "$output"
    fail_as_not_run "swift-api-digester cannot compare $module."
  fi
  breakages+=${found:+$found$'\n'}
done
breakages=${breakages%$'\n'}

{
  if [ -z "$breakages" ]; then
    printf '## Public API: no unlisted breakage since %s\n' "$baseline"
  else
    printf '## Public API: unlisted breakage since %s\n\n' "$baseline"
    printf 'A client who uses any of these cannot build after the update:\n\n'
    printf '~~~\n// TICKET: reason\n%s\n~~~\n\n' "$breakages"
    printf 'If it is intended, paste the block into [%s](%s) and fill in the ticket and the reason. The next run accepts these lines.\n' "$accepted" "$accepted_url"
  fi
  printf '\n<details open><summary>All changes of public declarations</summary>\n\n'
  printf "The check above does not see an added \`@MainActor\`, a lost \`@objc\` or a raised minimum iOS version. Look for them here.\n\n~~~diff\n"
  diff -U0 "$work/old/signatures.txt" "$work/new/signatures.txt" | grep -vE '^(---|\+\+\+|@@)' | tee "${CHANGES:-/dev/null}" || true
  printf '~~~\n\n</details>\n'
} | report

if [ -n "$breakages" ]; then
  echo "::error title=Public API is broken::$(wc -l <<< "$breakages" | tr -d ' ') change(s) since $baseline, see the job summary"
  exit 1
fi
