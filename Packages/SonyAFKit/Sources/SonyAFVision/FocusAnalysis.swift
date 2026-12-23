import Foundation
import CoreGraphics
import ImageIO
import Vision
import SonyAFKit

public enum FocusRelationship: String, Sendable { case focusOnEye, focusOnFace, focusOffFace, noFace, unknown }
public struct EyeMeasurement: Sendable {
    public let rect: AFRect
    public let sharpness: Double?
}
public struct FocusImageAnalysis: Sendable {
    public let label = "Detected by image analysis"
    public let relationship: FocusRelationship
    public let faces: [AFRect]
    public let saliency: AFRect?
    public let eyes: [EyeMeasurement]
    public let focusSharpness: Double?
}
public enum FocusAnalysisError: Error { case previewUnavailable, imageUnavailable }

public enum FocusAnalyzer {
    /// ImageIO is asked for an existing embedded preview only; the original is never written.
    public static func analyze(url: URL, focusPoint: AFPoint?, orientation: Int) throws -> FocusImageAnalysis {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageIfAbsent: false, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary) else { throw FocusAnalysisError.previewUnavailable }
        let request = VNDetectFaceLandmarksRequest()
        let saliencyRequest = VNGenerateAttentionBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        try? handler.perform([saliencyRequest])
        let saliency = saliencyRequest.results?.first?.salientObjects?.first.map { toRect($0.boundingBox) }
        let observations = request.results ?? []
        let faces = observations.map { toRect($0.boundingBox) }
        var eyes: [EyeMeasurement] = []
        let pixels = GrayImage(image)
        for observation in observations {
            for region in [observation.landmarks?.leftEye, observation.landmarks?.rightEye].compactMap({ $0 }) {
                let points = region.normalizedPoints.map { p in CGPoint(x: observation.boundingBox.minX + p.x * observation.boundingBox.width, y: observation.boundingBox.minY + p.y * observation.boundingBox.height) }
                guard let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(), let minY = points.map(\.y).min(), let maxY = points.map(\.y).max() else { continue }
                let rect = toRect(CGRect(x: minX, y: minY, width: maxX-minX, height: maxY-minY))
                eyes.append(EyeMeasurement(rect: rect, sharpness: pixels?.sharpness(rect)))
            }
        }
        let mapped = focusPoint.flatMap { AFCoordinateMapper.map($0, orientation: orientation) }
        let relationship: FocusRelationship
        if faces.isEmpty { relationship = .noFace }
        else if let point = mapped {
            if eyes.contains(where: { contains($0.rect, point) }) { relationship = .focusOnEye }
            else if faces.contains(where: { contains($0, point) }) { relationship = .focusOnFace }
            else { relationship = .focusOffFace }
        } else { relationship = .unknown }
        let focusSharpness = mapped.flatMap { pixels?.sharpness(AFRect(x: $0.x-0.025, y: $0.y-0.025, width: 0.05, height: 0.05)) }
        return FocusImageAnalysis(relationship: relationship, faces: faces, saliency: saliency, eyes: eyes, focusSharpness: focusSharpness)
    }
    private static func toRect(_ r: CGRect) -> AFRect { AFRect(x: r.minX, y: 1-r.maxY, width: r.width, height: r.height) }
    private static func contains(_ r: AFRect, _ p: AFPoint) -> Bool { p.x >= r.x && p.x <= r.x+r.width && p.y >= r.y && p.y <= r.y+r.height }
}
private struct GrayImage {
    let width: Int, height: Int, pixels: [UInt8]
    init?(_ image: CGImage) {
        let width = image.width, height = image.height
        self.width = width; self.height = height
        guard width >= 3, height >= 3, width <= Int.max / height else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height)
        let rendered = bytes.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.translateBy(x: 0, y: CGFloat(height)); ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height)); return true
        }
        guard rendered else { return nil }; pixels = bytes
    }
    func sharpness(_ r: AFRect) -> Double? {
        let left = max(1, Int(r.x * Double(width))), top = max(1, Int(r.y * Double(height)))
        let right = min(width-1, Int((r.x+r.width)*Double(width))), bottom = min(height-1, Int((r.y+r.height)*Double(height)))
        guard left < right, top < bottom else { return nil }
        var sum = 0.0, square = 0.0, count = 0
        for y in top..<bottom { for x in left..<right {
            let i = y*width+x
            let lap = Double(Int(pixels[i-1])+Int(pixels[i+1])+Int(pixels[i-width])+Int(pixels[i+width])-4*Int(pixels[i]))
            sum += lap; square += lap*lap; count += 1
        } }
        return max(0, square/Double(count) - pow(sum/Double(count),2))
    }
}
