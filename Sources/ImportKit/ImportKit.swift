import Foundation
import Core
import CryptoKit
import ImageIO
import Darwin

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
    case enumerationFailed, verificationFailed, alreadyExists, sourceChanged, destinationChanged, sourceIsDestination
    public var errorDescription: String? {
        switch self {
        case .enumerationFailed: return "The selected folder could not be read."
        case .verificationFailed: return "The copied file failed checksum verification."
        case .alreadyExists: return "A file with this name already exists at the destination."
        case .sourceChanged: return "A source file changed after scanning. Scan the folder again before importing."
        case .destinationChanged: return "The existing destination file changed during import; it was not replaced."
        case .sourceIsDestination: return "The source and destination are the same file; the original was not replaced."
        }
    }
}

public enum ImportDestinationConflict: Sendable {
    case absent(URL), identical(URL), different(URL), sourceIsDestination(URL)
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

    public static func inspectDestination(source: URL, kind: MediaKind, destination: URL, fingerprint: String) throws -> ImportDestinationConflict {
        let folder = destination.appendingPathComponent(kind == .raw ? "RAW" : "Other Originals", isDirectory: true)
        let target = folder.appendingPathComponent(source.lastPathComponent)
        if source.standardizedFileURL.resolvingSymlinksInPath() == target.standardizedFileURL.resolvingSymlinksInPath() { return .sourceIsDestination(target) }
        guard pathExists(target) else { return .absent(target) }
        guard try target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw ImportError.alreadyExists }
        guard try contentFingerprint(target) == fingerprint else { return .different(target) }
        return try filesHaveSameContents(source, target) ? .identical(target) : .different(target)
    }
    public static func filesHaveSameContents(_ first: URL, _ second: URL) throws -> Bool {
        let a = try FileHandle(forReadingFrom: first), b = try FileHandle(forReadingFrom: second)
        defer { try? a.close(); try? b.close() }
        func readBlock(_ handle: FileHandle) throws -> Data {
            var block = Data()
            while block.count < 1024 * 1024 {
                try Task.checkCancellation()
                let next = try handle.read(upToCount: 1024 * 1024 - block.count) ?? Data()
                if next.isEmpty { break }
                block.append(next)
            }
            return block
        }
        while true {
            let left = try readBlock(a), right = try readBlock(b)
            if left != right { return false }
            if left.isEmpty { return true }
        }
    }
    /// Preserve a different existing file by finding a free numbered name.
    public static func availableDestination(for original: URL) throws -> URL {
        guard pathExists(original) else { return original }
        let directory = original.deletingLastPathComponent(), stem = original.deletingPathExtension().lastPathComponent, ext = original.pathExtension
        for number in 1...100_000 {
            let name = "\(stem)_\(number)" + (ext.isEmpty ? "" : ".\(ext)")
            let candidate = directory.appendingPathComponent(name)
            if !pathExists(candidate) { return candidate }
        }
        throw ImportError.alreadyExists
    }
    private static func pathExists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }
    /// For replacement, the destination must still have exactly the same bytes
    /// as the verified source; a different file is never intentionally replaced.
    public static func copyForImport(_ source: URL, to destination: URL, expectedFingerprint: String, replaceIdentical: Bool) throws -> URL {
        guard source.standardizedFileURL.resolvingSymlinksInPath() != destination.standardizedFileURL.resolvingSymlinksInPath() else { throw ImportError.sourceIsDestination }
        let directory = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if replaceIdentical {
            guard pathExists(destination), try contentFingerprint(destination) == expectedFingerprint else { throw ImportError.destinationChanged }
        } else if pathExists(destination) { throw ImportError.alreadyExists }
        let temporary = directory.appendingPathComponent(".rawflow-\(UUID().uuidString).partial")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let input = try FileHandle(forReadingFrom: source), output = try FileHandle(forWritingTo: temporary)
        defer { try? input.close(); try? output.close() }
        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            let chunk = try input.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk); try output.write(contentsOf: chunk)
        }
        try output.synchronize()
        let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == expectedFingerprint else { throw ImportError.sourceChanged }
        guard try contentFingerprint(temporary) == expectedFingerprint else { throw ImportError.verificationFailed }
        try Task.checkCancellation()
        if replaceIdentical {
            guard pathExists(destination), try contentFingerprint(destination) == expectedFingerprint,
                  try filesHaveSameContents(temporary, destination) else { throw ImportError.destinationChanged }
            guard rename(temporary.path, destination.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } else {
            // FileManager's move fails if a file appeared after the availability check.
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
        return destination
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
