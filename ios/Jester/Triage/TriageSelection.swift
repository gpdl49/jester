import Foundation

/// Focus and multi-selection over the visible candidates. A port of the web's
/// `components/triage/selection-reducer.ts`, kept free of UI for tests.
struct TriageSelection: Equatable, Sendable {
    private(set) var itemIDs: [String] = []
    /// -1 when there is nothing to focus.
    private(set) var focusedIndex = -1
    private(set) var selectedIDs: Set<String> = []
    private(set) var anchorIndex: Int?

    init(itemIDs: [String] = []) {
        self.itemIDs = itemIDs
        focusedIndex = itemIDs.isEmpty ? -1 : 0
    }

    var focusedID: String? { itemIDs.indices.contains(focusedIndex) ? itemIDs[focusedIndex] : nil }
    var isEmpty: Bool { selectedIDs.isEmpty }
    var count: Int { selectedIDs.count }
    /// Selected IDs in list order.
    var orderedSelection: [String] { itemIDs.filter(selectedIDs.contains) }
    var allSelected: Bool { !itemIDs.isEmpty && selectedIDs.count == itemIDs.count }

    func isSelected(_ id: String) -> Bool { selectedIDs.contains(id) }

    /// Replaces the items (after a load or removal), keeping surviving selections.
    mutating func setItems(_ ids: [String]) {
        let focused = focusedID
        itemIDs = ids
        if ids.isEmpty {
            focusedIndex = -1
        } else if let focused, let index = ids.firstIndex(of: focused) {
            focusedIndex = index
        } else if focusedIndex < 0 || focusedIndex >= ids.count {
            focusedIndex = focusedIndex >= ids.count ? ids.count - 1 : 0
        }
        let known = Set(ids)
        selectedIDs = selectedIDs.filter(known.contains)
        if let anchor = anchorIndex, anchor >= ids.count { anchorIndex = nil }
    }

    mutating func focus(_ index: Int) {
        guard !itemIDs.isEmpty else { return }
        focusedIndex = min(max(index, 0), itemIDs.count - 1)
    }

    mutating func focus(id: String) {
        if let index = itemIDs.firstIndex(of: id) { focusedIndex = index }
    }

    mutating func focusNext() { focus(focusedIndex + 1) }
    mutating func focusPrevious() { focus(max(focusedIndex - 1, 0)) }

    mutating func toggle(_ id: String) {
        let index = itemIDs.firstIndex(of: id)
        if selectedIDs.contains(id) { selectedIDs.remove(id) } else if index != nil { selectedIDs.insert(id) }
        if let index {
            anchorIndex = index
            focusedIndex = index
        }
    }

    /// Selects from the anchor (or focus) through `index`, like shift-click.
    mutating func selectRange(to index: Int) {
        guard !itemIDs.isEmpty else { return }
        let to = min(max(index, 0), itemIDs.count - 1)
        let from = anchorIndex.map { min($0, itemIDs.count - 1) } ?? max(focusedIndex, 0)
        for i in min(from, to)...max(from, to) { selectedIDs.insert(itemIDs[i]) }
        anchorIndex = to
        focusedIndex = to
    }

    mutating func selectRange(toID id: String) {
        if let index = itemIDs.firstIndex(of: id) { selectRange(to: index) }
    }

    mutating func selectAll() { selectedIDs = Set(itemIDs) }

    mutating func clear() {
        selectedIDs = []
        anchorIndex = nil
    }

    mutating func remove(_ ids: some Sequence<String>) {
        let removed = Set(ids)
        itemIDs.removeAll(where: removed.contains)
        selectedIDs.subtract(removed)
        if itemIDs.isEmpty {
            focusedIndex = -1
        } else if focusedIndex >= itemIDs.count {
            focusedIndex = itemIDs.count - 1
        }
        anchorIndex = nil
    }
}
