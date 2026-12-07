#!/bin/bash
set -euo pipefail

notes=${1:-}
if [[ $# != 1 || ! -s "$notes" ]]; then
  printf 'Usage: bash Tools/PublishRelease.sh <release-notes.md>\n' >&2
  exit 2
fi
notes="$(cd "$(dirname "$notes")" && pwd -P)/$(basename "$notes")"
cd "$(dirname "$0")/.."

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

repo=n0rvyn/codeshepherd
version_pattern='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
version="$(awk -F '"' '/^[[:space:]]+MARKETING_VERSION: / { print $2 }' project.yml)"
build="$(awk -F '"' '/^[[:space:]]+CURRENT_PROJECT_VERSION: / { print $2 }' project.yml)"
[[ "$version" =~ $version_pattern && "$build" =~ ^[1-9][0-9]*$ ]] || fail 'Invalid app version or build number.'
[[ -z "$(git status --porcelain)" ]] || fail 'Commit the release inputs and start from a clean checkout.'
commit="$(git rev-parse HEAD)"
[[ "$(gh api "repos/$repo" --jq .private)" == false ]] || fail 'The canonical repository must be public.'
[[ "$(gh api "repos/$repo/git/ref/heads/main" --jq .object.sha)" == "$commit" ]] ||
  fail 'Build and publish from the current commit on the canonical main branch.'

tag="v$version"
asset="CodeShepherd-$version.zip"
cask=Casks/codeshepherd.rb
release_root="$PWD/.build/distribution"
output="$release_root/$tag"
release_info() {
  gh api --paginate --slurp "repos/$repo/releases?per_page=100" |
    jq -c --arg tag "$tag" 'flatten | map(select(.tag_name == $tag)) | first // null'
}

current_cask="$(awk -F '"' '/^  version "/ {print $2}' "$cask")"
awk -v current="$current_cask" -v next_version="$version" 'BEGIN {
  if (split(current, old, ".") != 3) exit 1
  split(next_version, requested, ".")
  for (i = 1; i <= 3; i++) {
    if (old[i] < 0 || old[i] !~ /^[0-9]+$/) exit 1
    if (requested[i] + 0 > old[i] + 0) exit 0
    if (requested[i] + 0 < old[i] + 0) exit 1
  }
}' || fail 'The committed release version is older than the cask.'
existing="$(release_info)"
if [[ "$existing" != null && ! -d "$output" ]]; then
  fail "$tag already exists. Resume only with the original prepared artifacts in $output."
fi

# Stage each verified package before making any changes on GitHub.
if [[ ! -d "$output" ]]; then
  if [[ -n "${CODESHEPHERD_NOTARY_PROFILE:-}" ]]; then
    notary_auth=(--keychain-profile "$CODESHEPHERD_NOTARY_PROFILE")
  else
    : "${CODESHEPHERD_NOTARY_KEY:?Set a Notary Keychain profile or an existing API key path.}"
    : "${CODESHEPHERD_NOTARY_KEY_ID:?Set the existing API key ID.}"
    notary_auth=(--key "$CODESHEPHERD_NOTARY_KEY" --key-id "$CODESHEPHERD_NOTARY_KEY_ID")
    if [[ -n "${CODESHEPHERD_NOTARY_ISSUER:-}" ]]; then
      notary_auth+=(--issuer "$CODESHEPHERD_NOTARY_ISSUER")
    fi
  fi
  : "${CODESHEPHERD_SIGNING_IDENTITY:?Set the Developer ID Application identity (name or fingerprint).}"
  mkdir -p "$release_root"
  work="$(mktemp -d "$release_root/$tag.XXXXXX")"
  derived="$work/Xcode"
  printf 'Build and packaging logs: %s\n' "$work"
  AGENTTRACTER_RELEASE_DERIVED_DATA="$derived" bash Tools/Release.sh 2>&1 | tee "$work/build.log"
  app="$work/CodeShepherd.app"
  ditto "$derived/Build/Products/Release/CodeShepherd.app" "$app"
  plist="$app/Contents/Info.plist"
  [[ "$(plutil -extract CFBundleShortVersionString raw "$plist")" == "$version" &&
     "$(plutil -extract CFBundleVersion raw "$plist")" == "$build" &&
     "$(plutil -extract CFBundleIdentifier raw "$plist")" == com.norvyn.CodeShepherd ]] ||
    fail 'The built app does not match the committed release version, build or bundle identifier.'

  lipo "$app/Contents/MacOS/CodeShepherd" -verify_arch x86_64 arm64
  otool -arch all -l "$app/Contents/MacOS/CodeShepherd" > "$work/load-commands.log"
  if awk '/cmd LC_RPATH/ { rpath=1; next } rpath && $1=="path" {print $2; rpath=0}' "$work/load-commands.log" |
      grep -E '/Toolchains/|/CommandLineTools/' > "$work/unexpected-rpaths.log"; then
    fail 'The release app points to a local toolchain runtime.'
  fi
  runtime="$app/Contents/Resources/ClaudeCode"
  cmp "$runtime/bridge.mjs" Tools/ClaudeCode/bridge.mjs
  test -s "$runtime/node_modules/@anthropic-ai/claude-agent-sdk/LICENSE.md"
  find "$runtime" -type f \( -name claude -o -name node \) > "$work/unexpected-runtime-files.log"
  [[ ! -s "$work/unexpected-runtime-files.log" ]] || fail 'The app unexpectedly bundles an external CLI.'

  # Bundle notices from the pinned SwiftPM checkouts used for this build.
  license_dir="$app/Contents/Resources/Licenses"
  mkdir -p "$license_dir"
  cp LICENSE "$license_dir/CodeShepherd.txt"
  cp CodeShepherd/OTLPBindings/OpenTelemetry-LICENSE.txt "$license_dir/OpenTelemetry.txt"
  pins="$(jq -er '.pins[] | [.identity, .state.revision] | @tsv' CodeShepherd.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved)"
  [[ -n "$pins" ]] || fail 'The SwiftPM lockfile has no pinned dependencies.'
  while IFS=$'\t' read -r dependency revision; do
    checkout="$derived/SourcePackages/checkouts/$dependency"
    [[ -d "$checkout/.git" || -f "$checkout/.git" ]] || fail "Missing checkout for $dependency."
    [[ "$(git -C "$checkout" rev-parse HEAD)" == "$revision" ]] || fail "Unexpected revision for $dependency."
    notices=("$checkout"/[Ll][Ii][Cc][Ee][Nn][Ss][Ee]* "$checkout"/[Nn][Oo][Tt][Ii][Cc][Ee]*)
    mkdir -p "$license_dir/$dependency"
    for notice in "${notices[@]}"; do
      if [[ -f "$notice" ]]; then cp "$notice" "$license_dir/$dependency/"; fi
    done
    [[ -n "$(ls -A "$license_dir/$dependency")" ]] || fail "Missing license or notice for $dependency."
  done <<< "$pins"

  if [[ -d "$app/Contents/Frameworks" ]]; then
    while IFS= read -r -d '' library; do
      codesign --force --options runtime --timestamp --sign "$CODESHEPHERD_SIGNING_IDENTITY" "$library"
    done < <(find "$app/Contents/Frameworks" -type f -name '*.dylib' -print0)
  fi
  codesign --force --options runtime --timestamp --sign "$CODESHEPHERD_SIGNING_IDENTITY" "$app"
  codesign --verify --deep --strict "$app"
  codesign -dv --verbose=4 "$app" > "$work/signature.log" 2>&1
  grep -q '^Authority=Developer ID Application:' "$work/signature.log" || fail 'Developer ID Application signature required.'

  ditto -c -k --sequesterRsrc --keepParent "$app" "$work/notary-submission.zip"
  xcrun notarytool submit "$work/notary-submission.zip" "${notary_auth[@]}" --wait --output-format json > "$work/notary-result.json"
  jq -e '.status == "Accepted"' "$work/notary-result.json" >/dev/null || fail "Notarization failed. See $work/notary-result.json."
  xcrun stapler staple "$app"
  xcrun stapler validate "$app"
  spctl --assess --type execute "$app"
  ditto -c -k --sequesterRsrc --keepParent "$app" "$work/$asset"
  ditto -x -k "$work/$asset" "$work/extracted"
  signed="$work/extracted/CodeShepherd.app"
  codesign --verify --deep --strict "$signed"
  xcrun stapler validate "$signed"
  cmp "$app/Contents/MacOS/CodeShepherd" "$signed/Contents/MacOS/CodeShepherd"

  dsym="$derived/Build/Products/Release/CodeShepherd.app.dSYM"
  dwarfdump --uuid "$app/Contents/MacOS/CodeShepherd" | awk '{print $2, $3}' | sort > "$work/app-uuids.txt"
  dwarfdump --uuid "$dsym" | awk '{print $2, $3}' | sort > "$work/dsym-uuids.txt"
  cmp "$work/app-uuids.txt" "$work/dsym-uuids.txt"
  ditto "$dsym" "$work/CodeShepherd.app.dSYM"
  (cd "$work" && shasum -a 256 "$asset" > "$asset.sha256")
  printf '%s\n' "$commit" > "$work/source-commit"
  # Finalize only after all checks pass. An interrupted attempt stays in its work directory.
  python3 -c 'import os, sys; os.rename(sys.argv[1], sys.argv[2])' "$work" "$output"
fi

[[ "$(cat "$output/source-commit")" == "$commit" ]] || fail 'Prepared artifacts belong to a different commit.'
(cd "$output" && shasum -a 256 -c "$asset.sha256")
zip_digest="$(shasum -a 256 "$output/$asset" | awk '{print $1}')"
sidecar_digest="$(shasum -a 256 "$output/$asset.sha256" | awk '{print $1}')"

# Publish or resume the exact prepared artifacts without overwriting an existing asset.
[[ "$(gh api "repos/$repo/git/ref/heads/main" --jq .object.sha)" == "$commit" ]] ||
  fail 'Canonical main changed during preparation. Review before publishing this build.'
remote_tag="$(gh api "repos/$repo/git/matching-refs/tags/$tag" --jq ".[] | select(.ref == \"refs/tags/$tag\") | .object.sha")"
if [[ -z "$remote_tag" ]]; then
  git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push "https://github.com/$repo.git" "$commit:refs/tags/$tag"
else
  [[ "$remote_tag" == "$commit" ]] || fail "$tag already points to a different commit."
fi

existing="$(release_info)"
if [[ "$existing" == null ]]; then
  gh release create "$tag" --repo "$repo" --verify-tag --draft --title "CodeShepherd $tag" --notes-file "$notes"
  existing="$(release_info)"
fi
for filename in "$asset" "$asset.sha256"; do
  if ! jq -e --arg file "$filename" '.assets | any(.name == $file)' <<< "$existing" >/dev/null; then
    jq -e '.draft' <<< "$existing" >/dev/null || fail "Published release is missing $filename."
    gh release upload "$tag" "$output/$filename" --repo "$repo"
  fi
done
existing="$(release_info)"
jq -e --arg zip "$asset" --arg digest "sha256:$zip_digest" --arg checksum "sha256:$sidecar_digest" '
  (.assets | any(.name == $zip and .digest == $digest)) and
  (.assets | any(.name == ($zip + ".sha256") and .digest == $checksum))
' <<< "$existing" >/dev/null || fail 'GitHub release assets differ from the verified local files.'
if jq -e '.draft' <<< "$existing" >/dev/null; then
  gh release edit "$tag" --repo "$repo" --draft=false --latest
fi
[[ "$(gh api "repos/$repo/releases/latest" --jq .tag_name)" == "$tag" ]] || fail "$tag is not the latest public release."

# Advance Homebrew only when the tagged ZIP is available and has the expected digest.
public_digest="$(curl --fail --silent --show-error --location --retry 3 "https://github.com/$repo/releases/download/$tag/$asset" | shasum -a 256 | awk '{print $1}')"
[[ "$public_digest" == "$zip_digest" ]] || fail 'The public ZIP differs from the verified archive.'
cask_info="$(gh api "repos/$repo/contents/$cask?ref=main")"
cask_sha="$(jq -er .sha <<< "$cask_info")"
jq -er .content <<< "$cask_info" | base64 --decode > "$output/cask-before.rb"
python3 - "$output/cask-before.rb" "$output/cask-after.rb" "$version" "$zip_digest" <<'PY'
import re
import sys
from pathlib import Path

source, destination, version, checksum = sys.argv[1:]
text = Path(source).read_text()
match = re.search(r'^  version "(\d+\.\d+\.\d+)"$', text, re.MULTILINE)
assert match is not None
assert tuple(map(int, match[1].split("."))) <= tuple(map(int, version.split("."))), "Cask already has a newer version."
updated, versions = re.subn(r'(?m)^  version "[^"]+"$', f'  version "{version}"', text)
updated, checksums = re.subn(r'(?m)^  sha256 "[a-f0-9]{64}"$', f'  sha256 "{checksum}"', updated)
assert versions == checksums == 1
assert 'https://github.com/n0rvyn/codeshepherd/releases/download/v#{version}/CodeShepherd-#{version}.zip' in text
Path(destination).write_text(updated)
PY
ruby -c "$output/cask-after.rb"
if ! cmp -s "$output/cask-before.rb" "$output/cask-after.rb"; then
  jq -n --arg message "chore(cask): update CodeShepherd to $version" --arg sha "$cask_sha" \
    --arg content "$(base64 < "$output/cask-after.rb" | tr -d '\n')" \
    '{message: $message, branch: "main", sha: $sha, content: $content}' |
    gh api --method PUT "repos/$repo/contents/$cask" --input - --jq .commit.sha
fi
gh api "repos/$repo/contents/$cask?ref=main" --jq .content | base64 --decode | cmp - "$output/cask-after.rb"
printf 'Published https://github.com/%s/releases/tag/%s\nEvidence: %s\n' "$repo" "$tag" "$output"
