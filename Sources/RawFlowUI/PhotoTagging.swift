import SwiftUI
import SwiftData
import AppKit
import Catalog
import Core
import Analysis

/// Invisible helper that tags photos in the background, one at a time.
struct PhotoTaggingService: View {
    let paused: Bool
    @Environment(\.modelContext) private var context
    @Query private var assets: [CatalogAsset]
    @State private var running = false
    /// Unreadable files, such as those on a disconnected drive, are tried again next launch.
    @State private var attempted: Set<UUID> = []

    init(paused: Bool) { self.paused = paused }

    var body: some View {
        Color.clear
            .onAppear { TypingGuard.install(); start() }
            .onChange(of: assets.count) { _, _ in start() }
            .onChange(of: paused) { _, _ in start() }
            .onChange(of: running) { _, _ in start() }
    }

    private var waiting: [CatalogAsset] {
        assets.filter { $0.tags == nil && !attempted.contains($0.id) && $0.mediaKind != MediaKind.video.rawValue }
    }
    private func start() {
        guard !paused, !running else { return }
        let batch = waiting
        guard !batch.isEmpty else { return }
        running = true
        Task {
            for asset in batch {
                guard !asset.isDeleted, asset.modelContext != nil else { continue }
                attempted.insert(asset.id)
                let url = asset.sourceURL, bookmark = asset.bookmark
                let found = await Task.detached(priority: .utility) { try? PhotoTagger.tags(url: url, bookmark: bookmark) }.value
                // The photo may have been deleted, or tagged by hand, in the meantime.
                guard let found, !asset.isDeleted, asset.modelContext != nil, asset.tags == nil else { continue }
                asset.tags = PhotoTags.stored(found)
                try? context.save()
            }
            running = false
        }
    }
}

/// Comma-separated tags, saved on Return or when leaving the field. Give it the photo's
/// id, so switching photos cannot carry text from one to another.
struct TagEditor: View {
    let asset: CatalogAsset
    @Environment(\.modelContext) private var context
    @State private var text = ""
    @FocusState private var editing: Bool

    init(asset: CatalogAsset) { self.asset = asset }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("dog, snow, yard", text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(1...4).focused($editing)
                .onSubmit { commit() }
                .accessibilityLabel("Tags")
            Text(asset.tags == nil ? "Finding tags on this Mac…" : "Separate with commas. The first tag is suggested in the export name.")
                .font(.caption).foregroundStyle(Color.secondary)
        }
        .onAppear { load() }
        .onDisappear { commit() }
        .onChange(of: editing) { _, isEditing in if !isEditing { commit() } }
        .onChange(of: asset.tags) { _, _ in if !editing { load() } }
    }
    private func load() { text = asset.tagList.joined(separator: ", ") }
    private func commit() {
        guard !asset.isDeleted, asset.modelContext != nil else { return }
        let tags = PhotoTags.parse(text)
        guard tags != asset.tagList else { return }
        asset.tags = PhotoTags.stored(tags)
        try? context.save()
    }
}

enum ExportNaming {
    /// Capture date and first tag. Photos from the same second get a stable number.
    static func name(for asset: CatalogAsset, in catalog: [CatalogAsset]) -> String {
        func second(_ item: CatalogAsset) -> Int { Int((item.captureDate ?? item.importedAt).timeIntervalSince1970.rounded(.down)) }
        let own = second(asset)
        let together = catalog.filter { second($0) == own }.sorted {
            $0.filename == $1.filename ? $0.id.uuidString < $1.id.uuidString : $0.filename < $1.filename
        }
        let position = (together.firstIndex { $0.id == asset.id } ?? 0) + 1
        return PhotoTags.exportName(date: asset.captureDate ?? asset.importedAt, tag: asset.tagList.first, position: position)
    }
}

/// Last folder used for each kind of save. RAW folders are never assumed for exports.
enum SaveLocation: String {
    case export = "RawFlow.export.lastFolder", merge = "RawFlow.merge.lastFolder"
    var folder: URL? { UserDefaults.standard.string(forKey: rawValue).map { URL(fileURLWithPath: $0, isDirectory: true) } }
    func remember(_ folder: URL) { UserDefaults.standard.set(folder.path, forKey: rawValue) }
}

/// Single-letter shortcuts such as D or G would otherwise take letters typed into a text field.
@MainActor enum TypingGuard {
    private static var monitor: Any?
    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection([.command, .control]).isEmpty,
                  let window = event.window, let editor = window.firstResponder as? NSTextView, editor.isEditable else { return event }
            if event.keyCode == 53, !editor.hasMarkedText() { window.makeFirstResponder(nil) }
            else { editor.keyDown(with: event) }
            return nil
        }
    }
}
