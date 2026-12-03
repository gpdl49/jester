import Foundation
import Observation

/// State for the Library page: the filtered meme list with cursor paging,
/// tags for the filter, and the bulk selection.
@MainActor
@Observable
final class LibraryStore {
    let api: JesterAPI

    var filter = LibraryFilter() {
        didSet {
            // Relevance needs a search query; drop it when the search is cleared.
            if filter.sort == .relevance, filter.trimmedSearch.isEmpty { filter.sort = .newest }
        }
    }
    private(set) var memes: [Meme] = []
    private(set) var cursor: String?
    private(set) var loading = false
    private(set) var loadingMore = false
    /// True once the current filter's first page arrived.
    private(set) var loaded = false
    private(set) var listError: String?
    private(set) var pageError: String?

    private(set) var tags: [TagCount] = []
    private(set) var tagsError: String?

    var selecting = false {
        didSet { if !selecting { selection = [] } }
    }
    /// Selected memes in the order they were picked (the draft keeps this order).
    private(set) var selection: [Meme] = []
    private(set) var working = false
    var actionError: String?
    var notice: String?

    /// The filter the visible `memes` belong to.
    private(set) var loadedFilter: LibraryFilter?
    private var generation = 0

    static let maxSelection = 500

    init(api: JesterAPI) {
        self.api = api
    }

    // MARK: Loading

    /// Reloads the first page for the current filter. Stale responses are dropped.
    func reload() async {
        generation += 1
        let request = generation
        let filter = filter
        loading = true
        loadingMore = false
        listError = nil
        pageError = nil
        defer {
            if request == generation { loading = false }
        }
        do {
            let page = try await api.memes(filter: filter)
            try Task.checkCancellation()
            guard request == generation else { return }
            memes = Self.unique(page.items)
            cursor = page.nextCursor
            loadedFilter = filter
            loaded = true
            refreshSelection(from: memes)
        } catch {
            guard !Task.isCancelled, request == generation else { return }
            listError = JesterError.libraryMessage(for: error)
        }
    }

    /// Loads the next page, if any. Called by the infinite-scroll sentinel.
    func loadMore() async {
        guard let current = cursor, !loading, !loadingMore, loadedFilter == filter else { return }
        let request = generation
        let filter = filter
        loadingMore = true
        pageError = nil
        defer {
            if request == generation { loadingMore = false }
        }
        do {
            let page = try await api.memes(filter: filter, cursor: current)
            try Task.checkCancellation()
            guard request == generation, cursor == current else { return }
            var seen = Set(memes.map(\.id))
            let fresh = page.items.filter { seen.insert($0.id).inserted }
            memes += fresh
            refreshSelection(from: fresh)
            // A repeated cursor would loop forever.
            guard page.nextCursor != current else {
                cursor = nil
                throw JesterError.invalidResponse
            }
            cursor = page.nextCursor
        } catch {
            guard !Task.isCancelled, request == generation else { return }
            pageError = JesterError.libraryMessage(for: error)
        }
    }

    func loadTags() async {
        do {
            let tags = try await api.tagCounts()
            try Task.checkCancellation()
            self.tags = tags.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
            tagsError = nil
        } catch {
            guard !Task.isCancelled else { return }
            tagsError = JesterError.libraryMessage(for: error)
        }
    }

    var isEmpty: Bool { loaded && memes.isEmpty && listError == nil }

    func clearFilters() { filter = LibraryFilter() }

    // MARK: Selection

    func isSelected(_ id: String) -> Bool { selection.contains { $0.id == id } }

    func toggle(_ meme: Meme) {
        actionError = nil
        notice = nil
        if let index = selection.firstIndex(where: { $0.id == meme.id }) {
            selection.remove(at: index)
        } else if selection.count < Self.maxSelection {
            selection.append(meme)
        } else {
            actionError = "Select at most \(Self.maxSelection) memes at a time."
        }
    }

    /// Enters select mode with one meme already picked (long-press "Select").
    func beginSelection(with meme: Meme) {
        selecting = true
        if !isSelected(meme.id) { toggle(meme) }
    }

    func clearSelection() { selection = [] }

    var draftOutcome: DraftRules.Outcome { DraftRules.evaluate(selection) }

    /// Keep selected entries current when fresh copies load (status, post).
    private func refreshSelection(from loaded: [Meme]) {
        guard !selection.isEmpty else { return }
        let fresh = Dictionary(loaded.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        selection = selection.map { fresh[$0.id] ?? $0 }
    }

    // MARK: Actions

    /// Runs a bulk action on the selection. Returns true on success, then
    /// clears the selection and reloads, as the web bulk bar does.
    @discardableResult
    func perform(_ action: BulkAction, tag: String? = nil) async -> Bool {
        guard !working, !selection.isEmpty else { return false }
        working = true
        actionError = nil
        notice = nil
        defer { working = false }
        do {
            let result = try await api.bulkMemes(ids: selection.map(\.id), action: action, tag: tag)
            notice = action.summary(updated: result.updated)
            selection = []
            await reload()
            if action.needsTag { await loadTags() }
            return true
        } catch {
            guard !Task.isCancelled else { return false }
            actionError = JesterError.libraryMessage(for: error)
            if (error as? JesterError)?.requiresRefresh == true { await reload() }
            return false
        }
    }

    /// Creates a draft from the selection in selection order. Returns the
    /// draft so the view can open it; nil when blocked or failed.
    func createDraft(using create: (_ memeIDs: [String]) async throws -> Post) async -> Post? {
        guard !working else { return nil }
        actionError = nil
        notice = nil
        let ids: [String]
        switch draftOutcome {
        case .blocked(let reason):
            actionError = reason
            return nil
        case .ready(let ready): ids = ready
        }
        working = true
        defer { working = false }
        do {
            let draft = try await create(ids)
            selecting = false
            await reload()
            return draft
        } catch {
            guard !Task.isCancelled else { return nil }
            actionError = JesterError.libraryMessage(for: error)
            if (error as? JesterError)?.requiresRefresh == true { await reload() }
            return nil
        }
    }

    private static func unique(_ items: [Meme]) -> [Meme] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }
    }
}
