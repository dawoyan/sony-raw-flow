import Foundation
import CoreGraphics
import CoreVideo
import Vision
import Core

public struct SubjectVisionResult: Sendable {
    public let mask: SubjectMaskAdjustment
    /// Animal eye locations only when Vision returned named eye joints with confidence.
    public let animalEyeRegions: [FaceRegion]
}

public enum SubjectVisionError: LocalizedError {
    case unavailable, noSubject, invalidMask
    public var errorDescription: String? {
        switch self {
        case .unavailable: "Automatic subject masks require macOS 14 or later."
        case .noSubject: "Vision did not find a foreground subject."
        case .invalidMask: "Vision returned an unusable subject mask."
        }
    }
}

public enum SubjectVision {
    public static func detect(in image: CGImage) throws -> SubjectVisionResult {
        guard #available(macOS 14, *) else { throw SubjectVisionError.unavailable }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let foreground = VNGenerateForegroundInstanceMaskRequest()
        let animal = VNDetectAnimalBodyPoseRequest()
        try handler.perform([foreground, animal])
        guard let observation = foreground.results?.first, !observation.allInstances.isEmpty else { throw SubjectVisionError.noSubject }
        let buffer = try observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler)
        let (width, height, bytes) = try copyMask(buffer)
        let eyes = (animal.results ?? []).flatMap { observation -> [FaceRegion] in
            [VNAnimalBodyPoseObservation.JointName.leftEye, .rightEye].compactMap { name in
                guard let point = try? observation.recognizedPoint(name), point.confidence >= 0.3 else { return nil }
                let x = Double(point.location.x), y = 1 - Double(point.location.y)
                return FaceRegion(x: max(0, x - 0.025), y: max(0, y - 0.025), width: 0.05, height: 0.05)
            }
        }
        return SubjectVisionResult(mask: SubjectMaskAdjustment(width: width, height: height, mask: bytes), animalEyeRegions: eyes)
    }

    private static func copyMask(_ pixelBuffer: CVPixelBuffer) throws -> (Int, Int, Data) {
        let width = CVPixelBufferGetWidth(pixelBuffer), height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0, width <= Int.max / height, CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { throw SubjectVisionError.invalidMask }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { throw SubjectVisionError.invalidMask }
        let rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
        var data = Data(count: width * height)
        data.withUnsafeMutableBytes { output in
            guard let destination = output.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for y in 0..<height {
                let source = base.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt8.self)
                destination.advanced(by: y * width).update(from: source, count: width)
            }
        }
        return (width, height, data)
    }
}
