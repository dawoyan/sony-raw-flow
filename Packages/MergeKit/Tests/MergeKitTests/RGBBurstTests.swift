import XCTest
@testable import MergeKit
final class RGBBurstTests: XCTestCase {
    func testSharedMaskAndMovingPixel() throws {
        let ref = try RGBFrame(width: 2, height: 1, pixels: [0.2,0.4,0.6, 0.3,0.3,0.3])
        let other = try RGBFrame(width: 2, height: 1, pixels: [0.21,0.41,0.61, 0.3,0.3,0.9])
        let result = try RGBMerger.merge([ref,other], translations: [.init(x: 0,y: 0), .init(x: 0,y: 0)], noiseSigma: 0.02)
        XCTAssertEqual(result.frame.pixels[0], 0.205, accuracy: 1e-6)
        XCTAssertEqual(Array(result.frame.pixels[3...5]), [0.3,0.3,0.3])
        XCTAssertEqual(result.rejectionMask, [0,1])
    }
    func testOutsideSamplesAreOmitted() throws {
        let a = try RGBFrame(width: 2, height: 1, pixels: [0.2,0.2,0.2,0.5,0.5,0.5])
        let b = try RGBFrame(width: 2, height: 1, pixels: [0.2,0.2,0.2,0.3,0.3,0.3])
        let out = try RGBMerger.merge([a,b], translations: [.init(x: 0,y: 0),.init(x: 1,y: 0)], noiseSigma: 1)
        XCTAssertEqual(out.frame.pixels[0], 0.25, accuracy: 1e-6)
        XCTAssertEqual(out.frame.pixels[3], 0.5, accuracy: 1e-6)
    }
    func testPyramidFindsSyntheticSubpixelTranslation() throws {
        let w = 96, h = 96, shiftX = 2.375, shiftY = -1.625
        func scene(_ x: Double, _ y: Double) -> Float {
            Float(0.5 + 0.12*sin(x*0.27) + 0.13*cos(y*0.21) + 0.1*sin(x*0.13+y*0.19) + 0.05*cos(x*0.31-y*0.23))
        }
        let ref = try LinearFrame(width: w, height: h, pixels: (0..<(w*h)).map { scene(Double($0%w),Double($0/w)) })
        let source = try LinearFrame(width: w, height: h, pixels: (0..<(w*h)).map { scene(Double($0%w)-shiftX,Double($0/w)-shiftY) })
        let match = try PyramidAligner.align(reference: ref, source: source, maxShift: 8)
        XCTAssertEqual(match.translation.x, shiftX, accuracy: 0.25)
        XCTAssertEqual(match.translation.y, shiftY, accuracy: 0.25)
    }

    func testNoiseModelIncreasesWithBrightness() throws {
        let model = try NoiseModel(readNoise: 0.01, shotNoise: 0.001)
        XCTAssertGreaterThan(model.sigma(luminance: 0.8), model.sigma(luminance: 0.1))
        XCTAssertThrowsError(try NoiseModel(readNoise: 0, shotNoise: -1))
    }

    func testRGBIndependentNoiseFallsNearSquareRootN() throws {
        var state: UInt64 = 1123
        func uniform() -> Double { state = state &* 6364136223846793005 &+ 1; return (Double(state >> 11) + 1) / (Double(UInt64(1) << 53) + 1) }
        func normal() -> Float { Float(sqrt(-2*log(uniform()))*cos(2*Double.pi*uniform())) }
        let w = 64, h = 64, sigma: Float = 0.02
        let frames = try (0..<4).map { _ in try RGBFrame(width: w, height: h, pixels: (0..<(w*h*3)).map { _ in 0.5+sigma*normal() }) }
        let result = try RGBMerger.merge(frames, translations: Array(repeating: .init(x: 0, y: 0), count: 4), noiseSigma: sigma)
        func rms(_ pixels: [Float]) -> Double { sqrt(pixels.reduce(0.0) { $0 + pow(Double($1)-0.5, 2) } / Double(pixels.count)) }
        XCTAssertEqual(rms(result.frame.pixels)/rms(frames[0].pixels), 0.5, accuracy: 0.075)
    }
    func testMismatchedRGBFramesFail() throws {
        let a = try RGBFrame(width: 2, height: 1, pixels: Array(repeating: 0.5, count: 6))
        let b = try RGBFrame(width: 1, height: 1, pixels: Array(repeating: 0.5, count: 3))
        XCTAssertThrowsError(try RGBMerger.merge([a,b], translations: [.init(x: 0,y: 0), .init(x: 0,y: 0)], noiseSigma: 0.01))
    }

    func testSameExposureValidationBlocksDifferences() {
        func metadata(_ exposure: Double?) -> FrameMetadata {
            FrameMetadata(camera: "A", lens: "L", focalLength: 50, aperture: 2.8, focusDistance: nil, exposureTime: exposure, iso: 100, width: 100, height: 100)
        }
        XCTAssertTrue(FrameValidator.validateSameExposure([metadata(0.01), metadata(0.01)]).canMerge)
        XCTAssertFalse(FrameValidator.validateSameExposure([metadata(0.01), metadata(0.02)]).canMerge)
        XCTAssertFalse(FrameValidator.validateSameExposure([metadata(0.01), metadata(nil)]).canMerge)
    }

}
