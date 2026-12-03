import Foundation

struct Page<Item: Decodable & Sendable>: Decodable, Sendable {
    let items: [Item]
    let nextCursor: String?
}

struct Viewer: Decodable, Sendable {
    let id: String
    let sub: String
    let email: String?
    let username: String?
    let groups: [String]
    let isAdmin: Bool
}

struct Upload: Decodable, Equatable, Sendable {
    let id: String
    let contentType: String
    let size: Int
    let status: String
    let memeId: String?
    let error: String?
}

struct HardSetSlot: Codable, Equatable, Sendable {
    let id: UUID
    let count: Int
    let position: Int
}

struct UploadCreated: Decodable, Sendable {
    let upload: Upload
    let uploadUrl: String
    let uploadHeaders: [String: String]
    let hardSet: HardSetSlot?
}

enum PostStatus: String, Codable, Sendable {
    case draft, queued, publishing, published, failed, cancelled
}

enum MemeStatus: String, Codable, CaseIterable, Sendable {
    case inbox, approved, rejected, archived
}

struct Tag: Codable, Equatable, Hashable, Sendable {
    let name: String
    let kind: String
    let source: String?
}

struct Sensitivity: Decodable, Equatable, Sendable {
    let nsfw: Bool
    let politics: Bool
    let slurs: Bool
    let personalData: Bool
    let notes: String?

    var flags: [String] {
        [(nsfw, "NSFW"), (politics, "Politics"), (slurs, "Slurs"), (personalData, "Personal data")]
            .filter(\.0).map(\.1)
    }
}

/// `MemeSummaryDto`. Fields beyond the ones the queue needs are optional so
/// older fixtures and servers still decode.
struct Meme: Decodable, Equatable, Identifiable, Sendable {
    struct HardSet: Decodable, Equatable, Sendable {
        let count: Int
        var id: String? = nil
        var position: Int? = nil
    }
    let hardSet: HardSet?
    let id: String
    let status: String
    let description: String?
    let template: String?
    let postId: String?
    let postStatus: PostStatus?
    let renditionsReady: Bool
    let thumbUrl: String
    var source: String? = nil
    var width: Int? = nil
    var height: Int? = nil
    var takenAt: Date? = nil
    /// 0-100
    var postability: Int? = nil
    var rating: Int? = nil
    var tags: [Tag]? = nil
    var sensitivity: Sensitivity? = nil
    var hasAttribution: Bool? = nil
    var creditText: String? = nil
    var duplicateOfId: String? = nil
    var createdAt: Date? = nil
    var updatedAt: Date? = nil

    var memeStatus: MemeStatus? { MemeStatus(rawValue: status) }

    var title: String { [description, template].compactMap { $0 }.first { !$0.isEmpty } ?? "Meme" }

    func canSelect(for post: String?) -> Bool {
        status == "approved" && (postId == nil || postId == post)
    }
}

struct PostItem: Decodable, Equatable, Sendable {
    let position: Int
    let altText: String?
    let meme: Meme
}

/// `PostSummaryDto`, or `PostDetailDto` when `items` is present.
struct Post: Decodable, Equatable, Identifiable, Sendable {
    struct Slideshow: Decodable, Equatable, Sendable {
        let finishInInstagram: Bool
        var secondsPerPanel: Int? = nil
    }
    let hardSet: Bool?
    let slideshow: Slideshow?
    let id: String
    let status: PostStatus
    let caption: String
    let queuePosition: Int?
    let scheduledAt: Date?
    let thumbUrl: String?
    let itemCount: Int
    let updatedAt: Date
    let items: [PostItem]?
    let renderedCaption: String?
    let captionWarnings: [String]?
    var accountId: String? = nil
    /// image, carousel or reel
    var kind: String? = nil
    var publishedAt: Date? = nil
    var permalink: String? = nil
    var error: String? = nil
    var attempts: Int? = nil
    var createdAt: Date? = nil

    var title: String {
        caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Untitled post" : caption
    }
    var isUnscheduled: Bool { status == .queued && scheduledAt == nil }
    var canEdit: Bool { status == .draft || status == .queued }
    var orderedItems: [PostItem] { (items ?? []).sorted { $0.position < $1.position } }
}

struct Slot: Decodable, Equatable, Sendable {
    let at: Date
    let postId: String?
}

enum ScheduleChoice: Equatable, Sendable {
    case nextSlot
    case explicit(Date)
}

struct DraftEdits: Equatable, Sendable {
    var caption: String
    var memes: [Meme]

    init(_ post: Post) {
        caption = post.caption
        memes = post.orderedItems.map(\.meme)
    }

    var memeIDs: [String] { memes.map(\.id) }

    func patch(from original: Post, schedule: ScheduleChoice? = nil) -> PostPatch {
        let before = Self(original)
        let replaced = before.memeIDs != memeIDs
        let previousAlt = Dictionary(uniqueKeysWithValues: original.orderedItems.map { ($0.meme.id, $0.altText) })
        return PostPatch(
            caption: before.caption == caption ? nil : caption,
            memeIds: replaced ? memeIDs : nil,
            altTexts: replaced ? memeIDs.map { previousAlt[$0] ?? nil } : nil,
            schedule: schedule
        )
    }
}

struct PostPatch: Encodable, Sendable {
    var caption: String?
    var memeIds: [String]?
    var altTexts: [String?]?
    var schedule: ScheduleChoice?
    var cancel = false

    private enum CodingKeys: String, CodingKey {
        case caption, memeIds, altTexts, scheduledAt, status
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(caption, forKey: .caption)
        try values.encodeIfPresent(memeIds, forKey: .memeIds)
        try values.encodeIfPresent(altTexts, forKey: .altTexts)
        if cancel {
            try values.encode(PostStatus.cancelled, forKey: .status)
        } else if let schedule {
            try values.encode(PostStatus.queued, forKey: .status)
            switch schedule {
            case .nextSlot: try values.encodeNil(forKey: .scheduledAt)
            case .explicit(let instant): try values.encode(instant, forKey: .scheduledAt)
            }
        }
    }
}
