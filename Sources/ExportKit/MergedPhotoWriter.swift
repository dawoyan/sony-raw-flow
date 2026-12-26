import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Writes a merged photo as an uncompressed 16-bit TIFF, leaving its source photos unchanged.
public enum MergedPhotoWriter {
    /// `destination` should come from a save panel, which confirms replacement and grants access.
    public static func write(_ image: CGImage, to destination: URL, reference: URL, referenceBookmark: Data?, description: String, protectedOriginals: [URL]) throws {
        try JPEGExporter.validateDestination(destination, source: reference, protectedOriginals: protectedOriginals, replaceExisting: true)
        var stale = false
        let source = referenceBookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) } ?? reference
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }

        var properties: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        if let file = CGImageSourceCreateWithURL(source as CFURL, nil),
           let original = CGImageSourceCopyPropertiesAtIndex(file, 0, nil) as? [CFString: Any] {
            properties = JPEGExporter.safeMetadata(original, width: image.width, height: image.height)
        }
        var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        // These describe the source file's own encoding, not the new one.
        tiff.removeValue(forKey: kCGImagePropertyTIFFPhotometricInterpretation)
        tiff[kCGImagePropertyTIFFCompression] = 1
        tiff[kCGImagePropertyTIFFImageDescription] = description
        properties[kCGImagePropertyTIFFDictionary] = tiff

        // The sandbox allows this folder; a temporary sibling of the destination may be refused.
        let manager = FileManager.default
        let folder = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? manager.removeItem(at: folder) }
        let temporary = folder.appendingPathComponent(destination.lastPathComponent)
        guard let writer = CGImageDestinationCreateWithURL(temporary as CFURL, UTType.tiff.identifier as CFString, 1, nil) else { throw ExportError.cannotWrite }
        CGImageDestinationAddImage(writer, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw ExportError.cannotWrite }
        try Task.checkCancellation()
        if manager.fileExists(atPath: destination.path) { _ = try manager.replaceItemAt(destination, withItemAt: temporary) }
        else { try manager.moveItem(at: temporary, to: destination) }
    }
}
