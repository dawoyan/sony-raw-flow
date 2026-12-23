import Foundation

/// Kept separately from the catalog so a later import can still recognize a
/// file after its catalog entry is removed. Paths are locations at import time.
public struct ImportHistoryRecord: Codable, Sendable, Equatable {
    public var fingerprint: String
    public var locations: [String]
    public var importedAt: Date
    public init(fingerprint: String, locations: [String], importedAt: Date = Date()) {
        self.fingerprint = fingerprint; self.locations = locations; self.importedAt = importedAt
    }
}
public struct ImportHistoryStore: Sendable {
    public let url: URL
    public init(url: URL) { self.url = url }
    public static func applicationDefault() throws -> ImportHistoryStore {
        guard let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { throw CocoaError(.fileNoSuchFile) }
        return ImportHistoryStore(url: root.appendingPathComponent("RawFlow/import-history.json"))
    }
    public func load() throws -> [ImportHistoryRecord] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([ImportHistoryRecord].self, from: Data(contentsOf: url))
    }
    public func record(fingerprint: String, location: URL) throws {
        try merge([ImportHistoryRecord(fingerprint: fingerprint, locations: [location.standardizedFileURL.path])])
    }
    public func merge(_ additions: [ImportHistoryRecord]) throws {
        var records = try load()
        var indices = Dictionary(records.enumerated().map { ($0.element.fingerprint, $0.offset) }, uniquingKeysWith: { first, _ in first })
        for addition in additions {
            if let index = indices[addition.fingerprint] {
                for path in addition.locations where !records[index].locations.contains(path) { records[index].locations.append(path) }
            } else { indices[addition.fingerprint] = records.count; records.append(addition) }
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(records).write(to: url, options: .atomic)
    }
}
