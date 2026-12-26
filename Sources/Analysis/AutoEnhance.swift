import Foundation
import CoreGraphics
import Vision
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

    /// Auto's measurements, finished for people: natural skin color, softened skin, clearer eyes.
    /// Without a detected face it stays close to Auto, with a little warmth.
    public func applyingPortrait(to recipe: inout EditRecipe, detail: PortraitDetail? = nil) {
        applying(to: &recipe)
        recipe.contrast = max(recipe.contrast, 1.04)
        recipe.shadows = max(recipe.shadows, 0.08)
        recipe.vibrance = 0.08
        recipe.sharpening = 0.15
        guard let detail else { recipe.temperature = 200; return }
        detail.enhanceFaces(in: &recipe, smoothing: 0.25)
        guard let skin = detail.skin else { return }
        if skin.blueGain < 1 {
            recipe.whiteBalanceRed = 1; recipe.whiteBalanceGreen = 1; recipe.whiteBalanceBlue = skin.blueGain
        }
        // Brighten the subject only as far as the face allows.
        if var mask = recipe.subjectMask {
            mask.exposure = min(mask.exposure, max(0, skin.headroom - recipe.exposure))
            recipe.subjectMask = mask
        }
    }
}

public struct PortraitDetail: Sendable {
    public let faces: [FaceRegion]
    public let eyes: [FaceRegion]
    public let teeth: [TeethRegion]
    public let skin: SkinTone?

    /// Gentle eye and teeth settings; every amount has a slider.
    public func enhanceFaces(in recipe: inout EditRecipe, smoothing: Double) {
        recipe.faceRegions = faces; recipe.faceSmoothing = smoothing
        recipe.eyeRegions = eyes
        recipe.eyeClarity = eyes.isEmpty ? 0 : 0.5; recipe.eyeLight = eyes.isEmpty ? 0 : 0.4
        recipe.teethRegions = teeth; recipe.teethWhitening = teeth.isEmpty ? 0 : 0.6
    }

    /// Nil when no face is found. Everything runs on this Mac.
    public static func detect(in image: CGImage) -> PortraitDetail? {
        let request = VNDetectFaceLandmarksRequest()
        guard (try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])) != nil else { return nil }
        let found = BeautifyAnalyzer.regions(request.results ?? [])
        let skins = found.faces.map { SkinTone.measure(image, face: $0) }
        guard let main = found.faces.indices.max(by: { found.faces[$0].width * found.faces[$0].height < found.faces[$1].width * found.faces[$1].height }) else { return nil }
        let candidates = found.faces.indices.compactMap { index -> TeethRegion? in
            guard let mouth = found.mouths[index], let skin = skins[index] else { return nil }
            return TeethWhitening.find(image, mouth: mouth, skin: skin)
        }
        // Vision still places a mouth behind a hand, and fingers can pass for teeth.
        let hands = candidates.isEmpty ? [] : handAreas(in: image)
        let teeth = candidates.filter { region in !hands.contains { overlaps($0, region.area) } }
        return PortraitDetail(faces: found.faces, eyes: found.eyes, teeth: teeth, skin: skins[main])
    }

    static func overlaps(_ hand: CGRect, _ mouth: FaceRegion) -> Bool {
        hand.intersects(CGRect(x: mouth.x, y: mouth.y, width: mouth.width, height: mouth.height))
    }

    private static func handAreas(in image: CGImage) -> [CGRect] {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 12
        guard (try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { hand in
            guard let joints = try? hand.recognizedPoints(.all) else { return nil }
            let points = joints.values.filter { $0.confidence > 0.2 }.map(\.location)
            let xs = points.map(\.x), ys = points.map(\.y)
            guard points.count >= 3, let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return nil }
            // Joints run through the middle of the fingers, so allow for their thickness.
            let margin = max(maxX - minX, maxY - minY) * 0.12
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).insetBy(dx: -margin, dy: -margin)
        }
    }
}
