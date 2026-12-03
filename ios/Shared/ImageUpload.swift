import CoreGraphics
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

enum ImageUploadError: LocalizedError, Equatable {
    case unreadable
    case tooLarge

    var errorDescription: String? {
        switch self {
        case .unreadable: "This item is not an image Jester can read."
        case .tooLarge: "This image is larger than Jester's 25 MB upload limit."
        }
    }
}

struct PreparedUpload: Sendable {
    let data: Data
    let contentType: String
}

/// Chooses the bytes to upload. Uncropped images in a format Jester accepts
/// keep their original bytes, which preserves GIF animation and metadata.
/// Everything else is re-encoded from the EXIF-oriented full-resolution image.
enum UploadEncoder {
    static let maxBytes = 25 * 1024 * 1024
    static let jpegQuality = 0.9

    static let acceptedTypes: [UTType: String] = [
        .jpeg: "image/jpeg", .png: "image/png", .webP: "image/webp", .gif: "image/gif"
    ]

    static func prepare(contentsOf file: URL, crop: CGRect?, maxBytes: Int = maxBytes) throws -> PreparedUpload {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { throw ImageUploadError.unreadable }
        return try prepare(data, crop: crop, maxBytes: maxBytes)
    }

    static func prepare(_ data: Data, crop: CGRect?, maxBytes: Int = maxBytes) throws -> PreparedUpload {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { throw ImageUploadError.unreadable }
        let contentType = (CGImageSourceGetType(source) as String?).flatMap(UTType.init).flatMap { acceptedTypes[$0] }
        let animated = ImageSource.isAnimated(source)
        // Animations are never cropped; re-encoding would keep one frame.
        let crop = animated ? nil : crop
        if crop == nil, let contentType, data.count <= maxBytes {
            return PreparedUpload(data: data, contentType: contentType)
        }
        if animated, contentType != nil { throw ImageUploadError.tooLarge }

        guard var image = ImageSource.oriented(source) else { throw ImageUploadError.unreadable }
        if let crop {
            let rect = AutoCrop.pixelRect(crop, width: image.width, height: image.height)
            guard !rect.isEmpty, let cropped = image.cropping(to: rect) else { throw ImageUploadError.unreadable }
            image = cropped
        }
        if crop != nil, contentType == "image/png", let png = encode(image, as: .png), png.count <= maxBytes {
            return PreparedUpload(data: png, contentType: "image/png")
        }
        image = flattened(image) ?? image
        for quality in [jpegQuality, 0.8, 0.7, 0.6] {
            if let jpeg = encode(image, as: .jpeg, quality: quality), jpeg.count <= maxBytes {
                return PreparedUpload(data: jpeg, contentType: "image/jpeg")
            }
        }
        for _ in 0..<8 {
            guard let smaller = scaled(image, by: 0.75) else { break }
            image = smaller
            if let jpeg = encode(image, as: .jpeg, quality: 0.8), jpeg.count <= maxBytes {
                return PreparedUpload(data: jpeg, contentType: "image/jpeg")
            }
        }
        throw ImageUploadError.tooLarge
    }

    static func encode(_ image: CGImage, as type: UTType, quality: Double? = nil) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)
        else { return nil }
        var options: [CFString: Any] = [:]
        if let quality { options[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    /// JPEG has no alpha: composite transparent pixels onto white.
    private static func flattened(_ image: CGImage) -> CGImage? {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return image
        default: return redraw(image, width: image.width, height: image.height)
        }
    }

    private static func scaled(_ image: CGImage, by factor: Double) -> CGImage? {
        let width = Int(Double(image.width) * factor), height = Int(Double(image.height) * factor)
        guard width >= 1, height >= 1 else { return nil }
        return redraw(image, width: width, height: height)
    }

    private static func redraw(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

/// Copies a shared image into the extension's temporary directory, preferring
/// the original file over a decoded representation.
@MainActor
enum SharedImageLoader {
    static func load(_ provider: NSItemProvider, into directory: URL) async throws -> URL {
        let types = provider.registeredTypeIdentifiers.compactMap(UTType.init).filter { $0.conforms(to: .image) }
        for type in types {
            if let file = try? await copyFile(provider, type: type, into: directory) { return file }
        }
        let item = try await provider.loadItem(forTypeIdentifier: (types.first ?? .image).identifier)
        let destination = directory.appendingPathComponent(UUID().uuidString)
        switch item {
        case let url as URL where url.isFileURL:
            try FileManager.default.copyItem(at: url, to: destination)
        case let data as Data:
            try data.write(to: destination)
        case let image as UIImage:
            guard let data = pngData(image) else { throw ImageUploadError.unreadable }
            try data.write(to: destination)
        default:
            throw ImageUploadError.unreadable
        }
        return try validated(destination)
    }

    private static func copyFile(_ provider: NSItemProvider, type: UTType, into directory: URL) async throws -> URL {
        let destination = directory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(type.preferredFilenameExtension ?? "image")
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                // The provider deletes its file when this handler returns.
                continuation.resume(with: Result {
                    guard let url else { throw error ?? ImageUploadError.unreadable }
                    try FileManager.default.copyItem(at: url, to: destination)
                })
            }
        }
        return try validated(destination)
    }

    /// Copies a local file (for example from Files or the photo picker),
    /// keeping its original bytes. Handles security-scoped URLs.
    nonisolated static func copy(_ file: URL, into directory: URL) throws -> URL {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let destination = directory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(file.pathExtension.isEmpty ? "image" : file.pathExtension)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: file, to: destination)
        return try validated(destination)
    }

    private nonisolated static func validated(_ file: URL) throws -> URL {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceGetCount(source) > 0,
              CGImageSourceGetType(source) != nil else {
            try? FileManager.default.removeItem(at: file)
            throw ImageUploadError.unreadable
        }
        return file
    }

    /// Lossless and upright, since a decoded image has no original bytes.
    private static func pngData(_ image: UIImage) -> Data? {
        guard image.imageOrientation != .up else { return image.pngData() }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: image.size, format: format).pngData { _ in
            image.draw(at: .zero)
        }
    }
}

/// Preview and auto-crop analysis for one shared file, on downsampled images.
struct SharedImageAnalysis: @unchecked Sendable {
    let preview: CGImage
    let crop: CGRect?
    let animated: Bool

    static let analysisSize = 1024
    static let previewSize = 600

    static func analyze(_ file: URL, detectText: AutoCropTextDetector? = VisionTextDetector.detect) throws -> Self {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { throw ImageUploadError.unreadable }
        let animated = ImageSource.isAnimated(source)
        let crop: CGRect? = animated ? nil : ImageSource.thumbnail(source, maxPixelSize: analysisSize)
            .flatMap { AutoCrop.suggestion(for: $0, detectText: detectText) }
        guard let preview = ImageSource.thumbnail(source, maxPixelSize: previewSize) else {
            throw ImageUploadError.unreadable
        }
        return Self(preview: preview, crop: crop, animated: animated)
    }
}
