import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import UIKit
import XCTest
@testable import Jester

/// Synthetic images drawn with a top-left origin.
enum Canvas {
    static func image(width: Int, height: Int, background: CGColor = gray(0),
                      _ draw: (CGContext) -> Void = { _ in }) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(background)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(context)
        return context.makeImage()!
    }

    static func gray(_ value: CGFloat) -> CGColor { CGColor(srgbRed: value, green: value, blue: value, alpha: 1) }

    /// Busy content: a red and blue checkerboard, never uniform along a line.
    static func checker(_ context: CGContext, _ rect: CGRect, size: CGFloat = 8) {
        var y = rect.minY
        var row = 0
        while y < rect.maxY {
            var x = rect.minX
            var column = row
            while x < rect.maxX {
                context.setFillColor(column % 2 == 0 ? CGColor(srgbRed: 0.9, green: 0.2, blue: 0.2, alpha: 1)
                                                     : CGColor(srgbRed: 0.1, green: 0.3, blue: 0.9, alpha: 1))
                context.fill(CGRect(x: x, y: y, width: min(size, rect.maxX - x), height: min(size, rect.maxY - y)))
                x += size
                column += 1
            }
            y += size
            row += 1
        }
    }

    static func encoded(_ image: CGImage, as type: UTType, orientation: Int? = nil) -> Data {
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)!
        var options: [CFString: Any] = [:]
        if let orientation { options[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    /// A 256 × 512 phone screenshot: a 52-row header, content, and a 102-row
    /// tab bar. The bars hold icons so they are not uniform borders.
    static func screenshot() -> CGImage {
        image(width: 256, height: 512, background: gray(0.15)) { context in
            context.setFillColor(gray(0.95))
            context.fill(CGRect(x: 100, y: 4, width: 56, height: 40))
            context.fill(CGRect(x: 40, y: 420, width: 176, height: 89))
            checker(context, CGRect(x: 0, y: 52, width: 256, height: 358))
        }
    }
}

final class AutoCropTests: XCTestCase {
    private func assertRect(_ actual: CGRect?, _ expected: CGRect, accuracy: Double = 0.012,
                            file: StaticString = #filePath, line: UInt = #line) {
        guard let actual else { return XCTFail("Expected a crop", file: file, line: line) }
        XCTAssertEqual(actual.minX, expected.minX, accuracy: accuracy, "minX", file: file, line: line)
        XCTAssertEqual(actual.minY, expected.minY, accuracy: accuracy, "minY", file: file, line: line)
        XCTAssertEqual(actual.maxX, expected.maxX, accuracy: accuracy, "maxX", file: file, line: line)
        XCTAssertEqual(actual.maxY, expected.maxY, accuracy: accuracy, "maxY", file: file, line: line)
    }

    private func text(_ rect: CGRect, confidence: Float = 0.9) -> AutoCropTextDetector {
        { _ in [AutoCropTextBox(rect: rect, confidence: confidence)] }
    }

    func testTrimsLetterboxBars() {
        let image = Canvas.image(width: 400, height: 600) { Canvas.checker($0, CGRect(x: 0, y: 100, width: 400, height: 400)) }
        assertRect(AutoCrop.suggestion(for: image, detectText: nil), CGRect(x: 0, y: 1.0 / 6, width: 1, height: 4.0 / 6))
    }

    func testTrimsPaddingOnAllFourEdges() {
        let image = Canvas.image(width: 500, height: 500, background: Canvas.gray(1)) {
            Canvas.checker($0, CGRect(x: 50, y: 80, width: 400, height: 340))
        }
        assertRect(AutoCrop.suggestion(for: image, detectText: { _ in [] }),
                   CGRect(x: 0.1, y: 0.16, width: 0.8, height: 0.68))
    }

    func testIgnoresTinyBordersAndAlreadyCroppedImages() {
        let thin = Canvas.image(width: 500, height: 500) { Canvas.checker($0, CGRect(x: 2, y: 2, width: 496, height: 496)) }
        XCTAssertNil(AutoCrop.suggestion(for: thin, detectText: nil))
        let full = Canvas.image(width: 300, height: 400) { Canvas.checker($0, CGRect(x: 0, y: 0, width: 300, height: 400)) }
        XCTAssertNil(AutoCrop.suggestion(for: full, detectText: nil))
    }

    func testAbstainsOnUniformImage() {
        XCTAssertNil(AutoCrop.suggestion(for: Canvas.image(width: 300, height: 300), detectText: nil))
    }

    func testLayoutBaselineRemovesScreenshotChrome() {
        assertRect(AutoCrop.suggestion(for: Canvas.screenshot(), detectText: { _ in [] }),
                   CGRect(x: 0, y: 52.0 / 512, width: 1, height: 358.0 / 512))
    }

    func testLayoutNeedsBothBars() {
        let header = Canvas.image(width: 256, height: 512, background: Canvas.gray(0.15)) { context in
            context.setFillColor(Canvas.gray(0.95))
            context.fill(CGRect(x: 100, y: 4, width: 56, height: 40))
            Canvas.checker(context, CGRect(x: 0, y: 52, width: 256, height: 460))
        }
        XCTAssertNil(AutoCrop.suggestion(for: header, detectText: nil))
    }

    func testConfidentTextCrossingACutVetoesIt() {
        let crossing = CGRect(x: 0.2, y: 0.08, width: 0.6, height: 0.06)
        XCTAssertNil(AutoCrop.suggestion(for: Canvas.screenshot(), detectText: text(crossing)))
        // Low-confidence text and text wholly inside a removed band do not veto.
        XCTAssertNotNil(AutoCrop.suggestion(for: Canvas.screenshot(), detectText: text(crossing, confidence: 0.5)))
        XCTAssertNotNil(AutoCrop.suggestion(for: Canvas.screenshot(),
                                            detectText: text(CGRect(x: 0.2, y: 0.85, width: 0.6, height: 0.05))))
        // A crossing box outside the kept columns does not matter.
        let letterbox = Canvas.image(width: 600, height: 400) { Canvas.checker($0, CGRect(x: 100, y: 0, width: 400, height: 400)) }
        assertRect(AutoCrop.suggestion(for: letterbox, detectText: text(CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.1))),
                   CGRect(x: 1.0 / 6, y: 0, width: 4.0 / 6, height: 1))
    }

    func testTextAgainstPaddingKeepsThatEdge() {
        // White padding above a caption: trimming to the text would crowd it.
        let image = Canvas.image(width: 500, height: 500, background: Canvas.gray(1)) {
            Canvas.checker($0, CGRect(x: 0, y: 60, width: 500, height: 340))
        }
        assertRect(AutoCrop.suggestion(for: image, detectText: { _ in [] }), CGRect(x: 0, y: 0.12, width: 1, height: 0.68))
        let caption = CGRect(x: 0.3, y: 0.125, width: 0.4, height: 0.05)
        assertRect(AutoCrop.suggestion(for: image, detectText: text(caption)), CGRect(x: 0, y: 0, width: 1, height: 0.8))
    }

    func testDetectorFailureAbstains() {
        struct Failure: Error {}
        XCTAssertNil(AutoCrop.suggestion(for: Canvas.screenshot(), detectText: { _ in throw Failure() }))
    }

    func testRespectsEXIFOrientation() throws {
        // Stored landscape with bars left and right; orientation 6 displays it
        // rotated a quarter turn, so the bars are at the top and bottom.
        let stored = Canvas.image(width: 600, height: 400) { Canvas.checker($0, CGRect(x: 100, y: 0, width: 400, height: 400)) }
        let data = Canvas.encoded(stored, as: .jpeg, orientation: 6)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let oriented = try XCTUnwrap(ImageSource.thumbnail(source, maxPixelSize: 1024))
        XCTAssertEqual([oriented.width, oriented.height], [400, 600])
        assertRect(AutoCrop.suggestion(for: oriented, detectText: nil), CGRect(x: 0, y: 1.0 / 6, width: 1, height: 4.0 / 6))
    }

    func testVisionBoxesUseTopLeftOrigin() throws {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let rendered = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 400), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
            ("WHEN THE BUILD PASSES" as NSString).draw(at: CGPoint(x: 40, y: 40), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 40), .foregroundColor: UIColor.black
            ])
        }
        let image = try XCTUnwrap(rendered.cgImage)
        let boxes: [AutoCropTextBox]
        do { boxes = try VisionTextDetector.detect(image) } catch {
            throw XCTSkip("Vision text recognition is unavailable here: \(error)")
        }
        let box = try XCTUnwrap(boxes.max { $0.confidence < $1.confidence })
        XCTAssertGreaterThanOrEqual(box.confidence, AutoCrop.minimumTextConfidence)
        XCTAssertLessThan(box.rect.minY, 0.3)
        XCTAssertGreaterThan(box.rect.minY, 0.02)
    }

    func testAnalysisSkipsAnimationsAndDownsamplesPreview() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let still = directory.appendingPathComponent("still.png")
        let big = Canvas.image(width: 1600, height: 2400) { Canvas.checker($0, CGRect(x: 0, y: 400, width: 1600, height: 1600), size: 32) }
        try Canvas.encoded(big, as: .png).write(to: still)
        let analysis = try SharedImageAnalysis.analyze(still, detectText: nil)
        XCTAssertLessThanOrEqual(max(analysis.preview.width, analysis.preview.height), SharedImageAnalysis.previewSize)
        assertRect(analysis.crop, CGRect(x: 0, y: 1.0 / 6, width: 1, height: 4.0 / 6))

        let animation = directory.appendingPathComponent("animation.gif")
        try UploadFixtures.animatedGIF(frames: [big, big]).write(to: animation)
        let animated = try SharedImageAnalysis.analyze(animation, detectText: nil)
        XCTAssertTrue(animated.animated)
        XCTAssertNil(animated.crop)
    }
}
