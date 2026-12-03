import Foundation

/// `MemeDetailDto`: a `MemeSummaryDto` (`summary`) plus the detail fields.
/// Detail fields the server may omit decode to empty values.
struct MemeDetail: Decodable, Equatable, Identifiable, Sendable {
    let summary: Meme
    let hardSetMemberIds: [String]?
    let contentType: String?
    let size: Int?
    let sha256: String?
    let ocrText: String?
    let altText: String?
    let language: String?
    let era: String?
    let captionDraft: String?
    let hashtags: [String]
    let quality: MemeQuality?
    let notes: String?
    let userEdited: [String]
    let immichId: String?
    let approvedBy: MemeApprover?
    let approvedAt: Date?
    let analyses: [MemeAnalysis]
    let candidates: [AttributionCandidate]
    let attribution: AttributionCandidate?
    let duplicates: [Meme]
    let posts: [Post]
    let displayUrl: String
    let originalUrl: String

    private enum CodingKeys: String, CodingKey {
        case hardSetMemberIds, contentType, size, sha256, ocrText, altText, language, era, captionDraft, hashtags
        case quality, notes, userEdited, immichId, approvedBy, approvedAt, analyses, candidates, attribution
        case duplicates, posts, displayUrl, originalUrl
    }

    init(from decoder: Decoder) throws {
        summary = try Meme(from: decoder)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        hardSetMemberIds = try values.decodeIfPresent([String].self, forKey: .hardSetMemberIds)
        contentType = try values.decodeIfPresent(String.self, forKey: .contentType)
        size = try values.decodeIfPresent(Int.self, forKey: .size)
        sha256 = try values.decodeIfPresent(String.self, forKey: .sha256)
        ocrText = try values.decodeIfPresent(String.self, forKey: .ocrText)
        altText = try values.decodeIfPresent(String.self, forKey: .altText)
        language = try values.decodeIfPresent(String.self, forKey: .language)
        era = try values.decodeIfPresent(String.self, forKey: .era)
        captionDraft = try values.decodeIfPresent(String.self, forKey: .captionDraft)
        hashtags = try values.decodeIfPresent([String].self, forKey: .hashtags) ?? []
        quality = try values.decodeIfPresent(MemeQuality.self, forKey: .quality)
        notes = try values.decodeIfPresent(String.self, forKey: .notes)
        userEdited = try values.decodeIfPresent([String].self, forKey: .userEdited) ?? []
        immichId = try values.decodeIfPresent(String.self, forKey: .immichId)
        approvedBy = try values.decodeIfPresent(MemeApprover.self, forKey: .approvedBy)
        approvedAt = try values.decodeIfPresent(Date.self, forKey: .approvedAt)
        analyses = try values.decodeIfPresent([MemeAnalysis].self, forKey: .analyses) ?? []
        candidates = try values.decodeIfPresent([AttributionCandidate].self, forKey: .candidates) ?? []
        attribution = try values.decodeIfPresent(AttributionCandidate.self, forKey: .attribution)
        duplicates = try values.decodeIfPresent([Meme].self, forKey: .duplicates) ?? []
        posts = try values.decodeIfPresent([Post].self, forKey: .posts) ?? []
        let id = summary.id
        displayUrl = try values.decodeIfPresent(String.self, forKey: .displayUrl) ?? "/api/memes/\(id)/media/display"
        originalUrl = try values.decodeIfPresent(String.self, forKey: .originalUrl) ?? "/api/memes/\(id)/media/original"
    }

    var id: String { summary.id }
    var status: MemeStatus? { summary.memeStatus }
    var updatedAt: Date? { summary.updatedAt }
    var tags: [Tag] { summary.tags ?? [] }
    var title: String { summary.title }

    func isUserEdited(_ field: MemeTextField) -> Bool { userEdited.contains(field.rawValue) }

    /// Candidates in ranked order (rank 1 first).
    var rankedCandidates: [AttributionCandidate] {
        candidates.sorted { ($0.rank, $0.id) < ($1.rank, $1.id) }
    }

    func isRunning(_ kind: MemeAnalysisKind) -> Bool {
        analyses.contains { $0.kind == kind.rawValue && $0.isActive }
    }

    var hasActiveAnalysis: Bool { analyses.contains(where: \.isActive) }

    /// Memes that "Add to new draft" sends: the whole hard set in its saved
    /// order, or this meme alone.
    var draftMemeIDs: [String] {
        if let members = hardSetMemberIds, !members.isEmpty, summary.hardSet != nil { return members }
        return [id]
    }

    /// Why a new draft is not possible, or nil when it is.
    var draftBlocker: String? {
        if summary.memeStatus != .approved { return "Approve this meme to add it to a post." }
        if summary.postId != nil { return "This meme is already in a post." }
        if let set = summary.hardSet, set.count > 10 {
            return "Instagram carousels through Jester fit up to 10 panels. Create a Reel for this set on the web console."
        }
        return nil
    }

    /// Delete is admin-only and never applies to a single hard-set panel.
    var canDelete: Bool { summary.hardSet == nil }

    /// Sensitivity flags, then quality flags, for the warning banner.
    var warnings: [String] { (summary.sensitivity?.flags ?? []) + (quality?.flags ?? []) }
}

struct MemeQuality: Decodable, Equatable, Sendable {
    let lowRes: Bool
    let heavyCompression: Bool
    let cropped: Bool
    let watermark: Bool

    private enum CodingKeys: String, CodingKey { case lowRes, heavyCompression, cropped, watermark }

    init(lowRes: Bool = false, heavyCompression: Bool = false, cropped: Bool = false, watermark: Bool = false) {
        self.lowRes = lowRes
        self.heavyCompression = heavyCompression
        self.cropped = cropped
        self.watermark = watermark
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        lowRes = try values.decodeIfPresent(Bool.self, forKey: .lowRes) ?? false
        heavyCompression = try values.decodeIfPresent(Bool.self, forKey: .heavyCompression) ?? false
        cropped = try values.decodeIfPresent(Bool.self, forKey: .cropped) ?? false
        watermark = try values.decodeIfPresent(Bool.self, forKey: .watermark) ?? false
    }

    var flags: [String] {
        [(lowRes, "Low resolution"), (heavyCompression, "Heavy compression"), (cropped, "Cropped"), (watermark, "Watermark")]
            .filter(\.0).map(\.1)
    }
}

/// `UserRefDto` for `approvedBy`.
struct MemeApprover: Decodable, Equatable, Sendable {
    let id: String
    let email: String?
    let username: String?

    var label: String { username ?? email ?? "Unknown user" }
}

enum MemeAnalysisKind: String, Codable, Sendable {
    case meme, attribution
}

/// `AnalysisDto`. `result` is free-form JSON.
struct MemeAnalysis: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let memeId: String?
    /// triage, meme or attribution
    let kind: String
    let model: String?
    /// queued, running, done or failed
    let status: String
    let result: AnalysisResultValue?
    let error: String?
    let costUsd: Double?
    let createdAt: Date?
    let updatedAt: Date?

    var isActive: Bool { status == "queued" || status == "running" }

    /// A one-line summary of a finished meme analysis (`MemeAnalysisResult`).
    var summary: String? {
        guard kind == "meme", let result else { return nil }
        var parts: [String] = []
        if let score = result["postability"]?.number { parts.append("Postability \(Int(score))") }
        let topics = result["topics"]?.array?.compactMap(\.string) ?? []
        if !topics.isEmpty { parts.append(topics.joined(separator: ", ")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Any JSON value, for `AnalysisDto.result`.
enum AnalysisResultValue: Decodable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([AnalysisResultValue])
    case object([String: AnalysisResultValue])

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() {
            self = .null
        } else if let bool = try? value.decode(Bool.self) {
            self = .bool(bool)
        } else if let number = try? value.decode(Double.self) {
            self = .number(number)
        } else if let string = try? value.decode(String.self) {
            self = .string(string)
        } else if let array = try? value.decode([AnalysisResultValue].self) {
            self = .array(array)
        } else {
            self = .object(try value.decode([String: AnalysisResultValue].self))
        }
    }

    subscript(key: String) -> AnalysisResultValue? {
        if case .object(let fields) = self { fields[key] } else { nil }
    }

    var number: Double? { if case .number(let value) = self { value } else { nil } }
    var string: String? { if case .string(let value) = self { value } else { nil } }
    var array: [AnalysisResultValue]? { if case .array(let value) = self { value } else { nil } }
}

/// `AttributionCandidateDto`.
struct AttributionCandidate: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let memeId: String?
    let creatorName: String?
    let handle: String?
    let platform: String
    let url: String?
    let evidence: String?
    /// 0-1
    let confidence: Double
    let rank: Int
    let confirmedAt: Date?
    let rejectedAt: Date?
    let createdAt: Date?

    var isRejected: Bool { rejectedAt != nil }

    var displayName: String {
        if let handle, !handle.isEmpty { return "@\(handle)" }
        if let creatorName, !creatorName.isEmpty { return creatorName }
        return "Unknown creator"
    }

    var percent: Int { Int((min(max(confidence, 0), 1) * 100).rounded()) }

    var platformLabel: String {
        switch platform.lowercased() {
        case "instagram": "Instagram"
        case "x": "X"
        case "reddit": "Reddit"
        case "tiktok": "TikTok"
        case "tumblr": "Tumblr"
        case "ninegag": "9GAG"
        case "ifunny": "iFunny"
        case "web": "Web"
        default: "Other"
        }
    }

    /// Evidence link, only when it is an https URL with a host.
    var link: URL? {
        guard let url, let parsed = URL(string: url), parsed.scheme?.lowercased() == "https",
              parsed.host?.isEmpty == false else { return nil }
        return parsed
    }
}

/// The free-text fields edited in the form. Rating, status, tags and
/// duplicate links are written immediately, like the web console.
enum MemeTextField: String, CaseIterable, Sendable {
    case description, captionDraft, altText, template, hashtags, notes, creditText

    var label: String {
        switch self {
        case .description: "Description"
        case .captionDraft: "Caption draft"
        case .altText: "Alt text"
        case .template: "Template"
        case .hashtags: "Hashtags"
        case .notes: "Notes"
        case .creditText: "Credit text"
        }
    }

    /// Fields the analysis model writes; the server marks them `userEdited`
    /// when a user changes them, and re-analysis then leaves them alone.
    var isAIField: Bool { [.description, .captionDraft, .altText, .template, .hashtags].contains(self) }
}

/// Local text edits. `hashtags` is the comma-separated form shown in the field.
struct MemeDetailEdits: Equatable, Sendable {
    var values: [MemeTextField: String]

    init(_ meme: MemeDetail) {
        values = [
            .description: meme.summary.description ?? "",
            .captionDraft: meme.captionDraft ?? "",
            .altText: meme.altText ?? "",
            .template: meme.summary.template ?? "",
            .hashtags: meme.hashtags.joined(separator: ", "),
            .notes: meme.notes ?? "",
            .creditText: meme.summary.creditText ?? "",
        ]
    }

    subscript(field: MemeTextField) -> String {
        get { values[field] ?? "" }
        set { values[field] = newValue }
    }

    /// "#cats, dogs ,, memes" → ["cats", "dogs", "memes"]
    static func hashtags(_ text: String) -> [String] {
        text.split(separator: ",").map { part in
            var tag = part.trimmingCharacters(in: .whitespacesAndNewlines)
            while tag.hasPrefix("#") { tag.removeFirst() }
            return tag.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
    }

    /// Trimmed text, with an empty field meaning null.
    static func nullable(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Fields whose normalized value differs from `meme`.
    func changedFields(from meme: MemeDetail) -> [MemeTextField] {
        MemeTextField.allCases.filter { field in
            switch field {
            case .hashtags: Self.hashtags(self[field]) != meme.hashtags
            default: Self.nullable(self[field]) != Self.serverValue(field, meme)
            }
        }
    }

    /// Fields that differ from what the form would show for `meme`, before
    /// normalization (used to keep edits while adopting another version).
    func dirtyFields(from meme: MemeDetail) -> [MemeTextField] {
        let base = Self(meme)
        return MemeTextField.allCases.filter { self[$0] != base[$0] }
    }

    /// A patch with only the changed fields; an emptied field is sent as null.
    func patch(from meme: MemeDetail) -> MemeDetailPatch {
        var patch = MemeDetailPatch()
        for field in changedFields(from: meme) {
            let value = Self.nullable(self[field])
            switch field {
            case .description: patch.description = .some(value)
            case .captionDraft: patch.captionDraft = .some(value)
            case .altText: patch.altText = .some(value)
            case .template: patch.template = .some(value)
            case .notes: patch.notes = .some(value)
            case .creditText: patch.creditText = .some(value)
            case .hashtags: patch.hashtags = Self.hashtags(self[field])
            }
        }
        return patch
    }

    /// Edits onto `next`: fields the user changed relative to `base` keep the
    /// local text; every other field takes `next`'s value.
    func rebased(from base: MemeDetail, onto next: MemeDetail) -> Self {
        var result = Self(next)
        for field in dirtyFields(from: base) { result[field] = self[field] }
        return result
    }

    static func serverValue(_ field: MemeTextField, _ meme: MemeDetail) -> String? {
        switch field {
        case .description: meme.summary.description
        case .captionDraft: meme.captionDraft
        case .altText: meme.altText
        case .template: meme.summary.template
        case .notes: meme.notes
        case .creditText: meme.summary.creditText
        case .hashtags: meme.hashtags.joined(separator: ", ")
        }
    }
}

/// `PATCH /api/memes/{id}` body. A nil property is omitted; `.some(nil)` on
/// a nullable field is sent as JSON null (clears the value).
struct MemeDetailPatch: Encodable, Equatable, Sendable {
    var status: MemeStatus?
    var rating: Int??
    var notes: String??
    var description: String??
    var altText: String??
    var captionDraft: String??
    var hashtags: [String]?
    var template: String??
    var tags: [String]?
    var creditText: String??
    var duplicateOfId: String??

    private enum CodingKeys: String, CodingKey {
        case status, rating, notes, description, altText, captionDraft, hashtags, template, tags, creditText, duplicateOfId
    }

    var isEmpty: Bool { self == Self() }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(status, forKey: .status)
        try Self.encode(rating, .rating, &values)
        try Self.encode(notes, .notes, &values)
        try Self.encode(description, .description, &values)
        try Self.encode(altText, .altText, &values)
        try Self.encode(captionDraft, .captionDraft, &values)
        try values.encodeIfPresent(hashtags, forKey: .hashtags)
        try Self.encode(template, .template, &values)
        try values.encodeIfPresent(tags, forKey: .tags)
        try Self.encode(creditText, .creditText, &values)
        try Self.encode(duplicateOfId, .duplicateOfId, &values)
    }

    private static func encode<Value: Encodable>(
        _ field: Value??, _ key: CodingKeys, _ values: inout KeyedEncodingContainer<CodingKeys>
    ) throws {
        guard let field else { return }
        if let value = field { try values.encode(value, forKey: key) } else { try values.encodeNil(forKey: key) }
    }
}

/// The meme changed on the server since it was loaded. Carries the current
/// version so the user can review it; local edits are kept.
struct MemeDetailConflict: LocalizedError, Sendable {
    let current: MemeDetail

    var errorDescription: String? {
        "This meme changed on the server. Review the latest version before saving."
    }
}
