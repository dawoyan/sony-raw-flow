import XCTest
import Core
@testable import Imaging

final class ColorRecipeTests: XCTestCase {
    func testNeutralToneControlsAreIdentity() {
        for step in 0...100 {
            let value = Double(step) / 100
            XCTAssertEqual(ColorRecipeAdjustment.toneValue(value, blacks: 0, whites: 0, midtones: 0, points: []), value, accuracy: 1e-12)
        }
    }

    func testSyntheticLinearBlackOffsetAndToneCurve() {
        let lifted = ColorRecipeAdjustment.toneValue(0.04, blacks: 0.5, whites: 0, midtones: 0, points: [])
        XCTAssertLessThan(lifted, 0.001)
        XCTAssertEqual(ColorRecipeAdjustment.toneValue(0.5, blacks: 0, whites: 0, midtones: 0, points: [ToneCurvePoint(input: 0.5, output: 0.7)]), 0.7, accuracy: 0.01)
    }

    func testOldRecipesDefaultNewColorControlsToNeutral() throws {
        let old = try JSONDecoder().decode(EditRecipe.self, from: Data("{\"version\":1,\"exposure\":0.2}".utf8))
        XCTAssertEqual(old.whites, 0)
        XCTAssertEqual(old.blacks, 0)
        XCTAssertEqual(old.midtones, 0)
        XCTAssertEqual(old.blackPointRed, 0)
        XCTAssertEqual(old.whiteBalanceBlue, 1)
        XCTAssertEqual(old.hueSaturation, Array(repeating: 0, count: 8))
    }

    func testNewColorRecipeRoundTrips() throws {
        var recipe = EditRecipe()
        recipe.whites = 0.4
        recipe.blackPointBlue = -0.02
        recipe.whiteBalanceRed = 1.04
        recipe.hueSaturation[5] = -0.2
        recipe.toneCurve = [ToneCurvePoint(input: 0.35, output: 0.42)]
        XCTAssertEqual(try JSONDecoder().decode(EditRecipe.self, from: JSONEncoder().encode(recipe)), recipe)
    }
}
