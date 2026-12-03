import Foundation

/// `ImmichAsset.triageStatus` (docs/contract.md "Pipeline and states").
enum TriageStatus: String, CaseIterable, Identifiable, Sendable, Codable {
    case unscored, pending, scored, accepted, rejected, imported, deleted, error

    var id: Self { self }

    /// The statuses the review page offers, in the web toolbar's order.
    static let filters: [TriageStatus] = [.scored, .pending, .accepted, .rejected, .error]

    var title: String {
        switch self {
        case .unscored: "Unscored"
        case .pending: "Pending"
        case .scored: "To Review"
        case .accepted: "Accepted"
        case .rejected: "Rejected"
        case .imported: "Imported"
        case .deleted: "Deleted"
        case .error: "Errors"
        }
    }

    /// The server only moves `scored`, `pending` and `error` assets to accepted/rejected.
    var isDecidable: Bool { [.scored, .pending, .error].contains(self) }
}

enum TriageDecision: String, Codable, Sendable {
    case accept, reject

    var title: String { self == .accept ? "Accept" : "Reject" }
}

/// `TriageResult`: the model's verdict.
struct TriageResult: Decodable, Hashable, Sendable {
    let memeProbability: Double?
    let kind: String
    let reason: String

    /// `reaction_image` → "Reaction image".
    var kindTitle: String {
        let words = kind.replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}

/// `TriageCandidateDto`. Optional fields tolerate older or newer servers.
struct TriageCandidate: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let immichId: String?
    let originalFileName: String
    let mimeType: String?
    let width: Int?
    let height: Int?
    let fileCreatedAt: Date?
    let prefilterScore: Double?
    let smartHits: [String]
    /// Raw status so an unknown future value still decodes.
    let triageStatusRaw: String
    let memeProbability: Double?
    let triageResult: TriageResult?
    let memeId: String?
    let error: String?
    let previewUrl: String

    var triageStatus: TriageStatus? { TriageStatus(rawValue: triageStatusRaw) }

    private enum CodingKeys: String, CodingKey {
        case id, immichId, originalFileName, mimeType, width, height, fileCreatedAt, prefilterScore,
             smartHits, triageStatus, memeProbability, triageResult, memeId, error, previewUrl
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        immichId = try c.decodeIfPresent(String.self, forKey: .immichId)
        originalFileName = try c.decodeIfPresent(String.self, forKey: .originalFileName) ?? "Untitled"
        mimeType = try c.decodeIfPresent(String.self, forKey: .mimeType)
        width = try c.decodeIfPresent(Int.self, forKey: .width)
        height = try c.decodeIfPresent(Int.self, forKey: .height)
        fileCreatedAt = try? c.decodeIfPresent(Date.self, forKey: .fileCreatedAt)
        prefilterScore = try c.decodeIfPresent(Double.self, forKey: .prefilterScore)
        smartHits = try c.decodeIfPresent([String].self, forKey: .smartHits) ?? []
        triageStatusRaw = try c.decode(String.self, forKey: .triageStatus)
        memeProbability = try c.decodeIfPresent(Double.self, forKey: .memeProbability)
        triageResult = try? c.decodeIfPresent(TriageResult.self, forKey: .triageResult)
        memeId = try c.decodeIfPresent(String.self, forKey: .memeId)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        previewUrl = try c.decodeIfPresent(String.self, forKey: .previewUrl) ?? "/api/triage/\(id)/preview"
    }

    /// "92%" or nil while unscored.
    var percent: String? { memeProbability.map { "\(Int(($0 * 100).rounded()))%" } }

    /// The web card's reason line.
    var reasonText: String {
        if let result = triageResult { return "\(result.kindTitle): \(result.reason)" }
        if let error { return "Error: \(error)" }
        return "Not yet triaged"
    }

    var dimensions: String? {
        guard let width, let height else { return nil }
        return "\(width) × \(height)"
    }
}

struct TriageDecisionItem: Encodable, Hashable, Sendable {
    let immichAssetId: String
    let decision: TriageDecision
}

struct TriageDecisionsResult: Decodable, Equatable, Sendable {
    var accepted: Int
    var rejected: Int
}

struct TriageAcceptAboveResult: Decodable, Equatable, Sendable {
    let accepted: Int
}
