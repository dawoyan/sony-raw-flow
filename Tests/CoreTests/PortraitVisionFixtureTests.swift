import XCTest
import ImageIO
import Core
import Analysis
import Vision
import CoreVideo

final class PortraitVisionFixtureTests: XCTestCase {
    private func verify(_ name: String, x: Double, y: Double) throws {
        guard let directory = ProcessInfo.processInfo.environment["CLEAN_PORTRAIT_FIXTURES"] else { throw XCTSkip("Fixture directory not supplied") }
        let url = URL(fileURLWithPath: directory).appendingPathComponent(name)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary))
        let result = try SubjectVision.detect(in: image, point: MaskPoint(x: x, y: y))
        let mask = result.mask, bytes = [UInt8](mask.mask)
        let px = min(mask.width - 1, Int(x * Double(mask.width))), py = min(mask.height - 1, Int(y * Double(mask.height)))
        XCTAssertGreaterThan(bytes[py * mask.width + px], 0, "Selected point is not protected")
        let count = bytes.filter { $0 > 0 }.count
        XCTAssertGreaterThan(count, 100, "Subject mask unexpectedly empty")
        XCTAssertLessThan(count, mask.width * mask.height * 9 / 10, "Subject mask unexpectedly covers almost the whole image")
    }
    func testDog() throws { try verify("IMG_20260729_175239.jpg", x: 0.58, y: 0.55) }
    func testCat() throws { try verify("IMG_20230606_075240.jpg", x: 0.48, y: 0.48) }
    private func verifyBystanders(_ name: String, x: Double, y: Double) throws {
        guard let directory = ProcessInfo.processInfo.environment["CLEAN_PORTRAIT_FIXTURES"] else { throw XCTSkip("Fixture directory not supplied") }
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(URL(fileURLWithPath: directory).appendingPathComponent(name) as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary))
        let result = try SubjectVision.detectPortrait(in: image, point: MaskPoint(x: x, y: y))
        XCTAssertFalse(result.people.isEmpty, "No bystanders detected")
        let subject = [UInt8](result.subject.mask)
        for candidate in result.people { XCTAssertFalse(zip(subject, candidate.mask).contains { $0 > 0 && $1 > 0 }) }
    }
    func testSnowBystanders() throws { try verifyBystanders("IMG_20230204_131825.jpg", x: 0.84, y: 0.65) }
    func testTempleBystanders() throws { try verifyBystanders("_DAV7150.jpg", x: 0.2, y: 0.55) }
    func testBatchSelectsLargestForegroundInGroupPhoto() throws {
        guard let directory = ProcessInfo.processInfo.environment["CLEAN_PORTRAIT_FIXTURES"] else { throw XCTSkip("Fixture directory not supplied") }
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(URL(fileURLWithPath: directory).appendingPathComponent("_DAV7150.jpg") as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary))
        let point = try SubjectVision.largestForegroundPoint(in: image)
        XCTAssertLessThan(point.x, 0.34, "Largest instance was not the foreground person")
        let result = try SubjectVision.detectPortrait(in: image, point: point)
        XCTAssertFalse(result.people.isEmpty, "No other people proposed")
    }
}
