import Foundation
import XCTest
@testable import Jester

/// Answers by path, for stores that issue requests concurrently.
private actor PathTransport: HTTPTransport {
    typealias Handler = @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)
    private var handlers: [String: Handler]
    private(set) var paths: [String] = []

    init(_ handlers: [String: Handler]) { self.handlers = handlers }

    func set(_ path: String, _ handler: @escaping Handler) { handlers[path] = handler }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let path = request.url?.path ?? ""
        paths.append(path)
        guard let handler = handlers[path] else {
            XCTFail("Unexpected request \(path)")
            throw JesterError.invalidResponse
        }
        return try handler(request)
    }
}

@MainActor
final class DashboardTests: XCTestCase {
    nonisolated private static let fixtureJSON: String = {
        let data = try! JSONSerialization.data(withJSONObject: DashboardFixtureRoutes().stats(now: Date(timeIntervalSince1970: 1_900_000_000)))
        return String(decoding: data, as: UTF8.self)
    }()

    nonisolated private static func queued(_ id: String, scheduledAt: String?) -> String {
        Fixture.post(id, status: .queued, caption: id, scheduledAt: scheduledAt, detail: false)
    }

    // MARK: API

    func testStatsRequestAndDecoding() async throws {
        let script = ScriptTransport([{ request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/stats")
            XCTAssertTrue(request.queryItems.isEmpty)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
            return Fixture.reply(request, DashboardTests.fixtureJSON)
        }])
        let stats = try await JesterAPI.scripted(script).dashboardStats()
        XCTAssertEqual(stats.triage(.scored), 37)
        XCTAssertEqual(stats.triage(.error), 3)
        XCTAssertEqual(stats.memes(.inbox), 24)
        XCTAssertEqual(stats.memes(.archived), 455)
        XCTAssertEqual(stats.queuedPosts, 9)
        XCTAssertEqual(stats.publishedPosts, 318)
        XCTAssertEqual(stats.nextPost?.id, Fixture.queuedID)
        XCTAssertEqual(stats.nextPost?.kind, "image")
        XCTAssertNotNil(stats.nextPost?.scheduledAt)
        XCTAssertEqual(stats.aiSpend.dailyBudgetUsd, 0.5)
        XCTAssertEqual(stats.aiSpend.monthUsd, 7.9021, accuracy: 0.00001)
        XCTAssertNotNil(stats.sync.lastRunAt)
        XCTAssertNil(stats.sync.lastError)
        XCTAssertTrue(stats.sync.backfillDone)
        XCTAssertEqual(stats.sync.assetsSeen, 4_870)
        XCTAssertEqual(stats.features, DashboardStats.Features())
        XCTAssertTrue(stats.features.notices.isEmpty)
        let remaining = await script.remaining
        XCTAssertEqual(remaining, 0)
    }

    func testStatsToleratesMissingAndUnreadableFields() async throws {
        let json = """
        {"triage":{"scored":2},"memes":{},"nextPost":{"id":"x","status":"mystery"},
         "sync":{"lastRunAt":null},"features":{"ai":false}}
        """
        let script = ScriptTransport([{ Fixture.reply($0, json) }, { Fixture.reply($0, "{}") }])
        let api = JesterAPI.scripted(script)
        let stats = try await api.dashboardStats()
        XCTAssertEqual(stats.triage(.scored), 2)
        XCTAssertEqual(stats.triage(.unscored), 0)
        XCTAssertEqual(stats.memes(.approved), 0)
        XCTAssertNil(stats.nextPost)
        XCTAssertNil(stats.sync.lastRunAt)
        XCTAssertFalse(stats.sync.backfillDone)
        XCTAssertFalse(stats.features.ai)
        XCTAssertTrue(stats.features.instagram)
        XCTAssertEqual(stats.features.notices.map(\.id), ["ai"])

        let empty = try await api.dashboardStats()
        XCTAssertEqual(empty, DashboardStats())
    }

    func testStatsSurfacesServerError() async {
        let script = ScriptTransport([{
            Fixture.reply($0, "{\"error\":\"internal\",\"message\":\"Stats are unavailable\"}", status: 500)
        }])
        do {
            _ = try await JesterAPI.scripted(script).dashboardStats()
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? JesterError, .rejected(status: 500, code: "internal", message: "Stats are unavailable"))
        }
    }

    func testUpcomingPostsAreScheduledOnlySortedAndLimited() async throws {
        let ids = (1...5).map { "00000000-0000-4000-8000-00000000010\($0)" }
        let items = [
            Self.queued(ids[0], scheduledAt: nil),
            Self.queued(ids[1], scheduledAt: "2030-03-12T07:00:00Z"),
            Self.queued(ids[2], scheduledAt: "2030-03-10T07:00:00Z"),
            Self.queued(ids[3], scheduledAt: "2030-03-14T07:00:00Z"),
            Self.queued(ids[4], scheduledAt: "2030-03-11T07:00:00Z")
        ].joined(separator: ",")
        let script = ScriptTransport([{ request in
            XCTAssertEqual(request.url?.path, "/api/posts")
            XCTAssertTrue(request.queryItems.contains(URLQueryItem(name: "status", value: "queued")))
            return Fixture.reply(request, "{\"items\":[\(items)],\"nextCursor\":null}")
        }])
        let upcoming = try await JesterAPI.scripted(script).upcomingScheduledPosts()
        XCTAssertEqual(upcoming.map(\.id), [ids[2], ids[4], ids[1]])
    }

    // MARK: Derived values

    func testFunnelMatchesWebConsole() {
        var stats = DashboardStats(triage: ["unscored": 10, "pending": 5, "scored": 20, "accepted": 4,
                                            "rejected": 30, "imported": 6, "deleted": 25, "error": 7])
        XCTAssertEqual(stats.prefiltered, 100, "falls back to every status except error")
        XCTAssertEqual(stats.triaged, 85)
        XCTAssertEqual(stats.accepted, 35)
        XCTAssertEqual(stats.imported, 31)
        XCTAssertEqual(stats.deletedFromImmich, 25)
        XCTAssertEqual(stats.percentOfPrefiltered(35), 35)

        stats.sync.assetsSeen = 400
        XCTAssertEqual(stats.prefiltered, 400)
        let stages = FunnelStage.stages(for: stats)
        XCTAssertEqual(stages.map(\.count), [400, 85, 35, 31, 25])
        XCTAssertEqual(stages.map(\.percent), [100, 21, 9, 8, 6])
        XCTAssertEqual(stages.map(\.route), [.page(.triage), .page(.triage), .page(.triage), .page(.library), .activity(.deletions)])

        XCTAssertEqual(DashboardStats().percentOfPrefiltered(5), 0)
    }

    func testTilesLinkToTheirPages() {
        let stats = DashboardStats(triage: ["scored": 3], memes: ["inbox": 4, "approved": 5, "archived": 6],
                                   queuedPosts: 7, publishedPosts: 8)
        let tiles = DashboardTile.tiles(for: stats)
        XCTAssertEqual(tiles.map(\.value), [3, 4, 5, 7, 8, 6])
        XCTAssertEqual(tiles.map(\.route), [.page(.triage), .library(.inbox), .library(.approved),
                                            .page(.queue), .page(.queue), .library(.archived)])
    }

    func testAISpendFraction() {
        XCTAssertEqual(DashboardStats.AISpend(todayUsd: 0.25, dailyBudgetUsd: 1).todayFraction, 0.25)
        XCTAssertEqual(DashboardStats.AISpend(todayUsd: 3, dailyBudgetUsd: 1).todayFraction, 1)
        XCTAssertEqual(DashboardStats.AISpend(todayUsd: 0, dailyBudgetUsd: 0).todayFraction, 1,
                       "a zero budget blocks AI jobs and reads as full")
    }

    func testFeatureNoticesListDisabledFeaturesInOrder() {
        let features = DashboardStats.Features(ai: false, immich: true, immichDelete: false, instagram: false)
        XCTAssertEqual(features.notices.map(\.id), ["ai", "immichDelete", "instagram"])
    }

    // MARK: Store

    func testStoreLoadsStatsAndUpcomingPosts() async {
        let scheduled = Self.queued(Fixture.draftID, scheduledAt: "2030-03-10T07:00:00Z")
        let transport = PathTransport([
            "/api/stats": { Fixture.reply($0, DashboardTests.fixtureJSON) },
            "/api/posts": { Fixture.reply($0, "{\"items\":[\(scheduled)],\"nextCursor\":null}") }
        ])
        let store = DashboardStore(api: .scripted(transport))
        XCTAssertFalse(store.loaded)
        await store.refresh()
        XCTAssertTrue(store.loaded)
        XCTAssertFalse(store.loading)
        XCTAssertNil(store.error)
        XCTAssertEqual(store.stats?.queuedPosts, 9)
        XCTAssertEqual(store.nextPosts.map(\.id), [Fixture.draftID])
        let paths = await transport.paths
        XCTAssertEqual(Set(paths), ["/api/stats", "/api/posts"])
    }

    func testStoreFallsBackToNextPostWhenQueueFails() async {
        let transport = PathTransport([
            "/api/stats": { Fixture.reply($0, DashboardTests.fixtureJSON) },
            "/api/posts": { Fixture.reply($0, "{\"error\":\"internal\",\"message\":\"nope\"}", status: 500) }
        ])
        let store = DashboardStore(api: .scripted(transport))
        await store.refresh()
        XCTAssertNil(store.error)
        XCTAssertNil(store.upcoming)
        XCTAssertEqual(store.nextPosts.map(\.id), [Fixture.queuedID])
    }

    func testStoreFallsBackToNextPostWhenNothingIsScheduled() async {
        let unscheduled = Self.queued(Fixture.draftID, scheduledAt: nil)
        let transport = PathTransport([
            "/api/stats": { Fixture.reply($0, DashboardTests.fixtureJSON) },
            "/api/posts": { Fixture.reply($0, "{\"items\":[\(unscheduled)],\"nextCursor\":null}") }
        ])
        let store = DashboardStore(api: .scripted(transport))
        await store.refresh()
        XCTAssertEqual(store.upcoming, [])
        XCTAssertEqual(store.nextPosts.map(\.id), [Fixture.queuedID])
    }

    func testStoreReportsErrorsAndRecovers() async {
        let transport = PathTransport([
            "/api/stats": { Fixture.reply($0, "{\"error\":\"forbidden\",\"message\":\"Not allowed\"}", status: 403) },
            "/api/posts": { Fixture.reply($0, "{\"items\":[],\"nextCursor\":null}") }
        ])
        let store = DashboardStore(api: .scripted(transport))
        await store.refresh()
        XCTAssertEqual(store.error, "Not allowed")
        XCTAssertFalse(store.loaded)
        XCTAssertFalse(store.loading)

        await transport.set("/api/stats") { Fixture.reply($0, DashboardTests.fixtureJSON) }
        await store.refresh()
        XCTAssertNil(store.error)
        XCTAssertTrue(store.loaded)

        // A failed refresh keeps the last stats on screen with the error.
        await transport.set("/api/stats") { _ in throw URLError(.notConnectedToInternet) }
        await store.refresh()
        XCTAssertNotNil(store.error)
        XCTAssertEqual(store.stats?.publishedPosts, 318)
    }

    func testFixtureRoutesAnswerStatsOnly() async throws {
        let routes = DashboardFixtureRoutes()
        var request = URLRequest(url: Fixture.origin.appending(path: "/api/stats"))
        let reply = try await routes.respond(to: request)
        XCTAssertEqual(reply?.1.statusCode, 200)
        request.url = Fixture.origin.appending(path: "/api/posts")
        let other = try await routes.respond(to: request)
        XCTAssertNil(other)
    }
}
