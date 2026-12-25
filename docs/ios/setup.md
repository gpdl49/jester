# Jester internal TestFlight

Xcode Cloud is the normal archive, signing and TestFlight path for Jester;
GitHub Actions runs the simulator build and unit tests on pull requests and
`main`. [xcode-cloud.md](xcode-cloud.md) describes the split, the required
checks and the Xcode Cloud workflow settings still to confirm in App Store
Connect.

The **iOS TestFlight** GitHub workflow remains a manual fallback on `main` in
`gpdl49/jester`. Its default **verify** mode runs the iPhone and iPad simulator
tests and validates an unsigned Release device archive. Verification needs no
App Store Connect access, Apple team, or Zitadel client ID. The separate
**upload** mode runs only after successful simulator tests, when the
repository upload switch is set, and uses the main-only `ios-testflight`
environment for its credentials. Pushes, pull requests, and tags never start
the TestFlight workflow.

The workflow follows Wardrobe’s validated
[Xcode 27.2 runner and export flow](https://github.com/gpdl49/wardrobe/blob/8c30488/.github/workflows/ios.yaml)
and [Apple setup reference](https://github.com/gpdl49/wardrobe/blob/8c30488/docs/ios/setup.md).
Jester uses the `xcode-27` runner with the iOS 27.2 SDK, targets iOS and iPadOS
17.0, and uses its checked-in Xcode project.

The **iOS** and **iOS TestFlight** workflows pin the shared simulator tests
and unsigned archive verification to reviewed revisions. GitHub displays
the simulator job as **Native checks / Test iOS**. The **iOS** workflow runs
only the simulator tests; pull requests no longer build an archive. Jester's
main ruleset requires the web **check** job.

## Verify the release

After the workflow lands on `main`, open **Actions → iOS TestFlight → Run
workflow**, choose `main` and `verify`. On a Mac with Xcode 27.2 selected, run
the same archive and metadata checks from the repository root. The command
uses fish syntax.

```fish
set release_dir (mktemp -d)
ios/release/driver.sh archive verify-unsigned "$release_dir/Jester.xcarchive" 42
```

The archive check verifies the SDK, bundle ID and display name, deployment
target, device families, version and build number, and the client ID: empty
for verification, the configured value for upload. It checks the same fields
in the embedded `JesterShare.appex`, which must be the only extension, along
with its share-services extension point and its rule of at most ten images.
In upload mode it also checks both signatures' application identifiers and
shared Keychain group. It also requires the
`AppIcon` compiled into `Assets.car` as an opaque 1024-pixel rendition for
iPhone and iPad, and `ITSAppUsesNonExemptEncryption` set to Boolean `false`.
The Actions summary records the archived version and build number.
For a locally exported IPA, unpack it and pass `Payload/Jester.app` to
`ios/release/driver.sh verify-ipa` with the configured Apple team and public
OIDC client ID. The driver checks the app and the embedded extension again,
including their signatures' shared Keychain group.

## Before enabling the first upload

Wait for separate authorization before making Apple account changes,
provisioning credentials or uploading. Complete the following before setting
the upload switch.

1. **Native sign-in and gateway.** Land the Swift auth changes and align the
   Homestacks and Jester contracts. Provision the Zitadel `jester-ios` public
   client with `xyz.vidur.jester://oauth/callback` and
   `xyz.vidur.jester://oauth/logout`. Verify the bearer-only gateway at
   `https://jester-api.vidur.xyz` checks issuer, native client ID, project
   audience, active access-token identity and Jester roles. Confirm native
   `GET /api/me` access for members and admins and rejection for accounts
   without a Jester role. Check existing browser sign-in independently.
2. **App icon.** The universal iOS icon in
   `ios/Jester/Assets.xcassets/AppIcon.appiconset` is an opaque 1024 × 1024
   sRGB PNG of Jester's mark, a crimson and plum jester's cap with three
   bells on marigold. [branding/icon.svg](../../branding/icon.svg) is the
   single source for it and the web favicon and PWA icons;
   `python3 branding/render-icons.py` re-renders every PNG. The Jester target compiles the catalog with
   `ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon` in Debug and Release.
   Review the Home Screen icon on each device family during physical-device
   acceptance.
3. **Export compliance.** The reviewed answer is recorded in the app's
   Info.plist as Boolean `ITSAppUsesNonExemptEncryption` `false`, so App
   Store Connect does not ask for each build. Review it again against Apple’s
   [export compliance guidance](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/)
   before adding encryption to the app or its dependencies.
4. **App registration.** Confirm the intended Apple Developer team. Register
   explicit App IDs `xyz.vidur.jester` and `xyz.vidur.jester.share` (the
   share extension) in Certificates, Identifiers & Profiles. Both use the
   Keychain access group `<team ID>.xyz.vidur.jester.shared` from
   `ios/Jester/Jester.entitlements` and
   `ios/JesterShare/JesterShare.entitlements`. Automatic cloud signing can
   create both App IDs and their profiles. Keychain sharing needs no
   separate registration.
   Create a separate iOS app record in App Store Connect with that bundle ID,
   an available App Store name, and SKU `jester-ios`. Confirm account
   agreements and app access. The Home Screen name remains **Jester**.
5. **Signed entitlements.** Upload mode signs the archive with the team,
   using automatic signing, the App Store Connect key and
   `-allowProvisioningUpdates`, so both targets' entitlements carry
   `<team ID>.xyz.vidur.jester.shared` into the export. An unsigned
   archive carries no entitlements, so the app would keep its session in
   its own group and the share extension would always ask the user to sign
   in. The archive check fails a distribution archive unless the app and
   the appex are signed with `<team ID>.xyz.vidur.jester` and
   `<team ID>.xyz.vidur.jester.share` and exactly that Keychain group.
   Signing the archive may create an Apple Development certificate and
   development profiles for both App IDs as well as the distribution
   resources created at export.
6. **Internal testers.** Create an internal-only TestFlight group, add the
   intended App Store Connect users and decide whether to distribute builds
   automatically to that group after processing. Automatic group
   distribution is independent of the manually triggered CI upload.

## Configure GitHub for upload

The upload workflow requires a protected `main` ref. The `ios-testflight`
GitHub environment restricts deployments to `main` and
holds the upload credentials. It has no required reviewers: the manual
dispatch in **upload** mode and the repository upload switch gate each
upload. Use a
dedicated App Store Connect **team** API key for Jester CI with the Admin role
used by Wardrobe for cloud-managed distribution signing. Enter key values
through GitHub’s environment secret controls. Keep the key in approved
credential storage.

| Scope | Kind | Name | Value |
| --- | --- | --- | --- |
| `ios-testflight` | Secret | `ASC_KEY_ID` | App Store Connect key ID |
| `ios-testflight` | Secret | `ASC_ISSUER_ID` | App Store Connect issuer ID |
| `ios-testflight` | Secret | `ASC_KEY_P8` | Full private key file, including the PEM headers |
| `ios-testflight` | Variable | `IOS_DEVELOPMENT_TEAM` | Confirmed Apple Developer team ID |
| `ios-testflight` | Variable | `IOS_OIDC_CLIENT_ID` | Public client ID from the provisioned `jester-ios` app |
| Repository Actions | Variable | `IOS_TESTFLIGHT_UPLOAD_ENABLED` | Set to `true` only after the prerequisites are complete |

The archive passes the team and public client ID into Xcode. The archive
and export both use automatic signing with the key and
`-allowProvisioningUpdates`, which can create or update Apple signing
resources. A step before the archive writes the private key under
`RUNNER_TEMP` with mode 0600. The export step removes it on exit, and an
always-run cleanup step removes it again if an earlier step fails. Keep the credentials in this
environment and leave the repository upload switch unset until authorized.

## Dispatch the first internal build

1. Run **verify** on `main`. Review the native test results and the unsigned
   archive summary.
2. Run the workflow on `main` again in **upload** mode. The upload job starts
   once the native checks pass, without a deployment approval. It serializes
   exports and accepts only the newest `main` dispatch. Wait for it to finish before
   dispatching another verification or upload. For a retry, start a new
   dispatch to allocate a new build number.
3. Keep the marketing version in [Version.xcconfig](../../ios/Version.xcconfig).
   This workflow sets `CURRENT_PROJECT_VERSION` from its increasing run
   number (builds 1–7 so far) and refuses run numbers of 1000 or more.
   Xcode Cloud numbers its builds from 1000, set as the next build number in
   App Store Connect, so the two channels never collide. Before changing the
   workflow identity, reconcile the numbering with the highest build already
   delivered to App Store Connect.
4. Confirm the uploaded build finishes processing in App Store Connect and
   reaches the intended internal group. The export is marked for internal
   testing only. Before switching to local export with a separate uploader,
   verify the processed build is marked **Internal** in TestFlight. Record
   the successful upload and the processing result separately.

## Physical-device acceptance

Install the processed TestFlight build on a physical iPhone and iPad.
After upgrading to SharedOIDC, sign in again in the Jester app before
opening the share extension. Both targets use a new Keychain record in the
existing shared access group.
Include an iOS or iPadOS 17 device if available. Verify the icon, version
and build, then exercise sign-in and `GET /api/me` as a member and admin, a
clear denial for an account without a role, session restore, token refresh
and rotation, and sign-out with no restored session on relaunch. Verify
protected thumbnails follow the signed redirect to the allowed HTTPS bucket
without sending app credentials to it. Check the scheduling workspace and
editor on both device families.

### Share extension

Sign in to Jester first. On each device, check these share flows:

1. **Photos.** Share one screenshot, then a mix of up to ten images that
   includes HEIC photos and an animated GIF. **Jester** appears in the share
   sheet and is absent for more than ten items or for non-image items.
   Previews show the auto-crop. The GIF stays uncropped. **Keep original**
   restores the full image. **Upload to Jester** reports each image as
   uploaded, and the imports appear in Jester's inbox with the expected
   framing. HEIC uploads arrive as JPEG.
2. **Safari.** Touch and hold an image, choose **Share** and upload it.
   Repeat with a meme that has a white caption band, and confirm that the
   caption is kept.
3. **Instagram.** Its share button usually shares a link, which Jester does
   not accept. Take a screenshot of a post and share it from the screenshot
   preview. The status bar, app header and tab bar are cropped. The post
   image and any caption text crossing those bars are kept.
4. **Session.** Share after the access token has expired, then open the app.
   Both stay signed in. Sign out in the app and share again. The extension
   shows **Open Jester and sign in**. **Cancel** closes the sheet without
   uploading.
