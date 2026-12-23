import XCTest
import SonyAFKit
@testable import SmartCull
final class SmartCullTests: XCTestCase {
    let eye = AFRect(x: 0.48,y: 0.48,width: 0.04,height: 0.04)
    let face = AFRect(x: 0.3,y: 0.3,width: 0.4,height: 0.4)
    func testRegionPriorityAndNearbyEye() {
        let point = AFValue(AFPoint(x: 0.5,y: 0.5), rawValues: [1], sourceTag: 1, confidence: .high)
        let s = FocusRegionSelector.select(sony: point, eyes: [eye], faces: [face], saliency: face)
        XCTAssertEqual(s.primary.source, .sony); XCTAssertEqual(s.nearbyEye?.source, .eye)
        XCTAssertEqual(FocusRegionSelector.select(sony: nil, eyes: [eye], faces: [face], saliency: face).primary.source, .eye)
        XCTAssertEqual(FocusRegionSelector.select(sony: nil, eyes: [], faces: [face], saliency: face).primary.source, .face)
        XCTAssertEqual(FocusRegionSelector.select(sony: nil, eyes: [], faces: [], saliency: face).primary.source, .saliency)
        XCTAssertEqual(FocusRegionSelector.select(sony: nil, eyes: [], faces: [], saliency: nil).primary.source, .center)
    }
    func testReasonsCanOnlyReturnReview() {
        let point = AFValue(AFPoint(x: 0.5,y: 0.5), rawValues: [1], sourceTag: 1, confidence: .high)
        let s = FocusRegionSelector.select(sony: point, eyes: [eye], faces: [face], saliency: nil)
        guard case let .review(reasons) = CullDecision.evaluate(selection: s, sonyConfidence: .high, focusOffFace: true, hasFace: true, focusSharpness: 100, faceSharpness: 10, eyeSharpness: 5) else { return XCTFail("Expected review") }
        XCTAssertTrue(reasons.contains(.focusOnBackground)); XCTAssertTrue(reasons.contains(.afMissedSubject)); XCTAssertTrue(reasons.contains(.eyeSoft))
        let center = FocusRegionSelector.select(sony: nil, eyes: [], faces: [], saliency: nil)
        guard case let .review(other) = CullDecision.evaluate(selection: center, sonyConfidence: .low, focusOffFace: false, hasFace: false, focusSharpness: nil, faceSharpness: nil, eyeSharpness: nil) else { return XCTFail("Expected review") }
        XCTAssertTrue(other.contains(.uncertainFocusPoint)); XCTAssertTrue(other.contains(.noReliableRegion))
    }
    func testSharpnessUsesActualSamples() {
        let flat = [UInt8](repeating: 100, count: 81)
        var edge = flat
        for y in 0..<9 { for x in 5..<9 { edge[y*9+x] = 220 } }
        XCTAssertEqual(FullResolutionSharpness.measure(pixels: flat, width: 9, height: 9), 0)
        XCTAssertGreaterThan(FullResolutionSharpness.measure(pixels: edge, width: 9, height: 9) ?? 0, 100)
        XCTAssertNil(FullResolutionSharpness.measure(pixels: [], width: 9, height: 9))
    }

}
