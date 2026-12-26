import Foundation
import CoreGraphics
import Vision
import Core
import Imaging

/// What Vision finds about cats and dogs. Everything runs on this Mac.
public struct AnimalDetail: Sendable {
    public let count: Int
    public let eyes: [FaceRegion]
    public let mask: SubjectMaskAdjustment?
    public let cast: NeutralCast?
    /// Stops the brightest fur can be raised before it loses detail.
    public let headroom: Double

    /// Clearer eyes and fur. Existing subject edits are kept.
    public func enhance(in recipe: inout EditRecipe) {
        if !eyes.isEmpty { recipe.eyeRegions = eyes; recipe.eyeLight = 0.35; recipe.eyeClarity = 0.5 }
        guard var subject = recipe.subjectMask ?? mask else { return }
        subject.texture = max(subject.texture, 0.35)
        subject.clarity = max(subject.clarity, 0.25)
        recipe.subjectMask = subject
    }

    /// Nil when there is no cat or dog.
    public static func detect(in image: CGImage) -> AnimalDetail? {
        let animals = VNRecognizeAnimalsRequest(), pose = VNDetectAnimalBodyPoseRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([animals])) != nil else { return nil }
        let count = (animals.results ?? []).filter { $0.confidence >= 0.5 }.count
        guard count > 0 else { return nil }
        try? handler.perform([pose])
        let aspect = Double(image.width) / Double(max(1, image.height))
        let eyes = (pose.results ?? []).flatMap { observation -> [FaceRegion] in
            func point(_ name: VNAnimalBodyPoseObservation.JointName) -> CGPoint? {
                guard let found = try? observation.recognizedPoint(name), found.confidence >= 0.3 else { return nil }
                return found.location
            }
            return eyeRegions(left: point(.leftEye), right: point(.rightEye), nose: point(.nose), aspect: aspect)
        }
        let mask = (try? SubjectVision.detect(in: image))?.mask
        let histogram = mask.flatMap { ToneDiagnostics.subjectHistogram(image, mask: $0) }
        return AnimalDetail(count: count, eyes: eyes, mask: mask, cast: NeutralCast.measure(image, animal: mask), headroom: histogram.map { exposureRoom($0) } ?? 0.5)
    }

    /// Eye areas sized from the head, so a distant animal does not get its whole face brightened.
    /// Points are normalized; `aspect` is the image's width over its height.
    static func eyeRegions(left: CGPoint?, right: CGPoint?, nose: CGPoint?, aspect: Double) -> [FaceRegion] {
        func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(Double(a.x - b.x), Double(a.y - b.y) / aspect) }
        let points = [left, right].compactMap { $0 }
        var spacing = 0.0
        if let left, let right { spacing = distance(left, right) }
        // Seen from the side the eyes nearly overlap, so the nose is a better guide.
        if let nose { spacing = max(spacing, (points.map { distance($0, nose) }.max() ?? 0) * 0.8) }
        guard spacing > 0.004 else { return [] }
        let width = min(0.12, spacing * 0.45), height = width * aspect
        return points.map { FaceRegion(x: Double($0.x) - width / 2, y: Double($0.y) - height / 2, width: width, height: height) }
    }

    /// `histogram` holds display-encoded brightness of the animal.
    static func exposureRoom(_ histogram: [Int]) -> Double {
        let total = histogram.reduce(0, +)
        guard total > 0 else { return 0 }
        var sum = 0
        for (index, amount) in histogram.enumerated() {
            sum += amount
            if sum * 100 >= total * 95 {
                let value = (Double(index) + 0.5) / Double(histogram.count)
                return max(0, log2(0.8 / pow(value, 2.2)))
            }
        }
        return 0
    }
}

extension AutoEnhanceResult {
    /// Auto's measurements, finished for animals: neutral fur without a blue cast, fur detail, clear eyes.
    public func applyingAnimal(to recipe: inout EditRecipe, animal: AnimalDetail) {
        applying(to: &recipe)
        recipe.shadows = max(recipe.shadows, 0.12)
        recipe.vibrance = 0.06
        recipe.sharpening = 0.2
        if let cast = animal.cast {
            recipe.whiteBalanceRed = cast.redGain; recipe.whiteBalanceGreen = 1; recipe.whiteBalanceBlue = cast.blueGain
        }
        animal.enhance(in: &recipe)
        // Lift dull fur until its brightest parts look bright, but never let white fur wash out.
        if var mask = recipe.subjectMask {
            let room = max(0, animal.headroom - recipe.exposure)
            mask.exposure = min(max(mask.exposure, min(0.4, room - 0.55)), room)
            recipe.subjectMask = mask
        }
    }
}
