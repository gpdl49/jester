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

struct Meme: Decodable, Equatable, Identifiable, Sendable {
    struct HardSet: Decodable, Equatable, Sendable { let count: Int }
    let hardSet: HardSet?
    let id: String
    let status: String
    let description: String?
    let template: String?
    let postId: String?
    let postStatus: PostStatus?
    let renditionsReady: Bool
    let thumbUrl: String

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

struct Post: Decodable, Equatable, Identifiable, Sendable {
    struct Slideshow: Decodable, Equatable, Sendable { let finishInInstagram: Bool }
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
