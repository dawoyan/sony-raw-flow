import Foundation
import SonyAFKit

public enum RegionSource: String, Sendable { case sony, eye, face, saliency, center }
public struct FocusRegion: Sendable {
    public let rect: AFRect
    public let source: RegionSource
    public let confidence: AFConfidence
}
public struct RegionSelection: Sendable {
    public let primary: FocusRegion
    public let nearbyEye: FocusRegion?
}
public enum FocusRegionSelector {
    /// All input coordinates must already be in the same normalized image space.
    public static func select(sony: AFValue<AFPoint>?, eyes: [AFRect], faces: [AFRect], saliency: AFRect?) -> RegionSelection {
        func center(_ rect: AFRect) -> AFPoint { AFPoint(x: rect.x+rect.width/2,y: rect.y+rect.height/2) }
        func region(_ rect: AFRect, _ source: RegionSource, _ confidence: AFConfidence) -> FocusRegion { FocusRegion(rect: rect, source: source, confidence: confidence) }
        if let sony, sony.confidence != .low, (0...1).contains(sony.value.x), (0...1).contains(sony.value.y) {
            let p = sony.value
            let near = eyes.min { hypot(center($0).x-p.x, center($0).y-p.y) < hypot(center($1).x-p.x, center($1).y-p.y) }
            let eye = near.flatMap { hypot(center($0).x-p.x, center($0).y-p.y) <= 0.1 ? region($0, .eye, .medium) : nil }
            return RegionSelection(primary: region(AFRect(x: max(0,p.x-0.025), y: max(0,p.y-0.025), width: min(0.05,1-max(0,p.x-0.025)), height: min(0.05,1-max(0,p.y-0.025))), .sony, sony.confidence), nearbyEye: eye)
        }
        if let eye = eyes.first { return RegionSelection(primary: region(eye, .eye, .medium), nearbyEye: nil) }
        if let face = faces.first { return RegionSelection(primary: region(face, .face, .medium), nearbyEye: nil) }
        if let saliency { return RegionSelection(primary: region(saliency, .saliency, .low), nearbyEye: nil) }
        return RegionSelection(primary: region(AFRect(x: 0.45,y: 0.45,width: 0.1,height: 0.1), .center, .low), nearbyEye: nil)
    }
}
public enum CullReason: String, CaseIterable, Sendable { case focusOnBackground, afMissedSubject, eyeSoft, uncertainFocusPoint, noReliableRegion }
/// AF-derived decisions intentionally cannot express Reject.
public enum AFDecision: Sendable { case noSuggestion, review([CullReason]) }
public struct CullThresholds: Sendable {
    /// Provisional Laplacian variance on 8-bit luminance. Not calibrated on photos.
    public var sharpness: Double = 35
    public init() {}
}
public enum CullDecision {
    public static func evaluate(selection: RegionSelection, sonyConfidence: AFConfidence?, focusOffFace: Bool, hasFace: Bool, focusSharpness: Double?, faceSharpness: Double?, eyeSharpness: Double?, thresholds: CullThresholds = CullThresholds()) -> AFDecision {
        var reasons: [CullReason] = []
        if sonyConfidence == .low { reasons.append(.uncertainFocusPoint) }
        if selection.primary.source == .center || selection.primary.source == .saliency { reasons.append(.noReliableRegion) }
        if selection.primary.source == .sony && hasFace && focusOffFace { reasons.append(.afMissedSubject) }
        if selection.primary.source == .sony && focusOffFace, let focusSharpness, let faceSharpness, focusSharpness >= thresholds.sharpness, faceSharpness < thresholds.sharpness { reasons.append(.focusOnBackground) }
        if selection.nearbyEye != nil, let eyeSharpness, eyeSharpness < thresholds.sharpness { reasons.append(.eyeSoft) }
        return reasons.isEmpty ? .noSuggestion : .review(reasons)
    }
}

public enum FullResolutionSharpness {
    /// Pass a one-to-one luminance crop from the full-resolution image, not a resized preview.
    public static func measure(pixels: [UInt8], width: Int, height: Int) -> Double? {
        guard width >= 3, height >= 3, width <= Int.max/height, pixels.count == width*height else { return nil }
        var sum = 0.0, square = 0.0, count = 0
        for y in 1..<(height-1) { for x in 1..<(width-1) {
            let i = y*width+x
            let v = Double(Int(pixels[i-1])+Int(pixels[i+1])+Int(pixels[i-width])+Int(pixels[i+width])-4*Int(pixels[i]))
            sum += v; square += v*v; count += 1
        } }
        return max(0,square/Double(count)-pow(sum/Double(count),2))
    }
}
