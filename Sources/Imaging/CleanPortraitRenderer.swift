import Foundation
import CoreGraphics
import Core

enum CleanPortraitRenderer {
    enum Error: LocalizedError {
        case invalidMask, missingModel
        var errorDescription: String? {
            switch self {
            case .invalidMask: return "The saved Clean Portrait masks are invalid."
            case .missingModel: return "The Clean Portrait model is not installed."
            }
        }
    }

    /// Nearest-neighbor masks at the render size. The caller validates the edit first.
    static func scaledMasks(_ edit: CleanPortraitEdit, width: Int, height: Int) -> (subject: [Bool], removal: [Bool]) {
        let subjectData = [UInt8](edit.subject), removalData = [UInt8](edit.removal)
        var subject = [Bool](repeating: false, count: width * height), removal = subject
        for y in 0..<height {
            let sy = min(edit.height-1, Int(Double(y) * Double(edit.height) / Double(height)))
            for x in 0..<width {
                let sx = min(edit.width-1, Int(Double(x) * Double(edit.width) / Double(width)))
                subject[y*width+x] = subjectData[sy*edit.width+sx] != 0
                removal[y*width+x] = removalData[sy*edit.width+sx] != 0
            }
        }
        return (subject, removal)
    }

    /// The margin was reviewed at mask size, so scale that margin and round down. Rounding up at
    /// render size could reach a removal area the preview accepted, and fail only on export.
    static func safetyRadius(_ edit: CleanPortraitEdit, width: Int, height: Int) -> Int {
        let reviewed = max(1, (edit.safetyMargin * Double(min(edit.width, edit.height))).rounded(.up))
        let scale = min(Double(width) / Double(edit.width), Double(height) / Double(edit.height))
        return max(1, Int(reviewed * scale))
    }

    static func apply(_ image: CGImage, edit: CleanPortraitEdit?) throws -> CGImage {
        guard let edit else { return image }
        guard edit.width > 0, edit.height > 0, edit.width <= Int.max / edit.height,
              edit.subject.count == edit.width * edit.height, edit.removal.count == edit.subject.count,
              edit.safetyMargin.isFinite, (0.001...0.1).contains(edit.safetyMargin) else { throw Error.invalidMask }
        let width = image.width, height = image.height
        let (subject, removal) = scaledMasks(edit, width: width, height: height)
        if !removal.contains(true) { return image }
        let appModel = Bundle.main.resourceURL?.appendingPathComponent("LaMa.mlmodelc")
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("RawFlow/Models/LaMa.mlmodelc")
        guard let model = [appModel, support].compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { throw Error.missingModel }
        let bitmap = try RetouchBitmap.pixels(image, colorSpace: image.colorSpace)
        var argb = [UInt32](repeating: 0, count: width*height)
        for i in argb.indices {
            let k = i*4
            argb[i] = UInt32(bitmap.rgba[k+3]) << 24 | UInt32(bitmap.rgba[k]) << 16 | UInt32(bitmap.rgba[k+1]) << 8 | UInt32(bitmap.rgba[k+2])
        }
        let safety = safetyRadius(edit, width: width, height: height)
        let result = try CleanPortraitEngine.render(pixels: argb, width: width, height: height,
                                                    subject: subject, removal: removal, modelURL: model, safetyRadius: safety)
        var bytes = bitmap.rgba
        for i in argb.indices where result.pixels[i] != argb[i] {
            let p = result.pixels[i], k = i*4
            bytes[k] = UInt8((p >> 16) & 255); bytes[k+1] = UInt8((p >> 8) & 255)
            bytes[k+2] = UInt8(p & 255); bytes[k+3] = UInt8((p >> 24) & 255)
        }
        return try RetouchBitmap.image(RetouchPixels(width: width, height: height, rgba: bytes), colorSpace: image.colorSpace)
    }
}
