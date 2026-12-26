import Foundation
import CoreGraphics
import CoreVideo
import Vision
import Core
import Imaging

public struct SubjectVisionResult: Sendable {
    public let mask: SubjectMaskAdjustment
    /// Animal eye locations only when Vision returned named eye joints with confidence.
    public let animalEyeRegions: [FaceRegion]
}

public struct PortraitSubjectResult: Sendable {
    public let subject: SubjectMaskAdjustment
    public let people: [SubjectMaskAdjustment]
    public let objects: [SubjectMaskAdjustment]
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
    /// Select the largest foreground instance as a batch starting point; the user reviews it.
    public static func largestForegroundPoint(in image: CGImage) throws -> MaskPoint {
        let request = VNGenerateForegroundInstanceMaskRequest()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        guard let observation = request.results?.first else { throw SubjectVisionError.noSubject }
        let buffer = observation.instanceMask
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0, CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { throw SubjectVisionError.invalidMask }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw SubjectVisionError.invalidMask }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        var counts = [Int](repeating: 0, count: 256), xs = counts, ys = counts
        for y in 0..<height {
            let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width { let i = Int(row[x]); if i != 0 { counts[i] += 1; xs[i] += x; ys[i] += y } }
        }
        guard let best = observation.allInstances.filter({ $0 < counts.count }).max(by: { counts[$0] < counts[$1] }), counts[best] > 0 else { throw SubjectVisionError.noSubject }
        let cx = Double(xs[best]) / Double(counts[best]), cy = Double(ys[best]) / Double(counts[best])
        var nearest = Double.greatestFiniteMagnitude, chosen = (0, 0)
        for y in 0..<height {
            let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width where Int(row[x]) == best {
                let dx = Double(x)-cx, dy = Double(y)-cy, distance = dx*dx+dy*dy
                if distance < nearest { nearest = distance; chosen = (x,y) }
            }
        }
        return MaskPoint(x: (Double(chosen.0)+0.5)/Double(width), y: (Double(chosen.1)+0.5)/Double(height))
    }

    public static func detectPortrait(in image: CGImage, point: MaskPoint) throws -> PortraitSubjectResult {
        let subject = try detect(in: image, point: point).mask
        let protected = try CleanPortraitEngine.dilate([UInt8](subject.mask).map { $0 > 0 }, width: subject.width,
            height: subject.height, radius: max(1, Int(ceil(Double(min(subject.width, subject.height)) * 0.01))))
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let request = VNGeneratePersonInstanceMaskRequest()
        var candidates: [SubjectMaskAdjustment] = []
        var clutter: [SubjectMaskAdjustment] = []
        if (try? handler.perform([request])) != nil, let observation = request.results?.first {
            for index in observation.allInstances {
                guard let buffer = try? observation.generateScaledMaskForImage(forInstances: IndexSet(integer: index), from: handler),
                      let (width, height, bytes) = try? copyMask(buffer), width == subject.width, height == subject.height else { continue }
                let candidate = [UInt8](bytes)
                if candidate.contains(where: { $0 > 0 }) && !zip(protected, candidate).contains(where: { $0 && $1 > 0 }) {
                    candidates.append(SubjectMaskAdjustment(width: width, height: height, mask: bytes, feather: 0))
                }
            }
        }
        if let objects = try? PortraitObjectDetector.detect(image, protected: protected) {
            for object in objects {
                let pixels = [UInt8](object.mask.mask), count = pixels.reduce(0) { $0 + ($1 == 0 ? 0 : 1) }
                guard count > 0 else { continue }
                let duplicate = (candidates + clutter).contains { existing in
                    let overlap = zip(existing.mask, pixels).reduce(0) { $0 + (($1.0 > 0 && $1.1 > 0) ? 1 : 0) }
                    return overlap * 2 > count
                }
                if !duplicate { if object.isPerson { candidates.append(object.mask) } else { clutter.append(object.mask) } }
            }
        }
        return PortraitSubjectResult(subject: subject, people: candidates, objects: clutter)
    }

    /// Select one Vision foreground instance by a normalized, top-left image point.
    public static func detect(in image: CGImage, point: MaskPoint) throws -> SubjectVisionResult {
        guard point.x.isFinite, point.y.isFinite, (0...1).contains(point.x), (0...1).contains(point.y) else { throw SubjectVisionError.noSubject }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        let animalHint = VNRecognizeAnimalsRequest()
        try? handler.perform([animalHint])
        guard let observation = request.results?.first else { throw SubjectVisionError.noSubject }
        let buffer = observation.instanceMask
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0, CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { throw SubjectVisionError.invalidMask }
        let index: Int
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            let x = min(width - 1, Int(point.x * Double(width))), y = min(height - 1, Int(point.y * Double(height)))
            index = Int(base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt8.self)[x])
        } else { index = 0 }
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        guard index > 0, observation.allInstances.contains(index) else { throw SubjectVisionError.noSubject }
        let scaled = try observation.generateScaledMaskForImage(forInstances: IndexSet(integer: index), from: handler)
        let (w, h, bytes) = try copyMask(scaled)
        return SubjectVisionResult(mask: SubjectMaskAdjustment(width: w, height: h, mask: bytes), animalEyeRegions: [])
    }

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
            func point(_ name: VNAnimalBodyPoseObservation.JointName) -> CGPoint? {
                guard let found = try? observation.recognizedPoint(name), found.confidence >= 0.3 else { return nil }
                return found.location
            }
            return AnimalDetail.eyeRegions(left: point(.leftEye), right: point(.rightEye), nose: point(.nose),
                                           aspect: Double(image.width) / Double(max(1, image.height)))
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
