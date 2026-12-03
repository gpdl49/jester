#if DEBUG
import Foundation

/// In-memory routes for the Dashboard slice in previews and `-fixture-workspace`.
/// Answers `GET /api/stats`; the queue's `GET /api/posts` comes from the shared
/// fixture transport.
struct DashboardFixtureRoutes: FixtureRoutes {
    var featuresOff = false

    func respond(to request: URLRequest) async throws -> (Data, HTTPURLResponse)? {
        guard request.url?.path == "/api/stats", (request.httpMethod ?? "GET") == "GET" else { return nil }
        return try json(stats(now: .now), request)
    }

    func stats(now: Date) -> [String: Any] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let nextAt = iso.string(from: now.addingTimeInterval(5 * 3600))
        let lastRun = iso.string(from: now.addingTimeInterval(-7 * 60))
        let nextPost: [String: Any] = [
            "id": Fixture.queuedID, "accountId": NSNull(), "kind": "image", "status": "queued",
            "caption": "Lunch break", "queuePosition": NSNull(), "scheduledAt": nextAt,
            "publishedAt": NSNull(), "permalink": NSNull(), "error": NSNull(),
            "thumbUrl": "/api/memes/\(Fixture.secondMemeID)/media/thumb", "itemCount": 1,
            "createdAt": lastRun, "updatedAt": lastRun
        ]
        return [
            "triage": ["unscored": 412, "pending": 18, "scored": 37, "accepted": 6, "rejected": 1_204,
                       "imported": 88, "deleted": 512, "error": 3],
            "memes": ["inbox": 24, "approved": 61, "rejected": 140, "archived": 455],
            "queuedPosts": 9,
            "publishedPosts": 318,
            "nextPost": nextPost,
            "aiSpend": ["todayUsd": 0.4173, "monthUsd": 7.9021, "dailyBudgetUsd": 0.5],
            "sync": ["lastRunAt": lastRun,
                     "lastError": featuresOff ? "Immich returned HTTP 503" : NSNull(),
                     "backfillDone": !featuresOff, "backfillPage": 42, "assetsSeen": 4_870],
            "features": ["ai": !featuresOff, "immich": true, "immichDelete": !featuresOff, "instagram": !featuresOff]
        ]
    }
}
#endif
