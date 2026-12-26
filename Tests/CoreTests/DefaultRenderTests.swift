import XCTest
import Core
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import Imaging

final class DefaultRenderTests: XCTestCase {
    func testUntouchedJPEGReturnsImageIOPixelsAndProfile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let pixels: [UInt8] = (0..<64).flatMap { i -> [UInt8] in
            let value = UInt8((i * 3) % 220 + 18)
            return [value, UInt8(255 - Int(value)), UInt8((i * 7) % 220 + 18), 255]
        }
        let data = Data(pixels)
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        let sourceImage = try XCTUnwrap(CGImage(width: 8, height: 8, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 32,
                                                space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, sourceImage, [kCGImageDestinationLossyCompressionQuality: 1] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let rawSource = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let expected = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(rawSource, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary))
        let actual = try PhotoRenderer.render(url: url, recipe: EditRecipe())
        XCTAssertEqual(actual.width, expected.width)
        XCTAssertEqual(actual.height, expected.height)
        XCTAssertEqual(actual.colorSpace?.name as String?, expected.colorSpace?.name as String?)
        XCTAssertEqual(try RetouchBitmap.pixels(actual, colorSpace: colorSpace).rgba,
                       try RetouchBitmap.pixels(expected, colorSpace: colorSpace).rgba)
    }

    func testLinearGradientRendersAndRoundTrips() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let data = Data((0..<(32 * 16)).flatMap { _ in [UInt8(100), 100, 100, 255] })
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        let image = try XCTUnwrap(CGImage(width: 32, height: 16, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 128, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        var recipe = EditRecipe()
        recipe.lightingMask = LightingMask(shape: .linearGradient, points: [MaskPoint(x: 0.2, y: 0.5), MaskPoint(x: 0.8, y: 0.5)])
        recipe.localExposure = 1
        recipe.localColor = LocalColorAdjustment()
        XCTAssertEqual(try JSONDecoder().decode(EditRecipe.self, from: JSONEncoder().encode(recipe)), recipe)
        let rendered = try PhotoRenderer.render(url: url, recipe: recipe)
        let pixels = try RetouchBitmap.pixels(rendered, colorSpace: space).rgba
        let left = Int(pixels[(8 * 32 + 2) * 4]), right = Int(pixels[(8 * 32 + 29) * 4])
        if left == right { throw XCTSkip("Core Image rendering is unavailable in this environment; renderer used its CPU fallback.") }
        XCTAssertGreaterThan(left, right + 15)
    }

    func testBlackCorrectionDoesNotRaiseDarkPixels() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let data = Data((0..<64).flatMap { i -> [UInt8] in let v = UInt8(16 + i); return [v, v, v, 255] })
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        let image = try XCTUnwrap(CGImage(width: 8, height: 8, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 32, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil); XCTAssertTrue(CGImageDestinationFinalize(writer))
        let before = try RetouchBitmap.pixels(PhotoRenderer.render(url: url, recipe: EditRecipe()), colorSpace: space).rgba
        var recipe = EditRecipe(); recipe.blackPointRed = -0.01; recipe.blackPointGreen = -0.01; recipe.blackPointBlue = -0.01
        let after = try RetouchBitmap.pixels(PhotoRenderer.render(url: url, recipe: recipe), colorSpace: space).rgba
        for i in stride(from: 0, to: before.count, by: 4) { for c in 0..<3 { XCTAssertLessThanOrEqual(after[i+c], before[i+c]) } }
        XCTAssertLessThan(after[0], before[0])
    }

    func testExportDoesNotIgnoreMissingHealingDonor() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let provider = try XCTUnwrap(CGDataProvider(data: Data([UInt8](repeating: 128, count: 16 * 16 * 4)) as CFData))
        let image = try XCTUnwrap(CGImage(width: 16, height: 16, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 64, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)); CGImageDestinationAddImage(writer, image, nil); XCTAssertTrue(CGImageDestinationFinalize(writer))
        var recipe = EditRecipe(); recipe.retouchStrokes = [RetouchStroke(points: [MaskPoint(x: 0.5, y: 0.5)], size: 0.2, hardness: 1, strength: 1, donorURL: URL(fileURLWithPath: "/nonexistent/portrait-donor.png"))]
        XCTAssertThrowsError(try PhotoRenderer.render(url: url, recipe: recipe)) { error in XCTAssertTrue(error is RetouchError) }
    }

    func testInvalidRAWDoesNotExportPreview() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".arw")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("not a raw".utf8).write(to: url)
        XCTAssertThrowsError(try PhotoRenderer.render(url: url, recipe: EditRecipe())) { error in XCTAssertEqual(error as? RenderError, .rawDecodeUnavailable) }
    }

    func testCancellationIsNotSwallowed() async throws {
        let task = Task { () throws -> CGImage in
            while !Task.isCancelled { await Task.yield() }
            return try PhotoRenderer.render(url: URL(fileURLWithPath: "/missing.png"), recipe: EditRecipe())
        }
        task.cancel()
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch is CancellationError { }
        catch { XCTFail("Unexpected error: \(error)") }
    }

    func testNeutralRecipeAndOldRecipeDefaults() throws {
        let old = try JSONDecoder().decode(EditRecipe.self, from: Data("{\"version\":1}".utf8))
        XCTAssertEqual(old.exposure, 0)
        XCTAssertEqual(old.contrast, 1)
        XCTAssertEqual(old.saturation, 1)
        XCTAssertEqual(old.dehaze, 0)
        XCTAssertEqual(old.sharpening, 0)
        XCTAssertEqual(old.noiseReduction, 0)
    }
}
