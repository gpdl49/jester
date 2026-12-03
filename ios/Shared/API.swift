import Foundation

enum JesterError: LocalizedError, Equatable {
    case signedOut
    case rejected(status: Int, code: String?, message: String)
    case invalidResponse
    case mediaUnavailable
    case uploadFailed
    case postChanged
    case queueChanged
    case pastSchedule

    var errorDescription: String? {
        switch self {
        case .signedOut: "Your Jester session ended. Sign in again."
        case .rejected(_, _, let message): message
        case .invalidResponse: "Jester returned an unexpected response."
        case .mediaUnavailable: "This image is unavailable. Try loading it again."
        case .uploadFailed: "The image could not be uploaded. Try again."
        case .postChanged: "This post changed on the server. Review the latest version before saving."
        case .queueChanged: "The queue changed on the server. Review the refreshed order and try again."
        case .pastSchedule: "Choose a date and time in the future."
        }
    }

    var requiresRefresh: Bool {
        switch self {
        case .postChanged, .queueChanged, .rejected(404, _, _),
             .rejected(409, _, _), .rejected(422, _, _): true
        default: false
        }
    }
}

protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

final class RedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

final class URLSessionTransport: HTTPTransport {
    private let session: URLSession

    /// Uploads need a longer resource timeout than API calls.
    init(resourceTimeout: TimeInterval = 30) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = resourceTimeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: RedirectBlocker(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw JesterError.invalidResponse }
        return (data, response)
    }
}

struct JesterAPI: Sendable {
    let session: JesterSession
    let transport: any HTTPTransport
    var onExpiration: @Sendable () async -> Void = {}

    func me() async throws -> Viewer {
        let viewer: Viewer = try await get("/api/me")
        guard let subject = session.subject else { return viewer }
        guard viewer.sub == subject, !viewer.id.isEmpty else { throw JesterError.invalidResponse }
        guard viewer.groups.contains("jester") else {
            throw JesterError.rejected(status: 403, code: "forbidden", message: "Your account does not have access to Jester.")
        }
        return viewer
    }

    func approvedMemes(cursor: String? = nil, search: String = "") async throws -> Page<Meme> {
        var query = [URLQueryItem(name: "status", value: "approved"), URLQueryItem(name: "limit", value: "30")]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { query.append(URLQueryItem(name: "q", value: trimmed)) }
        return try await get("/api/memes", query: query)
    }

    func posts(status: PostStatus) async throws -> [Post] {
        var cursor: String?
        var seen = Set<String>()
        var posts: [Post] = []
        repeat {
            var query = [URLQueryItem(name: "status", value: status.rawValue), URLQueryItem(name: "limit", value: "100")]
            if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
            let page: Page<Post> = try await get("/api/posts", query: query)
            posts += page.items.filter { seen.insert($0.id).inserted }
            // The current API returns the first omitted ID and skips the
            // request cursor. Resume after the last visible ID to include it.
            let next = page.nextCursor == nil ? nil : page.items.last?.id
            guard next == nil || next != cursor else { throw JesterError.invalidResponse }
            cursor = next
        } while cursor != nil
        return posts
    }

    func post(_ id: String) async throws -> Post {
        let post: Post = try await get(postPath(id))
        return try detail(post)
    }

    func preview() async throws -> [Slot] {
        try await get("/api/schedule/preview", query: [URLQueryItem(name: "days", value: "14")])
    }

    func createDraft(memeIDs: [String]) async throws -> Post {
        struct Body: Encodable {
            let status = PostStatus.draft
            let memeIds: [String]
        }
        let post: Post = try await write("/api/posts", method: "POST", body: Body(memeIds: memeIDs))
        return try detail(post)
    }

    func update(_ original: Post, patch: PostPatch, now: Date = .now) async throws -> Post {
        if case .explicit(let instant) = patch.schedule, instant <= now { throw JesterError.pastSchedule }
        let current = try await post(original.id)
        guard current.canEdit, current.updatedAt == original.updatedAt,
              current.status == original.status, current.scheduledAt == original.scheduledAt,
              current.caption == original.caption, current.orderedItems == original.orderedItems
        else { throw JesterError.postChanged }
        let updated: Post = try await write(postPath(original.id), method: "PATCH", body: patch)
        return try detail(updated)
    }

    func reorder(from original: [String], to proposed: [String]) async throws {
        struct Body: Encodable { let ids: [String] }
        let current = try await posts(status: .queued).filter(\.isUnscheduled).map(\.id)
        guard current == original,
              Set(proposed) == Set(current), proposed.count == current.count else { throw JesterError.queueChanged }
        let data = try await request("/api/posts/reorder", method: "POST", body: encode(Body(ids: proposed)))
        guard data.isEmpty else { throw JesterError.invalidResponse }
    }

    /// Image bytes for a media path: `/api/memes/{id}/media/{thumb|display|original}`
    /// (302 to the configured HTTPS media host) or `/api/triage/{id}/preview`
    /// (bytes proxied by Jester).
    func media(_ path: String) async throws -> Data {
        guard let kind = Self.mediaKind(path) else { throw JesterError.invalidResponse }
        // Refresh the signed URL once on object-store denial/expiration.
        for attempt in 0...1 {
            let (body, response) = try await authorized(path)
            if kind == .proxied, (200..<300).contains(response.statusCode) {
                guard response.mimeType?.hasPrefix("image/") == true, !body.isEmpty else { throw JesterError.mediaUnavailable }
                return body
            }
            if kind == .redirect, response.statusCode == 302 {
                guard let location = response.value(forHTTPHeaderField: "Location"),
                      let destination = URL(string: location), Self.isSecure(destination),
                      destination.host == session.mediaHost, destination.fragment == nil,
                      destination.port == nil || destination.port == 443
                else { throw JesterError.mediaUnavailable }
                // A fresh request carries the signed URL only. Cookie storage,
                // credential storage and implicit redirect following are disabled.
                var request = URLRequest(url: destination, cachePolicy: .reloadIgnoringLocalCacheData)
                request.httpShouldHandleCookies = false
                let (image, storage) = try await transport.send(request)
                if (200..<300).contains(storage.statusCode),
                   storage.mimeType?.hasPrefix("image/") == true, !image.isEmpty { return image }
                if attempt == 0, [401, 403, 410].contains(storage.statusCode) { continue }
                throw JesterError.mediaUnavailable
            }
            try await check(body, response)
            throw JesterError.mediaUnavailable
        }
        throw JesterError.mediaUnavailable
    }

    enum MediaKind { case redirect, proxied }

    static func mediaKind(_ path: String) -> MediaKind? {
        let match = path.split(separator: "/", omittingEmptySubsequences: false)
        guard match.count >= 5, match[0].isEmpty, match[1] == "api", UUID(uuidString: String(match[3])) != nil
        else { return nil }
        if match.count == 6, match[2] == "memes", match[4] == "media",
           ["thumb", "display", "original"].contains(match[5]) { return .redirect }
        if match.count == 5, match[2] == "triage", match[4] == "preview" { return .proxied }
        return nil
    }

    /// Direct upload: create a staging upload, PUT the bytes to the presigned
    /// storage URL, then ask Jester to import it.
    func upload(data: Data, contentType: String, hardSet: HardSetSlot? = nil) async throws -> Upload {
        struct Body: Encodable {
            let contentType: String
            let size: Int
            let hardSet: HardSetSlot?
        }
        let created: UploadCreated = try await write("/api/uploads", method: "POST",
                                                     body: Body(contentType: contentType, size: data.count, hardSet: hardSet))
        guard UUID(uuidString: created.upload.id) != nil else { throw JesterError.invalidResponse }
        if let hardSet {
            guard created.hardSet == hardSet else {
                throw JesterError.rejected(status: 409, code: nil, message: "This Jester server does not support grouped uploads yet.")
            }
            if created.upload.status == "imported" { return created.upload }
            if created.upload.status == "complete" { return try await completePanel(created.upload.id, waitForImport: true) }
        }
        guard let destination = URL(string: created.uploadUrl),
              Self.isSecure(destination), destination.host == session.mediaHost, destination.fragment == nil,
              destination.port == nil || destination.port == 443,
              created.uploadHeaders.keys.allSatisfy({ !["authorization", "cookie", "host"].contains($0.lowercased()) })
        else { throw JesterError.invalidResponse }

        // The storage request carries the signed URL and signed headers only:
        // no bearer token and no cookies. Content-Type is part of the signature.
        var put = URLRequest(url: destination, cachePolicy: .reloadIgnoringLocalCacheData)
        put.httpMethod = "PUT"
        put.httpShouldHandleCookies = false
        for (name, value) in created.uploadHeaders { put.setValue(value, forHTTPHeaderField: name) }
        put.httpBody = data
        try Task.checkCancellation()
        let (_, storage) = try await transport.send(put)
        guard (200..<300).contains(storage.statusCode) else { throw JesterError.uploadFailed }

        try Task.checkCancellation()
        return try await completePanel(created.upload.id, waitForImport: hardSet != nil)
    }

    private func completePanel(_ id: String, waitForImport: Bool) async throws -> Upload {
        for attempt in 0...10 {
            let completed: Upload = try decode(await request("/api/uploads/\(id)/complete", method: "POST"))
            guard completed.id == id else { throw JesterError.invalidResponse }
            if waitForImport, completed.status == "failed" {
                throw JesterError.rejected(status: 422, code: nil, message: completed.error ?? "Panel import failed.")
            }
            if !waitForImport || completed.status != "complete" || attempt == 10 { return completed }
            try await Task.sleep(for: .seconds(1))
        }
        throw JesterError.invalidResponse
    }

    static func isSecure(_ url: URL) -> Bool {
        url.scheme == "https" && url.host != nil && url.user == nil && url.password == nil
    }

    func postPath(_ id: String) throws -> String {
        guard UUID(uuidString: id) != nil else { throw JesterError.invalidResponse }
        return "/api/posts/\(id)"
    }

    func detail(_ post: Post) throws -> Post {
        guard post.items != nil, post.renderedCaption != nil, post.captionWarnings != nil else {
            throw JesterError.invalidResponse
        }
        return post
    }

    func get<Value: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> Value {
        try decode(await request(path, query: query))
    }

    func write<Value: Decodable>(_ path: String, method: String, body: some Encodable) async throws -> Value {
        try decode(await request(path, method: method, body: encode(body)))
    }

    func request(
        _ path: String, query: [URLQueryItem] = [], method: String = "GET", body: Data? = nil
    ) async throws -> Data {
        let (data, response) = try await authorized(path, query: query, method: method, body: body)
        try await check(data, response)
        guard response.statusCode == 204 || response.mimeType == "application/json" else {
            throw JesterError.invalidResponse
        }
        return data
    }

    func authorized(
        _ path: String, query: [URLQueryItem] = [], method: String = "GET", body: Data? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        guard Self.isSecure(session.origin), var url = URLComponents(url: session.origin, resolvingAgainstBaseURL: false)
        else { throw JesterError.invalidResponse }
        url.path = path
        url.queryItems = query.isEmpty ? nil : query
        // WHATWG URLSearchParams interprets a literal plus as a space.
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        url.fragment = nil
        guard let target = url.url else { throw JesterError.invalidResponse }
        var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        do {
            let token = try await session.tokens.accessToken(replacing: nil)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            try Task.checkCancellation()
            let response = try await transport.send(request)
            guard response.1.statusCode == 401 else { return response }

            // The native gateway rejects unauthorized requests before forwarding
            // them to Jester. The in-memory request body can be replayed once.
            let refreshed = try await session.tokens.accessToken(replacing: token)
            request.setValue("Bearer \(refreshed)", forHTTPHeaderField: "Authorization")
            try Task.checkCancellation()
            return try await transport.send(request)
        } catch JesterError.signedOut {
            await onExpiration()
            throw JesterError.signedOut
        }
    }

    func check(_ data: Data, _ response: HTTPURLResponse) async throws {
        let status = response.statusCode
        if status == 401 {
            await onExpiration()
            throw JesterError.signedOut
        }
        guard !(300..<400).contains(status) else { throw JesterError.invalidResponse }
        guard (200..<300).contains(status) else {
            struct ErrorBody: Decodable { let error: String; let message: String }
            let error = try? JSONDecoder().decode(ErrorBody.self, from: data)
            let fallback = status == 403 ? "Your account does not have access to Jester." : "Jester rejected the request (HTTP \(status))."
            throw JesterError.rejected(status: status, code: error?.error, message: error?.message ?? fallback)
        }
    }

    func encode(_ body: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(body)
    }

    func decode<Value: Decodable>(_ data: Data) throws -> Value {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let instant = iso.date(from: value) { return instant }
            iso.formatOptions = [.withInternetDateTime]
            guard let instant = iso.date(from: value) else { throw JesterError.invalidResponse }
            return instant
        }
        do { return try decoder.decode(Value.self, from: data) }
        catch { throw JesterError.invalidResponse }
    }
}
