import Foundation
import Observation

/// State for the triage review page. Decisions are held for an undo window
/// (five seconds, like the web) and only then sent to the server; the API has
/// no undo, so "Undo" simply never sends them.
@MainActor
@Observable
final class TriageStore {
    struct PendingDecision: Equatable, Sendable {
        let candidate: TriageCandidate
        let decision: TriageDecision
    }

    let api: JesterAPI
    /// Mirrors `workspace.isAdmin`; admin actions are hidden and refused otherwise.
    var isAdmin: Bool
    let pageSize: Int
    let undoSeconds: Int
    private let tick: Duration

    private(set) var status = TriageStatus.scored
    private(set) var minProbability: Double?

    private(set) var items: [TriageCandidate] = []
    private(set) var nextCursor: String?
    private(set) var loading = false
    private(set) var loadingMore = false
    private(set) var loaded = false
    /// The first page failed to load.
    private(set) var loadError: String?
    /// A later page failed to load; the footer offers a retry.
    private(set) var loadMoreError: String?
    /// A mutation failed (decisions, accept-above, reset).
    var actionError: String?
    /// A short confirmation, such as "Accepted 12 candidates."
    var notice: String?
    private(set) var working = false

    private(set) var pending: [PendingDecision] = []
    private(set) var inFlight: Set<String> = []
    private(set) var secondsRemaining = 0

    private(set) var selection = TriageSelection()
    var selecting = false
    /// The candidate open in the full-screen viewer, by ID so reloads can't swap it.
    var viewedID: String?

    private var generation = 0
    private var undoTask: Task<Void, Never>?

    init(api: JesterAPI, isAdmin: Bool = false, pageSize: Int = 50, undoSeconds: Int = 5, tick: Duration = .seconds(1)) {
        self.api = api
        self.isAdmin = isAdmin
        self.pageSize = pageSize
        self.undoSeconds = undoSeconds
        self.tick = tick
    }

    // MARK: Derived state

    var visible: [TriageCandidate] {
        let hidden = hiddenIDs
        return items.filter { !hidden.contains($0.id) }
    }

    private var hiddenIDs: Set<String> { inFlight.union(pending.map(\.candidate.id)) }
    var canDecide: Bool { status.isDecidable }
    var hasMore: Bool { nextCursor != nil }
    var canAcceptAbove: Bool { isAdmin && status == .scored }
    var canReset: Bool { isAdmin && !status.isDecidable }

    var viewed: TriageCandidate? { viewedID.flatMap { id in visible.first { $0.id == id } } }
    var viewedIndex: Int? { viewedID.flatMap { id in visible.firstIndex { $0.id == id } } }

    var emptyMessage: String {
        status == .scored
            ? "All caught up. New candidates from Immich scans appear here."
            : "No candidates with the status \u{201C}\(status.title)\u{201D}."
    }

    // MARK: Loading

    func setStatus(_ status: TriageStatus) async { await apply(status: status, minProbability: minProbability) }
    func setMinProbability(_ value: Double?) async { await apply(status: status, minProbability: value) }

    private func apply(status nextStatus: TriageStatus, minProbability nextMin: Double?) async {
        guard nextStatus != status || nextMin != minProbability else { return }
        // Switching filters applies what the user already decided.
        await flush()
        self.status = nextStatus
        self.minProbability = nextMin
        items = []
        nextCursor = nil
        loaded = false
        viewedID = nil
        selection = TriageSelection()
        await reload()
    }

    func reload() async {
        generation += 1
        let current = generation
        loading = true
        loadError = nil
        loadMoreError = nil
        defer { if current == generation { loading = false } }
        do {
            let page = try await api.triage(status: status, minProbability: minProbability, limit: pageSize)
            try Task.checkCancellation()
            guard current == generation else { return }
            items = Self.unique(page.items)
            nextCursor = page.nextCursor
            loaded = true
            syncSelection()
        } catch {
            guard !Task.isCancelled, current == generation else { return }
            loadError = Self.describe(error)
        }
    }

    func loadMore() async {
        guard let cursor = nextCursor, !loading, !loadingMore else { return }
        let current = generation
        loadingMore = true
        loadMoreError = nil
        defer { if current == generation { loadingMore = false } }
        do {
            let page = try await api.triage(status: status, minProbability: minProbability, cursor: cursor, limit: pageSize)
            try Task.checkCancellation()
            guard current == generation else { return }
            let known = Set(items.map(\.id))
            items += Self.unique(page.items).filter { !known.contains($0.id) }
            // A cursor that does not move would loop forever.
            nextCursor = page.nextCursor == cursor ? nil : page.nextCursor
            syncSelection()
        } catch {
            guard !Task.isCancelled, current == generation else { return }
            loadMoreError = Self.describe(error)
        }
    }

    /// Loads more when `id` is near the end of the visible list.
    func loadMoreIfNeeded(near id: String) async {
        guard hasMore, loadMoreError == nil, let index = visible.firstIndex(where: { $0.id == id }),
              index >= visible.count - 6 else { return }
        await loadMore()
    }

    private static func unique(_ items: [TriageCandidate]) -> [TriageCandidate] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }
    }

    private func syncSelection() {
        selection.setItems(visible.map(\.id))
        if let viewedID, !visible.contains(where: { $0.id == viewedID }) { self.viewedID = nil }
    }

    // MARK: Decisions

    /// Hides the candidates and starts (or restarts) the undo countdown.
    func decide(_ ids: [String], _ decision: TriageDecision) {
        guard canDecide else { return }
        let wanted = Set(ids)
        let added = visible.filter { wanted.contains($0.id) }.map { PendingDecision(candidate: $0, decision: decision) }
        guard !added.isEmpty else { return }
        pending += added
        selection.remove(added.map(\.candidate.id))
        startCountdown()
    }

    /// Accept/reject the selection, or the focused candidate when nothing is selected.
    func decideSelectionOrFocus(_ decision: TriageDecision) {
        if !selection.isEmpty {
            decide(selection.orderedSelection, decision)
        } else if let id = selection.focusedID {
            decide([id], decision)
        }
    }

    /// Accept/reject the explicit selection only (the selection bar).
    func decideSelected(_ decision: TriageDecision) {
        guard !selection.isEmpty else { return }
        decide(selection.orderedSelection, decision)
    }

    /// Decides the candidate in the viewer and shows the next one.
    func decideViewed(_ decision: TriageDecision) {
        guard canDecide, let index = viewedIndex else { return }
        let list = visible
        let id = list[index].id
        viewedID = list.indices.contains(index + 1) ? list[index + 1].id : (index > 0 ? list[index - 1].id : nil)
        decide([id], decision)
    }

    func undo() {
        undoTask?.cancel()
        undoTask = nil
        guard let last = pending.last else { return }
        if viewedID != nil { viewedID = last.candidate.id }
        pending = []
        secondsRemaining = 0
        syncSelection()
    }

    /// Sends the pending decisions now ("Apply now", leaving the page, changing filters).
    func flush() async {
        undoTask?.cancel()
        undoTask = nil
        secondsRemaining = 0
        let batch = pending
        guard !batch.isEmpty else { return }
        pending = []
        let ids = batch.map(\.candidate.id)
        inFlight.formUnion(ids)
        defer {
            inFlight.subtract(ids)
            syncSelection()
        }
        do {
            let result = try await api.decideTriage(batch.map {
                TriageDecisionItem(immichAssetId: $0.candidate.id, decision: $0.decision)
            })
            let decided = Set(ids)
            items.removeAll { decided.contains($0.id) }
            if result.accepted + result.rejected < batch.count {
                // Someone else decided some of these first; show the server's view.
                notice = Self.summary(result) + " Some candidates were already decided."
                await reload()
            }
        } catch {
            actionError = Self.describe(error)
            // Earlier chunks may have been applied before the failure.
            await reload()
        }
    }

    private func startCountdown() {
        undoTask?.cancel()
        secondsRemaining = undoSeconds
        let tick = tick
        undoTask = Task { [weak self] in
            while true {
                do { try await Task.sleep(for: tick) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.secondsRemaining -= 1
                if self.secondsRemaining <= 0 { break }
            }
            guard let self, !Task.isCancelled else { return }
            self.undoTask = nil
            await self.flush()
        }
    }

    // MARK: Selection

    func toggle(_ id: String) {
        selection.toggle(id)
        if !selection.isEmpty { selecting = true }
    }

    func selectRange(through id: String) {
        selection.selectRange(toID: id)
        selecting = true
    }

    func selectAll() {
        selection.selectAll()
        selecting = true
    }

    func clearSelection() { selection.clear() }

    func endSelecting() {
        selecting = false
        selection.clear()
    }

    func focus(_ id: String) { selection.focus(id: id) }

    /// `j`/`k`: moves the viewer when open, otherwise the grid focus.
    func move(by offset: Int) {
        if let index = viewedIndex {
            let list = visible
            let next = index + offset
            if list.indices.contains(next) {
                viewedID = list[next].id
                selection.focus(id: list[next].id)
            }
            if next >= list.count - 5 { Task { await loadMore() } }
        } else if offset > 0 {
            selection.focusNext()
        } else {
            selection.focusPrevious()
        }
    }

    func view(_ id: String?) {
        viewedID = id
        if let id { selection.focus(id: id) }
    }

    // MARK: Admin

    /// Admin: accepts every scored candidate at or above `threshold`.
    @discardableResult
    func acceptAbove(_ threshold: Double) async -> Bool {
        guard canAcceptAbove, !working else { return false }
        await flush()
        working = true
        defer { working = false }
        do {
            let result = try await api.acceptTriage(above: threshold)
            notice = "Accepted \(result.accepted) candidate\(result.accepted == 1 ? "" : "s") at or above \(Self.percent(threshold))."
            await reload()
            return true
        } catch {
            actionError = Self.describe(error)
            if (error as? JesterError)?.requiresRefresh == true { await reload() }
            return false
        }
    }

    /// Admin: returns a decided or failed candidate to review.
    @discardableResult
    func reset(_ id: String) async -> Bool {
        guard isAdmin, !working else { return false }
        working = true
        defer { working = false }
        do {
            let updated = try await api.resetTriage(id)
            if updated.triageStatusRaw == status.rawValue {
                if let index = items.firstIndex(where: { $0.id == id }) { items[index] = updated }
            } else {
                items.removeAll { $0.id == id }
            }
            syncSelection()
            notice = "Returned \(updated.originalFileName) to \(updated.triageStatus == .pending ? "pending" : "review")."
            return true
        } catch {
            actionError = Self.describe(error)
            if (error as? JesterError)?.requiresRefresh == true { await reload() }
            return false
        }
    }

    // MARK: Text

    static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

    static func summary(_ result: TriageDecisionsResult) -> String {
        switch (result.accepted, result.rejected) {
        case (0, 0): "No candidates changed."
        case (let accepted, 0): "Accepted \(accepted)."
        case (0, let rejected): "Rejected \(rejected)."
        case (let accepted, let rejected): "Accepted \(accepted) and rejected \(rejected)."
        }
    }

    static func describe(_ error: any Error) -> String {
        if case .rejected(503, _, let message) = error as? JesterError {
            return "Unavailable: \(message)"
        }
        return error.localizedDescription
    }
}
