# Releasing multi-scale

A release is a zip of `multi-scale.app`, signed with Developer ID, notarized by Apple and stapled. The workflow `.github/workflows/release.yml` runs the same path on a version tag; `make release` runs it locally.

## One-time credentials

The repository needs these secrets for the workflow:

- `DEVELOPER_ID_P12_BASE64`: `base64 -i developer-id.p12` of the Developer ID Application certificate with its private key.
- `DEVELOPER_ID_P12_PASSWORD`: the password of that `.p12`.
- `KEYCHAIN_PASSWORD`: a fresh password for the temporary keychain the workflow creates.
- `ASC_KEY_BASE64`: `base64 -i AuthKey_<id>.p8` of an App Store Connect API key that can submit notarizations.
- `ASC_KEY_ID`: the `<id>` in the key's file name.
- `ASC_ISSUER_ID`: the issuer UUID shown in App Store Connect → Users and Access → Integrations → App Store Connect API.

Never commit the `.p12` or `.p8`. The workflow decodes them into files that exist only for one step.

## Local verification

When the certificate is in the login keychain and the App Store Connect key is on disk:

Set `MULTI_SCALE_NOTARY_KEY` to the key path, `MULTI_SCALE_NOTARY_KEY_ID` to the key id and `MULTI_SCALE_NOTARY_ISSUER` to the issuer UUID, then run `make release`.

The command writes `build/multi-scale-<version>.zip` and prints its SHA-256. It verifies the signature, Apple's acceptance, the stapled ticket and Gatekeeper's assessment before it writes the final zip.

For a packaging dry run only, `MULTI_SCALE_SKIP_NOTARIZE=1 make release` signs and zips without notarizing. Its output is not a release artifact.

## Tagging a release

1. Update `MultiScaleVersion.current`, `CFBundleShortVersionString` and `CHANGELOG.md` to the same version.
2. Merge the release pull request and fast-forward `main`.
3. Tag the merge commit as `v<version>` and push the tag.
4. The Release workflow publishes `multi-scale-<version>.zip` on that GitHub Release.
5. Update the `multi-scale` cask in `laststance/homebrew-tap` with the version and SHA-256 printed by the release step.
