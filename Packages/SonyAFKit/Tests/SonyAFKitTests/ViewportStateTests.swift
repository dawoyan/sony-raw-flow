import XCTest
@testable import SonyAFKit
final class ViewportStateTests: XCTestCase {
    func testZoomAnchorAndClamp() throws {
        var v = try XCTUnwrap(ViewportState(imageSize: .init(width: 2000,height: 1600), viewSize: .init(width: 800,height: 600), backingScale: 2))
        let p = AFPoint(x: 450,y: 310), old = v.imageRect
        let x = (p.x-old.x)/old.width, y = (p.y-old.y)/old.height
        v.zoom(to: 2, at: p)
        let r = v.imageRect
        XCTAssertEqual(r.x+x*r.width,p.x,accuracy: 0.5); XCTAssertEqual(r.y+y*r.height,p.y,accuracy: 0.5)
        v.pan(dx: 100000,dy: -100000)
        XCTAssertLessThanOrEqual(v.imageRect.x,0); XCTAssertGreaterThanOrEqual(v.imageRect.x+v.imageRect.width,800)
    }
    func testRectangleZoomAndTinyDrag() throws {
        var v = try XCTUnwrap(ViewportState(imageSize: .init(width: 2400,height: 1600), viewSize: .init(width: 900,height: 600), backingScale: 2))
        XCTAssertFalse(v.zoom(from: .init(x: 100,y: 100),to: .init(x: 105,y: 105)))
        XCTAssertTrue(v.zoom(from: .init(x: 600,y: 400),to: .init(x: 300,y: 250)))
        XCTAssertGreaterThan(v.scale,v.fitScale)
        v.fit(); XCTAssertTrue(v.zoom(from: .init(x: -100,y: 200),to: .init(x: 500,y: 400)))
    }
    func testStepsResizeAndSmallImage() throws {
        for backing in [1.0,2.0] {
            var v = try XCTUnwrap(ViewportState(imageSize: .init(width: 4000,height: 3000), viewSize: .init(width: 800,height: 600), backingScale: backing))
            XCTAssertEqual(v.step(up: true), backing == 1 ? 0.25 : 0.5)
            v.zoom(to: 1,at: .init(x: 400,y: 300)); XCTAssertEqual(v.scale,1)
            let c = v.center; v.resize(viewSize: .init(width: 900,height: 700),imageSize: v.imageSize,backingScale: backing)
            XCTAssertEqual(v.center.x,c.x,accuracy: 1e-8); XCTAssertEqual(v.center.y,c.y,accuracy: 1e-8)
            v.fit(); v.resize(viewSize: .init(width: 700,height: 500),imageSize: v.imageSize,backingScale: backing); XCTAssertTrue(v.isFit)
        }
        var small = try XCTUnwrap(ViewportState(imageSize: .init(width: 100,height: 100),viewSize: .init(width: 400,height: 400),backingScale: 1))
        small.zoom(to: 1,at: .init(x: 200,y: 200)); XCTAssertEqual(small.scale,1); XCTAssertEqual(small.center,AFPoint(x: 0.5,y: 0.5))
    }
    func testWideTallRectanglesAndPanCentering() throws {
        for pair in [(AFPoint(x: 50,y: 250),AFPoint(x: 750,y: 350)), (AFPoint(x: 350,y: 50),AFPoint(x: 450,y: 550)), (AFPoint(x: 450,y: 550),AFPoint(x: 350,y: 50))] {
            var v = try XCTUnwrap(ViewportState(imageSize: .init(width: 1600,height: 1200), viewSize: .init(width: 800,height: 600), backingScale: 1))
            XCTAssertTrue(v.zoom(from: pair.0,to: pair.1)); XCTAssertGreaterThanOrEqual(v.scale, v.fitScale)
            let r = v.imageRect
            XCTAssertLessThanOrEqual(r.x, 0.001); XCTAssertLessThanOrEqual(r.y,0.001)
        }
    }
    func testStepsAndLimits() throws {
        var v = try XCTUnwrap(ViewportState(imageSize: .init(width: 8000,height: 6000), viewSize: .init(width: 800,height: 600), backingScale: 1))
        let c = AFPoint(x: 400,y: 300)
        for step in [0.25,0.5,1,2,4,8] { XCTAssertEqual(v.step(up: true),step,accuracy: 1e-10); v.zoom(to: step,at: c) }
        v.zoom(to: 100,at: c); XCTAssertEqual(v.scale,8)
        for step in [4.0,2,1,0.5,0.25,0.1] { XCTAssertEqual(v.step(up: false),step,accuracy: 1e-10); v.zoom(to: step,at: c) }
        XCTAssertTrue(v.isFit)
    }

    func testRotatedCroppedOverlayUsesViewportGeometry() throws {
        let crop = AFRect(x: 0.1,y: 0.15,width: 0.7,height: 0.65)
        let fit = try XCTUnwrap(ImageTransform(sensorSize: .init(width: 6000,height: 4000),viewSize: .init(width: 900,height: 600),orientation: 6,rotationRadians: 0.08,crop: crop))
        var viewport = try XCTUnwrap(ViewportState(imageSize: .init(width: fit.rotatedSize.width*crop.width,height: fit.rotatedSize.height*crop.height),viewSize: fit.viewSize,backingScale: 2))
        viewport.zoom(to: 2,at: .init(x: 450,y: 300)); viewport.pan(dx: 24,dy: -16)
        let rect = viewport.imageRect
        let pan = AFPoint(x: rect.x-(fit.viewSize.width-rect.width)/2,y: rect.y-(fit.viewSize.height-rect.height)/2)
        let transform = try XCTUnwrap(ImageTransform(sensorSize: fit.sensorSize,viewSize: fit.viewSize,orientation: 6,rotationRadians: 0.08,crop: crop,zoom: viewport.scale/viewport.fitScale,pan: pan))
        XCTAssertEqual(transform.viewImageRect.x,rect.x,accuracy: 1e-8)
        XCTAssertEqual(transform.viewImageRect.y,rect.y,accuracy: 1e-8)
        let point = AFPoint(x: 0.42,y: 0.56)
        let mapped = try XCTUnwrap(transform.forward(point)); let inverse = try XCTUnwrap(transform.inverse(mapped))
        XCTAssertEqual(inverse.x,point.x,accuracy: 0.5/6000); XCTAssertEqual(inverse.y,point.y,accuracy: 0.5/4000)
    }

}
