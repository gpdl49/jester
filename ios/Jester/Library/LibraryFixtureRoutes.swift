#if DEBUG
import Foundation

/// In-memory routes for the Library slice in previews and `-fixture-workspace`.
/// Answers library `GET /api/memes` requests (all filters, sorts and an
/// opaque cursor; picker requests without `sort` fall through to the core),
/// `GET /api/tags` and `POST /api/memes/bulk`. It watches `POST /api/posts`
/// (answered by the core routes) so memes put in a new draft show as taken.
actor LibraryFixtureRoutes: FixtureRoutes {
    struct Row: Sendable {
        let id: String
        let description: String
        var template: String? = nil
        var status = "approved"
        var postability: Int? = nil
        var rating: Int? = nil
        var tags: [String] = []
        var sensitive: [String] = []
        var credit: String? = nil
        var duplicateOf: String? = nil
        var panels: Int? = nil
        var postId: String? = nil
        var postStatus: String? = nil
        /// Days before the fixture reference date.
        var age: Int = 0
    }

    private var rows: [Row]

    init() { rows = Self.seed }

    func respond(to request: URLRequest) async throws -> (Data, HTTPURLResponse)? {
        guard let url = request.url else { return nil }
        let method = request.httpMethod ?? "GET"
        switch (method, url.path) {
        case ("GET", "/api/memes"):
            // The library always sends `sort`. Without it the request comes
            // from the queue's meme picker (`approvedMemes`); the core routes
            // answer that so post ownership stays consistent with their posts.
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard query.contains(where: { $0.name == "sort" }) else { return nil }
            return try list(request)
        case ("GET", "/api/tags"):
            return try json(tagCounts(), request)
        case ("POST", "/api/memes/bulk"):
            return try bulk(request)
        case ("POST", "/api/posts"):
            // Let the core routes create the draft; mark its memes as taken.
            let ids = (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })?["memeIds"] as? [String] ?? []
            for index in rows.indices where ids.contains(rows[index].id) {
                rows[index].postId = UUID().uuidString.lowercased()
                rows[index].postStatus = "draft"
            }
            return nil
        default:
            return nil
        }
    }

    // MARK: GET /api/memes

    private func list(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            query.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 }
        }
        var matches = rows
        if let status = value("status") {
            matches = matches.filter { $0.status == status }
        } else {
            matches = matches.filter { $0.status != "rejected" && $0.status != "archived" }
        }
        if let tag = value("tag")?.lowercased() { matches = matches.filter { $0.tags.contains(tag) } }
        if let template = value("template") {
            matches = matches.filter { $0.template?.caseInsensitiveCompare(template) == .orderedSame }
        }
        if let search = value("q") {
            matches = matches.filter { row in
                ([row.description, row.template ?? ""] + row.tags).contains { $0.localizedCaseInsensitiveContains(search) }
            }
        }
        if let minimum = value("minPostability").flatMap(Int.init) {
            matches = matches.filter { ($0.postability ?? -1) >= minimum }
        }
        if let sensitive = value("sensitive") { matches = matches.filter { $0.sensitive.isEmpty == (sensitive == "false") } }
        if let credit = value("hasAttribution") { matches = matches.filter { ($0.credit != nil) == (credit == "true") } }
        if let duplicates = value("duplicates") {
            matches = matches.filter { ($0.duplicateOf != nil) == (duplicates == "true") }
        }
        switch value("sort") ?? "newest" {
        case "oldest": matches.sort { $0.age > $1.age }
        case "postability": matches.sort { ($0.postability ?? -1) > ($1.postability ?? -1) }
        case "rating": matches.sort { ($0.rating ?? 0) > ($1.rating ?? 0) }
        default: matches.sort { $0.age < $1.age }
        }
        let limit = value("limit").flatMap(Int.init) ?? 60
        let offset = value("cursor").flatMap(Self.offset(from:)) ?? 0
        let page = Array(matches.dropFirst(offset).prefix(limit))
        let next = offset + limit < matches.count ? Self.cursor(for: offset + limit) : nil
        return try json(["items": page.map(Self.object), "nextCursor": Self.null(next)], request)
    }

    private static func cursor(for offset: Int) -> String {
        Data("o:\(offset)".utf8).base64EncodedString()
    }

    private static func offset(from cursor: String) -> Int? {
        guard let data = Data(base64Encoded: cursor), let text = String(data: data, encoding: .utf8),
              text.hasPrefix("o:") else { return nil }
        return Int(text.dropFirst(2))
    }

    // MARK: Tags and bulk

    private func tagCounts() -> [[String: Any]] {
        var counts: [String: Int] = [:]
        for row in rows { for tag in row.tags { counts[tag, default: 0] += 1 } }
        return counts.keys.sorted().map { name in
            ["name": name, "kind": Self.userTags.contains(name) ? "user" : "topic", "count": counts[name] ?? 0]
        }
    }

    private static let userTags: Set<String> = ["favourites", "friday"]

    private func bulk(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let ids = Set(body["ids"] as? [String] ?? [])
        let action = body["action"] as? String ?? ""
        let tag = (body["tag"] as? String)?.lowercased().trimmingCharacters(in: .whitespaces)
        let targets = rows.indices.filter { ids.contains(rows[$0].id) }
        var updated = 0
        switch action {
        case "approve", "reject", "archive":
            let status = ["approve": "approved", "reject": "rejected", "archive": "archived"][action]!
            if status != "approved", targets.contains(where: { ["draft", "queued", "publishing"].contains(rows[$0].postStatus ?? "") }) {
                return Fixture.reply(request, "{\"error\":\"conflict\",\"message\":\"Cannot \(action) memes that are in a draft or queued post\"}", status: 409)
            }
            for index in targets where rows[index].status != status {
                rows[index].status = status
                updated += 1
            }
        case "tag", "untag":
            guard let tag, !tag.isEmpty else {
                return Fixture.reply(request, "{\"error\":\"bad_request\",\"message\":\"Tag name is required for \(action) action\"}", status: 400)
            }
            for index in targets {
                if action == "tag", !rows[index].tags.contains(tag) {
                    rows[index].tags.append(tag)
                    updated += 1
                } else if action == "untag", rows[index].tags.contains(tag) {
                    rows[index].tags.removeAll { $0 == tag }
                    updated += 1
                }
            }
        case "analyze", "attribute":
            updated = targets.count
        default:
            return Fixture.reply(request, "{\"error\":\"bad_request\",\"message\":\"Unknown action\"}", status: 400)
        }
        return try json(["updated": updated], request)
    }

    // MARK: Data

    private static let reference = Date(timeIntervalSince1970: 1_900_000_000)

    private static func null(_ value: Any?) -> Any { value ?? NSNull() }

    private static func object(_ row: Row) -> [String: Any] {
        let iso = ISO8601DateFormatter()
        let created = iso.string(from: reference.addingTimeInterval(TimeInterval(-row.age * 86_400)))
        let taken = iso.string(from: reference.addingTimeInterval(TimeInterval(-(row.age + 30) * 86_400)))
        let flags = Set(row.sensitive)
        var object: [String: Any] = [
            "id": row.id, "source": row.age.isMultiple(of: 3) ? "immich" : "upload", "status": row.status,
            "width": 1080, "height": 1080, "blurhash": NSNull(), "takenAt": taken,
            "description": row.description, "template": null(row.template),
            "postability": null(row.postability), "rating": null(row.rating),
            "tags": row.tags.map { ["name": $0, "kind": userTags.contains($0) ? "user" : "topic", "source": "ai"] },
            "sensitivity": row.sensitive.isEmpty && row.postability == nil ? NSNull() : [
                "nsfw": flags.contains("nsfw"), "politics": flags.contains("politics"),
                "slurs": flags.contains("slurs"), "personalData": flags.contains("personalData"), "notes": NSNull()
            ] as [String: Any],
            "hasAttribution": row.credit != nil, "creditText": null(row.credit),
            "duplicateOfId": null(row.duplicateOf), "renditionsReady": true,
            "postId": null(row.postId), "postStatus": null(row.postStatus),
            "thumbUrl": "/api/memes/\(row.id)/media/thumb", "createdAt": created, "updatedAt": created
        ]
        if let panels = row.panels {
            object["hardSet"] = ["id": "00000000-0000-4000-8000-0000000005\(row.id.suffix(2))", "count": panels, "position": 0]
        }
        return object
    }

    private static func id(_ number: Int) -> String {
        String(format: "00000000-0000-4000-8000-%012d", 100 + number)
    }

    static let seed: [Row] = [
        Row(id: Fixture.memeID, description: "A cat with weekend plans", template: "Drake", postability: 82, rating: 4,
            tags: ["cats", "weekend"], credit: "@weekendcat", postId: Fixture.draftID, postStatus: "draft", age: 1),
        Row(id: Fixture.secondMemeID, description: "A dog waiting for lunch", postability: 71, rating: 3,
            tags: ["dogs", "food"], postId: Fixture.queuedID, postStatus: "queued", age: 2),
        Row(id: Fixture.thirdMemeID, description: "A rabbit checking the time", template: "Distracted boyfriend",
            postability: 64, tags: ["rabbits", "work"], age: 3),
        Row(id: id(1), description: "Monday standup, a four-panel comic", postability: 91, rating: 5,
            tags: ["work", "comics"], credit: "@officecomics", panels: 4, age: 0),
        Row(id: id(2), description: "Debugging at 3am", template: "This is fine", postability: 88, rating: 4,
            tags: ["programming", "work"], age: 4),
        Row(id: id(3), description: "The group chat after one message", status: "inbox", postability: 55,
            tags: ["friends"], age: 0),
        Row(id: id(4), description: "Election night in one image", status: "inbox", postability: 47,
            tags: ["news"], sensitive: ["politics"], age: 1),
        Row(id: id(5), description: "Screenshot with a phone number visible", status: "inbox", postability: 38,
            tags: ["screenshots"], sensitive: ["personalData"], age: 2),
        Row(id: id(6), description: "Cat knocks the mug off the desk", template: "Drake", postability: 77,
            tags: ["cats", "favourites"], credit: "@mugcat", age: 5),
        Row(id: id(7), description: "Cat knocks the mug off the desk (repost)", template: "Drake", status: "inbox",
            postability: 70, tags: ["cats"], duplicateOf: id(6), age: 6),
        Row(id: id(8), description: "Friday deploys, a long thread", postability: 84, rating: 4,
            tags: ["programming", "friday"], panels: 12, age: 7),
        Row(id: id(9), description: "Plants that survived the winter", postability: 52, tags: ["plants"], age: 8),
        Row(id: id(10), description: "Coffee before and after", template: "Expanding brain", postability: 66,
            rating: 3, tags: ["coffee", "favourites"], credit: "@beanmemes", age: 9),
        Row(id: id(11), description: "When the meeting could have been an email", status: "inbox", postability: 79,
            tags: ["work"], age: 10),
        Row(id: id(12), description: "Low-effort pun", status: "rejected", postability: 12, tags: ["puns"], age: 11),
        Row(id: id(13), description: "Summer 2019 throwback", status: "archived", postability: 41,
            tags: ["throwback"], postId: id(90), postStatus: "published", age: 12),
        Row(id: id(14), description: "Dog meets vacuum cleaner", postability: 73, rating: 4,
            tags: ["dogs"], postId: id(91), postStatus: "published", age: 13),
        Row(id: id(15), description: "Unanalysed upload", status: "inbox", age: 14),
        Row(id: id(16), description: "Weekend hike, three panels", postability: 68, tags: ["weekend", "outdoors"],
            panels: 3, age: 15),
        Row(id: id(17), description: "Sourdough starter has a name now", postability: 59, rating: 2,
            tags: ["food"], age: 16),
        Row(id: id(18), description: "Pigeon with a business plan", template: "Change my mind", postability: 86,
            rating: 5, tags: ["birds", "work"], credit: "@pigeoninc", age: 17),
        Row(id: id(19), description: "Cat yelling at a salad", template: "Woman yelling at cat", postability: 93,
            rating: 5, tags: ["cats", "food"], age: 18),
        Row(id: id(20), description: "Keyboard covered in crumbs", status: "inbox", postability: 44,
            tags: ["programming"], age: 19),
        Row(id: id(21), description: "Laundry mountain", postability: 61, tags: ["home"], age: 20),
        Row(id: id(22), description: "Too many tabs open", template: "Expanding brain", postability: 74,
            tags: ["programming"], age: 21),
        Row(id: id(23), description: "Rainy day plans cancelled", status: "inbox", postability: 58,
            tags: ["weekend"], age: 22)
    ]

    /// Decoded seed rows for previews.
    static func sampleMemes() -> [Meme] {
        let api = JesterAPI(session: JesterSession(origin: Fixture.origin, mediaHost: "storage.example.invalid", tokens: Fixture.Tokens()),
                            transport: Fixture.PreviewTransport())
        guard let data = try? JSONSerialization.data(withJSONObject: seed.map(object)) else { return [] }
        return (try? api.decode(data)) ?? []
    }
}
#endif
