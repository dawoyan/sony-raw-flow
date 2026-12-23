import XCTest
@testable import SonyAFKit
final class ImageTransformTests: XCTestCase {
    func testRoundTripsAcrossOrientationsRotationAndCrop() throws {
        for orientation in 1...8 { for quarterTurns in 0..<4 { for straighten in [-0.07, 0.0, 0.09] {
            let t = try XCTUnwrap(ImageTransform(sensorSize: .init(width: 6000,height: 4000), viewSize: .init(width: 1000,height: 700), orientation: orientation, rotationRadians: Double(quarterTurns)*Double.pi/2+straighten, crop: .init(x: 0.1,y: 0.12,width: 0.75,height: 0.7), zoom: 2, pan: .init(x: 17,y: -23)))
            let p = AFPoint(x: 0.36,y: 0.62)
            let mapped = try XCTUnwrap(t.forward(p, clip: false))
            let inverse = try XCTUnwrap(t.inverse(mapped, clip: false))
            XCTAssertEqual(inverse.x, p.x, accuracy: 0.5/6000)
            XCTAssertEqual(inverse.y, p.y, accuracy: 0.5/4000)
            let rect = AFRect(x: 0.2,y: 0.3,width: 0.1,height: 0.2)
            let corners = t.inverseCorners(t.forwardCorners(rect))
            XCTAssertEqual(corners.count, 4)
            XCTAssertEqual(corners[0].x, rect.x, accuracy: 0.5/6000)
            XCTAssertEqual(corners[0].y, rect.y, accuracy: 0.5/4000)
        } } }
    }
    func testActualPixelScaleForBothBackingFactors() throws {
        let t = try XCTUnwrap(ImageTransform(sensorSize: .init(width: 6000,height: 4000), viewSize: .init(width: 1200,height: 800)))
        for scale in [1.0, 2.0] {
            let zoom = try XCTUnwrap(t.zoomForActualPixels(backingScaleFactor: scale))
            let actual = try XCTUnwrap(ImageTransform(sensorSize: t.sensorSize, viewSize: t.viewSize, zoom: zoom))
            XCTAssertEqual(actual.viewImageRect.width*scale/6000, 1, accuracy: 1e-10)
        }
    }
    func testLetterboxingAndCropVisibility() throws {
        let t = try XCTUnwrap(ImageTransform(sensorSize: .init(width: 6000,height: 4000), viewSize: .init(width: 1000,height: 1000), crop: .init(x: 0.25,y: 0.25,width: 0.5,height: 0.5)))
        XCTAssertNil(t.forward(.init(x: 0.1,y: 0.1)))
        let center = try XCTUnwrap(t.forward(.init(x: 0.5,y: 0.5)))
        XCTAssertEqual(center.x, 500, accuracy: 1e-8); XCTAssertEqual(center.y, 500, accuracy: 1e-8)
    }
}
