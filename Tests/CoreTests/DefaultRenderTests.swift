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
