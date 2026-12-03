import Foundation
import XCTest
@testable import Jester

/// Nonisolated JSON helpers usable from `ScriptTransport` steps.
private enum Sample {
    static func uuid(_ number: Int) -> String { String(format: "0190a000-0000-7000-8000-%012d", number) }

    static func meme(
        _ number: Int, status: String = "approved", postId: String? = nil, panels: Int? = nil
    ) -> String {
        let id = uuid(number)
        let hardSet = panels.map { ",\"hardSet\":{\"id\":\"\(uuid(900))\",\"count\":\($0),\"position\":0}" } ?? ""
        return """
        {"id":"\(id)","source":"upload","status":"\(status)","description":"Meme \(number)","template":null,
        "postId":\(postId.map { "\"\($0)\"" } ?? "null"),"postStatus":\(postId == nil ? "null" : "\"draft\""),
        "renditionsReady":true,"thumbUrl":"/api/memes/\(id)/media/thumb","postability":\(50 + number)\(hardSet)}
        """
    }

    static func page(_ numbers: [Int], next: String? = nil, status: String = "approved") -> String {
        "{\"items\":[\(numbers.map { meme($0, status: status) }.joined(separator: ","))],\"nextCursor\":\(next.map { "\"\($0)\"" } ?? "null")}"
    }

    static func decodeMeme(_ json: String) throws -> Meme {
        try JSONDecoder().decode(Meme.self, from: Data(json.utf8))
    }

    static func value(_ request: URLRequest, _ name: String) -> String? {
        request.queryItems.first { $0.name == name }?.value
    }
}

@MainActor
final class LibraryTests: XCTestCase {
    // MARK: Query building

    func testDefaultFilterMatchesWebActiveView() {
        let items = LibraryFilter().queryItems()
        XCTAssertEqual(items, [URLQueryItem(name: "sort", value: "newest"), URLQueryItem(name: "limit", value: "60")])
        XCTAssertFalse(LibraryFilter().isFiltered)
        XCTAssertEqual(LibraryFilter().refinementCount, 0)
    }

    func testFilterMapsEveryWebFilter() {
        var filter = LibraryFilter()
        filter.search = "  cats + dogs "
        filter.status = .inbox
        filter.tag = "cats"
        filter.template = " Drake "
        filter.minPostability = 75
        filter.sensitive = true
        filter.hasAttribution = true
        filter.duplicates = true
        filter.sort = .relevance
        let items = filter.queryItems(cursor: "abc", limit: 20)
        let map = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value) })
        XCTAssertEqual(map["q"], "cats + dogs")
        XCTAssertEqual(map["status"], "inbox")
        XCTAssertEqual(map["tag"], "cats")
        XCTAssertEqual(map["template"], "Drake")
        XCTAssertEqual(map["minPostability"], "75")
        XCTAssertEqual(map["sensitive"], "true")
        XCTAssertEqual(map["hasAttribution"], "true")
        XCTAssertEqual(map["duplicates"], "true")
        XCTAssertEqual(map["sort"], "relevance")
        XCTAssertEqual(map["cursor"], "abc")
        XCTAssertEqual(map["limit"], "20")
        XCTAssertEqual(filter.refinementCount, 6)
    }

    func testRelevanceNeedsSearch() {
        var filter = LibraryFilter()
        filter.sort = .relevance
        XCTAssertEqual(filter.effectiveSort, .newest)
        XCTAssertFalse(LibrarySort.options(searching: false).contains(.relevance))
        XCTAssertTrue(LibrarySort.options(searching: true).contains(.relevance))

        let store = LibraryStore(api: .scripted(ScriptTransport([])))
        store.filter.search = "cat"
        store.filter.sort = .relevance
        store.filter.search = ""
        XCTAssertEqual(store.filter.sort, .newest)
    }

    func testMemesRequestEncodesPlusAndCursor() async throws {
        let script = ScriptTransport([
            { request in
                XCTAssertEqual(request.url?.path, "/api/memes")
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertTrue(request.url!.query!.contains("q=a%2Bb"))
                XCTAssertNil(Sample.value(request, "status"))
                return Fixture.reply(request, Sample.page([1], next: "next+/="))
            },
            { request in
                XCTAssertEqual(Sample.value(request, "cursor"), "next+/=")
                XCTAssertTrue(request.url!.query!.contains("cursor=next%2B"))
                return Fixture.reply(request, Sample.page([2]))
            }
        ])
        var filter = LibraryFilter()
        filter.search = "a+b"
        let api = JesterAPI.scripted(script)
        let first = try await api.memes(filter: filter)
        XCTAssertEqual(first.nextCursor, "next+/=")
        let second = try await api.memes(filter: filter, cursor: first.nextCursor)
        XCTAssertNil(second.nextCursor)
        XCTAssertEqual(second.items.map(\.id), [Sample.uuid(2)])
    }

    func testTagsDecodeAndSortByCount() async {
        let script = ScriptTransport([
            { Fixture.reply($0, "[{\"name\":\"dogs\",\"kind\":\"topic\",\"count\":2},{\"name\":\"cats\",\"kind\":\"topic\",\"count\":5},{\"name\":\"ants\",\"kind\":\"user\",\"count\":2}]") }
        ])
        let store = LibraryStore(api: .scripted(script))
        await store.loadTags()
        XCTAssertEqual(store.tags.map(\.name), ["cats", "ants", "dogs"])
        XCTAssertNil(store.tagsError)
        let requests = await script.requests
        XCTAssertEqual(requests.first?.url?.path, "/api/tags")
    }

    // MARK: Pagination

    func testStorePaginatesAndDeduplicates() async {
        let script = ScriptTransport([
            { Fixture.reply($0, Sample.page([1, 2], next: "c1")) },
            { request in
                XCTAssertEqual(Sample.value(request, "cursor"), "c1")
                return Fixture.reply(request, Sample.page([2, 3]))
            }
        ])
        let store = LibraryStore(api: .scripted(script))
        await store.reload()
        XCTAssertTrue(store.loaded)
        XCTAssertEqual(store.cursor, "c1")
        await store.loadMore()
        XCTAssertEqual(store.memes.map(\.id), [1, 2, 3].map(Sample.uuid))
        XCTAssertNil(store.cursor)
        await store.loadMore() // no cursor: no request
        let remaining = await script.remaining
        XCTAssertEqual(remaining, 0)
    }

    func testRepeatedCursorStopsPaging() async {
        let script = ScriptTransport([
            { Fixture.reply($0, Sample.page([1], next: "same")) },
            { Fixture.reply($0, Sample.page([2], next: "same")) }
        ])
        let store = LibraryStore(api: .scripted(script))
        await store.reload()
        await store.loadMore()
        XCTAssertNil(store.cursor)
        XCTAssertEqual(store.pageError, JesterError.invalidResponse.localizedDescription)
        XCTAssertEqual(store.memes.count, 2)
    }

    func testLoadMoreSkipsWhenFilterChangedSinceLoad() async {
        let script = ScriptTransport([{ Fixture.reply($0, Sample.page([1], next: "c1")) }])
        let store = LibraryStore(api: .scripted(script))
        await store.reload()
        store.filter.status = .inbox
        await store.loadMore()
        let count = await script.requests.count
        XCTAssertEqual(count, 1)
    }

    // MARK: Errors

    func testRateLimitAndUnavailableAreShown() async {
        let script = ScriptTransport([
            { Fixture.reply($0, "", status: 429, headers: [:]) },
            { Fixture.reply($0, "{\"error\":\"unavailable\",\"message\":\"Database is starting\"}", status: 503) },
            { Fixture.reply($0, "", status: 503, headers: [:]) }
        ])
        let store = LibraryStore(api: .scripted(script))
        await store.reload()
        XCTAssertEqual(store.listError, "Jester is handling too many requests. Try again in a moment.")
        XCTAssertFalse(store.loaded)
        await store.reload()
        XCTAssertEqual(store.listError, "Database is starting")
        await store.reload()
        XCTAssertEqual(store.listError, "Jester is temporarily unavailable. Try again in a moment.")
    }

    func testPageErrorKeepsLoadedMemes() async {
        let script = ScriptTransport([
            { Fixture.reply($0, Sample.page([1], next: "c1")) },
            { Fixture.reply($0, "{\"error\":\"bad_request\",\"message\":\"Invalid cursor\"}", status: 400) }
        ])
        let store = LibraryStore(api: .scripted(script))
        await store.reload()
        await store.loadMore()
        XCTAssertEqual(store.pageError, "Invalid cursor")
        XCTAssertEqual(store.cursor, "c1")
        XCTAssertEqual(store.memes.count, 1)
    }

    // MARK: Bulk

    func testBulkBodies() async throws {
        let script = ScriptTransport([
            { request in
                XCTAssertEqual(request.url?.path, "/api/memes/bulk")
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.jsonBody["action"] as? String, "approve")
                XCTAssertEqual(request.jsonBody["ids"] as? [String], [Sample.uuid(1), Sample.uuid(2)])
                XCTAssertNil(request.jsonBody["tag"])
                return Fixture.reply(request, "{\"updated\":2}")
            },
            { request in
                XCTAssertEqual(request.jsonBody["action"] as? String, "tag")
                XCTAssertEqual(request.jsonBody["tag"] as? String, "cats")
                return Fixture.reply(request, "{\"updated\":1}")
            }
        ])
        let api = JesterAPI.scripted(script)
        let approved = try await api.bulkMemes(ids: [Sample.uuid(1), Sample.uuid(2)], action: .approve, tag: "ignored")
        XCTAssertEqual(approved.updated, 2)
        let tagged = try await api.bulkMemes(ids: [Sample.uuid(1)], action: .tag, tag: "  cats ")
        XCTAssertEqual(tagged.updated, 1)

        do {
            _ = try await api.bulkMemes(ids: [Sample.uuid(1)], action: .untag, tag: " ")
            XCTFail("Expected missing tag")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Enter a tag name.")
        }
        do {
            _ = try await api.bulkMemes(ids: ["not-a-uuid"], action: .analyze)
            XCTFail("Expected invalid id")
        } catch {
            XCTAssertEqual(error as? JesterError, .invalidResponse)
        }
        let count = await script.requests.count
        XCTAssertEqual(count, 2)
    }

    func testPerformClearsSelectionAndRefreshes() async throws {
        let script = ScriptTransport([
            { Fixture.reply($0, Sample.page([1, 2], status: "inbox")) },
            { request in
                XCTAssertEqual(request.jsonBody["ids"] as? [String], [Sample.uuid(2), Sample.uuid(1)])
                XCTAssertEqual(request.jsonBody["tag"] as? String, "weekend")
                return Fixture.reply(request, "{\"updated\":2}")
            },
            { Fixture.reply($0, Sample.page([1, 2], status: "inbox")) },
            { request in
                XCTAssertEqual(request.url?.path, "/api/tags")
                return Fixture.reply(request, "[{\"name\":\"weekend\",\"kind\":\"user\",\"count\":2}]")
            }
        ])
        let store = LibraryStore(api: .scripted(script))
        await store.reload()
        store.selecting = true
        store.toggle(store.memes[1])
        store.toggle(store.memes[0])
        let ok = await store.perform(.tag, tag: "weekend")
        XCTAssertTrue(ok)
        XCTAssertEqual(store.notice, "Tagged 2 memes.")
        XCTAssertTrue(store.selection.isEmpty)
        XCTAssertEqual(store.tags.map(\.name), ["weekend"])
        let remaining = await script.remaining
        XCTAssertEqual(remaining, 0)
    }

    func testPerformConflictShowsMessageAndRefreshes() async {
        let script = ScriptTransport([
            { Fixture.reply($0, Sample.page([1])) },
            { Fixture.reply($0, "{\"error\":\"conflict\",\"message\":\"Cannot reject memes that are in a draft or queued post\"}", status: 409) },
            { Fixture.reply($0, Sample.page([1])) }
        ])
        let store = LibraryStore(api: .scripted(script))
        await store.reload()
        store.beginSelection(with: store.memes[0])
        XCTAssertTrue(store.selecting)
        let ok = await store.perform(.reject)
        XCTAssertFalse(ok)
        XCTAssertEqual(store.actionError, "Cannot reject memes that are in a draft or queued post")
        XCTAssertEqual(store.selection.count, 1, "Selection stays so the user can adjust it")
        let remaining = await script.remaining
        XCTAssertEqual(remaining, 0)
    }

    func testPerformRateLimitDoesNotRetryOrReload() async {
        let script = ScriptTransport([
            { Fixture.reply($0, Sample.page([1])) },
            { Fixture.reply($0, "{\"error\":\"rate_limited\",\"message\":\"AI budget exceeded\"}", status: 429) }
        ])
        let store = LibraryStore(api: .scripted(script))
        await store.reload()
        store.toggle(store.memes[0])
        await store.perform(.analyze)
        XCTAssertEqual(store.actionError, "AI budget exceeded")
        let count = await script.requests.count
        XCTAssertEqual(count, 2)
    }

    func testBulkActionConfirmationAndSummaries() {
        XCTAssertTrue(BulkAction.reject.needsConfirmation)
        XCTAssertTrue(BulkAction.archive.needsConfirmation)
        XCTAssertFalse(BulkAction.approve.needsConfirmation)
        XCTAssertTrue(BulkAction.untag.needsTag)
        XCTAssertEqual(BulkAction.approve.summary(updated: 1), "Approved 1 meme.")
        XCTAssertTrue(BulkAction.archive.confirmation(count: 3).hasPrefix("Archive 3 memes?"))
    }

    // MARK: Selection and drafts

    func testSelectionKeepsOrderAndRefreshesEntries() async throws {
        let script = ScriptTransport([
            { Fixture.reply($0, Sample.page([1, 2, 3])) },
            { Fixture.reply($0, "{\"items\":[\(Sample.meme(3, postId: Sample.uuid(800)))],\"nextCursor\":null}") }
        ])
        let store = LibraryStore(api: .scripted(script))
        await store.reload()
        store.selecting = true
        for index in [2, 0, 1] { store.toggle(store.memes[index]) }
        XCTAssertEqual(store.selection.map(\.id), [3, 1, 2].map(Sample.uuid))
        store.toggle(store.memes[0])
        XCTAssertEqual(store.selection.map(\.id), [3, 2].map(Sample.uuid))
        XCTAssertEqual(store.draftOutcome, .ready([3, 2].map(Sample.uuid)))

        await store.reload()
        XCTAssertEqual(store.selection.first?.postId, Sample.uuid(800))
        XCTAssertEqual(store.draftOutcome, .blocked("Some selected memes are already in a post."))

        store.selecting = false
        XCTAssertTrue(store.selection.isEmpty)
    }

    func testDraftRulesMirrorServer() throws {
        let approved = try (1...11).map { try Sample.decodeMeme(Sample.meme($0)) }
        XCTAssertEqual(DraftRules.evaluate([]), .blocked("Select approved memes to create a draft."))
        XCTAssertEqual(DraftRules.evaluate(Array(approved.prefix(10))), .ready(approved.prefix(10).map(\.id)))
        XCTAssertEqual(DraftRules.evaluate(approved), .blocked("A post holds up to 10 memes."))

        let inbox = try Sample.decodeMeme(Sample.meme(20, status: "inbox"))
        XCTAssertEqual(DraftRules.evaluate([approved[0], inbox]), .blocked("Only approved memes can go in a post."))

        let taken = try Sample.decodeMeme(Sample.meme(21, postId: Sample.uuid(800)))
        XCTAssertEqual(DraftRules.evaluate([taken]), .blocked("Some selected memes are already in a post."))

        let set = try Sample.decodeMeme(Sample.meme(22, panels: 4))
        XCTAssertEqual(DraftRules.evaluate([set]), .ready([set.id]))
        XCTAssertEqual(DraftRules.evaluate([approved[0], set]),
                       .blocked("A hard set must be posted on its own, with all panels in their saved order."))
        let longSet = try Sample.decodeMeme(Sample.meme(23, panels: 12))
        XCTAssertEqual(DraftRules.evaluate([longSet]),
                       .blocked("A carousel fits up to 10 panels. Open the hard set to create a slideshow."))
    }

    func testCreateDraftUsesSelectionOrder() async throws {
        let draft = Fixture.post()
        let script = ScriptTransport([
            { Fixture.reply($0, Sample.page([1, 2])) },
            { request in
                XCTAssertEqual(request.url?.path, "/api/posts")
                XCTAssertEqual(request.jsonBody["memeIds"] as? [String], [Sample.uuid(2), Sample.uuid(1)])
                XCTAssertEqual(request.jsonBody["status"] as? String, "draft")
                return Fixture.reply(request, draft, status: 201)
            },
            { Fixture.reply($0, Sample.page([1, 2])) }
        ])
        let api = JesterAPI.scripted(script)
        let store = LibraryStore(api: api)
        await store.reload()
        store.selecting = true
        store.toggle(store.memes[1])
        store.toggle(store.memes[0])
        let created = await store.createDraft(using: { try await api.createDraft(memeIDs: $0) })
        XCTAssertEqual(created?.id, Fixture.draftID)
        XCTAssertFalse(store.selecting)
        XCTAssertTrue(store.selection.isEmpty)
        let remaining = await script.remaining
        XCTAssertEqual(remaining, 0)
    }

    func testCreateDraftBlockedSendsNothing() async throws {
        let script = ScriptTransport([{ Fixture.reply($0, Sample.page([1], status: "inbox")) }])
        let store = LibraryStore(api: .scripted(script))
        await store.reload()
        store.toggle(store.memes[0])
        var called = false
        let created = await store.createDraft(using: { _ in called = true; throw JesterError.invalidResponse })
        XCTAssertNil(created)
        XCTAssertFalse(called)
        XCTAssertEqual(store.actionError, "Only approved memes can go in a post.")
    }

    func testCreateDraftConflictRefreshes() async {
        let script = ScriptTransport([
            { Fixture.reply($0, Sample.page([1])) },
            { Fixture.reply($0, "{\"error\":\"conflict\",\"message\":\"Meme is already in a post\"}", status: 409) },
            { Fixture.reply($0, Sample.page([1])) }
        ])
        let api = JesterAPI.scripted(script)
        let store = LibraryStore(api: api)
        await store.reload()
        store.toggle(store.memes[0])
        let created = await store.createDraft(using: { try await api.createDraft(memeIDs: $0) })
        XCTAssertNil(created)
        XCTAssertEqual(store.actionError, "Meme is already in a post")
        let remaining = await script.remaining
        XCTAssertEqual(remaining, 0)
    }

    // MARK: Fixture routes

    func testFixtureRoutesHonourPickerQueries() async throws {
        let api = JesterAPI.scripted(Fixture.PreviewTransport())
        let approved = try await api.approvedMemes()
        XCTAssertFalse(approved.items.isEmpty)
        XCTAssertTrue(approved.items.allSatisfy { $0.status == "approved" })
        let cats = try await api.approvedMemes(search: "cat")
        XCTAssertFalse(cats.items.isEmpty)
        XCTAssertTrue(cats.items.allSatisfy { $0.title.localizedCaseInsensitiveContains("cat") })
        let core = approved.items.first { $0.id == Fixture.memeID }
        XCTAssertEqual(core?.postId, Fixture.draftID)
    }

    func testFixtureRoutesFilterPageAndBulk() async throws {
        let api = JesterAPI.scripted(Fixture.PreviewTransport())
        let active = try await api.memes(filter: LibraryFilter(), limit: 10)
        XCTAssertEqual(active.items.count, 10)
        XCTAssertTrue(active.items.allSatisfy { $0.status == "approved" || $0.status == "inbox" })
        let next = try await api.memes(filter: LibraryFilter(), cursor: active.nextCursor, limit: 10)
        XCTAssertTrue(Set(next.items.map(\.id)).isDisjoint(with: active.items.map(\.id)))

        var sensitive = LibraryFilter()
        sensitive.sensitive = true
        let flagged = try await api.memes(filter: sensitive)
        XCTAssertTrue(flagged.items.allSatisfy { !($0.sensitivity?.flags.isEmpty ?? true) })

        let inbox = LibraryFilter(status: .inbox)
        let before = try await api.memes(filter: inbox)
        let target = try XCTUnwrap(before.items.first)
        let result = try await api.bulkMemes(ids: [target.id], action: .approve)
        XCTAssertEqual(result.updated, 1)
        let after = try await api.memes(filter: inbox)
        XCTAssertFalse(after.items.contains { $0.id == target.id })

        let tagged = try await api.bulkMemes(ids: [target.id], action: .tag, tag: "Fresh")
        XCTAssertEqual(tagged.updated, 1)
        let tags = try await api.tagCounts()
        XCTAssertEqual(tags.first { $0.name == "fresh" }?.count, 1)
    }

    func testFixtureCardsDecode() {
        let memes = LibraryFixtureRoutes.sampleMemes()
        XCTAssertEqual(memes.count, LibraryFixtureRoutes.seed.count)
        XCTAssertTrue(memes.contains { $0.hardSet != nil })
        XCTAssertTrue(LibraryCard.accessibilityLabel(for: memes[0]).contains("In a draft"))
    }
}
