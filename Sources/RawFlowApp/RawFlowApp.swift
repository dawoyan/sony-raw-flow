import SwiftUI
import SwiftData
import Catalog
import RawFlowUI

@main
struct RawFlowApp: App {
    private let container: ModelContainer?
    private let startupError: String?

    init() {
        do {
            container = try CatalogStore.makeContainer()
            startupError = nil
        } catch {
            container = nil
            startupError = error.localizedDescription
        }
    }

    var body: some Scene {
        WindowGroup {
            if let container {
                ContentView().modelContainer(container)
            } else {
                ContentUnavailableView("Unable to open catalog", systemImage: "exclamationmark.triangle", description: Text(startupError ?? "Unknown error"))
                    .frame(minWidth: 600, minHeight: 400)
            }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Import Folder…") { post(RawFlowMenuAction.importFolder) }.keyboardShortcut("i", modifiers: [.command, .shift])
                Button("Export Selected…") { post(RawFlowMenuAction.exportSelected) }.keyboardShortcut("e", modifiers: [.command, .shift])
            }
            CommandMenu("Library") {
                Button("Show Library") { post(RawFlowMenuAction.library) }.keyboardShortcut("g", modifiers: [])
                Button("Develop Selected Photo") { post(RawFlowMenuAction.develop) }.keyboardShortcut("d", modifiers: [])
            }
            CommandGroup(replacing: .help) {
                Button("Copy Debug Info") { post(RawFlowMenuAction.copyDebug) }
            }
        }
    }

    private func post(_ name: Notification.Name) {
        NotificationCenter.default.post(name: name, object: nil)
    }
}
