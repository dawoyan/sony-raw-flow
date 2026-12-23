import XCTest
@testable import MergeKit

final class CleanBurstTests: XCTestCase {
    func testRecoversKnownShiftAndAveragesOverlap() throws {
        let width = 32, height = 28
        let original = (0..<(width * height)).map { i in Float((i * 137 + i * i * 17) % 251) / 251 }
        var shifted = [Float](repeating: 0, count: original.count)
        for y in 0..<height - 2 {
            for x in 1..<width { shifted[(y + 2) * width + x - 1] = original[y * width + x] }
        }
        let reference = try LinearFrame(width: width, height: height, pixels: original)
        let source = try LinearFrame(width: width, height: height, pixels: shifted)
        let alignment = try Aligner.align(reference: reference, source: source, maxShift: 3)
        XCTAssertEqual(alignment.translation, Translation(x: -1, y: 2))
        let result = try Merger.cleanBurst([reference, source], translations: [.init(x: 0, y: 0), alignment.translation])
        XCTAssertEqual(result.origin, Translation(x: 1, y: 0))
        XCTAssertEqual(result.frame.width, 31)
        XCTAssertEqual(result.frame.height, 26)
        XCTAssertEqual(result.frame.pixels[0], original[1], accuracy: 1e-6)
    }

    func testAveragingReducesSyntheticIndependentNoise() throws {
        var state: UInt64 = 17
        func random() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float((state >> 40) & 0xffffff) / Float(0xffffff) - 0.5
        }
        let count = 64 * 64
        let frames = try (0..<4).map { _ in try LinearFrame(width: 64, height: 64, pixels: (0..<count).map { _ in 0.5 + random() * 0.2 }) }
        let merged = try Merger.cleanBurst(frames, translations: Array(repeating: .init(x: 0, y: 0), count: 4)).frame
        func rms(_ pixels: [Float]) -> Float { sqrt(pixels.reduce(0) { $0 + ($1 - 0.5) * ($1 - 0.5) } / Float(pixels.count)) }
        XCTAssertEqual(rms(merged.pixels) / rms(frames[0].pixels), 0.5, accuracy: 0.04)
    }

    func testInvalidAndLowTextureInputsFail() throws {
        XCTAssertThrowsError(try LinearFrame(width: Int.max, height: 2, pixels: []))
        let flat = try LinearFrame(width: 16, height: 16, pixels: Array(repeating: 1, count: 256))
        XCTAssertThrowsError(try Aligner.align(reference: flat, source: flat, maxShift: 2))
        XCTAssertThrowsError(try Merger.cleanBurst([flat, flat], translations: [.init(x: 0, y: 0), .init(x: Int.min, y: 0)]))
    }
    func testRejectsUnrelatedScene() throws {
        let a = try LinearFrame(width: 32, height: 32, pixels: (0..<1024).map { Float(($0 * 37) % 251) / 251 })
        let b = try LinearFrame(width: 32, height: 32, pixels: (0..<1024).map { Float(($0 * $0 * 13 + 9) % 241) / 241 })
        XCTAssertThrowsError(try Aligner.align(reference: a, source: b, maxShift: 3))
    }

    func testNoiseAwareMergeRejectsLargeOutlier() throws {
        let inputs = try [0.5, 0.51, 0.49, 1.0].map { try LinearFrame(width: 1, height: 1, pixels: [Float($0)]) }
        let offsets = Array(repeating: Translation(x: 0, y: 0), count: 4)
        let result = try Merger.cleanBurst(inputs, translations: offsets, noiseStandardDeviation: 0.02)
        XCTAssertEqual(result.frame.pixels[0], 0.5, accuracy: 0.0001)
    }

    func testValidatesCameraSetupAndWarnings() {
        func frame(camera: String? = "Sony A", focalLength: Double? = 50, aperture: Double? = 2.8) -> FrameMetadata {
            FrameMetadata(camera: camera, lens: "Lens A", focalLength: focalLength, aperture: aperture, focusDistance: 2, exposureTime: 0.01, iso: 100, width: 40, height: 30)
        }
        XCTAssertTrue(FrameValidator.validate([frame(), frame()]).canMerge)
        XCTAssertFalse(FrameValidator.validate([frame(), frame(camera: "Sony B")]).canMerge)
        XCTAssertFalse(FrameValidator.validate([frame(), frame(focalLength: nil)]).canMerge)
        let apertureChange = FrameValidator.validate([frame(), frame(aperture: 4)])
        XCTAssertTrue(apertureChange.canMerge)
        XCTAssertTrue(apertureChange.warnings.contains("Aperture differs."))
    }

    func testJobExcludesUnrelatedFrame() async throws {
        let pixels = (0..<1024).map { Float(($0 * 37) % 251) / 251 }
        let reference = try LinearFrame(width: 32, height: 32, pixels: pixels)
        let unrelated = try LinearFrame(width: 32, height: 32, pixels: (0..<1024).map { Float(($0 * $0 * 13 + 9) % 241) / 241 })
        let job = try await MergeJob.cleanBurst(frames: [reference, unrelated, reference], maxShift: 3)
        XCTAssertEqual(job.includedIndices, [0, 2])
        XCTAssertEqual(job.rejected.map(\.index), [1])
    }

}
