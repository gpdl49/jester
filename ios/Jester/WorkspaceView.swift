import SwiftUI
import UIKit

enum WorkspacePage: String, CaseIterable, Identifiable {
    case queue = "Queue"
    case calendar = "Calendar"

    var id: Self { self }
    var icon: String { self == .queue ? "list.bullet.rectangle" : "calendar" }
}

struct WorkspaceView: View {
    let workspace: Workspace
    var onSignOut: () -> Void = {}
    @Environment(\.horizontalSizeClass) private var size
    @Environment(\.scenePhase) private var scenePhase

    @State private var page = WorkspacePage.queue
    @State private var selectedPost: String?
    @State private var queuePath: [String] = []
    @State private var calendarPath: [String] = []
    @State private var creating = false
    @State private var draftPicker = false

    var body: some View {
        Group {
            if size == .regular {
                NavigationSplitView {
                    List(selection: pageSelection) {
                        ForEach(WorkspacePage.allCases) { destination in
                            Label(destination.rawValue, systemImage: destination.icon).tag(destination)
                        }
                    }
                    .navigationTitle("Jester")
                    .toolbar { ToolbarItem(placement: .bottomBar) { signOutButton } }
                } content: {
                    pageView(page).navigationTitle(page.rawValue)
                } detail: {
                    if let selectedPost {
                        PostEditor(workspace: workspace, id: selectedPost).id(selectedPost)
                    } else {
                        ContentUnavailableView("Select a Post", systemImage: "rectangle.and.text.magnifyingglass")
                    }
                }
            } else {
                TabView(selection: $page) {
                    NavigationStack(path: $queuePath) {
                        pageView(.queue)
                            .navigationTitle("Queue")
                            .navigationDestination(for: String.self) { PostEditor(workspace: workspace, id: $0) }
                    }
                    .tabItem { Label("Queue", systemImage: WorkspacePage.queue.icon) }.tag(WorkspacePage.queue)
                    NavigationStack(path: $calendarPath) {
                        pageView(.calendar)
                            .navigationTitle("Calendar")
                            .navigationDestination(for: String.self) { PostEditor(workspace: workspace, id: $0) }
                    }
                    .tabItem { Label("Calendar", systemImage: WorkspacePage.calendar.icon) }.tag(WorkspacePage.calendar)
                }
            }
        }
        .onChange(of: page) { selectedPost = nil }
        .task {
            if !workspace.loadedQueue { await workspace.refreshQueue() }
        }
        .task(id: page) {
            if page == .calendar && !workspace.loadedCalendar { await workspace.refreshCalendar() }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task {
                await workspace.refreshQueue()
                if page == .calendar { await workspace.refreshCalendar() }
            }
        }
        .sheet(isPresented: $draftPicker) {
            MemePicker(api: workspace.api, initial: [], postID: nil, action: "Create Draft") { memes in
                creating = true
                defer { creating = false }
                do {
                    let draft = try await workspace.api.createDraft(memeIDs: memes.map(\.id))
                    open(draft.id, on: .queue)
                    Task { await workspace.refreshAll() }
                } catch {
                    if let error = error as? JesterError, error.requiresRefresh { await workspace.refreshQueue() }
                    throw error
                }
            }
            .interactiveDismissDisabled(creating)
        }
    }

    private var pageSelection: Binding<WorkspacePage?> {
        Binding(get: { page }, set: { if let destination = $0 { page = destination } })
    }

    private var signOutButton: some View {
        Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right", action: onSignOut)
    }

    @ViewBuilder
    private func pageView(_ destination: WorkspacePage) -> some View {
        switch destination {
        case .queue:
            queueList
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("New Draft", systemImage: "square.and.pencil") {
                            draftPicker = true
                        }
                    }
                    if size != .regular {
                        ToolbarItem(placement: .topBarLeading) { signOutButton.labelStyle(.iconOnly) }
                    }
                }
        case .calendar:
            calendarList
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Refresh Calendar", systemImage: "arrow.clockwise") {
                            Task { await refreshCalendar() }
                        }
                        .disabled(workspace.loadingCalendar)
                    }
                }
        }
    }

    private var queueList: some View {
        List {
            if let error = workspace.queueError {
                RetryRow(message: error) { await workspace.refreshQueue() }
            }
            if !workspace.loadedQueue && workspace.loadingQueue {
                ProgressView("Loading queue")
            }
            Section {
                if workspace.loadedQueue && workspace.unscheduled.isEmpty { Text("No posts waiting for a slot.").foregroundStyle(.secondary) }
                ForEach(Array(workspace.unscheduled.enumerated()), id: \.element.id) { index, post in
                    VStack(alignment: .leading, spacing: 6) {
                        postLink(post, on: .queue, subtitle: "Position \(index + 1)")
                        HStack {
                            moveButton(post, offset: -1, disabled: index == 0)
                            moveButton(post, offset: 1, disabled: index == workspace.unscheduled.count - 1)
                        }
                    }
                }
            } header: {
                Text("Waiting for a slot")
            } footer: {
                if !workspace.unscheduled.isEmpty { Text("Jester assigns available slots in queue order.") }
            }
            Section("Scheduled") {
                if workspace.loadedQueue && workspace.scheduled.isEmpty { Text("No posts scheduled.").foregroundStyle(.secondary) }
                ForEach(workspace.scheduled) { post in
                    postLink(post, on: .queue, subtitle: post.scheduledAt.map(workspace.dateLabel))
                }
            }
            Section("Drafts") {
                if workspace.loadedQueue && workspace.drafts.isEmpty { Text("No drafts yet.").foregroundStyle(.secondary) }
                ForEach(workspace.drafts) { post in postLink(post, on: .queue) }
            }
        }
        .refreshable { await workspace.refreshQueue() }
    }

    private var calendarList: some View {
        List {
            if let error = workspace.calendarError {
                RetryRow(message: error) { await refreshCalendar() }
            }
            if let error = workspace.queueError {
                RetryRow(message: error) { await workspace.refreshQueue() }
            }
            if !workspace.loadedCalendar && workspace.loadingCalendar {
                ProgressView("Loading calendar")
            }
            Section {
                if workspace.loadedCalendar && workspace.slots.isEmpty {
                    Text("No configured slots in the next 14 days.").foregroundStyle(.secondary)
                }
                ForEach(Array(workspace.slots.enumerated()), id: \.offset) { _, slot in
                    if let id = slot.postId {
                        let post = workspace.queued.first { $0.id == id }
                        let label = post?.isUnscheduled == true ? "Projected" : "Assigned"
                        Button { open(id, on: .calendar) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(workspace.dateLabel(slot.at)).font(.headline)
                                Text("\(label) · \(post?.title ?? "View post")")
                                    .foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(workspace.dateLabel(slot.at)).font(.headline)
                            Text("Available").foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            } header: {
                Text("Next 14 days · \(workspace.timeZone.identifier)")
            } footer: {
                Text("Slot assignments are a preview. Jester decides when to assign the queue.")
            }
            if workspace.loadedCalendar && !workspace.scheduledOutsideSlots.isEmpty {
                Section("Other scheduled posts") {
                    ForEach(workspace.scheduledOutsideSlots) { post in
                        postLink(post, on: .calendar, subtitle: post.scheduledAt.map(workspace.dateLabel))
                    }
                }
            }
        }
        .refreshable { await refreshCalendar() }
    }

    private func refreshCalendar() async { await workspace.refreshAll() }

    private func postLink(_ post: Post, on destination: WorkspacePage, subtitle: String? = nil) -> some View {
        Button {
            open(post.id, on: destination)
        } label: {
            HStack(spacing: 12) {
                Thumbnail(api: workspace.api, path: post.thumbUrl)
                VStack(alignment: .leading, spacing: 4) {
                    Text(post.title).font(.headline).lineLimit(2)
                    if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
                    Text("\(post.itemCount) images").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(size == .regular && selectedPost == post.id ? .isSelected : [])
    }

    private func moveButton(_ post: Post, offset: Int, disabled: Bool) -> some View {
        Button(offset < 0 ? "Move up" : "Move down", systemImage: offset < 0 ? "arrow.up" : "arrow.down") {
            Task { await workspace.move(post.id, by: offset) }
        }
        .buttonStyle(.bordered)
        .labelStyle(.iconOnly)
        .frame(minWidth: 44, minHeight: 44)
        .accessibilityLabel("\(offset < 0 ? "Move up" : "Move down"), \(post.title)")
        .disabled(disabled || workspace.loadingQueue || workspace.movingQueue)
    }

    private func open(_ id: String, on destination: WorkspacePage) {
        if size == .regular { selectedPost = id }
        else if destination == .queue { queuePath.append(id) }
        else { calendarPath.append(id) }
    }
}

struct RetryRow: View {
    let message: String
    let action: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(message, systemImage: "exclamationmark.circle")
            Button("Try Again") { Task { await action() } }.buttonStyle(.bordered)
        }
    }
}

struct Thumbnail: View {
    let api: JesterAPI
    let path: String?
    var size: CGFloat = 56
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        RoundedRectangle(cornerRadius: 9)
            .fill(.quaternary)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: failed ? "photo.badge.exclamationmark" : "photo")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: 9))
            .accessibilityHidden(true)
            .task(id: path) {
                image = nil
                failed = false
                guard let path else { return }
                do {
                    let data = try await api.media(path)
                    try Task.checkCancellation()
                    image = UIImage(data: data)
                    failed = image == nil
                } catch {
                    if !Task.isCancelled { failed = true }
                }
            }
    }
}
