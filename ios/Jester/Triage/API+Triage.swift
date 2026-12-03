import Foundation

extension JesterAPI {
    /// The server accepts at most this many decisions per request.
    static let triageDecisionLimit = 200

    /// `GET /api/triage`, sorted by meme probability (highest first).
    func triage(
        status: TriageStatus = .scored, minProbability: Double? = nil, cursor: String? = nil, limit: Int = 50
    ) async throws -> Page<TriageCandidate> {
        var query = [URLQueryItem(name: "status", value: status.rawValue),
                     URLQueryItem(name: "limit", value: String(min(max(limit, 1), 200)))]
        if let minProbability {
            guard (0...1).contains(minProbability) else { throw JesterError.invalidResponse }
            query.append(URLQueryItem(name: "minProbability", value: Self.probabilityValue(minProbability)))
        }
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await get("/api/triage", query: query)
    }

    /// `POST /api/triage/decisions` in chunks of 200. Each chunk is applied on
    /// the server before the next is sent; a failure stops the remaining chunks.
    func decideTriage(_ decisions: [TriageDecisionItem]) async throws -> TriageDecisionsResult {
        struct Body: Encodable { let decisions: [TriageDecisionItem] }
        guard decisions.allSatisfy({ UUID(uuidString: $0.immichAssetId) != nil }) else { throw JesterError.invalidResponse }
        var total = TriageDecisionsResult(accepted: 0, rejected: 0)
        for start in stride(from: 0, to: decisions.count, by: Self.triageDecisionLimit) {
            let chunk = Array(decisions[start..<min(start + Self.triageDecisionLimit, decisions.count)])
            try Task.checkCancellation()
            let result: TriageDecisionsResult = try await write("/api/triage/decisions", method: "POST", body: Body(decisions: chunk))
            total.accepted += result.accepted
            total.rejected += result.rejected
        }
        return total
    }

    /// Admin: `POST /api/triage/accept-above`.
    func acceptTriage(above minProbability: Double) async throws -> TriageAcceptAboveResult {
        struct Body: Encodable { let minProbability: Double }
        guard (0...1).contains(minProbability) else { throw JesterError.invalidResponse }
        let rounded = (minProbability * 100).rounded() / 100
        return try await write("/api/triage/accept-above", method: "POST", body: Body(minProbability: rounded))
    }

    /// Admin: `POST /api/triage/{id}/reset`. 409 once imported or while importing.
    func resetTriage(_ id: String) async throws -> TriageCandidate {
        try decode(await request(triagePath(id) + "/reset", method: "POST"))
    }

    func triagePath(_ id: String) throws -> String {
        guard UUID(uuidString: id) != nil else { throw JesterError.invalidResponse }
        return "/api/triage/\(id)"
    }

    /// "0.8" rather than "0.80000000000000004".
    static func probabilityValue(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        return rounded.formatted(.number.precision(.fractionLength(0...2)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
    }
}
