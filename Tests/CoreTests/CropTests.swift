import XCTest
import CoreGraphics
import Core
import ImageIO
@testable import Imaging
@testable import Analysis
@testable import ExportKit

final class CropTests: XCTestCase {
    func testOldRecipesHaveNoCropAndNewOnesPersist() throws {
        let old = try JSONDecoder().decode(EditRecipe.self, from: Data("{\"version\":1}".utf8))
        XCTAssertNil(old.crop); XCTAssertEqual(old.straighten, 0)
        var recipe = EditRecipe()
        recipe.crop = CropRegion(x: 0.1, y: 0.2, width: 0.5, height: 0.6); recipe.straighten = -3.5
        XCTAssertEqual(try JSONDecoder().decode(EditRecipe.self, from: JSONEncoder().encode(recipe)), recipe)
    }

    func testStraightenedCropHasNoEmptyCorners() {
        for degrees in [-15.0, -4, 0.5, 15] {
            let crop = CropMath.fitted(.full, degrees: degrees, width: 7000, height: 4600)
            XCTAssertTrue(CropMath.isInside(crop, degrees: degrees, width: 7000, height: 4600))
            XCTAssertGreaterThan(crop.width, 0.5)
        }
    }

    func testRatioUsesPixelAspect() {
        let crop = CropMath.withRatio(1, in: .full, width: 6000, height: 4000)
        XCTAssertEqual(crop.width * 6000, crop.height * 4000, accuracy: 1e-6)
        XCTAssertEqual(crop.height, 1, accuracy: 1e-9)
    }

    /// A red dot right of center must move down when the photo turns clockwise.
    func testStraightenDirectionAndCropPosition() throws {
        let size = 200
        var bytes = [UInt8](repeating: 255, count: size * size * 4)
        for y in 0..<size { for x in 0..<size {
            let dot = hypot(Double(x) - 160, Double(y) - 100) < 6
            for c in 0..<3 { bytes[(y * size + x) * 4 + c] = dot && c == 0 ? 255 : 0 }
        } }
        let source = try RetouchBitmap.image(RetouchPixels(width: size, height: size, rgba: bytes))
        var recipe = EditRecipe()
        recipe.straighten = 15
        recipe.crop = CropRegion(x: 0.2, y: 0.2, width: 0.6, height: 0.6)
        let result = try RetouchBitmap.pixels(try CropRenderer.apply(source, recipe: recipe))
        XCTAssertEqual(result.width, 120); XCTAssertEqual(result.height, 120)
        // Center (100, 100) plus (60, 0) turned 15 degrees, less the crop origin (40, 40).
        let x = Int(60 + 60 * cos(15 * Double.pi / 180)), y = Int(60 + 60 * sin(15 * Double.pi / 180))
        XCTAssertGreaterThan(result.rgba[(y * 120 + min(119, x)) * 4], 200)
    }
}

final class TagTests: XCTestCase {
    func testTagTextAndSearch() {
        XCTAssertEqual(PhotoTags.parse(" Dog, snow;dog ,, yard"), ["Dog", "snow", "yard"])
        XCTAssertEqual(PhotoTags.parse(PhotoTags.stored(["german shepherd", "snow"])), ["german shepherd", "snow"])
        XCTAssertTrue(PhotoTags.matches(search: "DOG 7726", filename: "_DAV7726.ARW", tags: ["dog", "snow"]))
        XCTAssertFalse(PhotoTags.matches(search: "dog beach", filename: "_DAV7726.ARW", tags: ["dog", "snow"]))
    }
    func testExportNameUsesDateTagAndPosition() throws {
        let parts = DateComponents(year: 2026, month: 12, day: 23, hour: 11, minute: 26, second: 48)
        let date = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: parts))
        XCTAssertEqual(PhotoTags.exportName(date: date, tag: "German Shepherd", position: 1), "2026-12-23_11-26-48_german-shepherd.jpg")
        XCTAssertEqual(PhotoTags.exportName(date: date, tag: nil, position: 3), "2026-12-23_11-26-48_3.jpg")
        XCTAssertEqual(PhotoTags.exportName(date: date, tag: "../a", position: 1), "2026-12-23_11-26-48_a.jpg")
    }
    func testSpecificTagsComeFirstAndExistingOnesStay() {
        let tags = PhotoTagger.combine(existing: ["Rex"], animals: ["dog"], hasPeople: false, labels: ["animal", "structure", "snow", "dog", "chain_link_fence"])
        XCTAssertEqual(tags, ["Rex", "dog", "snow", "chain link fence", "animal"])
    }
    func testExportWritesKeywords() {
        var properties: [CFString: Any] = [kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCKeywords: ["old"]] as [CFString: Any]]
        JPEGExporter.addTags(["dog", "snow"], to: &properties)
        let iptc = properties[kCGImagePropertyIPTCDictionary] as? [CFString: Any]
        XCTAssertEqual(iptc?[kCGImagePropertyIPTCKeywords] as? [String], ["dog", "snow", "old"])
    }
}
