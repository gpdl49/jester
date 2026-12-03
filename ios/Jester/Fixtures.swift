#if DEBUG
import SwiftUI

enum Fixture {
    static let origin = URL(string: "https://jester.example.invalid")!
    static let memeID = "00000000-0000-4000-8000-000000000001"
    static let secondMemeID = "00000000-0000-4000-8000-000000000002"
    static let thirdMemeID = "00000000-0000-4000-8000-000000000003"
    static let draftID = "00000000-0000-4000-8000-000000000011"
    static let queuedID = "00000000-0000-4000-8000-000000000012"
    static let failedID = "00000000-0000-4000-8000-000000000013"
    static let publishedID = "00000000-0000-4000-8000-000000000014"
    static let cancelledID = "00000000-0000-4000-8000-000000000015"
    static let slideshowID = "00000000-0000-4000-8000-000000000016"
    static let accountID = "00000000-0000-4000-8000-000000000021"
    static let secondAccountID = "00000000-0000-4000-8000-000000000022"
    static let accounts = [InstagramAccount(id: accountID, username: "jester.memes", isDefault: true),
                           InstagramAccount(id: secondAccountID, username: "jester.backup", needsReconnect: true)]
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
        date: String = "2030-03-10T07:00:00.123Z", scheduledAt: String? = nil, detail: Bool = true,
        extra: String = ""
    ) -> String {
        let meme = meme(id == draftID ? memeID : secondMemeID, owner: id)
        let dateField = scheduledAt.map { "\"\($0)\"" } ?? "null"
        let fields = detail ? """
        ,"items":[{"position":0,"altText":"An animal meme","meme":\(meme)}],
        "renderedCaption":"\(caption) · #weekend","captionWarnings":["Unknown creator"]
        """ : ""
        return """
        {"id":"\(id)","status":"\(status.rawValue)","caption":"\(caption)","itemCount":1,"queuePosition":1,
        "updatedAt":"\(date)","scheduledAt":\(dateField),"thumbUrl":null\(fields)\(extra)}
        """
    }

    static func reply(
        _ request: URLRequest, _ json: String = "", status: Int = 200,
        headers: [String: String] = ["Content-Type": "application/json"]
    ) -> (Data, HTTPURLResponse) {
        (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }

    /// Posts outside the queue: a failed, a published and a cancelled post.
    static let historyPosts = [
        post(failedID, status: .failed, caption: "Monday mood",
             extra: #","kind":"image","error":"Instagram rejected the image: aspect ratio not supported","attempts":3"#),
        post(publishedID, status: .published, caption: "Friday feeling", scheduledAt: "2030-03-08T07:00:00Z",
             extra: #","kind":"image","publishedAt":"2030-03-08T07:00:04Z","permalink":"https://www.instagram.com/p/fixture/","attempts":1,"accountId":"\#(accountID)""#),
        post(cancelledID, status: .cancelled, caption: "Old joke", extra: #","kind":"image""#)
    ]

    /// A hard-set Reel draft finished in Instagram.
    static let slideshowPost = post(slideshowID, caption: "A long comic", extra: """
    ,"kind":"reel","hardSet":true,"slideshow":{"secondsPerPanel":4,"finishInInstagram":true}
    """)

    actor PreviewTransport: HTTPTransport {
        private let slices: [any FixtureRoutes]
        init(slices: [any FixtureRoutes] = Fixture.sliceRoutes(), showcase: Bool = false) {
            self.slices = slices
            if showcase { posts.append(Self.object(Data(slideshowPost.utf8))) }
        }

        private var posts: [[String: Any]] = [
            object(Data(post().utf8)),
            object(Data(post(queuedID, status: .queued, caption: "Lunch break").utf8))
        ] + historyPosts.map { object(Data($0.utf8)) }
        private var order = [queuedID]
        /// Slideshow renders requested in this session.
        private var renders: [String: Int] = [:]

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
            case "/api/instagram/accounts":
                return try json([
                    ["id": accountID, "igUserId": "17841400000000001", "username": "jester.memes", "tokenExpiresAt": NSNull(),
                     "needsReconnect": false, "isDefault": true, "createdAt": "2030-01-01T00:00:00.000Z"],
                    ["id": secondAccountID, "igUserId": "17841400000000002", "username": "jester.backup",
                     "tokenExpiresAt": "2030-06-01T00:00:00.000Z", "needsReconnect": true, "isDefault": false,
                     "createdAt": "2030-02-01T00:00:00.000Z"]
                ], request: request)
            case let path where path.hasPrefix("/api/instagram/accounts/") && path.hasSuffix("/limit"):
                return try json(["used": 12, "total": 100], request: request)
            case let path where path.hasPrefix("/api/posts/") && path.hasSuffix("/publish-now"):
                let id = url.deletingLastPathComponent().lastPathComponent
                guard let index = posts.firstIndex(where: { ($0["id"] as? String) == id }),
                      ["draft", "queued"].contains(posts[index]["status"] as? String ?? "") else {
                    return reply(request, "{\"error\":\"conflict\",\"message\":\"Cannot publish-now this post\"}", status: 409)
                }
                let now = ISO8601DateFormatter().string(from: .now)
                posts[index]["status"] = "queued"
                posts[index]["scheduledAt"] = now
                posts[index]["queuePosition"] = NSNull()
                posts[index]["updatedAt"] = now
                order.removeAll { $0 == id }
                return try json(posts[index], request: request, status: 202)
            case let path where path.hasPrefix("/api/posts/") && path.hasSuffix("/slideshow"):
                let id = url.deletingLastPathComponent().lastPathComponent
                guard posts.contains(where: { ($0["id"] as? String) == id && $0["slideshow"] != nil }) else {
                    return reply(request, "{\"error\":\"not_found\",\"message\":\"Slideshow not found\"}", status: 404)
                }
                if method == "POST" {
                    renders[id] = 0
                    return try json(["accepted": true], request: request, status: 202)
                }
                // Ready from the second status check after a render request.
                let polls = renders[id]
                if let polls { renders[id] = polls + 1 }
                let ready = (polls ?? 0) >= 1
                if query.contains(where: { $0.name == "status" }) {
                    return try json(["ready": ready], request: request)
                }
                guard ready else {
                    return reply(request, "{\"error\":\"not_ready\",\"message\":\"Render the slideshow first\"}", status: 409)
                }
                return reply(request, status: 302, headers: ["Location": "https://storage.example.invalid/slideshow.mp4",
                                                           "Cache-Control": "private, no-store"])
            case let path where path.hasPrefix("/api/posts/"):
                let id = url.lastPathComponent
                guard let index = posts.firstIndex(where: { ($0["id"] as? String) == id }) else {
                    return reply(request, "{\"error\":\"not_found\",\"message\":\"Post missing from fixture\"}", status: 404)
                }
                if method == "GET" { publishIfDue(index) }
                if method == "PATCH" {
                    if fields["status"] as? String == "queued" && posts[index]["status"] as? String == "failed" {
                        posts[index]["error"] = NSNull()
                        posts[index]["attempts"] = 0
                    }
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
            case let path where path.hasSuffix("/media/thumb") || path.hasSuffix("/media/display") || path.hasSuffix("/media/original"):
                return reply(request, status: 302, headers: ["Location": "https://storage.example.invalid/thumb",
                                                           "Cache-Control": "private, max-age=300"])
            case "/thumb":
                return (png, reply(request, headers: ["Content-Type": "image/png"]).1)
            case "/slideshow.mp4":
                return (Data("fixture video".utf8), reply(request, headers: ["Content-Type": "video/mp4"]).1)
            default:
                return reply(request, "{\"error\":\"not_found\",\"message\":\"Fixture not found\"}", status: 404)
            }
        }

        /// Publish Now leaves a post queued for the current time; the fixture
        /// publisher finishes it on the next read.
        private func publishIfDue(_ index: Int) {
            guard posts[index]["status"] as? String == "queued",
                  let value = posts[index]["scheduledAt"] as? String,
                  let date = ISO8601DateFormatter().date(from: value), date <= .now else { return }
            let now = ISO8601DateFormatter().string(from: .now)
            posts[index]["status"] = "published"
            posts[index]["publishedAt"] = now
            posts[index]["updatedAt"] = now
            posts[index]["permalink"] = "https://www.instagram.com/p/fixture/"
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

    /// `showcase` adds a slideshow Reel draft for previews.
    @MainActor
    static func workspace(showcase: Bool = false) -> Workspace {
        Workspace(api: JesterAPI(
            session: JesterSession(origin: origin, mediaHost: "storage.example.invalid", tokens: Tokens(), schedulingTimeZone: TimeZone(identifier: "Asia/Kolkata")),
            transport: PreviewTransport(showcase: showcase)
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
