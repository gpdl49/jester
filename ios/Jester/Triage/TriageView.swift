import SwiftUI

/// The review queue: candidates from Immich scored by the triage model.
struct TriageView: View {
    let workspace: Workspace
    @State private var store: TriageStore
    @Environment(\.horizontalSizeClass) private var size
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var acceptThreshold: Double?
    @State private var keyboardFocus = false

    static let thresholds: [Double] = [0.95, 0.9, 0.85, 0.8, 0.75, 0.7, 0.6, 0.5]
    static let minimums: [Double] = [0.5, 0.7, 0.8, 0.9, 0.95]

    init(workspace: Workspace) {
        self.workspace = workspace
        _store = State(initialValue: TriageStore(api: workspace.api, isAdmin: workspace.isAdmin))
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    header
                    banners
                    content
                    footer
                }
                .padding()
            }
            .onChange(of: store.selection.focusedID) { _, id in
                guard keyboardFocus, let id else { return }
                withAnimation { proxy.scrollTo(id) }
            }
        }
        .safeAreaInset(edge: .bottom) { bottomBar }
        .toolbar { toolbar }
        .refreshable {
            await store.flush()
            await store.reload()
        }
        .task { if !store.loaded { await store.reload() } }
        .onChange(of: workspace.isAdmin, initial: true) { _, admin in store.isAdmin = admin }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { Task { await store.flush() } }
        }
        .onDisappear {
            // The full-screen viewer covers the page without leaving it.
            if store.viewedID == nil { Task { await store.flush() } }
        }
        .fullScreenCover(isPresented: Binding(get: { store.viewedID != nil }, set: { if !$0 { store.view(nil) } })) {
            TriageViewer(store: store)
        }
        .confirmationDialog(
            acceptThreshold.map { "Accept all candidates with score ≥ \(TriageStore.percent($0))?" } ?? "",
            isPresented: Binding(get: { acceptThreshold != nil }, set: { if !$0 { acceptThreshold = nil } }),
            titleVisibility: .visible,
            presenting: acceptThreshold
        ) { threshold in
            Button("Accept All ≥ \(TriageStore.percent(threshold))") { Task { await store.acceptAbove(threshold) } }
        } message: { threshold in
            Text("This accepts every candidate scored at or above \(TriageStore.percent(threshold)), including ones not loaded yet, and queues them for import.")
        }
        .background { if store.viewedID == nil { TriageKeyCommands(commands: gridCommands) } }
    }

    // MARK: Header

    @ViewBuilder
    private var header: some View {
        if size == .regular {
            Picker("Status", selection: statusBinding) {
                ForEach(TriageStatus.filters) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
        }
        HStack(spacing: 8) {
            if size != .regular { Text(store.status.title).font(.headline) }
            if let minimum = store.minProbability {
                Text("Score ≥ \(TriageStore.percent(minimum))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if store.loading && store.loaded { ProgressView() }
        }
    }

    private var statusBinding: Binding<TriageStatus> {
        Binding(get: { store.status }, set: { status in Task { await store.setStatus(status) } })
    }

    private var minimumBinding: Binding<Double?> {
        Binding(get: { store.minProbability }, set: { value in Task { await store.setMinProbability(value) } })
    }

    @ViewBuilder
    private var banners: some View {
        if let error = store.actionError {
            TriageBanner(message: error, systemImage: "exclamationmark.triangle.fill", tint: .red) { store.actionError = nil }
        }
        if let notice = store.notice {
            TriageBanner(message: notice, systemImage: "checkmark.circle.fill", tint: .green) { store.notice = nil }
                .task(id: notice) {
                    try? await Task.sleep(for: .seconds(5))
                    if store.notice == notice { store.notice = nil }
                }
        }
    }

    // MARK: Grid

    @ViewBuilder
    private var content: some View {
        if let error = store.loadError {
            RetryRow(message: error) { await store.reload() }
        } else if !store.loaded && store.loading {
            ProgressView("Loading candidates").frame(maxWidth: .infinity).padding(.vertical, 40)
        } else if store.loaded && store.visible.isEmpty && !store.hasMore {
            ContentUnavailableView("No Candidates", systemImage: "tray", description: Text(store.emptyMessage))
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: columnWidth), spacing: 12, alignment: .top)], spacing: 12) {
                ForEach(store.visible) { candidate in
                    TriageCard(store: store, candidate: candidate,
                               focused: keyboardFocus && store.selection.focusedID == candidate.id)
                        .id(candidate.id)
                }
            }
        }
    }

    private var columnWidth: CGFloat {
        if typeSize.isAccessibilitySize { return 280 }
        return size == .regular ? 220 : 150
    }

    @ViewBuilder
    private var footer: some View {
        if let error = store.loadMoreError {
            RetryRow(message: error) { await store.loadMore() }
        } else if store.hasMore {
            ProgressView("Loading more")
                .frame(maxWidth: .infinity)
                .padding(.vertical)
                .task(id: store.nextCursor) { await store.loadMore() }
        }
    }

    // MARK: Bars

    @ViewBuilder
    private var bottomBar: some View {
        VStack(spacing: 8) {
            if !store.pending.isEmpty {
                TriageUndoBanner(store: store)
            }
            if store.selecting && store.canDecide {
                HStack(spacing: 12) {
                    Text("\(store.selection.count) selected")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                    Spacer()
                    Button("Reject", systemImage: "xmark.circle", role: .destructive) { store.decideSelected(.reject) }
                        .buttonStyle(.bordered)
                    Button("Accept", systemImage: "checkmark.circle") { store.decideSelected(.accept) }
                        .buttonStyle(.borderedProminent)
                }
                .disabled(store.selection.isEmpty)
                .padding(12)
                .background(.regularMaterial, in: .rect(cornerRadius: 14))
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
        .animation(.default, value: store.pending.isEmpty)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if store.selecting {
                Button(store.selection.allSelected ? "Deselect All" : "Select All") {
                    store.selection.allSelected ? store.clearSelection() : store.selectAll()
                }
                Button("Done") { store.endSelecting() }.bold()
            } else {
                Menu {
                    if size != .regular {
                        Picker("Status", selection: statusBinding) {
                            ForEach(TriageStatus.filters) { Text($0.title).tag($0) }
                        }
                    }
                    Picker("Minimum Score", selection: minimumBinding) {
                        Text("Any Score").tag(Double?.none)
                        ForEach(Self.minimums, id: \.self) { Text("≥ \(TriageStore.percent($0))").tag(Double?.some($0)) }
                    }
                    if store.canAcceptAbove {
                        Section("Admin") {
                            Menu("Accept All Above…", systemImage: "checkmark.seal") {
                                ForEach(Self.thresholds, id: \.self) { threshold in
                                    Button("≥ \(TriageStore.percent(threshold))") { acceptThreshold = threshold }
                                }
                            }
                            .disabled(store.working)
                        }
                    }
                } label: {
                    Label("Filter", systemImage: "line.3.horizontal.decrease.circle")
                }
                if store.canDecide {
                    Button("Select") { store.selecting = true }
                        .disabled(store.visible.isEmpty)
                }
            }
        }
    }

    // MARK: Keyboard (iPad)

    private var gridCommands: [TriageKeyCommand] {
        func run(_ action: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
            { keyboardFocus = true; action() }
        }
        return [
            .init("Accept", "a", action: run { store.decideSelectionOrFocus(.accept) }),
            .init("Accept Selected", "a", modifiers: .shift, action: run { store.decideSelectionOrFocus(.accept) }),
            .init("Reject", "r", action: run { store.decideSelectionOrFocus(.reject) }),
            .init("Reject Selected", "r", modifiers: .shift, action: run { store.decideSelectionOrFocus(.reject) }),
            .init("Next", "j", action: run { store.move(by: 1) }),
            .init("Previous", "k", action: run { store.move(by: -1) }),
            .init("Next", .rightArrow, action: run { store.move(by: 1) }),
            .init("Previous", .leftArrow, action: run { store.move(by: -1) }),
            .init("Toggle Selection", "x", action: run { if let id = store.selection.focusedID { store.toggle(id) } }),
            .init("Extend Selection", .rightArrow, modifiers: .shift, action: run {
                store.move(by: 1)
                if let id = store.selection.focusedID { store.selectRange(through: id) }
            }),
            .init("Extend Selection Back", .leftArrow, modifiers: .shift, action: run {
                store.move(by: -1)
                if let id = store.selection.focusedID { store.selectRange(through: id) }
            }),
            .init("View", "v", action: run { store.view(store.selection.focusedID) }),
            .init("View", .space, action: run { store.view(store.selection.focusedID) }),
            .init("Select All", "a", modifiers: .command, action: run { store.selectAll() }),
            .init("Undo", "z", modifiers: .command, action: run { store.undo() }),
            .init("Clear Selection", .escape, action: run { store.endSelecting() })
        ]
    }
}

// MARK: - Card

struct TriageCard: View {
    let store: TriageStore
    let candidate: TriageCandidate
    var focused = false

    private var selected: Bool { store.selection.isSelected(candidate.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { RemoteImage(api: store.api, path: candidate.previewUrl, contentMode: .fill) }
                .clipped()
                .overlay(alignment: .topTrailing) { TriageProbabilityBadge(candidate: candidate).padding(6) }
                .overlay(alignment: .topLeading) {
                    if store.selecting {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(Color.white, selected ? Color.accentColor : Color.black.opacity(0.35))
                            .padding(6)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: activate)

            VStack(alignment: .leading, spacing: 4) {
                Text(candidate.originalFileName)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack {
                    Text(candidate.fileCreatedAt?.formatted(date: .abbreviated, time: .omitted) ?? "Unknown date")
                    Spacer()
                    if let kind = candidate.triageResult?.kindTitle { Text(kind) }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                Text(candidate.reasonText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(3, reservesSpace: true)
                actions.padding(.top, 2)
            }
            .padding(8)
        }
        .background(.background.secondary, in: .rect(cornerRadius: 12))
        .clipShape(.rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(selected ? Color.accentColor : focused ? Color.accentColor.opacity(0.7) : Color.secondary.opacity(0.2),
                              lineWidth: selected || focused ? 3 : 1)
        }
        .contextMenu { menu }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(store.selecting ? "Toggles selection." : "Opens the full image.")
        .accessibilityAction(.default, activate)
        .accessibilityActions { accessibilityActions }
    }

    private var accessibilityLabel: String {
        var parts = [candidate.originalFileName]
        parts.append(candidate.percent.map { "\($0) meme probability" } ?? "Not scored")
        parts.append(candidate.reasonText)
        return parts.joined(separator: ", ")
    }

    private func activate() {
        if store.selecting { store.toggle(candidate.id) } else { store.view(candidate.id) }
    }

    @ViewBuilder
    private var actions: some View {
        if store.canDecide && !store.selecting {
            HStack(spacing: 6) {
                Button { store.decide([candidate.id], .reject) } label: {
                    Label("Reject", systemImage: "xmark").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.red)
                Button { store.decide([candidate.id], .accept) } label: {
                    Label("Accept", systemImage: "checkmark").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .labelStyle(.titleAndIcon)
            .font(.caption.weight(.semibold))
            .controlSize(.small)
        } else if store.canReset {
            Button { Task { await store.reset(candidate.id) } } label: {
                Label("Reset", systemImage: "arrow.uturn.backward").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .font(.caption.weight(.semibold))
            .controlSize(.small)
            .disabled(store.working)
        }
    }

    @ViewBuilder
    private var menu: some View {
        if store.canDecide {
            Button("Accept", systemImage: "checkmark.circle") { store.decide([candidate.id], .accept) }
            Button("Reject", systemImage: "xmark.circle", role: .destructive) { store.decide([candidate.id], .reject) }
        }
        Button("View", systemImage: "arrow.up.left.and.arrow.down.right") { store.view(candidate.id) }
        if store.canDecide {
            Divider()
            Button(selected ? "Deselect" : "Select", systemImage: selected ? "circle" : "checkmark.circle") {
                store.toggle(candidate.id)
            }
            if !store.selection.isEmpty {
                Button("Select Through Here", systemImage: "arrow.down.to.line") { store.selectRange(through: candidate.id) }
            }
        }
        if store.canReset {
            Divider()
            Button("Reset", systemImage: "arrow.uturn.backward") { Task { await store.reset(candidate.id) } }
        }
    }

    @ViewBuilder
    private var accessibilityActions: some View {
        if store.canDecide {
            Button("Accept") { store.decide([candidate.id], .accept) }
            Button("Reject") { store.decide([candidate.id], .reject) }
            Button(selected ? "Deselect" : "Select") { store.toggle(candidate.id) }
        }
        Button("View Full Image") { store.view(candidate.id) }
        if store.canReset {
            Button("Reset") { Task { await store.reset(candidate.id) } }
        }
    }
}

struct TriageProbabilityBadge: View {
    let candidate: TriageCandidate

    var body: some View {
        if let percent = candidate.percent, let probability = candidate.memeProbability {
            let tint: Color = probability >= 0.8 ? .green : probability >= 0.5 ? .orange : .red
            Text(percent)
                .font(.caption.weight(.bold))
                .monospacedDigit()
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .foregroundStyle(.white)
                .background(tint.gradient, in: .rect(cornerRadius: 6))
                .accessibilityLabel("\(percent) meme probability")
        }
    }
}

// MARK: - Banners

struct TriageBanner: View {
    let message: String
    let systemImage: String
    let tint: Color
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: systemImage).foregroundStyle(tint).accessibilityHidden(true)
            Text(message).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
            Button("Dismiss", systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(tint.opacity(0.12), in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}

/// "Decided N candidates (5s) · Undo · Apply now", like the web undo banner.
struct TriageUndoBanner: View {
    let store: TriageStore
    var inline = false

    var body: some View {
        let count = store.pending.count
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Decided \(count) candidate\(count == 1 ? "" : "s")").font(.subheadline.weight(.semibold))
                Text("Sending in \(store.secondsRemaining)s").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            Button("Undo", systemImage: "arrow.uturn.backward") { store.undo() }
                .buttonStyle(.bordered)
            Button("Apply Now") { Task { await store.flush() } }
                .buttonStyle(.borderless)
        }
        .padding(12)
        .background(inline ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.regularMaterial), in: .rect(cornerRadius: 14))
        .shadow(color: .black.opacity(inline ? 0 : 0.15), radius: 8, y: 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Decided \(count) candidates, sending in \(store.secondsRemaining) seconds")
    }
}

// MARK: - Keyboard

struct TriageKeyCommand {
    let title: String
    let key: KeyEquivalent
    let modifiers: EventModifiers
    let action: @MainActor () -> Void

    init(_ title: String, _ key: KeyEquivalent, modifiers: EventModifiers = [], action: @escaping @MainActor () -> Void) {
        self.title = title
        self.key = key
        self.modifiers = modifiers
        self.action = action
    }
}

/// Invisible buttons that carry hardware-keyboard shortcuts (iPad).
struct TriageKeyCommands: View {
    let commands: [TriageKeyCommand]

    var body: some View {
        ZStack {
            ForEach(commands.indices, id: \.self) { index in
                let command = commands[index]
                Button(command.title) { command.action() }
                    .keyboardShortcut(command.key, modifiers: command.modifiers)
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }
}

#if DEBUG
#Preview("Triage (iPhone)") {
    NavigationStack {
        TriageView(workspace: Fixture.workspace()).navigationTitle("Triage")
    }
    .environment(\.horizontalSizeClass, .compact)
}

#Preview("Triage (iPad)") {
    NavigationStack {
        TriageView(workspace: Fixture.workspace()).navigationTitle("Triage")
    }
    .environment(\.horizontalSizeClass, .regular)
}

#Preview("Card") {
    let store = TriageStore(api: Fixture.workspace().api, isAdmin: true)
    TriageCardPreview(store: store).padding().frame(width: 220)
}

private struct TriageCardPreview: View {
    let store: TriageStore
    var body: some View {
        Group {
            if let candidate = store.visible.first {
                TriageCard(store: store, candidate: candidate)
            } else {
                ProgressView()
            }
        }
        .task { await store.reload() }
    }
}
#endif
