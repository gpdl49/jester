import Foundation
import XCTest
@testable import Jester

@MainActor
final class ActivityTests: XCTestCase {
    nonisolated private static func id(_ index: Int) -> String { ActivityFixtureRoutes.eventID(index) }

    nonisolated private static func event(_ index: Int, action: String = "meme.approve", subjectType: String = "meme",
                              subjectId: String? = Fixture.memeID) -> String {
        let subject = subjectId.map { "\"\($0)\"" } ?? "null"
        return """
        {"id":"\(id(index))","actor":{"id":"u1","email":"a@example.invalid","username":"ana"},
        "action":"\(action)","subjectType":"\(subjectType)","subjectId":\(subject),"data":{},
        "at":"2030-03-10T07:00:00.000Z"}
        """
    }

    nonisolated private static func page(_ indexes: Range<Int>, next: String?) -> String {
        let items = indexes.map { event($0) }.joined(separator: ",")
        return "{\"items\":[\(items)],\"nextCursor\":\(next.map { "\"\($0)\"" } ?? "null")}"
    }

    // MARK: API

    func testAuditRequestShape() async throws {
        let cursor = Self.id(9)
        let script = ScriptTransport([
            { request in
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.path, "/api/audit")
                XCTAssertEqual(request.queryItems, [URLQueryItem(name: "limit", value: "50")])
                return Fixture.reply(request, Self.page(0..<1, next: nil))
            },
            { request in
                XCTAssertEqual(Set(request.queryItems), [URLQueryItem(name: "limit", value: "100"),
                                                         URLQueryItem(name: "cursor", value: cursor),
                                                         URLQueryItem(name: "action", value: "meme.")])
                return Fixture.reply(request, Self.page(0..<0, next: nil))
            }
        ])
        let api = JesterAPI.scripted(script)
        let first = try await api.auditEvents()
        XCTAssertEqual(first.items.count, 1)
        let second = try await api.auditEvents(cursor: cursor, action: "meme.", limit: 500)
        XCTAssertTrue(second.items.isEmpty)
        XCTAssertNil(second.nextCursor)
    }

    func testAuditRejectsMalformedCursorWithoutRequest() async {
        let script = ScriptTransport([])
        do {
            _ = try await JesterAPI.scripted(script).auditEvents(cursor: "../settings")
            XCTFail("Expected invalidResponse")
        } catch {
            XCTAssertEqual(error as? JesterError, .invalidResponse)
        }
        let requests = await script.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testAuditEventDecodesSystemEventsAndArbitraryData() async throws {
        let json = """
        {"items":[
         {"id":"e1","actor":null,"action":"immich.delete","subjectType":"immich_asset","subjectId":"a1",
          "data":{"status":"skipped","memeId":"\(Fixture.memeID)","attempt":2,"ratio":0.5,"ok":true,
                  "nested":{"list":[1,"two",null,false]},"note":"line \\"quoted\\""},
          "at":"2030-03-10T07:00:00Z"},
         {"id":"e2","action":"settings.update","at":"2030-03-10T07:00:00.123Z"}
        ],"nextCursor":null}
        """
        let script = ScriptTransport([{ Fixture.reply($0, json) }])
        let page = try await JesterAPI.scripted(script).auditEvents()
        let system = page.items[0]
        XCTAssertNil(system.actor)
        XCTAssertEqual(system.actorName, "System")
        XCTAssertEqual(system.deletionStatus, "skipped")
        XCTAssertEqual(system.actionTitle, "Immich deletion skipped")
        XCTAssertEqual(system.subjectRoute, .meme(Fixture.memeID), "deletions link to the imported meme")
        XCTAssertEqual(system.data["attempt"], .number(2))
        XCTAssertEqual(system.data["ok"], .bool(true))
        XCTAssertEqual(system.data["nested"]?["list"], .array([.number(1), .string("two"), .null, .bool(false)]))
        XCTAssertEqual(system.data.pretty, """
        {
          "attempt": 2,
          "memeId": "\(Fixture.memeID)",
          "nested": {
            "list": [
              1,
              "two",
              null,
              false
            ]
          },
          "note": "line \\"quoted\\"",
          "ok": true,
          "ratio": 0.5,
          "status": "skipped"
        }
        """)

        let minimal = page.items[1]
        XCTAssertNil(minimal.subjectId)
        XCTAssertEqual(minimal.subjectType, "")
        XCTAssertFalse(minimal.hasDetails)
        XCTAssertNil(minimal.subjectRoute)
        XCTAssertEqual(minimal.actionTitle, "Updated settings")
    }

    func testAuditDecodingRejectsMissingRequiredFields() async {
        let script = ScriptTransport([{ Fixture.reply($0, "{\"items\":[{\"id\":\"e1\"}],\"nextCursor\":null}") }])
        do {
            _ = try await JesterAPI.scripted(script).auditEvents()
            XCTFail("Expected invalidResponse")
        } catch {
            XCTAssertEqual(error as? JesterError, .invalidResponse)
        }
    }

    // MARK: Presentation

    func testSubjectRoutes() {
        let at = Date()
        XCTAssertEqual(AuditEvent(id: "1", action: "meme.approve", subjectType: "meme", subjectId: Fixture.memeID, at: at).subjectRoute,
                       .meme(Fixture.memeID))
        XCTAssertEqual(AuditEvent(id: "2", action: "post.queue", subjectType: "post", subjectId: Fixture.queuedID, at: at).subjectRoute,
                       .post(Fixture.queuedID))
        XCTAssertNil(AuditEvent(id: "3", action: "post.queue", subjectType: "post", subjectId: "not-a-uuid", at: at).subjectRoute)
        XCTAssertNil(AuditEvent(id: "4", action: "meme.reject", subjectType: "hardSet", subjectId: Fixture.memeID, at: at).subjectRoute)
        XCTAssertNil(AuditEvent(id: "5", action: "settings.update", subjectType: "setting", subjectId: "ai.paused", at: at).subjectRoute)
        XCTAssertEqual(AuditEvent(id: "6", action: "x", subjectType: "instagram_account", at: at).subjectTitle, "Instagram account")
        XCTAssertEqual(AuditEvent(id: "7", action: "x", subjectType: "some_thing", at: at).subjectTitle, "Some thing")
        XCTAssertEqual(AuditEvent(id: "8", action: "x", subjectId: "0190a000-0000", at: at).shortSubjectID, "0190a000")
    }

    func testActionLabels() {
        XCTAssertEqual(AuditAction.title(for: "triage.accept"), "Accepted in triage")
        XCTAssertEqual(AuditAction.title(for: "post.publish-now"), "Requested immediate publish")
        XCTAssertEqual(AuditAction.title(for: "immich.delete"), "Deleted from Immich")
        XCTAssertEqual(AuditAction.title(for: "immich.delete", data: .object(["status": .string("failed")])), "Immich deletion failed")
        XCTAssertEqual(AuditAction.title(for: "hardSet.ready"), "Image set ready")
        XCTAssertEqual(AuditAction.title(for: "queue.someNewThing"), "Queue some new thing")
        XCTAssertEqual(AuditAction.title(for: "post.render_ok-now"), "Post render ok now")
        XCTAssertEqual(AuditAction.title(for: ""), "")
    }

    func testFilterActions() {
        XCTAssertNil(ActivityFilter.all.action)
        XCTAssertEqual(ActivityFilter.memes.action, "meme.")
        XCTAssertEqual(Set(ActivityFilter.allCases.compactMap(\.action)).count, ActivityFilter.allCases.count - 1)
    }

    // MARK: Store

    func testStorePagesUntilTheLastCursor() async {
        let script = ScriptTransport([
            { Fixture.reply($0, Self.page(0..<3, next: Self.id(2))) },
            { request in
                XCTAssertTrue(request.queryItems.contains(URLQueryItem(name: "cursor", value: Self.id(2))))
                // An overlapping row is not listed twice.
                return Fixture.reply(request, Self.page(2..<5, next: Self.id(4)))
            },
            { Fixture.reply($0, Self.page(5..<6, next: nil)) }
        ])
        let store = ActivityStore(api: .scripted(script), pageSize: 3)
        await store.refresh()
        XCTAssertTrue(store.loaded)
        XCTAssertEqual(store.events.count, 3)
        XCTAssertTrue(store.hasMore)

        await store.loadMore()
        XCTAssertEqual(store.events.map(\.id), (0..<5).map(Self.id))
        await store.loadMore()
        XCTAssertEqual(store.events.count, 6)
        XCTAssertFalse(store.hasMore)

        await store.loadMore() // No cursor: no request.
        let remaining = await script.remaining
        XCTAssertEqual(remaining, 0)
        let requests = await script.requests
        XCTAssertEqual(requests.count, 3)
        XCTAssertTrue(requests.allSatisfy { $0.queryItems.contains(URLQueryItem(name: "limit", value: "3")) })
    }

    func testStoreStopsWhenTheServerRepeatsTheCursor() async {
        let script = ScriptTransport([
            { Fixture.reply($0, Self.page(0..<2, next: Self.id(1))) },
            { Fixture.reply($0, Self.page(2..<4, next: Self.id(1))) }
        ])
        let store = ActivityStore(api: .scripted(script), pageSize: 2)
        await store.refresh()
        await store.loadMore()
        XCTAssertEqual(store.events.count, 4)
        XCTAssertFalse(store.hasMore)
    }

    func testStoreFilterAndDeletionModeChangeTheQuery() async {
        let script = ScriptTransport([
            { request in
                XCTAssertFalse(request.queryItems.contains { $0.name == "action" })
                return Fixture.reply(request, Self.page(0..<2, next: Self.id(1)))
            },
            { request in
                XCTAssertTrue(request.queryItems.contains(URLQueryItem(name: "action", value: "post.")))
                XCTAssertFalse(request.queryItems.contains { $0.name == "cursor" })
                return Fixture.reply(request, Self.page(5..<6, next: nil))
            },
            { request in
                XCTAssertTrue(request.queryItems.contains(URLQueryItem(name: "action", value: "immich.delete")))
                return Fixture.reply(request, Self.page(7..<8, next: nil))
            },
            { request in
                XCTAssertTrue(request.queryItems.contains(URLQueryItem(name: "action", value: "post.")))
                return Fixture.reply(request, Self.page(5..<6, next: nil))
            }
        ])
        let store = ActivityStore(api: .scripted(script))
        await store.refresh()
        store.toggle(Self.id(0))
        XCTAssertTrue(store.expanded.contains(Self.id(0)))

        await store.select(filter: .posts)
        XCTAssertEqual(store.events.map(\.id), [Self.id(5)])
        XCTAssertTrue(store.expanded.isEmpty)
        XCTAssertFalse(store.hasMore)
        await store.select(filter: .posts) // Unchanged: no request.

        await store.select(mode: .deletions)
        XCTAssertEqual(store.action, "immich.delete")
        XCTAssertEqual(store.events.map(\.id), [Self.id(7)])

        await store.select(mode: .log)
        XCTAssertEqual(store.action, "post.", "the log keeps its filter")
        let remaining = await script.remaining
        XCTAssertEqual(remaining, 0)
    }

    func testStoreErrorPaths() async {
        let script = ScriptTransport([
            { Fixture.reply($0, "{\"error\":\"internal\",\"message\":\"Audit log unavailable\"}", status: 500) },
            { Fixture.reply($0, Self.page(0..<2, next: Self.id(1))) },
            { _ in throw URLError(.timedOut) },
            { Fixture.reply($0, Self.page(2..<3, next: nil)) },
            { Fixture.reply($0, "{\"error\":\"internal\",\"message\":\"Still down\"}", status: 503) },
            { Fixture.reply($0, "{\"error\":\"internal\",\"message\":\"Filter down\"}", status: 503) }
        ])
        let store = ActivityStore(api: .scripted(script), pageSize: 2)
        await store.refresh()
        XCTAssertEqual(store.error, "Audit log unavailable")
        XCTAssertFalse(store.loaded)
        XCTAssertFalse(store.loading)

        await store.refresh()
        XCTAssertNil(store.error)
        XCTAssertEqual(store.events.count, 2)

        await store.loadMore()
        XCTAssertNotNil(store.moreError)
        XCTAssertEqual(store.events.count, 2, "a failed page keeps what was loaded")
        XCTAssertTrue(store.hasMore)
        XCTAssertFalse(store.loadingMore)

        await store.loadMore()
        XCTAssertNil(store.moreError)
        XCTAssertEqual(store.events.count, 3)

        await store.refresh()
        XCTAssertEqual(store.error, "Still down")
        XCTAssertEqual(store.events.count, 3, "a failed refresh keeps the same filter's events")

        await store.select(filter: .triage)
        XCTAssertEqual(store.error, "Filter down")
        XCTAssertTrue(store.events.isEmpty, "never show another filter's events")
        XCTAssertFalse(store.loaded)
    }

    func testFixtureRoutesPageAndFilter() async throws {
        let routes = ActivityFixtureRoutes()
        func get(_ query: String) async throws -> [String: Any] {
            let request = URLRequest(url: URL(string: "https://jester.example.invalid/api/audit?\(query)")!)
            let reply = try await routes.respond(to: request)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(reply).0) as? [String: Any])
        }
        let first = try await get("limit=50")
        XCTAssertEqual((first["items"] as? [Any])?.count, 50)
        let cursor = try XCTUnwrap(first["nextCursor"] as? String)
        let second = try await get("limit=50&cursor=\(cursor)")
        XCTAssertEqual((second["items"] as? [Any])?.count, 25)
        XCTAssertTrue(second["nextCursor"] is NSNull)
        let deletions = try await get("action=immich.delete")
        let actions = (deletions["items"] as? [[String: Any]])?.compactMap { $0["action"] as? String } ?? []
        XCTAssertFalse(actions.isEmpty)
        XCTAssertTrue(actions.allSatisfy { $0 == "immich.delete" })
    }
}
