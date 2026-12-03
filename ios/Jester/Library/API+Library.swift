import Foundation

extension JesterAPI {
    /// One page of `GET /api/memes` for the library filters. The cursor is opaque.
    func memes(filter: LibraryFilter, cursor: String? = nil, limit: Int = LibraryFilter.pageSize) async throws -> Page<Meme> {
        try await get("/api/memes", query: filter.queryItems(cursor: cursor, limit: limit))
    }

    /// `GET /api/tags`: every tag with its meme count.
    func tagCounts() async throws -> [TagCount] {
        try await get("/api/tags")
    }

    /// `POST /api/memes/bulk`. `tag` is required for tag and untag and ignored otherwise.
    func bulkMemes(ids: [String], action: BulkAction, tag: String? = nil) async throws -> BulkResult {
        struct Body: Encodable {
            let ids: [String]
            let action: String
            let tag: String?
        }
        guard !ids.isEmpty, ids.count <= 500, ids.allSatisfy({ UUID(uuidString: $0) != nil }) else {
            throw JesterError.invalidResponse
        }
        let name = tag?.trimmingCharacters(in: .whitespacesAndNewlines)
        if action.needsTag, name?.isEmpty ?? true {
            throw JesterError.rejected(status: 400, code: "bad_request", message: "Enter a tag name.")
        }
        return try await write("/api/memes/bulk", method: "POST",
                               body: Body(ids: ids, action: action.rawValue, tag: action.needsTag ? name : nil))
    }
}
