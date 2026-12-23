import SwiftUI
import SwiftData
import AppKit
import ImageIO
import UniformTypeIdentifiers
import Catalog
import ImportKit
import Core
import Imaging
import ExportKit
import Analysis
import SonyAFKit
import SonyAFVision
import SmartCull

@MainActor private enum DebugLog {
    private static let actionsKey = "RawFlow.debug.recentActions.v1"
    private static let errorKey = "RawFlow.debug.lastError.v1"
    static var lastError = UserDefaults.standard.string(forKey: errorKey) ?? "None recorded" {
        didSet { UserDefaults.standard.set(lastError, forKey: errorKey) }
    }
    private static var recent: [[String: String]] = (UserDefaults.standard.array(forKey: actionsKey) as? [[String: String]]) ?? []
    static func record(_ message: String, key: String? = nil) {
        let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let entry = ["key": key ?? UUID().uuidString, "message": "\(formatter.string(from: Date()))  \(message)"]
        if let key, recent.last?["key"] == key { recent[recent.count - 1] = entry }
        else { recent.append(entry) }
        if recent.count > 40 { recent.removeFirst(recent.count - 40) }
        UserDefaults.standard.set(recent, forKey: actionsKey)
    }
    static var report: String { recent.isEmpty ? "No actions recorded" : recent.compactMap { $0["message"] }.joined(separator: "\n") }
}

public enum RawFlowMenuAction {
    public static let importFolder = Notification.Name("RawFlow.menu.import")
    public static let exportSelected = Notification.Name("RawFlow.menu.export")
    public static let library = Notification.Name("RawFlow.menu.library")
    public static let develop = Notification.Name("RawFlow.menu.develop")
    public static let copyDebug = Notification.Name("RawFlow.menu.copyDebug")
    public static let zoomIn = Notification.Name("RawFlow.menu.zoomIn")
    public static let zoomOut = Notification.Name("RawFlow.menu.zoomOut")
    public static let zoomFit = Notification.Name("RawFlow.menu.zoomFit")
    public static let zoomActual = Notification.Name("RawFlow.menu.zoomActual")
}

private func needsPhotoReview(_ asset: CatalogAsset) -> Bool {
    if asset.flag == PickFlag.rejected.rawValue { return true }
    guard asset.cullReviewed != true else { return false }
    let reasons = asset.cullReasons ?? ""
    return reasons.contains("Possibly soft") || reasons.contains("Preview unavailable")
}

private struct ProblemPhotoAppearance: ViewModifier {
    let flagged: Bool
    func body(content: Content) -> some View {
        content
            .saturation(flagged ? 0 : 1)
            .opacity(flagged ? 0.5 : 1)
            .overlay {
                if flagged {
                    GeometryReader { proxy in
                        Path { path in
                            path.move(to: .zero); path.addLine(to: CGPoint(x: proxy.size.width, y: proxy.size.height))
                            path.move(to: CGPoint(x: proxy.size.width, y: 0)); path.addLine(to: CGPoint(x: 0, y: proxy.size.height))
                        }.stroke(Color.gray.opacity(0.85), lineWidth: 2)
                    }.allowsHitTesting(false)
                }
            }
    }
}

public struct ContentView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \CatalogAsset.importedAt, order: .reverse) private var assets: [CatalogAsset]
    @State private var candidates: [ImportCandidate] = []
    @State private var importHistory: [ImportHistoryRecord] = []
    @State private var todayOnly = false
    @State private var onlyNew = true
    @State private var selected: Set<URL> = []
    @State private var source: URL?
    @State private var destination: URL?
    @AppStorage("RawFlow.import.copyFiles") private var copyFiles = true
    @State private var busy = false
    @State private var status = "Choose a folder to find photos and videos."
    @State private var errorMessage: String?
    @State private var showImporter = false
    @State private var preview: PreviewItem?
    @State private var developAsset: CatalogAsset?
    @State private var libraryStatus = ""
    @State private var selectedAssetID: UUID?
    @State private var libraryFilter = "All"
    @State private var searchText = ""
    @AppStorage("RawFlow.library.thumbnailSize") private var thumbnailSize: Double = 160
    @State private var exportStatus = ""
    @AppStorage("RawFlow.export.quality") private var exportQuality: Double = 0.85
    @AppStorage("RawFlow.export.longEdge") private var exportLongEdge = 2560
    @AppStorage("RawFlow.export.keepMetadata") private var keepMetadata = true
    @State private var showExportSettings = false
    @State private var exportReviewSession: ExportReviewSession?
    @State private var exportReviewError: String?
    @AppStorage("RawFlow.export.replaceExisting") private var replaceExisting = true
    @State private var debugCopied = false
    @State private var analysisRunning = false
    @State private var cancelAnalysis = false

    private var visibleAssets: [CatalogAsset] {
        assets.filter { asset in
            let matchesSearch = searchText.isEmpty || asset.filename.localizedCaseInsensitiveContains(searchText)
            let matchesFilter = libraryFilter == "All" || (libraryFilter == "Picked" && asset.flag == PickFlag.picked.rawValue) || (libraryFilter == "Rejected" && asset.flag == PickFlag.rejected.rawValue) || (libraryFilter == "Rated" && asset.rating > 0) || (libraryFilter == "For Export" && asset.exportSelected == true) || (libraryFilter == "Needs Review" && !(asset.cullReasons ?? "").isEmpty && asset.cullReviewed != true) || (libraryFilter == "Undeveloped RAW" && asset.isUndevelopedRAW) || (libraryFilter.hasSuffix("+ stars") && asset.rating >= (Int(libraryFilter.prefix(1)) ?? 0))
            return matchesSearch && matchesFilter
        }.sorted { left, right in
            switch (left.captureDate, right.captureDate) {
            case let (a?, b?) where a != b: return a < b
            case (nil, _?): return false
            case (_?, nil): return true
            default: return left.filename.localizedStandardCompare(right.filename) == .orderedAscending
            }
        }
    }
    private var selectedAsset: CatalogAsset? { assets.first { $0.id == selectedAssetID } }

    public init() {}

    public var body: some View {
        Group {
        if let asset = developAsset {
            DevelopView(initialAsset: asset, assets: visibleAssets, catalogAssets: assets) { developAsset = nil }
        } else {
        NavigationSplitView {
            List {
                Button { showImporter = false } label: { Label("Library", systemImage: "photo.on.rectangle") }.disabled(busy)
                Button { chooseSource() } label: { Label("Import folder…", systemImage: "square.and.arrow.down") }
                    .disabled(busy)
            }.navigationTitle("RawFlow").frame(minWidth: 180)
        } detail: {
            Group {
                if showImporter { importView }
                else if assets.isEmpty {
                    ContentUnavailableView("Your library is empty", systemImage: "photo.stack", description: Text("Choose Import folder to add photos and videos."))
                } else {
                    libraryView
                }
            }
            .toolbar {
                ToolbarItem { Button("Import…", systemImage: "square.and.arrow.down") { chooseSource() }.disabled(busy) }
            }
        }
        }
        }
        .frame(minWidth: 850, minHeight: 650)
        .preferredColorScheme(.dark)
        .onReceive(NotificationCenter.default.publisher(for: RawFlowMenuAction.importFolder)) { _ in if !busy && developAsset == nil { chooseSource() } }
        .onReceive(NotificationCenter.default.publisher(for: RawFlowMenuAction.exportSelected)) { _ in if !busy && developAsset == nil && assets.contains(where: { $0.exportSelected == true }) { exportSelected() } }
        .onReceive(NotificationCenter.default.publisher(for: RawFlowMenuAction.library)) { _ in if !busy && developAsset == nil { showImporter = false } }
        .onReceive(NotificationCenter.default.publisher(for: RawFlowMenuAction.develop)) { _ in if !busy, developAsset == nil, !showImporter, let asset = selectedAsset { developAsset = asset } }
        .onReceive(NotificationCenter.default.publisher(for: RawFlowMenuAction.copyDebug)) { _ in copyDebugInfo() }
        .onChange(of: errorMessage) { _, value in if let value { DebugLog.lastError = value; DebugLog.record("Error: \(value)") } }
        .onChange(of: libraryFilter) { _, value in DebugLog.record("Library filter: \(value)") }
        .alert("Debug info copied", isPresented: $debugCopied) { Button("OK") {} } message: { Text("Recent actions are stored on this Mac. The report may contain file names and paths; review it before sharing.") }
        .sheet(item: $exportReviewSession) { session in
            ExportReviewView(assets: session.assets, longEdge: exportLongEdge, quality: exportQuality, error: $exportReviewError, onCancel: {
                DebugLog.record("Cancelled export review")
                exportReviewSession = nil
            }, onContinue: { selection in beginExport(reviewItems: session.ids, selectedIDs: selection) })
        }
        .sheet(item: $preview) { item in
            LargePreview(item: item, onDevelop: item.assetID.flatMap { id in
                guard let asset = assets.first(where: { $0.id == id }) else { return nil }
                return { DebugLog.record("Opened Develop from preview: \(asset.filename)"); preview = nil; developAsset = asset }
            })
        }
        .alert("RawFlow", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private var libraryView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Filter", selection: $libraryFilter) {
                    ForEach(["All", "Needs Review", "Undeveloped RAW", "Picked", "Rejected", "Rated", "For Export", "3+ stars", "4+ stars", "5+ stars"], id: \.self) { Text($0) }
                }.frame(width: 150)
                TextField("Search filenames", text: $searchText).textFieldStyle(.roundedBorder).frame(maxWidth: 250)
                Spacer()
                Text("\(visibleAssets.count) photos · \(assets.filter { $0.exportSelected == true }.count) selected for export · \(assets.filter { $0.processed == true }.count) processed").foregroundStyle(.secondary)
                Image(systemName: "square.grid.2x2")
                Slider(value: $thumbnailSize, in: 120...260).frame(width: 120).accessibilityLabel("Thumbnail size")
            }
            HStack {
                Button("Analyze photos") { analyzePhotos() }.disabled(busy)
                Button("Review suggestions (\(assets.filter { !($0.cullReasons ?? "").isEmpty && $0.cullReviewed != true }.count))") { libraryFilter = "Needs Review" }
                if analysisRunning { Button("Stop analysis") { cancelAnalysis = true } }
                if libraryFilter == "Undeveloped RAW" {
                    Button("Move visible RAWs to Trash…") { trashUndevelopedRaw(visibleAssets) }.disabled(busy || visibleAssets.isEmpty)
                }
                Spacer()
            }
            HStack {
                Button("Select visible for export") { markVisibleForExport() }.disabled(busy || visibleAssets.isEmpty)
                Button("Clear export selection") { clearExportSelection() }.disabled(busy || !assets.contains { $0.exportSelected == true })
                Spacer()
                Button("Export settings…", systemImage: "slider.horizontal.3") { showExportSettings.toggle() }
                    .disabled(busy)
                    .popover(isPresented: $showExportSettings) {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("JPEG export").font(.headline)
                            HStack {
                                Text("Quality")
                                Slider(value: $exportQuality, in: 0.5...1).frame(width: 130).accessibilityLabel("JPEG quality")
                                Text("\(Int(exportQuality * 100))%").monospacedDigit()
                            }
                            Picker("Long edge", selection: $exportLongEdge) {
                                Text("Original size").tag(0)
                                Text("4096 px").tag(4096)
                                Text("2560 px").tag(2560)
                                Text("2048 px").tag(2048)
                                Text("1600 px").tag(1600)
                            }
                            Toggle("Keep camera and capture metadata", isOn: $keepMetadata)
                            Text("GPS is excluded. Other metadata, including location text, may remain.").font(.caption).foregroundStyle(.secondary)
                            Text("Matching JPEG exports are replaced after confirmation. Original files are protected.").font(.caption).foregroundStyle(.secondary)
                        }.padding().frame(width: 330)
                    }
                Button("Export \(assets.filter { $0.exportSelected == true }.count) selected…") { exportSelected() }
                    .disabled(busy || !assets.contains { $0.exportSelected == true })
            }
            if !exportStatus.isEmpty { HStack { if busy { ProgressView().controlSize(.small) }; Text(exportStatus).foregroundStyle(.secondary).lineLimit(2) } }
            else if !libraryStatus.isEmpty { Text(libraryStatus).foregroundStyle(.secondary).lineLimit(1) }
            HStack(spacing: 0) {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: thumbnailSize), spacing: 10)], spacing: 10) {
                        ForEach(visibleAssets) { asset in
                            VStack(alignment: .leading, spacing: 4) {
                                Thumbnail(url: asset.sourceURL, source: nil, bookmark: asset.bookmark)
                                    .modifier(ProblemPhotoAppearance(flagged: needsPhotoReview(asset)))
                                    .contentShape(Rectangle())
                                    .gesture(
                                        TapGesture(count: 2).onEnded { openPreview(asset) }
                                            .exclusively(before: TapGesture().onEnded { selectedAssetID = asset.id })
                                    )
                                Toggle(isOn: Binding(get: { asset.exportSelected == true }, set: { value in
                                    asset.exportSelected = value
                                    DebugLog.record("Library export selection: \(value ? "selected" : "unselected") \(asset.filename)")
                                    saveLibraryChange()
                                })) { Text(asset.filename).lineLimit(1) }
                                .help("Select this photo for export")
                                if asset.processed == true { Label("Processed", systemImage: "sparkles").font(.caption).foregroundStyle(.mint) }
                                if let reasons = asset.cullReasons, !reasons.isEmpty, asset.cullReviewed != true {
                                    Text(reasons.replacingOccurrences(of: "|", with: " · ")).font(.caption).foregroundStyle(.orange).lineLimit(2)
                                }
                                HStack {
                                    Text(String(repeating: "★", count: max(0, min(5, asset.rating)))).foregroundStyle(.yellow)
                                    Spacer()
                                    if asset.flag == PickFlag.picked.rawValue { Image(systemName: "flag.fill").foregroundStyle(.green) }
                                    if asset.flag == PickFlag.rejected.rawValue { Image(systemName: "xmark.circle.fill").foregroundStyle(.red) }
                                }.frame(height: 16)
                            }.padding(6)
                                .background(selectedAssetID == asset.id ? Color.accentColor.opacity(0.4) : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                                .accessibilityElement(children: .combine)
                        }
                    }
                }
                if let asset = selectedAsset {
                    Divider().padding(.horizontal, 12)
                    VStack(alignment: .leading, spacing: 14) {
                        Text(asset.filename).font(.headline).lineLimit(3)
                        Button("Open photo") { openPreview(asset) }.keyboardShortcut("e", modifiers: [])
                        Button("Develop") { DebugLog.record("Opened Develop: \(asset.filename)"); developAsset = asset }.keyboardShortcut("d", modifiers: [])
                        if asset.isUndevelopedRAW {
                            Button("Move this RAW to Trash…") { trashUndevelopedRaw([asset]) }.disabled(busy)
                        }
                        if let reasons = asset.cullReasons, !reasons.isEmpty, asset.cullReviewed != true {
                            Text("Suggested for review").font(.headline)
                            Text(reasons.replacingOccurrences(of: "|", with: " · ")).foregroundStyle(.orange)
                            HStack {
                                Button("Keep") { review(asset, flag: .picked) }
                                Button("Reject") { review(asset, flag: .rejected) }
                            }
                            Text("Suggestions are estimates; review the photo before deciding.").font(.caption).foregroundStyle(.secondary)
                        }
                        Text("Rating").font(.headline)
                        HStack(spacing: 3) {
                            ForEach(1...5, id: \.self) { rating in
                                Button { setRating(rating) } label: { Image(systemName: rating <= asset.rating ? "star.fill" : "star") }
                                    .buttonStyle(.plain).foregroundStyle(.yellow)
                                    .keyboardShortcut(KeyEquivalent(Character(String(rating))), modifiers: [])
                                    .accessibilityLabel("Rate \(rating) stars")
                            }
                            Button("Clear") { setRating(0) }.keyboardShortcut("0", modifiers: [])
                        }
                        Toggle("Select for export", isOn: Binding(get: { asset.exportSelected == true }, set: { asset.exportSelected = $0; DebugLog.record("Library export selection: \($0 ? "selected" : "unselected") \(asset.filename)"); saveLibraryChange() }))
                        Text("Flag").font(.headline)
                        HStack {
                            Button("Pick") { setFlag(.picked) }.keyboardShortcut("p", modifiers: [])
                            Button("Reject") { setFlag(.rejected) }.keyboardShortcut("x", modifiers: [])
                            Button("Clear") { setFlag(.unflagged) }.keyboardShortcut("u", modifiers: [])
                        }
                        Text("P pick · X reject · U clear · 1–5 rate").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                    }.frame(width: 220).padding(.top, 4)
                }
            }
        }.padding().navigationTitle("Library")
    }

    private func resolvedURL(for asset: CatalogAsset) -> URL {
        var stale = false
        return asset.bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) } ?? asset.sourceURL
    }

    @MainActor private func trashUndevelopedRaw(_ selection: [CatalogAsset]) {
        let items = selection.filter { $0.isUndevelopedRAW }
        guard !items.isEmpty else { return }
        var totalBytes: Int64 = 0
        var unknownSizes = 0
        for asset in items {
            let url = resolvedURL(for: asset)
            let access = url.startAccessingSecurityScopedResource()
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize { totalBytes += Int64(size) }
            else { unknownSizes += 1 }
            if access { url.stopAccessingSecurityScopedResource() }
        }
        let sizeText = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Move \(items.count) undeveloped RAW files to Trash?"
        alert.informativeText = "Approximate size: \(sizeText)\(unknownSizes > 0 ? " (\(unknownSizes) sizes unavailable)" : ""). This moves the actual files, including files referenced on external drives or cards, to the macOS Trash. Files with saved Develop adjustments are excluded. Restore files using Finder’s Trash."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        busy = true
        Task {
            var moved = 0
            var errors: [String] = []
            defer { busy = false }
            for item in items {
                guard item.isUndevelopedRAW else { continue }
                let url = resolvedURL(for: item)
                let normalized = url.standardizedFileURL.resolvingSymlinksInPath()
                if assets.contains(where: { $0.id != item.id && resolvedURL(for: $0).standardizedFileURL.resolvingSymlinksInPath() == normalized }) {
                    errors.append("\(item.filename): another catalog entry references this file.")
                    continue
                }
                let access = url.startAccessingSecurityScopedResource()
                do {
                    try await recycleRawFile(url)
                    if access { url.stopAccessingSecurityScopedResource() }
                    context.delete(item)
                    do { try context.save() }
                    catch {
                        context.rollback()
                        errors.append("\(url.lastPathComponent) was moved to Trash, but the catalog could not be updated. Restore it in Finder’s Trash: \(error.localizedDescription)")
                        break
                    }
                    moved += 1
                } catch {
                    if access { url.stopAccessingSecurityScopedResource() }
                    errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            selectedAssetID = nil
            exportStatus = "Moved \(moved) RAW files to Trash."
            if !errors.isEmpty { errorMessage = errors.joined(separator: "\n") }
        }
    }

    private func review(_ asset: CatalogAsset, flag: PickFlag) {
        asset.flag = flag.rawValue
        asset.cullReviewed = true
        saveLibraryChange()
    }

    @MainActor private func analyzePhotos() {
        let items = assets.filter { $0.mediaKind != MediaKind.video.rawValue }
        guard !items.isEmpty else { errorMessage = "There are no photos to analyze."; return }
        busy = true; analysisRunning = true; cancelAnalysis = false
        Task {
            var failures = 0, processed = 0
            defer { busy = false; analysisRunning = false }
            for asset in items {
                if cancelAnalysis { break }
                exportStatus = "Analyzing \(processed + failures + 1) of \(items.count): \(asset.filename)"
                let url = asset.sourceURL, bookmark = asset.bookmark
                do {
                    let result = try await Task.detached(priority: .utility) { try CullAnalyzer.analyze(url: url, bookmark: bookmark) }.value
                    let reasons = result.tags.joined(separator: "|")
                    if asset.cullReasons != reasons { asset.cullReviewed = false }
                    asset.cullReasons = reasons
                    try context.save()
                    processed += 1
                } catch {
                    context.rollback()
                    failures += 1
                    DebugLog.lastError = "Analysis of \(url.lastPathComponent): \(error.localizedDescription)"
                }
            }
            let flagged = assets.filter { !($0.cullReasons ?? "").isEmpty && $0.cullReviewed != true }.count
            exportStatus = "\(cancelAnalysis ? "Stopped." : "Analysis complete.") Analyzed \(processed); \(flagged) need review; \(failures) could not be analyzed."
            if failures > 0 { errorMessage = "\(failures) photo(s) could not be analyzed. Check that the files and drives are available. See Help → Copy Debug Info for the most recent error." }
        }
    }

    @MainActor private func copyDebugInfo() {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "0.1.0 (development)"
        let build = info["CFBundleVersion"] as? String ?? "local"
        let revision = info["RawFlowBuildRevision"] as? String ?? "not recorded"
        let executable = Bundle.main.executableURL?.path ?? "unknown"
        let report = """
        RawFlow diagnostic report
        App version: \(version) (build \(build))
        Source revision: \(revision)
        Executable: \(executable)
        macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)
        Architecture: \(architectureName())
        CPU cores: \(ProcessInfo.processInfo.activeProcessorCount)
        Memory: \(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) GiB
        Catalog items: \(assets.count)
        Selected for export: \(assets.filter { $0.exportSelected == true }.count)
        Operation active: \(busy)
        Most recent error (may contain filenames and paths):
        \(DebugLog.lastError)
        Recent actions (stored on this Mac; may include filenames):
        \(DebugLog.report)
        """
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(report, forType: .string) { debugCopied = true }
        else { errorMessage = "Could not copy debug information to the clipboard." }
    }
    private func architectureName() -> String {
        #if arch(arm64)
        return "Apple silicon (arm64)"
        #elseif arch(x86_64)
        return "Intel (x86_64)"
        #else
        return "Unknown"
        #endif
    }

    private func markVisibleForExport() {
        for asset in visibleAssets { asset.exportSelected = true }
        DebugLog.record("Selected \(visibleAssets.count) visible photo(s) for export")
        saveLibraryChange()
    }
    private func clearExportSelection() {
        for asset in assets where asset.exportSelected == true { asset.exportSelected = false }
        DebugLog.record("Cleared export selection")
        saveLibraryChange()
    }
    @MainActor private func exportSelected() {
        let chosen = assets.filter { $0.exportSelected == true }
        guard !chosen.isEmpty else { return }
        DebugLog.record("Opened export review with \(chosen.count) selected")
        exportReviewError = nil
        exportReviewSession = ExportReviewSession(assets: chosen)
    }

    @MainActor private func beginExport(reviewItems: Set<UUID>, selectedIDs: Set<UUID>) {
        DebugLog.record("Continued export review with \(selectedIDs.count) selected")
        let chosen = assets.filter { reviewItems.contains($0.id) && selectedIDs.contains($0.id) }
        guard !chosen.isEmpty else { return }
        let names = chosen.map { asset in
            let base = JPEGExporter.dateFilename(asset.captureDate ?? asset.importedAt)
            return String(base.dropLast(4)) + "-\(asset.id.uuidString).jpg"
        }
        let panel = NSOpenPanel()
        panel.message = replaceExisting ? "Choose a folder for exported JPEGs. Existing JPEGs may be replaced after confirmation." : "Choose a folder for exported JPEGs. Existing files will not be replaced."
        panel.prompt = "Export to This Folder"
        panel.directoryURL = destination
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        let originals: [URL] = assets.map { asset in
            var stale = false
            return asset.bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) } ?? asset.sourceURL
        }
        let replace = replaceExisting
        if replace {
            let alert = NSAlert()
            alert.messageText = "Replace existing JPEGs?"
            alert.informativeText = "Existing JPEGs with matching names in the chosen folder will be replaced. RawFlow will not replace catalog originals."
            alert.addButton(withTitle: "Replace Existing JPEGs")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let items: [ExportItem]
        do { items = try chosen.map { ExportItem(sourceURL: $0.sourceURL, bookmark: $0.bookmark, recipe: try $0.recipe()) } }
        catch { exportReviewError = "Could not read saved edits: \(error.localizedDescription)"; return }
        for asset in assets where reviewItems.contains(asset.id) {
            asset.exportSelected = selectedIDs.contains(asset.id)
        }
        do { try context.save() }
        catch { context.rollback(); exportReviewError = "Could not save export selection: \(error.localizedDescription)"; return }
        exportReviewSession = nil
        DebugLog.record("Started export of \(items.count) photo(s)")
        let quality = exportQuality
        let maxDimension: Int? = exportLongEdge == 0 ? nil : exportLongEdge
        let preserveMetadata = keepMetadata
        busy = true
        Task {
            let access = directory.startAccessingSecurityScopedResource()
            defer { if access { directory.stopAccessingSecurityScopedResource() }; busy = false }
            var failures: [String] = []
            var completed = 0
            for (index, item) in items.enumerated() {
                exportStatus = "Exporting \(index + 1) of \(items.count): \(item.sourceURL.lastPathComponent)"
                do {
                    let output = directory.appendingPathComponent(names[index])
                    _ = try await Task.detached(priority: .utility) { try JPEGExporter.export(item, destination: output, quality: quality, maximumDimension: maxDimension, keepMetadata: preserveMetadata, replaceExisting: replace, protectedOriginals: originals) }.value
                    completed += 1
                } catch { failures.append("\(item.sourceURL.lastPathComponent): \(error.localizedDescription)") }
            }
            exportStatus = "Exported \(completed) of \(items.count) JPEGs to \(directory.path)."
            DebugLog.record("Export finished: \(completed) succeeded, \(failures.count) failed")
            if !failures.isEmpty { errorMessage = "\(failures.count) file(s) could not be exported:\n" + failures.joined(separator: "\n") }
        }
    }

    private func openPreview(_ asset: CatalogAsset) {
        DebugLog.record("Opened preview: \(asset.filename)")
        preview = PreviewItem(url: asset.sourceURL, scope: nil, bookmark: asset.bookmark, assetID: asset.id)
    }
    private func setRating(_ rating: Int) {
        guard let asset = selectedAsset else { return }
        asset.rating = rating
        DebugLog.record("Rated \(asset.filename): \(rating) stars")
        saveLibraryChange()
    }
    private func setFlag(_ flag: PickFlag) {
        guard let asset = selectedAsset else { return }
        asset.flag = flag.rawValue
        DebugLog.record("Flagged \(asset.filename): \(flag.rawValue)")
        saveLibraryChange()
    }
    private func saveLibraryChange() {
        do { try context.save() }
        catch { context.rollback(); errorMessage = "Could not save library changes: \(error.localizedDescription)" }
    }

    private func importedLocation(_ item: ImportCandidate) -> String? {
        if let hash = item.fingerprint {
            if let record = importHistory.first(where: { $0.fingerprint == hash }) { return record.locations.first }
            // A matching legacy signature is only a cautious fallback when the old
            // original could not be hashed; never hide two different hashed files.
            if let legacy = assets.first(where: { $0.importIdentity == item.identity }),
               !importHistory.contains(where: { $0.locations.contains(legacy.sourceURL.standardizedFileURL.path) }) { return legacy.sourceURL.path }
            return nil
        }
        return assets.first(where: { $0.importIdentity == item.identity })?.sourceURL.path
    }
    private var filteredCandidates: [ImportCandidate] {
        candidates.filter { item in
            (!todayOnly || item.captureDate.map { Calendar.current.isDateInToday($0) } == true) && (!onlyNew || importedLocation(item) == nil)
        }
    }
    private func selectFilteredCandidates() {
        selected = Set(filteredCandidates.filter { $0.fingerprint != nil }.map(\.url))
    }
    private var importView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(source?.lastPathComponent ?? "Import").font(.title2)
                Spacer()
                Text("\(selected.count) selected for import · \(assets.filter { $0.processed == true }.count) processed in library").foregroundStyle(.secondary)
                Button("Select visible") { selected = Set(filteredCandidates.map(\.url)) }.disabled(busy)
                Button("Select none") { selected.removeAll() }.disabled(busy)
                Button("Move selected RAWs to Trash…") { trashSelectedImportRAWs() }
                    .disabled(busy || !candidates.contains { selected.contains($0.url) && $0.kind == .raw })
                Button("Library") { showImporter = false }.disabled(busy)
            }
            HStack {
                Toggle("Today's photos", isOn: $todayOnly).disabled(busy)
                Toggle("Only new photos", isOn: $onlyNew).disabled(busy)
                Spacer()
            }
            .onChange(of: todayOnly) { _, _ in selectFilteredCandidates() }
            .onChange(of: onlyNew) { _, _ in selectFilteredCandidates() }
            HStack {
                Toggle("Copy files", isOn: $copyFiles).disabled(busy)
                if copyFiles {
                    Button(destination?.path ?? "Choose destination…") { chooseDestination() }.disabled(busy)
                        .lineLimit(1)
                }
                Spacer()
                Button("Import \(selected.count) selected") { startImport() }
                    .disabled(busy || selected.isEmpty || (copyFiles && destination == nil))
            }
            if todayOnly { Text("Uses capture date; files without it use their modification date.").font(.caption).foregroundStyle(.secondary) }
            if copyFiles { Text("RAW files go in RAW; other files go in Other Originals inside the chosen folder.").font(.caption).foregroundStyle(.secondary) }
            HStack { if busy { ProgressView().controlSize(.small) }; Text(status).foregroundStyle(.secondary) }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
                    ForEach(filteredCandidates.sorted { left, right in
                        switch (left.captureDate, right.captureDate) {
                        case let (a?, b?) where a != b: return a < b
                        case (nil, _?): return false
                        case (_?, nil): return true
                        default: return left.url.lastPathComponent.localizedStandardCompare(right.url.lastPathComponent) == .orderedAscending
                        }
                    }) { item in
                        let existing = assets.first { $0.importIdentity == item.identity }
                        let location = importedLocation(item)
                        VStack(alignment: .leading) {
                            HStack {
                                if existing?.processed == true { Label("Processed", systemImage: "sparkles").foregroundStyle(.mint) }
                                if let location { Text("Imported").foregroundStyle(.secondary).help("Previously stored at: \(location)") }
                                if item.fingerprint == nil { Text("Could not verify").foregroundStyle(.orange) }
                            }.font(.caption)
                            if let location { Text(location).font(.caption2).foregroundStyle(.secondary).lineLimit(2).help(location) }
                            Thumbnail(url: item.url, source: source, bookmark: nil)
                                .modifier(ProblemPhotoAppearance(flagged: existing.map { needsPhotoReview($0) } ?? false))
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) { preview = PreviewItem(url: item.url, scope: source, bookmark: nil, assetID: nil) }
                            Toggle(item.url.lastPathComponent, isOn: Binding(get: { selected.contains(item.url) }, set: { value in
                                if value { selected.insert(item.url) } else { selected.remove(item.url) }
                            })).toggleStyle(.checkbox).disabled(busy).lineLimit(2)
                        }.padding(6).background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
        }.padding().navigationTitle("Import")
    }

    @MainActor private func trashSelectedImportRAWs() {
        guard let source else { return }
        let items = candidates.filter { selected.contains($0.url) && $0.kind == .raw }
        guard !items.isEmpty else { return }
        let alert = NSAlert(); alert.alertStyle = .warning
        alert.messageText = "Move \(items.count) selected RAW files to Trash?"
        alert.informativeText = "This moves the actual files from \(source.path), which may be a camera card. It does not delete JPEGs. Files referenced by the catalog will be skipped. Restore moved files from Finder’s Trash while the volume is available.\n\n" + items.prefix(5).map { $0.url.lastPathComponent }.joined(separator: "\n") + (items.count > 5 ? "\n…and \(items.count - 5) more" : "")
        alert.addButton(withTitle: "Move RAWs to Trash"); alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        busy = true
        Task {
            let access = source.startAccessingSecurityScopedResource()
            defer { if access { source.stopAccessingSecurityScopedResource() }; busy = false }
            var moved = 0, errors: [String] = []
            let protected = Set(assets.map { resolvedURL(for: $0).standardizedFileURL.resolvingSymlinksInPath().path })
            for item in items {
                if protected.contains(item.url.standardizedFileURL.resolvingSymlinksInPath().path) {
                    errors.append("\(item.url.lastPathComponent): referenced by the catalog; use the library or Develop Trash action."); continue
                }
                do {
                    try await recycleRawFile(item.url)
                    candidates.removeAll { $0.url == item.url }; selected.remove(item.url); moved += 1
                } catch { errors.append("\(item.url.lastPathComponent): \(error.localizedDescription)") }
            }
            status = "Moved \(moved) RAW files to Trash."
            if !errors.isEmpty { errorMessage = errors.joined(separator: "\n") }
        }
    }

    @MainActor private func chooseSource() {
        DebugLog.record("Opened import folder chooser")
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        DebugLog.record("Selected import folder: \(url.lastPathComponent)")
        source = url; showImporter = true; candidates = []; selected = []; busy = true; status = "Scanning…"
        Task {
            do {
                let snapshots = assets.map { (url: $0.sourceURL, bookmark: $0.bookmark) }
                let scan = try await Task.detached(priority: .userInitiated) {
                    let store = try ImportHistoryStore.applicationDefault()
                    var existing = try store.load()
                    var knownPaths = Set(existing.flatMap(\.locations))
                    var additions: [ImportHistoryRecord] = []
                    var unavailable = 0
                    for snapshot in snapshots where !knownPaths.contains(snapshot.url.standardizedFileURL.path) {
                        var stale = false
                        let file = snapshot.bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) } ?? snapshot.url
                        let access = file.startAccessingSecurityScopedResource()
                        if let hash = try? MediaImporter.contentFingerprint(file) {
                            additions.append(ImportHistoryRecord(fingerprint: hash, locations: [snapshot.url.standardizedFileURL.path])); knownPaths.insert(snapshot.url.standardizedFileURL.path)
                        } else { unavailable += 1 }
                        if access { file.stopAccessingSecurityScopedResource() }
                    }
                    if !additions.isEmpty { try store.merge(additions); existing = try store.load() }
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    return (try MediaImporter.scan(url), existing, unavailable)
                }.value
                candidates = scan.0; importHistory = scan.1
                selectFilteredCandidates()
                let unknown = scan.0.filter { $0.fingerprint == nil }.count
                status = "Found \(scan.0.count) files; \(filteredCandidates.count) match filters. \(unknown) could not be verified; \(scan.2) existing originals unavailable for history."
            } catch { errorMessage = error.localizedDescription; status = "Scan failed." }
            busy = false
        }
    }

    @MainActor private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.prompt = "Import here"
        panel.message = "Choose where RawFlow should create the RAW and Other Originals folders."
        if panel.runModal() == .OK { destination = panel.url }
    }

    private enum MatchingImportDecision { case replace, skip, cancel }
    @MainActor private func chooseMatchingImportAction(name: String, path: String) -> MatchingImportDecision {
        let alert = NSAlert()
        alert.messageText = "An identical file already exists"
        alert.informativeText = "\(name) is byte-for-byte identical to the file already at:\n\(path)\n\nChoose what to do for all identical conflicts in this import. Files with the same name but different contents are kept under a new numbered name."
        alert.addButton(withTitle: "Replace all identical")
        alert.addButton(withTitle: "Skip all identical")
        alert.addButton(withTitle: "Cancel import")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .replace
        case .alertSecondButtonReturn: return .skip
        default: return .cancel
        }
    }
    @MainActor private func startImport() {
        guard let source else { return }
        let items = candidates.filter { selected.contains($0.url) }
        DebugLog.record("Started import of \(items.count) file(s)")
        let copy = copyFiles; let destination = self.destination
        busy = true
        Task {
            let sourceAccess = source.startAccessingSecurityScopedResource()
            let destinationAccess = destination?.startAccessingSecurityScopedResource() ?? false
            defer {
                if sourceAccess { source.stopAccessingSecurityScopedResource() }
                if destinationAccess { destination?.stopAccessingSecurityScopedResource() }
                busy = false
            }
            var imported = 0, skipped = 0, renamed = 0
            var failures: [String] = []
            var matchingDecision: MatchingImportDecision?
            var cancelled = false
            do {
                var hashes = Set(importHistory.map(\.fingerprint))
                let historyStore = try ImportHistoryStore.applicationDefault()
                var catalogPaths = Set(assets.map { resolvedURL(for: $0).standardizedFileURL.resolvingSymlinksInPath().path })
                importLoop: for item in items {
                    do {
                        status = "Checking \(item.url.lastPathComponent)…"
                        let fingerprint = try await Task.detached(priority: .utility) { try MediaImporter.contentFingerprint(item.url) }.value
                        if let scanned = item.fingerprint, scanned != fingerprint { throw ImportError.sourceChanged }
                        if onlyNew && (hashes.contains(fingerprint) || importedLocation(item) != nil) {
                            skipped += 1; selected.remove(item.url); continue
                        }
                        status = "Importing \(imported + skipped + failures.count + 1) of \(items.count): \(item.url.lastPathComponent)"
                        let resultURL: URL
                        if copy, let destination {
                            let conflict = try await Task.detached(priority: .utility) {
                                try MediaImporter.inspectDestination(source: item.url, kind: item.kind, destination: destination, fingerprint: fingerprint)
                            }.value
                            let output: URL
                            let replace: Bool
                            var didRename = false
                            switch conflict {
                            case .sourceIsDestination:
                                // Never replace the input file with itself.
                                skipped += 1; selected.remove(item.url); continue importLoop
                            case .absent(let url): output = url; replace = false
                            case .different(let url):
                                output = try await Task.detached(priority: .utility) { try MediaImporter.availableDestination(for: url) }.value
                                replace = false; didRename = true
                            case .identical(let url):
                                if matchingDecision == nil { matchingDecision = chooseMatchingImportAction(name: item.url.lastPathComponent, path: url.path) }
                                switch matchingDecision! {
                                case .skip: skipped += 1; selected.remove(item.url); continue importLoop
                                case .cancel: cancelled = true; break importLoop
                                case .replace: output = url; replace = true
                                }
                            }
                            resultURL = try await Task.detached(priority: .utility) {
                                try MediaImporter.copyForImport(item.url, to: output, expectedFingerprint: fingerprint, replaceIdentical: replace)
                            }.value
                            if didRename { renamed += 1 }
                        } else { resultURL = item.url }
                        let path = resultURL.standardizedFileURL.resolvingSymlinksInPath().path
                        if !catalogPaths.contains(path) {
                            do {
                                let bookmark = try resultURL.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
                                let asset = try CatalogAsset(sourceURL: resultURL, mediaKind: item.kind, bookmark: bookmark, captureDate: item.captureDate)
                                asset.importIdentity = item.identity
                                context.insert(asset); try context.save(); catalogPaths.insert(path)
                            } catch {
                                context.rollback()
                                // Keep any verified copy if catalog insertion fails.
                                throw error
                            }
                        }
                        imported += 1; selected.remove(item.url)
                        try historyStore.record(fingerprint: fingerprint, location: resultURL)
                        hashes.insert(fingerprint)
                    } catch {
                        failures.append("\(item.url.lastPathComponent): \(error.localizedDescription)")
                    }
                }
                status = "\(cancelled ? "Stopped." : "Finished.") Imported \(imported), skipped \(skipped), renamed \(renamed), failed \(failures.count)."
                DebugLog.record("Import finished: \(imported) imported, \(skipped) skipped, \(failures.count) failed")
                libraryStatus = status
                if !failures.isEmpty { errorMessage = failures.joined(separator: "\n") }
                if !cancelled && failures.isEmpty { showImporter = false }
            } catch { status = "Stopped after importing \(imported) files."; errorMessage = error.localizedDescription }
        }
    }
}

@MainActor private func recycleRawFile(_ url: URL) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        NSWorkspace.shared.recycle([url]) { results, error in
            if let error { continuation.resume(throwing: error) }
            else if results[url] != nil { continuation.resume() }
            else { continuation.resume(throwing: CocoaError(.fileWriteUnknown)) }
        }
    }
}

private struct ExportReviewSession: Identifiable {
    let id = UUID()
    let assets: [CatalogAsset]
    var ids: Set<UUID> { Set(assets.map(\.id)) }
}

private struct ExportReviewView: View {
    let assets: [CatalogAsset]
    let longEdge: Int
    let quality: Double
    @Binding var error: String?
    let onCancel: () -> Void
    let onContinue: (Set<UUID>) -> Void
    @State private var selection: Set<UUID>

    init(assets: [CatalogAsset], longEdge: Int, quality: Double, error: Binding<String?>, onCancel: @escaping () -> Void, onContinue: @escaping (Set<UUID>) -> Void) {
        self.assets = assets; self.longEdge = longEdge; self.quality = quality
        self._error = error; self.onCancel = onCancel; self.onContinue = onContinue
        self._selection = State(initialValue: Set(assets.map(\.id)))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading) {
                    Text("Review export").font(.title2.bold())
                    Text("Choose which photos to export as JPEGs.").foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(selection.count) selected").monospacedDigit()
            }
            HStack {
                Button("Select all") { selection = Set(assets.map(\.id)); DebugLog.record("Export review: selected all") }
                Button("Select none") { selection.removeAll(); DebugLog.record("Export review: selected none") }
                Spacer()
                Text("\(longEdge == 0 ? "Original size" : "\(longEdge) px long edge") · \(Int(quality * 100))% quality").font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 12)], spacing: 12) {
                    ForEach(assets) { asset in
                        VStack(alignment: .leading, spacing: 5) {
                            Thumbnail(url: asset.sourceURL, source: nil, bookmark: asset.bookmark)
                            Toggle(asset.filename, isOn: Binding(get: { selection.contains(asset.id) }, set: { value in
                                if value { selection.insert(asset.id) } else { selection.remove(asset.id) }
                                DebugLog.record("Export review: \(value ? "selected" : "unselected") \(asset.filename)")
                            })).lineLimit(2)
                        }.padding(6).background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            Divider()
            HStack {
                Text("Unchecked photos leave the export selection when you continue.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Choose Folder…") { onContinue(selection) }.keyboardShortcut(.defaultAction).disabled(selection.isEmpty)
            }
        }.padding().frame(minWidth: 720, minHeight: 520)
        .alert("Cannot export", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }
}

private struct Thumbnail: View {
    let url: URL
    let source: URL?
    let bookmark: Data?
    @State private var image: NSImage?
    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFit() }
            else { Image(systemName: "photo").resizable().scaledToFit().padding(32).foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity).frame(height: 105).task(id: url) {
            image = await Task.detached(priority: .utility) {
                loadPreview(url: url, scope: source, bookmark: bookmark, maxSize: 240)
            }.value
        }
    }
}


private struct PreviewItem: Identifiable {
    let id = UUID()
    let url: URL
    let scope: URL?
    let bookmark: Data?
    let assetID: UUID?
}

@MainActor private enum ViewerZoomMemory {
    static var scale: Double?
    static var center = AFPoint(x: 0.5, y: 0.5)
    static var wasFit = true
}
private struct PreviewAdjustment: Equatable {
    var quarterTurns = 0
    var straighten = 0.0
    var cropInset = 0.0
    var angle: Double { Double(quarterTurns) * .pi / 2 + straighten }
    var crop: AFRect { AFRect(x: cropInset, y: cropInset, width: 1-2*cropInset, height: 1-2*cropInset) }
}
private struct LargePreview: View {
    let item: PreviewItem
    let onDevelop: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: NSImage?
    @State private var loaded = false
    @State private var af: SonyAFResult?
    @State private var imageAnalysis: FocusImageAnalysis?
    @State private var showFocus = true
    @State private var fullImage: NSImage?
    @State private var sourceGeometry: PreviewSourceGeometry?
    @State private var fullLoading = false
    @State private var viewport: ViewportState?
    @State private var zoomTool = false
    @State private var viewerBackingScale = 1.0
    @AppStorage("RawFlow.viewer.resetZoomOnNextPhoto") private var resetZoomOnNextPhoto = false
    @State private var adjustment = PreviewAdjustment()
    @State private var adjustmentHistory: [PreviewAdjustment] = []
    @State private var focusDiagnostics: FocusDiagnostics?
    @State private var dismissedFocusReview = false
    @State private var loadGeneration = LoadGeneration()
    var body: some View {
        VStack {
            HStack { Text(item.url.lastPathComponent).lineLimit(1); Spacer(); if let onDevelop { Button("Develop", action: onDevelop) }; Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
            Divider()
            HStack {
                Button { zoomTool.toggle() } label: { Image(systemName: "magnifyingglass") }
                    .keyboardShortcut("z", modifiers: [.shift]).help("Zoom tool (Shift-Z)").accessibilityLabel("Zoom tool")
                Button { zoomStep(up: false) } label: { Image(systemName: "minus.magnifyingglass") }.help("Zoom out").accessibilityLabel("Zoom out")
                Menu(viewport.map { fullImage == nil && !$0.isFit ? "Loading" : "\(Int(($0.scale*100).rounded()))%" } ?? "Fit") {
                    Button("Fit") { fitViewport() }.keyboardShortcut("0", modifiers: .command)
                    Button("100%") { zoomViewport(to: 1) }.keyboardShortcut("1", modifiers: .command)
                    Button("200%") { zoomViewport(to: 2) }
                    Button("400%") { zoomViewport(to: 4) }
                    Divider()
                    Toggle("Reset zoom for next photo", isOn: $resetZoomOnNextPhoto)
                }.help("Zoom level").accessibilityLabel("Zoom level")
                Button { zoomStep(up: true) } label: { Image(systemName: "plus.magnifyingglass") }.help("Zoom in").accessibilityLabel("Zoom in")
                Button("Rotate 90°") { adjustmentHistory.append(adjustment); adjustment.quarterTurns = (adjustment.quarterTurns+1)%4 }
                Text("Straighten")
                Slider(value: $adjustment.straighten, in: -0.15...0.15, onEditingChanged: { if $0 { adjustmentHistory.append(adjustment) } }).frame(width: 110)
                Text("Crop")
                Slider(value: $adjustment.cropInset, in: 0...0.4, onEditingChanged: { if $0 { adjustmentHistory.append(adjustment) } }).frame(width: 110)
                Button("Undo") { if let previous = adjustmentHistory.popLast() { adjustment = previous } }.disabled(adjustmentHistory.isEmpty)
                Button("Reset") { adjustmentHistory.append(adjustment); adjustment = PreviewAdjustment() }
                Spacer()
            }.font(.caption)
            Group {
                if let image { focusPreview(image) }
                else if fullLoading { ProgressView("Loading full resolution…") }
                else if loaded { ContentUnavailableView("Preview unavailable", systemImage: "photo", description: Text("This file could not be opened as an image. Check that its drive is connected.")) }
                else { ProgressView("Loading preview…") }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let af {
                HStack {
                    Button(showFocus ? "Hide focus overlay" : "Show focus overlay") { showFocus.toggle() }.keyboardShortcut("f", modifiers: [])
                    Text(previewGeometryMismatch ? "Preview aspect differs; waiting for full resolution" : (focusOutsideCrop ? "Focus point outside crop" : (af.info.isPossiblyDefaultCenter ? "Focus point uncertain" : (af.info.focusPoint == nil ? "AF data: partial" : "Focus location (unverified)"))))
                    if let mode = af.info.focusMode { Text("Focus: \(mode.value.description)") }
                    Button(viewport?.isFit == false ? "Fit" : "100%") { toggleFocusZoom() }.keyboardShortcut("z", modifiers: []).disabled(fullImage == nil)
                    if fullLoading { Text("Loading full resolution") }
                    if viewport?.isFit == false { Text(zoomTargetLabel) }
                    Text("Eye AF: unknown")
                    if let imageAnalysis { Text("Detected by image analysis: \(imageAnalysis.relationship.rawValue)") }
                    Spacer()
                }.font(.caption)
                if let diagnostics = focusDiagnostics {
                    HStack {
                        Text("Region: \(diagnostics.selection.primary.source.rawValue)")
                        if let score = diagnostics.sharpness { Text("Region: \(score, specifier: "%.1f")") }
                        if let score = diagnostics.eyeSharpness { Text("Eye: \(score, specifier: "%.1f")") }
                        if let score = diagnostics.faceSharpness { Text("Face: \(score, specifier: "%.1f")") }
                        if case .review(let reasons) = diagnostics.decision, !dismissedFocusReview {
                            Text("Review: \(reasons.map(\.rawValue).joined(separator: ", "))")
                            Button("Dismiss") { dismissedFocusReview = true }
                            if item.assetID != nil {
                                Button("Keep") { overrideFocusDecision(.picked) }
                                Button("Reject") { overrideFocusDecision(.rejected) }
                            }
                        }
                        Spacer()
                    }.font(.caption)
                }
                HStack {
                    Text([af.info.model, af.info.lens].compactMap { $0 }.joined(separator: " · "))
                    if let sharpness = imageAnalysis?.focusSharpness { Text("Focus sharpness: \(sharpness, specifier: "%.1f")") }
                    if !af.warnings.isEmpty { Text(af.warnings.joined(separator: " ")).lineLimit(2) }
                    Spacer()
                }.font(.caption2)
            }
        }.padding().frame(minWidth: 700, minHeight: 500).background(Color(nsColor: .darkGray))
        .onExitCommand { if zoomTool { zoomTool = false } else { dismiss() } }
        .onDisappear {
            if let viewport { ViewerZoomMemory.scale = viewport.scale; ViewerZoomMemory.center = viewport.center; ViewerZoomMemory.wasFit = viewport.isFit }
        }
        .onReceive(NotificationCenter.default.publisher(for: RawFlowMenuAction.zoomIn)) { _ in zoomStep(up: true) }
        .onReceive(NotificationCenter.default.publisher(for: RawFlowMenuAction.zoomOut)) { _ in zoomStep(up: false) }
        .onReceive(NotificationCenter.default.publisher(for: RawFlowMenuAction.zoomFit)) { _ in fitViewport() }
        .onReceive(NotificationCenter.default.publisher(for: RawFlowMenuAction.zoomActual)) { _ in zoomViewport(to: 1) }
        .task(id: item.id) {
            let token = loadGeneration.begin()
            if resetZoomOnNextPhoto { viewport?.fit() }
            image = nil; fullImage = nil; sourceGeometry = nil; af = nil; imageAnalysis = nil; focusDiagnostics = nil; dismissedFocusReview = false; loaded = false
            async let dimensions = cancellablePreviewWork { loadSourceGeometry(item) }
            let preview = await cancellablePreviewWork { loadPreview(url: item.url, scope: item.scope, bookmark: item.bookmark, maxSize: 2400, embeddedOnly: true) }
            let geometry = await dimensions
            guard !Task.isCancelled, loadGeneration.isCurrent(token) else { return }
            sourceGeometry = geometry; image = preview; loaded = true
            async let metadata = cancellablePreviewWork { loadAFPreview(item) }
            fullLoading = true
            let full = await cancellablePreviewWork { loadFullResolution(item) }
            guard !Task.isCancelled, loadGeneration.isCurrent(token) else { return }
            fullImage = full; fullLoading = false
            if let full { image = full }
            let value = await metadata
            guard !Task.isCancelled, loadGeneration.isCurrent(token) else { return }
            af = value.0; imageAnalysis = value.1
            if let full {
                let diagnostics = await cancellablePreviewWork { analyzeFullResolutionFocus(full, af: value.0, analysis: value.1) }
                guard !Task.isCancelled, loadGeneration.isCurrent(token) else { return }
                focusDiagnostics = diagnostics
            }
        }
    }
    private func configureViewport(imageSize: AFSize, viewSize: AFSize, backing: Double) {
        if viewport == nil {
            viewport = ViewportState(imageSize: imageSize, viewSize: viewSize, backingScale: backing)
            if !resetZoomOnNextPhoto, !ViewerZoomMemory.wasFit, let scale = ViewerZoomMemory.scale { viewport?.restore(scale: scale, center: ViewerZoomMemory.center) }
        } else { viewport?.resize(viewSize: viewSize, imageSize: imageSize, backingScale: backing) }
    }
    private func updateViewport(animated: Bool = false, _ update: (inout ViewportState) -> Void) {
        guard var value = viewport else { return }
        update(&value)
        if animated && !reduceMotion { withAnimation(.easeInOut(duration: 0.15)) { viewport = value } }
        else { viewport = value }
    }
    private func fitViewport() { updateViewport(animated: true) { $0.fit() } }
    private func zoomViewport(to scale: Double) { updateViewport(animated: true) { $0.zoom(to: scale, at: AFPoint(x: $0.viewSize.width/2,y: $0.viewSize.height/2)) } }
    private func zoomStep(up: Bool) { updateViewport(animated: true) { $0.zoom(to: $0.step(up: up), at: AFPoint(x: $0.viewSize.width/2,y: $0.viewSize.height/2)) } }
    private func toggleFocusZoom() {
        guard let v = viewport else { return }
        if !v.isFit { fitViewport(); return }
        let sensor = sourceGeometry?.sensorSize ?? AFSize(width: 1,height: 1), orientation = af?.info.orientation ?? sourceGeometry?.orientation ?? 1
        guard let sony = ImageTransform(sensorSize: sensor, viewSize: v.viewSize, orientation: orientation, rotationRadians: adjustment.angle, crop: adjustment.crop),
              let vision = ImageTransform(sensorSize: sensor, viewSize: v.viewSize, orientation: orientation, coordinateSpace: .displayOriented, rotationRadians: adjustment.angle, crop: adjustment.crop) else { zoomViewport(to: 1); return }
        let target = zoomChoice(sony: sony, vision: vision).point
        updateViewport(animated: true) { value in
            let before = value.imageRect
            let imagePoint = AFPoint(x: (target.x-before.x)/before.width, y: (target.y-before.y)/before.height)
            value.zoom(to: 1, at: target)
            let after = value.imageRect
            value.pan(dx: value.viewSize.width/2-(after.x+imagePoint.x*after.width), dy: value.viewSize.height/2-(after.y+imagePoint.y*after.height))
        }
    }
    private func overrideFocusDecision(_ flag: PickFlag) {
        guard let id = item.assetID else { return }
        var descriptor = FetchDescriptor<CatalogAsset>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let asset = try? context.fetch(descriptor).first else { return }
        asset.flag = flag.rawValue; asset.cullReviewed = true
        do { try context.save(); dismissedFocusReview = true }
        catch { context.rollback(); DebugLog.lastError = "Could not save review decision: \(error.localizedDescription)" }
    }
    private var previewGeometryMismatch: Bool {
        guard fullImage == nil, let image, let sourceGeometry, image.size.width > 0, image.size.height > 0 else { return false }
        let swaps = (5...8).contains(sourceGeometry.orientation)
        let expected = swaps ? sourceGeometry.sensorSize.height/sourceGeometry.sensorSize.width : sourceGeometry.sensorSize.width/sourceGeometry.sensorSize.height
        return abs((image.size.width/image.size.height)/expected - 1) > 0.005
    }
    private var focusOutsideCrop: Bool {
        guard let af, let point = af.info.focusPoint, point.rawValues.count >= 2,
              let t = ImageTransform(sensorSize: sourceGeometry?.sensorSize ?? AFSize(width: Double(point.rawValues[0]), height: Double(point.rawValues[1])), viewSize: AFSize(width: 100, height: 100), orientation: af.info.orientation ?? sourceGeometry?.orientation ?? 1, rotationRadians: adjustment.angle, crop: adjustment.crop) else { return false }
        return t.forward(point.value) == nil
    }
    private var zoomTargetLabel: String {
        let sensor = sourceGeometry?.sensorSize ?? AFSize(width: 1, height: 1)
        let orientation = af?.info.orientation ?? sourceGeometry?.orientation ?? 1
        guard let sony = ImageTransform(sensorSize: sensor, viewSize: AFSize(width: 100,height: 100), orientation: orientation, rotationRadians: adjustment.angle, crop: adjustment.crop),
              let vision = ImageTransform(sensorSize: sensor, viewSize: AFSize(width: 100,height: 100), orientation: orientation, coordinateSpace: .displayOriented, rotationRadians: adjustment.angle, crop: adjustment.crop) else { return "Zoom: image center" }
        switch zoomChoice(sony: sony, vision: vision).source {
        case .focusPoint: return "Zoom: focus point"
        case .eye: return "Zoom: detected eye"
        case .face: return "Zoom: detected face"
        case .center: return "Zoom: image center"
        }
    }
    private func zoomChoice(sony: ImageTransform, vision: ImageTransform) -> ZoomTarget {
        ZoomTargetSelector.select(sony: af?.info.focusPoint, eyes: imageAnalysis?.eyes.map(\.rect) ?? [], faces: imageAnalysis?.faces ?? [], sonyTransform: sony, visionTransform: vision)
    }
    @ViewBuilder private func focusPreview(_ image: NSImage) -> some View {
        GeometryReader { geometry in
            let orientation = af?.info.orientation ?? sourceGeometry?.orientation ?? 1
            let swaps = (5...8).contains(orientation)
            let sensor = sourceGeometry?.sensorSize ?? AFSize(width: swaps ? image.size.height : image.size.width, height: swaps ? image.size.width : image.size.height)
            if let fit = ImageTransform(sensorSize: sensor, viewSize: AFSize(width: geometry.size.width, height: geometry.size.height), orientation: orientation, rotationRadians: adjustment.angle, crop: adjustment.crop) {
                let imagePixels = AFSize(width: fit.rotatedSize.width*adjustment.crop.width, height: fit.rotatedSize.height*adjustment.crop.height)
                let backing = viewerBackingScale
                let current = viewport ?? ViewportState(imageSize: imagePixels, viewSize: fit.viewSize, backingScale: backing)!
                let zoom = current.scale/current.fitScale
                let desired = current.imageRect
                let pan = AFPoint(x: desired.x-(geometry.size.width-desired.width)/2, y: desired.y-(geometry.size.height-desired.height)/2)
                if let transform = ImageTransform(sensorSize: sensor, viewSize: fit.viewSize, orientation: orientation, rotationRadians: adjustment.angle, crop: adjustment.crop, zoom: zoom, pan: pan),
                   let facesTransform = ImageTransform(sensorSize: sensor, viewSize: fit.viewSize, orientation: orientation, coordinateSpace: .displayOriented, rotationRadians: adjustment.angle, crop: adjustment.crop, zoom: zoom, pan: pan) {
                    let rect = transform.viewImageRect
                    ZStack(alignment: .topLeading) {
                        let pixelScale = rect.width / (transform.rotatedSize.width * adjustment.crop.width)
                        let oriented = transform.orientedSize, rotated = transform.rotatedSize
                        Image(nsImage: image).resizable().interpolation(current.scale > 2 ? .none : .high)
                            .frame(width: oriented.width*pixelScale, height: oriented.height*pixelScale)
                            .rotationEffect(.radians(adjustment.angle))
                            .position(x: rect.x + (0.5-adjustment.crop.x)*rotated.width*pixelScale,
                                      y: rect.y + (0.5-adjustment.crop.y)*rotated.height*pixelScale)
                            .mask(alignment: .topLeading) { Rectangle().frame(width: rect.width, height: rect.height).offset(x: rect.x, y: rect.y) }
                        if showFocus, !previewGeometryMismatch, let af, let location = af.info.focusPoint, let point = transform.forward(location.value) {
                            let bounds = af.info.focusFrame.flatMap { transform.forwardBounds($0.value) }
                            Rectangle().stroke(Color.orange, style: StrokeStyle(lineWidth: 2, dash: location.confidence == .low ? [5, 4] : []))
                                .frame(width: max(18, bounds?.width ?? 18), height: max(18, bounds?.height ?? 18)).position(x: point.x, y: point.y)
                        }
                        if showFocus, !previewGeometryMismatch, let imageAnalysis {
                            ForEach(Array(imageAnalysis.faces.enumerated()), id: \.offset) { _, face in
                                if let box = facesTransform.forwardBounds(face) {
                                    Rectangle().stroke(Color.yellow, lineWidth: 1).frame(width: box.width, height: box.height).position(x: box.x+box.width/2, y: box.y+box.height/2)
                                }
                            }
                        }
                        ViewportInteraction(zoomTool: zoomTool, imageRect: current.imageRect,
                            onDoubleClick: { point in updateViewport(animated: true) { v in if v.isFit { v.zoom(to: 1, at: point) } else { v.fit() } } },
                            onRectangle: { start, end in updateViewport(animated: true) { _ = $0.zoom(from: start, to: end) } },
                            onZoom: { factor, point in updateViewport { $0.zoom(to: $0.scale*factor, at: point) } },
                            onStepOut: { point in updateViewport(animated: true) { $0.zoom(to: $0.step(up: false), at: point) } },
                            onPan: { dx, dy in updateViewport { $0.pan(dx: dx, dy: dy) } },
                            onExitTool: { zoomTool = false },
                            onBackingScale: { viewerBackingScale = $0 })
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .accessibilityLabel("Photo zoom and pan area")
                    }.frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading).clipped()
                    .onAppear { configureViewport(imageSize: imagePixels, viewSize: fit.viewSize, backing: backing) }
                    .onChange(of: geometry.size) { _, _ in configureViewport(imageSize: imagePixels, viewSize: fit.viewSize, backing: backing) }
                    .onChange(of: adjustment) { _, _ in configureViewport(imageSize: imagePixels, viewSize: fit.viewSize, backing: backing) }
                    .onChange(of: sourceGeometry?.sensorSize) { _, _ in configureViewport(imageSize: imagePixels, viewSize: fit.viewSize, backing: backing) }
                    .onChange(of: viewerBackingScale) { _, _ in configureViewport(imageSize: imagePixels, viewSize: fit.viewSize, backing: backing) }
                }
            }
        }
    }
}
private extension AFMode {
    var description: String { switch self { case .named(let value): return value; case .unknown(let raw): return "Unknown (\(raw))" } }
}
private func loadAFPreview(_ item: PreviewItem) -> (SonyAFResult, FocusImageAnalysis?) {
    var stale = false
    let resolved = item.bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) }
    let url = resolved ?? item.url
    let accessURL = resolved ?? item.scope
    let access = accessURL?.startAccessingSecurityScopedResource() ?? false
    defer { if access { accessURL?.stopAccessingSecurityScopedResource() } }
    let af = SonyAFReader.read(url: url)
    let analysis = try? FocusAnalyzer.analyze(url: url, focusPoint: af.info.focusPoint?.value, orientation: af.info.orientation ?? 1)
    return (af, analysis)
}

private struct FocusDiagnostics {
    let selection: RegionSelection
    let sharpness: Double?
    let eyeSharpness: Double?
    let faceSharpness: Double?
    let decision: AFDecision
}
private func analyzeFullResolutionFocus(_ image: NSImage, af: SonyAFResult, analysis: FocusImageAnalysis?) -> FocusDiagnostics? {
    guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    let orientedPoint: AFValue<AFPoint>? = af.info.focusPoint.flatMap { value in
        AFCoordinateMapper.map(value.value, orientation: af.info.orientation ?? 1).map { AFValue($0, rawValues: value.rawValues, sourceTag: value.sourceTag, confidence: value.confidence) }
    }
    let eyes = analysis?.eyes.map(\.rect) ?? [], faces = analysis?.faces ?? []
    let selection = FocusRegionSelector.select(sony: orientedPoint, eyes: eyes, faces: faces, saliency: analysis?.saliency)
    func sharpness(_ rect: AFRect) -> Double? {
        let cx = Int((rect.x+rect.width/2)*Double(cg.width)), cy = Int((rect.y+rect.height/2)*Double(cg.height))
        let w = min(512, max(3, Int(rect.width*Double(cg.width)))), h = min(512, max(3, Int(rect.height*Double(cg.height))))
        let x = max(0,min(cg.width-w,cx-w/2)), y = max(0,min(cg.height-h,cy-h/2))
        guard w <= cg.width, h <= cg.height, let patch = cg.cropping(to: CGRect(x: x,y: y,width: w,height: h)) else { return nil }
        var pixels = [UInt8](repeating: 0, count: w*h)
        let success = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .none; context.draw(patch, in: CGRect(x: 0,y: 0,width: w,height: h)); return true
        }
        return success ? FullResolutionSharpness.measure(pixels: pixels, width: w, height: h) : nil
    }
    let primary = sharpness(selection.primary.rect)
    let eye = selection.nearbyEye.flatMap { sharpness($0.rect) }
    let face = faces.first.flatMap(sharpness)
    let decision = CullDecision.evaluate(selection: selection, sonyConfidence: af.info.focusPoint?.confidence, focusOffFace: analysis?.relationship == .focusOffFace, hasFace: !faces.isEmpty, focusSharpness: primary, faceSharpness: face, eyeSharpness: eye)
    return FocusDiagnostics(selection: selection, sharpness: primary, eyeSharpness: eye, faceSharpness: face, decision: decision)
}

private func cancellablePreviewWork<T>(_ work: @escaping @Sendable () -> T) async -> T {
    let worker = Task.detached(priority: .utility, operation: work)
    return await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
}
private struct PreviewSourceGeometry: Sendable {
    let sensorSize: AFSize
    let orientation: Int
}
private func loadSourceGeometry(_ item: PreviewItem) -> PreviewSourceGeometry? {
    guard !Task.isCancelled else { return nil }
    var stale = false
    let resolved = item.bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) }
    let url = resolved ?? item.url, scope = resolved ?? item.scope
    let access = scope?.startAccessingSecurityScopedResource() ?? false
    defer { if access { scope?.stopAccessingSecurityScopedResource() } }
    guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
          let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
          let h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, w > 0, h > 0 else { return nil }
    let orientation = (p[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
    return PreviewSourceGeometry(sensorSize: AFSize(width: w, height: h), orientation: (1...8).contains(orientation) ? orientation : 1)
}

private let fullResolutionCache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>(); cache.totalCostLimit = 256 * 1024 * 1024; cache.countLimit = 2; return cache
}()
private func loadFullResolution(_ item: PreviewItem) -> NSImage? {
    guard !Task.isCancelled else { return nil }
    var stale = false
    let resolved = item.bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) }
    let url = resolved ?? item.url, scope = resolved ?? item.scope
    let access = scope?.startAccessingSecurityScopedResource() ?? false
    defer { if access { scope?.stopAccessingSecurityScopedResource() } }
    let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
    let cacheKey = "\(url.standardizedFileURL.path)|\(values?.fileSize ?? -1)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? -1)" as NSString
    if let cached = fullResolutionCache.object(forKey: cacheKey) { return cached }
    guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
          let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
          let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
          width > 0, height > 0, width <= Int.max/height, width*height <= 100_000_000,
          let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: max(width,height), kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
          cg.width*cg.height == width*height else { return nil }
    guard !Task.isCancelled else { return nil }
    let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    if width*height <= 64_000_000 { fullResolutionCache.setObject(image, forKey: cacheKey, cost: width*height*4) }
    return image
}

private func loadPreview(url: URL, scope: URL?, bookmark: Data?, maxSize: Int, embeddedOnly: Bool = false) -> NSImage? {
    var stale = false
    let resolved = bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) }
    let actualURL = resolved ?? url
    let accessURL = resolved ?? scope
    let access = accessURL?.startAccessingSecurityScopedResource() ?? false
    defer { if access { accessURL?.stopAccessingSecurityScopedResource() } }
    guard let imageSource = CGImageSourceCreateWithURL(actualURL as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
          let cg = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, [kCGImageSourceCreateThumbnailFromImageIfAbsent: !embeddedOnly, kCGImageSourceThumbnailMaxPixelSize: maxSize, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
    return NSImage(cgImage: cg, size: .zero)
}


/// One active render, with only the newest waiting request retained while a slider moves.
@MainActor private final class DevelopRenderer: ObservableObject {
    struct Request: Sendable {
        let id: UUID
        let url: URL
        let bookmark: Data?
        let recipe: EditRecipe
        let original: Bool
        let fullResolution: Bool
    }
    @Published var image: NSImage?
    @Published var error: String?
    @Published var displayedID: UUID?
    @Published var displayedOriginal = false
    @Published var displayedFullResolution = false
    @Published var isRendering = false
    private var pending: Request?
    private var worker: Task<Void, Never>?
    private var targetID: UUID?
    private var targetOriginal = false
    private var targetFullResolution = false

    func request(id: UUID, url: URL, bookmark: Data?, recipe: EditRecipe, original: Bool, fullResolution: Bool) {
        if targetID != id || targetOriginal != original { error = nil }
        targetID = id; targetOriginal = original; targetFullResolution = fullResolution; isRendering = true
        pending = Request(id: id, url: url, bookmark: bookmark, recipe: recipe, original: original, fullResolution: fullResolution)
        if worker == nil { worker = Task { await run() } }
    }
    func stop() {
        pending = nil; targetID = nil
        worker?.cancel(); worker = nil; isRendering = false
    }
    private func run() async {
        while !Task.isCancelled, let request = pending {
            pending = nil
            do {
                let cg = try await Task.detached(priority: .userInitiated) {
                    var stale = false
                    let resolved = request.bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) }
                    let actual = resolved ?? request.url
                    let access = actual.startAccessingSecurityScopedResource()
                    defer { if access { actual.stopAccessingSecurityScopedResource() } }
                    return try PhotoRenderer.render(url: actual, recipe: request.recipe, maximumDimension: request.fullResolution ? .greatestFiniteMagnitude : 1600)
                }.value
                guard !Task.isCancelled else { return }
                if request.id == targetID && request.original == targetOriginal && request.fullResolution == targetFullResolution {
                    image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    displayedID = request.id; displayedOriginal = request.original; displayedFullResolution = request.fullResolution; error = nil
                }
            } catch {
                guard !Task.isCancelled else { return }
                if request.id == targetID && request.original == targetOriginal && request.fullResolution == targetFullResolution && pending == nil {
                    image = nil; self.error = error.localizedDescription
                }
            }
        }
        worker = nil; isRendering = false
    }
}

private struct DevelopView: View {
    let assets: [CatalogAsset]
    let catalogAssets: [CatalogAsset]
    let onDone: () -> Void
    @State private var asset: CatalogAsset
    init(initialAsset: CatalogAsset, assets: [CatalogAsset], catalogAssets: [CatalogAsset], onDone: @escaping () -> Void) {
        self.assets = assets
        self.catalogAssets = catalogAssets
        self.onDone = onDone
        self._asset = State(initialValue: initialAsset)
    }
    @Environment(\.modelContext) private var context
    @State private var recipe = EditRecipe()
    @State private var showOriginal = false
    @StateObject private var renderer = DevelopRenderer()
    @State private var saveError: String?
    @State private var initialized = false
    @State private var beautifying = false
    @State private var beautifyMessage = ""
    @State private var beforeBeautify: EditRecipe?
    @State private var processedBeforeBeautify = false
    @State private var maskMode: MaskShape?
    @State private var retouchMode: RetouchMode?
    @State private var pendingRetouch: [RetouchStroke] = []
    @State private var editHistory = EditHistory()
    @State private var sliderHistoryStart: EditRecipe?
    @State private var pendingRedo: [RetouchStroke] = []
    @State private var suppressHistoryFor: EditRecipe?
    @State private var retouchBrushSize = 0.006
    @State private var retouchHardness = 0.65
    @State private var retouchStrength = 1.0
    @State private var retouchDonorID: UUID?
    @State private var retouchOffsetX = 0.0
    @State private var retouchOffsetY = 0.0
    @State private var exportingPhoto = false
    @State private var photoExportMessage = ""
    @State private var hazeCastSuggestion: HazeCastSuggestion?
    @State private var hazeCastBaseRecipe: EditRecipe?
    @State private var hazeCastStrength = 0.85
    @State private var hazeCastMessage = ""
    @State private var hazeCastWorking = false
    @State private var subjectMaskWorking = false
    @State private var subjectMaskMessage = ""
    @State private var subjectMaskBrushMode = false
    @State private var subjectMaskBrushIncludes = true
    @State private var subjectMaskBrushDiameter = 0.08
    @State private var eyeBrushMode = false
    @State private var whiteBalancePickMode = false
    @State private var whiteBalanceMessage = ""
    @State private var toneAnalysis: ToneAnalysis?
    @State private var selectedToneWarning: ToneWarningKind?
    @State private var toneAnalysisGeneration = UUID()
    @State private var developViewport: ViewportState?
    @State private var developZoomTool = false
    @State private var developBackingScale = 1.0
    @State private var developSourceGeometry: PreviewSourceGeometry?
    @AppStorage("RawFlow.export.quality") private var exportQuality: Double = 0.85
    @AppStorage("RawFlow.export.longEdge") private var exportLongEdge = 2560
    @AppStorage("RawFlow.export.keepMetadata") private var keepMetadata = true

    private struct RenderKey: Hashable { let assetID: UUID; let recipe: EditRecipe; let original: Bool; let initialized: Bool; let fullResolution: Bool }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Develop: \(asset.filename)").font(.headline).lineLimit(1)
                Spacer()
                Text("\(assets.filter { $0.exportSelected == true }.count) selected for export · \(assets.filter { $0.processed == true }.count) processed").font(.caption).foregroundStyle(.secondary)
                Toggle(showOriginal ? "Showing Before" : "Showing After", isOn: $showOriginal).toggleStyle(.button)
                    .keyboardShortcut("\\", modifiers: []).help("Toggle before and after")
                Button("Export Photo…") { exportPhoto() }.disabled(!initialized || exportingPhoto)
                if asset.mediaKind == MediaKind.raw.rawValue {
                    Button("Move RAW to Trash…") { trashDevelopRAW() }.disabled(exportingPhoto)
                }
                Button { developZoomTool.toggle() } label: { Image(systemName: "magnifyingglass") }
                    .tint(developZoomTool ? .orange : .accentColor)
                    .keyboardShortcut("z", modifiers: [.shift]).help("Zoom rectangle (Shift-Z)")
                if developZoomTool { Text("Drag to zoom; Esc exits").font(.caption) }
                Button { updateDevelopViewport { $0.fit() } } label: { Text("Fit") }
                Button("Undo") { undoDevelop() }.keyboardShortcut("z", modifiers: .command)
                    .disabled(pendingRetouch.isEmpty && !editHistory.canUndo).help("Undo the last edit or painted stroke")
                Button("Redo") { redoDevelop() }.keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(pendingRedo.isEmpty && !editHistory.canRedo).help("Redo the last undone edit or stroke")
                if renderer.isRendering { ProgressView().controlSize(.small); Text("Rendering edits…").font(.caption) }
                else if developViewport?.isFit == false && !renderer.displayedFullResolution { Text("Full resolution unavailable").font(.caption) }
                if initialized {
                    Button("Done") { saveAndClose() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Back to Library") { onDone() }
                }
            }.padding()
            Divider()
            HStack(spacing: 0) {
                ZStack {
                    Color(nsColor: .darkGray)
                    if let rendered = renderer.image, renderer.displayedID == asset.id, renderer.displayedOriginal == showOriginal {
                        GeometryReader { proxy in
                            let geometry = developSourceGeometry
                            let swaps = (5...8).contains(geometry?.orientation ?? 1)
                            let imagePixels = geometry.map { AFSize(width: swaps ? $0.sensorSize.height : $0.sensorSize.width, height: swaps ? $0.sensorSize.width : $0.sensorSize.height) } ?? AFSize(width: rendered.size.width, height: rendered.size.height)
                            let size = AFSize(width: max(1, proxy.size.width), height: max(1, proxy.size.height))
                            let current = developViewport ?? ViewportState(imageSize: imagePixels, viewSize: size, backingScale: developBackingScale)!
                            let rect = current.imageRect
                            ZStack(alignment: .topLeading) {
                                Image(nsImage: rendered).resizable().interpolation(current.scale > 2 ? .none : .high)
                                    .frame(width: rect.width, height: rect.height).offset(x: rect.x, y: rect.y)
                                if retouchMode != nil, !showOriginal {
                                    RetouchDrawingOverlay(strokes: $pendingRetouch, brushSize: retouchBrushSize, hardness: retouchHardness, strength: retouchStrength, onStrokeAdded: { pendingRedo.removeAll() })
                                        .frame(width: rect.width, height: rect.height).offset(x: rect.x, y: rect.y)
                                } else if subjectMaskBrushMode, recipe.subjectMask != nil, !showOriginal {
                                    SubjectMaskDrawingOverlay(diameter: subjectMaskBrushDiameter, include: subjectMaskBrushIncludes) { points in
                                        if let current = recipe.subjectMask { recipe.subjectMask = SubjectMaskBrush.apply(current, points: points, diameter: subjectMaskBrushDiameter, include: subjectMaskBrushIncludes) }
                                    }.frame(width: rect.width, height: rect.height).offset(x: rect.x, y: rect.y)
                                } else if eyeBrushMode, !showOriginal {
                                    EyeRegionDrawingOverlay { region in recipe.eyeRegions.append(region); eyeBrushMode = false }
                                        .frame(width: rect.width, height: rect.height).offset(x: rect.x, y: rect.y)
                                } else if let mode = maskMode, !showOriginal {
                                    MaskDrawingOverlay(shape: mode) { points in
                                        recipe.lightingMask = LightingMask(shape: mode, points: points)
                                        if recipe.localExposure == 0 { recipe.localExposure = 0.65 }
                                        maskMode = nil
                                    }.frame(width: rect.width, height: rect.height).offset(x: rect.x, y: rect.y)
                                } else {
                                    ViewportInteraction(zoomTool: developZoomTool, imageRect: rect, sampleMode: whiteBalancePickMode,
                                        onDoubleClick: { point in updateDevelopViewport { if $0.isFit { $0.zoom(to: 1, at: point) } else { $0.fit() } } },
                                        onRectangle: { start, end in updateDevelopViewport { _ = $0.zoom(from: start, to: end) } },
                                        onZoom: { factor, point in updateDevelopViewport { $0.zoom(to: $0.scale*factor, at: point) } },
                                        onStepOut: { point in updateDevelopViewport { $0.zoom(to: $0.step(up: false), at: point) } },
                                        onPan: { dx, dy in updateDevelopViewport { $0.pan(dx: dx, dy: dy) } },
                                        onExitTool: { developZoomTool = false; whiteBalancePickMode = false }, onBackingScale: { developBackingScale = $0 },
                                        onSample: { point in
                                            let pan = AFPoint(x: rect.x-(size.width-rect.width)/2, y: rect.y-(size.height-rect.height)/2)
                                            guard let transform = ImageTransform(sensorSize: imagePixels, viewSize: size, coordinateSpace: .displayOriented, zoom: current.scale/current.fitScale, pan: pan),
                                                  let normalized = transform.inverse(point) else { return }
                                            sampleWhiteBalance(at: normalized)
                                        })
                                        .frame(width: size.width, height: size.height).accessibilityLabel("Develop photo zoom and pan")
                                }
                            }.frame(width: size.width, height: size.height, alignment: .topLeading).clipped()
                            .onAppear { configureDevelopViewport(image: imagePixels, view: size) }
                            .onChange(of: proxy.size) { _, _ in configureDevelopViewport(image: imagePixels, view: size) }
                            .onChange(of: developSourceGeometry?.sensorSize) { _, _ in configureDevelopViewport(image: imagePixels, view: size) }
                            .onChange(of: developBackingScale) { _, _ in configureDevelopViewport(image: imagePixels, view: size) }
                        }
                    }
                    else if let renderError = renderer.error { ContentUnavailableView("Cannot display photo", systemImage: "exclamationmark.triangle", description: Text(renderError)) }
                    else { ProgressView("Rendering…") }
                }
                Divider()
                ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    toneDiagnosticsSection
                    Text("Review").font(.headline)
                    Button { exportPhoto() } label: { Label("Export This Photo…", systemImage: "square.and.arrow.up") }
                        .disabled(!initialized || exportingPhoto)
                    if exportingPhoto { ProgressView("Exporting photo…") }
                    if !photoExportMessage.isEmpty { Text(photoExportMessage).font(.caption).foregroundStyle(.secondary) }
                    Toggle("Select for export", isOn: Binding(get: { asset.exportSelected == true }, set: { value in asset.exportSelected = value; saveMetadata() }))
                    HStack(spacing: 5) {
                        ForEach(1...5, id: \.self) { rating in
                            Button { asset.rating = rating; saveMetadata() } label: { Image(systemName: rating <= asset.rating ? "star.fill" : "star") }
                                .buttonStyle(.plain).foregroundStyle(.yellow)
                                .keyboardShortcut(KeyEquivalent(Character(String(rating))), modifiers: [])
                                .accessibilityLabel("Rate \(rating) stars")
                        }
                        Button("Clear") { asset.rating = 0; saveMetadata() }.keyboardShortcut("0", modifiers: [])
                    }
                    HStack {
                        Button("Pick") { asset.flag = PickFlag.picked.rawValue; saveMetadata() }.keyboardShortcut("p", modifiers: [])
                        Button("Reject") { asset.flag = PickFlag.rejected.rawValue; saveMetadata() }.keyboardShortcut("x", modifiers: [])
                    }
                    Divider()
                    Text("Process").font(.headline)
                    HStack {
                        Button { autoBeautify() } label: { Label("Process", systemImage: "wand.and.stars") }.disabled(beautifying || !initialized)
                        if beautifying { ProgressView().controlSize(.small) }
                    }
                    if !beautifyMessage.isEmpty { Text(beautifyMessage).font(.caption).foregroundStyle(.secondary) }
                    if beforeBeautify != nil { Button("Undo Process") { if let previous = beforeBeautify { recipe = previous; asset.processed = processedBeforeBeautify; beforeBeautify = nil; beautifyMessage = "Processing undone." } } }
                    if !recipe.faceRegions.isEmpty {
                        control("Face smoothing", value: $recipe.faceSmoothing, range: 0...0.6, defaultValue: 0)
                        control("Face brightness", value: $recipe.faceBrightness, range: 0...0.8, defaultValue: 0)
                        if !recipe.eyeRegions.isEmpty { control("Eye clarity", value: $recipe.eyeClarity, range: 0...1, defaultValue: 0) }
                        Text("Softens detected face areas, including some facial details; check at full size.").font(.caption).foregroundStyle(.secondary)
                    }
                    Divider()
                    Text("Heal and remove").font(.headline)
                    HStack {
                        Button("Undo") { undoDevelop() }.disabled(pendingRetouch.isEmpty && !editHistory.canUndo)
                        Button("Redo") { redoDevelop() }.disabled(pendingRedo.isEmpty && !editHistory.canRedo)
                    }
                    HStack {
                        Button("Heal brush") { selectRetouchMode(.heal) }.tint(retouchMode == .heal ? .orange : .accentColor)
                        Button("Remove object") { selectRetouchMode(.remove) }.tint(retouchMode == .remove ? .orange : .accentColor)
                    }
                    if retouchMode != nil {
                        Text("Paint the area in red, then apply. The source photo is never changed.").font(.caption).foregroundStyle(.secondary)
                        retouchBrushSizeControl
                        retouchSlider("Edge hardness", value: $retouchHardness, range: 0...1)
                        retouchSlider("Strength", value: $retouchStrength, range: 0...1)
                        Picker("Sample", selection: $retouchDonorID) {
                            Text("Automatic nearby texture").tag(Optional<UUID>.none)
                            ForEach(assets.filter { $0.id != asset.id && $0.mediaKind != MediaKind.video.rawValue }) { photo in
                                Text(photo.filename).tag(Optional(photo.id))
                            }
                        }
                        if retouchDonorID != nil {
                            Text("Use a matching frame. Adjust the source position if the background is misaligned.").font(.caption).foregroundStyle(.secondary)
                            retouchSlider("Source horizontal shift", value: $retouchOffsetX, range: -0.2...0.2)
                            retouchSlider("Source vertical shift", value: $retouchOffsetY, range: -0.2...0.2)
                        } else {
                            Text("Automatic texture matching uses nearby pixels; large or complex objects may need another frame.").font(.caption).foregroundStyle(.secondary)
                        }
                        HStack {
                            Button(retouchMode == .heal ? "Apply heal" : "Remove painted area") { applyRetouch() }.disabled(pendingRetouch.isEmpty)
                            Button("Clear mask") { pendingRedo.append(contentsOf: pendingRetouch.reversed()); pendingRetouch.removeAll() }.disabled(pendingRetouch.isEmpty)
                            Button("Close brush") { retouchMode = nil; pendingRetouch.removeAll(); pendingRedo.removeAll() }
                        }
                    }
                    if !recipe.retouchStrokes.isEmpty {
                        Button("Remove all retouch edits") { recipe.retouchStrokes = [] }
                    }
                    Divider()
                    Text("Starting looks").font(.headline)
                    HStack {
                        Button("Portrait") { applyLook("Portrait") }
                        Button("Landscape") { applyLook("Landscape") }
                        Button("B&W") { applyLook("B&W") }
                    }
                    HStack {
                        Button("iPhone") { applyLook("iPhone") }
                        Button("Pixel") { applyLook("Pixel") }
                        Button("Sony") { applyLook("Sony") }
                    }
                    Text("Creative interpretations, not official camera profiles.").font(.caption).foregroundStyle(.secondary)
                    Text("Applying a look replaces current adjustments.").font(.caption).foregroundStyle(.secondary)
                    Divider()
                    Text("Basic").font(.title2)
                    control("Exposure", value: $recipe.exposure, range: -2...2, defaultValue: 0)
                    control("Contrast", value: $recipe.contrast, range: 0.7...1.3, defaultValue: 1)
                    control("Highlights", value: Binding(get: { -recipe.highlights }, set: { recipe.highlights = -$0 }), range: -0.75...0.75, defaultValue: 0)
                    control("Shadows", value: $recipe.shadows, range: -0.75...0.75, defaultValue: 0)
                    Button("Fix Haze & Cast") { fixHazeCast() }.disabled(hazeCastWorking)
                    if hazeCastSuggestion != nil {
                        HStack {
                            Text("Strength").font(.caption)
                            Slider(value: $hazeCastStrength, in: 0...1).onChange(of: hazeCastStrength) { _, _ in applyHazeCastStrength() }
                            Text("\(Int(hazeCastStrength * 100))%").font(.caption.monospacedDigit())
                        }
                        HStack {
                            Button("Undo") { undoDevelop(); hazeCastSuggestion = nil; hazeCastBaseRecipe = nil }
                            Toggle("Before", isOn: $showOriginal).toggleStyle(.button)
                        }
                    }
                    if !hazeCastMessage.isEmpty { Text(hazeCastMessage).font(.caption).foregroundStyle(.secondary) }
                    control("Whites", value: $recipe.whites, range: -1...1, defaultValue: 0)
                    control("Blacks", value: $recipe.blacks, range: -1...1, defaultValue: 0)
                    control("Midtones", value: $recipe.midtones, range: -1...1, defaultValue: 0)
                    control("Dehaze", value: $recipe.dehaze, range: -1...1, defaultValue: 0)
                    control("Red black point", value: $recipe.blackPointRed, range: -0.08...0.08, defaultValue: 0)
                    control("Green black point", value: $recipe.blackPointGreen, range: -0.08...0.08, defaultValue: 0)
                    control("Blue black point", value: $recipe.blackPointBlue, range: -0.08...0.08, defaultValue: 0)
                    control("Warmth", value: $recipe.temperature, range: -1200...1200, defaultValue: 0)
                    control("Tint", value: $recipe.tint, range: -60...60, defaultValue: 0)
                    control("Vibrance", value: $recipe.vibrance, range: -0.6...0.6, defaultValue: 0)
                    control("Saturation", value: $recipe.saturation, range: 0...1.5, defaultValue: 1)
                    Button("White-balance eyedropper") { whiteBalancePickMode.toggle(); showOriginal = false }
                        .help("Click a neutral area; RawFlow samples at least 5×5 source pixels")
                    if whiteBalancePickMode { Text("Click snow or another neutral area. Esc cancels.").font(.caption).foregroundStyle(.orange) }
                    if !whiteBalanceMessage.isEmpty { Text(whiteBalanceMessage).font(.caption).foregroundStyle(.secondary) }
                    control("Red white balance", value: $recipe.whiteBalanceRed, range: 0.75...1.25, defaultValue: 1)
                    control("Green white balance", value: $recipe.whiteBalanceGreen, range: 0.75...1.25, defaultValue: 1)
                    control("Blue white balance", value: $recipe.whiteBalanceBlue, range: 0.75...1.25, defaultValue: 1)
                    ForEach(0..<8, id: \.self) { index in
                        control(["Red", "Orange", "Yellow", "Green", "Cyan", "Blue", "Purple", "Magenta"][index] + " saturation", value: Binding(get: { recipe.hueSaturation[index] }, set: { value in
                            var values = recipe.hueSaturation; values[index] = value; recipe.hueSaturation = values
                        }), range: -1...1, defaultValue: 0)
                    }
                    if recipe.toneCurve.isEmpty {
                        Button("Add tone curve point") { recipe.toneCurve = [ToneCurvePoint(input: 0.5, output: 0.5)] }
                    } else {
                        control("Curve input", value: Binding(get: { recipe.toneCurve[0].input }, set: { recipe.toneCurve[0].input = $0 }), range: 0.05...0.95, defaultValue: 0.5)
                        control("Curve output", value: Binding(get: { recipe.toneCurve[0].output }, set: { recipe.toneCurve[0].output = $0 }), range: 0...1, defaultValue: 0.5)
                        Button("Reset tone curve") { recipe.toneCurve = [] }
                    }
                    Divider()
                    Text("Subject and eyes").font(.headline)
                    Button("Detect Subject Mask") { detectSubjectMask() }.disabled(subjectMaskWorking)
                    if subjectMaskWorking { ProgressView("Finding subject…").controlSize(.small) }
                    if !subjectMaskMessage.isEmpty { Text(subjectMaskMessage).font(.caption).foregroundStyle(.secondary) }
                    if recipe.subjectMask != nil {
                        Toggle("Background instead of subject", isOn: Binding(get: { recipe.subjectMask?.inverted ?? false }, set: { value in
                            guard var mask = recipe.subjectMask else { return }; mask.inverted = value; recipe.subjectMask = mask
                        }))
                        maskAdjustmentControl("Mask feather", keyPath: \.feather, range: 0...0.08, defaultValue: 0.015)
                        maskAdjustmentControl("Subject exposure", keyPath: \.exposure, range: -2...2, defaultValue: 0)
                        maskAdjustmentControl("Subject shadows", keyPath: \.shadows, range: -1...1, defaultValue: 0)
                        maskAdjustmentControl("Subject contrast", keyPath: \.contrast, range: 0.5...1.5, defaultValue: 1)
                        maskAdjustmentControl("Subject saturation", keyPath: \.saturation, range: 0...1.5, defaultValue: 1)
                        maskAdjustmentControl("Subject texture", keyPath: \.texture, range: 0...1, defaultValue: 0)
                        maskAdjustmentControl("Subject clarity", keyPath: \.clarity, range: 0...1, defaultValue: 0)
                        HStack {
                            Button("Paint mask") { subjectMaskBrushMode = true; subjectMaskBrushIncludes = true; maskMode = nil; retouchMode = nil; eyeBrushMode = false }
                            Button("Erase mask") { subjectMaskBrushMode = true; subjectMaskBrushIncludes = false; maskMode = nil; retouchMode = nil; eyeBrushMode = false }
                        }
                        control("Mask brush size", value: $subjectMaskBrushDiameter, range: 0.01...0.3, defaultValue: 0.08)
                        if subjectMaskBrushMode { Button("Done correcting mask") { subjectMaskBrushMode = false } }
                        Button("Remove subject mask") { recipe.subjectMask = nil; subjectMaskBrushMode = false }
                    }
                    if recipe.eyeRegions.isEmpty { Button("Paint eye area") { eyeBrushMode = true; subjectMaskBrushMode = false; retouchMode = nil; maskMode = nil } }
                    else {
                        control("Eye Light", value: $recipe.eyeLight, range: 0...0.25, defaultValue: 0)
                        control("Eye clarity", value: $recipe.eyeClarity, range: 0...1, defaultValue: 0)
                        Button("Clear eye regions") { recipe.eyeRegions = []; recipe.eyeLight = 0; recipe.eyeClarity = 0 }
                    }
                    if eyeBrushMode { Text("Drag around each eye; Eye Light starts off.").font(.caption).foregroundStyle(.secondary); Button("Cancel eye brush") { eyeBrushMode = false } }
                    Divider()
                    Text("Local lighting").font(.headline)
                    control("Corners", value: $recipe.cornerExposure, range: -1...1, defaultValue: 0)
                    Text("Negative darkens the edges; positive lightens them.").font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Oval") { retouchMode = nil; pendingRetouch.removeAll(); maskMode = .oval; showOriginal = false }
                        Button("Rectangle") { retouchMode = nil; pendingRetouch.removeAll(); maskMode = .rectangle; showOriginal = false }
                        Button("Brush") { retouchMode = nil; pendingRetouch.removeAll(); maskMode = .brush; showOriginal = false }
                    }
                    if maskMode != nil {
                        Text("Drag on the photo to draw the area.").font(.caption).foregroundStyle(.orange)
                        Button("Cancel drawing") { maskMode = nil }
                    }
                    if recipe.lightingMask != nil {
                        control("Area light", value: $recipe.localExposure, range: -1.5...1.5, defaultValue: 0)
                        control("Feather", value: $recipe.maskFeather, range: 0...1, defaultValue: 0.25)
                        Button("Remove area") { recipe.lightingMask = nil; recipe.localExposure = 0; maskMode = nil }
                    }
                    Text("One editable area per photo; drawing a new area replaces it.").font(.caption).foregroundStyle(.secondary)
                    Divider()
                    Text("Detail & optics").font(.headline)
                    control("Noise reduction", value: $recipe.noiseReduction, range: 0...1, defaultValue: 0)
                    Text("Reduces grain and color noise; higher values can soften fine detail.").font(.caption).foregroundStyle(.secondary)
                    control("Color fringe reduction", value: $recipe.fringeReduction, range: 0...1, defaultValue: 0)
                    Text("Experimental: reduces purple and green color around edges; check colorful details.").font(.caption).foregroundStyle(.secondary)
                    control("Sharpening", value: $recipe.sharpening, range: 0...1, defaultValue: 0)
                    Toggle("Lens correction when supported", isOn: $recipe.lensCorrection)
                    Text("Lens correction uses Apple’s RAW decoder when supported by the image. Looks are creative presets, not camera profiles.").font(.caption).foregroundStyle(.secondary)
                    Button { recipe = EditRecipe(); asset.processed = false; beforeBeautify = nil } label: { Label("Reset adjustments", systemImage: "arrow.counterclockwise").labelStyle(.iconOnly) }
                        .help("Reset all adjustments").accessibilityLabel("Reset all adjustments")
                    Text("Changes are saved as a recipe. The original stays untouched.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }.padding().frame(width: 270)
                }.frame(width: 285)
            }
            Divider()
            HStack {
                Button { move(-1) } label: { Image(systemName: "chevron.left") }.keyboardShortcut(.leftArrow, modifiers: []).help("Previous photo")
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 6) {
                        ForEach(assets) { photo in
                            Button { select(photo) } label: {
                                VStack(spacing: 2) {
                                    HStack(spacing: 3) {
                                        if photo.processed == true { Image(systemName: "sparkles").foregroundStyle(.mint) }
                                        if needsPhotoReview(photo) { Text("Review").foregroundStyle(.secondary) }
                                        Spacer(minLength: 0)
                                    }.font(.caption2).frame(height: 13)
                                    Thumbnail(url: photo.sourceURL, source: nil, bookmark: photo.bookmark).frame(width: 100)
                                        .modifier(ProblemPhotoAppearance(flagged: needsPhotoReview(photo)))
                                    HStack {
                                        Text(String(repeating: "★", count: max(0, min(5, photo.rating)))).foregroundStyle(.yellow)
                                        Spacer()
                                        if photo.exportSelected == true { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                                    }.font(.caption)
                                }.padding(3).background(asset.id == photo.id ? Color.accentColor.opacity(0.5) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                            }.buttonStyle(.plain).accessibilityLabel("Open \(photo.filename)")
                        }
                    }
                }
                Button { move(1) } label: { Image(systemName: "chevron.right") }.keyboardShortcut(.rightArrow, modifiers: []).help("Next photo")
            }.padding(8).frame(height: 155)
        }
        .frame(minWidth: 850, minHeight: 650)
        .onAppear {
            do {
                let saved = try asset.recipe()
                suppressHistoryFor = saved == recipe ? nil : saved
                recipe = saved; initialized = true
            } catch { saveError = "Could not read this photo’s saved settings: \(error.localizedDescription)" }
        }
        .onChange(of: recipe) { oldValue, newValue in
            if let suppressed = suppressHistoryFor {
                suppressHistoryFor = nil
                if suppressed == newValue { return }
            }
            guard initialized, sliderHistoryStart == nil, oldValue != newValue else { return }
            editHistory.record(previous: oldValue)
        }
        .onChange(of: RenderKey(assetID: asset.id, recipe: recipe, original: showOriginal, initialized: initialized, fullResolution: developViewport?.isFit == false), initial: true) { _, key in
            guard key.initialized else { return }
            renderer.request(id: key.assetID, url: asset.sourceURL, bookmark: asset.bookmark, recipe: key.original ? EditRecipe() : key.recipe, original: key.original, fullResolution: key.fullResolution)
        }
        .task(id: asset.id) {
            developSourceGeometry = nil
            let item = PreviewItem(url: asset.sourceURL, scope: nil, bookmark: asset.bookmark, assetID: asset.id)
            let geometry = await cancellablePreviewWork { loadSourceGeometry(item) }
            guard !Task.isCancelled else { return }
            developSourceGeometry = geometry
        }
        .onDisappear { renderer.stop() }
        .onChange(of: renderer.error) { _, value in if let value { DebugLog.lastError = "Render: " + value } }
        .onChange(of: renderer.isRendering) { _, rendering in if !rendering { updateToneDiagnostics() } }
        .onChange(of: saveError) { _, value in if let value { DebugLog.lastError = "Develop: " + value } }
        .alert("Develop error", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK") { saveError = nil }
        } message: { Text(saveError ?? "") }
    }

    private func undoDevelop() {
        if let stroke = pendingRetouch.popLast() { pendingRedo.append(stroke); return }
        guard let previous = editHistory.undo(current: recipe) else { return }
        suppressHistoryFor = previous; recipe = previous
    }
    private func redoDevelop() {
        if let stroke = pendingRedo.popLast() { pendingRetouch.append(stroke); return }
        guard let next = editHistory.redo(current: recipe) else { return }
        suppressHistoryFor = next; recipe = next
    }
    private func selectRetouchMode(_ mode: RetouchMode) {
        maskMode = nil; showOriginal = false; retouchMode = mode
        retouchBrushSize = mode == .heal ? 0.006 : 0.08
    }
    private var retouchBrushSizeControl: some View {
        let minimum = 0.0005, maximum = 0.16
        let sourceWidth: Double = developSourceGeometry?.sensorSize.width ?? Double(renderer.image?.size.width ?? 0)
        let sourceHeight: Double = developSourceGeometry?.sensorSize.height ?? Double(renderer.image?.size.height ?? 0)
        let shortSide = min(sourceWidth, sourceHeight)
        let position = Binding<Double>(get: {
            log(max(minimum,retouchBrushSize)/minimum) / log(maximum/minimum)
        }, set: { retouchBrushSize = minimum * pow(maximum/minimum, $0) })
        return VStack(alignment: .leading) {
            HStack {
                Text("Brush size")
                Spacer()
                Text(shortSide > 0 ? "\(max(1,Int((retouchBrushSize*shortSide).rounded()))) px" : "—")
                    .monospacedDigit().help("Approximate diameter in original image pixels")
            }
            Slider(value: position, in: 0...1).accessibilityLabel("Brush size")
        }
    }
    private func retouchSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading) {
            HStack { Text(title); Spacer(); Text(value.wrappedValue, format: .number.precision(.fractionLength(2))).monospacedDigit() }
            Slider(value: value, in: range).accessibilityLabel(title)
        }
    }
    private func applyRetouch() {
        guard !pendingRetouch.isEmpty else { return }
        let donor = retouchDonorID.flatMap { id in assets.first { $0.id == id } }
        if retouchDonorID != nil && donor == nil { saveError = "The selected source photo is no longer available."; return }
        pendingRedo.removeAll()
        let additions = pendingRetouch.map { stroke -> RetouchStroke in
            var value = stroke
            value.donorURL = donor?.sourceURL; value.donorBookmark = donor?.bookmark
            value.donorOffsetX = retouchOffsetX; value.donorOffsetY = retouchOffsetY
            return value
        }
        recipe.retouchStrokes.append(contentsOf: additions)
        pendingRetouch.removeAll()
        retouchMode = nil
        showOriginal = false
    }

    private func configureDevelopViewport(image: AFSize, view: AFSize) {
        if developViewport == nil { developViewport = ViewportState(imageSize: image, viewSize: view, backingScale: developBackingScale) }
        else { developViewport?.resize(viewSize: view, imageSize: image, backingScale: developBackingScale) }
    }
    private func updateDevelopViewport(_ action: (inout ViewportState) -> Void) {
        guard var viewport = developViewport else { return }
        action(&viewport); developViewport = viewport
    }

    @MainActor private func autoBeautify() {
        DebugLog.record("Auto correction: \(asset.filename)")
        let assetID = asset.id
        let url = asset.sourceURL, bookmark = asset.bookmark
        beautifying = true
        beautifyMessage = "Analyzing on this Mac…"
        Task {
            defer { beautifying = false }
            do {
                let analysis = try await Task.detached(priority: .userInitiated) { () -> (suggestion: HazeCastSuggestion?, decoderUnavailable: Bool) in
                    var stale = false
                    let resolved = bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) } ?? url
                    let access = resolved.startAccessingSecurityScopedResource()
                    defer { if access { resolved.stopAccessingSecurityScopedResource() } }
                    if resolved.pathExtension.lowercased() == "arw" {
                        let plain = try PhotoRenderer.renderPlainRAWWithReport(url: resolved, maximumDimension: 1200)
                        guard !plain.backend.contains("Embedded camera preview") else { return (nil, true) }
                        return (HazeCastAnalyzer.estimate(plain.image), false)
                    }
                    let neutral = try PhotoRenderer.render(url: resolved, recipe: EditRecipe(), maximumDimension: 1200)
                    return (HazeCastAnalyzer.estimate(neutral), false)
                }.value
                guard asset.id == assetID else { return }
                let suggestion = analysis.suggestion
                guard let suggestion, !suggestion.skipped, suggestion.confidence >= 0.62 else {
                    beautifyMessage = analysis.decoderUnavailable
                        ? "No correction needed. RAW decoder unavailable; kept the camera preview unchanged."
                        : "No correction needed. The photo has no reliable neutral or black reference."
                    beforeBeautify = nil
                    return
                }
                let effect = max(abs(suggestion.blackOffsetsLinear.0), abs(suggestion.blackOffsetsLinear.1), abs(suggestion.blackOffsetsLinear.2),
                                 abs(suggestion.whiteBalanceGains.0 - 1), abs(suggestion.whiteBalanceGains.1 - 1), abs(suggestion.whiteBalanceGains.2 - 1))
                guard effect >= 0.008 else {
                    beautifyMessage = "No correction needed. The measured tone and color are already close to neutral."
                    beforeBeautify = nil
                    return
                }
                beforeBeautify = recipe
                processedBeforeBeautify = asset.processed == true
                asset.processed = true
                var updated = recipe
                updated.blackPointRed = suggestion.blackOffsetsLinear.0
                updated.blackPointGreen = suggestion.blackOffsetsLinear.1
                updated.blackPointBlue = suggestion.blackOffsetsLinear.2
                updated.whiteBalanceRed = suggestion.whiteBalanceGains.0
                updated.whiteBalanceGreen = suggestion.whiteBalanceGains.1
                updated.whiteBalanceBlue = suggestion.whiteBalanceGains.2
                showOriginal = false
                recipe = updated
                beautifyMessage = suggestion.reason
            } catch {
                guard asset.id == assetID else { return }
                beautifyMessage = "Could not process this photo."
                saveError = error.localizedDescription
            }
        }
    }

    @MainActor private func trashDevelopRAW() {
        guard asset.mediaKind == MediaKind.raw.rawValue else { return }
        var stale = false
        let url = asset.bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) } ?? asset.sourceURL
        let normalized = url.standardizedFileURL.resolvingSymlinksInPath()
        guard !catalogAssets.contains(where: { other in
            guard other.id != asset.id else { return false }
            var otherStale = false
            let otherURL = other.bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &otherStale) } ?? other.sourceURL
            return otherURL.standardizedFileURL.resolvingSymlinksInPath() == normalized
        }) else {
            saveError = "Another catalog entry references this file. Remove the duplicate reference before moving it to Trash."; return
        }
        let alert = NSAlert(); alert.alertStyle = .warning
        alert.messageText = "Move this RAW file to Trash?"
        alert.informativeText = "This moves the actual RAW file, not just its catalog entry:\n\(url.path)\n\nThe catalog entry and any unsaved Develop changes will be removed. Restore the file using Finder’s Trash."
        alert.addButton(withTitle: "Move RAW to Trash"); alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        exportingPhoto = true
        Task {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() }; exportingPhoto = false }
            do {
                try await recycleRawFile(url)
                context.delete(asset)
                do { try context.save(); onDone() }
                catch { context.rollback(); saveError = "The RAW moved to Trash but the catalog could not be updated. Restore it in Finder’s Trash: \(error.localizedDescription)" }
            } catch { saveError = "Could not move the RAW to Trash: \(error.localizedDescription)" }
        }
    }

    @MainActor private func exportPhoto() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.jpeg]
        panel.nameFieldStringValue = asset.sourceURL.deletingPathExtension().lastPathComponent + ".jpg"
        let parent = asset.sourceURL.deletingLastPathComponent()
        panel.directoryURL = parent.lastPathComponent.caseInsensitiveCompare("RAW") == .orderedSame ? parent.deletingLastPathComponent() : parent
        panel.message = "Export a full-resolution JPEG. Choose where to save it."
        panel.prompt = "Export"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let item = ExportItem(sourceURL: asset.sourceURL, bookmark: asset.bookmark, recipe: recipe)
        let originals = catalogAssets.map(\.sourceURL)
        let quality = exportQuality, preserveMetadata = keepMetadata
        exportingPhoto = true
        photoExportMessage = ""
        Task {
            defer { exportingPhoto = false }
            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    try JPEGExporter.export(item, destination: destination, quality: quality, maximumDimension: nil, keepMetadata: preserveMetadata, replaceExisting: true, protectedOriginals: originals)
                }.value
                photoExportMessage = "Exported to \(destination.lastPathComponent)."
            } catch { saveError = "Could not export photo: \(error.localizedDescription)" }
        }
    }

    private func fixHazeCast() {
        guard !hazeCastWorking else { return }
        hazeCastWorking = true
        hazeCastMessage = "Analyzing this photo…"
        let requestID = asset.id, url = asset.sourceURL, bookmark = asset.bookmark
        Task {
            let suggestion = await Task.detached(priority: .userInitiated) { () -> HazeCastSuggestion? in
                var stale = false
                let resolved = bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) } ?? url
                let access = resolved.startAccessingSecurityScopedResource()
                defer { if access { resolved.stopAccessingSecurityScopedResource() } }
                guard let neutral = try? PhotoRenderer.render(url: resolved, recipe: EditRecipe(), maximumDimension: 1600) else { return nil }
                return HazeCastAnalyzer.estimate(neutral)
            }.value
            hazeCastWorking = false
            guard asset.id == requestID else { return }
            guard let suggestion else { hazeCastMessage = "Could not analyze this image."; return }
            guard !suggestion.skipped else { hazeCastSuggestion = nil; hazeCastMessage = suggestion.reason; return }
            hazeCastBaseRecipe = recipe
            hazeCastSuggestion = suggestion
            applyHazeCastStrength()
            hazeCastMessage = "\(suggestion.reason) (confidence \(Int(suggestion.confidence * 100))%)."
        }
    }

    private func applyHazeCastStrength() {
        guard let suggestion = hazeCastSuggestion, var base = hazeCastBaseRecipe else { return }
        suggestion.applying(to: &base, strength: hazeCastStrength)
        recipe = base
        showOriginal = false
    }

    private func sampleWhiteBalance(at point: AFPoint) {
        let requestID = asset.id, url = asset.sourceURL, bookmark = asset.bookmark
        let crop = recipe.crop, straighten = recipe.straighten, x = point.x, y = point.y
        whiteBalancePickMode = false
        whiteBalanceMessage = "Sampling 5×5 source pixels…"
        Task {
            let sample = await Task.detached(priority: .userInitiated) { () -> WhiteBalanceSampleResult? in
                var stale = false
                let resolved = bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) } ?? url
                let access = resolved.startAccessingSecurityScopedResource()
                defer { if access { resolved.stopAccessingSecurityScopedResource() } }
                var sourceRecipe = EditRecipe(); sourceRecipe.crop = crop; sourceRecipe.straighten = straighten
                guard let image = try? PhotoRenderer.render(url: resolved, recipe: sourceRecipe, maximumDimension: 1600) else { return nil }
                return HazeCastAnalyzer.sampleWhiteBalance(image, normalizedX: x, normalizedY: y)
            }.value
            guard asset.id == requestID else { return }
            guard let sample else { whiteBalanceMessage = "Could not sample that area."; return }
            if let warning = sample.warning { whiteBalanceMessage = warning; whiteBalancePickMode = true; return }
            recipe.whiteBalanceRed = sample.redGain; recipe.whiteBalanceGreen = sample.greenGain; recipe.whiteBalanceBlue = sample.blueGain
            whiteBalanceMessage = "White balance sampled from 5×5 pixels."
            showOriginal = false
        }
    }

    private func detectSubjectMask() {
        guard !subjectMaskWorking else { return }
        subjectMaskWorking = true; subjectMaskMessage = ""
        let requestID = asset.id, url = asset.sourceURL, bookmark = asset.bookmark
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<SubjectVisionResult, Error> in
                var stale = false
                let resolved = bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) } ?? url
                let access = resolved.startAccessingSecurityScopedResource()
                defer { if access { resolved.stopAccessingSecurityScopedResource() } }
                do {
                    let neutral = try PhotoRenderer.render(url: resolved, recipe: EditRecipe(), maximumDimension: 1600)
                    return .success(try SubjectVision.detect(in: neutral))
                } catch { return .failure(error) }
            }.value
            subjectMaskWorking = false
            guard asset.id == requestID else { return }
            switch result {
            case .success(let detected):
                recipe.subjectMask = detected.mask; recipe.eyeRegions = detected.animalEyeRegions
                recipe.eyeLight = 0; recipe.eyeClarity = 0
                subjectMaskMessage = detected.animalEyeRegions.isEmpty ? "Subject mask ready. Animal eyes were not returned; use Paint eye area." : "Subject mask ready. Detected animal eye regions; Eye Light is off."
                showOriginal = false
            case .failure(let error): subjectMaskMessage = error.localizedDescription
            }
        }
    }

    private func maskAdjustmentControl(_ title: String, keyPath: WritableKeyPath<SubjectMaskAdjustment, Double>, range: ClosedRange<Double>, defaultValue: Double) -> some View {
        control(title, value: Binding(get: { recipe.subjectMask?[keyPath: keyPath] ?? defaultValue }, set: { value in
            guard var adjustment = recipe.subjectMask else { return }
            adjustment[keyPath: keyPath] = value; recipe.subjectMask = adjustment
        }), range: range, defaultValue: defaultValue)
    }

    @ViewBuilder private var toneDiagnosticsSection: some View {
        if let toneAnalysis {
            VStack(alignment: .leading, spacing: 7) {
                Text("Tone diagnostics").font(.headline)
                ToneHistogramView(analysis: toneAnalysis)
                if toneAnalysis.warnings.isEmpty { Text("No tone warnings").font(.caption).foregroundStyle(.secondary) }
                ForEach(toneAnalysis.warnings, id: \.self) { warning in
                    Button(warning.title) { selectedToneWarning = selectedToneWarning == warning ? nil : warning }
                        .buttonStyle(.bordered).controlSize(.small)
                }
                if let selectedToneWarning { toneWarningControl(selectedToneWarning) }
                Text("These are correction hints; they never affect culling.").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
    @ViewBuilder private func toneWarningControl(_ warning: ToneWarningKind) -> some View {
        switch warning {
        case .liftedBlacks: control("Blacks", value: $recipe.blacks, range: -1...1, defaultValue: 0)
        case .highlightCast:
            control("Blue white balance", value: $recipe.whiteBalanceBlue, range: 0.75...1.25, defaultValue: 1)
            control("Warmth", value: $recipe.temperature, range: -1200...1200, defaultValue: 0)
        case .shadowCast: control("Blue black point", value: $recipe.blackPointBlue, range: -0.08...0.08, defaultValue: 0)
        case .lowContrast: control("Contrast", value: $recipe.contrast, range: 0.7...1.5, defaultValue: 1)
        case .clippedHighlights: control("Highlight recovery", value: Binding(get: { recipe.highlights }, set: { recipe.highlights = $0 }), range: 0...1, defaultValue: 0)
        }
    }
    private func updateToneDiagnostics() {
        guard let image = renderer.image, renderer.displayedID == asset.id, renderer.displayedOriginal == showOriginal else { return }
        var rect = NSRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return }
        let requestID = asset.id, generation = UUID()
        toneAnalysisGeneration = generation
        Task {
            let analysis = await Task.detached(priority: .utility) { ToneDiagnostics.analyze(cgImage) }.value
            guard asset.id == requestID, toneAnalysisGeneration == generation else { return }
            toneAnalysis = analysis
        }
    }

    private func applyLook(_ look: String) {
        var next = EditRecipe()
        switch look {
        case "Portrait": next.contrast = 1.05; next.shadows = 0.15; next.temperature = 250; next.vibrance = 0.12; next.sharpening = 0.15
        case "Landscape": next.contrast = 1.12; next.highlights = 0.15; next.shadows = 0.12; next.vibrance = 0.25; next.sharpening = 0.3
        case "B&W": next.saturation = 0; next.contrast = 1.15; next.sharpening = 0.2
        case "iPhone": next.contrast = 1.06; next.shadows = 0.18; next.vibrance = 0.16; next.temperature = 120
        case "Pixel": next.contrast = 1.12; next.highlights = 0.16; next.shadows = 0.2; next.vibrance = 0.1
        case "Sony": next.contrast = 1.05; next.vibrance = 0.1; next.saturation = 1.04; next.temperature = 80
        default: break
        }
        recipe = next
    }

    private func control(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, defaultValue: Double) -> some View {
        VStack(alignment: .leading) {
            HStack {
                Text(title)
                Spacer()
                Text(value.wrappedValue, format: .number.precision(.fractionLength(2))).monospacedDigit()
                Button { value.wrappedValue = defaultValue } label: { Image(systemName: "arrow.counterclockwise") }
                    .buttonStyle(.plain).help("Reset \(title)").accessibilityLabel("Reset \(title)")
            }
            Slider(value: Binding(get: { min(range.upperBound, max(range.lowerBound, value.wrappedValue)) }, set: { newValue in
                value.wrappedValue = newValue
                DebugLog.record("Develop \(title): \(String(format: "%.2f", newValue))", key: "slider-\(title)")
                if showOriginal { showOriginal = false }
            }), in: range, onEditingChanged: { editing in
                if editing { sliderHistoryStart = recipe }
                else if let start = sliderHistoryStart {
                    sliderHistoryStart = nil
                    if start != recipe { editHistory.record(previous: start); suppressHistoryFor = recipe }
                }
            }).accessibilityLabel(title)
            if !range.contains(value.wrappedValue) {
                Text("Saved value is outside the usual range; moving the slider changes it.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private func saveMetadata() {
        do { try context.save() }
        catch { context.rollback(); saveError = error.localizedDescription }
    }
    private func persistRecipe() -> Bool {
        do { try asset.setRecipe(recipe); try context.save(); return true }
        catch { context.rollback(); saveError = error.localizedDescription; return false }
    }
    private func select(_ photo: CatalogAsset) {
        guard photo.id != asset.id, persistRecipe() else { return }
        do {
            let nextRecipe = try photo.recipe()
            showOriginal = false
            hazeCastSuggestion = nil; hazeCastBaseRecipe = nil; hazeCastMessage = ""
            beforeBeautify = nil; beautifyMessage = ""; photoExportMessage = ""; maskMode = nil
            retouchMode = nil; pendingRetouch.removeAll(); pendingRedo.removeAll(); retouchDonorID = nil
            editHistory.clear(); sliderHistoryStart = nil
            suppressHistoryFor = nextRecipe == recipe ? nil : nextRecipe
            asset = photo; recipe = nextRecipe
            DebugLog.record("Develop photo: \(photo.filename)")
        } catch { saveError = "Could not read this photo’s settings: \(error.localizedDescription)" }
    }
    private func move(_ offset: Int) {
        guard let index = assets.firstIndex(where: { $0.id == asset.id }), assets.indices.contains(index + offset) else { return }
        select(assets[index + offset])
    }
    private func saveAndClose() { if persistRecipe() { DebugLog.record("Saved Develop: \(asset.filename)"); onDone() } }
}


private enum RetouchMode { case heal, remove }
private struct RetouchDrawingOverlay: View {
    @Binding var strokes: [RetouchStroke]
    let brushSize: Double, hardness: Double, strength: Double
    let onStrokeAdded: () -> Void
    @State private var current: [MaskPoint] = []
    @State private var hoverPoint: CGPoint?
    var body: some View {
        GeometryReader { geometry in
            Canvas { context, _ in
                func draw(_ points: [MaskPoint], size: Double) {
                    guard let first = points.first else { return }
                    let width = max(1, size*min(geometry.size.width, geometry.size.height))
                    let firstPoint = CGPoint(x: first.x*geometry.size.width, y: first.y*geometry.size.height)
                    if points.count == 1 {
                        let rect = CGRect(x: firstPoint.x-width/2,y: firstPoint.y-width/2,width: width,height: width)
                        context.fill(Path(ellipseIn: rect), with: .color(.red.opacity(0.5)))
                    } else {
                        var path = Path(); path.move(to: firstPoint)
                        for point in points.dropFirst() { path.addLine(to: CGPoint(x: point.x*geometry.size.width, y: point.y*geometry.size.height)) }
                        context.stroke(path, with: .color(.red.opacity(0.5)), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                    }
                }
                for stroke in strokes { draw(stroke.points, size: stroke.size) }
                draw(current, size: brushSize)
                if let point = hoverPoint {
                    let diameter = max(1, brushSize*min(geometry.size.width, geometry.size.height))
                    let circle = Path(ellipseIn: CGRect(x: point.x-diameter/2, y: point.y-diameter/2, width: diameter, height: diameter))
                    context.stroke(circle, with: .color(.black.opacity(0.9)), lineWidth: 3)
                    context.stroke(circle, with: .color(.white), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase { case .active(let location): hoverPoint = location; case .ended: hoverPoint = nil }
            }
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                hoverPoint = value.location
                let p = MaskPoint(x: min(1,max(0,value.location.x/max(1,geometry.size.width))), y: min(1,max(0,value.location.y/max(1,geometry.size.height))))
                if current.count < 10_000 {
                    if let last = current.last {
                        if hypot(last.x-p.x, last.y-p.y) >= max(0.0005, brushSize/10) { current.append(p) }
                    } else { current.append(p) }
                }
            }.onEnded { _ in
                if !current.isEmpty { strokes.append(RetouchStroke(points: current, size: brushSize, hardness: hardness, strength: strength)); onStrokeAdded() }
                current.removeAll()
            })
            .accessibilityLabel("Paint the area to heal or remove")
        }
    }
}

private struct MaskDrawingOverlay: View {
    let shape: MaskShape
    let onFinish: ([MaskPoint]) -> Void
    @State private var points: [CGPoint] = []

    var body: some View {
        GeometryReader { geometry in
            Canvas { context, _ in
                guard let first = points.first else { return }
                var path = Path()
                if shape == .brush {
                    path.move(to: first)
                    for point in points.dropFirst() { path.addLine(to: point) }
                    context.stroke(path, with: .color(.orange.opacity(0.8)), style: StrokeStyle(lineWidth: min(geometry.size.width, geometry.size.height) * 0.08, lineCap: .round, lineJoin: .round))
                } else if let last = points.last {
                    let rect = CGRect(x: min(first.x, last.x), y: min(first.y, last.y), width: abs(first.x - last.x), height: abs(first.y - last.y))
                    if shape == .oval { path.addEllipse(in: rect) } else { path.addRect(rect) }
                    context.fill(path, with: .color(.orange.opacity(0.2)))
                    context.stroke(path, with: .color(.orange), lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let current = CGPoint(x: min(max(0, value.location.x), geometry.size.width), y: min(max(0, value.location.y), geometry.size.height))
                if points.isEmpty { points = [CGPoint(x: min(max(0, value.startLocation.x), geometry.size.width), y: min(max(0, value.startLocation.y), geometry.size.height))] }
                if shape == .brush { if points.count < 1500 { points.append(current) } }
                else if points.count == 1 { points.append(current) } else { points[1] = current }
            }.onEnded { _ in
                let normalized = points.map { MaskPoint(x: Double($0.x / max(1, geometry.size.width)), y: Double(1 - $0.y / max(1, geometry.size.height))) }
                if shape == .brush || (normalized.count >= 2 && abs(normalized[0].x - normalized[1].x) > 0.01 && abs(normalized[0].y - normalized[1].y) > 0.01) { onFinish(normalized) }
                points = []
            })
        }.accessibilityLabel("Draw the lighting area on the photo")
    }
}
