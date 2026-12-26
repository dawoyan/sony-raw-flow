import Foundation
import CoreGraphics
import Core
import Imaging

public struct AutoEnhanceResult: Sendable {
    public let light: AutoLightSuggestion
    public let subject: SubjectMaskAdjustment?
    public let whiteBalance: (Double, Double, Double)?

    /// Vision isolates the foreground; analysis and adjustments remain on this Mac.
    public static func estimate(_ image: CGImage) -> AutoEnhanceResult? {
        guard let analysis = ToneDiagnostics.analyze(image),
              let light = AutoLightSuggestion.estimate(histogram: analysis.histogram) else { return nil }
        var subject: SubjectMaskAdjustment?
        if let detected = try? SubjectVision.detect(in: image),
           let histogram = ToneDiagnostics.subjectHistogram(image, mask: detected.mask) {
            let count = histogram.reduce(0, +)
            var cumulative = 0, median = 0.0
            for (index, amount) in histogram.enumerated() {
                cumulative += amount
                if cumulative >= count / 2 { median = (Double(index) + 0.5) / 64; break }
            }
            var mask = detected.mask
            mask.exposure = min(0.85, max(0, log2(0.40 / max(0.06, median)) * 0.65))
            mask.shadows = min(0.25, max(0, (0.28 - median) * 0.65))
            subject = mask
        }
        var balance: (Double, Double, Double)?
        if let color = HazeCastAnalyzer.estimate(image), !color.skipped, color.confidence >= 0.7 {
            func gentle(_ value: Double) -> Double { min(1.05, max(0.95, 1 + (value - 1) * 0.5)) }
            balance = (gentle(color.whiteBalanceGains.0), gentle(color.whiteBalanceGains.1), gentle(color.whiteBalanceGains.2))
        }
        return AutoEnhanceResult(light: light, subject: subject, whiteBalance: balance)
    }

    public func applying(to recipe: inout EditRecipe) {
        light.applying(to: &recipe)
        recipe.midtones = 0; recipe.dehaze = 0; recipe.toneCurve = []
        recipe.blackPointRed = 0; recipe.blackPointGreen = 0; recipe.blackPointBlue = 0
        recipe.temperature = 0; recipe.tint = 0; recipe.vibrance = 0; recipe.saturation = 1
        recipe.hueSaturation = Array(repeating: 0, count: 8)
        recipe.whiteBalanceRed = whiteBalance?.0 ?? 1
        recipe.whiteBalanceGreen = whiteBalance?.1 ?? 1
        recipe.whiteBalanceBlue = whiteBalance?.2 ?? 1
        if recipe.subjectMask == nil, let subject { recipe.subjectMask = subject }
    }
}
