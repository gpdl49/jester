# Jester for iPhone and iPad

Open [Jester.xcodeproj](Jester.xcodeproj) in Xcode, select the shared **Jester** scheme and an iPhone or iPad simulator. The app targets iOS and iPadOS 17.0 or later to support older iPhones and iPads. It explicitly disables Mac Catalyst and Designed for iPhone/iPad on Mac. SwiftUI previews in `Jester/Fixtures.swift` use an in-memory transport. Add the `-fixture-workspace` launch argument to a Debug run to try scheduling flows in the simulator. Fixture writes last for that run. **Product → Test** runs the fixture-backed tests without a gateway, account, or database.

```sh
xcodebuild -project ios/Jester.xcodeproj -scheme Jester \
  -destination 'platform=iOS Simulator,name=<installed simulator>' test
```

## Build and CI

The native workflow uses Xcode 27.2 with the iOS 27.2 SDK. It tests on iPhone 17 and iPad Pro 13-inch (M5) simulators running iOS 27.2, then builds an unsigned Release archive for iOS devices. [verify-archive.sh](release/verify-archive.sh) checks the archive metadata, the compiled `AppIcon` and the Boolean `false` export compliance declaration. The icon is rendered from [branding/icon.svg](../branding/icon.svg), the same source as the web favicon and PWA icons, by `python3 branding/render-icons.py`. The SDK pin chooses the compiler and SDK. The 17.0 deployment target sets device eligibility. Runtime coverage on iOS/iPadOS 17 remains a release verification step.

Native version settings live in [Version.xcconfig](Version.xcconfig). See [TestFlight setup](../docs/ios/setup.md) for distribution prerequisites.

## Scheduling

The Queue tab groups drafts, posts waiting for a slot, and scheduled posts. Create drafts from up to ten approved memes. Jester supplies the initial caption. The editor displays the server-rendered caption and warnings after each save. When changing the image order, it preserves existing alt text by meme ID.

“Next available slot” sends `status: queued` and an explicit null `scheduledAt`. A specific date sends an ISO 8601 instant. The deployment timezone can be supplied with the session. The API returns absolute instants and has no timezone metadata, so the app otherwise uses the device timezone and labels the zone in the editor and calendar. The two-week calendar renders the server’s slot preview and separately lists queued explicit times absent from those slots.

Reorder compares the complete unscheduled queue with the server before submitting the new order. The editor compares the latest post before writing and lets the user review a changed version while keeping local edits. API conflicts refresh the affected lists. The endpoints expose no revision precondition, so another writer can still change state between the read and write. Transport failures do not automatically retry mutations.

## Native sign-in handoff

`JesterApp` composes `PendingNativeSignIn` until the native sign-in adapter and gateway are available. The app opens its workspace only after a session passes `GET /api/me`. The agreed configuration lives in `NativeAuthConfiguration`. The public Zitadel client ID is read from the `JESTER_OIDC_CLIENT_ID` build setting once provisioned. The registered URL scheme handles the agreed login and logout callback paths.

Implement `NativeSignIn` for restore, interactive sign-in and sign-out. The adapter owns authorization code with S256 PKCE, state and nonce validation, ID token validation, Keychain persistence, serialized access-token refresh, and logout. Its `AccessTokenProviding` implementation can reuse a replacement token if another request already refreshed the rejected token. The client sends bearer access tokens to the configured API origin, replays an API request once after a gateway 401 with a refreshed token, and clears the active workspace when sign-in expires. A 403 is surfaced as a permission failure.

For thumbnails, the client intercepts the API 302, verifies the exact configured HTTPS bucket host, and makes a fresh cookie-free request. A storage denial triggers one attempt to obtain a new presigned URL. The transport blocks automatic redirects.
