import SwiftUI

/// The dashboard (web: `components/dashboard/dashboard-view.tsx`): feature
/// notices, headline counts, the pipeline funnel, counts per status, the next
/// scheduled posts, AI spend and Immich sync status.
struct DashboardView: View {
    let workspace: Workspace
    @State private var store: DashboardStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize

    init(workspace: Workspace) {
        self.workspace = workspace
        _store = State(initialValue: DashboardStore(api: workspace.api))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let error = store.error {
                    RetryRow(message: error) { await store.refresh() }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .dashboardCard()
                }
                if let stats = store.stats {
                    content(stats)
                } else if store.loading || store.error == nil {
                    ProgressView("Loading dashboard")
                        .frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .padding()
            .frame(maxWidth: 1200)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .refreshable { await store.refresh() }
        .task { if !store.loaded { await store.refresh() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await store.refresh() } }
        }
    }

    private var wide: Bool { sizeClass == .regular && !typeSize.isAccessibilitySize }

    @ViewBuilder
    private func content(_ stats: DashboardStats) -> some View {
        FeatureNotices(notices: stats.features.notices)
        DashboardTiles(stats: stats)
        PipelineFunnel(stats: stats)
        if wide {
            HStack(alignment: .top, spacing: 20) {
                UpcomingPosts(workspace: workspace, posts: store.nextPosts)
                VStack(spacing: 20) {
                    AISpendCard(spend: stats.aiSpend)
                    StatusBreakdown(stats: stats)
                }
            }
        } else {
            UpcomingPosts(workspace: workspace, posts: store.nextPosts)
            AISpendCard(spend: stats.aiSpend)
            StatusBreakdown(stats: stats)
        }
        SyncStatusCard(workspace: workspace, sync: stats.sync, immichEnabled: stats.features.immich)
    }
}

// MARK: Formatting

enum DashboardFormat {
    static func usd(_ value: Double, digits: Int) -> String {
        value.formatted(.currency(code: "USD").precision(.fractionLength(digits)))
    }

    static func relative(_ date: Date, now: Date = .now) -> String {
        date.formatted(.relative(presentation: .named, unitsStyle: .wide))
    }

    static func percent(_ value: Int) -> String { "\(value)%" }
}

// MARK: Cards

private struct DashboardCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
    }
}

extension View {
    fileprivate func dashboardCard() -> some View { modifier(DashboardCardModifier()) }
}

/// A titled card with an optional link in its header.
private struct DashboardSection<Content: View>: View {
    let title: String
    let systemImage: String
    var subtitle: String?
    var link: (title: String, route: Route)?
    @ViewBuilder let content: Content
    @Environment(\.openRoute) private var openRoute

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    header
                    Spacer()
                    linkButton
                }
                VStack(alignment: .leading, spacing: 6) {
                    header
                    linkButton
                }
            }
            content
        }
        .dashboardCard()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .labelStyle(DashboardHeaderLabelStyle())
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var linkButton: some View {
        if let link {
            Button {
                openRoute(link.route)
            } label: {
                HStack(spacing: 4) {
                    Text(link.title)
                    Image(systemName: "arrow.right").imageScale(.small).accessibilityHidden(true)
                }
                .font(.subheadline.weight(.medium))
            }
            .buttonStyle(.borderless)
        }
    }
}

private struct DashboardHeaderLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.foregroundStyle(.tint)
            configuration.title
        }
    }
}

// MARK: Feature notices

private struct FeatureNotices: View {
    let notices: [DashboardStats.FeatureNotice]

    var body: some View {
        if !notices.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(notices) { notice in
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(notice.title).font(.subheadline.weight(.semibold))
                            Text(notice.detail).font(.footnote).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .accessibilityElement(children: .combine)
                }
                Text("Integrations are configured on the web console.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.12), in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.orange.opacity(0.35)))
        }
    }
}

// MARK: Tiles

struct DashboardTile: Identifiable, Equatable {
    let label: String
    let value: Int
    let caption: String
    let systemImage: String
    let route: Route
    var id: String { label }

    /// The headline counts, matching the web console's six tiles.
    static func tiles(for stats: DashboardStats) -> [DashboardTile] {
        [
            DashboardTile(label: "To Review", value: stats.triage(.scored), caption: "Triage scored",
                          systemImage: "rectangle.and.text.magnifyingglass", route: .page(.triage)),
            DashboardTile(label: "Inbox", value: stats.memes(.inbox), caption: "Imported memes",
                          systemImage: "tray", route: .library(.inbox)),
            DashboardTile(label: "Approved", value: stats.memes(.approved), caption: "Ready to post",
                          systemImage: "checkmark.circle", route: .library(.approved)),
            DashboardTile(label: "Queued", value: stats.queuedPosts, caption: "In post queue",
                          systemImage: "list.bullet.rectangle", route: .page(.queue)),
            DashboardTile(label: "Published", value: stats.publishedPosts, caption: "Posted to Instagram",
                          systemImage: "paperplane", route: .page(.queue)),
            DashboardTile(label: "Archived", value: stats.memes(.archived), caption: "Archived memes",
                          systemImage: "archivebox", route: .library(.archived))
        ]
    }
}

private struct DashboardTiles: View {
    let stats: DashboardStats
    @Environment(\.openRoute) private var openRoute
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let minimum: CGFloat = typeSize.isAccessibilitySize ? 260 : 150
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 12)], spacing: 12) {
            ForEach(DashboardTile.tiles(for: stats)) { tile in
                Button {
                    openRoute(tile.route)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(tile.label).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            Image(systemName: tile.systemImage).foregroundStyle(.tint)
                        }
                        Text(tile.value.formatted())
                            .font(.title.bold())
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                        HStack {
                            Text(tile.caption).font(.caption).foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
                    .contentShape(.rect(cornerRadius: 16))
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(tile.label), \(tile.value.formatted()), \(tile.caption)")
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(hint(tile.route))
            }
        }
    }

    private func hint(_ route: Route) -> String {
        if case .page(let page) = route { return "Opens \(page.title)" }
        return ""
    }
}

// MARK: Pipeline funnel

struct FunnelStage: Identifiable, Equatable {
    let name: String
    let detail: String
    let count: Int
    let percent: Int
    let route: Route
    var id: String { name }

    static func stages(for stats: DashboardStats) -> [FunnelStage] {
        let rows: [(String, String, Int, Route)] = [
            ("Prefiltered", "Immich candidates", stats.prefiltered, .page(.triage)),
            ("Triaged", "Classified by AI", stats.triaged, .page(.triage)),
            ("Accepted", "Approved for storage", stats.accepted, .page(.triage)),
            ("Imported", "Stored in the library", stats.imported, .page(.library)),
            ("Deleted from Immich", "Cleaned from Immich", stats.deletedFromImmich, .activity(.deletions))
        ]
        return rows.map { name, detail, count, route in
            FunnelStage(name: name, detail: detail, count: count, percent: stats.percentOfPrefiltered(count), route: route)
        }
    }
}

private struct PipelineFunnel: View {
    let stats: DashboardStats
    @Environment(\.openRoute) private var openRoute

    var body: some View {
        DashboardSection(title: "Pipeline", systemImage: "square.stack.3d.up",
                         subtitle: "From photo library candidate through AI triage, import and Immich cleanup.") {
            VStack(spacing: 0) {
                let stages = FunnelStage.stages(for: stats)
                ForEach(Array(stages.enumerated()), id: \.element.id) { index, stage in
                    Button {
                        openRoute(stage.route)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Step \(index + 1)").font(.caption).foregroundStyle(.secondary)
                                    Text(stage.name).font(.subheadline.weight(.semibold))
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(stage.count.formatted()).font(.title3.bold()).monospacedDigit()
                                    Text(DashboardFormat.percent(stage.percent)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            ProgressView(value: Double(min(stage.percent, 100)), total: 100)
                                .accessibilityHidden(true)
                            Text(stage.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Step \(index + 1), \(stage.name), \(stage.count.formatted()), \(stage.percent) percent. \(stage.detail)")
                    .accessibilityAddTraits(.isButton)
                    if index < stages.count - 1 { Divider() }
                }
            }
        }
    }
}

// MARK: Counts per status

private struct StatusBreakdown: View {
    let stats: DashboardStats
    @Environment(\.openRoute) private var openRoute

    var body: some View {
        DashboardSection(title: "By Status", systemImage: "chart.bar") {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 24) { triage; library }
                VStack(alignment: .leading, spacing: 16) { triage; library }
            }
        }
    }

    private var triage: some View {
        group("Triage", rows: DashboardTriageStatus.allCases.map { ($0.title, stats.triage($0)) }, route: .page(.triage))
    }

    private var library: some View {
        group("Library", rows: MemeStatus.allCases.map { ($0.dashboardTitle, stats.memes($0)) }, route: .page(.library))
    }

    private func group(_ title: String, rows: [(String, Int)], route: Route) -> some View {
        Button {
            openRoute(route)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(title).font(.subheadline.weight(.semibold))
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                ForEach(rows, id: \.0) { label, count in
                    HStack {
                        Text(label).foregroundStyle(.secondary)
                        Spacer(minLength: 12)
                        Text(count.formatted()).monospacedDigit()
                    }
                    .font(.subheadline)
                }
            }
            .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): " + rows.map { "\($0.0) \($0.1.formatted())" }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens \(title)")
    }
}

// MARK: Upcoming posts

private struct UpcomingPosts: View {
    let workspace: Workspace
    let posts: [Post]
    @Environment(\.openRoute) private var openRoute

    var body: some View {
        DashboardSection(title: "Scheduled Posts", systemImage: "calendar",
                         subtitle: "Next posts queued for Instagram.",
                         link: ("View Queue", .page(.queue))) {
            if posts.isEmpty {
                Text("No posts scheduled. Queue approved memes from the library to fill posting slots.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(spacing: 0) {
                    ForEach(posts) { post in
                        row(post)
                        if post.id != posts.last?.id { Divider() }
                    }
                }
            }
        }
    }

    private func row(_ post: Post) -> some View {
        Button {
            openRoute(.post(post.id))
        } label: {
            HStack(spacing: 12) {
                Thumbnail(api: workspace.api, path: post.thumbUrl)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(post.scheduledAt.map { DashboardFormat.relative($0) } ?? "Unscheduled")
                            .font(.subheadline.weight(.semibold))
                        if let kind = post.kind {
                            Text(kind.uppercased())
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.tint.opacity(0.15), in: .rect(cornerRadius: 4))
                                .foregroundStyle(.tint)
                        }
                    }
                    Text(post.caption.isEmpty ? "No caption" : post.caption)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    if let date = post.scheduledAt {
                        Label(workspace.dateLabel(date), systemImage: "clock")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel(post))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens the post")
    }

    private func accessibilityLabel(_ post: Post) -> String {
        let when = post.scheduledAt.map { "Scheduled \(workspace.dateLabel($0))" } ?? "Unscheduled"
        return [post.title, when, post.kind].compactMap { $0 }.joined(separator: ", ")
    }
}

// MARK: AI spend

private struct AISpendCard: View {
    let spend: DashboardStats.AISpend

    var body: some View {
        DashboardSection(title: "AI Spend", systemImage: "sparkles", subtitle: "OpenRouter costs against the daily budget.") {
            let percent = Int((spend.todayFraction * 100).rounded())
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) {
                        todayText
                        Spacer()
                        Text(DashboardFormat.percent(percent)).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading) {
                        todayText
                        Text(DashboardFormat.percent(percent)).foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline)
                ProgressView(value: spend.todayFraction)
                    .tint(percent >= 100 ? .red : percent >= 80 ? .orange : .accentColor)
                    .accessibilityLabel("Today's AI spend")
                    .accessibilityValue("\(percent) percent of the daily budget")
                ViewThatFits(in: .horizontal) {
                    HStack {
                        monthText
                        Spacer()
                        resetText
                    }
                    VStack(alignment: .leading) {
                        monthText
                        resetText
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var todayText: some View {
        Text("Today: \(DashboardFormat.usd(spend.todayUsd, digits: 4)) of \(DashboardFormat.usd(spend.dailyBudgetUsd, digits: 2))")
            .fontWeight(.medium)
    }

    private var monthText: some View { Text("Month to date: \(DashboardFormat.usd(spend.monthUsd, digits: 4))") }
    private var resetText: some View { Text("Resets 00:00 UTC") }
}

// MARK: Immich sync

private struct SyncStatusCard: View {
    let workspace: Workspace
    let sync: DashboardStats.Sync
    let immichEnabled: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        DashboardSection(title: "Immich Sync", systemImage: "arrow.triangle.2.circlepath",
                         subtitle: "Periodic polling and backfill progress.",
                         link: ("Sync History", .activity(.filter(.immich)))) {
            let minimum: CGFloat = typeSize.isAccessibilitySize ? 260 : 150
            LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 12, alignment: .top)],
                      alignment: .leading, spacing: 12) {
                fact("Last Polled",
                     value: sync.lastRunAt.map { DashboardFormat.relative($0) } ?? "Never",
                     detail: sync.lastRunAt.map(workspace.dateLabel) ?? (immichEnabled ? "Pending first run" : "Immich sync is off"))
                fact("Backfill",
                     value: sync.backfillDone ? "Completed" : "Page \(sync.backfillPage.formatted())",
                     detail: sync.backfillDone ? "All history indexed" : "Resuming next run")
                fact("Assets Scanned", value: sync.assetsSeen.formatted(), detail: "In the Immich library")
                health
            }
        }
    }

    private func fact(_ title: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.semibold))
            Text(detail).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.tertiarySystemGroupedBackground), in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private var health: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Health").font(.caption).foregroundStyle(.secondary)
            if let error = sync.lastError {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.red)
                    .lineLimit(4)
                    .textSelection(.enabled)
                Text("Last run failed").font(.caption2).foregroundStyle(.secondary)
            } else {
                Label("Healthy", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)
                Text("No recent errors").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.tertiarySystemGroupedBackground), in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}

#if DEBUG
#Preview("Dashboard") {
    let workspace = Fixture.workspace()
    NavigationStack {
        DashboardView(workspace: workspace).navigationTitle("Dashboard")
    }
}

#Preview("Dashboard, features off") {
    let workspace = Workspace(api: JesterAPI(
        session: JesterSession(origin: Fixture.origin, mediaHost: "storage.example.invalid", tokens: Fixture.Tokens()),
        transport: Fixture.PreviewTransport(slices: [DashboardFixtureRoutes(featuresOff: true)])
    ), viewer: Fixture.viewer)
    NavigationStack {
        DashboardView(workspace: workspace).navigationTitle("Dashboard")
    }
    .preferredColorScheme(.dark)
}
#endif
