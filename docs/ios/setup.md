# Jester TestFlight prerequisites

The iOS CI workflow verifies the unsigned simulator targets and a Release device archive. The first internal TestFlight build depends on working native sign-in and Apple distribution setup.

## Native sign-in and gateway

- Amend the Homestacks and Jester authentication contracts together. Provision the Zitadel native public client and configure the dedicated bearer-only gateway at `jester-api.vidur.xyz`. Coordinate the registered `xyz.vidur.jester://oauth/callback` and `xyz.vidur.jester://oauth/logout` URIs with that client.
- Implement the adapter described in the [iOS README](../../ios/README.md). Use the access token at the gateway and verify the native client ID, project audience, issuer, active token identity, and allowed roles at the gateway. Verify the existing web sign-in independently.
- Exercise sign-in and `/api/me` for members, admins, and accounts without the Jester role. Verify token rotation, sign-out, and the signed media redirect on iOS. Test on a physical iPhone and iPad, with coverage of the oldest supported OS where available.

## Apple configuration

- Add a Jester AppIcon asset catalog and confirm the export compliance declaration, including whether to set `ITSAppUsesNonExemptEncryption`.
- Register `xyz.vidur.jester` and a separate Jester app record and SKU in App Store Connect. Configure the Apple team in `DEVELOPMENT_TEAM` and create the internal TestFlight group. Confirm automatic internal distribution preferences.
- For cloud signing, configure the App Store Connect team key inputs `ASC_KEY_ID`, `ASC_ISSUER_ID`, and `ASC_KEY_P8` in CI. Supply the public OIDC client ID through `IOS_OIDC_CLIENT_ID` and pass it to Xcode as `JESTER_OIDC_CLIENT_ID`. Store the team key only in a restricted runner-temp file during export and remove it in an always-run cleanup step.

## First internal upload

1. Keep marketing version in [Version.xcconfig](../../ios/Version.xcconfig). Set a monotonically increasing build number for each upload, such as `CURRENT_PROJECT_VERSION` from the publishing workflow run number. Shared web and native version automation is a separate release decision.
2. Add a release-only workflow gated on successful native tests and `main`. Start with manual dispatch and serialize uploads. Check the archive SDK, bundle ID, versions, device families, deployment target, and the presence of the public client ID.
3. Add export options for automatic cloud signing using `method=app-store-connect`, `destination=upload`, symbol upload, and `manageAppVersionAndBuildNumber=false`. Export the unsigned archive with provisioning updates enabled and the App Store Connect team key.
4. Verify the build completes App Store Connect processing, then install it through internal TestFlight and check member, admin, and denied onboarding, session refresh, sign-out, and protected media. Public release has a separate App Store submission.

[Wardrobe’s iOS workflow](https://github.com/gpdl49/wardrobe/blob/8c30488/.github/workflows/ios.yaml) and [TestFlight setup](https://github.com/gpdl49/wardrobe/blob/8c30488/docs/ios/setup.md) document the archive and export reference.
