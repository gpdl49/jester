#if DEBUG
import SwiftUI

enum Fixture {
    static let origin = URL(string: "https://jester.example.invalid")!
    static let memeID = "00000000-0000-4000-8000-000000000001"
    static let secondMemeID = "00000000-0000-4000-8000-000000000002"
    static let thirdMemeID = "00000000-0000-4000-8000-000000000003"
    static let draftID = "00000000-0000-4000-8000-000000000011"
    static let queuedID = "00000000-0000-4000-8000-000000000012"
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lQAAAABJRU5ErkJggg==")!

    static let viewer = Viewer(id: "00000000-0000-4000-8000-0000000000aa", sub: "preview", email: "preview@example.invalid",
                               username: "preview", groups: ["jester", "jester-admin"], isAdmin: true)

    /// Each slice answers its own requests in `<Slice>/<Slice>FixtureRoutes.swift`
    /// and returns nil for the rest. They run before the queue routes below,
    /// so a slice may also replace one of those (Library owns `GET /api/memes`).
    static func sliceRoutes() -> [any FixtureRoutes] {
        [DashboardFixtureRoutes(), TriageFixtureRoutes(), LibraryFixtureRoutes(), MemeDetailFixtureRoutes(),
         UploadFixtureRoutes(), ActivityFixtureRoutes()]
    }

    struct Tokens: AccessTokenProviding {
        func accessToken(replacing rejectedToken: String?) async throws -> String { "preview" }
    }

    static func meme(_ id: String = memeID, owner: String? = nil) -> String {
        let title = switch id {
        case memeID: "A cat with weekend plans"
        case secondMemeID: "A dog waiting for lunch"
        default: "A rabbit checking the time"
        }
        let status = owner == draftID ? "draft" : "queued"
        return """
        {"id":"\(id)","source":"upload","status":"approved","description":"\(title)","template":null,
        "postId":\(owner.map { "\"\($0)\"" } ?? "null"),"postStatus":\(owner == nil ? "null" : "\"\(status)\""),
        "renditionsReady":true,"thumbUrl":"/api/memes/\(id)/media/thumb"}
        """
    }

    static func post(
        _ id: String = draftID, status: PostStatus = .draft, caption: String = "Weekend plans",
        date: String = "2030-03-10T07:00:00.123Z", scheduledAt: String? = nil, detail: Bool = true
    ) -> String {
        let meme = meme(id == draftID ? memeID : secondMemeID, owner: id)
        let dateField = scheduledAt.map { "\"\($0)\"" } ?? "null"
        let fields = detail ? """
        ,"items":[{"position":0,"altText":"An animal meme","meme":\(meme)}],
        "renderedCaption":"\(caption) · #weekend","captionWarnings":["Unknown creator"]
        """ : ""
        return """
        {"id":"\(id)","status":"\(status.rawValue)","caption":"\(caption)","itemCount":1,"queuePosition":1,
        "updatedAt":"\(date)","scheduledAt":\(dateField),"thumbUrl":null\(fields)}
        """
    }

    static func reply(
        _ request: URLRequest, _ json: String = "", status: Int = 200,
        headers: [String: String] = ["Content-Type": "application/json"]
    ) -> (Data, HTTPURLResponse) {
        (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }

    actor PreviewTransport: HTTPTransport {
        private let slices: [any FixtureRoutes]
        init(slices: [any FixtureRoutes] = Fixture.sliceRoutes()) { self.slices = slices }

        private var posts: [[String: Any]] = [
            object(Data(post().utf8)),
            object(Data(post(queuedID, status: .queued, caption: "Lunch break").utf8))
        ]
        private var order = [queuedID]

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            for slice in slices {
                if let reply = try await slice.respond(to: request) { return reply }
            }
            let url = request.url!
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let method = request.httpMethod ?? "GET"
            let fields = request.httpBody.map(Self.object) ?? [:]
            switch url.path {
            case "/api/posts" where method == "POST":
                let id = UUID().uuidString
                let ids = fields["memeIds"] as? [String] ?? []
                var draft = Self.object(Data(post(id, caption: "New caption").utf8))
                replaceImages(in: &draft, ids: ids, alt: [])
                posts.insert(draft, at: 0)
                return try json(draft, request: request, status: 201)
            case "/api/posts":
                let status = query.first { $0.name == "status" }?.value
                let matching = posts.filter { ($0["status"] as? String) == status }
                let unscheduled = order.compactMap { id in matching.first { ($0["id"] as? String) == id } }
                let remaining = matching.filter { !order.contains($0["id"] as? String ?? "") }
                return try json(["items": unscheduled + remaining, "nextCursor": NSNull()], request: request)
            case "/api/posts/reorder":
                order = fields["ids"] as? [String] ?? []
                return reply(request, status: 204)
            case let path where path.hasPrefix("/api/posts/"):
                let id = url.lastPathComponent
                guard let index = posts.firstIndex(where: { ($0["id"] as? String) == id }) else {
                    return reply(request, "{\"error\":\"not_found\",\"message\":\"Post missing from fixture\"}", status: 404)
                }
                if method == "PATCH" {
                    var updated = posts[index]
                    for field in ["caption", "scheduledAt", "status"] {
                        if let value = fields[field] { updated[field] = value }
                    }
                    if let ids = fields["memeIds"] as? [String] {
                        replaceImages(in: &updated, ids: ids, alt: fields["altTexts"] as? [Any] ?? [])
                    }
                    updated["renderedCaption"] = "\(updated["caption"] as? String ?? "") · #weekend"
                    updated["updatedAt"] = ISO8601DateFormatter().string(from: .now)
                    if updated["status"] as? String == "queued" && updated["scheduledAt"] is NSNull {
                        if !order.contains(id) { order.append(id) }
                    } else {
                        order.removeAll { $0 == id }
                    }
                    posts[index] = updated
                }
                return try json(posts[index], request: request)
            case "/api/memes":
                let search = query.first { $0.name == "q" }?.value
                let rows = [memeID, secondMemeID, thirdMemeID].map { id in
                    let owner = posts.first { post in
                        guard post["status"] as? String != "cancelled" else { return false }
                        let items = post["items"] as? [[String: Any]] ?? []
                        return items.contains { ($0["meme"] as? [String: Any])?["id"] as? String == id }
                    }
                    var row = Self.object(Data(meme(id).utf8))
                    row["postId"] = owner?["id"] ?? NSNull()
                    row["postStatus"] = owner?["status"] ?? NSNull()
                    return row
                }.filter { row in
                    guard let search else { return true }
                    return (row["description"] as? String)?.localizedCaseInsensitiveContains(search) == true
                }
                return try json(["items": rows, "nextCursor": NSNull()], request: request)
            case "/api/schedule/preview":
                let at = ISO8601DateFormatter().string(from: .now.addingTimeInterval(86400))
                let assigned: Any = order.first.map { $0 as Any } ?? NSNull()
                return try json([["at": at, "postId": assigned]], request: request)
            case let path where path.hasSuffix("/media/thumb"):
                return reply(request, status: 302, headers: ["Location": "https://storage.example.invalid/thumb",
                                                           "Cache-Control": "private, max-age=300"])
            case "/thumb":
                return (png, reply(request, headers: ["Content-Type": "image/png"]).1)
            default:
                return reply(request, "{\"error\":\"not_found\",\"message\":\"Fixture not found\"}", status: 404)
            }
        }

        private func replaceImages(in post: inout [String: Any], ids: [String], alt: [Any]) {
            let owner = post["id"] as? String
            post["items"] = ids.enumerated().map { position, id in
                ["position": position,
                 "altText": alt.indices.contains(position) ? alt[position] : NSNull(),
                 "meme": Self.object(Data(meme(id, owner: owner).utf8))]
            }
            post["itemCount"] = ids.count
        }

        private static func object(_ data: Data) -> [String: Any] {
            (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        }

        private func json(_ payload: Any, request: URLRequest, status: Int = 200) throws -> (Data, HTTPURLResponse) {
            (try JSONSerialization.data(withJSONObject: payload), reply(request, status: status).1)
        }
    }

    @MainActor
    static func workspace() -> Workspace {
        Workspace(api: JesterAPI(
            session: JesterSession(origin: origin, mediaHost: "storage.example.invalid", tokens: Tokens(), schedulingTimeZone: TimeZone(identifier: "Asia/Kolkata")),
            transport: PreviewTransport()
        ), viewer: viewer)
    }
}

/// In-memory routes for one slice's endpoints. Return nil for requests the
/// slice does not handle. Use an actor when the routes keep state.
protocol FixtureRoutes: Sendable {
    func respond(to request: URLRequest) async throws -> (Data, HTTPURLResponse)?
}

extension FixtureRoutes {
    /// Encodes a JSON object/array from `JSONSerialization` types.
    func json(_ payload: Any, _ request: URLRequest, status: Int = 200) throws -> (Data, HTTPURLResponse) {
        (try JSONSerialization.data(withJSONObject: payload), Fixture.reply(request, status: status).1)
    }
}

#Preview("iPhone workspace") {
    WorkspaceView(workspace: Fixture.workspace())
        .environment(\.horizontalSizeClass, .compact)
}

#Preview("iPad workspace") {
    WorkspaceView(workspace: Fixture.workspace())
        .environment(\.horizontalSizeClass, .regular)
}

#Preview("Draft editor") {
    let workspace = Fixture.workspace()
    NavigationStack { PostEditor(workspace: workspace, id: Fixture.draftID) }
}
#endif
