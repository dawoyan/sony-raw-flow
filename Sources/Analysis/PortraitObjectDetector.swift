import Foundation
import CoreGraphics
import CoreML
import CoreVideo
import Core

/// Offline COCO detector. Bounding-box proposals are conservatively rejected if
/// any part intersects the expanded, user-reviewed subject mask.
struct PortraitObjectProposal { let mask: SubjectMaskAdjustment; let isPerson: Bool }
enum PortraitObjectDetector {
    private struct Box { let x0: Int, y0: Int, x1: Int, y1: Int, score: Double, category: Int }
    static func detect(_ image: CGImage, protected: [Bool]) throws -> [PortraitObjectProposal] {
        let width = image.width, height = image.height
        guard width > 0, height > 0, width <= Int.max / height, protected.count == width*height else { return [] }
        let bundle = Bundle.main.resourceURL?.appendingPathComponent("rfdetr_n_coco.mlmodelc")
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("RawFlow/Models/rfdetr_n_coco.mlmodelc")
        guard let url = [bundle, support].compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return [] }
        let configuration = MLModelConfiguration(); configuration.computeUnits = .all
        let model = try MLModel(contentsOf: url, configuration: configuration)
        var pixelBuffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
        guard CVPixelBufferCreate(nil, 384, 384, kCVPixelFormatType_32BGRA, attributes, &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer, CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else { return [] }
        let context = CGContext(data: CVPixelBufferGetBaseAddress(pixelBuffer), width: 384, height: 384, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: 384, height: 384))
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        guard context != nil else { return [] }
        let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: pixelBuffer)]))
        guard let scores = output.featureValue(for: "confidence")?.multiArrayValue,
              let boxes = output.featureValue(for: "coordinates")?.multiArrayValue,
              scores.shape.map(\.intValue) == [300,91], boxes.shape.map(\.intValue) == [300,4] else { return [] }
        // COCO's one-based class IDs: people, animals, vehicles and common portable clutter.
        let eligible: Set<Int> = [1, 3, 4, 6, 8, 10, 11, 13, 14, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 27, 28, 31, 33, 40]
        var proposed: [Box] = []
        for row in 0..<300 {
            var best = 0.0, category = -1
            for col in 0..<91 {
                let value = scores[[row, col] as [NSNumber]].doubleValue
                if value.isFinite && value > best { best = value; category = col }
            }
            guard eligible.contains(category), best >= 0.6 else { continue }
            let coordinates = (0..<4).map { boxes[[row, $0] as [NSNumber]].doubleValue }
            guard coordinates.allSatisfy({ $0.isFinite && (-2...2).contains($0) }), coordinates[2] > 0, coordinates[3] > 0 else { continue }
            let x0 = max(0, min(width, Int(floor((coordinates[0]-coordinates[2]/2)*Double(width)))))
            let y0 = max(0, min(height, Int(floor((coordinates[1]-coordinates[3]/2)*Double(height)))))
            let x1 = max(0, min(width, Int(ceil((coordinates[0]+coordinates[2]/2)*Double(width)))))
            let y1 = max(0, min(height, Int(ceil((coordinates[1]+coordinates[3]/2)*Double(height)))))
            guard x0 < x1, y0 < y1 else { continue }
            var intersects = false
            for y in y0..<y1 where !intersects { for x in x0..<x1 where protected[y*width+x] { intersects = true; break } }
            if !intersects { proposed.append(Box(x0: x0, y0: y0, x1: x1, y1: y1, score: best, category: category)) }
        }
        var accepted: [Box] = []
        for candidate in proposed.sorted(by: { $0.score > $1.score }) {
            let duplicate = accepted.contains { old in
                let overlap = max(0, min(old.x1,candidate.x1)-max(old.x0,candidate.x0)) * max(0, min(old.y1,candidate.y1)-max(old.y0,candidate.y0))
                let union = (old.x1-old.x0)*(old.y1-old.y0) + (candidate.x1-candidate.x0)*(candidate.y1-candidate.y0) - overlap
                return union > 0 && Double(overlap)/Double(union) > 0.5
            }
            if !duplicate { accepted.append(candidate) }
            if accepted.count == 24 { break }
        }
        return accepted.map { box in
            var bytes = [UInt8](repeating: 0, count: width*height)
            for y in box.y0..<box.y1 { for x in box.x0..<box.x1 { bytes[y*width+x] = 255 } }
            return PortraitObjectProposal(mask: SubjectMaskAdjustment(width: width, height: height, mask: Data(bytes), feather: 0), isPerson: box.category == 1)
        }
    }
}
