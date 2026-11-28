#!/usr/bin/env bash
# bundle.sh: assembles build/multi-scale.app from the release build and signs it ad hoc.
#
# Why: macOS ties a permission grant to an app's identity. An app bundle with
# the bundle id io.laststance.multi-scale gets its own Accessibility and Screen
# Recording grants, and the keeper can start it again through Launch Services
# after a crash, so that restore runs under the app's grants and not under a
# terminal's.
#
# Layout:
#   build/multi-scale.app/Contents/Info.plist              from Resources/Info.plist
#   build/multi-scale.app/Contents/MacOS/multi-scale       the agent and the command line
#   build/multi-scale.app/Contents/MacOS/multi-scale-keeper  holds the virtual displays
#
# Run `swift build -c release` first (`make bundle` does). Every failure prints
# what failed and the fix on the last line, and exits 1.
set -euo pipefail

readonly bundle_id="io.laststance.multi-scale"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly root
readonly release_dir="$root/.build/release"
readonly app="$root/build/multi-scale.app"
readonly plist_source="$root/Resources/Info.plist"

# fail <what> <fix>: the error contract, fix on the last line.
fail() {
  {
    echo "bundle: $1"
    echo "  left changed: nothing outside build/"
    echo "  fix: $2"
  } >&2
  exit 1
}

for binary in multi-scale multi-scale-keeper; do
  if [[ ! -x "$release_dir/$binary" ]]; then
    fail "the release build has no $binary at .build/release/$binary" "run \`make build\`, then \`make bundle\`"
  fi
done
if [[ ! -f "$plist_source" ]]; then
  fail "Resources/Info.plist is missing" "restore it with \`git checkout -- Resources/Info.plist\`"
fi

# The bundle's version must be the version the tool reports, or `--version`
# and Finder's Get Info would disagree.
# Each lookup says so when it fails: under `set -e` a failed command
# substitution would otherwise end the script without a word.
plist_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist_source" 2>/dev/null)" ||
  fail "Resources/Info.plist has no CFBundleShortVersionString that can be read" "restore it with \`git checkout -- Resources/Info.plist\`"
tool_output="$("$release_dir/multi-scale" --version 2>/dev/null)" ||
  fail ".build/release/multi-scale --version did not run" "run \`make build\` and look at its output, then \`make bundle\`"
tool_version="$(printf '%s\n' "$tool_output" | awk '{print $2}')"
if [[ "$plist_version" != "$tool_version" ]]; then
  fail "Resources/Info.plist says version $plist_version, the tool says $tool_version" \
    "set CFBundleShortVersionString in Resources/Info.plist to $tool_version"
fi

# Start from an empty bundle, so that no file of an older build survives.
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$plist_source" "$app/Contents/Info.plist"
cp "$release_dir/multi-scale" "$app/Contents/MacOS/multi-scale"
cp "$release_dir/multi-scale-keeper" "$app/Contents/MacOS/multi-scale-keeper"
printf 'APPL????' >"$app/Contents/PkgInfo"

# Nested code is signed before the bundle that contains it: the keeper first,
# then the app, whose signature seals the keeper's.
if ! codesign --force --sign - --identifier "$bundle_id.keeper" "$app/Contents/MacOS/multi-scale-keeper" 2>/dev/null; then
  fail "codesign could not sign Contents/MacOS/multi-scale-keeper ad hoc" "run \`codesign --force --sign - build/multi-scale.app/Contents/MacOS/multi-scale-keeper\` to see the reason"
fi
if ! codesign --force --sign - --identifier "$bundle_id" "$app" 2>/dev/null; then
  fail "codesign could not sign build/multi-scale.app ad hoc" "run \`codesign --force --sign - --identifier $bundle_id build/multi-scale.app\` to see the reason"
fi
if ! codesign --verify --strict "$app" 2>/dev/null; then
  fail "the signature of build/multi-scale.app does not verify" "run \`codesign --verify --strict --verbose=2 build/multi-scale.app\` to see the reason"
fi

echo "==> Bundled build/multi-scale.app ($tool_version, ad-hoc signed as $bundle_id)"
