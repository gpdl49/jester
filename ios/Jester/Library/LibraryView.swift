import SwiftUI

/// The meme library: a filtered, searchable grid with infinite scroll, a
/// select mode for bulk actions and "Create Draft" (web `/memes`).
struct LibraryView: View {
    let workspace: Workspace
    @State private var store: LibraryStore

    @Environment(\.openRoute) private var openRoute
    @Environment(\.selectedRoute) private var selectedRoute
    @ScaledMetric(relativeTo: .body) private var cardWidth: CGFloat = 150

    @State private var showFilters = false
    @State private var confirming: BulkAction?
    @State private var tagAction: BulkAction?
    @State private var tagName = ""

    init(workspace: Workspace) {
        self.workspace = workspace
        _store = State(initialValue: LibraryStore(api: workspace.api))
    }

    /// Applies a status filter requested by a link (e.g. a Dashboard tile).
    private func applyRequest() {
        guard let status = workspace.libraryRequest else { return }
        workspace.libraryRequest = nil
        var filter = LibraryFilter()
        filter.status = status
        store.filter = filter
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                statusChips
                banners
                content
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
        .searchable(text: $store.filter.search, prompt: "Search memes")
        .toolbar { toolbar }
        .safeAreaInset(edge: .bottom) {
            if store.selecting { selectionBar }
        }
        .sheet(isPresented: $showFilters) {
            LibraryFilterSheet(store: store)
                .presentationDetents([.medium, .large])
        }
        .confirmationDialog(
            confirming?.confirmation(count: store.selection.count) ?? "",
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible,
            presenting: confirming
        ) { action in
            Button(action == .reject ? "Reject" : "Archive", role: .destructive) { run(action) }
            Button("Cancel", role: .cancel) {}
        }
        .alert(
            tagAction == .untag ? "Remove Tag" : "Add Tag",
            isPresented: Binding(get: { tagAction != nil }, set: { if !$0 { tagAction = nil } }),
            presenting: tagAction
        ) { action in
            TextField("Tag name", text: $tagName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(action == .untag ? "Remove" : "Add") { run(action, tag: tagName) }
                .disabled(tagName.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: { action in
            Text(action == .untag ? "Remove this tag from the selected memes." : "Tag the selected memes.")
        }
        .onAppear(perform: applyRequest)
        .onChange(of: workspace.libraryRequest) { applyRequest() }
        .task(id: store.filter) {
            let filter = store.filter
            guard store.loadedFilter != filter || !store.loaded else { return }
            // Debounce typing in search and template; chips and pickers apply at once.
            if let last = store.loadedFilter, last.search != filter.search || last.template != filter.template {
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            }
            await store.reload()
        }
        .task { await store.loadTags() }
        .refreshable {
            await store.reload()
            await store.loadTags()
        }
        .onChange(of: store.notice) { _, notice in
            if let notice { AccessibilityNotification.Announcement(notice).post() }
        }
    }

    // MARK: Filters

    private var statusChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach([MemeStatus?.none] + MemeStatus.allCases.map(Optional.some), id: \.self) { status in
                    let active = store.filter.status == status
                    Button { store.filter.status = status } label: {
                        Text(status.map { $0.rawValue.capitalized } ?? "Active")
                            .font(.subheadline.weight(active ? .semibold : .regular))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(active ? Color.accentColor.opacity(0.18) : Color(.secondarySystemFill), in: .capsule)
                            .foregroundStyle(active ? Color.accentColor : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityHint(status == nil ? "Shows everything except rejected and archived memes" : "")
                }
            }
            .padding(.vertical, 4)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Status")
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Menu {
                Picker("Sort", selection: $store.filter.sort) {
                    ForEach(LibrarySort.options(searching: !store.filter.trimmedSearch.isEmpty)) { sort in
                        Text(sort.title).tag(sort)
                    }
                }
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
            }
            .accessibilityValue(store.filter.effectiveSort.title)

            Button { showFilters = true } label: {
                Label("Filters", systemImage: store.filter.refinementCount > 0
                      ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }
            .accessibilityValue(store.filter.refinementCount > 0 ? "\(store.filter.refinementCount) active" : "None")

            Button(store.selecting ? "Done" : "Select") { store.selecting.toggle() }
                .disabled(store.working)
        }
    }

    // MARK: Content

    @ViewBuilder
    private var banners: some View {
        if let notice = store.notice {
            HStack {
                Label(notice, systemImage: "checkmark.circle").foregroundStyle(.green)
                Spacer()
                Button("Dismiss", systemImage: "xmark") { store.notice = nil }
                    .labelStyle(.iconOnly)
            }
            .font(.subheadline)
        }
        if let error = store.actionError, !store.selecting {
            HStack {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                Spacer()
                Button("Dismiss", systemImage: "xmark") { store.actionError = nil }
                    .labelStyle(.iconOnly)
            }
            .font(.subheadline)
        }
        if let error = store.listError, !store.memes.isEmpty {
            RetryRow(message: error) { await store.reload() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let error = store.listError, store.memes.isEmpty {
            RetryRow(message: error) { await store.reload() }
                .padding(.top)
        } else if !store.loaded {
            ProgressView("Loading memes")
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
        } else if store.isEmpty {
            ContentUnavailableView {
                Label("No Memes Found", systemImage: "photo.on.rectangle")
            } description: {
                Text("Try clearing your filters or uploading new memes.")
            } actions: {
                if store.filter.isFiltered {
                    Button("Clear Filters") { store.clearFilters() }
                }
            }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: cardWidth, maximum: cardWidth * 2), spacing: 12)],
                      spacing: 12) {
                ForEach(store.memes) { meme in card(meme) }
            }
            .opacity(store.loading ? 0.6 : 1)
            footer
        }
    }

    private func card(_ meme: Meme) -> some View {
        let selected = store.isSelected(meme.id)
        return Button {
            if store.selecting { store.toggle(meme) } else { openRoute(.meme(meme.id)) }
        } label: {
            LibraryCard(api: workspace.api, meme: meme, selecting: store.selecting, selected: selected,
                        highlighted: selectedRoute == .meme(meme.id))
        }
        .buttonStyle(.plain)
        .accessibilityHint(store.selecting ? (selected ? "Deselects" : "Selects") : "Opens the meme")
        .contextMenu {
            Button("Open", systemImage: "arrow.up.forward.square") { openRoute(.meme(meme.id)) }
            Button(selected ? "Deselect" : "Select", systemImage: selected ? "minus.circle" : "checkmark.circle") {
                if selected { store.toggle(meme) } else { store.beginSelection(with: meme) }
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        if let error = store.pageError {
            RetryRow(message: error) {
                if store.cursor == nil { await store.reload() } else { await store.loadMore() }
            }
        } else if store.cursor != nil {
            ProgressView("Loading more memes")
                .frame(maxWidth: .infinity)
                .padding()
                .task(id: store.cursor) { await store.loadMore() }
        }
    }

    // MARK: Selection

    private var selectionBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = store.actionError {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.red)
            } else if !store.selection.isEmpty, case .blocked(let reason) = store.draftOutcome {
                Text(reason).font(.footnote).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Text(store.selection.isEmpty ? "Select memes" : "\(store.selection.count) selected")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                if store.working {
                    ProgressView().accessibilityLabel("Working")
                }
                Menu {
                    ForEach(BulkAction.allCases) { action in
                        Button(action.title, systemImage: action.icon) { start(action) }
                    }
                    Divider()
                    Button("Deselect All", systemImage: "xmark.circle") { store.clearSelection() }
                } label: {
                    Label("Actions", systemImage: "ellipsis.circle")
                }
                .disabled(store.selection.isEmpty || store.working)
                Button {
                    createDraft()
                } label: {
                    Label("Create Draft", systemImage: "plus.rectangle.on.rectangle")
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.working || !isDraftReady)
            }
        }
        .padding()
        .background(.bar)
    }

    private var isDraftReady: Bool {
        if case .ready = store.draftOutcome { true } else { false }
    }

    private func start(_ action: BulkAction) {
        if action.needsConfirmation {
            confirming = action
        } else if action.needsTag {
            tagName = ""
            tagAction = action
        } else {
            run(action)
        }
    }

    private func run(_ action: BulkAction, tag: String? = nil) {
        Task { await store.perform(action, tag: tag) }
    }

    private func createDraft() {
        Task {
            if let draft = await store.createDraft(using: { try await workspace.createDraft(memeIDs: $0) }) {
                openRoute(.post(draft.id))
            }
        }
    }
}

#if DEBUG
#Preview("Library") {
    NavigationStack {
        LibraryView(workspace: Fixture.workspace()).navigationTitle("Library")
    }
}

#Preview("Library, iPad") {
    NavigationSplitView {
        List { Label("Library", systemImage: "photo.on.rectangle") }
    } content: {
        LibraryView(workspace: Fixture.workspace()).navigationTitle("Library")
            .environment(\.selectedRoute, .meme(Fixture.thirdMemeID))
    } detail: {
        ContentUnavailableView("Nothing Selected", systemImage: "sidebar.right")
    }
    .environment(\.horizontalSizeClass, .regular)
}

#Preview("Library, large text") {
    NavigationStack {
        LibraryView(workspace: Fixture.workspace()).navigationTitle("Library")
    }
    .environment(\.dynamicTypeSize, .accessibility2)
    .preferredColorScheme(.dark)
}
#endif
