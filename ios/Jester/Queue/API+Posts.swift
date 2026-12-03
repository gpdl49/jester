import Foundation

/// Posts, Instagram accounts and slideshow endpoints. Every write first
/// compares the latest post with the version the user saw (the API has no
/// revision precondition) and is never retried automatically.
extension JesterAPI {
    // MARK: Lists

    /// The first page of a status, newest first. History lists use this
    /// instead of `posts(status:)`, which loads every page.
    func recentPosts(status: PostStatus, limit: Int = 20) async throws -> [Post] {
        let query = [URLQueryItem(name: "status", value: status.rawValue),
                     URLQueryItem(name: "limit", value: String(min(max(limit, 1), 100)))]
        let page: Page<Post> = try await get("/api/posts", query: query)
        return page.items
    }

    // MARK: Writes

    /// `POST /api/posts` with an optional account and slideshow settings.
    func createDraft(memeIDs: [String], accountID: String?, slideshow: SlideshowOptions?) async throws -> Post {
        struct Body: Encodable {
            let status = PostStatus.draft
            let memeIds: [String]
            let accountId: String?
            let slideshow: SlideshowOptions?

            func encode(to encoder: Encoder) throws {
                var values = encoder.container(keyedBy: CodingKeys.self)
                try values.encode(status, forKey: .status)
                try values.encode(memeIds, forKey: .memeIds)
                try values.encodeIfPresent(accountId, forKey: .accountId)
                try values.encodeIfPresent(slideshow, forKey: .slideshow)
            }

            enum CodingKeys: String, CodingKey { case status, memeIds, accountId, slideshow }
        }
        if let accountID, UUID(uuidString: accountID) == nil { throw JesterError.invalidResponse }
        if let slideshow, !SlideshowOptions.seconds.contains(slideshow.secondsPerPanel) { throw JesterError.invalidResponse }
        let post: Post = try await write("/api/posts", method: "POST",
                                         body: Body(memeIds: memeIDs, accountId: accountID, slideshow: slideshow))
        return try detail(post)
    }

    /// `POST /api/posts/{id}/publish-now` → 202. Not allowed for Reels
    /// finished in Instagram.
    func publishNow(_ original: Post) async throws -> Post {
        guard original.canPublishNow else { throw JesterError.postChanged }
        let current = try await unchanged(original)
        guard current.canPublishNow else { throw JesterError.postChanged }
        let post: Post = try decode(await request(try postPath(original.id) + "/publish-now", method: "POST"))
        return try detail(post)
    }

    /// Returns a failed post to the queue with a fresh attempt budget. The
    /// server keeps a future schedule or assigns the next free slot.
    func returnToQueue(_ original: Post) async throws -> Post {
        struct Body: Encodable { let status = PostStatus.queued }
        guard original.status == .failed else { throw JesterError.postChanged }
        let current = try await unchanged(original)
        guard current.status == .failed else { throw JesterError.postChanged }
        let post: Post = try await write(postPath(original.id), method: "PATCH", body: Body())
        return try detail(post)
    }

    /// Cancels a draft, queued or failed post. Its memes become available again.
    func cancel(_ original: Post) async throws -> Post {
        guard original.canCancel else { throw JesterError.postChanged }
        let current = try await unchanged(original)
        guard current.canCancel else { throw JesterError.postChanged }
        let post: Post = try await write(postPath(original.id), method: "PATCH", body: PostPatch(cancel: true))
        return try detail(post)
    }

    /// The latest version, or `.postChanged` when it differs from `original`.
    private func unchanged(_ original: Post) async throws -> Post {
        let current = try await post(original.id)
        guard current.updatedAt == original.updatedAt, current.status == original.status,
              current.scheduledAt == original.scheduledAt, current.caption == original.caption,
              current.orderedItems == original.orderedItems
        else { throw JesterError.postChanged }
        return current
    }

    // MARK: Slideshow

    /// `POST /api/posts/{id}/slideshow` → 202 `{accepted}`: queues a render.
    func requestSlideshow(_ id: String) async throws {
        struct Accepted: Decodable { let accepted: Bool }
        let reply: Accepted = try decode(await request(try postPath(id) + "/slideshow", method: "POST"))
        guard reply.accepted else { throw JesterError.invalidResponse }
    }

    /// `GET /api/posts/{id}/slideshow?status=1` → `{ready}`.
    func slideshowReady(_ id: String) async throws -> Bool {
        struct Status: Decodable { let ready: Bool }
        let status: Status = try await get(try postPath(id) + "/slideshow",
                                           query: [URLQueryItem(name: "status", value: "1")])
        return status.ready
    }

    /// The rendered MP4. `GET …/slideshow?download=1` answers 302 with a
    /// short-lived signed URL; only the configured HTTPS media host is
    /// followed, without the bearer token or cookies. `storage` fetches the
    /// signed URL (a transport with a longer timeout for large videos).
    func slideshowVideo(_ id: String, storage: (any HTTPTransport)? = nil) async throws -> Data {
        let path = try postPath(id) + "/slideshow"
        let storage = storage ?? transport
        for attempt in 0...1 {
            let (body, response) = try await authorized(path, query: [URLQueryItem(name: "download", value: "1")])
            guard response.statusCode == 302 else {
                try await check(body, response)
                throw JesterError.invalidResponse
            }
            guard let destination = response.value(forHTTPHeaderField: "Location").flatMap(URL.init(string:)),
                  isMediaURL(destination)
            else { throw JesterError.mediaUnavailable }
            var request = URLRequest(url: destination, cachePolicy: .reloadIgnoringLocalCacheData)
            request.httpShouldHandleCookies = false
            let (video, reply) = try await storage.send(request)
            if (200..<300).contains(reply.statusCode), !video.isEmpty,
               reply.mimeType?.hasPrefix("video/") == true || reply.mimeType == "application/octet-stream" {
                return video
            }
            // Refresh the signed URL once on denial or expiration.
            if attempt == 0, [401, 403, 410].contains(reply.statusCode) { continue }
            throw JesterError.mediaUnavailable
        }
        throw JesterError.mediaUnavailable
    }

    /// The same rules as `media`: HTTPS, the exact media host, default port,
    /// no credentials or fragment.
    func isMediaURL(_ url: URL) -> Bool {
        Self.isSecure(url) && url.host == session.mediaHost && url.fragment == nil
            && (url.port == nil || url.port == 443)
    }

    // MARK: Instagram

    /// `GET /api/instagram/accounts`: default account first.
    func instagramAccounts() async throws -> [InstagramAccount] {
        try await get("/api/instagram/accounts")
    }

    /// `GET /api/instagram/accounts/{id}/limit`.
    func publishingLimit(accountID: String) async throws -> PublishingLimit {
        guard UUID(uuidString: accountID) != nil else { throw JesterError.invalidResponse }
        return try await get("/api/instagram/accounts/\(accountID)/limit")
    }
}
