# Jester internal TestFlight

The **iOS TestFlight** workflow runs by manual dispatch on `main` in
`gpdl49/jester`. Its default **verify** mode runs the iPhone and iPad simulator
tests and validates an unsigned Release device archive. Verification needs no
App Store Connect access, Apple team, or Zitadel client ID. The separate
**upload** mode requires successful simulator tests and an approved deployment
to the `ios-testflight` environment. Pushes, pull requests, and tags never
start the TestFlight workflow.

The workflow follows Wardrobe’s validated
[Xcode 27.2 runner and export flow](https://github.com/gpdl49/wardrobe/blob/8c30488/.github/workflows/ios.yaml)
and [Apple setup reference](https://github.com/gpdl49/wardrobe/blob/8c30488/docs/ios/setup.md).
Jester uses the `xcode-27` runner with the iOS 27.2 SDK, targets iOS and iPadOS
17.0, and uses its checked-in Xcode project.

## Verify the release

After the workflow lands on `main`, open **Actions → iOS TestFlight → Run
workflow**, choose `main` and `verify`. On a Mac with Xcode 27.2 selected, run
the same archive and metadata checks from the repository root. The command
uses fish syntax.

```fish
set release_dir (mktemp -d)
env -u IOS_DEVELOPMENT_TEAM -u IOS_OIDC_CLIENT_ID bash ios/release/archive.sh "$release_dir/Jester.xcarchive" 42
python3 ios/release/test-verify-archive.py
```

The archive check verifies the SDK, bundle ID and display name, deployment
target, device families, version and build number, and the empty client ID.
The Actions summary records the archived version and build number. Upload
mode also checks the configured client ID, compiled AppIcon and export
compliance declaration.

## Before enabling the first upload

Wait for separate authorization before making Apple account changes,
provisioning credentials or uploading. Complete the following before
approving the deployment.

1. **Native sign-in and gateway.** Land the Swift auth changes and align the
   Homestacks and Jester contracts. Provision the Zitadel `jester-ios` public
   client with `xyz.vidur.jester://oauth/callback` and
   `xyz.vidur.jester://oauth/logout`. Verify the bearer-only gateway at
   `https://jester-api.vidur.xyz` checks issuer, native client ID, project
   audience, active access-token identity and Jester roles. Confirm native
   `GET /api/me` access for members and admins and rejection for accounts
   without a Jester role. Check existing browser sign-in independently.
2. **App icon.** Reuse the opaque blue background and white mark from
   [Jester's 512px web icon](../../public/icons/icon-512.png). Re-render the
   simple mark with crisp edges at 1024 × 1024 in an opaque sRGB PNG,
   maintaining its proportions and padding. Add it as the universal iOS
   image in `ios/Jester/Assets.xcassets/AppIcon.appiconset`. In a small
   integration change coordinated with the auth work, add the catalog to the
   Jester target and set `ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon` in
   Debug and Release. Verify the resulting device archive and review the
   Home Screen icon on each device family.
3. **Export compliance.** Review the encryption used by the final app and its
   dependencies against Apple’s
   [export compliance guidance](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/).
   Record the reviewed answer as a Boolean
   `ITSAppUsesNonExemptEncryption` in the app's Info.plist. If non-exempt
   encryption is used, complete the applicable App Store Connect
   documentation before distributing the build.
4. **App registration.** Confirm the intended Apple Developer team. Register
   explicit App ID `xyz.vidur.jester` in Certificates, Identifiers & Profiles.
   Create a separate iOS app record in App Store Connect with that bundle ID,
   an available App Store name, and SKU `jester-ios`. Confirm account
   agreements and app access. The Home Screen name remains **Jester**.
5. **Internal testers.** Create an internal-only TestFlight group, add the
   intended App Store Connect users and decide whether to distribute builds
   automatically to that group after processing. Automatic group
   distribution is independent of the manually triggered CI upload.

## Configure GitHub for upload

Create the `ios-testflight` GitHub environment, restrict its deployment branch
to `main`, and configure required reviewers before adding credentials. Use a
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
| Repository Actions | Variable | `IOS_TESTFLIGHT_UPLOAD_ENABLED` | Set to `true` only after the prerequisites and environment protections are in place |

The archive passes the team and public client ID into Xcode. Export uses
automatic cloud signing and `-allowProvisioningUpdates`, which can create or
update Apple signing resources. The export step writes the private key under
`RUNNER_TEMP` with mode 0600 and removes it on exit. An always-run cleanup
step removes the file again if needed. Keep the credentials in this
environment and leave the repository upload switch unset until authorized.

## Dispatch the first internal build

1. Run **verify** on `main`. Review the native test results and the unsigned
   archive summary.
2. Run the workflow on `main` again in **upload** mode and approve the
   environment deployment for that run. The upload job serializes exports
   and accepts only the newest `main` dispatch. Wait for it to finish before
   dispatching another verification or upload. For a retry, start a new
   dispatch to allocate a new build number.
3. Keep the marketing version in [Version.xcconfig](../../ios/Version.xcconfig).
   CI sets `CURRENT_PROJECT_VERSION` from this workflow’s increasing run
   number and disables Xcode’s automatic version changes. Use this workflow
   as the single source of uploaded build numbers. Before changing the
   workflow identity or uploading through another channel, reconcile the
   numbering with the highest build already delivered to App Store Connect.
4. Confirm the uploaded build finishes processing in App Store Connect and
   reaches the intended internal group. The export is marked for internal
   testing only.

## Physical-device acceptance

Install the processed TestFlight build on a physical iPhone and iPad.
Include an iOS or iPadOS 17 device if available. Verify the icon, version
and build, then exercise sign-in and `GET /api/me` as a member and admin, a
clear denial for an account without a role, session restore, token refresh
and rotation, and sign-out with no restored session on relaunch. Verify
protected thumbnails follow the signed redirect to the allowed HTTPS bucket
without sending app credentials to it. Check the scheduling workspace and
editor on both device families.
