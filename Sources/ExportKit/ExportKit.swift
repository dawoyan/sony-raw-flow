import Foundation
import Core
import Imaging
import ImageIO
import UniformTypeIdentifiers
import Darwin

public struct ExportItem: Sendable {
    public let sourceURL: URL
    public let bookmark: Data?
    public let recipe: EditRecipe
    public let tags: [String]
    public init(sourceURL: URL, bookmark: Data?, recipe: EditRecipe, tags: [String] = []) {
        self.sourceURL = sourceURL; self.bookmark = bookmark; self.recipe = recipe; self.tags = tags
    }
}

public enum ExportError: LocalizedError {
    case unsupportedVideo, destinationExists(String), wouldReplaceOriginal, cannotWrite, portraitRequiresPNG
    public var errorDescription: String? {
        switch self {
        case .unsupportedVideo: return "Video export is not available yet."
        case .destinationExists(let name): return "A file named \(name) already exists; it was not overwritten."
        case .wouldReplaceOriginal: return "The output would overwrite a catalog original, so it was skipped."
        case .cannotWrite: return "The JPEG could not be written."
        case .portraitRequiresPNG: return "Clean Portrait requires a lossless PNG export to preserve subject pixels."
        }
    }
}

public enum JPEGExporter {
    /// The caller must explicitly opt into replacement and supply all catalog originals.
    public static func export(_ item: ExportItem, to directory: URL, quality: Double = 0.85, maximumDimension: Int? = 2560, keepMetadata: Bool = true, replaceExisting: Bool = false, protectedOriginals: [URL] = []) throws -> URL {
        if ["mp4", "mov", "mxf"].contains(item.sourceURL.pathExtension.lowercased()) { throw ExportError.unsupportedVideo }
        let name = item.sourceURL.deletingPathExtension().lastPathComponent + ".jpg"
        let destination = directory.appendingPathComponent(name)
        return try export(item, destination: destination, quality: quality, maximumDimension: maximumDimension, keepMetadata: keepMetadata, replaceExisting: replaceExisting, protectedOriginals: protectedOriginals)
    }

    public static func export(_ item: ExportItem, destination: URL, quality: Double = 0.85, maximumDimension: Int? = 2560, keepMetadata: Bool = true, replaceExisting: Bool = false, protectedOriginals: [URL] = []) throws -> URL {
        guard item.recipe.cleanPortrait == nil else { throw ExportError.portraitRequiresPNG }
        if ["mp4", "mov", "mxf"].contains(item.sourceURL.pathExtension.lowercased()) { throw ExportError.unsupportedVideo }
        let directory = destination.deletingLastPathComponent()
        try validateDestination(destination, source: item.sourceURL, protectedOriginals: protectedOriginals, replaceExisting: replaceExisting)
        var stale = false
        let resolved = item.bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) }
        let source = resolved ?? item.sourceURL
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        let image = try PhotoRenderer.render(url: source, recipe: item.recipe, maximumDimension: maximumDimension.map { CGFloat(max(1, $0)) } ?? .greatestFiniteMagnitude)
        try Task.checkCancellation()
        // A save panel grants access to the chosen file only, so the sandbox refuses a temporary
        // file beside it. This system folder is allowed and is on the same volume.
        let workspace = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        let temp = (workspace ?? directory).appendingPathComponent(".rawflow-\(UUID().uuidString).partial")
        defer { try? FileManager.default.removeItem(at: workspace ?? temp) }
        guard let writer = CGImageDestinationCreateWithURL(temp as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { throw ExportError.cannotWrite }
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: min(1, max(0, quality)), kCGImagePropertyOrientation: 1]
        if keepMetadata, let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
           let original = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any] {
            let metadata = safeMetadata(original, width: image.width, height: image.height)
            properties.merge(metadata) { _, new in new }
        }
        addOriginalFilename(item.sourceURL.lastPathComponent, to: &properties)
        addTags(item.tags, to: &properties)
        CGImageDestinationAddImage(writer, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw ExportError.cannotWrite }
        try Task.checkCancellation()
        try publish(temp: temp, destination: destination, source: source, protectedOriginals: protectedOriginals, replaceExisting: replaceExisting)
        return destination
    }

    /// IPTC keywords are what Finder, Spotlight, Photos and Lightroom search.
    static func addTags(_ tags: [String], to properties: inout [CFString: Any]) {
        guard !tags.isEmpty else { return }
        var iptc = properties[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
        let existing = iptc[kCGImagePropertyIPTCKeywords] as? [String] ?? []
        iptc[kCGImagePropertyIPTCKeywords] = PhotoTags.unique(tags + existing)
        properties[kCGImagePropertyIPTCDictionary] = iptc
    }

    static func addOriginalFilename(_ filename: String, to properties: inout [CFString: Any]) {
        var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let originalName = "Original filename: \(filename)"
        if let description = tiff[kCGImagePropertyTIFFImageDescription] as? String, !description.isEmpty {
            tiff[kCGImagePropertyTIFFImageDescription] = description + "\n" + originalName
        } else { tiff[kCGImagePropertyTIFFImageDescription] = originalName }
        properties[kCGImagePropertyTIFFDictionary] = tiff
    }

    /// Keep common camera/capture and IPTC fields; do not copy GPS or proprietary maker notes.
    static func safeMetadata(_ original: [CFString: Any], width: Int, height: Int) -> [CFString: Any] {
        var result: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        if var tiff = original[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff.removeValue(forKey: kCGImagePropertyTIFFOrientation)
            result[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = original[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = width
            exif[kCGImagePropertyExifPixelYDimension] = height
            result[kCGImagePropertyExifDictionary] = exif
        }
        if let iptc = original[kCGImagePropertyIPTCDictionary] { result[kCGImagePropertyIPTCDictionary] = iptc }
        return result
    }

    static func validateDestination(_ destination: URL, source: URL, protectedOriginals: [URL], replaceExisting: Bool) throws {
        let target = destination.standardizedFileURL.resolvingSymlinksInPath()
        let originals = protectedOriginals + [source]
        if originals.contains(where: { $0.standardizedFileURL.resolvingSymlinksInPath() == target }) { throw ExportError.wouldReplaceOriginal }
        if FileManager.default.fileExists(atPath: destination.path), !replaceExisting { throw ExportError.destinationExists(destination.lastPathComponent) }
    }

    static func publish(temp: URL, destination: URL, source: URL, protectedOriginals: [URL], replaceExisting: Bool) throws {
        try validateDestination(destination, source: source, protectedOriginals: protectedOriginals, replaceExisting: replaceExisting)
        if replaceExisting {
            if rename(temp.path, destination.path) != 0 {
                let code = POSIXErrorCode(rawValue: errno) ?? .EIO
                // Some volumes and sandbox grants only permit a coordinated replacement.
                guard FileManager.default.fileExists(atPath: destination.path) else { throw POSIXError(code) }
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
            }
        } else {
            try FileManager.default.moveItem(at: temp, to: destination)
        }
    }
}
