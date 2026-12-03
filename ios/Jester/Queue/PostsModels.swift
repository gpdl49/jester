import Foundation

/// `InstagramAccountDto`. Tokens never leave the server.
struct InstagramAccount: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let username: String
    var igUserId: String? = nil
    /// nil = the token does not expire
    var tokenExpiresAt: Date? = nil
    /// Meta rejected the token; reconnect the account on the web.
    var needsReconnect: Bool = false
    var isDefault: Bool = false
    var createdAt: Date? = nil

    private enum CodingKeys: String, CodingKey {
        case id, username, igUserId, tokenExpiresAt, needsReconnect, isDefault, createdAt
    }

    init(id: String, username: String, needsReconnect: Bool = false, isDefault: Bool = false) {
        self.id = id
        self.username = username
        self.needsReconnect = needsReconnect
        self.isDefault = isDefault
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        username = try values.decode(String.self, forKey: .username)
        igUserId = try values.decodeIfPresent(String.self, forKey: .igUserId)
        tokenExpiresAt = try values.decodeIfPresent(Date.self, forKey: .tokenExpiresAt)
        needsReconnect = try values.decodeIfPresent(Bool.self, forKey: .needsReconnect) ?? false
        isDefault = try values.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
        createdAt = try values.decodeIfPresent(Date.self, forKey: .createdAt)
    }

    var handle: String { "@\(username)" }
}

/// `PublishingLimitDto`: Instagram's rolling 24-hour publishing quota.
struct PublishingLimit: Decodable, Equatable, Sendable {
    let used: Int
    let total: Int

    var remaining: Int { max(0, total - used) }
    /// The publisher defers posts at 95 of 100.
    var isNearlyExhausted: Bool { total > 0 && used * 100 >= total * 95 }
    var label: String { "\(used) of \(total) used in the last 24 hours" }
}

/// The `slideshow` field of `POST /api/posts`. Timing is fixed when the
/// draft is created.
struct SlideshowOptions: Encodable, Equatable, Sendable {
    static let seconds = 2...10
    static let maxPanels = 20

    var secondsPerPanel: Int
    var finishInInstagram: Bool

    init(secondsPerPanel: Int = 4, finishInInstagram: Bool = false) {
        self.secondsPerPanel = min(max(secondsPerPanel, Self.seconds.lowerBound), Self.seconds.upperBound)
        self.finishInInstagram = finishInInstagram
    }
}

/// How a new draft is published. Only hard sets can become slideshow Reels.
enum DraftFormat: Hashable, Sendable {
    case carousel
    case reel
    case finishInInstagram

    static let maxCarousel = 10

    var title: String {
        switch self {
        case .carousel: "Carousel"
        case .reel: "Slideshow Reel"
        case .finishInInstagram: "Reel, finish in Instagram"
        }
    }

    var detail: String {
        switch self {
        case .carousel: "Up to 10 panels, published by Jester."
        case .reel: "A video with every panel, scheduled and published by Jester."
        case .finishInInstagram: "Download the video and add music in Instagram. Jester does not schedule it."
        }
    }

    func slideshow(secondsPerPanel: Int) -> SlideshowOptions? {
        switch self {
        case .carousel: nil
        case .reel: SlideshowOptions(secondsPerPanel: secondsPerPanel)
        case .finishInInstagram: SlideshowOptions(secondsPerPanel: secondsPerPanel, finishInInstagram: true)
        }
    }

    /// Formats a selection allows: slideshows need a hard set of 2-20 panels
    /// and carousels hold at most 10.
    static func available(for memes: [Meme]) -> [DraftFormat] {
        guard memes.count == 1, let set = memes.first?.hardSet else {
            return memes.count <= maxCarousel ? [.carousel] : []
        }
        var formats: [DraftFormat] = set.count <= maxCarousel ? [.carousel] : []
        if (2...SlideshowOptions.maxPanels).contains(set.count) { formats += [.reel, .finishInInstagram] }
        return formats
    }
}

/// The Instagram limits checked by the caption renderer.
enum CaptionLimits {
    static let characters = 2200
    static let hashtags = 30
}

/// A live version of the server-rendered caption: the saved caption inside
/// `renderedCaption` is swapped for the edited one, so the server's template,
/// credit line and hashtags stay exact. Counts use UTF-16 units, like the
/// server and Instagram.
struct CaptionPreview: Equatable, Sendable {
    let text: String

    init(saved: String, rendered: String, edited: String) {
        text = Self.render(saved: saved, rendered: rendered, edited: edited)
    }

    var characterCount: Int { text.utf16.count }
    var hashtagCount: Int { Self.hashtags(in: text).count }
    var exceedsCharacters: Bool { characterCount > CaptionLimits.characters }
    var exceedsHashtags: Bool { hashtagCount > CaptionLimits.hashtags }

    /// Local warnings for the edited caption. The server adds its own after a save.
    var warnings: [String] {
        var result: [String] = []
        if exceedsCharacters { result.append("Caption exceeds 2,200 characters and will be truncated.") }
        if exceedsHashtags { result.append("More than 30 hashtags. Instagram rejects the extra ones.") }
        return result
    }

    static func render(saved: String, rendered: String, edited: String) -> String {
        guard saved != edited else { return rendered }
        let editedTrimmed = edited.trimmingCharacters(in: .whitespacesAndNewlines)
        let merged: String
        if !saved.isEmpty, let range = rendered.range(of: saved) {
            merged = rendered.replacingCharacters(in: range, with: edited)
        } else {
            // An empty or truncated saved caption cannot be located. The
            // default template puts the caption first.
            merged = editedTrimmed.isEmpty ? rendered : "\(edited)\n\n\(rendered)"
        }
        return collapse(merged)
    }

    /// Collapses three or more newlines to two and trims, like the server.
    static func collapse(_ text: String) -> String {
        text.replacing(/\n{3,}/, with: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Distinct hashtags, case-insensitive, in order of appearance.
    static func hashtags(in text: String) -> [String] {
        var seen = Set<String>()
        return text.matches(of: /#[\p{L}\p{N}_]+/).map { String($0.output) }
            .filter { seen.insert($0.lowercased()).inserted }
    }
}

extension Post {
    /// The kind label used in the editor and rows.
    var kindLabel: String? {
        switch kind {
        case "image": "Single image"
        case "carousel": "Carousel"
        case "reel": slideshow?.finishInInstagram == true ? "Reel · finish in Instagram" : "Slideshow Reel"
        default: nil
        }
    }

    var finishesInInstagram: Bool { slideshow?.finishInInstagram == true }

    /// Draft and queued posts can be published immediately, unless the Reel
    /// is finished in Instagram.
    var canPublishNow: Bool { canEdit && !finishesInInstagram }

    /// Failed posts can be cancelled as well as drafts and queued posts.
    var canCancel: Bool { canEdit || status == .failed }

    /// Only links to Instagram are opened.
    var instagramURL: URL? {
        guard let permalink, let url = URL(string: permalink), url.scheme == "https",
              let host = url.host?.lowercased(), host == "instagram.com" || host.hasSuffix(".instagram.com")
        else { return nil }
        return url
    }

    /// Publishing, or queued for a time that has passed (after Publish Now).
    func isPublishingSoon(now: Date = .now) -> Bool {
        status == .publishing || (status == .queued && scheduledAt.map { $0 <= now } == true)
    }

    /// The publisher makes at most three attempts.
    static let maxAttempts = 3
}

extension PostStatus {
    var title: String { rawValue.capitalized }
}

/// The Queue page's two views.
enum QueueFilter: String, CaseIterable, Identifiable, Sendable {
    case upcoming, history
    var id: Self { self }
    var title: String { self == .upcoming ? "Upcoming" : "History" }
}
