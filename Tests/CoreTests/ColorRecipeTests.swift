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

    func testLightroomDirectionForBlackAndWhiteControls() {
        let base = ColorRecipeAdjustment.toneValue(0.12, blacks: 0, whites: 0, midtones: 0, points: [])
        let lifted = ColorRecipeAdjustment.toneValue(0.12, blacks: LightScale.storedBlacks(control: 0.4), whites: 0, midtones: 0, points: [])
        let bright = ColorRecipeAdjustment.toneValue(0.8, blacks: 0, whites: 0.4, midtones: 0, points: [])
        XCTAssertGreaterThan(lifted, base)
        XCTAssertGreaterThan(bright, 0.8)
        XCTAssertEqual(LightScale.blacksControl(stored: LightScale.storedBlacks(control: 0.4)), 0.4)
    }

    func testBlackAndWhiteAdjustmentsStayAtTheirRespectiveEnds() {
        for value in [0.4, 0.5, 0.7, 0.95] {
            XCTAssertEqual(ColorRecipeAdjustment.toneValue(value, blacks: 1, whites: 0, midtones: 0, points: []), value, accuracy: 1e-12)
        }
        for value in [0.05, 0.3, 0.5, 0.6] {
            XCTAssertEqual(ColorRecipeAdjustment.toneValue(value, blacks: 0, whites: 1, midtones: 0, points: []), value, accuracy: 1e-12)
        }
        for black in [-1.0, 1.0] { for white in [-1.0, 1.0] {
            var previous = 0.0
            for step in 0...1000 {
                let adjusted = ColorRecipeAdjustment.toneValue(Double(step) / 1000, blacks: black, whites: white, midtones: 0, points: [])
                XCTAssertGreaterThanOrEqual(adjusted + 1e-12, previous)
                previous = adjusted
            }
        } }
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

    func testSyntheticBlueShadowOffsetAndNeutralSnowEstimate() throws {
        var rgba = [UInt8](repeating: 255, count: 64 * 64 * 4)
        for y in 0..<64 { for x in 0..<64 {
            let i = (y * 64 + x) * 4
            let color: (UInt8, UInt8, UInt8) = y < 32 ? (72, 68, 100) : (221, 220, 226)
            rgba[i] = color.0; rgba[i + 1] = color.1; rgba[i + 2] = color.2
        } }
        let suggestion = try XCTUnwrap(HazeCastAnalyzer.estimate(width: 64, height: 64, rgba: rgba))
        XCTAssertLessThan(suggestion.blackOffsetsLinear.2, suggestion.blackOffsetsLinear.0)
        XCTAssertLessThan(suggestion.whiteBalanceGains.2, 1)
        XCTAssertFalse(suggestion.skipped)
        XCTAssertLessThanOrEqual(suggestion.blackOffsetsLinear.0, 0)
        XCTAssertLessThanOrEqual(suggestion.blackOffsetsLinear.1, 0)
        XCTAssertLessThanOrEqual(suggestion.blackOffsetsLinear.2, 0)
        var recipe = EditRecipe()
        suggestion.applying(to: &recipe, strength: 1)
        XCTAssertEqual(recipe.blackPointBlue, suggestion.blackOffsetsLinear.2)
        XCTAssertEqual(recipe.whiteBalanceBlue, suggestion.whiteBalanceGains.2)
    }

    func testHighKeyAndFogAreSkipped() throws {
        let highKey = [UInt8](repeating: 235, count: 32 * 32 * 4)
        XCTAssertTrue(try XCTUnwrap(HazeCastAnalyzer.estimate(width: 32, height: 32, rgba: highKey)).skipped)
        let fog = [UInt8](repeating: 128, count: 32 * 32 * 4)
        XCTAssertTrue(try XCTUnwrap(HazeCastAnalyzer.estimate(width: 32, height: 32, rgba: fog)).skipped)
    }

    func testColoredSunsetWithoutNeutralHighlightDoesNotShiftShadowHue() throws {
        var rgba = [UInt8](repeating: 255, count: 32 * 32 * 4)
        for y in 0..<32 { for x in 0..<32 {
            let i = (y * 32 + x) * 4
            let color: (UInt8, UInt8, UInt8) = y < 16 ? (30, 15, 8) : (230, 120, 45)
            rgba[i] = color.0; rgba[i+1] = color.1; rgba[i+2] = color.2
        } }
        let result = try XCTUnwrap(HazeCastAnalyzer.estimate(width: 32, height: 32, rgba: rgba))
        XCTAssertFalse(result.skipped)
        XCTAssertEqual(result.blackOffsetsLinear.0, result.blackOffsetsLinear.1)
        XCTAssertEqual(result.blackOffsetsLinear.1, result.blackOffsetsLinear.2)
        XCTAssertEqual(result.whiteBalanceGains.0, 1)
        XCTAssertEqual(result.whiteBalanceGains.1, 1)
        XCTAssertEqual(result.whiteBalanceGains.2, 1)
    }

    func testSubjectMaskBrushAddsAndErasesPixels() {
        let initial = SubjectMaskAdjustment(width: 16, height: 16, mask: Data(repeating: 0, count: 256))
        let painted = SubjectMaskBrush.apply(initial, points: [MaskPoint(x: 0.5, y: 0.5)], diameter: 0.5, include: true)
        XCTAssertEqual(painted.mask[8 * 16 + 8], 255)
        let erased = SubjectMaskBrush.apply(painted, points: [MaskPoint(x: 0.5, y: 0.5)], diameter: 0.5, include: false)
        XCTAssertEqual(erased.mask[8 * 16 + 8], 0)
        XCTAssertEqual(erased.mask[0], 0)
    }

    func testToneDiagnosticsReportExpectedInformationalWarnings() throws {
        var rgba = [UInt8](repeating: 255, count: 64 * 64 * 4)
        for y in 0..<64 { for x in 0..<64 {
            let i = (y * 64 + x) * 4
            let color: (UInt8, UInt8, UInt8) = y < 32 ? (60, 50, 90) : (230, 225, 250)
            rgba[i] = color.0; rgba[i+1] = color.1; rgba[i+2] = color.2
        } }
        for i in 0..<80 { let p = i * 4; rgba[p] = 255; rgba[p+1] = 255; rgba[p+2] = 255 }
        let analysis = try XCTUnwrap(ToneDiagnostics.analyze(width: 64, height: 64, rgba: rgba))
        XCTAssertTrue(analysis.warnings.contains(.liftedBlacks))
        XCTAssertTrue(analysis.warnings.contains(.highlightCast))
        XCTAssertTrue(analysis.warnings.contains(.shadowCast))
        XCTAssertTrue(analysis.warnings.contains(.clippedHighlights))
        XCTAssertEqual(analysis.histogram.reduce(0, +), 64 * 64)
    }

    func testWhiteBalanceSamplesFiveByFiveAndWarnsForBadAreas() throws {
        let width = 9, height = 9
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height { for x in 0..<width {
            let i = (y * width + x) * 4
            rgba[i] = 205; rgba[i+1] = 190; rgba[i+2] = 190
        } }
        let neutral = try XCTUnwrap(HazeCastAnalyzer.sampleWhiteBalance(width: width, height: height, rgba: rgba, normalizedX: 0.5, normalizedY: 0.5))
        XCTAssertNil(neutral.warning)
        XCTAssertLessThan(neutral.redGain, 1)
        XCTAssertGreaterThan(neutral.greenGain, 1)
        let dark = [UInt8](repeating: 2, count: width * height * 4)
        XCTAssertTrue(try XCTUnwrap(HazeCastAnalyzer.sampleWhiteBalance(width: width, height: height, rgba: dark, normalizedX: 0.5, normalizedY: 0.5)).warning?.contains("too dark") == true)
        var colored = rgba
        for i in stride(from: 0, to: colored.count, by: 4) { colored[i] = 230; colored[i+1] = 90; colored[i+2] = 80 }
        XCTAssertTrue(try XCTUnwrap(HazeCastAnalyzer.sampleWhiteBalance(width: width, height: height, rgba: colored, normalizedX: 0.5, normalizedY: 0.5)).warning?.contains("strongly colored") == true)
    }
}
