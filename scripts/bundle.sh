#!/usr/bin/env bash
# bundle.sh: assembles build/multi-scale.app from the release build and signs it.
#
# `MULTI_SCALE_SIGNING_IDENTITY` names the signer when set. Otherwise the
# stable local identity made by `make signing-identity` is used when present,
# and the bundle falls back to ad-hoc signing.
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
#   build/multi-scale.app/Contents/Resources/AppIcon.icns          the Finder and Dock icon
#   build/multi-scale.app/Contents/Resources/multi-scale_MultiScaleCore.bundle  interface translations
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
readonly icon_source="$root/Resources/AppIcon.png"
readonly local_identity="multi-scale local development"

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
if [[ ! -f "$icon_source" ]]; then
  fail "Resources/AppIcon.png is missing" "restore it with \`git checkout -- Resources/AppIcon.png\`"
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
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$plist_source" "$app/Contents/Info.plist"
cp "$release_dir/multi-scale" "$app/Contents/MacOS/multi-scale"
cp "$release_dir/multi-scale-keeper" "$app/Contents/MacOS/multi-scale-keeper"
if [[ ! -d "$release_dir/multi-scale_MultiScaleCore.bundle" ]]; then
  echo "missing $release_dir/multi-scale_MultiScaleCore.bundle; run swift build -c release first" >&2
  exit 1
fi
cp -R "$release_dir/multi-scale_MultiScaleCore.bundle" "$app/Contents/Resources/"
printf 'APPL????' >"$app/Contents/PkgInfo"

# The icon source is one 1024 px PNG; the bundle carries the icns that macOS
# asks for. iconutil accepts only this exact set of file names and sizes.
readonly iconset="$root/build/AppIcon.iconset"
readonly icns="$root/build/AppIcon.icns"
rm -rf "$iconset"
mkdir -p "$iconset"
while read -r pixels name; do
  if ! sips -z "$pixels" "$pixels" "$icon_source" --out "$iconset/$name" >/dev/null 2>&1; then
    fail "sips could not write $name from Resources/AppIcon.png" "check that Resources/AppIcon.png is a readable PNG, then rerun \`make bundle\`"
  fi
done <<'ICON_SIZES'
16 icon_16x16.png
32 icon_16x16@2x.png
32 icon_32x32.png
64 icon_32x32@2x.png
128 icon_128x128.png
256 icon_128x128@2x.png
256 icon_256x256.png
512 icon_256x256@2x.png
512 icon_512x512.png
1024 icon_512x512@2x.png
ICON_SIZES
if ! iconutil -c icns "$iconset" -o "$icns" 2>/dev/null; then
  fail "iconutil could not make build/AppIcon.icns" "run \`iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns\` to see the reason"
fi
cp "$icns" "$app/Contents/Resources/AppIcon.icns"

# Nested code is signed before the bundle that contains it: the keeper first,
# then the app, whose signature seals the keeper's. A stable identity keeps the
# designated requirement stable across rebuilds; ad hoc is the fallback for a
# machine where `make signing-identity` never ran.
signer="${MULTI_SCALE_SIGNING_IDENTITY:-}"
if [[ -z "$signer" ]] && security find-identity -v -p codesigning 2>/dev/null | grep -F "\"$local_identity\"" >/dev/null; then
  signer="$local_identity"
fi
if [[ -n "$signer" ]]; then
  signing_description="$signer"
else
  signer="-"
  signing_description="ad-hoc"
fi
if ! codesign --force --sign "$signer" --identifier "$bundle_id.keeper" "$app/Contents/MacOS/multi-scale-keeper" 2>/dev/null; then
  fail "codesign could not sign Contents/MacOS/multi-scale-keeper as $signing_description" "run \`codesign --force --sign $signer build/multi-scale.app/Contents/MacOS/multi-scale-keeper\` to see the reason"
fi
if ! codesign --force --sign "$signer" --identifier "$bundle_id" "$app" 2>/dev/null; then
  fail "codesign could not sign build/multi-scale.app as $signing_description" "run \`codesign --force --sign $signer --identifier $bundle_id build/multi-scale.app\` to see the reason"
fi
if ! codesign --verify --strict "$app" 2>/dev/null; then
  fail "the signature of build/multi-scale.app does not verify" "run \`codesign --verify --strict --verbose=2 build/multi-scale.app\` to see the reason"
fi

echo "==> Bundled build/multi-scale.app ($tool_version, signed as $bundle_id with $signing_description)"
