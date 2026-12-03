#if DEBUG
import Foundation

/// In-memory routes for the MemeDetail slice in previews and `-fixture-workspace`.
/// Answers `/api/memes/{id}` and its analyses/attribution sub-routes for the
/// fixture meme IDs only; the list and media paths fall through.
actor MemeDetailFixtureRoutes: FixtureRoutes {
    static let candidateID = "00000000-0000-4000-8000-0000000000c1"
    static let secondCandidateID = "00000000-0000-4000-8000-0000000000c2"

    private var memes: [String: [String: Any]] = [
        Fixture.memeID: MemeDetailFixtureRoutes.detail(Fixture.memeID),
        Fixture.secondMemeID: MemeDetailFixtureRoutes.detail(Fixture.secondMemeID),
        Fixture.thirdMemeID: MemeDetailFixtureRoutes.detail(Fixture.thirdMemeID),
    ]

    func respond(to request: URLRequest) async throws -> (Data, HTTPURLResponse)? {
        guard let url = request.url else { return nil }
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        // ["", "api", "memes", id, ...]
        guard parts.count >= 4, parts[1] == "api", parts[2] == "memes", let meme = memes[parts[3]] else { return nil }
        let id = parts[3]
        let method = request.httpMethod ?? "GET"
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let rest = Array(parts.dropFirst(4))
        if method == "POST", rest.count == 3, rest[0] == "attribution", ["confirm", "reject"].contains(rest[2]) {
            return try json(attribution(id, candidate: rest[1], confirm: rest[2] == "confirm"), request)
        }
        switch (method, rest) {
        case ("GET", []):
            settleAnalyses(id)
            return try json(memes[id] ?? meme, request)
        case ("PATCH", []):
            return try json(patch(id, body), request)
        case ("DELETE", []):
            memes[id] = nil
            return Fixture.reply(request, status: 204, headers: [:])
        case ("POST", ["analyses"]):
            let kind = body["kind"] as? String ?? "meme"
            let analyses = meme["analyses"] as? [[String: Any]] ?? []
            if analyses.contains(where: { $0["kind"] as? String == kind && $0["status"] as? String == "queued" }) {
                return Fixture.reply(request, "{\"error\":\"conflict\",\"message\":\"An analysis is already running.\"}", status: 409)
            }
            let analysis = Self.analysis(kind: kind, status: "queued")
            memes[id]?["analyses"] = [analysis] + analyses
            return try json(analysis, request, status: 202)
        default:
            return nil
        }
    }

    /// Queued analyses finish on the next read.
    private func settleAnalyses(_ id: String) {
        guard var analyses = memes[id]?["analyses"] as? [[String: Any]] else { return }
        for index in analyses.indices where analyses[index]["status"] as? String == "queued" {
            analyses[index]["status"] = "done"
            analyses[index]["costUsd"] = 0.0012
        }
        memes[id]?["analyses"] = analyses
    }

    private func patch(_ id: String, _ body: [String: Any]) -> [String: Any] {
        var meme = memes[id] ?? [:]
        var edited = Set(meme["userEdited"] as? [String] ?? [])
        for (key, value) in body {
            switch key {
            case "tags":
                let names = value as? [String] ?? []
                let tags = meme["tags"] as? [[String: Any]] ?? []
                let ai = tags.filter { $0["source"] as? String == "ai" }
                let aiNames = Set(ai.compactMap { $0["name"] as? String })
                meme["tags"] = ai + names.filter { !aiNames.contains($0) }
                    .map { ["name": $0, "kind": "user", "source": "user"] }
            case "status":
                meme["status"] = value
                if value as? String == "approved" {
                    meme["approvedAt"] = Self.now()
                    meme["approvedBy"] = ["id": Fixture.viewer.id, "email": Fixture.viewer.email as Any,
                                          "username": Fixture.viewer.username as Any]
                }
            default:
                if ["description", "altText", "captionDraft", "hashtags", "template"].contains(key) { edited.insert(key) }
                meme[key] = value
            }
        }
        meme["userEdited"] = Array(edited).sorted()
        meme["updatedAt"] = Self.now()
        memes[id] = meme
        return meme
    }

    private func attribution(_ id: String, candidate: String, confirm: Bool) -> [String: Any] {
        var meme = memes[id] ?? [:]
        var candidates = meme["candidates"] as? [[String: Any]] ?? []
        for index in candidates.indices where candidates[index]["id"] as? String == candidate {
            candidates[index]["confirmedAt"] = confirm ? Self.now() : NSNull()
            candidates[index]["rejectedAt"] = confirm ? NSNull() : Self.now()
            if confirm {
                meme["attribution"] = candidates[index]
                meme["creditText"] = "@\(candidates[index]["handle"] as? String ?? "") on Instagram"
                meme["hasAttribution"] = true
            } else if (meme["attribution"] as? [String: Any])?["id"] as? String == candidate {
                meme["attribution"] = NSNull()
                meme["creditText"] = NSNull()
                meme["hasAttribution"] = false
            }
        }
        meme["candidates"] = candidates
        meme["updatedAt"] = Self.now()
        memes[id] = meme
        return meme
    }

    private static func now() -> String {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format.string(from: .now)
    }

    static func analysis(kind: String, status: String, error: String? = nil) -> [String: Any] {
        [
            "id": UUID().uuidString.lowercased(), "memeId": NSNull(), "kind": kind,
            "model": kind == "meme" ? "google/gemini-2.5-flash" : "perplexity/sonar",
            "status": status, "error": error.map { $0 as Any } ?? NSNull(),
            "result": kind == "meme" && status == "done" ? ["postability": 72, "topics": ["cats", "weekends"]] : NSNull(),
            "costUsd": status == "done" ? 0.0021 : NSNull(),
            "createdAt": "2030-03-01T09:00:00.000Z", "updatedAt": "2030-03-01T09:00:05.000Z",
        ]
    }

    /// A full `MemeDetailDto` for one of the fixture memes.
    static func detail(_ id: String) -> [String: Any] {
        var meme = (try? JSONSerialization.jsonObject(with: Data(Fixture.meme(id).utf8)) as? [String: Any]) ?? [:]
        let first = id == Fixture.memeID
        let second = id == Fixture.secondMemeID
        let approver: Any = second ? NSNull() : ["id": Fixture.viewer.id, "email": Fixture.viewer.email as Any,
                                                 "username": Fixture.viewer.username as Any]
        let sensitivity: [String: Any] = ["nsfw": false, "politics": second, "slurs": false, "personalData": false,
                                          "notes": second ? "Mentions an election." as Any : NSNull()]
        let quality: [String: Any] = ["lowRes": second, "heavyCompression": false, "cropped": false, "watermark": second]
        let analyses: [[String: Any]] = [
            analysis(kind: "meme", status: "done"),
            analysis(kind: "attribution", status: second ? "failed" : "done", error: second ? "Search provider timed out" : nil),
        ]
        let duplicate = try? JSONSerialization.jsonObject(with: Data(Fixture.meme(Fixture.thirdMemeID).utf8))
        var fields: [String: Any] = [:]
        fields["width"] = 1080
        fields["height"] = 1350
        fields["blurhash"] = NSNull()
        fields["takenAt"] = "2030-02-27T18:30:00.000Z"
        fields["postability"] = first ? 81 : 64
        fields["rating"] = first ? 4 as Any : NSNull()
        fields["tags"] = [["name": "cats", "kind": "topic", "source": "ai"],
                          ["name": "weekend", "kind": "user", "source": "user"]]
        fields["sensitivity"] = sensitivity
        fields["hasAttribution"] = first
        fields["creditText"] = first ? "@catposter on Instagram" as Any : NSNull()
        fields["duplicateOfId"] = id == Fixture.thirdMemeID ? Fixture.memeID as Any : NSNull()
        fields["createdAt"] = "2030-03-01T08:00:00.000Z"
        fields["updatedAt"] = "2030-03-01T09:00:05.000Z"
        fields["contentType"] = "image/jpeg"
        fields["size"] = 248_312
        fields["sha256"] = String(repeating: "a", count: 64)
        fields["ocrText"] = first ? "Me: has weekend plans\nAlso me: stays in" as Any : NSNull()
        fields["altText"] = "A cat lying on a sofa under a blanket."
        fields["language"] = "en"
        fields["era"] = "2020s"
        fields["captionDraft"] = "Weekend plans: cancelled."
        fields["hashtags"] = ["catmemes", "weekend"]
        fields["quality"] = quality
        fields["notes"] = NSNull()
        fields["userEdited"] = first ? ["description"] : []
        fields["immichId"] = NSNull()
        fields["approvedBy"] = approver
        fields["approvedAt"] = second ? NSNull() : "2030-03-01T08:30:00.000Z" as Any
        fields["analyses"] = analyses
        fields["candidates"] = first ? candidates(id) : []
        fields["attribution"] = first ? candidates(id)[0] as Any : NSNull()
        fields["duplicates"] = first ? [duplicate].compactMap { $0 } : []
        fields["posts"] = [Any]()
        fields["displayUrl"] = "/api/memes/\(id)/media/display"
        fields["originalUrl"] = "/api/memes/\(id)/media/original"
        meme.merge(fields) { _, new in new }
        if first {
            meme["postId"] = Fixture.draftID
            meme["postStatus"] = "draft"
            meme["posts"] = [(try? JSONSerialization.jsonObject(with: Data(Fixture.post(detail: false).utf8))) ?? [:]]
        }
        if second {
            meme["status"] = "inbox"
            meme["hardSet"] = ["id": "00000000-0000-4000-8000-0000000000f1", "count": 2, "position": 0]
            meme["hardSetMemberIds"] = [Fixture.secondMemeID, Fixture.thirdMemeID]
        }
        return meme
    }

    private static func candidates(_ id: String) -> [[String: Any]] {
        [
            ["id": candidateID, "memeId": id, "creatorName": "Cat Poster", "handle": "catposter",
             "platform": "instagram", "url": "https://www.instagram.com/catposter/",
             "evidence": "The watermark in the corner reads @catposter and the earliest upload is on their account.",
             "confidence": 0.86, "rank": 1, "confirmedAt": "2030-03-01T09:10:00.000Z", "rejectedAt": NSNull(),
             "createdAt": "2030-03-01T09:00:05.000Z"],
            ["id": secondCandidateID, "memeId": id, "creatorName": NSNull(), "handle": "memes_daily",
             "platform": "reddit", "url": "http://reddit.example.invalid/r/memes",
             "evidence": "A repost with the same caption appeared a day later.",
             "confidence": 0.31, "rank": 2, "confirmedAt": NSNull(), "rejectedAt": NSNull(),
             "createdAt": "2030-03-01T09:00:05.000Z"],
        ]
    }
}
#endif
