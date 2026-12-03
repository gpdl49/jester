import SwiftUI

/// One meme in the library grid, matching the web `MemeCard`: thumbnail,
/// postability, attribution and sensitivity badges, status, hard set and
/// post state.
struct LibraryCard: View {
    let api: JesterAPI
    let meme: Meme
    var selecting = false
    var selected = false
    /// Shown in the iPad detail column.
    var highlighted = false

    @ScaledMetric(relativeTo: .caption) private var badge: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RemoteImage(api: api, path: meme.renditionsReady ? meme.thumbUrl : nil, contentMode: .fill)
                .aspectRatio(1, contentMode: .fit)
                .overlay(alignment: .topTrailing) { badges.padding(6) }
                .overlay(alignment: .topLeading) {
                    if selecting { checkmark.padding(6) }
                }
                .accessibilityHidden(true)
            details.padding(8)
        }
        .background(Color(.secondarySystemBackground))
        .clipShape(.rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(borderColor, lineWidth: selected || highlighted ? 3 : 1)
        }
        .contentShape(.rect(cornerRadius: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityLabel(for: meme))
        .accessibilityAddTraits(selected || highlighted ? .isSelected : [])
    }

    private var borderColor: Color {
        selected ? .accentColor : highlighted ? .accentColor.opacity(0.7) : Color.secondary.opacity(0.25)
    }

    private var checkmark: some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .symbolRenderingMode(.palette)
            .foregroundStyle(Color.white, selected ? Color.accentColor : Color.black.opacity(0.35))
            .shadow(radius: 1)
    }

    @ViewBuilder
    private var badges: some View {
        HStack(spacing: 4) {
            if let score = meme.postability {
                Text("\(score)")
                    .font(.caption.bold().monospacedDigit())
                    .padding(.horizontal, 5)
                    .frame(minHeight: badge)
                    .background(Self.postabilityColor(score), in: .rect(cornerRadius: 6))
                    .foregroundStyle(.white)
            }
            if meme.hasAttribution == true {
                icon("checkmark.seal.fill", color: .green)
            }
            if let flags = meme.sensitivity?.flags, !flags.isEmpty {
                icon("exclamationmark.triangle.fill", color: .red)
            }
        }
    }

    private func icon(_ name: String, color: Color) -> some View {
        Image(systemName: name)
            .font(.caption)
            .frame(width: badge, height: badge)
            .background(color.opacity(0.9), in: .rect(cornerRadius: 6))
            .foregroundStyle(.white)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(meme.status.capitalized)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Self.statusColor(meme.memeStatus).opacity(0.15), in: .capsule)
                    .foregroundStyle(Self.statusColor(meme.memeStatus))
                Spacer(minLength: 0)
                if let rating = meme.rating, rating > 0 {
                    Text(String(repeating: "★", count: min(rating, 5)))
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
            }
            if let set = meme.hardSet {
                Label("\(set.count) panels", systemImage: "square.stack")
                    .font(.caption2)
                    .foregroundStyle(.tint)
            }
            if let status = meme.postStatus {
                Label(Self.postLabel(status), systemImage: "rectangle.stack.badge.person.crop")
                    .font(.caption2)
                    .foregroundStyle(.purple)
            }
        }
        .lineLimit(2)
    }

    static func postabilityColor(_ score: Int) -> Color {
        score >= 75 ? .green : score >= 50 ? .orange : .gray
    }

    static func statusColor(_ status: MemeStatus?) -> Color {
        switch status {
        case .approved: .green
        case .inbox: .blue
        case .archived: .gray
        case .rejected: .red
        case nil: .secondary
        }
    }

    static func postLabel(_ status: PostStatus) -> String {
        switch status {
        case .draft: "In a draft"
        case .queued: "Queued"
        case .publishing: "Publishing"
        case .published: "Published"
        case .failed: "Post failed"
        case .cancelled: "Post cancelled"
        }
    }

    static func accessibilityLabel(for meme: Meme) -> String {
        var parts = [meme.title, meme.status.capitalized]
        if let score = meme.postability { parts.append("Postability \(score)") }
        if let rating = meme.rating, rating > 0 { parts.append("\(rating) of 5 stars") }
        if let set = meme.hardSet { parts.append("Hard set, \(set.count) panels") }
        if let flags = meme.sensitivity?.flags, !flags.isEmpty {
            parts.append("Sensitive: \(flags.joined(separator: ", "))")
        }
        if meme.hasAttribution == true { parts.append("Attribution confirmed") }
        if let status = meme.postStatus { parts.append(postLabel(status)) }
        return parts.joined(separator: ", ")
    }
}

#if DEBUG
#Preview("Library cards") {
    let api = Fixture.workspace().api
    let memes = LibraryFixtureRoutes.sampleMemes()
    ScrollView {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 12)], spacing: 12) {
            ForEach(Array(memes.prefix(6).enumerated()), id: \.element.id) { index, meme in
                LibraryCard(api: api, meme: meme, selecting: index < 3, selected: index == 1, highlighted: index == 4)
            }
        }
        .padding()
    }
}
#endif
