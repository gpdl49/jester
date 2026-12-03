#if DEBUG
import Foundation

/// In-memory routes for the Triage slice in previews and `-fixture-workspace`.
/// Decisions, accept-above and reset change the fixture for that run.
actor TriageFixtureRoutes: FixtureRoutes {
    static func candidateID(_ n: Int) -> String { String(format: "00000000-0000-4000-8000-0000000a%04d", n) }

    private static let kinds = ["meme", "reaction_image", "comic", "social_screenshot", "chat_screenshot",
                                "other_screenshot", "photo", "document"]
    private static let reasons = [
        "Top and bottom caption over a stock photo, classic meme layout.",
        "A cropped reaction face with no caption; often reused as a reply.",
        "Four-panel comic with speech bubbles.",
        "Screenshot of a social post with a joke and engagement counts.",
        "Chat screenshot with a punchline in the last message.",
        "Settings screen screenshot; no humour.",
        "A camera photo of a dog in a park.",
        "Scanned receipt."
    ]

    private var assets: [[String: Any]]

    init(count: Int = 72) {
        assets = (0..<count).map { n in
            let kind = n % Self.kinds.count
            let probability = max(0.02, 0.99 - Double(n) * 0.013)
            let status: String = switch n % 12 {
            case 9: "accepted"
            case 10: "rejected"
            case 11: n % 24 == 11 ? "error" : "pending"
            default: "scored"
            }
            let scored = status != "pending" && status != "error"
            let day = String(format: "%02d", n % 28 + 1)
            return [
                "id": Self.candidateID(n),
                "immichId": "imm-\(n)",
                "originalFileName": "IMG_\(4000 + n).\(n % 3 == 0 ? "PNG" : "JPG")",
                "mimeType": n % 3 == 0 ? "image/png" : "image/jpeg",
                "width": 1170, "height": 2532 - (n % 5) * 300,
                "fileCreatedAt": "2030-02-\(day)T10:00:00.000Z",
                "prefilterScore": 3 + n % 4,
                "prefilterSignals": ["mime": n % 3 == 0, "screenDims": true],
                "smartHits": n % 2 == 0 ? ["meme"] : [],
                "triageStatus": status,
                "memeProbability": scored ? probability : NSNull(),
                "triageResult": scored
                    ? ["memeProbability": probability, "kind": Self.kinds[kind], "reason": Self.reasons[kind]] as [String: Any]
                    : NSNull(),
                "memeId": NSNull(),
                "error": status == "error" ? "Immich preview timed out" : NSNull(),
                "previewUrl": "/api/triage/\(Self.candidateID(n))/preview"
            ]
        }
    }

    func respond(to request: URLRequest) async throws -> (Data, HTTPURLResponse)? {
        guard let url = request.url, url.path.hasPrefix("/api/triage") else { return nil }
        let method = request.httpMethod ?? "GET"
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let parts = url.path.split(separator: "/").map(String.init)
        switch (method, parts.count) {
        case ("GET", 2):
            return try list(request, url: url)
        case ("POST", 3) where parts[2] == "decisions":
            let decisions = body["decisions"] as? [[String: Any]] ?? []
            guard (1...200).contains(decisions.count) else {
                return Fixture.reply(request, #"{"error":"validation","message":"Send 1 to 200 decisions."}"#, status: 400)
            }
            var accepted = 0, rejected = 0
            for item in decisions {
                guard let id = item["immichAssetId"] as? String, let decision = item["decision"] as? String,
                      let index = index(id), ["scored", "pending", "error"].contains(assets[index]["triageStatus"] as? String)
                else { continue }
                assets[index]["triageStatus"] = decision == "accept" ? "accepted" : "rejected"
                if decision == "accept" { accepted += 1 } else { rejected += 1 }
            }
            return try json(["accepted": accepted, "rejected": rejected], request)
        case ("POST", 3) where parts[2] == "accept-above":
            let minimum = body["minProbability"] as? Double ?? 1
            var accepted = 0
            for i in assets.indices where assets[i]["triageStatus"] as? String == "scored"
                && (assets[i]["memeProbability"] as? Double ?? -1) >= minimum {
                assets[i]["triageStatus"] = "accepted"
                accepted += 1
            }
            return try json(["accepted": accepted], request)
        case ("GET", 4) where parts[3] == "preview":
            guard index(parts[2]) != nil else { return notFound(request) }
            return (Fixture.png, Fixture.reply(request, headers: ["Content-Type": "image/png"]).1)
        case ("POST", 4) where parts[3] == "reset":
            guard let i = index(parts[2]) else { return notFound(request) }
            if assets[i]["triageStatus"] as? String == "imported" {
                return Fixture.reply(request, #"{"error":"conflict","message":"Asset has already been imported"}"#, status: 409)
            }
            assets[i]["triageStatus"] = assets[i]["memeProbability"] is Double ? "scored" : "pending"
            assets[i]["error"] = NSNull()
            return try json(assets[i], request)
        default:
            return notFound(request)
        }
    }

    private func list(_ request: URLRequest, url: URL) throws -> (Data, HTTPURLResponse) {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        let status = value("status") ?? "scored"
        let minimum = value("minProbability").flatMap(Double.init)
        let limit = value("limit").flatMap(Int.init) ?? 50
        let matching = assets.filter { asset in
            guard asset["triageStatus"] as? String == status else { return false }
            guard let minimum else { return true }
            return (asset["memeProbability"] as? Double ?? -1) >= minimum
        }
        // The fixture is already sorted by probability, highest first.
        var start = 0
        if let cursor = value("cursor"), let index = matching.firstIndex(where: { $0["id"] as? String == cursor }) {
            start = index + 1
        }
        let page = Array(matching.dropFirst(start).prefix(limit))
        let more = start + page.count < matching.count
        return try json(["items": page, "nextCursor": more ? (page.last?["id"] ?? NSNull()) : NSNull()], request)
    }

    private func index(_ id: String) -> Int? { assets.firstIndex { $0["id"] as? String == id } }

    private func notFound(_ request: URLRequest) -> (Data, HTTPURLResponse) {
        Fixture.reply(request, #"{"error":"not_found","message":"Triage candidate not found"}"#, status: 404)
    }
}
#endif
