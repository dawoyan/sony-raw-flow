import Foundation
import Core
import CryptoKit
import ImageIO

public struct ImportCandidate: Identifiable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let kind: MediaKind
    public let size: Int64
    public let captureDate: Date?
    public let identity: String
    /// SHA-256 of file contents, or nil if the source could not be read.
    public let fingerprint: String?
}

public enum ImportError: LocalizedError {
    case enumerationFailed, verificationFailed, alreadyExists, sourceChanged
    public var errorDescription: String? {
        switch self {
        case .enumerationFailed: return "The selected folder could not be read."
        case .verificationFailed: return "The copied file failed checksum verification."
        case .alreadyExists: return "A file with this name already exists at the destination."
        case .sourceChanged: return "A source file changed after scanning. Scan the folder again before importing."
        }
    }
}

public enum MediaImporter {
    public static func kind(for url: URL) -> MediaKind? {
        switch url.pathExtension.lowercased() {
        case "arw": return .raw
        case "jpg", "jpeg": return .jpeg
        case "heif", "heic": return .heif
        case "mp4", "mov", "mxf": return .video
        default: return nil
        }
    }

    public static func scan(_ directory: URL) throws -> [ImportCandidate] {
        var scanError: Error?
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey], options: [.skipsHiddenFiles], errorHandler: { _, error in scanError = error; return false }) else { throw ImportError.enumerationFailed }
        var result: [ImportCandidate] = []
        for case let url as URL in enumerator {
            try Task.checkCancellation()
            guard let kind = kind(for: url), let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]), values.isRegularFile == true else { continue }
            let size = Int64(values.fileSize ?? 0)
            let date = captureDate(url) ?? values.contentModificationDate
            let identity = "\(url.lastPathComponent.lowercased())|\(size)|\(date?.timeIntervalSince1970 ?? 0)"
            let fingerprint = try? contentFingerprint(url)
            result.append(ImportCandidate(url: url, kind: kind, size: size, captureDate: date, identity: identity, fingerprint: fingerprint))
        }
        if let scanError { throw scanError }
        return result.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
    }

    public static func contentFingerprint(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while true {
            try Task.checkCancellation()
            let data = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if data.isEmpty { break }
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func captureDate(_ url: URL) -> Date? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary), let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any], let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any], let value = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: value)
    }

    public static func copyIntoOriginals(_ source: URL, kind: MediaKind, destination: URL) throws -> URL {
        let folder = destination.appendingPathComponent(kind == .raw ? "RAW" : "Other Originals", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try copyVerified(source, to: folder)
    }

    public static func copyVerified(_ source: URL, to directory: URL) throws -> URL {
        let destination = directory.appendingPathComponent(source.lastPathComponent)
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw ImportError.alreadyExists }
        let temporary = directory.appendingPathComponent(".rawflow-\(UUID().uuidString).partial")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let input = try FileHandle(forReadingFrom: source)
        let output = try FileHandle(forWritingTo: temporary)
        defer { try? input.close(); try? output.close() }
        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            let chunk = try input.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
            try output.write(contentsOf: chunk)
        }
        try output.synchronize()
        let expected = hasher.finalize()
        let verification = try FileHandle(forReadingFrom: temporary)
        defer { try? verification.close() }
        var verifier = SHA256()
        while true {
            try Task.checkCancellation()
            let chunk = try verification.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            verifier.update(data: chunk)
        }
        guard expected == verifier.finalize() else { throw ImportError.verificationFailed }
        try FileManager.default.moveItem(at: temporary, to: destination)
        return destination
    }
}
