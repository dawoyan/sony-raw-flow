import Foundation
import ImageIO
import Vision
import Core

/// Describes a photo with Apple Vision. Nothing leaves this Mac.
public enum PhotoTagger {
    private static let maximumTags = 8
    /// True of so many photos that they do not help a search.
    private static let ignored: Set<String> = ["structure", "material", "conveyance", "adult", "textile", "raw_material", "machine", "liquid", "container"]
    /// Correct but broad, so more specific tags come first.
    private static let broad: Set<String> = ["animal", "mammal", "canine", "feline", "people", "outdoor", "plant", "land", "food", "vehicle"]

    public static func tags(url: URL, bookmark: Data?) throws -> [String] {
        var stale = false
        let resolved = bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) } ?? url
        let access = resolved.startAccessingSecurityScopedResource()
        defer { if access { resolved.stopAccessingSecurityScopedResource() } }
        guard let source = CGImageSourceCreateWithURL(resolved as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageIfAbsent: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1024] as CFDictionary) else { throw CullError.unavailable }

        // Keep keywords already in the file, such as those written by an earlier export.
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let iptc = properties?[kCGImagePropertyIPTCDictionary] as? [CFString: Any]
        let existing = iptc?[kCGImagePropertyIPTCKeywords] as? [String] ?? []

        let classify = VNClassifyImageRequest(), animals = VNRecognizeAnimalsRequest(), faces = VNDetectFaceRectanglesRequest()
        try VNImageRequestHandler(cgImage: image).perform([classify, animals, faces])
        let animalNames = (animals.results ?? []).compactMap { $0.labels.first?.identifier.lowercased() }
        let hasPeople = (faces.results ?? []).contains { $0.confidence >= 0.7 }
        let labels = (classify.results ?? [])
            .filter { $0.confidence >= 0.3 && $0.hasMinimumRecall(0.01, forPrecision: 0.9) }
            .sorted { $0.confidence > $1.confidence }
            .map { $0.identifier.lowercased() }
        return combine(existing: existing, animals: animalNames, hasPeople: hasPeople, labels: labels)
    }

    static func combine(existing: [String], animals: [String], hasPeople: Bool, labels: [String]) -> [String] {
        let useful = labels.filter { !ignored.contains($0) }
        let found = animals + (hasPeople ? ["people"] : []) + useful.filter { !broad.contains($0) } + useful.filter { broad.contains($0) }
        let readable = found.map { $0.replacingOccurrences(of: "_", with: " ") }
        return existing + PhotoTags.unique(existing + readable).dropFirst(PhotoTags.unique(existing).count).prefix(maximumTags)
    }
}
