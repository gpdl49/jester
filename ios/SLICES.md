# iOS app layout and conventions

The feature-parity work was built in parallel slices (below); the ownership table still describes where each page's code lives.

The iOS app works toward parity with the web console (`docs/contract.md`, "Pages" and "HTTP API"). Settings, schedule-slot editing, Instagram account connection and AI usage stay on the web console. Admin-only actions that are a single button (accept all above a score, reset a triage item, delete a meme) appear only when `workspace.isAdmin` is true. The server still enforces them.

## Layout

The Xcode project uses synchronized folders. Adding a `.swift` file under a folder adds it to that folder's targets without editing `project.pbxproj`.

| Folder | Targets |
|---|---|
| `Shared/` | Jester and JesterShare (API core, models, session, sign-in, auto-crop, upload) |
| `Jester/` | Jester app only |
| `JesterShare/` | Share extension only |
| `JesterTests/` | Unit tests (`JesterTests/Support/ScriptTransport.swift` has the shared scripted transport) |

## Shared conventions

- **Navigation.** `Jester/Navigation` and `Jester/WorkspaceView.swift` own the shell. A page's root view is `<Slice>View(workspace:)`. To open another screen, call `@Environment(\.openRoute)` with `.post(id)`, `.meme(id)`, `.page(page)`, or a filtered page: `.library(status)` or `.activity(.filter(…)|.deletions)`. Filtered routes store a one-shot request on `Workspace` that the page applies when it shows. Never construct another slice's view. On iPad, Library, Queue and Calendar show opened routes in a detail column; other pages push.
- **API.** Add endpoints as `extension JesterAPI` in `Jester/<Slice>/API+<Slice>.swift`, using the internal helpers `get`, `write`, `request` and `encode` in `Shared/API.swift`. Validate IDs as UUIDs before putting them in a path (see `postPath`). Note that `/api/posts` pagination resumes after the last visible ID (see `posts(status:)`); `/api/memes`, `/api/triage` and `/api/audit` use opaque cursors.
- **Models.** `Meme` (MemeSummaryDto) and `Post` (PostSummaryDto/PostDetailDto) live in `Shared/Models.swift` and are frozen for slices. Slice-only DTOs go in `Jester/<Slice>/<Slice>Models.swift`. Keep new fields optional when the server may omit them.
- **State.** Per-page state goes in an `@MainActor @Observable` store in the slice folder, created by the slice's root view. `Workspace` holds the API, viewer, queue, history, calendar and account state, the upload queue, plus `createDraft(memeIDs:)`.
- **Images.** Use `Thumbnail` or `RemoteImage` (`Jester/Common`) with a media path. `JesterAPI.media` accepts `/api/memes/{id}/media/{thumb|display|original}` and `/api/triage/{id}/preview`.
- **Errors.** Show `RetryRow` for load failures and surface `JesterError.localizedDescription`. Refresh after `requiresRefresh` errors. Never retry mutations automatically.
- **Fixtures.** Answer the slice's requests in `Jester/<Slice>/<Slice>FixtureRoutes.swift` for previews and the `-fixture-workspace` launch argument. Add `#Preview`s in the slice's own files.
- **Tests.** Write `JesterTests/<Slice>Tests.swift` against `ScriptTransport` and `JesterAPI.scripted`. Test request shapes, decoding, store logic and the error paths. No network.
- **UI.** SwiftUI, iOS 17 deployment target (guard newer APIs with `#available`), Swift 6 strict concurrency, Dynamic Type and VoiceOver labels, dark mode. Phone and iPad layouts. Four-space indentation, matching the existing files.

## Slices

Each slice edits only the files it owns plus new files in its folder and its test file. If it needs a change elsewhere, it reports that instead.

| Slice | Owns | Endpoints |
|---|---|---|
| A. Dashboard + Activity | `Jester/Dashboard/`, `Jester/Activity/` | `GET /api/stats`, `GET /api/audit` |
| B. Triage | `Jester/Triage/` | `GET /api/triage`, `POST /api/triage/decisions`, `GET /api/triage/{id}/preview`, admin `POST /api/triage/accept-above`, admin `POST /api/triage/{id}/reset` |
| C. Library | `Jester/Library/` | `GET /api/memes` (filters, search, sort), `POST /api/memes/bulk`, `GET /api/tags` |
| D. Meme detail | `Jester/MemeDetail/` | `GET`/`PATCH /api/memes/{id}`, `POST /api/memes/{id}/analyses`, attribution confirm/reject, admin `DELETE /api/memes/{id}` |
| E. Posts | `Jester/Queue/`, `Jester/Fixtures.swift`, `Workspace.swift` | `POST /api/posts/{id}/publish-now`, cancel, failed/published history, `/api/posts/{id}/slideshow`, `GET /api/instagram/accounts`, `GET /api/instagram/accounts/{id}/limit` |
| F. Upload | `Jester/Upload/`, `JesterShare/`, `Shared/AutoCrop.swift`, `Shared/ImageUpload.swift`, `Shared/UploadQueue.swift`, `Shared/UploadItemRow.swift` | `POST /api/uploads`, `POST /api/uploads/{id}/complete`, `GET /api/uploads/{id}` |

The integration step owns `Shared/API.swift`, `Shared/Models.swift`, `Jester/Navigation/`, `Jester/Common/`, `WorkspaceView.swift`, `JesterApp.swift` and `project.pbxproj`.
