import Foundation
import SwiftData
import Core

@Model
public final class CatalogAsset {
    @Attribute(.unique) public var id: UUID
    public var sourceURL: URL
    public var bookmark: Data?
    public var filename: String
    public var mediaKind: String
    public var captureDate: Date?
    public var rating: Int
    public var flag: String
    public var recipeJSON: Data
    public var importedAt: Date
    public var importIdentity: String?
    public var exportSelected: Bool?
    public var cullReasons: String?
    public var cullReviewed: Bool?
    public var processed: Bool?
    /// See PhotoTags. Nil until the photo has been analyzed.
    public var tags: String?

    public init(sourceURL: URL, mediaKind: MediaKind, bookmark: Data? = nil, captureDate: Date? = nil) throws {
        self.id = UUID()
        self.sourceURL = sourceURL
        self.bookmark = bookmark
        self.filename = sourceURL.lastPathComponent
        self.mediaKind = mediaKind.rawValue
        self.captureDate = captureDate
        self.rating = 0
        self.flag = PickFlag.unflagged.rawValue
        self.recipeJSON = try JSONEncoder().encode(EditRecipe())
        self.importedAt = Date()
    }

    public func recipe() throws -> EditRecipe {
        try JSONDecoder().decode(EditRecipe.self, from: recipeJSON)
    }

    public var tagList: [String] { PhotoTags.parse(tags ?? "") }

    public var isUndevelopedRAW: Bool {
        guard mediaKind == MediaKind.raw.rawValue, let current = try? recipe(), current.version == 1 else { return false }
        return current == EditRecipe()
    }

    public func setRecipe(_ recipe: EditRecipe) throws {
        recipeJSON = try JSONEncoder().encode(recipe)
    }
}

public enum CatalogStore {
    public static func makeContainer(inMemory: Bool = false) throws -> ModelContainer {
        let schema = Schema([CatalogAsset.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        return try ModelContainer(for: schema, configurations: [configuration])
    }
}
