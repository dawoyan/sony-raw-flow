import Foundation
import CoreML
import CoreVideo

/// Pixel order is top-to-bottom, left-to-right. Pixels are unpremultiplied ARGB.
public enum CleanPortraitEngine {
    public struct Result {
        public let pixels: [UInt32]
        public let lowConfidence: Bool
    }
    public enum Failure: LocalizedError {
        case dimensions, missingSubject, overlappingSubject, modelOutput, pixelBuffer
        public var errorDescription: String? {
            switch self {
            case .dimensions: return "The Clean Portrait masks do not match this photo."
            case .missingSubject: return "Clean Portrait needs a protected subject."
            case .overlappingSubject: return "The removal area touches the protected subject or its safety margin."
            case .modelOutput: return "The Clean Portrait model returned an unexpected result."
            case .pixelBuffer: return "There was not enough memory for Clean Portrait."
            }
        }
    }

    public static func exceedsCoverageGate(_ removal: [Bool]) -> Bool {
        guard !removal.isEmpty else { return false }
        return Double(removal.reduce(0) { $0 + ($1 ? 1 : 0) }) / Double(removal.count) > 0.15
    }

    /// Conservative square dilation using a separable sliding window in linear time.
    public static func dilate(_ mask: [Bool], width: Int, height: Int, radius: Int) throws -> [Bool] {
        guard width > 0, height > 0, width <= Int.max / height, mask.count == width * height,
              radius >= 0, radius <= max(width, height) else { throw Failure.dimensions }
        var horizontal = [Bool](repeating: false, count: mask.count)
        var output = horizontal
        for y in 0..<height {
            var count = 0
            for x in 0..<width {
                if x == 0 { for xx in 0...min(width-1, radius) where mask[y*width+xx] { count += 1 } }
                else {
                    let add = x + radius
                    if add < width && mask[y*width+add] { count += 1 }
                    let remove = x - radius - 1
                    if remove >= 0 && mask[y*width+remove] { count -= 1 }
                }
                horizontal[y*width+x] = count > 0
            }
        }
        for x in 0..<width {
            var count = 0
            for y in 0..<height {
                if y == 0 { for yy in 0...min(height-1, radius) where horizontal[yy*width+x] { count += 1 } }
                else {
                    let add = y + radius
                    if add < height && horizontal[add*width+x] { count += 1 }
                    let remove = y - radius - 1
                    if remove >= 0 && horizontal[remove*width+x] { count -= 1 }
                }
                output[y*width+x] = count > 0
            }
        }
        return output
    }

    /// The caller must provide a user-reviewed protection mask. Only the selected mask
    /// and its feathered fringe may change; the protected margin remains untouched.
    public static func render(pixels: [UInt32], width: Int, height: Int, subject: [Bool],
                              removal: [Bool], modelURL: URL, safetyRadius: Int = 1, featherRadius: Int = 3) throws -> Result {
        guard width > 0, height > 0, width <= Int.max / height,
              pixels.count == width * height, subject.count == pixels.count,
              removal.count == pixels.count else { throw Failure.dimensions }
        guard removal.contains(true) else { return Result(pixels: pixels, lowConfidence: false) }
        guard subject.contains(true) else { throw Failure.missingSubject }
        guard safetyRadius >= 1 else { throw Failure.dimensions }
        let protected = try dilate(subject, width: width, height: height, radius: safetyRadius)
        guard !zip(protected, removal).contains(where: { $0 && $1 }) else { throw Failure.overlappingSubject }
        guard featherRadius >= 0, featherRadius <= 16 else { throw Failure.dimensions }
        let radius = min(featherRadius, max(width, height))
        var expanded = try dilate(removal, width: width, height: height, radius: radius)
        var alpha = [Float](repeating: 0, count: pixels.count)
        for i in removal.indices where removal[i] { alpha[i] = 1 }
        if radius > 0 {
            for distance in 1...radius {
                let ring = try dilate(removal, width: width, height: height, radius: distance)
                for i in ring.indices where ring[i] && alpha[i] == 0 { alpha[i] = 1 - Float(distance) / Float(radius + 1) }
            }
        }
        for i in expanded.indices where protected[i] { expanded[i] = false; alpha[i] = 0 }
        let configuration = MLModelConfiguration(); configuration.computeUnits = .all
        let model = try MLModel(contentsOf: modelURL, configuration: configuration)
        let side = 800, stride = 512
        var red = [Float](repeating: 0, count: pixels.count)
        var green = red, blue = red, weights = red
        for top in Swift.stride(from: 0, to: height, by: stride) {
            for left in Swift.stride(from: 0, to: width, by: stride) {
                try Task.checkCancellation()
                let tw = min(side, width - left), th = min(side, height - top)
                var hasRemoval = false
                for y in 0..<th where !hasRemoval {
                    for x in 0..<tw where expanded[(top+y)*width+left+x] { hasRemoval = true; break }
                }
                if !hasRemoval { continue }
                var image: CVPixelBuffer?, mask: CVPixelBuffer?
                let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
                guard CVPixelBufferCreate(nil, side, side, kCVPixelFormatType_32BGRA, attributes, &image) == kCVReturnSuccess,
                      CVPixelBufferCreate(nil, side, side, kCVPixelFormatType_OneComponent8, attributes, &mask) == kCVReturnSuccess,
                      let image, let mask else { throw Failure.pixelBuffer }
                CVPixelBufferLockBaseAddress(image, []); CVPixelBufferLockBaseAddress(mask, [])
                guard let imageBase = CVPixelBufferGetBaseAddress(image), let maskBase = CVPixelBufferGetBaseAddress(mask) else {
                    CVPixelBufferUnlockBaseAddress(image, []); CVPixelBufferUnlockBaseAddress(mask, []); throw Failure.pixelBuffer
                }
                let ir = CVPixelBufferGetBytesPerRow(image), mr = CVPixelBufferGetBytesPerRow(mask)
                for y in 0..<side {
                    let sy = top + min(y, th - 1)
                    let dst = imageBase.advanced(by: y*ir).assumingMemoryBound(to: UInt8.self)
                    let m = maskBase.advanced(by: y*mr).assumingMemoryBound(to: UInt8.self)
                    for x in 0..<side {
                        let sx = left + min(x, tw - 1), i = sy*width+sx, p = pixels[i]
                        dst[x*4] = UInt8(p & 255); dst[x*4+1] = UInt8((p >> 8) & 255)
                        dst[x*4+2] = UInt8((p >> 16) & 255); dst[x*4+3] = 255
                        m[x] = expanded[i] && x < tw && y < th ? 255 : 0
                    }
                }
                CVPixelBufferUnlockBaseAddress(image, []); CVPixelBufferUnlockBaseAddress(mask, [])
                let input = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: image), "mask": MLFeatureValue(pixelBuffer: mask)])
                let prediction = try model.prediction(from: input)
                guard let output = prediction.featureValue(for: "output")?.imageBufferValue,
                      CVPixelBufferGetPixelFormatType(output) == kCVPixelFormatType_32BGRA,
                      CVPixelBufferGetWidth(output) == side, CVPixelBufferGetHeight(output) == side else { throw Failure.modelOutput }
                CVPixelBufferLockBaseAddress(output, .readOnly)
                guard let base = CVPixelBufferGetBaseAddress(output) else { CVPixelBufferUnlockBaseAddress(output, .readOnly); throw Failure.modelOutput }
                let row = CVPixelBufferGetBytesPerRow(output)
                for y in 0..<th {
                    let src = base.advanced(by: y*row).assumingMemoryBound(to: UInt8.self)
                    for x in 0..<tw {
                        let i = (top+y)*width+left+x
                        if !expanded[i] { continue }
                        let weight = max(0.001, Float(sin(Double.pi * (Double(x)+0.5)/Double(side)) * sin(Double.pi * (Double(y)+0.5)/Double(side))))
                        blue[i] += Float(src[4*x])*weight; green[i] += Float(src[4*x+1])*weight
                        red[i] += Float(src[4*x+2])*weight; weights[i] += weight
                    }
                }
                CVPixelBufferUnlockBaseAddress(output, .readOnly)
            }
        }
        var result = pixels
        for i in result.indices where expanded[i] {
            guard weights[i] > 0 else { throw Failure.modelOutput }
            func channel(_ v: Float, shift: UInt32) -> UInt32 {
                let original = Float((pixels[i] >> shift) & 255)
                return UInt32(max(0, min(Int((pixels[i] >> 24) & 255), Int((original * (1 - alpha[i]) + v / weights[i] * alpha[i]).rounded()))))
            }
            result[i] = (pixels[i] & 0xff000000) | (channel(red[i], shift: 16) << 16) | (channel(green[i], shift: 8) << 8) | channel(blue[i], shift: 0)
        }
        // Model quality is not calibrated: every nonempty fill requires review.
        return Result(pixels: result, lowConfidence: true)
    }
}
