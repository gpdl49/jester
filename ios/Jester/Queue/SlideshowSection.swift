import AVKit
import SwiftUI
import UIKit

/// The editor's Slideshow Reel section: timing, render, download, share and
/// copy caption.
struct SlideshowSection: View {
    let post: Post
    let renderer: SlideshowRenderer
    @State private var sharing = false
    @State private var copied = false
    @State private var player: AVPlayer?
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            if let seconds = post.slideshow?.secondsPerPanel {
                LabeledContent("Seconds per panel", value: "\(seconds)")
            }
            LabeledContent("Panels", value: "\(post.itemCount)")
            if post.finishesInInstagram {
                Text("Download the video, create a Reel in Instagram and choose music there. You can save it as an Instagram draft before publishing.")
                    .font(.subheadline)
            }
            switch renderer.phase {
            case .unknown, .checking:
                ProgressView("Checking for a rendered video")
            case .rendering:
                ProgressView("Rendering video")
            case .notRendered:
                Button("Render Video", systemImage: "film") { Task { await renderer.render() } }
            case .ready:
                ready
            }
            if let message = renderer.message {
                Label(message, systemImage: "exclamationmark.circle").font(.subheadline)
            }
            Button(copied ? "Caption Copied" : "Copy Caption", systemImage: copied ? "checkmark" : "doc.on.doc") {
                UIPasteboard.general.string = post.renderedCaption ?? post.caption
                copied = true
            }
            .accessibilityHint("Copies the caption as it will be published")
        } header: {
            Text("Slideshow Reel")
        } footer: {
            Text("The video is 1080 × 1920 with no audio.")
        }
        .task(id: post.id) { await renderer.check() }
        .onChange(of: renderer.videoURL, initial: true) { _, url in
            player = url.map(AVPlayer.init(url:))
        }
        .sheet(isPresented: $sharing) {
            if let url = renderer.videoURL {
                ActivitySheet(items: [url]).ignoresSafeArea()
            }
        }
    }

    @ViewBuilder
    private var ready: some View {
        if renderer.videoURL != nil {
            VideoPlayer(player: player)
                .aspectRatio(9 / 16, contentMode: .fit)
                .frame(maxHeight: 420)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Slideshow video")
            Button("Share Video", systemImage: "square.and.arrow.up") { sharing = true }
            Button("Open Instagram", systemImage: "arrow.up.forward.app") {
                openURL(URL(string: "instagram://app")!) { accepted in
                    if !accepted { openURL(URL(string: "https://www.instagram.com/")!) }
                }
            }
        } else if renderer.downloading {
            ProgressView("Downloading video")
        } else {
            Label("The video is ready.", systemImage: "checkmark.circle")
            Button("Download Video", systemImage: "arrow.down.circle") { Task { await renderer.download() } }
        }
    }
}

/// `UIActivityViewController` for a downloaded video. Saving to Photos needs
/// `NSPhotoLibraryAddUsageDescription`; without it that action is hidden.
struct ActivitySheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if !Self.canSaveToPhotos { controller.excludedActivityTypes = [.saveToCameraRoll] }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}

    static var canSaveToPhotos: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") != nil
    }
}
