import SwiftUI

/// An Instagram-style card: account header, pageable images and the caption
/// as it will be published.
struct InstagramPreview: View {
    let api: JesterAPI
    let username: String?
    let memes: [Meme]
    var altTexts: [String?] = []
    let caption: String

    @State private var page = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            images
            VStack(alignment: .leading, spacing: 8) {
                actions
                captionText
            }
            .padding(12)
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator))
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity)
        .onChange(of: memes.map(\.id)) { _, ids in
            if page >= ids.count { page = max(0, ids.count - 1) }
        }
    }

    private var handle: String { "@\(username ?? "jester")" }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "camera")
                .font(.footnote)
                .frame(width: 30, height: 30)
                .background(Circle().strokeBorder(
                    LinearGradient(colors: [.orange, .pink, .purple], startPoint: .bottomLeading, endPoint: .topTrailing),
                    lineWidth: 2))
                .accessibilityHidden(true)
            Text(handle).font(.subheadline.weight(.semibold))
            Spacer()
            Image(systemName: "ellipsis").foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var images: some View {
        ZStack(alignment: .topTrailing) {
            if memes.isEmpty {
                Rectangle().fill(.black.opacity(0.9))
                    .overlay { Text("No image").font(.caption).foregroundStyle(.secondary) }
            } else {
                TabView(selection: $page) {
                    ForEach(Array(memes.enumerated()), id: \.element.id) { index, meme in
                        RemoteImage(api: api, path: meme.renditionsReady ? "/api/memes/\(meme.id)/media/display" : nil)
                            .background(.black)
                            .accessibilityElement()
                            .accessibilityLabel(label(index))
                            .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }
            if memes.count > 1 {
                Text("\(page + 1)/\(memes.count)")
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(8)
                    .accessibilityHidden(true)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .contain)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: page = min(page + 1, max(0, memes.count - 1))
            case .decrement: page = max(page - 1, 0)
            @unknown default: break
            }
        }
    }

    private func label(_ index: Int) -> String {
        let alt = altTexts.indices.contains(index) ? altTexts[index] : nil
        let description = alt.flatMap { $0.isEmpty ? nil : $0 } ?? memes[index].title
        return memes.count > 1 ? "Image \(index + 1) of \(memes.count): \(description)" : description
    }

    private var actions: some View {
        HStack(spacing: 14) {
            Image(systemName: "heart")
            Image(systemName: "message")
            Image(systemName: "paperplane")
            Spacer()
            if memes.count > 1 {
                HStack(spacing: 4) {
                    ForEach(memes.indices, id: \.self) { index in
                        Button {
                            withAnimation { page = index }
                        } label: {
                            Circle()
                                .fill(index == page ? Color.accentColor : Color.secondary.opacity(0.4))
                                .frame(width: 6, height: 6)
                                .padding(3)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Show image \(index + 1)")
                        .accessibilityAddTraits(index == page ? .isSelected : [])
                    }
                }
            }
            Spacer()
            Image(systemName: "bookmark")
        }
        .font(.title3)
        .accessibilityElement(children: .contain)
    }

    private var captionText: some View {
        Group {
            if caption.isEmpty {
                Text("\(Text(handle).bold()) \(Text("No caption").foregroundStyle(.secondary))")
            } else {
                Text("\(Text(handle).bold()) \(caption)")
            }
        }
        .font(.subheadline)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Character and hashtag counters for the live caption.
struct CaptionCounters: View {
    let preview: CaptionPreview

    var body: some View {
        HStack(spacing: 16) {
            counter(systemImage: "textformat", value: preview.characterCount, limit: CaptionLimits.characters,
                    over: preview.exceedsCharacters, unit: "characters")
            counter(systemImage: "number", value: preview.hashtagCount, limit: CaptionLimits.hashtags,
                    over: preview.exceedsHashtags, unit: "hashtags")
        }
        .font(.caption.monospacedDigit())
    }

    private func counter(systemImage: String, value: Int, limit: Int, over: Bool, unit: String) -> some View {
        Label("\(value.formatted()) / \(limit.formatted())", systemImage: systemImage)
            .foregroundStyle(over ? Color.red : Color.secondary)
            .accessibilityLabel("\(value) of \(limit) \(unit)\(over ? ", over the limit" : "")")
    }
}

#if DEBUG
#Preview("Instagram preview") {
    let memes = [Meme(hardSet: nil, id: Fixture.memeID, status: "approved", description: "A cat with weekend plans",
                      template: nil, postId: nil, postStatus: nil, renditionsReady: true,
                      thumbUrl: "/api/memes/\(Fixture.memeID)/media/thumb"),
                 Meme(hardSet: nil, id: Fixture.secondMemeID, status: "approved", description: "A dog waiting for lunch",
                      template: nil, postId: nil, postStatus: nil, renditionsReady: true,
                      thumbUrl: "/api/memes/\(Fixture.secondMemeID)/media/thumb")]
    let preview = CaptionPreview(saved: "Weekend plans", rendered: "Weekend plans\n\nCreator unknown\n\n#weekend #cats",
                                 edited: "Weekend plans")
    ScrollView {
        VStack(alignment: .leading) {
            InstagramPreview(api: Fixture.workspace().api, username: "jester.memes", memes: memes, caption: preview.text)
            CaptionCounters(preview: preview)
        }
        .padding()
    }
}
#endif
