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
}
