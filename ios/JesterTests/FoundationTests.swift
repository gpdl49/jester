import Foundation
import XCTest
@testable import Jester

final class FoundationTests: XCTestCase {
    private let id = FoundationTests.memeID
    private static let memeID = "0190a000-0000-7000-8000-000000000001"

    func testMediaKindAcceptsKnownImagePathsOnly() {
        XCTAssertEqual(JesterAPI.mediaKind("/api/memes/\(id)/media/thumb"), .redirect)
        XCTAssertEqual(JesterAPI.mediaKind("/api/memes/\(id)/media/display"), .redirect)
        XCTAssertEqual(JesterAPI.mediaKind("/api/memes/\(id)/media/original"), .redirect)
        XCTAssertEqual(JesterAPI.mediaKind("/api/triage/\(id)/preview"), .proxied)
        XCTAssertNil(JesterAPI.mediaKind("/api/memes/\(id)/media/other"))
        XCTAssertNil(JesterAPI.mediaKind("/api/memes/not-a-uuid/media/thumb"))
        XCTAssertNil(JesterAPI.mediaKind("/api/posts/\(id)"))
        XCTAssertNil(JesterAPI.mediaKind("https://evil.example/api/triage/\(id)/preview"))
    }

    func testTriagePreviewReturnsProxiedBytes() async throws {
        let script = ScriptTransport([
            { request in
                XCTAssertEqual(request.url?.path, "/api/triage/\(FoundationTests.memeID)/preview")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
                return (Fixture.png, Fixture.reply(request, headers: ["Content-Type": "image/png"]).1)
            }
        ])
        let data = try await JesterAPI.scripted(script).media("/api/triage/\(id)/preview")
        XCTAssertEqual(data, Fixture.png)
    }

    func testTriagePreviewRejectsNonImageBody() async {
        let script = ScriptTransport([{ Fixture.reply($0, "{}") }])
        do {
            _ = try await JesterAPI.scripted(script).media("/api/triage/\(id)/preview")
            XCTFail("Expected mediaUnavailable")
        } catch {
            XCTAssertEqual(error as? JesterError, .mediaUnavailable)
        }
    }

    func testMemeSummaryDecodesLibraryFields() async throws {
        let json = """
        {"id":"\(id)","source":"upload","status":"inbox","width":800,"height":600,"blurhash":null,
        "takenAt":"2030-01-02T03:04:05.000Z","description":"A cat","template":"Drake","postability":72,"rating":4,
        "tags":[{"name":"cats","kind":"topic","source":"ai"}],
        "sensitivity":{"nsfw":false,"politics":true,"slurs":false,"personalData":false,"notes":null},
        "hasAttribution":true,"creditText":"@cat","duplicateOfId":null,"renditionsReady":true,
        "postId":null,"postStatus":null,"thumbUrl":"/api/memes/\(id)/media/thumb",
        "createdAt":"2030-01-02T03:04:05.000Z","updatedAt":"2030-01-02T03:04:05Z"}
        """
        let script = ScriptTransport([{ Fixture.reply($0, "{\"items\":[\(json)],\"nextCursor\":null}") }])
        let page = try await JesterAPI.scripted(script).approvedMemes()
        let meme = try XCTUnwrap(page.items.first)
        XCTAssertEqual(meme.memeStatus, .inbox)
        XCTAssertEqual(meme.postability, 72)
        XCTAssertEqual(meme.tags?.first?.name, "cats")
        XCTAssertEqual(meme.sensitivity?.flags, ["Politics"])
        XCTAssertNotNil(meme.updatedAt)
    }

    @MainActor
    func testWorkspacePageListsEveryPageOnce() {
        XCTAssertEqual(Set(WorkspacePage.primary + WorkspacePage.secondary), Set(WorkspacePage.allCases))
        XCTAssertEqual(WorkspacePage.primary.count + WorkspacePage.secondary.count, WorkspacePage.allCases.count)
        XCTAssertLessThanOrEqual(WorkspacePage.primary.count, 4, "iPhone shows four tabs plus More")
    }

    @MainActor
    func testFilteredRoutesOpenTheirPageAndRecordTheFilter() {
        let workspace = Fixture.workspace()
        XCTAssertEqual(Route.library(.inbox).page, .library)
        XCTAssertEqual(Route.activity(.deletions).page, .activity)
        XCTAssertEqual(Route.page(.queue).page, .queue)
        XCTAssertNil(Route.post(Fixture.draftID).page)

        Route.library(.archived).applyFilter(to: workspace)
        Route.activity(.filter(.immich)).applyFilter(to: workspace)
        XCTAssertEqual(workspace.libraryRequest, .archived)
        XCTAssertEqual(workspace.activityRequest, .filter(.immich))

        Route.page(.library).applyFilter(to: workspace)
        XCTAssertEqual(workspace.libraryRequest, .archived, "a plain page route leaves a pending filter alone")
    }

    @MainActor
    func testWorkspaceKeepsOneUploadQueue() {
        let workspace = Fixture.workspace()
        XCTAssertTrue(workspace.uploadQueue === workspace.uploadQueue)
        XCTAssertTrue(UploadStore.queue(for: workspace) === workspace.uploadQueue)
        XCTAssertFalse(Fixture.workspace().uploadQueue === workspace.uploadQueue)
    }
}
