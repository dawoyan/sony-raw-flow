import XCTest
import Foundation
import Core
import Catalog
import SwiftData

final class CoreTests: XCTestCase {
    func testRecipeRoundTrip() throws {
        let recipe = EditRecipe(exposure: 1.2, contrast: 1.1, saturation: 0.8)
        XCTAssertEqual(try JSONDecoder().decode(EditRecipe.self, from: JSONEncoder().encode(recipe)), recipe)
    }

    func testBeautifyRecipeRoundTrip() throws {
        var recipe = EditRecipe()
        recipe.faceSmoothing = 0.22
        recipe.noiseReduction = 0.5
        recipe.faceBrightness = 0.2
        recipe.eyeClarity = 0.3
        recipe.teethWhitening = 0.5
        recipe.teethRegions = [TeethRegion(area: FaceRegion(x: 0.3, y: 0.3, width: 0.06, height: 0.02), skinRedness: 1.8)]
        recipe.eyeRegions = [FaceRegion(x: 0.3, y: 0.4, width: 0.05, height: 0.03)]
        recipe.faceRegions = [FaceRegion(x: 0.2, y: 0.3, width: 0.25, height: 0.3)]
        let decoded = try JSONDecoder().decode(EditRecipe.self, from: JSONEncoder().encode(recipe))
        XCTAssertEqual(decoded, recipe)
    }

    func testRecipeWithFirstTeethFormatStillLoads() throws {
        let data = Data("{\"version\":1,\"exposure\":0.5,\"teethRegions\":[{\"x\":0.1,\"y\":0.1,\"width\":0.1,\"height\":0.1}],\"teethWhitening\":0.5}".utf8)
        let recipe = try JSONDecoder().decode(EditRecipe.self, from: data)
        XCTAssertEqual(recipe.exposure, 0.5)
        XCTAssertTrue(recipe.teethRegions.isEmpty)
    }

    func testLightingRecipeRoundTrip() throws {
        var recipe = EditRecipe()
        recipe.cornerExposure = -0.8
        recipe.localExposure = 0.7
        recipe.maskFeather = 0.4
        recipe.lightingMask = LightingMask(shape: .brush, points: [MaskPoint(x: 0.2, y: 0.7), MaskPoint(x: 0.8, y: 0.3)])
        let decoded = try JSONDecoder().decode(EditRecipe.self, from: JSONEncoder().encode(recipe))
        XCTAssertEqual(decoded, recipe)
    }

    func testOlderRecipeLoadsWithNeutralNewSettings() throws {
        let data = Data("{\"version\":1,\"exposure\":0.5,\"contrast\":1,\"saturation\":1}".utf8)
        let recipe = try JSONDecoder().decode(EditRecipe.self, from: data)
        XCTAssertEqual(recipe.exposure, 0.5)
        XCTAssertEqual(recipe.highlights, 0)
        XCTAssertEqual(recipe.sharpening, 0)
        XCTAssertEqual(recipe.noiseReduction, 0)
        XCTAssertEqual(recipe.faceBrightness, 0)
        XCTAssertTrue(recipe.eyeRegions.isEmpty)
        XCTAssertTrue(recipe.teethRegions.isEmpty)
        XCTAssertEqual(recipe.teethWhitening, 0)
        XCTAssertEqual(recipe.faceSmoothing, 0)
        XCTAssertEqual(recipe.cornerExposure, 0)
        XCTAssertEqual(recipe.localExposure, 0)
        XCTAssertNil(recipe.lightingMask)
        XCTAssertTrue(recipe.faceRegions.isEmpty)
        XCTAssertTrue(recipe.lensCorrection)
    }

    @MainActor func testCatalogReopensWithRatingsAndEdits() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let storeURL = folder.appendingPathComponent("catalog.store")
        let schema = Schema([CatalogAsset.self])
        let config = ModelConfiguration(schema: schema, url: storeURL)
        do {
            let container = try ModelContainer(for: schema, configurations: [config])
            let asset = try CatalogAsset(sourceURL: URL(fileURLWithPath: "/tmp/picture.arw"), mediaKind: .raw)
            asset.rating = 4
            asset.exportSelected = true
            asset.cullReasons = "Possibly soft"
            asset.cullReviewed = false
            try asset.setRecipe(EditRecipe(exposure: 0.75))
            container.mainContext.insert(asset)
            try container.mainContext.save()
        }
        let reopened = try ModelContainer(for: schema, configurations: [config])
        let assets = try reopened.mainContext.fetch(FetchDescriptor<CatalogAsset>())
        XCTAssertEqual(assets.count, 1)
        XCTAssertEqual(assets[0].rating, 4)
        XCTAssertEqual(assets[0].exportSelected, true)
        XCTAssertEqual(assets[0].cullReasons, "Possibly soft")
        XCTAssertEqual(assets[0].cullReviewed, false)
        XCTAssertEqual(try assets[0].recipe().exposure, 0.75)
    }

    func testUndevelopedRawFilterExcludesEditsAndUnreadableRecipes() throws {
        let raw = try CatalogAsset(sourceURL: URL(fileURLWithPath: "/tmp/test.arw"), mediaKind: .raw)
        XCTAssertTrue(raw.isUndevelopedRAW)
        try raw.setRecipe(EditRecipe(exposure: 0.25))
        XCTAssertFalse(raw.isUndevelopedRAW)
        raw.recipeJSON = Data("invalid".utf8)
        XCTAssertFalse(raw.isUndevelopedRAW)
        let jpeg = try CatalogAsset(sourceURL: URL(fileURLWithPath: "/tmp/test.jpg"), mediaKind: .jpeg)
        XCTAssertFalse(jpeg.isUndevelopedRAW)
    }

    @MainActor func testCatalogRoundTrip() throws {
        let container = try CatalogStore.makeContainer(inMemory: true)
        let context = container.mainContext
        let asset = try CatalogAsset(sourceURL: URL(fileURLWithPath: "/tmp/test.arw"), mediaKind: .raw)
        try asset.setRecipe(EditRecipe(exposure: 0.5))
        context.insert(asset)
        try context.save()
        let saved = try context.fetch(FetchDescriptor<CatalogAsset>())
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(try saved[0].recipe().exposure, 0.5)
    }
}

final class RetouchTests: XCTestCase {
    func testRetouchRecipePersistsAndOldRecipesDefaultToNone() throws {
        var recipe = EditRecipe()
        let stroke = RetouchStroke(points: [MaskPoint(x: 0.5,y: 0.5)], size: 0.2, hardness: 0.8, strength: 0.6, donorURL: URL(fileURLWithPath: "/tmp/donor.arw"), donorBookmark: Data([1,2]), donorOffsetX: 0.01)
        recipe.retouchStrokes = [stroke]
        XCTAssertEqual(try JSONDecoder().decode(EditRecipe.self, from: JSONEncoder().encode(recipe)).retouchStrokes, [stroke])
        XCTAssertTrue(try JSONDecoder().decode(EditRecipe.self, from: Data("{}".utf8)).retouchStrokes.isEmpty)
    }
    func testEditHistoryUndoRedoAndNewEditClearsRedo() {
        var history = EditHistory(), first = EditRecipe(), second = first
        second.exposure = 1
        history.record(previous: first)
        XCTAssertEqual(history.undo(current: second), first)
        XCTAssertTrue(history.canRedo)
        XCTAssertEqual(history.redo(current: first), second)
        XCTAssertTrue(history.canUndo)
        XCTAssertEqual(history.undo(current: second), first)
        first.contrast = 1.1
        history.record(previous: first)
        XCTAssertFalse(history.canRedo)
    }

    func testAutomaticHealingSamplesNearbyWithoutChangingOutside() throws {
        let w = 31, h = 31
        var rgba = [UInt8](repeating: 255, count: w*h*4)
        for i in 0..<(w*h) { rgba[i*4] = 100; rgba[i*4+1] = 120; rgba[i*4+2] = 140 }
        for y in 14...16 { for x in 14...16 { for c in 0..<3 { rgba[(y*w+x)*4+c] = 0 } } }
        let original = try RetouchPixels(width: w,height: h,rgba: rgba)
        let stroke = RetouchStroke(points: [MaskPoint(x: 0.5,y: 0.5)], size: 0.2, hardness: 1, strength: 1)
        let result = try RetouchEngine.apply(stroke, to: original)
        XCTAssertEqual(Array(result.rgba[(15*w+15)*4..<(15*w+15)*4+3]), [100,120,140])
        XCTAssertEqual(Array(result.rgba[0..<4]), Array(original.rgba[0..<4]))
        XCTAssertEqual(original.rgba[(15*w+15)*4], 0)
    }
    func testAutomaticHealMatchesSurroundingToneOnGradient() throws {
        let w = 51, h = 51
        var rgba = [UInt8](repeating: 255, count: w*h*4)
        for y in 0..<h { for x in 0..<w {
            let value = UInt8(40+x+y), i = (y*w+x)*4
            rgba[i] = value; rgba[i+1] = value; rgba[i+2] = value
        } }
        let expected = rgba[(25*w+25)*4]
        for y in 24...26 { for x in 24...26 { for c in 0..<3 { rgba[(y*w+x)*4+c] = 250 } } }
        let input = try RetouchPixels(width: w,height: h,rgba: rgba)
        let stroke = RetouchStroke(points: [MaskPoint(x: 0.5,y: 0.5)], size: 0.13, hardness: 1, strength: 1)
        let healed = try RetouchEngine.apply(stroke, to: input)
        XCTAssertEqual(Double(healed.rgba[(25*w+25)*4]), Double(expected), accuracy: 1)
        XCTAssertEqual(healed.rgba[0], input.rgba[0])
    }

    func testAsymmetricBitmapCoordinatesRoundTrip() throws {
        let pixels = try RetouchPixels(width: 2, height: 2, rgba: [
            255,0,0,255, 0,255,0,255,
            0,0,255,255, 255,255,0,255
        ])
        let image = try RetouchBitmap.image(pixels)
        let roundTrip = try RetouchBitmap.pixels(image)
        XCTAssertEqual(roundTrip.rgba, pixels.rgba)
    }

    func testBitmapRetainsWideGamutProfileAndPixels() throws {
        let pixels = try RetouchPixels(width: 2,height: 2,rgba: [20,30,40,255, 60,70,80,255, 100,110,120,255, 130,140,150,255])
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let image = try RetouchBitmap.image(pixels, colorSpace: space)
        let roundTrip = try RetouchBitmap.pixels(image, colorSpace: space)
        XCTAssertEqual(roundTrip.rgba, pixels.rgba)
        XCTAssertEqual(image.colorSpace?.name, space.name)
    }

    func testDonorReplacementAndStrength() throws {
        let w = 20, h = 20
        let original = try RetouchPixels(width: w,height: h,rgba: [UInt8](repeating: 20,count: w*h*4))
        let donor = try RetouchPixels(width: w,height: h,rgba: [UInt8](repeating: 220,count: w*h*4))
        let stroke = RetouchStroke(points: [MaskPoint(x: 0.5,y: 0.5)], size: 0.2, hardness: 1, strength: 0.5)
        let result = try RetouchEngine.apply(stroke, to: original, donor: donor)
        XCTAssertEqual(result.rgba[(10*w+10)*4], 120)
        XCTAssertEqual(result.rgba[0], 20)
        let wrong = try RetouchPixels(width: 1,height: 1,rgba: [0,0,0,255])
        XCTAssertThrowsError(try RetouchEngine.apply(stroke, to: original, donor: wrong))
    }
}

import ImportKit

final class ImportTests: XCTestCase {
    func testImportsUseSeparateOriginalFolders() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let raw = source.appendingPathComponent("test.arw")
        let jpeg = source.appendingPathComponent("test.jpg")
        try Data("raw".utf8).write(to: raw); try Data("jpeg".utf8).write(to: jpeg)
        let destination = folder.appendingPathComponent("destination")
        let importedRaw = try MediaImporter.copyIntoOriginals(raw, kind: .raw, destination: destination)
        let importedJPEG = try MediaImporter.copyIntoOriginals(jpeg, kind: .jpeg, destination: destination)
        XCTAssertEqual(importedRaw.deletingLastPathComponent().lastPathComponent, "RAW")
        XCTAssertEqual(importedJPEG.deletingLastPathComponent().lastPathComponent, "Other Originals")
        XCTAssertEqual(try Data(contentsOf: importedRaw), Data("raw".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: raw.path))
    }

    func testImportHistoryRecognizesContentAcrossNamesAndDestinations() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("first.arw"), second = folder.appendingPathComponent("renamed.arw")
        try Data("same photo".utf8).write(to: first); try Data("same photo".utf8).write(to: second)
        let hash = try MediaImporter.contentFingerprint(first)
        XCTAssertEqual(hash, try MediaImporter.contentFingerprint(second))
        let store = ImportHistoryStore(url: folder.appendingPathComponent("state/history.json"))
        try store.record(fingerprint: hash, location: folder.appendingPathComponent("one/RAW/first.arw"))
        try store.record(fingerprint: hash, location: folder.appendingPathComponent("two/RAW/renamed.arw"))
        let records = try store.load()
        XCTAssertEqual(records.count, 1); XCTAssertEqual(records[0].locations.count, 2)
        try Data("other photo".utf8).write(to: second)
        XCTAssertNotEqual(hash, try MediaImporter.contentFingerprint(second))
    }

    func testMatchingCollisionCanBeReplacedAndChangedDestinationIsProtected() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let card = root.appendingPathComponent("card"), output = root.appendingPathComponent("output"), raw = output.appendingPathComponent("RAW")
        try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = card.appendingPathComponent("photo.ARW"), existing = raw.appendingPathComponent("photo.ARW")
        let data = Data("identical source bytes".utf8)
        try data.write(to: source); try data.write(to: existing)
        let hash = try MediaImporter.contentFingerprint(source)
        if case .identical(let url) = try MediaImporter.inspectDestination(source: source, kind: .raw, destination: output, fingerprint: hash) { XCTAssertEqual(url, existing) }
        else { XCTFail("Expected identical conflict") }
        _ = try MediaImporter.copyForImport(source, to: existing, expectedFingerprint: hash, replaceIdentical: true)
        XCTAssertEqual(try Data(contentsOf: existing), data); XCTAssertEqual(try Data(contentsOf: source), data)
        let different = Data("a different photo".utf8); try different.write(to: existing)
        XCTAssertThrowsError(try MediaImporter.copyForImport(source, to: existing, expectedFingerprint: hash, replaceIdentical: true))
        XCTAssertEqual(try Data(contentsOf: existing), different)
        XCTAssertThrowsError(try MediaImporter.copyForImport(source, to: source, expectedFingerprint: hash, replaceIdentical: true))
    }

    func testDifferentCollisionKeepsBothAndContinues() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let card = root.appendingPathComponent("card"), output = root.appendingPathComponent("output"), raw = output.appendingPathComponent("RAW")
        try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = card.appendingPathComponent("photo.ARW"), existing = raw.appendingPathComponent("photo.ARW")
        try Data("new".utf8).write(to: source); try Data("old".utf8).write(to: existing)
        let hash = try MediaImporter.contentFingerprint(source)
        if case .different = try MediaImporter.inspectDestination(source: source, kind: .raw, destination: output, fingerprint: hash) {} else { XCTFail("Expected different conflict") }
        let outputURL = try MediaImporter.availableDestination(for: existing)
        XCTAssertEqual(outputURL.lastPathComponent, "photo_1.ARW")
        _ = try MediaImporter.copyForImport(source, to: outputURL, expectedFingerprint: hash, replaceIdentical: false)
        XCTAssertEqual(try Data(contentsOf: existing), Data("old".utf8))
        XCTAssertEqual(try Data(contentsOf: outputURL), Data("new".utf8))
        XCTAssertEqual(try Data(contentsOf: source), Data("new".utf8))
        XCTAssertEqual(try MediaImporter.availableDestination(for: existing).lastPathComponent, "photo_2.ARW")
    }

    func testScanAndVerifiedCopyPreserveOriginalAndAvoidOverwrite() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("source")
        let destination = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = source.appendingPathComponent("photo.ARW")
        let bytes = Data((0..<10000).map { UInt8($0 % 251) })
        try bytes.write(to: original)
        let candidates = try MediaImporter.scan(source)
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates.first?.kind, .raw)
        let copy = try MediaImporter.copyVerified(original, to: destination)
        XCTAssertEqual(try Data(contentsOf: copy), bytes)
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        XCTAssertThrowsError(try MediaImporter.copyVerified(original, to: destination))
        XCTAssertEqual(try Data(contentsOf: copy), bytes)
    }
}

@testable import Imaging
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class DevelopDirectionTests: XCTestCase {
    func testHighlightsAndShadowsMoveTheirOwnTonesWithoutReversingOrder() {
        func output(_ x: Double, _ h: Double, _ s: Double) -> Double { x * pow(2, ToneAdjustment.stops(luminance: x, highlights: h, shadows: s)) }
        XCTAssertGreaterThan(output(0.01, 0, 1), 0.08)
        XCTAssertLessThan(output(0.05, 0, -1), 0.002)
        XCTAssertGreaterThan(output(0.6, 1, 0), 1)
        XCTAssertLessThan(output(1, -1, 0), 0.5)
        XCTAssertEqual(output(0.01, 1, 0), 0.01, accuracy: 0.001)
        XCTAssertEqual(output(0.9, 0, 1), 0.9, accuracy: 0.05)
        for h in [-1.0, -0.5, 0, 0.5, 1] { for s in [-1.0, -0.5, 0, 0.5, 1] {
            var last = 0.0
            for step in 1...200 {
                let value = output(4 * pow(Double(step) / 200, 3), h, s)
                XCTAssertGreaterThanOrEqual(value, last); last = value
            }
        } }
    }
    func testContrastKeepsShadowDetailAndToneOrder() {
        func output(_ x: Double, _ c: Double) -> Double { x * pow(2, ToneAdjustment.contrastStops(luminance: x, contrast: c)) }
        // The old formula turned this dark tone black at a contrast of only 1.03.
        XCTAssertGreaterThan(output(0.01, 1.05), 0.0085)
        XCTAssertLessThan(output(0.05, 1.3), 0.05)
        XCTAssertGreaterThan(output(0.4, 1.3), 0.4)
        XCTAssertEqual(output(0.18, 1.5), 0.18, accuracy: 1e-9)
        XCTAssertEqual(output(1, 1.5), 1, accuracy: 1e-6)
        for c in [0.4, 0.5, 0.8, 1, 1.2, 1.5, 1.8] {
            var last = 0.0
            for step in 1...400 {
                let value = output(4 * pow(Double(step) / 400, 3), c)
                XCTAssertGreaterThanOrEqual(value, last, "Contrast \(c)"); last = value
            }
        }
    }
    func testExposureScaleRoundTrips() {
        for percent in [-100.0, -40, 0, 15, 100] {
            XCTAssertEqual(LightScale.percent(exposure: LightScale.exposure(percent: percent)), percent, accuracy: 1e-6)
        }
        XCTAssertEqual(LightScale.exposure(percent: 100), 10)
    }
    func testOldHighlightAdjustmentKeepsItsStoredValue() throws {
        let data = Data("{\"version\":1,\"highlights\":0.4}".utf8)
        let recipe = try JSONDecoder().decode(EditRecipe.self, from: data)
        XCTAssertEqual(recipe.highlights, 0.4)
        XCTAssertEqual(-recipe.highlights, -0.4)
    }
}

final class RenderTests: XCTestCase {
    /// Bright near-white snow must stay near-white, and exposure must reach both ends.
    func testLightSlidersKeepHueAndReachWhiteAndBlack() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        var bytes = [UInt8](repeating: 255, count: 16 * 16 * 4)
        for i in 0..<256 {
            let color: [UInt8] = i % 16 < 8 ? [205, 203, 228] : [0, 0, 0]
            for c in 0..<3 { bytes[i * 4 + c] = color[c] }
        }
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try RetouchBitmap.image(RetouchPixels(width: 16, height: 16, rgba: bytes), colorSpace: space), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        func render(_ edit: (inout EditRecipe) -> Void) throws -> [UInt8] {
            var recipe = EditRecipe(); edit(&recipe)
            return try RetouchBitmap.pixels(PhotoRenderer.render(url: url, recipe: recipe), colorSpace: space).rgba
        }
        let snow = (8 * 16 + 3) * 4
        let bright = try render { $0.exposure = 2; $0.highlights = -1; $0.shadows = 1 }
        for c in 0..<3 { XCTAssertGreaterThan(bright[snow + c], 250) }
        let recovered = try render { $0.highlights = 1 }
        XCTAssertLessThan(recovered[snow], 190); XCTAssertGreaterThan(recovered[snow], 90)
        XCTAssertGreaterThanOrEqual(recovered[snow + 2], recovered[snow + 1])
        let white = try render { $0.exposure = 10 }, black = try render { $0.exposure = -10 }
        for i in stride(from: 0, to: white.count, by: 4) { for c in 0..<3 {
            XCTAssertGreaterThanOrEqual(white[i + c], 254); XCTAssertLessThanOrEqual(black[i + c], 1)
        } }
    }

    func testRenderingRecipeChangesPixelsWithoutChangingSource() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let pixels = Data(repeating: 96, count: 4 * 4 * 4)
        let provider = try XCTUnwrap(CGDataProvider(data: pixels as CFData))
        let input = try XCTUnwrap(CGImage(width: 4, height: 4, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 16, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, input, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let original = try Data(contentsOf: url)
        let normal = try PhotoRenderer.render(url: url, recipe: EditRecipe())
        let bright = try PhotoRenderer.render(url: url, recipe: EditRecipe(exposure: 1))
        XCTAssertNotEqual(normal.dataProvider?.data as Data?, bright.dataProvider?.data as Data?)
        XCTAssertEqual(try Data(contentsOf: url), original)
    }
}

@testable import ExportKit

final class ExportTests: XCTestCase {
    func testOriginalFilenameMetadataKeepsExistingDescription() {
        var properties: [CFString: Any] = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFImageDescription: "A portrait"]]
        JPEGExporter.addOriginalFilename("DSC01234.ARW", to: &properties)
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        XCTAssertEqual(tiff?[kCGImagePropertyTIFFImageDescription] as? String, "A portrait\nOriginal filename: DSC01234.ARW")
    }
    func testExistingJPEGIsNotOverwritten() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = Data("existing".utf8)
        let destination = directory.appendingPathComponent("photo.jpg")
        try original.write(to: destination)
        let item = ExportItem(sourceURL: directory.appendingPathComponent("photo.arw"), bookmark: nil, recipe: EditRecipe())
        XCTAssertThrowsError(try JPEGExporter.export(item, to: directory))
        XCTAssertEqual(try Data(contentsOf: destination), original)
    }
    func testReplacePublishesNewFileAndProtectsCatalogOriginals() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appendingPathComponent("photo.jpg")
        let temporary = folder.appendingPathComponent("render.partial")
        let source = folder.appendingPathComponent("photo.arw")
        try Data("old jpeg".utf8).write(to: destination)
        try Data("new jpeg".utf8).write(to: temporary)
        XCTAssertThrowsError(try JPEGExporter.publish(temp: temporary, destination: destination, source: source, protectedOriginals: [destination], replaceExisting: true))
        XCTAssertEqual(try Data(contentsOf: destination), Data("old jpeg".utf8))
        XCTAssertThrowsError(try JPEGExporter.publish(temp: temporary, destination: destination, source: source, protectedOriginals: [], replaceExisting: false))
        try JPEGExporter.publish(temp: temporary, destination: destination, source: source, protectedOriginals: [], replaceExisting: true)
        XCTAssertEqual(try Data(contentsOf: destination), Data("new jpeg".utf8))
    }

    func testExportMetadataRemovesGPSAndUpdatesDimensions() throws {
        let original: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.0],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Camera", kCGImagePropertyTIFFOrientation: 6],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05", kCGImagePropertyExifPixelXDimension: 6000],
            kCGImagePropertyOrientation: 6
        ]
        let result = JPEGExporter.safeMetadata(original, width: 2560, height: 1707)
        XCTAssertNil(result[kCGImagePropertyGPSDictionary])
        XCTAssertEqual(result[kCGImagePropertyOrientation] as? Int, 1)
        let tiff = try XCTUnwrap(result[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
        XCTAssertEqual(tiff[kCGImagePropertyTIFFModel] as? String, "Camera")
        XCTAssertNil(tiff[kCGImagePropertyTIFFOrientation])
        let exif = try XCTUnwrap(result[kCGImagePropertyExifDictionary] as? [CFString: Any])
        XCTAssertEqual(exif[kCGImagePropertyExifDateTimeOriginal] as? String, "2026:01:02 03:04:05")
        XCTAssertEqual(exif[kCGImagePropertyExifPixelXDimension] as? Int, 2560)
        XCTAssertEqual(exif[kCGImagePropertyExifPixelYDimension] as? Int, 1707)
    }

    func testVideoDoesNotExportAsJPEG() throws {
        let item = ExportItem(sourceURL: URL(fileURLWithPath: "/tmp/movie.mp4"), bookmark: nil, recipe: EditRecipe())
        XCTAssertThrowsError(try JPEGExporter.export(item, to: FileManager.default.temporaryDirectory))
    }
}


import Analysis

final class CullTests: XCTestCase {
    func testDarkAndClippedImagesAreFlagged() {
        let dark = CullAnalyzer.analyzeLuminance([UInt8](repeating: 4, count: 100), width: 10, height: 10)
        XCTAssertTrue(dark.tags.contains("Very dark"))
        let clipped = CullAnalyzer.analyzeLuminance([UInt8](repeating: 255, count: 100), width: 10, height: 10)
        XCTAssertTrue(clipped.tags.contains("Highlight clipping"))
    }
    func testLowDetailIsSuggestedAndEdgesAreNot() {
        let flat = CullAnalyzer.analyzeLuminance([UInt8](repeating: 100, count: 100), width: 10, height: 10)
        let edges = CullAnalyzer.analyzeLuminance((0..<100).map { (($0 / 10 + $0 % 10) % 2 == 0) ? 50 : 200 }, width: 10, height: 10)
        XCTAssertTrue(flat.tags.contains("Possibly soft"))
        XCTAssertFalse(edges.tags.contains("Possibly soft"))
        XCTAssertGreaterThan(edges.metrics!.laplacianVariance, flat.metrics!.laplacianVariance)
    }
    func testAnalyzeImageFileAndUnavailableFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(repeating: 0, count: 16 * 16 * 4) as CFData))
        let image = try XCTUnwrap(CGImage(width: 16, height: 16, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        XCTAssertTrue(try CullAnalyzer.analyze(url: url, bookmark: nil).tags.contains("Very dark"))
        XCTAssertThrowsError(try CullAnalyzer.analyze(url: url.appendingPathExtension("missing"), bookmark: nil))
    }
    func testInvalidPixelsAreNotClassedAsBroken() {
        let result = CullAnalyzer.analyzeLuminance([], width: 1, height: 1)
        XCTAssertEqual(result.tags, ["Preview unavailable"])
    }
}
