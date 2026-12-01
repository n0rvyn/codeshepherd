#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

version_pattern='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
if [[ $# != 1 || ! $1 =~ $version_pattern ]]; then
  printf 'Usage: bash Tools/BumpVersion.sh <major.minor.patch>\n' >&2
  exit 2
fi
version="$1"
command -v xcodegen >/dev/null || { printf 'XcodeGen is required.\n' >&2; exit 1; }

spec=project.yml
project=CodeShepherd.xcodeproj/project.pbxproj
current_version="$(awk -F '"' '/^[[:space:]]+MARKETING_VERSION: / { print $2 }' "$spec")"
current_build="$(awk -F '"' '/^[[:space:]]+CURRENT_PROJECT_VERSION: / { print $2 }' "$spec")"
if [[ ! $current_version =~ $version_pattern || ! $current_build =~ ^[1-9][0-9]*$ ]]; then
  printf 'Expected one marketing version and one positive integer build number in %s.\n' "$spec" >&2
  exit 1
fi

if ! awk -v current="$current_version" -v next_version="$version" 'BEGIN {
  split(current, old, ".")
  split(next_version, requested, ".")
  for (i = 1; i <= 3; i++) {
    if (requested[i] + 0 > old[i] + 0) exit 0
    if (requested[i] + 0 < old[i] + 0) exit 1
  }
  exit 1
}'; then
  printf 'The new version must be greater than %s.\n' "$current_version" >&2
  exit 2
fi
build=$((current_build + 1))

backup="$(mktemp -d)"
cp "$spec" "$backup/project.yml"
cp "$project" "$backup/project.pbxproj"
updated=false
cleanup() {
  if [[ "$updated" == false ]]; then
    cp "$backup/project.yml" "$spec"
    cp "$backup/project.pbxproj" "$project"
  fi
  rm -f "$backup/project.yml" "$backup/project.pbxproj"
  rmdir "$backup"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

sed -i '' -E \
  -e "s/^([[:space:]]+MARKETING_VERSION: ).*/\\1\"$version\"/" \
  -e "s/^([[:space:]]+CURRENT_PROJECT_VERSION: ).*/\\1\"$build\"/" "$spec"
xcodegen generate
updated=true

printf 'CodeShepherd %s (build %s) → %s (build %s)\n' "$current_version" "$current_build" "$version" "$build"
