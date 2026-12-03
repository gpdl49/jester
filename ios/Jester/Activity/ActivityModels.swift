import Foundation

/// An arbitrary JSON value, for `AuditEventDto.data: Record<string, unknown>`.
enum AuditJSON: Decodable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([AuditJSON])
    case object([String: AuditJSON])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([AuditJSON].self) { self = .array(value) }
        else { self = .object(try container.decode([String: AuditJSON].self)) }
    }

    var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    subscript(key: String) -> AuditJSON? {
        if case .object(let fields) = self { return fields[key] }
        return nil
    }

    var isEmpty: Bool {
        switch self {
        case .null: true
        case .object(let fields): fields.isEmpty
        case .array(let items): items.isEmpty
        default: false
        }
    }

    /// Indented JSON with sorted keys, for the expandable details.
    var pretty: String { render(indent: 0) }

    private func render(indent: Int) -> String {
        let pad = String(repeating: "  ", count: indent + 1)
        let close = String(repeating: "  ", count: indent)
        switch self {
        case .null: return "null"
        case .bool(let value): return value ? "true" : "false"
        case .number(let value):
            if value.rounded() == value, abs(value) < 1e15 { return String(Int64(value)) }
            return String(value)
        case .string(let value): return Self.quote(value)
        case .array(let items):
            guard !items.isEmpty else { return "[]" }
            return "[\n" + items.map { pad + $0.render(indent: indent + 1) }.joined(separator: ",\n") + "\n\(close)]"
        case .object(let fields):
            guard !fields.isEmpty else { return "{}" }
            let lines = fields.keys.sorted().map { key in
                "\(pad)\(Self.quote(key)): \(fields[key]!.render(indent: indent + 1))"
            }
            return "{\n" + lines.joined(separator: ",\n") + "\n\(close)}"
        }
    }

    private static func quote(_ value: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [value], options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data()
        let array = String(decoding: data, as: UTF8.self)
        // Strip the surrounding brackets of the one-element array.
        guard array.hasPrefix("["), array.hasSuffix("]") else { return "\"\(value)\"" }
        return String(array.dropFirst().dropLast())
    }
}

/// `UserRefDto`.
struct AuditActor: Decodable, Equatable, Sendable {
    let id: String
    var email: String?
    var username: String?

    var displayName: String { [username, email].compactMap { $0 }.first { !$0.isEmpty } ?? "Unknown user" }
}

/// `AuditEventDto` from `GET /api/audit`.
struct AuditEvent: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    var actor: AuditActor?
    let action: String
    var subjectType: String
    var subjectId: String?
    var data: AuditJSON
    let at: Date

    init(id: String, actor: AuditActor? = nil, action: String, subjectType: String = "", subjectId: String? = nil,
         data: AuditJSON = .object([:]), at: Date) {
        self.id = id
        self.actor = actor
        self.action = action
        self.subjectType = subjectType
        self.subjectId = subjectId
        self.data = data
        self.at = at
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        actor = try values.decodeIfPresent(AuditActor.self, forKey: .actor)
        action = try values.decode(String.self, forKey: .action)
        subjectType = try values.decodeIfPresent(String.self, forKey: .subjectType) ?? ""
        subjectId = try values.decodeIfPresent(String.self, forKey: .subjectId)
        data = try values.decodeIfPresent(AuditJSON.self, forKey: .data) ?? .object([:])
        at = try values.decode(Date.self, forKey: .at)
    }

    private enum CodingKeys: String, CodingKey { case id, actor, action, subjectType, subjectId, data, at }

    /// "System" for jobs (no actor).
    var actorName: String { actor?.displayName ?? "System" }

    var actionTitle: String { AuditAction.title(for: action, data: data) }

    var subjectTitle: String {
        switch subjectType {
        case "meme": "Meme"
        case "post": "Post"
        case "immich_asset": "Immich asset"
        case "instagram_account": "Instagram account"
        case "setting": "Setting"
        case "hardSet": "Image set"
        case "": "Unknown"
        default: AuditAction.humanize(subjectType)
        }
    }

    /// The screen the subject opens in the app, when there is one.
    var subjectRoute: Route? {
        guard let subjectId, UUID(uuidString: subjectId) != nil else { return deletedMemeRoute }
        switch subjectType {
        case "meme": return .meme(subjectId)
        case "post": return .post(subjectId)
        default: return deletedMemeRoute
        }
    }

    /// Immich deletions record the imported meme in `data.memeId`.
    private var deletedMemeRoute: Route? {
        guard let id = data["memeId"]?.string, UUID(uuidString: id) != nil else { return nil }
        return .meme(id)
    }

    var shortSubjectID: String? { subjectId.map { String($0.prefix(8)) } }

    var hasDetails: Bool { !data.isEmpty }

    // MARK: Immich deletions (`immich.delete`)

    /// done, skipped or failed.
    var deletionStatus: String { data["status"]?.string ?? "done" }
    var immichID: String? { data["immichId"]?.string }
    var verifiedSHA256: String? { data["verifiedSha256"]?.string }
    var deletionError: String? { data["error"]?.string }
}

enum AuditAction {
    /// Readable labels for the actions the server records (`audit()` calls).
    static func title(for action: String, data: AuditJSON = .null) -> String {
        switch action {
        case "triage.accept": "Accepted in triage"
        case "triage.reject": "Rejected in triage"
        case "triage.reset": "Reset triage decision"
        case "meme.approve": "Approved meme"
        case "meme.reject": "Rejected meme"
        case "meme.archive": "Archived meme"
        case "meme.inbox": "Moved meme to inbox"
        case "meme.delete": "Deleted meme"
        case "attribution.confirm": "Confirmed attribution"
        case "attribution.reject": "Rejected attribution"
        case "attribution.request": "Requested attribution"
        case "immich.delete":
            switch data["status"]?.string {
            case "skipped": "Immich deletion skipped"
            case "failed": "Immich deletion failed"
            default: "Deleted from Immich"
            }
        case "post.queue": "Queued post"
        case "post.publish": "Published post"
        case "post.publish-now": "Requested immediate publish"
        case "post.cancel": "Cancelled post"
        case "post.fail": "Post failed"
        case "post.render-slideshow": "Rendered slideshow"
        case "instagram.connect": "Connected Instagram account"
        case "instagram.disconnect": "Disconnected Instagram account"
        case "instagram.set_default": "Set default Instagram account"
        case "instagram.token_check": "Checked Instagram token"
        case "instagram.token_invalid": "Instagram token invalid"
        case "settings.update": "Updated settings"
        case "hardSet.create": "Created image set"
        case "hardSet.ready": "Image set ready"
        default: humanize(action)
        }
    }

    /// `post.render-slideshow` → "Post render slideshow".
    static func humanize(_ value: String) -> String {
        var words = value
            .replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
            .split(whereSeparator: { ".-_ ".contains($0) })
            .map { $0.lowercased() }
        guard let first = words.first else { return value }
        words[0] = first.prefix(1).uppercased() + first.dropFirst()
        return words.joined(separator: " ")
    }
}

/// The action prefixes the web activity page offers (`COMMON_ACTION_FILTERS`).
enum ActivityFilter: String, CaseIterable, Identifiable, Sendable {
    case all = ""
    case settings = "settings."
    case triage = "triage."
    case memes = "meme."
    case attribution = "attribution."
    case immich = "immich."
    case posts = "post."
    case instagram = "instagram."

    var id: Self { self }

    var title: String {
        switch self {
        case .all: "All actions"
        case .settings: "Settings updates"
        case .triage: "Triage decisions"
        case .memes: "Meme curation"
        case .attribution: "Attribution"
        case .immich: "Immich"
        case .posts: "Post publishing"
        case .instagram: "Instagram accounts"
        }
    }

    /// The `action` query value, or nil for every action.
    var action: String? { rawValue.isEmpty ? nil : rawValue }
}

/// The web page's two tabs.
enum ActivityMode: String, CaseIterable, Identifiable, Sendable {
    case log, deletions

    var id: Self { self }
    var title: String { self == .log ? "Audit Log" : "Immich Deletions" }
    static let deletionAction = "immich.delete"
}
