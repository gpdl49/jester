import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Jester

enum UploadFixtures {
    static let uploadID = "0190a4b2-7c3d-7e5f-8a9b-0c1d2e3f4a5b"
    static let mediaHost = "objects.example.invalid"

    static func animatedGIF(frames: [CGImage]) -> Data {
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, UTType.gif.identifier as CFString, frames.count, nil)!
        for frame in frames {
            CGImageDestinationAddImage(destination, frame, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]
            ] as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    static func properties(_ data: Data) -> (type: String?, width: Int?, height: Int?, frames: Int) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return (nil, nil, nil, 0) }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return (CGImageSourceGetType(source) as String?, properties?[kCGImagePropertyPixelWidth] as? Int,
                properties?[kCGImagePropertyPixelHeight] as? Int, CGImageSourceGetCount(source))
    }

    static func upload(status: String = "pending") -> String {
        """
        {"id":"\(uploadID)","contentType":"image/png","size":4,"status":"\(status)","memeId":null,
        "error":null,"createdAt":"2030-03-10T07:00:00.000Z"}
        """
    }

    static func created(url: String = "https://\(mediaHost)/uploads/\(uploadID)?X-Amz-Signature=fixture",
                        headers: String = #"{"Content-Type":"image/png"}"#) -> String {
        #"{"upload":\#(upload()),"uploadUrl":"\#(url)","uploadHeaders":\#(headers)}"#
    }
}

private actor UploadScript: HTTPTransport {
    typealias Step = @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)
    private var steps: [Step]
    private(set) var requests: [URLRequest] = []

    init(_ steps: [Step]) { self.steps = steps }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        guard !steps.isEmpty else {
            XCTFail("Unexpected request to \(request.url?.absoluteString ?? "")")
            throw JesterError.invalidResponse
        }
        return try steps.removeFirst()(request)
    }
}

private struct FixedTokens: AccessTokenProviding {
    func accessToken(replacing rejectedToken: String?) async throws -> String { "fixture" }
}

final class UploadEncoderTests: XCTestCase {
    private let still = Canvas.image(width: 300, height: 200) { Canvas.checker($0, CGRect(x: 0, y: 50, width: 300, height: 100)) }
    private let crop = CGRect(x: 0, y: 0.25, width: 1, height: 0.5)

    func testUncroppedAcceptedFormatsKeepOriginalBytes() throws {
        for (type, mime) in [(UTType.png, "image/png"), (.jpeg, "image/jpeg"), (.gif, "image/gif")] {
            let data = Canvas.encoded(still, as: type)
            let prepared = try UploadEncoder.prepare(data, crop: nil)
            XCTAssertEqual(prepared.contentType, mime)
            XCTAssertEqual(prepared.data, data)
        }
    }

    func testAnimatedGIFIsNeverCropped() throws {
        let data = UploadFixtures.animatedGIF(frames: [still, Canvas.image(width: 300, height: 200)])
        let prepared = try UploadEncoder.prepare(data, crop: crop)
        XCTAssertEqual(prepared.contentType, "image/gif")
        XCTAssertEqual(prepared.data, data)
        XCTAssertThrowsError(try UploadEncoder.prepare(data, crop: crop, maxBytes: data.count - 1)) {
            XCTAssertEqual($0 as? ImageUploadError, .tooLarge)
        }
    }

    func testCroppedPNGStaysPNGAndOthersBecomeJPEG() throws {
        let png = try UploadEncoder.prepare(Canvas.encoded(still, as: .png), crop: crop)
        XCTAssertEqual(png.contentType, "image/png")
        let pngInfo = UploadFixtures.properties(png.data)
        XCTAssertEqual(pngInfo.type, UTType.png.identifier)
        XCTAssertEqual([pngInfo.width, pngInfo.height], [300, 100])

        let jpeg = try UploadEncoder.prepare(Canvas.encoded(still, as: .gif), crop: crop)
        XCTAssertEqual(jpeg.contentType, "image/jpeg")
        let jpegInfo = UploadFixtures.properties(jpeg.data)
        XCTAssertEqual(jpegInfo.type, UTType.jpeg.identifier)
        XCTAssertEqual([jpegInfo.width, jpegInfo.height], [300, 100])
    }

    func testUnsupportedFormatsBecomeJPEG() throws {
        // TIFF stands in for HEIC, which the simulator may not be able to encode.
        let prepared = try UploadEncoder.prepare(Canvas.encoded(still, as: .tiff), crop: nil)
        XCTAssertEqual(prepared.contentType, "image/jpeg")
        XCTAssertEqual(UploadFixtures.properties(prepared.data).type, UTType.jpeg.identifier)
    }

    func testCropUsesEXIFOrientedPixels() throws {
        let data = Canvas.encoded(still, as: .jpeg, orientation: 6)
        let prepared = try UploadEncoder.prepare(data, crop: CGRect(x: 0, y: 0, width: 1, height: 0.5))
        let info = UploadFixtures.properties(prepared.data)
        XCTAssertEqual([info.width, info.height], [200, 150])
    }

    func testOversizedImagesAreReencodedWithinLimit() throws {
        let noisy = Canvas.image(width: 400, height: 400) { context in
            for y in 0..<400 {
                for x in stride(from: 0, to: 400, by: 2) {
                    context.setFillColor(CGColor(srgbRed: .random(in: 0...1), green: .random(in: 0...1),
                                                 blue: .random(in: 0...1), alpha: 1))
                    context.fill(CGRect(x: x, y: y, width: 2, height: 1))
                }
            }
        }
        let data = Canvas.encoded(noisy, as: .png)
        let limit = data.count / 4
        let prepared = try UploadEncoder.prepare(data, crop: nil, maxBytes: limit)
        XCTAssertEqual(prepared.contentType, "image/jpeg")
        XCTAssertLessThanOrEqual(prepared.data.count, limit)
        let cropped = try UploadEncoder.prepare(data, crop: crop, maxBytes: limit)
        XCTAssertEqual(cropped.contentType, "image/jpeg")
        XCTAssertLessThanOrEqual(cropped.data.count, limit)
        XCTAssertThrowsError(try UploadEncoder.prepare(data, crop: nil, maxBytes: 64)) {
            XCTAssertEqual($0 as? ImageUploadError, .tooLarge)
        }
    }

    func testUnreadableDataIsRejected() {
        XCTAssertThrowsError(try UploadEncoder.prepare(Data("not an image".utf8), crop: nil)) {
            XCTAssertEqual($0 as? ImageUploadError, .unreadable)
        }
    }

    @MainActor
    func testLoaderKeepsOriginalFileBytesAndHandlesDecodedImages() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let gif = UploadFixtures.animatedGIF(frames: [still, still])
        let original = directory.appendingPathComponent("shared.gif")
        try gif.write(to: original)
        let fileProvider = try XCTUnwrap(NSItemProvider(contentsOf: original))
        let copied = try await SharedImageLoader.load(fileProvider, into: directory)
        XCTAssertEqual(try Data(contentsOf: copied), gif)

        let imageProvider = NSItemProvider(object: UIImage(cgImage: still))
        let decoded = try await SharedImageLoader.load(imageProvider, into: directory)
        let info = UploadFixtures.properties(try Data(contentsOf: decoded))
        XCTAssertEqual([info.width, info.height], [300, 200])
    }
}

final class UploadAPITests: XCTestCase {
    private func api(_ script: UploadScript) -> JesterAPI {
        JesterAPI(session: JesterSession(origin: Fixture.origin, mediaHost: UploadFixtures.mediaHost, tokens: FixedTokens()),
                  transport: script)
    }

    private static func json(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    func testUploadCreatesPutsWithoutCredentialsAndCompletes() async throws {
        let bytes = Data([0x89, 0x50, 0x4E, 0x47])
        let script = UploadScript([
            { request in
                XCTAssertEqual(request.url?.absoluteString, "https://jester.example.invalid/api/uploads")
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
                let body = try Self.json(request)
                XCTAssertEqual(body["contentType"] as? String, "image/png")
                XCTAssertEqual(body["size"] as? Int, 4)
                return Fixture.reply(request, UploadFixtures.created(), status: 201)
            },
            { request in
                XCTAssertEqual(request.httpMethod, "PUT")
                XCTAssertEqual(request.url?.host, UploadFixtures.mediaHost)
                XCTAssertEqual(request.url?.query, "X-Amz-Signature=fixture")
                XCTAssertEqual(request.allHTTPHeaderFields, ["Content-Type": "image/png"])
                XCTAssertFalse(request.httpShouldHandleCookies)
                XCTAssertEqual(request.httpBody, bytes)
                return Fixture.reply(request, status: 200)
            },
            { request in
                XCTAssertEqual(request.url?.path, "/api/uploads/\(UploadFixtures.uploadID)/complete")
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
                XCTAssertNil(request.httpBody)
                return Fixture.reply(request, UploadFixtures.upload(status: "complete"))
            }
        ])
        let upload = try await api(script).upload(data: bytes, contentType: "image/png")
        XCTAssertEqual(upload.id, UploadFixtures.uploadID)
        XCTAssertEqual(upload.status, "complete")
        let requests = await script.requests
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == nil })
    }

    func testGroupedPanelDoesNotPutBytesWhenServerIgnoresItsSlot() async throws {
        let slot = HardSetSlot(id: UUID(), count: 3, position: 1)
        let script = UploadScript([{ request in
            let body = try Self.json(request)
            let group = try XCTUnwrap(body["hardSet"] as? [String: Any])
            XCTAssertEqual(group["id"] as? String, slot.id.uuidString)
            XCTAssertEqual(group["count"] as? Int, 3)
            XCTAssertEqual(group["position"] as? Int, 1)
            return Fixture.reply(request, UploadFixtures.created(), status: 201)
        }])
        do {
            _ = try await api(script).upload(data: Data([1, 2, 3, 4]), contentType: "image/png", hardSet: slot)
            XCTFail("A grouped upload requires acknowledgement of the slot")
        } catch let error as JesterError {
            XCTAssertEqual(error, .rejected(status: 409, code: nil, message: "This Jester server does not support grouped uploads yet."))
        }
        let requests = await script.requests
        XCTAssertEqual(requests.count, 1)
    }

    func testUploadOnlyPutsToTheExactHTTPSMediaHost() async throws {
        let host = UploadFixtures.mediaHost
        for url in ["https://\(host).attacker.invalid/upload", "http://\(host)/upload", "https://\(host):444/upload",
                    "https://user@\(host)/upload", "https://jester.example.invalid/upload", "/relative"] {
            let script = UploadScript([{ Fixture.reply($0, UploadFixtures.created(url: url), status: 201) }])
            do {
                _ = try await api(script).upload(data: Data([1]), contentType: "image/png")
                XCTFail("Uploaded to \(url)")
            } catch { XCTAssertEqual(error as? JesterError, .invalidResponse) }
            let count = await script.requests.count
            XCTAssertEqual(count, 1)
        }
        let credentialed = UploadScript([{
            Fixture.reply($0, UploadFixtures.created(headers: #"{"Content-Type":"image/png","Authorization":"x"}"#),
                          status: 201)
        }])
        do {
            _ = try await api(credentialed).upload(data: Data([1]), contentType: "image/png")
            XCTFail("Sent credentials to storage")
        } catch { XCTAssertEqual(error as? JesterError, .invalidResponse) }
    }

    func testUploadMapsServerAndStorageErrors() async throws {
        for (code, message) in [("unsupported_format", "Unsupported image format"), ("too_large", "File exceeds 25 MiB limit")] {
            let script = UploadScript([{
                Fixture.reply($0, #"{"error":"\#(code)","message":"\#(message)"}"#, status: 422)
            }])
            do {
                _ = try await api(script).upload(data: Data([1]), contentType: "image/heic")
                XCTFail("Expected rejection")
            } catch {
                XCTAssertEqual(error as? JesterError, .rejected(status: 422, code: code, message: message))
            }
        }

        let denied = UploadScript([
            { Fixture.reply($0, UploadFixtures.created(), status: 201) },
            { Fixture.reply($0, "<Error><Code>AccessDenied</Code></Error>", status: 403) }
        ])
        do {
            _ = try await api(denied).upload(data: Data([1]), contentType: "image/png")
            XCTFail("Expected storage failure")
        } catch { XCTAssertEqual(error as? JesterError, .uploadFailed) }
        let deniedCount = await denied.requests.count
        XCTAssertEqual(deniedCount, 2)

        let mismatch = UploadScript([
            { Fixture.reply($0, UploadFixtures.created(), status: 201) },
            { Fixture.reply($0, status: 200) },
            { Fixture.reply($0, #"{"error":"conflict","message":"Size mismatch"}"#, status: 409) }
        ])
        do {
            _ = try await api(mismatch).upload(data: Data([1]), contentType: "image/png")
            XCTFail("Expected conflict")
        } catch {
            XCTAssertEqual(error as? JesterError, .rejected(status: 409, code: "conflict", message: "Size mismatch"))
        }
    }
}
