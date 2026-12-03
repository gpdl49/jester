import Foundation

/// `TagCountDto` from `GET /api/tags`.
struct TagCount: Decodable, Equatable, Hashable, Identifiable, Sendable {
    let name: String
    /// topic, template, style or user
    let kind: String
    let count: Int

    var id: String { name }
}

/// `{updated}` from `POST /api/memes/bulk`.
struct BulkResult: Decodable, Equatable, Sendable {
    let updated: Int
}

enum LibrarySort: String, CaseIterable, Identifiable, Sendable {
    case newest, oldest, postability, takenAt, rating, relevance

    var id: Self { self }

    var title: String {
        switch self {
        case .newest: "Newest"
        case .oldest: "Oldest"
        case .postability: "Postability"
        case .takenAt: "Taken date"
        case .rating: "Rating"
        case .relevance: "Relevance"
        }
    }

    /// Relevance is only valid with a search query (the server rejects it otherwise).
    static func options(searching: Bool) -> [LibrarySort] {
        searching ? allCases : allCases.filter { $0 != .relevance }
    }
}

enum BulkAction: String, CaseIterable, Identifiable, Sendable {
    case approve, reject, archive, tag, untag, analyze, attribute

    var id: Self { self }

    var title: String {
        switch self {
        case .approve: "Approve"
        case .reject: "Reject"
        case .archive: "Archive"
        case .tag: "Add Tag…"
        case .untag: "Remove Tag…"
        case .analyze: "Analyze"
        case .attribute: "Find Attribution"
        }
    }

    var icon: String {
        switch self {
        case .approve: "checkmark.circle"
        case .reject: "xmark.circle"
        case .archive: "archivebox"
        case .tag: "tag"
        case .untag: "tag.slash"
        case .analyze: "sparkles"
        case .attribute: "person.crop.circle.badge.questionmark"
        }
    }

    var needsTag: Bool { self == .tag || self == .untag }
    /// Reject and archive take memes out of the active library; ask first.
    var needsConfirmation: Bool { self == .reject || self == .archive }

    func confirmation(count: Int) -> String {
        let noun = count == 1 ? "meme" : "memes"
        return "\(self == .reject ? "Reject" : "Archive") \(count) \(noun)? Hard sets include all of their panels."
    }

    func summary(updated: Int) -> String {
        let noun = updated == 1 ? "meme" : "memes"
        return switch self {
        case .approve: "Approved \(updated) \(noun)."
        case .reject: "Rejected \(updated) \(noun)."
        case .archive: "Archived \(updated) \(noun)."
        case .tag: "Tagged \(updated) \(noun)."
        case .untag: "Removed the tag from \(updated) \(noun)."
        case .analyze: "Queued analysis for \(updated) \(noun)."
        case .attribute: "Queued attribution search for \(updated) \(noun)."
        }
    }
}

/// The web filter bar's state. `status == nil` is the web default "Active"
/// view (everything except rejected and archived).
struct LibraryFilter: Equatable, Hashable, Sendable {
    var search = ""
    var status: MemeStatus?
    var tag: String?
    var template = ""
    var minPostability: Int?
    var sensitive = false
    var hasAttribution = false
    var duplicates = false
    var sort = LibrarySort.newest

    static let pageSize = 60
    static let postabilityOptions = [25, 50, 75, 90]

    var trimmedSearch: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedTemplate: String { template.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Relevance falls back to newest when the search is cleared, as on the web.
    var effectiveSort: LibrarySort {
        sort == .relevance && trimmedSearch.isEmpty ? .newest : sort
    }

    /// True when anything differs from the default view.
    var isFiltered: Bool { self != LibraryFilter() }

    /// Filters other than search, status and sort (shown as a badge on the filter button).
    var refinementCount: Int {
        [tag != nil, !trimmedTemplate.isEmpty, minPostability != nil, sensitive, hasAttribution, duplicates]
            .filter { $0 }.count
    }

    /// `GET /api/memes` query items. Off toggles are omitted, matching the web
    /// filter bar (which only ever sends `true`).
    func queryItems(cursor: String? = nil, limit: Int = pageSize) -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        func add(_ name: String, _ value: String?) {
            if let value { items.append(URLQueryItem(name: name, value: value)) }
        }
        add("status", status?.rawValue)
        add("tag", tag.flatMap { $0.isEmpty ? nil : $0 })
        add("template", trimmedTemplate.isEmpty ? nil : trimmedTemplate)
        add("q", trimmedSearch.isEmpty ? nil : trimmedSearch)
        add("minPostability", minPostability.map { String(min(max($0, 0), 100)) })
        add("sensitive", sensitive ? "true" : nil)
        add("hasAttribution", hasAttribution ? "true" : nil)
        add("duplicates", duplicates ? "true" : nil)
        add("sort", effectiveSort.rawValue)
        add("cursor", cursor)
        add("limit", String(limit))
        return items
    }
}

/// Rules for "Create draft" from a library selection, mirroring the server
/// (`lib/posts/service.ts`) and the queue's meme picker: approved memes that
/// are not in a post, at most 10 panels, and a hard set only on its own.
enum DraftRules {
    static let maxPanels = 10

    enum Outcome: Equatable, Sendable {
        case ready([String])
        case blocked(String)
    }

    static func evaluate(_ selection: [Meme]) -> Outcome {
        guard !selection.isEmpty else { return .blocked("Select approved memes to create a draft.") }
        if selection.contains(where: { $0.status != MemeStatus.approved.rawValue }) {
            return .blocked("Only approved memes can go in a post.")
        }
        if selection.contains(where: { $0.postId != nil }) {
            return .blocked("Some selected memes are already in a post.")
        }
        if let set = selection.first(where: { $0.hardSet != nil })?.hardSet {
            guard selection.count == 1 else {
                return .blocked("A hard set must be posted on its own, with all panels in their saved order.")
            }
            guard set.count <= maxPanels else {
                return .blocked("A carousel fits up to 10 panels. Open the hard set to create a slideshow.")
            }
        }
        guard selection.count <= maxPanels else { return .blocked("A post holds up to 10 memes.") }
        // The cover ID stands for the whole hard set; the server expands it.
        return .ready(selection.map(\.id))
    }
}

extension JesterError {
    /// The library's wording for an error, with a friendlier line for
    /// rate limits and unavailability when the server sends no message.
    static func libraryMessage(for error: any Error) -> String {
        if case .rejected(let status, let code, _)? = error as? JesterError, code == nil {
            if status == 429 { return "Jester is handling too many requests. Try again in a moment." }
            if status == 503 { return "Jester is temporarily unavailable. Try again in a moment." }
        }
        return error.localizedDescription
    }
}
