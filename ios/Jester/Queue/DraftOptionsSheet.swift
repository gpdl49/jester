import SwiftUI

/// Chosen after the memes for a new draft: the Instagram account (when there
/// are several) and, for a hard set, carousel or slideshow Reel.
struct DraftOptions: Equatable, Sendable {
    var format: DraftFormat
    var secondsPerPanel = 4
    /// nil = the default account
    var accountID: String?

    init(memes: [Meme]) {
        format = DraftFormat.available(for: memes).first ?? .carousel
    }

    var slideshow: SlideshowOptions? { format.slideshow(secondsPerPanel: secondsPerPanel) }

    /// The sheet is needed for hard sets and when there are several accounts.
    static func needed(for memes: [Meme], accounts: [InstagramAccount]) -> Bool {
        memes.contains { $0.hardSet != nil } || accounts.count > 1
    }
}

struct DraftOptionsSheet: View {
    let memes: [Meme]
    let accounts: [InstagramAccount]
    let onCreate: (DraftOptions) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var options: DraftOptions
    @State private var saving = false
    @State private var error: String?

    init(memes: [Meme], accounts: [InstagramAccount], onCreate: @escaping (DraftOptions) async throws -> Void) {
        self.memes = memes
        self.accounts = accounts
        self.onCreate = onCreate
        _options = State(initialValue: DraftOptions(memes: memes))
    }

    private var formats: [DraftFormat] { DraftFormat.available(for: memes) }
    private var panels: Int { memes.count == 1 ? memes[0].hardSet?.count ?? 1 : memes.count }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Selected", value: memes.count == 1 ? memes[0].title : "\(memes.count) memes")
                    if memes.first?.hardSet != nil {
                        LabeledContent("Hard set", value: "\(panels) panels")
                    }
                }
                if formats.count > 1 || formats.isEmpty {
                    format
                }
                if accounts.count > 1 {
                    Section {
                        Picker("Instagram account", selection: $options.accountID) {
                            Text("Default account").tag(String?.none)
                            ForEach(accounts) { account in
                                Text(account.isDefault ? "\(account.handle) (default)" : account.handle)
                                    .tag(Optional(account.id))
                            }
                        }
                    } footer: {
                        Text("Connect or remove accounts on the web console.")
                    }
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.circle")
                }
            }
            .disabled(saving)
            .navigationTitle("New Draft")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView().accessibilityLabel("Creating draft")
                    } else {
                        Button("Create Draft") { Task { await create() } }.disabled(formats.isEmpty)
                    }
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private var format: some View {
        Section {
            if formats.isEmpty {
                Text("This selection does not fit a post.").foregroundStyle(.secondary)
            }
            Picker("Format", selection: $options.format) {
                ForEach(formats, id: \.self) { format in
                    VStack(alignment: .leading) {
                        Text(format.title)
                        Text(format.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(format)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            if options.format != .carousel {
                Stepper(value: $options.secondsPerPanel, in: SlideshowOptions.seconds) {
                    LabeledContent("Seconds per panel", value: "\(options.secondsPerPanel)")
                }
                LabeledContent("Length", value: Duration.seconds(options.secondsPerPanel * panels)
                    .formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated)))
            }
        } header: {
            Text("Format")
        } footer: {
            if panels > DraftFormat.maxCarousel {
                Text("Carousels fit up to 10 panels. Create a Reel to include every panel.")
            } else if options.format != .carousel {
                Text("Timing is fixed when the draft is created.")
            }
        }
    }

    private func create() async {
        guard !saving else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            try await onCreate(options)
            dismiss()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

#if DEBUG
#Preview("Hard set options") {
    let set = Meme(hardSet: .init(count: 12), id: Fixture.thirdMemeID, status: "approved", description: "A long comic",
                   template: nil, postId: nil, postStatus: nil, renditionsReady: true,
                   thumbUrl: "/api/memes/\(Fixture.thirdMemeID)/media/thumb")
    DraftOptionsSheet(memes: [set], accounts: Fixture.accounts) { _ in }
}
#endif
