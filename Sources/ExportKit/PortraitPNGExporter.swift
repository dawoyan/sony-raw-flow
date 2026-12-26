import Foundation
import Core
import Imaging
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

/// Publishes a new lossless portrait image and its versioned editing sidecar.
public enum PortraitPNGExporter {
    private struct Sidecar: Codable {
        let formatVersion: Int
        let sourceFilename: String
        let sourceSHA256: String
        let outputFilename: String
        let model: String
        let lowConfidence: Bool
        let recipe: EditRecipe
    }

    public static func export(_ item: ExportItem, destination: URL, keepMetadata: Bool = true, protectedOriginals: [URL] = []) throws -> URL {
        guard item.recipe.cleanPortrait != nil, destination.pathExtension.lowercased() == "png" else { throw ExportError.cannotWrite }
        let directory = destination.deletingLastPathComponent()
        let sidecar = directory.appendingPathComponent(destination.deletingPathExtension().lastPathComponent + ".clean-portrait.json")
        try JPEGExporter.validateDestination(destination, source: item.sourceURL, protectedOriginals: protectedOriginals, replaceExisting: false)
        try JPEGExporter.validateDestination(sidecar, source: item.sourceURL, protectedOriginals: protectedOriginals, replaceExisting: false)
        var stale = false
        let source = item.bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) } ?? item.sourceURL
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        let image = try PhotoRenderer.render(url: source, recipe: item.recipe, maximumDimension: .greatestFiniteMagnitude)
        try Task.checkCancellation()
        let fileManager = FileManager.default
        let workspace = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? fileManager.removeItem(at: workspace) }
        let tempImage = workspace.appendingPathComponent(UUID().uuidString + ".png")
        let tempSidecar = workspace.appendingPathComponent(UUID().uuidString + ".json")
        guard let writer = CGImageDestinationCreateWithURL(tempImage as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw ExportError.cannotWrite }
        var properties: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        if keepMetadata, let originalSource = CGImageSourceCreateWithURL(source as CFURL, nil),
           let original = CGImageSourceCopyPropertiesAtIndex(originalSource, 0, nil) as? [CFString: Any] {
            properties.merge(JPEGExporter.safeMetadata(original, width: image.width, height: image.height)) { _, new in new }
        }
        JPEGExporter.addOriginalFilename(item.sourceURL.lastPathComponent, to: &properties)
        JPEGExporter.addTags(item.tags, to: &properties)
        CGImageDestinationAddImage(writer, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw ExportError.cannotWrite }
        let info = Sidecar(formatVersion: 1, sourceFilename: item.sourceURL.lastPathComponent, sourceSHA256: try digest(source),
            outputFilename: destination.lastPathComponent, model: "LaMa Core ML 800 FP32", lowConfidence: true, recipe: item.recipe)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(info).write(to: tempSidecar, options: .atomic)
        try Task.checkCancellation()
        try JPEGExporter.publish(temp: tempSidecar, destination: sidecar, source: source, protectedOriginals: protectedOriginals, replaceExisting: false)
        do {
            try JPEGExporter.publish(temp: tempImage, destination: destination, source: source, protectedOriginals: protectedOriginals, replaceExisting: false)
        } catch {
            try? fileManager.removeItem(at: sidecar)
            throw error
        }
        return destination
    }

    private static func digest(_ source: URL) throws -> String {
        guard let stream = InputStream(url: source) else { throw ExportError.cannotWrite }
        stream.open(); defer { stream.close() }
        var hasher = SHA256(), buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        while true {
            try Task.checkCancellation()
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw stream.streamError ?? ExportError.cannotWrite }
            if count == 0 { break }
            hasher.update(data: Data(buffer.prefix(count)))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
