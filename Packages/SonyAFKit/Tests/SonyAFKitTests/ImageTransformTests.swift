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
    func testInverseRectAndPreviewSizes() throws {
        for orientation in 1...8 {
            let large = try XCTUnwrap(ImageTransform(sensorSize: .init(width: 6000,height: 4000), viewSize: .init(width: 1200,height: 900), orientation: orientation))
            let small = try XCTUnwrap(ImageTransform(sensorSize: .init(width: 6000,height: 4000), viewSize: .init(width: 600,height: 450), orientation: orientation))
            let point = AFPoint(x: 0.21,y: 0.67)
            let a = try XCTUnwrap(large.forward(point)), b = try XCTUnwrap(small.forward(point))
            XCTAssertEqual(a.x/2,b.x,accuracy: 1e-8); XCTAssertEqual(a.y/2,b.y,accuracy: 1e-8)
            let rect = AFRect(x: 0.1,y: 0.2,width: 0.3,height: 0.4)
            let bounds = try XCTUnwrap(large.forwardBounds(rect))
            let inverse = try XCTUnwrap(large.inverseBounds(bounds))
            XCTAssertEqual(inverse.x,rect.x,accuracy: 1e-8); XCTAssertEqual(inverse.y,rect.y,accuracy: 1e-8)
            XCTAssertEqual(inverse.width,rect.width,accuracy: 1e-8); XCTAssertEqual(inverse.height,rect.height,accuracy: 1e-8)
        }
    }

    func testZoomTargetFallsBackWhenEyeIsOutsideCrop() throws {
        let crop = AFRect(x: 0.25,y: 0.25,width: 0.5,height: 0.5)
        let transform = try XCTUnwrap(ImageTransform(sensorSize: .init(width: 900,height: 600), viewSize: .init(width: 900,height: 600), crop: crop))
        let bad = AFRect(x: 0,y: 0,width: 0.1,height: 0.1)
        let face = AFRect(x: 0.4,y: 0.4,width: 0.2,height: 0.2)
        let low = AFValue(AFPoint(x: 0.5,y: 0.5), rawValues: [1], sourceTag: 1, confidence: .low)
        let selected = ZoomTargetSelector.select(sony: low, eyes: [bad], faces: [face], sonyTransform: transform, visionTransform: transform)
        XCTAssertEqual(selected.source, .face)
        let high = AFValue(AFPoint(x: 0.5,y: 0.5), rawValues: [1], sourceTag: 1, confidence: .high)
        XCTAssertEqual(ZoomTargetSelector.select(sony: high, eyes: [bad], faces: [face], sonyTransform: transform, visionTransform: transform).source, .focusPoint)
    }
    func testMarkedTargetInAllOrientationsAtActualSize() throws {
        let reference = AFPoint(x: 13.0/71.0, y: 34.0/53.0)
        let expected: [AFPoint] = [.init(x: reference.x,y: reference.y),.init(x: 1-reference.x,y: reference.y),.init(x: 1-reference.x,y: 1-reference.y),.init(x: reference.x,y: 1-reference.y),.init(x: reference.y,y: reference.x),.init(x: 1-reference.y,y: reference.x),.init(x: 1-reference.y,y: 1-reference.x),.init(x: reference.y,y: 1-reference.x)]
        for orientation in 1...8 {
            let fit = try XCTUnwrap(ImageTransform(sensorSize: .init(width: 71,height: 53), viewSize: .init(width: 400,height: 300), orientation: orientation))
            let marker = try XCTUnwrap(fit.forward(reference))
            let oriented = try XCTUnwrap(ImageTransform(sensorSize: fit.sensorSize, viewSize: fit.viewSize, orientation: orientation, coordinateSpace: .displayOriented))
            let independentlyMapped = try XCTUnwrap(oriented.forward(expected[orientation-1]))
            XCTAssertEqual(marker.x, independentlyMapped.x, accuracy: 1e-8); XCTAssertEqual(marker.y, independentlyMapped.y, accuracy: 1e-8)
            let zoom = try XCTUnwrap(fit.zoomForActualPixels(backingScaleFactor: 2))
            let unpanned = try XCTUnwrap(ImageTransform(sensorSize: fit.sensorSize, viewSize: fit.viewSize, orientation: orientation, zoom: zoom))
            let target = try XCTUnwrap(unpanned.forward(reference))
            let centered = try XCTUnwrap(ImageTransform(sensorSize: fit.sensorSize, viewSize: fit.viewSize, orientation: orientation, zoom: zoom, pan: unpanned.panToCenter(target)))
            let p = try XCTUnwrap(centered.forward(reference))
            XCTAssertEqual(p.x,200,accuracy: 1e-8); XCTAssertEqual(p.y,150,accuracy: 1e-8)
        }
    }

    func testOlderPhotoResultsCannotReplaceNewerRequest() {
        var generation = LoadGeneration()
        let first = generation.begin()
        XCTAssertTrue(generation.isCurrent(first))
        let second = generation.begin()
        XCTAssertFalse(generation.isCurrent(first))
        XCTAssertTrue(generation.isCurrent(second))
    }

}
