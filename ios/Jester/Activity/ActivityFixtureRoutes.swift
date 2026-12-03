#if DEBUG
import Foundation

/// In-memory routes for the Activity slice in previews and `-fixture-workspace`.
/// Answers `GET /api/audit` with a generated log that pages by event ID and
/// filters by action prefix, like `lib/audit/list.ts`.
struct ActivityFixtureRoutes: FixtureRoutes {
    func respond(to request: URLRequest) async throws -> (Data, HTTPURLResponse)? {
        guard let url = request.url, url.path == "/api/audit", (request.httpMethod ?? "GET") == "GET" else { return nil }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        let limit = min(max(Int(value("limit") ?? "") ?? 50, 1), 100)
        var events = Self.events(now: .now)
        if let action = value("action"), !action.isEmpty { events = events.filter { ($0["action"] as? String)?.hasPrefix(action) == true } }
        if let cursor = value("cursor") {
            guard let index = events.firstIndex(where: { $0["id"] as? String == cursor }) else {
                return Fixture.reply(request, "{\"error\":\"bad_request\",\"message\":\"Unknown cursor\"}", status: 400)
            }
            events = Array(events[(index + 1)...])
        }
        let page = Array(events.prefix(limit))
        let next: Any = events.count > limit ? (page.last?["id"] ?? NSNull()) : NSNull()
        return try json(["items": page, "nextCursor": next], request)
    }

    static func eventID(_ index: Int) -> String {
        String(format: "00000000-0000-4000-8000-%012ld", 900_000 + index)
    }

    /// Newest first: a minute or so apart, cycling through the actions the
    /// server records.
    static func events(now: Date) -> [[String: Any]] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let user: [String: Any] = ["id": Fixture.viewer.id, "email": "preview@example.invalid", "username": "preview"]
        let asset = "00000000-0000-4000-8000-0000000000f1"
        let templates: [(String, String, String?, [String: Any], Bool)] = [
            ("meme.approve", "meme", Fixture.memeID, [:], true),
            ("post.queue", "post", Fixture.queuedID, ["scheduledAt": NSNull()], true),
            ("immich.delete", "immich_asset", asset,
             ["immichId": "5f1c2d3e-0000-4000-8000-00000000abcd", "memeId": Fixture.secondMemeID, "status": "done",
              "verifiedSha256": "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"], false),
            ("triage.accept", "immich_asset", asset, ["memeProbability": 0.92], true),
            ("settings.update", "setting", "ai.dailyBudgetUsd", ["from": 0.25, "to": 0.5], true),
            ("post.publish", "post", Fixture.queuedID, ["igMediaId": "17890000000000000", "permalink": "https://instagram.example.invalid/p/abc"], false),
            ("immich.delete", "immich_asset", asset,
             ["immichId": "6a7b8c9d-0000-4000-8000-00000000ef01", "memeId": Fixture.thirdMemeID, "status": "skipped"], false),
            ("meme.reject", "meme", Fixture.thirdMemeID, ["from": "inbox", "to": "rejected"], true),
            ("attribution.confirm", "meme", Fixture.memeID, ["creditText": "@weekendcat", "handles": ["weekendcat"]], true),
            ("instagram.token_check", "instagram_account", nil, ["ok": true, "expiresInDays": 41], false),
            ("immich.delete", "immich_asset", asset,
             ["immichId": "7b8c9d0e-0000-4000-8000-000000001234", "memeId": NSNull(), "status": "failed",
              "error": "Immich returned HTTP 500"], false)
        ]
        return (0..<75).map { index in
            let (action, type, subject, data, byUser) = templates[index % templates.count]
            return [
                "id": eventID(index),
                "actor": byUser ? user : NSNull(),
                "action": action,
                "subjectType": type,
                "subjectId": subject ?? NSNull(),
                "data": data,
                "at": iso.string(from: now.addingTimeInterval(-Double(index) * 97 - 30))
            ]
        }
    }
}
#endif
