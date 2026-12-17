import XCTest
import AVFoundation
@testable import safari

final class RegressionTests: XCTestCase {
    func testOutputBoundaries() {
        for sep in ["\u{2028}", "\u{2029}"] {
            let output = Tools.recordLines("# first" + sep + "second", playwright: true)
            XCTAssertFalse(output.text.contains(sep))
        }
        for url in ["file:///tmp/x", "about:blank", "data:,test", "https:", "tel:123"] {
            XCTAssertFalse(Tools.allowedPopup(url))
        }
        XCTAssertTrue(Tools.allowedPopup("https://example.org/"))
        XCTAssertFalse(Capture.onScreen(-1))
        XCTAssertNil(Capture.window(Int.max))
        XCTAssertThrowsError(try CLI.parse(["t1", "select", "e1", "foo", "--os"]))
    }

    func testPublication() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let dest = dir.appendingPathComponent("existing.mp4").path
        let tmp = dir.appendingPathComponent("new.mp4").path
        try "old".write(toFile: dest, atomically: true, encoding: .utf8)
        try "new".write(toFile: tmp, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try Video.publish(tmp, to: dest, original: nil))
        XCTAssertEqual(try String(contentsOfFile: dest), "old")
        XCTAssertThrowsError(try Video.validate(URL(fileURLWithPath: dest)))
        try Video.publish(tmp, to: dest, original: Video.identity(dest))
        XCTAssertEqual(try String(contentsOfFile: dest), "new")
        try fm.createSymbolicLink(atPath: tmp, withDestinationPath: dest)
        XCTAssertThrowsError(try Video.identity(tmp))
        let folder = dir.appendingPathComponent("folder.mp4")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        XCTAssertThrowsError(try Video.identity(folder.path))
    }

    func testStillVideo() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let rec = try Video.Recorder(out: url, width: 400, height: 250)
        var image: CVPixelBuffer?
        CVPixelBufferCreate(nil, 400, 250, kCVPixelFormatType_32BGRA, nil, &image)
        let pixel = try XCTUnwrap(image)
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixel, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: 30, timescale: 1), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixel, formatDescription: try XCTUnwrap(format), sampleTiming: &timing, sampleBufferOut: &sample)
        let buffer = try XCTUnwrap(sample)
        rec.q.sync { rec.accept(buffer) }
        let seconds = try rec.finish(at: rec.firstTime + 8)
        XCTAssertEqual(seconds, 8, accuracy: 1.0 / 30)
    }
}
