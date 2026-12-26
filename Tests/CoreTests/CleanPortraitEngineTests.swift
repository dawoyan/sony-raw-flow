import XCTest
@testable import Imaging
import Core
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import ExportKit
import CryptoKit

final class CleanPortraitEngineTests: XCTestCase {
    func testCoverageGateTriggersAboveFifteenPercent() {
        XCTAssertFalse(CleanPortraitEngine.exceedsCoverageGate(Array(repeating: true, count: 15) + Array(repeating: false, count: 85)))
        XCTAssertTrue(CleanPortraitEngine.exceedsCoverageGate(Array(repeating: true, count: 16) + Array(repeating: false, count: 84)))
        XCTAssertFalse(CleanPortraitEngine.exceedsCoverageGate([]))
    }
    func testOverlappingTilesDoNotCreateAVisibleSeamOnFlatInput() throws {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let model = root.appendingPathComponent("RawFlow/Models/LaMa.mlmodelc")
        guard FileManager.default.fileExists(atPath: model.path) else { throw XCTSkip("Local Core ML model is not installed") }
        let width = 1000, height = 100
        let pixels = [UInt32](repeating: 0xff808080, count: width*height)
        let subject = (0..<(width*height)).map { $0 % width < 100 && $0 / width < 10 }
        let selection = (0..<(width*height)).map { (450..<650).contains($0 % width) && (20..<80).contains($0 / width) }
        let result = try CleanPortraitEngine.render(pixels: pixels, width: width, height: height, subject: subject, removal: selection, modelURL: model, safetyRadius: 3)
        for y in 25..<75 {
            let a = result.pixels[y*width+511], b = result.pixels[y*width+512]
            for shift in [0, 8, 16] { XCTAssertLessThanOrEqual(abs(Int((a >> shift) & 255) - Int((b >> shift) & 255)), 32, "Seam at row \(y)") }
        }
    }
    /// A removal area just outside the reviewed margin must still be accepted at export size.
    func testReviewedMarginStaysValidWhenMasksAreScaled() throws {
        let w = 400, h = 300, margin = 3
        for start in 100..<110 {
            var subject = [UInt8](repeating: 0, count: w*h), removal = subject
            for y in 100..<200 { for x in 50...start { subject[y*w+x] = 255 }; for x in (start+margin+1)..<300 { removal[y*w+x] = 255 } }
            let edit = CleanPortraitEdit(width: w, height: h, subject: Data(subject), removal: Data(removal))
            let reviewed = try CleanPortraitEngine.dilate(subject.map { $0 != 0 }, width: w, height: h, radius: margin)
            XCTAssertFalse(zip(reviewed, removal).contains { $0 && $1 != 0 })
            let scaled = CleanPortraitRenderer.scaledMasks(edit, width: 1008, height: 756)
            let radius = CleanPortraitRenderer.safetyRadius(edit, width: 1008, height: 756)
            XCTAssertEqual(radius, 7)
            let protected = try CleanPortraitEngine.dilate(scaled.subject, width: 1008, height: 756, radius: radius)
            XCTAssertFalse(zip(protected, scaled.removal).contains { $0 && $1 }, "Margin reached the removal area at column \(start)")
        }
    }
    func testDilationClipsToImageAndProtectsMargin() throws {
        let result = try CleanPortraitEngine.dilate([true, false, false, false, false, false, false, false, false], width: 3, height: 3, radius: 1)
        XCTAssertEqual(result, [true, true, false, true, true, false, false, false, false])
        XCTAssertThrowsError(try CleanPortraitEngine.render(pixels: [1, 2, 3], width: 3, height: 1,
            subject: [true, false, false], removal: [false, true, false], modelURL: URL(fileURLWithPath: "/no/model"), safetyRadius: 1))
    }
    func testEmptyRemovalIsExactNoOpWithoutLoadingModel() throws {
        let source: [UInt32] = [0xff123456, 0xffabcdef, 0x80010203, 0xff010203]
        let result = try CleanPortraitEngine.render(pixels: source, width: 2, height: 2,
            subject: [true, false, false, false], removal: [false, false, false, false],
            modelURL: URL(fileURLWithPath: "/no/model"))
        XCTAssertEqual(result.pixels, source)
        XCTAssertFalse(result.lowConfidence)
    }

    func testRemovalCannotOverlapSubject() throws {
        XCTAssertThrowsError(try CleanPortraitEngine.render(pixels: [0xff123456], width: 1, height: 1,
            subject: [true], removal: [true], modelURL: URL(fileURLWithPath: "/no/model"))) { error in
            guard case CleanPortraitEngine.Failure.overlappingSubject = error else { return XCTFail("Unexpected error: \(error)") }
        }
    }

    func testMissingSubjectCannotBeCleaned() throws {
        XCTAssertThrowsError(try CleanPortraitEngine.render(pixels: [1, 2, 3], width: 3, height: 1,
            subject: [false, false, false], removal: [false, false, true], modelURL: URL(fileURLWithPath: "/no/model"))) { error in
            guard case CleanPortraitEngine.Failure.missingSubject = error else { return XCTFail("Unexpected error: \(error)") }
        }
    }

    func testPortraitRecipeRoundTripsAndEmptySelectionLeavesImageUntouched() throws {
        var recipe = EditRecipe()
        recipe.cleanPortrait = CleanPortraitEdit(width: 2, height: 2,
            subject: Data([255, 0, 0, 0]), removal: Data([0, 0, 0, 0]))
        let decoded = try JSONDecoder().decode(EditRecipe.self, from: JSONEncoder().encode(recipe))
        XCTAssertEqual(decoded, recipe)
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
            bytesPerRow: 8, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        XCTAssertTrue(try CleanPortraitRenderer.apply(image, edit: decoded.cleanPortrait) === image)
    }

    func testInvalidSavedMaskFailsRatherThanSkippingEdit() throws {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
            bytesPerRow: 8, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let invalid = CleanPortraitEdit(width: 2, height: 2, subject: Data(), removal: Data([1]))
        XCTAssertThrowsError(try CleanPortraitRenderer.apply(image, edit: invalid))
    }

    func testPortraitRecipeRendersAndProtectsPixels() throws {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let model = root.appendingPathComponent("RawFlow/Models/LaMa.mlmodelc")
        guard FileManager.default.fileExists(atPath: model.path) else { throw XCTSkip("Local Core ML model is not installed") }
        let w = 160, h = 120
        var bytes = [UInt8](repeating: 255, count: w*h*4)
        var subject = [UInt8](repeating: 0, count: w*h), removal = subject
        for y in 0..<h { for x in 0..<w {
            let i = y*w+x
            bytes[i*4] = UInt8(x*255/w); bytes[i*4+1] = UInt8(y*255/h); bytes[i*4+2] = 100
            if (10..<40).contains(x) && (20..<90).contains(y) { subject[i] = 255 }
            if (110..<135).contains(x) && (30..<80).contains(y) { removal[i] = 255 }
        } }
        let source = try RetouchBitmap.image(RetouchPixels(width: w, height: h, rgba: bytes), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, source, nil); XCTAssertTrue(CGImageDestinationFinalize(writer))
        let sourceBytes = try Data(contentsOf: file)
        var recipe = EditRecipe(); recipe.contrast = 1.001
        let before = try PhotoRenderer.render(url: file, recipe: recipe, maximumDimension: 160)
        recipe.cleanPortrait = CleanPortraitEdit(width: w, height: h, subject: Data(subject), removal: Data(removal))
        let persisted = try JSONDecoder().decode(EditRecipe.self, from: JSONEncoder().encode(recipe))
        let after = try PhotoRenderer.render(url: file, recipe: persisted, maximumDimension: 160)
        let a = try RetouchBitmap.pixels(before, colorSpace: before.colorSpace).rgba
        let b = try RetouchBitmap.pixels(after, colorSpace: before.colorSpace).rgba
        let allowed = try CleanPortraitEngine.dilate(removal.map { $0 != 0 }, width: w, height: h, radius: 3)
        var changed = 0
        for i in 0..<(w*h) {
            if a[(i*4)..<(i*4+4)] != b[(i*4)..<(i*4+4)] {
                XCTAssertTrue(allowed[i], "Changed outside removal fringe at \(i)")
                XCTAssertEqual(subject[i], 0, "Changed protected subject at \(i)")
                changed += 1
            }
        }
        XCTAssertGreaterThan(changed, 0, "Inpainting made no change")
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        let sidecar = out.deletingPathExtension().appendingPathExtension("clean-portrait.json")
        defer { try? FileManager.default.removeItem(at: out); try? FileManager.default.removeItem(at: sidecar) }
        let item = ExportItem(sourceURL: file, bookmark: nil, recipe: persisted)
        XCTAssertThrowsError(try JPEGExporter.export(item, destination: out.deletingPathExtension().appendingPathExtension("jpg")))
        _ = try PortraitPNGExporter.export(item, destination: out)
        let outputSource = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL, nil))
        let exported = try XCTUnwrap(CGImageSourceCreateImageAtIndex(outputSource, 0, nil))
        let encoded = try RetouchBitmap.pixels(exported, colorSpace: before.colorSpace).rgba
        for i in 0..<(w*h) where subject[i] != 0 { XCTAssertEqual(Array(a[(i*4)..<(i*4+4)]), Array(encoded[(i*4)..<(i*4+4)])) }
        let side = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: sidecar)) as? [String: Any])
        XCTAssertEqual(side["formatVersion"] as? Int, 1)
        XCTAssertTrue(side["lowConfidence"] as? Bool ?? false)
        XCTAssertEqual(side["sourceSHA256"] as? String, SHA256.hash(data: sourceBytes).map { String(format: "%02x", $0) }.joined())
        XCTAssertEqual(try Data(contentsOf: file), sourceBytes)
        XCTAssertThrowsError(try PortraitPNGExporter.export(item, destination: out))
    }
}
