import XCTest
import CoreGraphics
import ImageIO
import Metal
import UniformTypeIdentifiers
@testable import Imaging
@testable import ExportKit
@testable import RawFlowUI

final class PhotoMergerTests: XCTestCase {
    private let width = 720, height = 480

    /// Deterministic blocks of varied brightness, shifted by whole pixels.
    private func scene(shiftX: Int = 0, shiftY: Int = 0, gain: Double = 1) throws -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height { for x in 0..<width {
            let u = x + shiftX + 64, v = y + shiftY + 64
            var hash = UInt32(truncatingIfNeeded: (u / 24) &* 73_856_093 ^ (v / 24) &* 19_349_663)
            hash = (hash ^ (hash >> 13)) &* 1_274_126_177
            for c in 0..<3 {
                let value = 0.02 + 0.5 * Double((hash >> UInt32(c * 8)) & 255) / 255
                bytes[(y * width + x) * 4 + c] = UInt8(min(255, 255 * pow(min(1, value * gain), 1 / 2.2)))
            }
        } }
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        return try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }
    private func save(_ image: CGImage, _ url: URL) throws -> MergeSource {
        let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        return MergeSource(url: url, bookmark: nil)
    }
    private func difference(_ a: CGImage, _ b: CGImage) throws -> Double {
        let space = CGColorSpace(name: CGColorSpace.sRGB)
        let x = try RetouchBitmap.pixels(a, colorSpace: space), y = try RetouchBitmap.pixels(b, colorSpace: space)
        var total = 0, count = 0
        for row in 40..<(height - 40) { for column in 40..<(width - 40) { for c in 0..<3 {
            let i = (row * width + column) * 4 + c
            total += abs(Int(x.rgba[i]) - Int(y.rgba[i])); count += 1
        } } }
        return Double(total) / Double(count)
    }

    func testMergeAlignsShiftedFramesAndWritesTIFF() throws {
        try XCTSkipIf(MTLCreateSystemDefaultDevice() == nil, "No Metal device")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let frames = [try scene(), try scene(shiftX: 11, shiftY: -7), try scene(shiftX: -6, shiftY: 9)]
        let sources = try frames.enumerated().map { try save($1, folder.appendingPathComponent("\($0).png")) }
        for mode in MergeMode.allCases {
            let result = try PhotoMerger.merge(sources, mode: mode)
            XCTAssertEqual(result.mergedCount, 3)
            XCTAssertEqual(result.image.width, width); XCTAssertEqual(result.image.height, height)
            // Misaligned frames differ by far more than this.
            XCTAssertLessThan(try difference(result.image, frames[result.referenceIndex]), 6, mode.rawValue)
            let output = folder.appendingPathComponent("\(mode.rawValue).tiff")
            try MergedPhotoWriter.write(result.image, to: output, reference: sources[0].url, referenceBookmark: nil, description: "test", protectedOriginals: sources.map(\.url))
            let file = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
            XCTAssertEqual(CGImageSourceCreateImageAtIndex(file, 0, nil)?.bitsPerComponent, 16)
        }
    }

    func testHDRRestoresShadowsAndHighlights() throws {
        try XCTSkipIf(MTLCreateSystemDefaultDevice() == nil, "No Metal device")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sources = try [0.2, 1.0, 5.0].enumerated().map { try save(try scene(gain: $1), folder.appendingPathComponent("\($0).png")) }
        let result = try PhotoMerger.merge(sources, mode: .hdr)
        XCTAssertEqual(result.referenceIndex, 1)
        let pixels = try RetouchBitmap.pixels(result.image, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)).rgba
        let clipped = stride(from: 0, to: pixels.count, by: 4).filter { pixels[$0] > 250 || pixels[$0] < 5 }.count
        XCTAssertLessThan(Double(clipped) / Double(width * height), 0.02)
    }

    /// A moved subject must match the reference photo, not a blend of its positions.
    func testMovingSubjectComesFromOnePhoto() throws {
        try XCTSkipIf(MTLCreateSystemDefaultDevice() == nil, "No Metal device")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let background = try scene()
        let subject = try XCTUnwrap(try scene(shiftX: 300, shiftY: 170).cropping(to: CGRect(x: 0, y: 0, width: 200, height: 200)))
        let frames = try [230, 262, 291].map { x -> CGImage in
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(background, in: CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(subject, in: CGRect(x: x, y: 140, width: 200, height: 200))
            return try XCTUnwrap(context.makeImage())
        }
        let sources = try frames.enumerated().map { try save($1, folder.appendingPathComponent("\($0).png")) }
        for mode in MergeMode.allCases {
            let result = try PhotoMerger.merge(sources, mode: mode)
            XCTAssertLessThan(try difference(result.image, frames[result.referenceIndex]), 6, mode.rawValue)
        }
    }

    func testMergeRejectsSinglePhoto() {
        XCTAssertThrowsError(try PhotoMerger.merge([MergeSource(url: URL(fileURLWithPath: "/none.png"), bookmark: nil)], mode: .best))
    }

    func testFilmstripSelection() {
        let ids = (0..<6).map { _ in UUID() }
        var selection = FilmstripSelection()
        selection.toggle(ids[3], open: ids[1], selectable: ids)
        XCTAssertEqual(selection.ids, [ids[1], ids[3]])
        selection.toggle(ids[3], open: ids[1], selectable: ids)
        XCTAssertEqual(selection.ids, [ids[1]])
        selection.clear()
        selection.extend(to: ids[4], open: ids[1], selectable: ids)
        XCTAssertEqual(selection.ids, Set(ids[1...4]))
        // The starting photo stays fixed while the range changes.
        selection.extend(to: ids[0], open: ids[1], selectable: ids)
        XCTAssertEqual(selection.ids, Set(ids[0...1]))
    }
}
