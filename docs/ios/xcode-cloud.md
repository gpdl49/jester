# iOS CI: GitHub Actions and Xcode Cloud

Jester's iOS CI is split explicitly between two services. Nothing overflows
automatically from a queued GitHub job to Xcode Cloud.

| Work | Runs on | Trigger |
| --- | --- | --- |
| Web, gateway and other Linux jobs (`ci.yaml`, including the required `check`) | GitHub Actions, Linux | Pull requests and `main` |
| Simulator build and unit tests, iPhone 17 and iPad Pro 13-inch (M5), one simulator per job (`ios.yaml`, **Native checks / Test iOS**) | GitHub Actions, hosted macOS | Pull requests and `main` pushes that change `ios/**` or `ios.yaml`; superseded PR runs are cancelled |
| Signed Release archive, archive checks, TestFlight internal delivery, App Store submission | Xcode Cloud | `main` (see the workflow below) |
| Extra destinations (iOS 17 runtime), UI tests, nightly matrices | Xcode Cloud, scheduled | Optional; never an extra GitHub macOS job per PR |
| Unsigned archive check, emergency TestFlight upload (`ios-testflight.yaml`) | GitHub Actions, macOS | Manual dispatch on `main` only |

Why: public-repository GitHub macOS minutes are free, but concurrent macOS
jobs and queue time are scarce. Xcode Cloud includes 25 compute hours a month
that do not roll over. The same suite does not run on both for every push:
GitHub runs the unit tests, Xcode Cloud archives and delivers.

## Required checks

The `main` ruleset requires only the Linux **check** job. The iOS workflow is
path-filtered, so it is deliberately not required: a required check that is
skipped by a path filter would block pull requests that don't touch `ios/`.
This change renames no check. The removed **Unsigned release** job was never
required. If you later make the simulator tests required, require
**Native checks / Test iOS** and remove the path filter first.

## Xcode Cloud workflow

`ios/ci_scripts/` sits next to `Jester.xcodeproj`, where Xcode Cloud looks for
it. Both scripts act only on the **archive** action; build and test actions
use the checked-in settings unchanged.

- `ci_pre_xcodebuild.sh` fails unless the Xcode Cloud build number is at least
  1000, then appends `CURRENT_PROJECT_VERSION` (the Xcode Cloud build number),
  `DEVELOPMENT_TEAM` (see below) and `JESTER_OIDC_CLIENT_ID` (the workflow's
  `IOS_OIDC_CLIENT_ID` variable) to `ios/Version.xcconfig` in the build clone.
  That file is the base configuration of the Jester and JesterShare targets,
  which no longer override the client ID themselves.
- `ci_post_xcodebuild.sh` runs `ios/release/test-verify-archive.py`, then
  `ios/release/verify-archive.sh` on the team-signed archive: SDK 27.2, bundle
  IDs, version and build, client ID, the embedded share extension, both
  signatures' application identifiers and shared Keychain group, the compiled
  `AppIcon` and the export compliance declaration. A failure fails the build
  before export.

Both scripts resolve the Apple team ID the same way (`ci_scripts/team_id.sh`):
`CI_TEAM_ID` with surrounding whitespace trimmed, if it is ten characters of
`A-Z0-9`; otherwise the team ID in `CI_BUILD_URL`
(`https://appstoreconnect.apple.com/teams/<TeamID>/...`), if it has the same
form; otherwise Jester's team, `2J2LYH5QBS`. The build log shows the raw
`CI_TEAM_ID` and the result. `python3 ios/release/test-team-id.py` checks this
locally on macOS.

No secrets live in the repository. Xcode Cloud signs with cloud-managed
certificates; the only workflow variable is the public OIDC client ID.

### Live configuration status

The Xcode Cloud product and workflows for Jester have not been confirmed from
this repository: there was no earlier `ci_scripts` directory or Xcode Cloud
note, and App Store Connect was not inspected. Check or set the following in
Xcode (**Integrate → Manage Workflows**) or App Store Connect (**Apps → Jester
→ Xcode Cloud**). Only an Admin or App Manager can change the build number.

1. **Product.** An Xcode Cloud product for `ios/Jester.xcodeproj`, scheme
   **Jester**, app `xyz.vidur.jester`, with the `gpdl49/jester` GitHub
   repository connected.
2. **Next build number.** **Settings → Build Number → Next Build Number** set
   to **1000** or higher before the first Xcode Cloud archive. GitHub uploads
   used builds 1–7 of version 0.2.0, and the GitHub fallback keeps run numbers
   below 1000. The pre-xcodebuild script fails the archive otherwise.
3. **Workflow "TestFlight Internal"**:
   - **General:** restrict editing; repository `gpdl49/jester`.
   - **Environment:** Xcode **27.2** pinned (not "Latest Release"; the archive
     check requires the iOS 27.2 SDK), macOS the latest compatible with it,
     **Clean** on. Add variable `IOS_OIDC_CLIENT_ID` = the public client ID of
     the Zitadel `jester-ios` app (not secret).
   - **Start conditions:** **Branch Changes** on `main` only, with **Files and
     Folders** limited to `ios/`, and **Auto-cancel Builds** on. Add no Pull
     Request Changes condition; GitHub covers pull requests. If you prefer
     manual delivery as before, use **Manual Start** on `main` instead.
   - **Actions:** **Archive – iOS**, scheme **Jester**, deployment preparation
     **TestFlight (Internal Testing Only)**. No Test action (GitHub runs the
     unit tests).
   - **Post-actions:** **TestFlight Internal Testing** to the internal-only
     group from [setup](setup.md#before-enabling-the-first-upload).
4. **Workflow "App Store"** (when ready): **Manual Start** on `main` (or a
   release tag), **Archive – iOS** with deployment preparation **TestFlight
   and App Store**, same environment and variable.
5. **Optional scheduled workflow** for extra coverage within the 25-hour
   budget, for example weekly: **Test – iOS** on an iOS/iPadOS 17 simulator
   and any UI test plan. Keep it on a schedule, not on every push.
6. **After the first processed Xcode Cloud build** reaches Internal testing,
   unset the GitHub repository variable `IOS_TESTFLIGHT_UPLOAD_ENABLED` so the
   GitHub upload path stays off, and record the build number.

## GitHub fallback

`ios-testflight.yaml` stays manual-only on `main`:

- **verify** builds and checks an unsigned Release archive without Apple
  credentials. Xcode Cloud can't replace that yet: its archive check needs the
  live product. Run it after changing `ios/release/`, since pull requests no
  longer build an archive.
- **upload** keeps the original gates (protected `main`, the
  `IOS_TESTFLIGHT_UPLOAD_ENABLED` switch, the `ios-testflight` environment)
  and refuses run numbers of 1000 or more. Remove it once Xcode Cloud has
  delivered a processed internal build.
