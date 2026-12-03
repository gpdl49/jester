import Foundation

extension JesterAPI {
    /// `GET /api/uploads/{id}`: the upload's import status.
    func uploadStatus(_ id: String) async throws -> Upload {
        guard UUID(uuidString: id) != nil else { throw JesterError.invalidResponse }
        let upload: Upload = try await get("/api/uploads/\(id)")
        guard upload.id.lowercased() == id.lowercased() else { throw JesterError.invalidResponse }
        return upload
    }
}
