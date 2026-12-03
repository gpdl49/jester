import CoreGraphics
import Foundation
import ImageIO
import Vision

/// Recognized text in normalized coordinates of the analyzed image, with a
/// top-left origin.
struct AutoCropTextBox: Equatable, Sendable {
    let rect: CGRect
    let confidence: Float
}

typealias AutoCropTextDetector = @Sendable (CGImage) throws -> [AutoCropTextBox]

/// On-device auto-crop for shared screenshots and memes.
///
/// 1. Trims near-uniform borders (letterboxing and padding) on each edge.
/// 2. Ports the web's screenshot layout baseline
///    (`lib/media/auto-crop/layout.ts`): full-width top and bottom bars whose
///    colour changes at the same row in both outer columns.
/// 3. Vetoes any cut that crosses confident recognized text.
///
/// The image must already be EXIF-oriented (see `ImageSource.thumbnail`). The
/// result is a normalized rectangle with a top-left origin, or nil to abstain.
enum AutoCrop {
    static let sampleSize = 512
    /// Maximum per-channel difference from an edge's colour for a uniform line.
    static let borderTolerance = 20
    /// Share of a line's pixels that must match for it to count as uniform.
    static let borderCoverage = 0.98
    /// Ignore trims smaller than this fraction of the dimension.
    static let minimumTrim = 0.01
    /// Leave a border alone when confident text sits this close to its cut.
    static let textMargin = 0.02
    /// Layout baseline constants, identical to the web.
    static let edgeColorDistance = 24
    static let minimumBandFraction = 0.05
    static let maximumBandFraction = 0.3
    static let minimumTextConfidence: Float = 0.7
    /// Abstain if a crop would keep less than this fraction of either dimension.
    static let minimumKept = 0.2

    static func suggestion(for image: CGImage, detectText: AutoCropTextDetector?) -> CGRect? {
        guard let raster = Raster(image, maxDimension: sampleSize), raster.width >= 16, raster.height >= 16
        else { return nil }
        let width = Double(raster.width), height = Double(raster.height)

        var edges = raster.uniformBorders()
        guard edges.top + edges.bottom < raster.height * 9 / 10, edges.left + edges.right < raster.width * 9 / 10
        else { return nil }
        if Double(edges.top) < height * minimumTrim { edges.top = 0 }
        if Double(edges.bottom) < height * minimumTrim { edges.bottom = 0 }
        if Double(edges.left) < width * minimumTrim { edges.left = 0 }
        if Double(edges.right) < width * minimumTrim { edges.right = 0 }

        var bands = raster.layoutBands(inside: edges)
        guard edges.top + edges.bottom + edges.left + edges.right > 0 || bands != nil else { return nil }

        // Normalized cut positions.
        var top = Double(edges.top) / height, bottom = 1 - Double(edges.bottom) / height
        var left = Double(edges.left) / width, right = 1 - Double(edges.right) / width

        if let detectText {
            guard let boxes = try? detectText(image) else { return nil }
            let text = boxes.filter { $0.confidence >= minimumTextConfidence }
            func overlapsX(_ box: CGRect) -> Bool { box.maxX > left && box.minX < right }
            func overlapsY(_ box: CGRect) -> Bool { box.maxY > top && box.minY < bottom }
            // Border cuts: no text may cross the cut or sit within the margin
            // inside it. Text touching a cut is more likely caption than padding.
            if top > 0, text.contains(where: { overlapsX($0.rect) && $0.rect.maxY > top && $0.rect.minY < top + textMargin }) {
                top = 0
            }
            if bottom < 1, text.contains(where: { overlapsX($0.rect) && $0.rect.minY < bottom && $0.rect.maxY > bottom - textMargin }) {
                bottom = 1
            }
            if left > 0, text.contains(where: { overlapsY($0.rect) && $0.rect.maxX > left && $0.rect.minX < left + textMargin }) {
                left = 0
            }
            if right < 1, text.contains(where: { overlapsY($0.rect) && $0.rect.minX < right && $0.rect.maxX > right - textMargin }) {
                right = 1
            }
            // The layout bands were measured inside the trimmed borders. If a
            // border was vetoed, they no longer apply.
            if (top, bottom, left, right) != (Double(edges.top) / height, 1 - Double(edges.bottom) / height,
                                              Double(edges.left) / width, 1 - Double(edges.right) / width) {
                bands = nil
            }
            if let current = bands {
                let cutTop = top + Double(current.top) / height
                let cutBottom = bottom - Double(current.bottom) / height
                let crosses = text.contains { box in
                    overlapsX(box.rect) && ((box.rect.minY < cutTop && cutTop < box.rect.maxY)
                        || (box.rect.minY < cutBottom && cutBottom < box.rect.maxY))
                }
                if crosses { bands = nil }
            }
        }

        if let bands {
            top += Double(bands.top) / height
            bottom -= Double(bands.bottom) / height
        }
        let crop = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        guard crop.width < 1 - minimumTrim / 2 || crop.height < 1 - minimumTrim / 2 else { return nil }
        guard crop.width >= minimumKept, crop.height >= minimumKept else { return nil }
        return crop
    }

    /// Pixel rectangle for a normalized crop, clamped to the image.
    static func pixelRect(_ crop: CGRect, width: Int, height: Int) -> CGRect {
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        return CGRect(x: crop.minX * Double(width), y: crop.minY * Double(height),
                      width: crop.width * Double(width), height: crop.height * Double(height))
            .integral.intersection(bounds)
    }
}

/// Packed 8-bit sRGB samples of a downsampled image.
private struct Raster {
    struct Edges {
        var top = 0, bottom = 0, left = 0, right = 0
    }

    let width: Int
    let height: Int
    private let pixels: [UInt8]

    init?(_ image: CGImage, maxDimension: Int) {
        let scale = min(1, Double(maxDimension) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = buffer.withUnsafeMutableBytes { bytes -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            // Transparent padding reads as white, like most viewers show it.
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            // Nearest-neighbour sampling, matching the web baseline.
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.width = width
        self.height = height
        pixels = buffer
    }

    /// Row 0 is the top of the image.
    private func offset(_ x: Int, _ y: Int) -> Int { (y * width + x) * 4 }

    private func difference(_ a: Int, _ b: Int) -> Int {
        max(abs(Int(pixels[a]) - Int(pixels[b])), abs(Int(pixels[a + 1]) - Int(pixels[b + 1])),
            abs(Int(pixels[a + 2]) - Int(pixels[b + 2])))
    }

    private func uniform(_ points: some Collection<(Int, Int)>, reference: Int) -> Bool {
        var matching = 0
        for (x, y) in points where difference(offset(x, y), reference) <= AutoCrop.borderTolerance { matching += 1 }
        return Double(matching) >= Double(points.count) * AutoCrop.borderCoverage
    }

    /// Consecutive uniform rows and columns from each edge. Rows span the full
    /// width; columns span the rows left after trimming the top and bottom.
    func uniformBorders() -> Edges {
        var edges = Edges()
        let maxRows = height / 2, maxColumns = width / 2
        func rows(from start: Int, step: Int) -> Int {
            let reference = offset(0, start)
            var count = 0
            while count < maxRows, uniform((0..<width).lazy.map { ($0, start + step * count) }, reference: reference) {
                count += 1
            }
            return count
        }
        edges.top = rows(from: 0, step: 1)
        edges.bottom = rows(from: height - 1, step: -1)
        let span = edges.top..<max(edges.top + 1, height - edges.bottom)
        func columns(from start: Int, step: Int) -> Int {
            let reference = offset(start, span.lowerBound)
            var count = 0
            while count < maxColumns, uniform(span.lazy.map { (start + step * count, $0) }, reference: reference) {
                count += 1
            }
            return count
        }
        edges.left = columns(from: 0, step: 1)
        edges.right = columns(from: width - 1, step: -1)
        return edges
    }

    /// The web layout baseline within the region left by `edges`: both outer
    /// columns must change colour at the same row after a stable band, at the
    /// top and at the bottom. Returns band heights in rows, or nil.
    func layoutBands(inside edges: Edges) -> (top: Int, bottom: Int)? {
        let firstRow = edges.top, lastRow = height - 1 - edges.bottom
        let columns = [edges.left, width - 1 - edges.right]
        let regionHeight = lastRow - firstRow + 1
        guard regionHeight >= 16, columns[1] > columns[0] else { return nil }
        let minimum = Int((Double(regionHeight) * AutoCrop.minimumBandFraction).rounded(.up))
        let maximum = Int((Double(regionHeight) * AutoCrop.maximumBandFraction).rounded(.down))
        func band(from start: Int, step: Int) -> Int {
            for rows in stride(from: 1, through: maximum, by: 1) {
                let y = start + rows * step
                let changed = columns.map { x in difference(offset(x, y), offset(x, start)) >= AutoCrop.edgeColorDistance }
                if changed.contains(true) {
                    return rows >= minimum && !changed.contains(false) ? rows : 0
                }
            }
            return 0
        }
        let top = band(from: firstRow, step: 1)
        let bottom = band(from: lastRow, step: -1)
        guard top > 0, bottom > 0 else { return nil }
        return (top, bottom)
    }
}

enum ImageSource {
    /// An EXIF-oriented image no larger than `maxPixelSize`, decoded without
    /// loading the full-resolution bitmap.
    static func thumbnail(_ source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ] as CFDictionary)
    }

    /// The full-resolution, EXIF-oriented image.
    static func oriented(_ source: CGImageSource) -> CGImage? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return thumbnail(source, maxPixelSize: max(width, height))
    }

    static func isAnimated(_ source: CGImageSource) -> Bool {
        CGImageSourceGetCount(source) > 1
    }
}

enum VisionTextDetector {
    /// Text recognition on an `.up`-oriented image. The fast level reports a
    /// fixed 0.5 confidence for clearly legible text, so the 0.7 veto cutoff
    /// would never apply. The accurate level reports usable confidences.
    static let detect: AutoCropTextDetector = { image in
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        return (request.results ?? []).map { observation in
            let box = observation.boundingBox
            // Vision uses a bottom-left origin.
            return AutoCropTextBox(rect: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height),
                                   confidence: observation.confidence)
        }
    }
}
