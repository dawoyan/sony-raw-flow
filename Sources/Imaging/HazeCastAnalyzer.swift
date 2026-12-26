import Foundation
import CoreGraphics
import Core

public struct HazeCastSuggestion: Sendable, Equatable {
    public let blackOffsetsLinear: (Double, Double, Double)
    public let whiteBalanceGains: (Double, Double, Double)
    public let whites: Double
    public let reason: String
    public let confidence: Double
    public let skipped: Bool

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.blackOffsetsLinear.0 == rhs.blackOffsetsLinear.0 && lhs.blackOffsetsLinear.1 == rhs.blackOffsetsLinear.1 && lhs.blackOffsetsLinear.2 == rhs.blackOffsetsLinear.2 &&
        lhs.whiteBalanceGains.0 == rhs.whiteBalanceGains.0 && lhs.whiteBalanceGains.1 == rhs.whiteBalanceGains.1 && lhs.whiteBalanceGains.2 == rhs.whiteBalanceGains.2 &&
        lhs.whites == rhs.whites && lhs.reason == rhs.reason && lhs.confidence == rhs.confidence && lhs.skipped == rhs.skipped
    }

    public func applying(to recipe: inout EditRecipe, strength: Double) {
        guard !skipped else { return }
        let amount = max(0, min(1, strength))
        recipe.blackPointRed = blackOffsetsLinear.0 * amount
        recipe.blackPointGreen = blackOffsetsLinear.1 * amount
        recipe.blackPointBlue = blackOffsetsLinear.2 * amount
        recipe.whiteBalanceRed = 1 + (whiteBalanceGains.0 - 1) * amount
        recipe.whiteBalanceGreen = 1 + (whiteBalanceGains.1 - 1) * amount
        recipe.whiteBalanceBlue = 1 + (whiteBalanceGains.2 - 1) * amount
        recipe.whites = whites * amount
    }
}

public struct WhiteBalanceSampleResult: Sendable {
    public let redGain: Double
    public let greenGain: Double
    public let blueGain: Double
    public let warning: String?
}

/// Per-image, conservative estimate. It never changes a file or catalog record.
public enum HazeCastAnalyzer {
    public static func estimate(_ image: CGImage) -> HazeCastSuggestion? {
        guard let pixels = try? RetouchBitmap.pixels(image, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
        return estimate(width: pixels.width, height: pixels.height, rgba: pixels.rgba)
    }

    public static func sampleWhiteBalance(_ image: CGImage, normalizedX: Double, normalizedY: Double) -> WhiteBalanceSampleResult? {
        guard let pixels = try? RetouchBitmap.pixels(image, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
        return sampleWhiteBalance(width: pixels.width, height: pixels.height, rgba: pixels.rgba, normalizedX: normalizedX, normalizedY: normalizedY)
    }

    static func sampleWhiteBalance(width: Int, height: Int, rgba: [UInt8], normalizedX: Double, normalizedY: Double) -> WhiteBalanceSampleResult? {
        guard width >= 5, height >= 5, rgba.count >= width * height * 4 else { return nil }
        let centerX = Int(max(0, min(1, normalizedX)) * Double(width - 1)), centerY = Int(max(0, min(1, normalizedY)) * Double(height - 1))
        var channels = [0.0, 0.0, 0.0], count = 0
        for y in max(0, centerY-2)...min(height-1, centerY+2) { for x in max(0, centerX-2)...min(width-1, centerX+2) {
            let i = (y * width + x) * 4
            let r8 = rgba[i], g8 = rgba[i+1], b8 = rgba[i+2]
            // A sample with a clipped channel cannot describe neutral white balance.
            if max(r8, g8, b8) >= 252 { continue }
            let r = linear(Double(r8) / 255), g = linear(Double(g8) / 255), b = linear(Double(b8) / 255)
            channels[0] += r; channels[1] += g; channels[2] += b; count += 1
        } }
        guard count >= 13 else { return WhiteBalanceSampleResult(redGain: 1, greenGain: 1, blueGain: 1, warning: "The 5×5 area is clipped; choose a different point.") }
        let means = channels.map { $0 / Double(count) }
        if means.reduce(0, +) / 3 < 0.018 { return WhiteBalanceSampleResult(redGain: 1, greenGain: 1, blueGain: 1, warning: "The 5×5 area is too dark for a reliable white balance sample.") }
        if (means.max()! - means.min()!) / max(1e-8, means.reduce(0,+)/3) > 0.22 {
            return WhiteBalanceSampleResult(redGain: 1, greenGain: 1, blueGain: 1, warning: "The 5×5 area is strongly colored; choose a neutral surface.")
        }
        let target = pow(means.reduce(1, *), 1.0/3.0)
        return WhiteBalanceSampleResult(redGain: bounded(target/means[0], 0.75...1.25), greenGain: bounded(target/means[1], 0.75...1.25), blueGain: bounded(target/means[2], 0.75...1.25), warning: nil)
    }

    static func estimate(width: Int, height: Int, rgba: [UInt8]) -> HazeCastSuggestion? {
        guard width > 0, height > 0, width <= Int.max / height, rgba.count >= width * height * 4 else { return nil }
        var histR = [Int](repeating: 0, count: 4096), histG = histR, histB = histR, histLuma = histR
        var brightNeutralR = 0.0, brightNeutralG = 0.0, brightNeutralB = 0.0, neutralCount = 0
        var totalCount = 0
        for pixel in stride(from: 0, to: width * height * 4, by: 4) {
            let r8 = rgba[pixel], g8 = rgba[pixel + 1], b8 = rgba[pixel + 2]
            let r = linear(Double(r8) / 255), g = linear(Double(g8) / 255), b = linear(Double(b8) / 255)
            let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
            histR[min(4095, Int(r * 4095))] += 1; histG[min(4095, Int(g * 4095))] += 1
            histB[min(4095, Int(b * 4095))] += 1; histLuma[min(4095, Int(l * 4095))] += 1
            totalCount += 1
            let high = max(r, g, b), low = min(r, g, b)
            if high >= 0.55 && high <= 0.97 && high > 0 && (high - low) / high < 0.14 {
                brightNeutralR += r; brightNeutralG += g; brightNeutralB += b; neutralCount += 1
            }
        }
        guard totalCount > 0 else { return nil }
        let luma01 = quantile(histLuma, count: totalCount, q: 0.01)
        let luma50 = quantile(histLuma, count: totalCount, q: 0.50)
        let luma90 = quantile(histLuma, count: totalCount, q: 0.90)
        let luma99 = quantile(histLuma, count: totalCount, q: 0.99)
        let noTrueBlacks = luma01 > 0.17
        let highKey = luma50 > 0.72 && luma01 > 0.34
        let lowContrast = luma90 - luma01 < 0.12
        if highKey || (lowContrast && luma50 > 0.30) || noTrueBlacks {
            let why = highKey ? "High-key scene: automatic black correction skipped" : (lowContrast ? "Low-contrast fog may be real: automatic correction skipped" : "No reliable black reference: automatic correction skipped")
            return HazeCastSuggestion(blackOffsetsLinear: (0, 0, 0), whiteBalanceGains: (1, 1, 1), whites: 0, reason: why, confidence: 0.1, skipped: true)
        }
        // A low percentile is capped to avoid assuming that every dark object is black.
        var rawR = min(0.065, quantile(histR, count: totalCount, q: 0.001) * 0.76)
        var rawG = min(0.065, quantile(histG, count: totalCount, q: 0.001) * 0.76)
        var rawB = min(0.065, quantile(histB, count: totalCount, q: 0.001) * 0.76)
        var gains = (1.0, 1.0, 1.0)
        let neutralFraction = Double(neutralCount) / Double(totalCount)
        if neutralCount >= 24 {
            let mr = brightNeutralR / Double(neutralCount), mg = brightNeutralG / Double(neutralCount), mb = brightNeutralB / Double(neutralCount)
            let target = pow(max(1e-8, mr * mg * mb), 1.0 / 3.0)
            gains = (bounded(target / max(1e-8, mr), 0.9...1.1), bounded(target / max(1e-8, mg), 0.9...1.1), bounded(target / max(1e-8, mb), 0.9...1.1))
        } else {
            // With no neutral highlight evidence, keep a shared black offset so
            // warm sunsets and colored stage light retain their shadow hue.
            let shared = min(rawR, rawG, rawB)
            rawR = shared; rawG = shared; rawB = shared
        }
        let confidence = min(0.95, 0.45 + min(0.25, neutralFraction * 15) + min(0.25, max(0, luma90 - luma01)))
        let reason = neutralCount < 24 ? "Lifted blacks; no neutral highlight patch, so white balance and channel-specific black correction were skipped" : (rawB > rawR + 0.006 || rawB > rawG + 0.006 ? "Lifted blacks, blue shadows; neutral highlights provide white-balance evidence" : "Lifted blacks; neutral highlight evidence is available")
        let whiteRoom = max(0, min(0.75, (0.88 - luma99) * 3.0))
        let whiteAmount = neutralCount >= 24 ? whiteRoom : 0
        return HazeCastSuggestion(blackOffsetsLinear: (-rawR, -rawG, -rawB), whiteBalanceGains: gains, whites: whiteAmount, reason: reason, confidence: confidence, skipped: false)
    }

    private static func linear(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    private static func quantile(_ histogram: [Int], count: Int, q: Double) -> Double {
        let target = max(0, min(count - 1, Int(Double(count) * q)))
        var sum = 0
        for (index, amount) in histogram.enumerated() {
            sum += amount
            if sum > target { return Double(index) / Double(histogram.count - 1) }
        }
        return 1
    }
    private static func bounded(_ value: Double, _ range: ClosedRange<Double>) -> Double { max(range.lowerBound, min(range.upperBound, value)) }
}
