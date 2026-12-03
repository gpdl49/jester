import Foundation

/// `DashboardStatsDto` from `GET /api/stats`. Every field tolerates being
/// absent so an older or newer server still renders a dashboard.
struct DashboardStats: Decodable, Equatable, Sendable {
    struct AISpend: Decodable, Equatable, Sendable {
        var todayUsd: Double = 0
        var monthUsd: Double = 0
        var dailyBudgetUsd: Double = 0

        /// Today's spend as a share of the daily budget, 0...1. A budget of 0
        /// blocks AI jobs, so it reads as full (matches the web console).
        var todayFraction: Double {
            guard dailyBudgetUsd > 0 else { return 1 }
            return min(max(todayUsd / dailyBudgetUsd, 0), 1)
        }

        init(todayUsd: Double = 0, monthUsd: Double = 0, dailyBudgetUsd: Double = 0) {
            self.todayUsd = todayUsd
            self.monthUsd = monthUsd
            self.dailyBudgetUsd = dailyBudgetUsd
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            todayUsd = try values.decodeIfPresent(Double.self, forKey: .todayUsd) ?? 0
            monthUsd = try values.decodeIfPresent(Double.self, forKey: .monthUsd) ?? 0
            dailyBudgetUsd = try values.decodeIfPresent(Double.self, forKey: .dailyBudgetUsd) ?? 0
        }

        private enum CodingKeys: String, CodingKey { case todayUsd, monthUsd, dailyBudgetUsd }
    }

    struct Sync: Decodable, Equatable, Sendable {
        var lastRunAt: Date?
        var lastError: String?
        var backfillDone = false
        var backfillPage = 0
        var assetsSeen = 0

        init(lastRunAt: Date? = nil, lastError: String? = nil, backfillDone: Bool = false,
             backfillPage: Int = 0, assetsSeen: Int = 0) {
            self.lastRunAt = lastRunAt
            self.lastError = lastError
            self.backfillDone = backfillDone
            self.backfillPage = backfillPage
            self.assetsSeen = assetsSeen
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            lastRunAt = try values.decodeIfPresent(Date.self, forKey: .lastRunAt)
            lastError = try values.decodeIfPresent(String.self, forKey: .lastError)
            backfillDone = try values.decodeIfPresent(Bool.self, forKey: .backfillDone) ?? false
            backfillPage = try values.decodeIfPresent(Int.self, forKey: .backfillPage) ?? 0
            assetsSeen = try values.decodeIfPresent(Int.self, forKey: .assetsSeen) ?? 0
        }

        private enum CodingKeys: String, CodingKey { case lastRunAt, lastError, backfillDone, backfillPage, assetsSeen }
    }

    /// Integrations configured on the server. Absent flags count as on so
    /// the dashboard does not raise a false alarm.
    struct Features: Decodable, Equatable, Sendable {
        var ai = true
        var immich = true
        var immichDelete = true
        var instagram = true

        init(ai: Bool = true, immich: Bool = true, immichDelete: Bool = true, instagram: Bool = true) {
            self.ai = ai
            self.immich = immich
            self.immichDelete = immichDelete
            self.instagram = instagram
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            ai = try values.decodeIfPresent(Bool.self, forKey: .ai) ?? true
            immich = try values.decodeIfPresent(Bool.self, forKey: .immich) ?? true
            immichDelete = try values.decodeIfPresent(Bool.self, forKey: .immichDelete) ?? true
            instagram = try values.decodeIfPresent(Bool.self, forKey: .instagram) ?? true
        }

        private enum CodingKeys: String, CodingKey { case ai, immich, immichDelete, instagram }

        /// Notices for disabled integrations, in the web console's order.
        var notices: [FeatureNotice] {
            [
                ai ? nil : FeatureNotice(id: "ai", title: "AI is off",
                                         detail: "The OpenRouter API key is not configured, so memes are not scored or described."),
                immich ? nil : FeatureNotice(id: "immich", title: "Immich sync is off",
                                             detail: "The Immich API key is not configured, so no new candidates are imported."),
                immichDelete ? nil : FeatureNotice(id: "immichDelete", title: "Immich deletion is off",
                                                   detail: "Imported photos stay in Immich (IMMICH_DELETE_ENABLED=false)."),
                instagram ? nil : FeatureNotice(id: "instagram", title: "Instagram publishing is off",
                                                detail: "Instagram credentials are not configured, so queued posts are not published.")
            ].compactMap { $0 }
        }
    }

    struct FeatureNotice: Equatable, Identifiable, Sendable {
        let id: String
        let title: String
        let detail: String
    }

    var triage: [String: Int] = [:]
    var memes: [String: Int] = [:]
    var queuedPosts = 0
    var publishedPosts = 0
    var nextPost: Post?
    var aiSpend = AISpend()
    var sync = Sync()
    var features = Features()

    init(triage: [String: Int] = [:], memes: [String: Int] = [:], queuedPosts: Int = 0, publishedPosts: Int = 0,
         nextPost: Post? = nil, aiSpend: AISpend = AISpend(), sync: Sync = Sync(), features: Features = Features()) {
        self.triage = triage
        self.memes = memes
        self.queuedPosts = queuedPosts
        self.publishedPosts = publishedPosts
        self.nextPost = nextPost
        self.aiSpend = aiSpend
        self.sync = sync
        self.features = features
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        triage = try values.decodeIfPresent([String: Int].self, forKey: .triage) ?? [:]
        memes = try values.decodeIfPresent([String: Int].self, forKey: .memes) ?? [:]
        queuedPosts = try values.decodeIfPresent(Int.self, forKey: .queuedPosts) ?? 0
        publishedPosts = try values.decodeIfPresent(Int.self, forKey: .publishedPosts) ?? 0
        // A next post the app cannot read is dropped rather than failing the
        // whole dashboard.
        nextPost = try? values.decodeIfPresent(Post.self, forKey: .nextPost)
        aiSpend = try values.decodeIfPresent(AISpend.self, forKey: .aiSpend) ?? AISpend()
        sync = try values.decodeIfPresent(Sync.self, forKey: .sync) ?? Sync()
        features = try values.decodeIfPresent(Features.self, forKey: .features) ?? Features()
    }

    private enum CodingKeys: String, CodingKey {
        case triage, memes, queuedPosts, publishedPosts, nextPost, aiSpend, sync, features
    }

    func triage(_ status: DashboardTriageStatus) -> Int { triage[status.rawValue] ?? 0 }
    func memes(_ status: MemeStatus) -> Int { memes[status.rawValue] ?? 0 }

    // MARK: Pipeline funnel (matches components/dashboard/dashboard-view.tsx)

    /// Immich candidates seen by the prefilter. Falls back to the triage
    /// total before the first sync reports a count.
    var prefiltered: Int {
        sync.assetsSeen > 0 ? sync.assetsSeen : DashboardTriageStatus.allCases.filter { $0 != .error }.map { triage($0) }.reduce(0, +)
    }
    var triaged: Int { [DashboardTriageStatus.scored, .accepted, .rejected, .imported, .deleted].map { triage($0) }.reduce(0, +) }
    var accepted: Int { [DashboardTriageStatus.accepted, .imported, .deleted].map { triage($0) }.reduce(0, +) }
    var imported: Int { triage(.imported) + triage(.deleted) }
    var deletedFromImmich: Int { triage(.deleted) }

    /// `count` as a whole percentage of `prefiltered`.
    func percentOfPrefiltered(_ count: Int) -> Int {
        guard prefiltered > 0 else { return 0 }
        return Int((Double(count) / Double(prefiltered) * 100).rounded())
    }
}

/// `TriageStatus` in `lib/api/types.ts`.
enum DashboardTriageStatus: String, CaseIterable, Sendable {
    case unscored, pending, scored, accepted, rejected, imported, deleted, error

    var title: String {
        switch self {
        case .unscored: "Unscored"
        case .pending: "Scoring"
        case .scored: "To review"
        case .accepted: "Accepted"
        case .rejected: "Rejected"
        case .imported: "Imported"
        case .deleted: "Deleted from Immich"
        case .error: "Error"
        }
    }
}

extension MemeStatus {
    var dashboardTitle: String {
        switch self {
        case .inbox: "Inbox"
        case .approved: "Approved"
        case .rejected: "Rejected"
        case .archived: "Archived"
        }
    }
}
