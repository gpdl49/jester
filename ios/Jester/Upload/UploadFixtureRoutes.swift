#if DEBUG
import Foundation

/// In-memory routes for the Upload slice in previews and `-fixture-workspace`:
/// create → PUT to `https://storage.example.invalid/uploads/{id}` → complete,
/// then `GET /api/uploads/{id}` reports the import. Imports resolve to the
/// fixture memes. As on the server, a stored size that differs from the
/// declared size returns 409 and other formats or sizes return 422.
actor UploadFixtureRoutes: FixtureRoutes {
    static let storageHost = "storage.example.invalid"
    static let acceptedTypes = ["image/jpeg", "image/png", "image/webp", "image/gif"]

    private struct Staged {
        let id: String
        let contentType: String
        let size: Int
        let hardSet: [String: Any]?
        var stored: Int?
        var status = "pending"
        var memeID: String?
    }

    private var uploads: [String: Staged] = [:]
    private var imported = 0

    func respond(to request: URLRequest) async throws -> (Data, HTTPURLResponse)? {
        guard let url = request.url else { return nil }
        let method = request.httpMethod ?? "GET"
        let parts = url.path.split(separator: "/").map(String.init)

        if url.host == Self.storageHost, method == "PUT", parts.count == 2, parts[0] == "uploads" {
            guard var upload = uploads[parts[1]],
                  request.value(forHTTPHeaderField: "Content-Type") == upload.contentType,
                  request.value(forHTTPHeaderField: "Authorization") == nil else {
                return Fixture.reply(request, "<Error><Code>AccessDenied</Code></Error>", status: 403,
                                     headers: ["Content-Type": "application/xml"])
            }
            upload.stored = request.httpBody?.count ?? 0
            uploads[upload.id] = upload
            return Fixture.reply(request, status: 200, headers: [:])
        }

        guard url.host == Fixture.origin.host, parts.count >= 2, parts[0] == "api", parts[1] == "uploads" else { return nil }
        switch (method, parts.count) {
        case ("POST", 2):
            return try create(request)
        case ("POST", 4) where parts[3] == "complete":
            return try complete(parts[2], request)
        case ("GET", 3):
            guard var upload = uploads[parts[2]] else { return notFound(request) }
            if upload.status == "complete" { finish(&upload) }
            return try json(dto(upload), request)
        default:
            return nil
        }
    }

    private func create(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let contentType = body["contentType"] as? String ?? ""
        let size = body["size"] as? Int ?? 0
        guard Self.acceptedTypes.contains(contentType) else {
            return try json(["error": "unsupported_format", "message": "Unsupported image format"], request, status: 422)
        }
        guard size > 0, size <= 25 * 1024 * 1024 else {
            return try json(["error": "too_large", "message": "File exceeds 25 MiB limit"], request, status: 422)
        }
        let hardSet = body["hardSet"] as? [String: Any]
        let upload = Staged(id: UUID().uuidString.lowercased(), contentType: contentType, size: size, hardSet: hardSet)
        uploads[upload.id] = upload
        return try json([
            "upload": dto(upload),
            "uploadUrl": "https://\(Self.storageHost)/uploads/\(upload.id)?X-Amz-Signature=fixture",
            "uploadHeaders": ["Content-Type": contentType],
            "hardSet": hardSet.map { $0 as Any } ?? NSNull()
        ], request, status: 201)
    }

    private func complete(_ id: String, _ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        guard var upload = uploads[id] else { return notFound(request) }
        if upload.status == "pending" {
            guard upload.stored == upload.size else {
                return try json(["error": "conflict",
                                 "message": "Uploaded file does not match declared size or was not uploaded"],
                                request, status: 409)
            }
            upload.status = "complete"
            uploads[id] = upload
        }
        // Hard-set panels import before completion returns in the fixture.
        if upload.hardSet != nil, upload.status == "complete" { finish(&upload) }
        return try json(dto(upload), request)
    }

    private func finish(_ upload: inout Staged) {
        let memes = [Fixture.memeID, Fixture.secondMemeID, Fixture.thirdMemeID]
        let position = upload.hardSet?["position"] as? Int
        upload.memeID = position == 0 ? Fixture.memeID : memes[imported % memes.count]
        imported += 1
        upload.status = "imported"
        uploads[upload.id] = upload
    }

    private func dto(_ upload: Staged) -> [String: Any] {
        ["id": upload.id, "contentType": upload.contentType, "size": upload.size, "status": upload.status,
         "memeId": upload.memeID ?? NSNull(), "error": NSNull(), "createdAt": "2030-03-10T07:00:00.000Z"]
    }

    private func notFound(_ request: URLRequest) -> (Data, HTTPURLResponse) {
        Fixture.reply(request, #"{"error":"not_found","message":"Upload not found"}"#, status: 404)
    }
}
#endif
