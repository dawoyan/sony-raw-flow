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
