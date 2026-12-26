import Foundation
import CoreGraphics
import Core

public enum ToneWarningKind: String, Codable, Sendable, CaseIterable {
    case liftedBlacks, highlightCast, shadowCast, lowContrast, clippedHighlights
    public var title: String {
        switch self {
        case .liftedBlacks: "Lifted blacks"
        case .highlightCast: "Color cast in highlights"
        case .shadowCast: "Color cast in shadows"
        case .lowContrast: "Low contrast"
        case .clippedHighlights: "Clipped highlights"
        }
    }
}

public struct ToneAnalysis: Sendable {
    public let histogram: [Int]
    public let warnings: [ToneWarningKind]
    public let clippedFraction: Double
    public let lowLumaPercentile: Double
}

public enum ToneDiagnostics {
    public static func analyze(_ image: CGImage) -> ToneAnalysis? {
        guard let pixels = try? RetouchBitmap.pixels(image, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
        return analyze(width: pixels.width, height: pixels.height, rgba: pixels.rgba)
    }

    static func analyze(width: Int, height: Int, rgba: [UInt8]) -> ToneAnalysis? {
        guard width > 0, height > 0, width <= Int.max / height, rgba.count >= width * height * 4 else { return nil }
        let bins = 64
        var histogram = [Int](repeating: 0, count: bins)
        var lumaHistogram = [Int](repeating: 0, count: 4096)
        var lowCast = [0.0, 0.0, 0.0], highCast = [0.0, 0.0, 0.0]
        var lowCount = 0, highCount = 0, clipped = 0
        let count = width * height
        for i in stride(from: 0, to: count * 4, by: 4) {
            let r = Double(rgba[i]) / 255, g = Double(rgba[i+1]) / 255, b = Double(rgba[i+2]) / 255
            let luma = 0.2126*r + 0.7152*g + 0.0722*b
            histogram[min(bins-1, Int(luma * Double(bins)))] += 1
            lumaHistogram[min(4095, Int(luma * 4095))] += 1
            if max(r, g, b) >= 254.0 / 255 { clipped += 1 }
            let chroma = (max(r,g,b) - min(r,g,b)) / max(0.02, max(r,g,b))
            if luma < 0.25 { lowCast[0] += r; lowCast[1] += g; lowCast[2] += b; lowCount += 1 }
            if luma > 0.70 && chroma < 0.22 { highCast[0] += r; highCast[1] += g; highCast[2] += b; highCount += 1 }
        }
        func quantile(_ q: Double) -> Double {
            let target = Int(Double(count) * q); var sum = 0
            for (index, amount) in lumaHistogram.enumerated() { sum += amount; if sum > target { return Double(index) / 4095 } }
            return 1
        }
        func spread(_ channels: [Double], _ samples: Int) -> Double {
            guard samples > 0 else { return 0 }
            let means = channels.map { $0 / Double(samples) }
            return (means.max() ?? 0) - (means.min() ?? 0)
        }
        let p001 = quantile(0.001), p05 = quantile(0.05), p95 = quantile(0.95)
        let clippedFraction = Double(clipped) / Double(count)
        var warnings: [ToneWarningKind] = []
        if p001 > 0.10 { warnings.append(.liftedBlacks) }
        if highCount >= 16 && spread(highCast, highCount) > 0.035 { warnings.append(.highlightCast) }
        if lowCount >= 16 && spread(lowCast, lowCount) > 0.035 { warnings.append(.shadowCast) }
        if p95 - p05 < 0.30 { warnings.append(.lowContrast) }
        if clippedFraction > 0.001 { warnings.append(.clippedHighlights) }
        return ToneAnalysis(histogram: histogram, warnings: warnings, clippedFraction: clippedFraction, lowLumaPercentile: p001)
    }
}

/// A conservative automatic starting point for the existing Light controls.
public struct AutoLightSuggestion: Sendable {
    public let exposure: Double
    public let contrast: Double
    public let highlights: Double
    public let shadows: Double
    public let whites: Double
    public let blacks: Double

    public static func estimate(histogram: [Int]) -> AutoLightSuggestion? {
        guard histogram.count > 1, histogram.allSatisfy({ $0 >= 0 }) else { return nil }
        let total = histogram.reduce(0.0) { $0 + Double($1) }
        guard total > 0 else { return nil }
        func percentile(_ fraction: Double) -> Double {
            var cumulative = 0.0
            for (index, count) in histogram.enumerated() {
                cumulative += Double(count)
                if cumulative >= total * fraction {
                    return (Double(index) + 0.5) / Double(histogram.count)
                }
            }
            return 1
        }
        func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double { min(high, max(low, value)) }
        let low = percentile(0.05), median = percentile(0.5), high = percentile(0.95)
        // Bright backgrounds (snow, sky, backlighting) must not darken a dark subject.
        // Use only modest exposure changes and reserve darkening for uniformly bright scenes.
        let rawExposure = log2(0.42 / max(0.04, median)) * 0.55
        let exposure = clamp(rawExposure, low > 0.35 ? -0.25 : 0, 0.45)
        let spread = high - low
        return AutoLightSuggestion(
            exposure: exposure,
            contrast: 1 + clamp((0.55 - spread) * 0.16, 0, 0.08),
            highlights: clamp((high - 0.90) * 1.1, 0, 0.12),
            shadows: clamp((0.22 - low) * 0.55, 0, 0.12),
            whites: 0,
            blacks: clamp((low - 0.04) * 0.20, 0, 0.08)
        )
    }

    public func applying(to recipe: inout EditRecipe) {
        recipe.exposure = exposure
        recipe.contrast = contrast
        recipe.highlights = highlights
        recipe.shadows = shadows
        recipe.whites = whites
        recipe.blacks = blacks
    }
}

extension ToneDiagnostics {
    /// Histogram of pixels inside a top-left-origin subject mask, in display-encoded sRGB.
    public static func subjectHistogram(_ image: CGImage, mask: SubjectMaskAdjustment) -> [Int]? {
        guard mask.width > 0, mask.height > 0, mask.width <= Int.max / mask.height,
              mask.mask.count == mask.width * mask.height,
              let pixels = try? RetouchBitmap.pixels(image, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
        var histogram = [Int](repeating: 0, count: 64)
        var count = 0
        mask.mask.withUnsafeBytes { raw in
            guard let bytes = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for y in 0..<pixels.height {
                let my = min(mask.height - 1, y * mask.height / pixels.height)
                for x in 0..<pixels.width {
                    let mx = min(mask.width - 1, x * mask.width / pixels.width)
                    guard bytes[my * mask.width + mx] >= 192 else { continue }
                    let i = (y * pixels.width + x) * 4
                    let luma = 0.2126 * Double(pixels.rgba[i]) + 0.7152 * Double(pixels.rgba[i+1]) + 0.0722 * Double(pixels.rgba[i+2])
                    histogram[min(63, Int(luma / 256 * 64))] += 1
                    count += 1
                }
            }
        }
        guard count >= max(64, pixels.width * pixels.height / 200), count < pixels.width * pixels.height * 9 / 10 else { return nil }
        return histogram
    }
}
