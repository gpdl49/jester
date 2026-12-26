# Jester for iPhone and iPad

Open [Jester.xcodeproj](Jester.xcodeproj) in Xcode, select the shared **Jester** scheme and an iPhone or iPad simulator. The app targets iOS and iPadOS 17.0 or later to support older iPhones and iPads. It explicitly disables Mac Catalyst and Designed for iPhone/iPad on Mac. SwiftUI previews and each page's `<Page>FixtureRoutes.swift` use an in-memory transport. Add the `-fixture-workspace` launch argument to a Debug run to try every page in the simulator. Fixture writes last for that run. **Product → Test** runs the fixture-backed tests without a gateway, account, or database.

```sh
xcodebuild -project ios/Jester.xcodeproj -scheme Jester \
  -destination 'platform=iOS Simulator,name=<installed simulator>' test
```

## Pages

The app mirrors the web console's pages: Dashboard, Triage, Library, meme detail, Queue, Calendar, Upload and Activity. iPhone shows Dashboard, Triage, Library and Queue as tabs and the rest under More. iPad uses a sidebar; Library, Queue and Calendar open memes and posts in a detail column. Settings, schedule-slot editing, connecting Instagram accounts and AI usage charts stay on the web console. Admin-only actions (accept all above a score, reset a triage item, delete a meme) appear only for admins, and the server enforces them. [SLICES.md](SLICES.md) describes the code layout and conventions.

## Build and CI

The native workflow uses Xcode 27.2 with the iOS 27.2 SDK. On pull requests and `main` it tests on iPhone 17 and iPad Pro 13-inch (M5) simulators running iOS 27.2, one per job. Xcode Cloud archives, signs and delivers to TestFlight using [ci_scripts](ci_scripts); the manual **iOS TestFlight** GitHub workflow keeps an unsigned archive check and a fallback upload (see [iOS CI](../docs/ios/xcode-cloud.md)). Upload mode signs the archive with the team so the shared Keychain group survives export. [verify-archive.sh](release/verify-archive.sh) checks the archive metadata, the compiled `AppIcon`, the Boolean `false` export compliance declaration and the embedded share extension. The icon is rendered from [branding/icon.svg](../branding/icon.svg), the same source as the web favicon and PWA icons, by `python3 branding/render-icons.py`. The SDK pin chooses the compiler and SDK. The 17.0 deployment target sets device eligibility. Runtime coverage on iOS/iPadOS 17 remains a release verification step.

Native version settings and the empty default `JESTER_OIDC_CLIENT_ID` live in [Version.xcconfig](Version.xcconfig); distribution builds override the client ID and build number. See [TestFlight setup](../docs/ios/setup.md) for distribution prerequisites.

## Scheduling

The Queue tab groups drafts, posts waiting for a slot, and scheduled posts. Create drafts from up to ten approved memes. Jester supplies the initial caption. The editor displays the server-rendered caption and warnings after each save. When changing the image order, it preserves existing alt text by meme ID.

“Next available slot” sends `status: queued` and an explicit null `scheduledAt`. A specific date sends an ISO 8601 instant. The deployment timezone can be supplied with the session. The API returns absolute instants and has no timezone metadata, so the app otherwise uses the device timezone and labels the zone in the editor and calendar. The two-week calendar renders the server’s slot preview and separately lists queued explicit times absent from those slots.

Reorder compares the complete unscheduled queue with the server before submitting the new order. The editor compares the latest post before writing and lets the user review a changed version while keeping local edits. API conflicts refresh the affected lists. The endpoints expose no revision precondition, so another writer can still change state between the read and write. Transport failures do not automatically retry mutations.

Publish now, return a failed post to the queue and cancel also re-read the post first and are never retried. Slideshow Reels render on the server; the editor downloads the MP4 from the configured media host for sharing or saving to Photos, and copies the caption for **Finish in Instagram**.

## Native sign-in handoff

`JesterApp` composes `PendingNativeSignIn` until the native sign-in adapter and gateway are available. The app opens its workspace only after a session passes `GET /api/me`. The agreed configuration lives in `NativeAuthConfiguration`. The public Zitadel client ID is read from the `JESTER_OIDC_CLIENT_ID` build setting once provisioned. The registered URL scheme handles the agreed login and logout callback paths.

Implement `NativeSignIn` for restore, interactive sign-in and sign-out. The adapter owns authorization code with S256 PKCE, state and nonce validation, ID token validation, Keychain persistence, serialized access-token refresh, and logout. Its `AccessTokenProviding` implementation can reuse a replacement token if another request already refreshed the rejected token. The client sends bearer access tokens to the configured API origin, replays an API request once after a gateway 401 with a refreshed token, and clears the active workspace when sign-in expires. A 403 is surfaced as a permission failure.

For thumbnails, the client intercepts the API 302, verifies the exact configured HTTPS bucket host, and makes a fresh cookie-free request. A storage denial triggers one attempt to obtain a new presigned URL. The transport blocks automatic redirects.

## Share extension

The `JesterShare` target (`xyz.vidur.jester.share`) adds **Jester** to the share sheet for up to ten images, for example memes saved from Safari or Photos. It embeds in `Jester.app` with the app's version, build number and client ID. The extension restores the session that the app saved and never starts sign-in. When no session exists, it asks the user to open Jester and sign in. Both targets store credentials in the `$(AppIdentifierPrefix)xyz.vidur.jester.shared` Keychain access group from their entitlements. A refresh token can rotate in either process. Before refreshing, `NativeTokenSession` adopts newer stored credentials. After a rejected refresh it re-reads storage once before reporting the session ended. A build signed without the shared group falls back to the app's own group, so the extension then reports that the user is signed out.

When sharing panels that belong to one screenshot, enable **Keep these images together**. Check the displayed order before uploading. Jester shows one library entry after every panel imports.


The extension copies each original file and creates downsampled previews with `CGImageSourceCreateThumbnailAtIndex`. [AutoCrop.swift](Shared/AutoCrop.swift) proposes a crop on an EXIF-oriented image of at most 1,024 pixels. It trims near-uniform borders of at least 1% on each edge, then applies the web's screenshot layout baseline from `lib/media/auto-crop/layout.ts` within them. Vision text recognition removes any cut that crosses text with confidence 0.7 or higher, and leaves a border that sits against text. It abstains when the result is unclear. Vision runs at the accurate level, because the fast level reports a fixed 0.5 confidence. Each image shows its crop and a **Keep original** switch.

The app's Upload page uses the same queue (`Shared/UploadQueue.swift`) with Photos and Files as sources, up to 20 images at a time. Uploaded items show "Uploaded, importing…" until `GET /api/uploads/{id}` reports the import.

Uploads run one at a time through `POST /api/uploads`, a `PUT` of the bytes to the presigned URL and `POST /api/uploads/{id}/complete`. The `PUT` carries only the signed headers, without a bearer token or cookies, and only to the configured HTTPS media host. [ImageUpload.swift](Shared/ImageUpload.swift) uploads uncropped JPEG, PNG, WebP and GIF files unchanged and never crops animations. It decodes the full-resolution image only at upload time. Cropped PNG stays PNG. Other formats and crops become JPEG at quality 0.9, with lower quality and then downscaling to stay within 25 MiB.
