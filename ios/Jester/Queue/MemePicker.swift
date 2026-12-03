import SwiftUI

struct MemePicker: View {
    let api: JesterAPI
    let initial: [Meme]
    let postID: String?
    let action: String
    let onConfirm: ([Meme]) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selected: [Meme] = []
    @State private var results: [Meme] = []
    @State private var cursor: String?
    @State private var search = ""
    @State private var loadedSearch = ""
    @State private var loading = false
    @State private var loaded = false
    @State private var saving = false
    @State private var listError: String?
    @State private var saveError: String?
    @State private var generation = 0

    var body: some View {
        NavigationStack {
            List {
                if let listError {
                    RetryRow(message: listError) { await load(reset: true, query: search) }
                }
                if let saveError {
                    Label(saveError, systemImage: "exclamationmark.circle")
                }
                if !selected.isEmpty {
                    Section("Selected · \(selected.count) of 10") {
                        ForEach(selected) { meme in
                            Button {
                                toggle(meme)
                            } label: {
                                HStack {
                                    Text(meme.title)
                                    Spacer()
                                    Image(systemName: "minus.circle")
                                }
                            }
                            .accessibilityLabel("Remove \(meme.title)")
                        }
                    }
                }
                Section("Approved memes") {
                    if loaded && loadedSearch == search && results.isEmpty && listError == nil {
                        Text("No approved memes found.").foregroundStyle(.secondary)
                    }
                    ForEach(loadedSearch == search ? results : []) { meme in
                        let isSelected = selected.contains { $0.id == meme.id }
                        Button { toggle(meme) } label: {
                            HStack {
                                Thumbnail(api: api, path: meme.renditionsReady ? meme.thumbUrl : nil, size: 80)
                                VStack(alignment: .leading) {
                                    Text(meme.title).lineLimit(3)
                                    if let count = meme.hardSet?.count {
                                        Text("Hard set · \(count) panels").font(.caption)
                                    }
                                    if !meme.canSelect(for: postID) {
                                        Text("Already in a post").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!isSelected && !canAdd(meme))
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                    if loading || loadedSearch != search {
                        ProgressView("Loading memes")
                    } else if cursor != nil {
                        Button("Load More") { Task { await load(reset: false, query: search) } }
                    }
                }
            }
            .disabled(saving)
            .navigationTitle("Choose Memes")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "Search approved memes")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView().accessibilityLabel(action)
                    } else {
                        Button(action) { Task { await confirm() } }
                            .disabled(selected.isEmpty || selected.contains { !isAvailable($0) })
                    }
                }
            }
            .task { selected = initial }
            .task(id: search) {
                let query = search
                if !query.isEmpty {
                    do { try await Task.sleep(for: .milliseconds(250)) }
                    catch { return }
                }
                await load(reset: true, query: query)
            }
            .refreshable { await load(reset: true, query: search) }
        }
        .interactiveDismissDisabled(saving)
    }

    private func isAvailable(_ meme: Meme) -> Bool {
        (results.first { $0.id == meme.id } ?? meme).canSelect(for: postID)
    }

    private func canAdd(_ meme: Meme) -> Bool {
        guard meme.canSelect(for: postID), selected.count < 10,
              !selected.contains(where: { $0.hardSet != nil }) else { return false }
        // A new draft can hold a hard set as a carousel (up to 10 panels) or
        // a slideshow Reel (up to 20).
        if let set = meme.hardSet { return postID == nil && selected.isEmpty && set.count <= SlideshowOptions.maxPanels }
        return true
    }

    private func toggle(_ meme: Meme) {
        saveError = nil
        if let index = selected.firstIndex(where: { $0.id == meme.id }) { selected.remove(at: index) }
        else if canAdd(meme) { selected.append(meme) }
    }

    private func confirm() async {
        guard !saving, !selected.isEmpty, selected.allSatisfy(isAvailable) else { return }
        saving = true
        defer { saving = false }
        saveError = nil
        do {
            try await onConfirm(selected)
            dismiss()
        } catch {
            guard !Task.isCancelled else { return }
            saveError = error.localizedDescription
            if let error = error as? JesterError, error.requiresRefresh {
                await load(reset: true, query: search)
            }
        }
    }

    private func load(reset: Bool, query: String) async {
        guard reset || (!loading && cursor != nil) else { return }
        generation += 1
        let request = generation
        if reset {
            loadedSearch = query
            results = []
            cursor = nil
            loaded = false
        }
        loading = true
        listError = nil
        defer {
            if request == generation { loading = false }
        }
        do {
            let page = try await api.approvedMemes(cursor: cursor, search: query)
            try Task.checkCancellation()
            guard request == generation, query == search else { return }
            var seen = Set(results.map(\.id))
            results += page.items.filter { seen.insert($0.id).inserted }
            let prior = cursor
            cursor = page.nextCursor
            if cursor != nil, cursor == prior { cursor = nil; throw JesterError.invalidResponse }
            loaded = true
        } catch {
            guard !Task.isCancelled, request == generation, query == search else { return }
            listError = error.localizedDescription
        }
    }
}
