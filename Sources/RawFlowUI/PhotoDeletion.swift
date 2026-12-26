import AppKit
import Foundation
import SwiftData
import Catalog
import Core

/// Moves files to the macOS Trash and removes their catalog entries.
@MainActor enum PhotoDeletion {
    static func resolvedURL(_ asset: CatalogAsset) -> URL {
        var stale = false
        return asset.bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) } ?? asset.sourceURL
    }

    static func confirm(_ photos: [CatalogAsset], catalog: [CatalogAsset]) -> Bool {
        guard let first = photos.first else { return false }
        let ids = Set(photos.map(\.id)), urls = Set(photos.map(\.sourceURL))
        let dependents = catalog.filter { asset in
            !ids.contains(asset.id) && ((try? asset.recipe())?.retouchStrokes.contains { stroke in stroke.donorURL.map(urls.contains) ?? false } ?? false)
        }.count
        let alert = NSAlert(); alert.alertStyle = .warning
        alert.messageText = photos.count == 1 ? "Delete \(first.filename) from disk?" : "Delete \(photos.count) photos from disk?"
        var text = "The actual files move to the macOS Trash, including files on external drives or cards. Their ratings and Develop edits are removed from RawFlow. You can restore the files from the Trash until it is emptied."
        if photos.count > 1 { text += "\n\n" + photos.prefix(8).map(\.filename).joined(separator: "\n") + (photos.count > 8 ? "\n…and \(photos.count - 8) more" : "") }
        if dependents > 0 { text += "\n\n\(dependents) other photo\(dependents == 1 ? " uses" : "s use") these files for healing and will not display correctly without them." }
        alert.informativeText = text
        alert.addButton(withTitle: "Move to Trash"); alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Returns how many files moved, and a message for each one that did not.
    static func perform(_ photos: [CatalogAsset], catalog: [CatalogAsset], context: ModelContext) async -> (moved: Int, errors: [String]) {
        func path(_ asset: CatalogAsset) -> String { resolvedURL(asset).standardizedFileURL.resolvingSymlinksInPath().path }
        let ids = Set(photos.map(\.id))
        let keptPaths = Set(catalog.filter { !ids.contains($0.id) }.map { path($0) })
        var trashed: Set<String> = [], moved = 0, errors: [String] = []
        for photo in photos {
            let name = photo.filename, url = resolvedURL(photo), filePath = path(photo)
            if keptPaths.contains(filePath) {
                errors.append("\(name): another catalog entry uses this file."); continue
            }
            if !trashed.contains(filePath) {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                do { try await recycleRawFile(url) }
                catch { errors.append("\(name): \(error.localizedDescription)"); continue }
                trashed.insert(filePath); moved += 1
            }
            context.delete(photo)
            do { try context.save() }
            catch {
                context.rollback()
                errors.append("\(name) moved to Trash, but the catalog could not be updated. Restore it in Finder’s Trash: \(error.localizedDescription)")
                break
            }
        }
        return (moved, errors)
    }
}
