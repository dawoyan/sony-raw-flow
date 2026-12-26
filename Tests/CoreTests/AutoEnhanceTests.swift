import XCTest
import CoreVideo
import CoreGraphics
import Core
@testable import Analysis
@testable import Imaging

final class AutoEnhanceTests: XCTestCase {
    func testVisionFloatingPointMaskConversion() throws {
        for format in [kCVPixelFormatType_OneComponent32Float, kCVPixelFormatType_OneComponent16Half, kCVPixelFormatType_OneComponent8] {
            var optional: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, 3, 2, format, nil, &optional), kCVReturnSuccess)
            let buffer = try XCTUnwrap(optional)
            XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<2 {
                let row = base.advanced(by: y * stride)
                for x in 0..<3 {
                    let v = Float(x) / 2
                    if format == kCVPixelFormatType_OneComponent32Float { row.assumingMemoryBound(to: Float.self)[x] = v }
                    else if format == kCVPixelFormatType_OneComponent16Half { row.assumingMemoryBound(to: Float16.self)[x] = Float16(v) }
                    else { row.assumingMemoryBound(to: UInt8.self)[x] = UInt8((v * 255).rounded()) }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let result = try SubjectVision.copyMask(buffer)
            XCTAssertEqual(Array(result.2), [0, 128, 255, 0, 128, 255])
        }
    }

    func testSubjectHistogramUsesTheSelectedPixels() throws {
        let width = 32, height = 16
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        var mask = Data(repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width {
            let value: UInt8 = y < height / 2 ? 40 : 220
            let i = (y * width + x) * 4
            rgba[i] = value; rgba[i + 1] = value; rgba[i + 2] = value
            if y < height / 2 { mask[y * width + x] = 255 }
        } }
        let image = try RetouchBitmap.image(RetouchPixels(width: width, height: height, rgba: rgba), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        let histogram = try XCTUnwrap(ToneDiagnostics.subjectHistogram(image, mask: SubjectMaskAdjustment(width: width, height: height, mask: mask)))
        XCTAssertEqual(histogram.reduce(0, +), width * height / 2)
        XCTAssertEqual(histogram[8...11].reduce(0, +), width * height / 2)
    }

    func testPortraitBuildsOnAutoForADarkPhoto() throws {
        var histogram = [Int](repeating: 0, count: 64); histogram[8] = 100
        let light = try XCTUnwrap(AutoLightSuggestion.estimate(histogram: histogram))
        XCTAssertGreaterThan(light.exposure, 0)
        let subject = SubjectMaskAdjustment(width: 1, height: 1, mask: Data([255]), exposure: 0.6)
        let suggestion = AutoEnhanceResult(light: light, subject: subject, whiteBalance: (1.02, 1, 0.97))
        var automatic = EditRecipe(), portrait = EditRecipe()
        suggestion.applying(to: &automatic)
        suggestion.applyingPortrait(to: &portrait)
        XCTAssertEqual(portrait.exposure, automatic.exposure)
        XCTAssertEqual(portrait.subjectMask, automatic.subjectMask)
        XCTAssertEqual(portrait.whiteBalanceRed, automatic.whiteBalanceRed)
        XCTAssertGreaterThanOrEqual(portrait.shadows, automatic.shadows)
        XCTAssertEqual(portrait.faceSmoothing, 0, "No face was found")
    }

    func testPortraitCorrectsBlueSkinAndProtectsABrightFace() throws {
        var histogram = [Int](repeating: 0, count: 64); histogram[8] = 100
        let light = try XCTUnwrap(AutoLightSuggestion.estimate(histogram: histogram))
        let subject = SubjectMaskAdjustment(width: 1, height: 1, mask: Data([255]), exposure: 0.8)
        let suggestion = AutoEnhanceResult(light: light, subject: subject, whiteBalance: nil)
        let face = FaceRegion(x: 0.4, y: 0.4, width: 0.2, height: 0.3)
        func portrait(_ skin: SkinTone) -> EditRecipe {
            var recipe = EditRecipe()
            suggestion.applyingPortrait(to: &recipe, detail: PortraitDetail(faces: [face], eyes: [face], teeth: [TeethRegion(area: face, skinRedness: 1.9)], skin: skin))
            return recipe
        }
        let cold = portrait(SkinTone(luminance: 0.3, blueToGreen: 1))
        XCTAssertEqual(cold.whiteBalanceBlue, 0.8, accuracy: 0.001)
        XCTAssertLessThan(try XCTUnwrap(cold.subjectMask).exposure, 0.8)
        XCTAssertEqual(cold.faceRegions, [face])
        XCTAssertGreaterThan(cold.eyeLight, 0)
        XCTAssertGreaterThan(cold.teethWhitening, 0)
        // Natural light and deeper skin are left alone.
        let natural = portrait(SkinTone(luminance: 0.05, blueToGreen: 0.5))
        XCTAssertEqual(natural.whiteBalanceBlue, 1)
        XCTAssertEqual(try XCTUnwrap(natural.subjectMask).exposure, 0.8)
    }

    /// Colors measured in a dark photo where a fixed limit missed real teeth.
    func testTeethAreFoundInADarkMouthButNotOnClosedLips() throws {
        let width = 60, height = 40
        let mouth = FaceRegion(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        let skin = SkinTone(luminance: 0.14, blueToGreen: 1.06, redToGreen: 2.13)
        func image(teeth: Bool) -> [UInt8] {
            var rgba = [UInt8](repeating: 255, count: width * height * 4)
            for y in 0..<height { for x in 0..<width {
                let color: [UInt8] = teeth && (16..<24).contains(y) ? [84, 74, 74] : [100, 50, 60]
                for c in 0..<3 { rgba[(y * width + x) * 4 + c] = color[c] }
            } }
            return rgba
        }
        let found = try XCTUnwrap(TeethWhitening.find(width: width, height: height, rgba: image(teeth: true), mouth: mouth, skin: skin))
        XCTAssertEqual(found.area, mouth)
        XCTAssertEqual(found.skinRedness, 2.13)
        XCTAssertNil(TeethWhitening.find(width: width, height: height, rgba: image(teeth: false), mouth: mouth, skin: skin))
    }

    func testAHandOverTheMouthIsNotTeeth() {
        let mouth = FaceRegion(x: 0.4, y: 0.4, width: 0.1, height: 0.05)
        XCTAssertTrue(PortraitDetail.overlaps(CGRect(x: 0.45, y: 0.3, width: 0.1, height: 0.2), mouth))
        XCTAssertFalse(PortraitDetail.overlaps(CGRect(x: 0.6, y: 0.3, width: 0.1, height: 0.2), mouth))
    }

    func testWhiteningPicksTeethNotLipsOrSkin() {
        XCTAssertGreaterThan(TeethWhitening.weight(red: 0.5, green: 0.4, blue: 0.27, skin: 1.9), 0.9)
        XCTAssertLessThan(TeethWhitening.weight(red: 0.45, green: 0.1, blue: 0.1, skin: 1.9), 0.05)
        XCTAssertLessThan(TeethWhitening.weight(red: 0.38, green: 0.2, blue: 0.15, skin: 1.9), 0.05)
        XCTAssertLessThan(TeethWhitening.weight(red: 0.004, green: 0.004, blue: 0.004, skin: 1.9), 0.05)
    }

    func testSkinToneIsMeasuredInsideTheFace() throws {
        let width = 80, height = 80
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height { for x in 0..<width {
            // Vision's origin is at the bottom, so a face with y above 0.5 is in the top half.
            let color: [UInt8] = y < height / 2 ? [200, 150, 150] : [40, 90, 200]
            for c in 0..<3 { rgba[(y * width + x) * 4 + c] = color[c] }
        } }
        let skin = try XCTUnwrap(SkinTone.measure(width: width, height: height, rgba: rgba, face: FaceRegion(x: 0.25, y: 0.5, width: 0.5, height: 0.5)))
        XCTAssertEqual(skin.blueToGreen, 1, accuracy: 0.001)
        XCTAssertLessThan(skin.blueGain, 1)
        XCTAssertNil(SkinTone.measure(width: width, height: height, rgba: rgba, face: FaceRegion(x: 0.25, y: 0, width: 0.5, height: 0.5)))
    }

    func testAutoPreservesCropAndExistingSubjectMask() throws {
        var histogram = [Int](repeating: 0, count: 64); histogram[20] = 100
        let light = try XCTUnwrap(AutoLightSuggestion.estimate(histogram: histogram))
        var original = EditRecipe()
        original.crop = CropRegion(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        original.subjectMask = SubjectMaskAdjustment(width: 1, height: 1, mask: Data([255]), exposure: 0.3)
        original.temperature = 300; original.blackPointBlue = -0.03
        let suggestion = AutoEnhanceResult(light: light, subject: SubjectMaskAdjustment(width: 1, height: 1, mask: Data([255]), exposure: 0.8), whiteBalance: nil)
        var updated = original
        suggestion.applying(to: &updated)
        XCTAssertEqual(updated.crop, original.crop)
        XCTAssertEqual(updated.subjectMask, original.subjectMask)
        XCTAssertEqual(updated.temperature, 0)
        XCTAssertEqual(updated.blackPointBlue, 0)
    }
}
