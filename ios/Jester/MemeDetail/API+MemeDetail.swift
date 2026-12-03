import Foundation

extension JesterAPI {
    /// `/api/memes/{id}` plus optional sub-path components, with every ID
    /// checked to be a UUID.
    func memeDetailPath(_ id: String, _ components: String...) throws -> String {
        guard UUID(uuidString: id) != nil else { throw JesterError.invalidResponse }
        return (["/api/memes", id] + components).joined(separator: "/")
    }

    func memeDetail(_ id: String) async throws -> MemeDetail {
        let meme: MemeDetail = try await get(memeDetailPath(id))
        guard meme.id == id else { throw JesterError.invalidResponse }
        return meme
    }

    /// Reads the meme first and writes only when its `updatedAt` still
    /// matches `expected`; otherwise throws `MemeDetailConflict` with the
    /// current version. The API has no precondition header, so a writer can
    /// still slip in between the read and the write.
    func patchMeme(_ id: String, expecting expected: Date?, patch: MemeDetailPatch) async throws -> MemeDetail {
        let path = try memeDetailPath(id)
        let current = try await memeDetail(id)
        guard let expected, current.updatedAt == expected else { throw MemeDetailConflict(current: current) }
        guard !patch.isEmpty else { return current }
        let updated: MemeDetail = try await write(path, method: "PATCH", body: patch)
        guard updated.id == id else { throw JesterError.invalidResponse }
        return updated
    }

    /// `POST /api/memes/{id}/analyses` → 202 with the queued analysis.
    /// 429 `budget_exceeded`, 503 `feature_disabled`, 409 when one is running.
    func requestMemeAnalysis(_ id: String, kind: MemeAnalysisKind) async throws -> MemeAnalysis {
        struct Body: Encodable { let kind: MemeAnalysisKind }
        return try await write(memeDetailPath(id, "analyses"), method: "POST", body: Body(kind: kind))
    }

    func confirmAttribution(memeID: String, candidateID: String) async throws -> MemeDetail {
        try await attribution(memeID: memeID, candidateID: candidateID, action: "confirm")
    }

    func rejectAttribution(memeID: String, candidateID: String) async throws -> MemeDetail {
        try await attribution(memeID: memeID, candidateID: candidateID, action: "reject")
    }

    private func attribution(memeID: String, candidateID: String, action: String) async throws -> MemeDetail {
        guard UUID(uuidString: candidateID) != nil else { throw JesterError.invalidResponse }
        let data = try await request(memeDetailPath(memeID, "attribution", candidateID, action), method: "POST")
        let meme: MemeDetail = try decode(data)
        guard meme.id == memeID else { throw JesterError.invalidResponse }
        return meme
    }

    /// Admin only. 409 while the meme is in a queued, publishing or
    /// published post, or when it is a hard-set panel.
    func deleteMeme(_ id: String) async throws {
        let data = try await request(memeDetailPath(id), method: "DELETE")
        guard data.isEmpty else { throw JesterError.invalidResponse }
    }
}

extension JesterError {
    /// A message for analysis requests that explains budget and feature errors.
    static func analysisMessage(_ error: any Error) -> String {
        switch error as? JesterError {
        case .rejected(429, _, _):
            "The daily AI budget is spent. Try again after it resets."
        case .rejected(503, _, let message):
            "AI analysis is unavailable: \(message)"
        default:
            error.localizedDescription
        }
    }
}
