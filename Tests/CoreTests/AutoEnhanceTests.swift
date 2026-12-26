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
