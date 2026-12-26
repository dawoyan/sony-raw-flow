import XCTest
import Core
import Imaging

final class AutoLightTests: XCTestCase {
    func testDarkAndBrightImagesMoveExposureInOppositeDirections() throws {
        var dark = [Int](repeating: 0, count: 64)
        dark[10] = 100
        var bright = [Int](repeating: 0, count: 64)
        bright[54] = 100
        XCTAssertGreaterThan(try XCTUnwrap(AutoLightSuggestion.estimate(histogram: dark)).exposure, 0)
        XCTAssertLessThan(try XCTUnwrap(AutoLightSuggestion.estimate(histogram: bright)).exposure, 0)
    }

    func testBrightSnowDoesNotDarkenSubjectOrLiftBlacks() throws {
        var histogram = [Int](repeating: 0, count: 64)
        histogram[6] = 20; histogram[50] = 80
        let suggestion = try XCTUnwrap(AutoLightSuggestion.estimate(histogram: histogram))
        XCTAssertEqual(suggestion.exposure, 0)
        XCTAssertGreaterThanOrEqual(suggestion.blacks, 0)
        XCTAssertGreaterThan(suggestion.shadows, 0)
    }

    func testApplyingPreservesOtherEdits() throws {
        var histogram = [Int](repeating: 0, count: 64)
        histogram[20] = 100
        let suggestion = try XCTUnwrap(AutoLightSuggestion.estimate(histogram: histogram))
        var recipe = EditRecipe()
        recipe.temperature = 500
        suggestion.applying(to: &recipe)
        XCTAssertEqual(recipe.temperature, 500)
        XCTAssertEqual(recipe.exposure, suggestion.exposure)
        XCTAssertNil(AutoLightSuggestion.estimate(histogram: [0, 0]))
        XCTAssertNil(AutoLightSuggestion.estimate(histogram: [1, -1]))
    }
}
