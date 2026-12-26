import XCTest
import CoreGraphics
import Core
@testable import Analysis
@testable import Imaging

final class AnimalDetailTests: XCTestCase {
    private func flat(_ color: [UInt8]) -> [UInt8] { Array(repeating: color + [255], count: 40 * 40).flatMap { $0 } }

    func testBlueCastOnPaleFurIsCorrectedAndWarmLightIsKept() throws {
        // Wall and fur color measured on a cat photo.
        let blue = try XCTUnwrap(NeutralCast.measure(width: 40, height: 40, rgba: flat([158, 150, 169])))
        XCTAssertLessThan(blue.blueGain, 0.9)
        XCTAssertGreaterThanOrEqual(blue.blueGain, 0.78)
        XCTAssertLessThan(blue.redGain, 1)
        XCTAssertNil(NeutralCast.measure(width: 40, height: 40, rgba: flat([150, 150, 150])))
        XCTAssertNil(NeutralCast.measure(width: 40, height: 40, rgba: flat([170, 155, 145])))
        XCTAssertNil(NeutralCast.measure(width: 40, height: 40, rgba: flat([20, 40, 200])), "A blue object is not a cast")
    }

    func testFurAndBackgroundShareTheColorCorrection() throws {
        // A blue wall on the left half, warmer white fur on the right.
        var rgba: [UInt8] = []
        for _ in 0..<40 { for x in 0..<40 { rgba += x < 24 ? [158, 150, 169, 255] : [160, 150, 152, 255] } }
        let mask = SubjectMaskAdjustment(width: 40, height: 40, mask: Data((0..<1600).map { index -> UInt8 in index % 40 < 24 ? 0 : 255 }))
        let wall = try XCTUnwrap(NeutralCast.measure(width: 40, height: 40, rgba: rgba))
        let both = try XCTUnwrap(NeutralCast.measure(width: 40, height: 40, rgba: rgba, animal: mask))
        XCTAssertLessThan(both.blueToGreen, wall.blueToGreen)
        XCTAssertGreaterThan(both.blueGain, wall.blueGain)
        XCTAssertLessThan(both.blueGain, 1)
    }

    func testDullFurIsBrightened() throws {
        var middle = [Int](repeating: 0, count: 64); middle[30] = 100
        let light = try XCTUnwrap(AutoLightSuggestion.estimate(histogram: middle))
        let mask = SubjectMaskAdjustment(width: 1, height: 1, mask: Data([255]), exposure: 0)
        let suggestion = AutoEnhanceResult(light: light, subject: mask, whiteBalance: nil)
        var recipe = EditRecipe()
        suggestion.applyingAnimal(to: &recipe, animal: AnimalDetail(count: 1, eyes: [], mask: mask, cast: nil, headroom: 1.5))
        XCTAssertEqual(try XCTUnwrap(recipe.subjectMask).exposure, 0.4, accuracy: 1e-9)
    }

    func testEyeAreasFollowTheSizeOfTheHead() {
        let near = AnimalDetail.eyeRegions(left: CGPoint(x: 0.5, y: 0.5), right: CGPoint(x: 0.62, y: 0.5), nose: nil, aspect: 1.5)
        let far = AnimalDetail.eyeRegions(left: CGPoint(x: 0.5, y: 0.5), right: CGPoint(x: 0.52, y: 0.5), nose: nil, aspect: 1.5)
        XCTAssertEqual(near.count, 2)
        XCTAssertEqual(near[0].width, 0.054, accuracy: 1e-9)
        XCTAssertEqual(near[0].height, 0.081, accuracy: 1e-9)
        XCTAssertEqual(near[0].x + near[0].width / 2, 0.5, accuracy: 1e-9)
        XCTAssertLessThan(far[0].width, 0.01)
        XCTAssertTrue(AnimalDetail.eyeRegions(left: CGPoint(x: 0.5, y: 0.5), right: nil, nose: nil, aspect: 1.5).isEmpty)
    }

    func testWhiteFurIsNotOverexposed() throws {
        var dark = [Int](repeating: 0, count: 64); dark[8] = 100
        let light = try XCTUnwrap(AutoLightSuggestion.estimate(histogram: dark))
        let mask = SubjectMaskAdjustment(width: 1, height: 1, mask: Data([255]), exposure: 0.8)
        let suggestion = AutoEnhanceResult(light: light, subject: mask, whiteBalance: nil)
        var white = [Int](repeating: 0, count: 64); white[58] = 100
        XCTAssertLessThan(AnimalDetail.exposureRoom(white), 0.2)
        XCTAssertGreaterThan(AnimalDetail.exposureRoom(dark), 2)
        let eye = FaceRegion(x: 0.4, y: 0.4, width: 0.05, height: 0.07)
        var recipe = EditRecipe()
        suggestion.applyingAnimal(to: &recipe, animal: AnimalDetail(count: 1, eyes: [eye], mask: mask, cast: nil, headroom: AnimalDetail.exposureRoom(white)))
        XCTAssertEqual(try XCTUnwrap(recipe.subjectMask).exposure, 0)
        XCTAssertGreaterThan(try XCTUnwrap(recipe.subjectMask).texture, 0)
        XCTAssertEqual(recipe.eyeRegions, [eye])
        XCTAssertEqual(recipe.faceSmoothing, 0, "Fur must not be smoothed")
        XCTAssertEqual(recipe.whiteBalanceBlue, 1)
    }
}
