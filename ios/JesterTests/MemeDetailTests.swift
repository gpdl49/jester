import Foundation
import XCTest
@testable import Jester

final class MemeDetailTests: XCTestCase {
    private static let id = Fixture.memeID
    private static let candidate = MemeDetailFixtureRoutes.candidateID
    private static let stamp = "2030-03-01T09:00:05.000Z"
    private static let newer = "2030-03-01T10:00:00.000Z"

    /// A fixture `MemeDetailDto` with field overrides, as JSON.
    private static func detail(_ id: String = id, updatedAt: String = stamp, set overrides: [String: Any] = [:]) -> String {
        var meme = MemeDetailFixtureRoutes.detail(id)
        meme["updatedAt"] = updatedAt
        meme.merge(overrides) { _, new in new }
        let data = try! JSONSerialization.data(withJSONObject: meme)
        return String(decoding: data, as: UTF8.self)
    }

    private static func ok(_ json: String, status: Int = 200) -> ScriptTransport.Step {
        { Fixture.reply($0, json, status: status) }
    }

    private static func error(_ status: Int, _ code: String, _ message: String) -> ScriptTransport.Step {
        { Fixture.reply($0, "{\"error\":\"\(code)\",\"message\":\"\(message)\"}", status: status) }
    }

    @MainActor
    private func loadedStore(_ steps: [ScriptTransport.Step], json: String = MemeDetailTests.detail()) async -> (MemeDetailStore, ScriptTransport) {
        let script = ScriptTransport([Self.ok(json)] + steps)
        let store = MemeDetailStore(api: .scripted(script), id: Self.id)
        await store.refresh()
        XCTAssertNotNil(store.original)
        return (store, script)
    }

    // MARK: Decoding

    func testDecodesFullMemeDetail() async throws {
        let json = """
        {"id":"\(Self.id)","source":"immich","status":"approved","width":1080,"height":1350,"blurhash":null,
        "takenAt":"2030-02-27T18:30:00Z","description":"A cat","template":"Drake","postability":81,"rating":4,
        "tags":[{"name":"cats","kind":"topic","source":"ai"},{"name":"mine","kind":"user","source":"user"}],
        "sensitivity":{"nsfw":true,"politics":false,"slurs":false,"personalData":true,"notes":"Careful"},
        "hasAttribution":true,"creditText":"@cat on Instagram","duplicateOfId":null,"renditionsReady":true,
        "postId":"\(Fixture.draftID)","postStatus":"draft","thumbUrl":"/api/memes/\(Self.id)/media/thumb",
        "createdAt":"2030-03-01T08:00:00.000Z","updatedAt":"\(Self.stamp)",
        "hardSet":{"id":"00000000-0000-4000-8000-0000000000f1","count":2,"position":0},
        "hardSetMemberIds":["\(Self.id)","\(Fixture.secondMemeID)"],
        "contentType":"image/png","size":1024,"sha256":"abc","ocrText":"TOP TEXT","altText":"Alt","language":"en",
        "era":"2010s","captionDraft":"Caption","hashtags":["cats","memes"],
        "quality":{"lowRes":true,"heavyCompression":false,"cropped":false,"watermark":true},
        "notes":"Note","userEdited":["description","hashtags"],"immichId":"immich-1",
        "approvedBy":{"id":"u1","email":"a@example.invalid","username":null},"approvedAt":"2030-03-01T08:30:00.000Z",
        "analyses":[{"id":"a1","memeId":"\(Self.id)","kind":"meme","model":"m","status":"done",
          "result":{"postability":72,"topics":["cats","weekend"],"sensitivity":{"nsfw":false},"template":null},
          "error":null,"costUsd":0.0021,"createdAt":"2030-03-01T09:00:00.000Z","updatedAt":"2030-03-01T09:00:05.000Z"},
          {"id":"a2","memeId":"\(Self.id)","kind":"attribution","model":null,"status":"failed","result":null,
          "error":"Timed out","costUsd":null,"createdAt":"2030-03-01T09:00:00.000Z","updatedAt":"2030-03-01T09:00:05.000Z"}],
        "candidates":[{"id":"\(Self.candidate)","memeId":"\(Self.id)","creatorName":"Cat","handle":"cat",
          "platform":"instagram","url":"https://instagram.com/cat","evidence":"Watermark","confidence":0.86,"rank":1,
          "confirmedAt":"2030-03-01T09:10:00.000Z","rejectedAt":null,"createdAt":"2030-03-01T09:00:05.000Z"}],
        "attribution":{"id":"\(Self.candidate)","memeId":"\(Self.id)","creatorName":"Cat","handle":"cat",
          "platform":"instagram","url":null,"evidence":"Watermark","confidence":0.86,"rank":1,
          "confirmedAt":"2030-03-01T09:10:00.000Z","rejectedAt":null,"createdAt":"2030-03-01T09:00:05.000Z"},
        "duplicates":[\(Fixture.meme(Fixture.thirdMemeID))],
        "posts":[\(Fixture.post(detail: false))],
        "displayUrl":"/api/memes/\(Self.id)/media/display","originalUrl":"/api/memes/\(Self.id)/media/original"}
        """
        let script = ScriptTransport([Self.ok(json)])
        let meme = try await JesterAPI.scripted(script).memeDetail(Self.id)
        let request = await script.requests.first
        XCTAssertEqual(request?.url?.path, "/api/memes/\(Self.id)")
        XCTAssertEqual(request?.httpMethod, "GET")

        XCTAssertEqual(meme.status, .approved)
        XCTAssertEqual(meme.summary.source, "immich")
        XCTAssertEqual(meme.hardSetMemberIds, [Self.id, Fixture.secondMemeID])
        XCTAssertEqual(meme.draftMemeIDs, [Self.id, Fixture.secondMemeID])
        XCTAssertEqual(meme.hashtags, ["cats", "memes"])
        XCTAssertTrue(meme.isUserEdited(.description))
        XCTAssertFalse(meme.isUserEdited(.altText))
        XCTAssertEqual(meme.warnings, ["NSFW", "Personal data", "Low resolution", "Watermark"])
        XCTAssertEqual(meme.approvedBy?.label, "a@example.invalid")
        XCTAssertNotNil(meme.approvedAt)
        XCTAssertEqual(meme.analyses.count, 2)
        XCTAssertEqual(meme.analyses[0].costUsd, 0.0021)
        XCTAssertEqual(meme.analyses[0].summary, "Postability 72 · cats, weekend")
        XCTAssertEqual(meme.analyses[0].result?["sensitivity"]?["nsfw"], .bool(false))
        XCTAssertEqual(meme.analyses[0].result?["template"], .null)
        XCTAssertEqual(meme.analyses[1].error, "Timed out")
        XCTAssertNil(meme.analyses[1].result)
        XCTAssertEqual(meme.attribution?.id, Self.candidate)
        XCTAssertEqual(meme.candidates.first?.percent, 86)
        XCTAssertEqual(meme.candidates.first?.link?.host, "instagram.com")
        XCTAssertEqual(meme.duplicates.map(\.id), [Fixture.thirdMemeID])
        XCTAssertEqual(meme.posts.map(\.id), [Fixture.draftID])
        XCTAssertEqual(meme.displayUrl, "/api/memes/\(Self.id)/media/display")
        XCTAssertEqual(meme.draftBlocker, "This meme is already in a post.")
    }

    func testDecodesSummaryOnlyDetailWithDefaults() async throws {
        let script = ScriptTransport([Self.ok(Fixture.meme(Self.id))])
        let meme = try await JesterAPI.scripted(script).memeDetail(Self.id)
        XCTAssertEqual(meme.hashtags, [])
        XCTAssertEqual(meme.analyses, [])
        XCTAssertEqual(meme.candidates, [])
        XCTAssertNil(meme.attribution)
        XCTAssertEqual(meme.originalUrl, "/api/memes/\(Self.id)/media/original")
        XCTAssertEqual(meme.draftMemeIDs, [Self.id])
        XCTAssertNil(meme.draftBlocker)
    }

    func testRejectsDetailForAnotherMeme() async {
        let script = ScriptTransport([Self.ok(Self.detail(Fixture.secondMemeID))])
        do {
            _ = try await JesterAPI.scripted(script).memeDetail(Self.id)
            XCTFail("Expected invalidResponse")
        } catch {
            XCTAssertEqual(error as? JesterError, .invalidResponse)
        }
    }

    func testInvalidIDsNeverReachTheNetwork() async {
        let api = JesterAPI.scripted(ScriptTransport([]))
        for action in [
            { _ = try await api.memeDetail("../posts") },
            { try await api.deleteMeme("not-a-uuid") },
            { _ = try await api.requestMemeAnalysis("x", kind: .meme) },
            { _ = try await api.confirmAttribution(memeID: Self.id, candidateID: "../../reject") },
        ] as [@Sendable () async throws -> Void] {
            do {
                try await action()
                XCTFail("Expected invalidResponse")
            } catch {
                XCTAssertEqual(error as? JesterError, .invalidResponse)
            }
        }
    }

    func testCandidateLinksMustBeHTTPS() throws {
        func candidate(_ url: String?) throws -> AttributionCandidate {
            let value = url.map { "\"\($0)\"" } ?? "null"
            let json = """
            {"id":"c","platform":"web","url":\(value),"confidence":1.4,"rank":1}
            """
            return try JSONDecoder().decode(AttributionCandidate.self, from: Data(json.utf8))
        }
        XCTAssertNotNil(try candidate("https://example.com/post").link)
        XCTAssertNil(try candidate("http://example.com/post").link)
        XCTAssertNil(try candidate("javascript:alert(1)").link)
        XCTAssertNil(try candidate("https:///nohost").link)
        XCTAssertNil(try candidate(nil).link)
        XCTAssertEqual(try candidate(nil).percent, 100)
        XCTAssertEqual(try candidate(nil).displayName, "Unknown creator")
    }

    // MARK: Patch bodies

    private func decoded(_ json: String = MemeDetailTests.detail()) async throws -> MemeDetail {
        try await JesterAPI.scripted(ScriptTransport([Self.ok(json)])).memeDetail(Self.id)
    }

    private func body(_ patch: MemeDetailPatch) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(patch)) as? [String: Any])
    }

    func testPatchHasOnlyChangedFieldsAndSendsNullForEmptied() async throws {
        let meme = try await decoded()
        var edits = MemeDetailEdits(meme)
        XCTAssertTrue(edits.patch(from: meme).isEmpty)

        edits[.altText] = "   "
        edits[.hashtags] = "#catmemes, weekend , ,##fun"
        edits[.notes] = "  Post on Friday "
        edits[.captionDraft] = "Weekend plans: cancelled.  " // whitespace only
        let patch = edits.patch(from: meme)
        let json = try body(patch)
        XCTAssertEqual(Set(json.keys), ["altText", "hashtags", "notes"])
        XCTAssertTrue(json["altText"] is NSNull)
        XCTAssertEqual(json["hashtags"] as? [String], ["catmemes", "weekend", "fun"])
        XCTAssertEqual(json["notes"] as? String, "Post on Friday")
        XCTAssertEqual(Set(edits.changedFields(from: meme)), [.altText, .hashtags, .notes])
    }

    func testReformattedHashtagsAreNotAChange() async throws {
        let meme = try await decoded()
        var edits = MemeDetailEdits(meme)
        edits[.hashtags] = "#catmemes,weekend"
        XCTAssertTrue(edits.patch(from: meme).isEmpty)
        XCTAssertEqual(edits.dirtyFields(from: meme), [.hashtags])
    }

    func testImmediatePatchesEncodeNullsExplicitly() throws {
        XCTAssertEqual(try body(MemeDetailPatch(status: .archived)) as? [String: String], ["status": "archived"])
        XCTAssertTrue(try body(MemeDetailPatch(rating: .some(nil)))["rating"] is NSNull)
        XCTAssertEqual(try body(MemeDetailPatch(rating: 3))["rating"] as? Int, 3)
        XCTAssertTrue(try body(MemeDetailPatch(duplicateOfId: .some(nil)))["duplicateOfId"] is NSNull)
        XCTAssertTrue(try body(MemeDetailPatch()).isEmpty)
    }

    func testRebaseKeepsOnlyDirtyFields() async throws {
        let base = try await decoded()
        let next = try await decoded(Self.detail(updatedAt: Self.newer, set: ["altText": "Server alt", "notes": "Server note"]))
        var edits = MemeDetailEdits(base)
        edits[.notes] = "My note"
        let rebased = edits.rebased(from: base, onto: next)
        XCTAssertEqual(rebased[.notes], "My note")
        XCTAssertEqual(rebased[.altText], "Server alt")
    }

    // MARK: Conflict detection

    func testPatchReadsThenWritesWhenUnchanged() async throws {
        let updated = Self.detail(updatedAt: Self.newer, set: ["rating": 5])
        let script = ScriptTransport([Self.ok(Self.detail()), Self.ok(updated)])
        let expected = try await decoded().updatedAt
        let meme = try await JesterAPI.scripted(script).patchMeme(Self.id, expecting: expected, patch: MemeDetailPatch(rating: 5))
        XCTAssertEqual(meme.summary.rating, 5)
        let requests = await script.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "PATCH"])
        XCTAssertEqual(requests[1].url?.path, "/api/memes/\(Self.id)")
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(requests[1].jsonBody as? [String: Int], ["rating": 5])
    }

    func testPatchThrowsConflictWithoutWritingWhenServerIsNewer() async throws {
        let script = ScriptTransport([Self.ok(Self.detail(updatedAt: Self.newer, set: ["notes": "Theirs"]))])
        let expected = try await decoded().updatedAt
        do {
            _ = try await JesterAPI.scripted(script).patchMeme(Self.id, expecting: expected, patch: MemeDetailPatch(notes: "Mine"))
            XCTFail("Expected a conflict")
        } catch let conflict as MemeDetailConflict {
            XCTAssertEqual(conflict.current.notes, "Theirs")
        }
        let count = await script.requests.count
        XCTAssertEqual(count, 1)
    }

    @MainActor
    func testStoreKeepsEditsOnConflictAndSavesAfterReview() async throws {
        let theirs = Self.detail(updatedAt: Self.newer, set: ["altText": "Their alt", "notes": "Their note"])
        let saved = Self.detail(updatedAt: "2030-03-01T11:00:00.000Z", set: ["altText": "Their alt", "notes": "My note"])
        let (store, script) = await loadedStore([Self.ok(theirs), Self.ok(theirs), Self.ok(saved)])
        store.edits?[.notes] = "My note"
        XCTAssertTrue(store.isDirty)

        await store.save()
        XCTAssertNotNil(store.latest)
        XCTAssertEqual(store.edits?[.notes], "My note", "local edits survive the conflict")
        XCTAssertEqual(store.conflictingFields, [.notes])
        XCTAssertNotNil(store.actionError)
        XCTAssertFalse(store.canChange)

        store.keepMyEdits()
        XCTAssertNil(store.latest)
        XCTAssertEqual(store.edits?[.altText], "Their alt")
        XCTAssertEqual(store.edits?[.notes], "My note")

        await store.save()
        let requests = await script.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET", "GET", "PATCH"])
        XCTAssertEqual(requests[3].jsonBody as? [String: String], ["notes": "My note"])
        XCTAssertFalse(store.isDirty)
        XCTAssertEqual(store.original?.notes, "My note")
    }

    @MainActor
    func testRefreshWithEditsShowsNewerVersionInsteadOfReplacingEdits() async throws {
        let (store, _) = await loadedStore([Self.ok(Self.detail(updatedAt: Self.newer, set: ["description": "Theirs"]))])
        store.edits?[.description] = "Mine"
        await store.refresh()
        XCTAssertEqual(store.latest?.summary.description, "Theirs")
        XCTAssertEqual(store.edits?[.description], "Mine")
        store.useServerVersion()
        XCTAssertEqual(store.edits?[.description], "Theirs")
        XCTAssertFalse(store.isDirty)
    }

    @MainActor
    func testStatusChangeKeepsUnrelatedUnsavedEdits() async throws {
        let approved = Self.detail(updatedAt: Self.newer, set: ["status": "rejected"])
        let (store, script) = await loadedStore([Self.ok(Self.detail()), Self.ok(approved)])
        store.edits?[.template] = "Drake"
        await store.setStatus(.rejected)
        XCTAssertEqual(store.original?.status, .rejected)
        XCTAssertEqual(store.edits?[.template], "Drake")
        let body = await script.requests.last?.jsonBody as? [String: String]
        XCTAssertEqual(body, ["status": "rejected"])
    }

    // MARK: Immediate writes

    @MainActor
    func testTappingCurrentRatingClearsIt() async throws {
        let (store, script) = await loadedStore([Self.ok(Self.detail()), Self.ok(Self.detail(updatedAt: Self.newer, set: ["rating": NSNull()]))])
        XCTAssertEqual(store.original?.summary.rating, 4)
        await store.rate(4)
        let body = await script.requests.last?.jsonBody
        XCTAssertTrue(body?["rating"] is NSNull)
        XCTAssertNil(store.original?.summary.rating)
    }

    @MainActor
    func testAddAndRemoveTagsSendAllTagNames() async throws {
        let (store, script) = await loadedStore([
            Self.ok(Self.detail()), Self.ok(Self.detail(updatedAt: Self.newer)),
            Self.ok(Self.detail(updatedAt: Self.newer)), Self.ok(Self.detail(updatedAt: Self.newer)),
        ])
        let added = await store.addTag("  Funny ")
        XCTAssertTrue(added)
        await store.removeTag("weekend")
        await store.removeTag("cats") // AI tag: no request
        let requests = await script.requests
        XCTAssertEqual(requests.count, 5)
        XCTAssertEqual(requests[2].jsonBody["tags"] as? [String], ["cats", "weekend", "funny"])
        XCTAssertEqual(requests[4].jsonBody["tags"] as? [String], ["cats"])
    }

    @MainActor
    func testUnlinkDuplicatePatchesTheDuplicateWithItsOwnVersionCheck() async throws {
        let third = Fixture.thirdMemeID
        // The duplicate summary has no updatedAt in this fixture; give it one.
        let duplicateSummary = Self.detail(third, set: ["duplicateOfId": Self.id])
        var summary = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Fixture.meme(third).utf8)) as? [String: Any])
        summary["updatedAt"] = Self.stamp
        let json = Self.detail(Self.id, set: ["duplicates": [summary]])
        let (store, script) = await loadedStore([
            Self.ok(duplicateSummary), Self.ok(Self.detail(third)), Self.ok(Self.detail(Self.id, updatedAt: Self.newer, set: ["duplicates": []])),
        ], json: json)
        let duplicate = try XCTUnwrap(store.original?.duplicates.first)
        await store.unlinkDuplicate(duplicate)
        let requests = await script.requests
        XCTAssertEqual(requests.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")" }, [
            "GET /api/memes/\(Self.id)", "GET /api/memes/\(third)", "PATCH /api/memes/\(third)", "GET /api/memes/\(Self.id)",
        ])
        XCTAssertTrue(requests[2].jsonBody["duplicateOfId"] is NSNull)
        XCTAssertEqual(store.original?.duplicates.count, 0)
        XCTAssertNil(store.actionError)
    }

    // MARK: Analyses and attribution

    @MainActor
    func testRunAnalysisPostsKindThenRefreshes() async throws {
        let analysis = try String(decoding: JSONSerialization.data(withJSONObject: MemeDetailFixtureRoutes.analysis(kind: "attribution", status: "queued")), as: UTF8.self)
        var running = MemeDetailFixtureRoutes.detail(Self.id)
        running["analyses"] = [MemeDetailFixtureRoutes.analysis(kind: "attribution", status: "running")]
        let runningJSON = try String(decoding: JSONSerialization.data(withJSONObject: running), as: UTF8.self)
        let (store, script) = await loadedStore([Self.ok(analysis, status: 202), Self.ok(runningJSON), Self.ok(Self.detail())])
        await store.runAnalysis(.attribution)
        let requests = await script.requests
        XCTAssertEqual(requests[1].httpMethod, "POST")
        XCTAssertEqual(requests[1].url?.path, "/api/memes/\(Self.id)/analyses")
        XCTAssertEqual(requests[1].jsonBody as? [String: String], ["kind": "attribution"])
        XCTAssertTrue(store.isSearching(.attribution))
        XCTAssertTrue(store.isPolling)

        await store.pollWhileActive(every: .milliseconds(1))
        XCTAssertFalse(store.isPolling, "polling stops once the analysis finishes")
        let count = await script.requests.count
        XCTAssertEqual(count, 4)
    }

    @MainActor
    func testAnalysisBudgetAndFeatureErrors() async throws {
        let (store, _) = await loadedStore([
            Self.error(429, "budget_exceeded", "Daily AI budget exceeded"),
            Self.error(503, "feature_disabled", "OpenRouter is not configured"),
        ])
        await store.runAnalysis(.meme)
        XCTAssertEqual(store.actionError, "The daily AI budget is spent. Try again after it resets.")
        await store.runAnalysis(.meme)
        XCTAssertEqual(store.actionError, "AI analysis is unavailable: OpenRouter is not configured")
        XCTAssertFalse(store.isSearching(.meme))
    }

    @MainActor
    func testAnalysisAlreadyRunningRefreshes() async throws {
        let (store, script) = await loadedStore([
            Self.error(409, "conflict", "Meme analysis is already queued or running"), Self.ok(Self.detail()),
        ])
        await store.runAnalysis(.meme)
        XCTAssertEqual(store.actionError, "Meme analysis is already queued or running")
        let count = await script.requests.count
        XCTAssertEqual(count, 3)
    }

    @MainActor
    func testConfirmAndRejectCandidate() async throws {
        let second = MemeDetailFixtureRoutes.secondCandidateID
        let (store, script) = await loadedStore([
            Self.ok(Self.detail(updatedAt: Self.newer, set: ["creditText": "@memes_daily on Reddit"])),
            Self.ok(Self.detail(updatedAt: "2030-03-01T11:00:00.000Z")),
        ])
        let candidates = try XCTUnwrap(store.original?.rankedCandidates)
        XCTAssertEqual(candidates.map(\.id), [Self.candidate, second])
        await store.confirm(candidates[1])
        XCTAssertEqual(store.original?.summary.creditText, "@memes_daily on Reddit")
        XCTAssertEqual(store.edits?[.creditText], "@memes_daily on Reddit")
        await store.reject(candidates[0])
        let requests = await script.requests
        XCTAssertEqual(requests[1].httpMethod, "POST")
        XCTAssertEqual(requests[1].url?.path, "/api/memes/\(Self.id)/attribution/\(second)/confirm")
        XCTAssertNil(requests[1].httpBody)
        XCTAssertEqual(requests[2].url?.path, "/api/memes/\(Self.id)/attribution/\(Self.candidate)/reject")
    }

    // MARK: Delete

    @MainActor
    func testAdminDeleteSendsDelete() async throws {
        let (store, script) = await loadedStore([{ Fixture.reply($0, status: 204, headers: [:]) }])
        let deleted = await store.delete()
        XCTAssertTrue(deleted)
        XCTAssertTrue(store.deleted)
        let request = await script.requests.last
        XCTAssertEqual(request?.httpMethod, "DELETE")
        XCTAssertEqual(request?.url?.path, "/api/memes/\(Self.id)")
    }

    @MainActor
    func testDeleteConflictKeepsMemeAndRefreshes() async throws {
        let (store, script) = await loadedStore([
            Self.error(409, "conflict", "Cannot delete a meme that is in a published, queued or publishing post"),
            Self.ok(Self.detail()),
        ])
        let deleted = await store.delete()
        XCTAssertFalse(deleted)
        XCTAssertFalse(store.deleted)
        XCTAssertEqual(store.actionError, "Cannot delete a meme that is in a published, queued or publishing post")
        let methods = await script.requests.map(\.httpMethod)
        XCTAssertEqual(methods, ["GET", "DELETE", "GET"])
    }

    @MainActor
    func testHardSetPanelCannotBeDeleted() async throws {
        let script = ScriptTransport([Self.ok(Self.detail(Fixture.secondMemeID))])
        let store = MemeDetailStore(api: .scripted(script), id: Fixture.secondMemeID)
        await store.refresh()
        XCTAssertEqual(store.original?.canDelete, false)
        let deleted = await store.delete()
        XCTAssertFalse(deleted)
        let count = await script.requests.count
        XCTAssertEqual(count, 1)
    }

    @MainActor
    func testLoadingAnotherMemesDetailFails() async {
        let script = ScriptTransport([Self.ok(Self.detail(Fixture.secondMemeID))])
        let store = MemeDetailStore(api: .scripted(script), id: Self.id)
        await store.refresh()
        XCTAssertNil(store.original)
        XCTAssertEqual(store.loadError, JesterError.invalidResponse.localizedDescription)
    }

    // MARK: Drafts

    func testDraftRulesFollowStatusPostAndHardSetSize() async throws {
        let approved = try await decoded(Self.detail(set: ["postId": NSNull(), "postStatus": NSNull()]))
        XCTAssertNil(approved.draftBlocker)
        XCTAssertEqual(approved.draftMemeIDs, [Self.id])

        let inbox = try await decoded(Self.detail(set: ["status": "inbox", "postId": NSNull()]))
        XCTAssertNotNil(inbox.draftBlocker)

        let members = (0..<12).map { String(format: "00000000-0000-4000-8000-%012d", $0 + 100) }
        let big = try await decoded(Self.detail(set: [
            "postId": NSNull(), "hardSet": ["id": "00000000-0000-4000-8000-0000000000f1", "count": 12, "position": 0],
            "hardSetMemberIds": [Self.id] + Array(members.dropFirst()),
        ]))
        XCTAssertNotNil(big.draftBlocker)
        XCTAssertEqual(big.draftMemeIDs.count, 12)
        XCTAssertFalse(big.canDelete)
    }

    // MARK: Fixtures

    func testFixtureRoutesLeaveListAndMediaAlone() async throws {
        let routes = MemeDetailFixtureRoutes()
        func request(_ path: String, method: String = "GET") -> URLRequest {
            var request = URLRequest(url: Fixture.origin.appending(path: path))
            request.httpMethod = method
            return request
        }
        let list = try await routes.respond(to: request("/api/memes"))
        XCTAssertNil(list)
        let media = try await routes.respond(to: request("/api/memes/\(Self.id)/media/display"))
        XCTAssertNil(media)
        let unknown = try await routes.respond(to: request("/api/memes/00000000-0000-4000-8000-000000000099"))
        XCTAssertNil(unknown)
        let detail = try await routes.respond(to: request("/api/memes/\(Self.id)"))
        XCTAssertEqual(detail?.1.statusCode, 200)
    }

    func testFixtureWorkspaceServesEveryFixtureMeme() async throws {
        let api = JesterAPI.scripted(Fixture.PreviewTransport())
        for id in [Fixture.memeID, Fixture.secondMemeID, Fixture.thirdMemeID] {
            let meme = try await api.memeDetail(id)
            XCTAssertEqual(meme.id, id)
        }
        let first = try await api.memeDetail(Fixture.memeID)
        let updated = try await api.patchMeme(Fixture.memeID, expecting: first.updatedAt, patch: MemeDetailPatch(notes: "Hi"))
        XCTAssertEqual(updated.notes, "Hi")
        _ = try await api.requestMemeAnalysis(Fixture.memeID, kind: .meme)
        let settled = try await api.memeDetail(Fixture.memeID)
        XCTAssertFalse(settled.hasActiveAnalysis)
        let confirmed = try await api.confirmAttribution(memeID: Fixture.memeID, candidateID: MemeDetailFixtureRoutes.secondCandidateID)
        XCTAssertEqual(confirmed.attribution?.id, MemeDetailFixtureRoutes.secondCandidateID)
        try await api.deleteMeme(Fixture.thirdMemeID)
    }
}
