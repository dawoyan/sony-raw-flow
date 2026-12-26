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
        try handler.perform([foreground])
        try? handler.perform([animal])
        guard let observation = foreground.results?.first, !observation.allInstances.isEmpty else { throw SubjectVisionError.noSubject }
        let buffer = try observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler)
        let (width, height, bytes) = try copyMask(buffer)
        let eyes = (animal.results ?? []).flatMap { observation -> [FaceRegion] in
            [VNAnimalBodyPoseObservation.JointName.leftEye, .rightEye].compactMap { name in
                guard let point = try? observation.recognizedPoint(name), point.confidence >= 0.3 else { return nil }
                let x = Double(point.location.x), y = Double(point.location.y)
                return FaceRegion(x: max(0, x - 0.025), y: max(0, y - 0.025), width: 0.05, height: 0.05)
            }
        }
        return SubjectVisionResult(mask: SubjectMaskAdjustment(width: width, height: height, mask: bytes), animalEyeRegions: eyes)
    }

    static func copyMask(_ pixelBuffer: CVPixelBuffer) throws -> (Int, Int, Data) {
        let width = CVPixelBufferGetWidth(pixelBuffer), height = CVPixelBufferGetHeight(pixelBuffer)
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard width > 0, height > 0, width <= Int.max / height,
              [kCVPixelFormatType_OneComponent8, kCVPixelFormatType_OneComponent16Half, kCVPixelFormatType_OneComponent32Float].contains(format),
              CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { throw SubjectVisionError.invalidMask }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { throw SubjectVisionError.invalidMask }
        let rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
        var data = Data(count: width * height)
        data.withUnsafeMutableBytes { output in
            guard let destination = output.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for y in 0..<height {
                let row = base.advanced(by: y * rowBytes)
                for x in 0..<width {
                    let value: Float
                    switch format {
                    case kCVPixelFormatType_OneComponent8: value = Float(row.assumingMemoryBound(to: UInt8.self)[x]) / 255
                    case kCVPixelFormatType_OneComponent16Half: value = Float(row.assumingMemoryBound(to: Float16.self)[x])
                    default: value = row.assumingMemoryBound(to: Float.self)[x]
                    }
                    destination[y * width + x] = value.isFinite ? UInt8((min(1, max(0, value)) * 255).rounded()) : 0
                }
            }
        }
        return (width, height, data)
    }
}
