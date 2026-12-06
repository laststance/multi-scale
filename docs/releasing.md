# Releasing multi-scale

A release is a zip of `multi-scale.app`, signed with Developer ID, notarized by Apple and stapled. `make release` builds it on the signing machine. There is no CI release workflow: a release is cut by hand where the certificate and the notarization credentials live, the way `laststance/complete` cuts its releases.

## One-time credentials

The signing machine needs two things:

- The **Developer ID Application** certificate with its private key in the login keychain. `security find-identity -v -p codesigning` lists it. `make release` picks the first identity whose name starts `Developer ID Application:`, or the one `MULTI_SCALE_SIGNING_IDENTITY` names.
- A **notarytool keychain profile** holding the notarization credentials. Store it once with an App Store Connect API key:

  ```
  xcrun notarytool store-credentials multi-scale-notarization \
    --key ~/path/to/AuthKey_<id>.p8 \
    --key-id <id> \
    --issuer <issuer-uuid>
  ```

  The key id is the `<id>` in the key's file name, the issuer UUID is shown in App Store Connect → Users and Access → Integrations → App Store Connect API. `xcrun notarytool history --keychain-profile multi-scale-notarization` answers with the submission history when the profile works.

  A profile stored for another tool of the same Apple account notarizes multi-scale just as well; the credentials are the account's, not the app's.

Never commit the `.p12` or the `.p8`.

## Cutting a release

1. Update `MultiScaleVersion.current`, `CFBundleShortVersionString` in `Resources/Info.plist` and `CHANGELOG.md` to the same version, merge that pull request and fast-forward `main`.
2. Tag the merge commit as `v<version>` and push the tag.
3. On the signing machine, with `main` checked out at the tag:

   ```
   MULTI_SCALE_NOTARY_KEYCHAIN_PROFILE=multi-scale-notarization make release
   ```

   The command writes `build/multi-scale-<version>.zip` and prints its SHA-256. It verifies the signature, Apple's acceptance, the stapled ticket and Gatekeeper's assessment before it writes the final zip.

4. Publish the zip on the GitHub Release:

   ```
   gh release create v<version> build/multi-scale-<version>.zip --title v<version> --generate-notes --verify-tag
   ```

5. Update the `multi-scale` cask in `laststance/homebrew-tap` with the version and the SHA-256 the release step printed.

## Automation credentials

Where no keychain can hold a profile, the App Store Connect key triple takes the profile's place: set `MULTI_SCALE_NOTARY_KEY` to the `.p8` path, `MULTI_SCALE_NOTARY_KEY_ID` to the key id and `MULTI_SCALE_NOTARY_ISSUER` to the issuer UUID, then run `make release` the same way.

For a packaging dry run only, `MULTI_SCALE_SKIP_NOTARIZE=1 make release` signs and zips without notarizing. Its output is not a release artifact.
