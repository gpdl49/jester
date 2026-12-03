import Foundation

extension JesterAPI {
    /// `GET /api/audit`: newest first. `action` matches as a prefix
    /// (`"meme."`, `"immich.delete"`). The cursor is the opaque `nextCursor`
    /// of the previous page (an event ID).
    func auditEvents(cursor: String? = nil, action: String? = nil, limit: Int = 50) async throws -> Page<AuditEvent> {
        var query = [URLQueryItem(name: "limit", value: String(min(max(limit, 1), 100)))]
        if let cursor {
            guard UUID(uuidString: cursor) != nil else { throw JesterError.invalidResponse }
            query.append(URLQueryItem(name: "cursor", value: cursor))
        }
        if let action, !action.isEmpty { query.append(URLQueryItem(name: "action", value: action)) }
        return try await get("/api/audit", query: query)
    }
}
