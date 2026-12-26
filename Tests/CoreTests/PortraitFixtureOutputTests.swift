import XCTest
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Darwin
import Core
import Analysis
import ExportKit
@testable import Imaging

final class PortraitFixtureOutputTests: XCTestCase {
    func testFullResolutionFixtureOutputs() throws {
        let env = ProcessInfo.processInfo.environment
        guard let inputRoot = env["CLEAN_PORTRAIT_FIXTURES"], let outputRoot = env["CLEAN_PORTRAIT_OUTPUT"] else {
            throw XCTSkip("Set CLEAN_PORTRAIT_FIXTURES and CLEAN_PORTRAIT_OUTPUT for the full fixture run")
        }
        let cases: [(String, Double, Double, Bool)] = [
            ("20181224-_DSC4826.jpg", 0.55, 0.40, false), ("IMG_1740.JPG", 0.22, 0.48, false),
            ("IMG_20230204_131825.jpg", 0.84, 0.65, false), ("IMG_20230606_075240.jpg", 0.48, 0.48, true),
            ("IMG_20231005_172943.jpg", 0.55, 0.55, false), ("IMG_20250816_072623.jpg", 0.35, 0.35, false),
            ("IMG_20260729_175239.jpg", 0.58, 0.55, false), ("_DAV3163.jpg", 0.35, 0.55, false),
            ("_DAV7150.jpg", 0.20, 0.55, false)
        ]
        let manager = FileManager.default
        var failures: [String] = []
        for (name, x, y, noSelection) in cases {
            let start = Date()
            let source = URL(fileURLWithPath: inputRoot).appendingPathComponent(name)
            let dir = URL(fileURLWithPath: outputRoot).appendingPathComponent((name as NSString).deletingPathExtension)
            try manager.createDirectory(at: dir, withIntermediateDirectories: true)
            var metrics: [String: Any] = ["fixture": name, "subjectPixelDiff": NSNull(), "status": "failed"]
            do {
                let original = try Data(contentsOf: source)
                var base = EditRecipe(); base.contrast = 1.001
                let preview = try PhotoRenderer.render(url: source, recipe: base, maximumDimension: 1600)
                let detection = try SubjectVision.detectPortrait(in: preview, point: MaskPoint(x: x, y: y))
                let subject = detection.subject
                let candidate = noSelection ? nil : (detection.people + detection.objects).first
                let removal = candidate?.mask ?? Data(repeating: 0, count: subject.width * subject.height)
                base.cleanPortrait = CleanPortraitEdit(width: subject.width, height: subject.height, subject: subject.mask, removal: removal)
                var beforeRecipe = base; beforeRecipe.cleanPortrait = nil
                let before = try PhotoRenderer.render(url: source, recipe: beforeRecipe, maximumDimension: .greatestFiniteMagnitude)
                try save(before, to: dir.appendingPathComponent("before.png"))
                let mask = try scaledMask(removal, fromWidth: subject.width, fromHeight: subject.height, toWidth: before.width, toHeight: before.height)
                try save(mask, to: dir.appendingPathComponent("mask.png"))
                let output = dir.appendingPathComponent("after.png")
                _ = try PortraitPNGExporter.export(ExportItem(sourceURL: source, bookmark: nil, recipe: base), destination: output)
                let outputSource = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
                let after = try XCTUnwrap(CGImageSourceCreateImageAtIndex(outputSource, 0, nil))
                let a = try RetouchBitmap.pixels(before, colorSpace: before.colorSpace).rgba
                let b = try RetouchBitmap.pixels(after, colorSpace: before.colorSpace).rgba
                let protected = [UInt8](subject.mask)
                var subjectDiff = 0, totalDiff = 0
                for yy in 0..<before.height { for xx in 0..<before.width {
                    let i = yy*before.width+xx, s = (yy*subject.height/before.height)*subject.width + xx*subject.width/before.width
                    if a[(i*4)..<(i*4+4)] != b[(i*4)..<(i*4+4)] {
                        totalDiff += 1; if protected[s] != 0 { subjectDiff += 1 }
                    }
                } }
                guard subjectDiff == 0 else { throw Failure.subjectChanged(subjectDiff) }
                if noSelection && totalDiff != 0 { throw Failure.noOpChanged(totalDiff) }
                guard try Data(contentsOf: source) == original else { throw Failure.originalChanged }
                metrics["status"] = "ok"; metrics["subjectPixelDiff"] = subjectDiff
                metrics["subjectDiffScope"] = "Vision-selected protected mask, not ground truth"
                metrics["totalChangedPixels"] = totalDiff; metrics["selectedProposals"] = candidate == nil ? 0 : 1
                metrics["width"] = before.width; metrics["height"] = before.height
            } catch {
                let description = "\(name): \(error)"
                failures.append(description); metrics["error"] = description
            }
            var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
            metrics["runtimeMs"] = Int(Date().timeIntervalSince(start)*1000)
            metrics["peakMemoryBytes"] = Int64(usage.ru_maxrss)
            metrics["memoryScope"] = "process lifetime high-water mark"
            metrics["model"] = "LaMa Core ML 800 FP32"
            let data = try JSONSerialization.data(withJSONObject: metrics, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: dir.appendingPathComponent("metrics.json"), options: .atomic)
            print("PORTRAIT_FIXTURE \(name) \(metrics["status"]!)")
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }
    enum Failure: Error { case subjectChanged(Int), noOpChanged(Int), originalChanged }
    private func save(_ image: CGImage, to url: URL) throws {
        let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
    }
    private func scaledMask(_ data: Data, fromWidth: Int, fromHeight: Int, toWidth: Int, toHeight: Int) throws -> CGImage {
        let input = [UInt8](data)
        var output = [UInt8](repeating: 0, count: toWidth*toHeight)
        for y in 0..<toHeight { for x in 0..<toWidth { output[y*toWidth+x] = input[(y*fromHeight/toHeight)*fromWidth+x*fromWidth/toWidth] } }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(output) as CFData))
        return try XCTUnwrap(CGImage(width: toWidth, height: toHeight, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: toWidth,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }
}
