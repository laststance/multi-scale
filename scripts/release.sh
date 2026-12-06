#!/usr/bin/env bash
# release.sh: builds, signs, notarizes, staples and zips multi-scale for release.
#
# Why: Gatekeeper trusts a Developer ID signature only when Apple has notarized
# the exact artifact. The zip made after stapling is the artifact users download.
#
# Required environment for notarization, in one of two shapes:
#   MULTI_SCALE_NOTARY_KEYCHAIN_PROFILE  a notarytool keychain profile stored once
#     with `xcrun notarytool store-credentials`. This is the path for a release
#     cut by hand on the signing machine.
# or the App Store Connect key triple, which suits automation:
#   MULTI_SCALE_NOTARY_KEY       path to the App Store Connect AuthKey .p8
#   MULTI_SCALE_NOTARY_KEY_ID    the key id in the file name
#   MULTI_SCALE_NOTARY_ISSUER    the issuer UUID from App Store Connect
#
# Optional environment:
#   MULTI_SCALE_SIGNING_IDENTITY the Developer ID Application identity. Without
#     it, the first identity whose name starts "Developer ID Application:" is used.
#   MULTI_SCALE_SKIP_NOTARIZE=1  sign and package without notarizing; the result
#     is for testing the packaging path only, not for release.
#
# The output is build/multi-scale-<version>.zip. Every failure prints what
# failed and the fix on the last line, and exits 1. Nothing outside build/ is
# changed.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly root
readonly app="$root/build/multi-scale.app"
readonly release_dir="$root/.build/release"
readonly bundle_id="io.laststance.multi-scale"

fail() {
  {
    echo "release: $1"
    echo "  fix: $2"
  } >&2
  exit 1
}

cd "$root"

printf '==> Building release binaries ... '
if ! swift build -c release >/dev/null 2>&1; then
  echo failed
  fail "\`swift build -c release\` failed" "run \`make build\` to see the compiler error, fix it, then rerun \`make release\`"
fi
echo done
scripts/bundle.sh >/dev/null

signer="${MULTI_SCALE_SIGNING_IDENTITY:-}"
if [[ -z "$signer" ]]; then
  signer="$(security find-identity -v -p codesigning 2>/dev/null | sed -nE 's/^[[:space:]]*[0-9]+\) [0-9A-F]+ "(Developer ID Application:.*)"/\1/p' | head -n 1)"
fi
[[ -n "$signer" ]] || fail "no Developer ID Application identity is in the login keychain" "create or import the certificate in Keychain Access, or set MULTI_SCALE_SIGNING_IDENTITY, then rerun \`make release\`"

version_output="$("$release_dir/multi-scale" --version 2>/dev/null)" ||
  fail ".build/release/multi-scale --version did not run" "run \`make build\` and look at its output, then rerun \`make release\`"
version="$(printf '%s\n' "$version_output" | awk '{print $2}')"
[[ -n "$version" ]] || fail "multi-scale --version printed no version" "check MultiScaleVersion.current, then rerun \`make release\`"

# Distribution signatures need the hardened runtime and a secure timestamp.
# Sign nested code before the bundle that seals it.
if ! codesign --force --options runtime --timestamp --sign "$signer" --identifier "$bundle_id.keeper" "$app/Contents/MacOS/multi-scale-keeper" 2>/dev/null; then
  fail "codesign could not sign the keeper with $signer" "run \`codesign --force --options runtime --timestamp --sign \"$signer\" --identifier $bundle_id.keeper build/multi-scale.app/Contents/MacOS/multi-scale-keeper\` to see the reason"
fi
if ! codesign --force --options runtime --timestamp --sign "$signer" --identifier "$bundle_id" "$app" 2>/dev/null; then
  fail "codesign could not sign the app with $signer" "run \`codesign --force --options runtime --timestamp --sign \"$signer\" --identifier $bundle_id build/multi-scale.app\` to see the reason"
fi
codesign --verify --deep --strict --verbose=2 "$app" >/dev/null 2>&1 ||
  fail "the signed app does not verify" "run \`codesign --verify --deep --strict --verbose=2 build/multi-scale.app\` to see the reason"
echo "==> Signed with $signer"

zip="$root/build/multi-scale-$version.zip"
rm -f "$zip"
ditto -c -k --keepParent "$app" "$zip"

if [[ "${MULTI_SCALE_SKIP_NOTARIZE:-}" == "1" ]]; then
  echo "==> Wrote $zip"
  echo "    Notarization was skipped: this zip is not a release artifact."
  shasum -a 256 "$zip"
  exit 0
fi

# notarytool takes its credentials as one argument set either way, so the two
# shapes are resolved once here and every later call shares them.
profile="${MULTI_SCALE_NOTARY_KEYCHAIN_PROFILE:-}"
if [[ -n "$profile" ]]; then
  notary_auth=(--keychain-profile "$profile")
else
  key="${MULTI_SCALE_NOTARY_KEY:-}"
  key_id="${MULTI_SCALE_NOTARY_KEY_ID:-}"
  issuer="${MULTI_SCALE_NOTARY_ISSUER:-}"
  [[ -f "$key" ]] || fail "no notarization credentials: MULTI_SCALE_NOTARY_KEYCHAIN_PROFILE is unset and MULTI_SCALE_NOTARY_KEY does not name a readable AuthKey .p8 file" "store a profile with \`xcrun notarytool store-credentials multi-scale-notarization --key <path-to-AuthKey.p8> --key-id <id> --issuer <uuid>\` and set MULTI_SCALE_NOTARY_KEYCHAIN_PROFILE, or set MULTI_SCALE_NOTARY_KEY, MULTI_SCALE_NOTARY_KEY_ID and MULTI_SCALE_NOTARY_ISSUER, then rerun \`make release\`"
  [[ -n "$key_id" ]] || fail "MULTI_SCALE_NOTARY_KEY_ID is empty" "set it to the id in AuthKey_<id>.p8, then rerun \`make release\`"
  [[ -n "$issuer" ]] || fail "MULTI_SCALE_NOTARY_ISSUER is empty" "set it to the issuer UUID from App Store Connect, then rerun \`make release\`"
  notary_auth=(--key "$key" --key-id "$key_id" --issuer "$issuer")
fi

echo "==> Notarizing $zip"
submission="$(xcrun notarytool submit "$zip" "${notary_auth[@]}" --wait 2>&1)" ||
  fail "notarytool rejected or could not upload the zip" "run \`xcrun notarytool history ${notary_auth[*]}\` and inspect the newest submission"
printf '%s\n' "$submission" | sed -n '/status:/p' | head -n 1
if ! printf '%s\n' "$submission" | grep -q 'status: Accepted'; then
  id="$(printf '%s\n' "$submission" | sed -nE 's/^[[:space:]]*id:[[:space:]]*([[:xdigit:]-]+).*/\1/p' | head -n 1)"
  if [[ -n "$id" ]]; then
    xcrun notarytool log "$id" "${notary_auth[@]}" 2>/dev/null | sed -n '1,80p' >&2 || true
  fi
  fail "Apple did not accept the zip for notarization" "fix the first issue in the notarization log above, then rerun \`make release\`"
fi

xcrun stapler staple "$app" >/dev/null 2>&1 ||
  fail "the notarization ticket could not be stapled to the app" "run \`xcrun stapler staple build/multi-scale.app\` to see the reason, then rerun \`make release\`"
xcrun stapler validate "$app" >/dev/null 2>&1 ||
  fail "the stapled ticket does not validate" "run \`xcrun stapler validate build/multi-scale.app\` to see the reason"

# The release zip must contain the stapled app, not the pre-notarization copy.
rm -f "$zip"
ditto -c -k --keepParent "$app" "$zip"

spctl --assess --type execute -vv "$app" >/dev/null 2>&1 ||
  fail "Gatekeeper does not accept the stapled app" "run \`spctl --assess --type execute -vv build/multi-scale.app\` to see the reason"

echo "==> Wrote $zip"
shasum -a 256 "$zip"
