import Foundation
import ImageIO
import Vision
import Core

public struct BeautifySuggestion: Sendable {
    public let faces: [FaceRegion]
    public let eyes: [FaceRegion]
    public let isNature: Bool
}

public enum BeautifyAnalyzer {
    /// Uses an oriented, bounded thumbnail; no photo data leaves this device.
    public static func suggest(url: URL, bookmark: Data?) throws -> BeautifySuggestion {
        var stale = false
        let resolved = bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) } ?? url
        let access = resolved.startAccessingSecurityScopedResource()
        defer { if access { resolved.stopAccessingSecurityScopedResource() } }
        guard let source = CGImageSourceCreateWithURL(resolved as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageIfAbsent: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1024] as CFDictionary) else { throw CullError.unavailable }
        let faceRequest = VNDetectFaceLandmarksRequest()
        let classificationRequest = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([faceRequest, classificationRequest])
        let (faces, eyes, _) = regions(faceRequest.results ?? [], aspect: Double(image.width) / Double(max(1, image.height)))
        let natureWords = ["landscape", "forest", "mountain", "waterfall", "tree", "flower", "beach", "lake", "nature", "valley", "meadow", "seascape"]
        let nature = (classificationRequest.results ?? []).prefix(10).contains { observation in
            observation.confidence >= 0.15 && natureWords.contains { observation.identifier.lowercased().contains($0) }
        }
        return BeautifySuggestion(faces: faces, eyes: eyes, isNature: nature)
    }

    /// The gap between the lips, or nil when the mouth is closed. Points are relative to the face.
    static func mouthOpening(_ points: [MaskPoint], face: FaceRegion, aspect: Double) -> FaceRegion? {
        let xs = points.map(\.x), ys = points.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return nil }
        let width = (maxX - minX) * face.width, height = (maxY - minY) * face.height
        guard width > 0, aspect > 0, height / (width * aspect) > 0.1 else { return nil }
        return FaceRegion(x: face.x + minX * face.width, y: face.y + minY * face.height - height * 0.1, width: width, height: height * 1.2)
    }

    /// `aspect` is the image's width over its height.
    static func regions(_ results: [VNFaceObservation], aspect: Double) -> (faces: [FaceRegion], eyes: [FaceRegion], teeth: [FaceRegion]) {
        let observations = results.filter { $0.confidence >= 0.7 }
        let faces = observations.map {
            FaceRegion(x: Double($0.boundingBox.minX), y: Double($0.boundingBox.minY), width: Double($0.boundingBox.width), height: Double($0.boundingBox.height))
        }
        let eyes: [FaceRegion] = observations.flatMap { face in
            [face.landmarks?.leftEye, face.landmarks?.rightEye].compactMap { eye in
                guard let points = eye?.normalizedPoints, !points.isEmpty else { return nil }
                let xs = points.map(\.x), ys = points.map(\.y)
                guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return nil }
                let box = face.boundingBox
                let width = max((maxX - minX) * box.width * 1.35, box.width * 0.04)
                let height = max((maxY - minY) * box.height * 2.0, box.height * 0.05)
                let cx = box.minX + (minX + maxX) * 0.5 * box.width
                let cy = box.minY + (minY + maxY) * 0.5 * box.height
                return FaceRegion(x: Double(cx - width / 2), y: Double(cy - height / 2), width: Double(width), height: Double(height))
            }
        }
        let teeth: [FaceRegion] = observations.compactMap { face in
            guard let points = face.landmarks?.innerLips?.normalizedPoints, !points.isEmpty else { return nil }
            return mouthOpening(points.map { MaskPoint(x: Double($0.x), y: Double($0.y)) },
                                face: FaceRegion(x: Double(face.boundingBox.minX), y: Double(face.boundingBox.minY),
                                                 width: Double(face.boundingBox.width), height: Double(face.boundingBox.height)), aspect: aspect)
        }
        return (faces, eyes, teeth)
    }
}
