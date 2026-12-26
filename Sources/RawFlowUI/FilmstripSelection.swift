import SwiftUI
import AppKit
import Imaging

struct ClickMenuItem {
    let title: String
    var isEnabled = true
    let action: () -> Void
}

/// Reports clicks with their modifier keys and shows a right-click menu. SwiftUI
/// buttons ignore Control-click, because macOS treats it as a secondary click.
struct ModifierClickArea: NSViewRepresentable {
    var onClick: (NSEvent.ModifierFlags) -> Void
    var onDoubleClick: (() -> Void)?
    var menuItems: () -> [ClickMenuItem] = { [] }
    func makeNSView(context: Context) -> ClickView { ClickView() }
    func updateNSView(_ view: ClickView, context: Context) {
        view.onClick = onClick; view.onDoubleClick = onDoubleClick; view.menuItems = menuItems
    }

    final class ClickView: NSView {
        var onClick: (NSEvent.ModifierFlags) -> Void = { _ in }
        var onDoubleClick: (() -> Void)?
        var menuItems: () -> [ClickMenuItem] = { [] }
        private var handledEvent = -1
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { handle(event) }
        override func rightMouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) { handle(event) } else { super.rightMouseDown(with: event) }
        }
        /// Control-click selects, so only a real right-click opens the menu.
        override func menu(for event: NSEvent) -> NSMenu? {
            guard event.type == .rightMouseDown, !event.modifierFlags.contains(.control) else { return nil }
            let items = menuItems()
            guard !items.isEmpty else { return nil }
            let menu = NSMenu()
            menu.autoenablesItems = false
            for item in items { menu.addItem(ActionMenuItem(item)) }
            return menu
        }
        private func handle(_ event: NSEvent) {
            guard event.eventNumber != handledEvent else { return }
            handledEvent = event.eventNumber
            // Leave any text field, so letter shortcuts act on the photo.
            window?.makeFirstResponder(nil)
            if event.clickCount == 2, let onDoubleClick, event.modifierFlags.intersection([.shift, .control, .command]).isEmpty { onDoubleClick() }
            else { onClick(event.modifierFlags) }
        }
    }

    private final class ActionMenuItem: NSMenuItem {
        private let handler: () -> Void
        init(_ item: ClickMenuItem) {
            handler = item.action
            super.init(title: item.title, action: #selector(run), keyEquivalent: "")
            target = self; isEnabled = item.isEnabled
        }
        @available(*, unavailable) required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }
        @objc private func run() { handler() }
    }
}

struct FilmstripSelectable: ViewModifier {
    let isSelected: Bool
    let onClick: (NSEvent.ModifierFlags) -> Void
    var onDoubleClick: (() -> Void)?
    var menuItems: () -> [ClickMenuItem] = { [] }
    func body(content: Content) -> some View {
        content
            .overlay { if isSelected { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.orange, lineWidth: 2) } }
            .overlay { ModifierClickArea(onClick: onClick, onDoubleClick: onDoubleClick, menuItems: menuItems) }
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .help("Control- or Command-click to select several photos; Shift-click to select a range; right-click for more")
    }
}

/// Selection rules, separate from the view so they can be tested.
struct FilmstripSelection: Equatable {
    private(set) var ids: Set<UUID> = []
    private var anchor: UUID?

    /// Right-clicking inside a selection acts on all of it, and elsewhere on one photo.
    func targets(for id: UUID) -> Set<UUID> { ids.contains(id) ? ids : [id] }

    mutating func clear() { ids.removeAll(); anchor = nil }

    /// Control/Command-click. The open photo joins when a new selection begins.
    mutating func toggle(_ id: UUID, open: UUID, selectable: [UUID]) {
        guard selectable.contains(id) else { return }
        if ids.isEmpty, id != open, selectable.contains(open) { ids.insert(open) }
        if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
        anchor = id
    }

    /// Shift-click selects everything between the last clicked (or open) photo and this one.
    mutating func extend(to id: UUID, open: UUID, selectable: [UUID]) {
        guard let end = selectable.firstIndex(of: id) else { return }
        let origin = anchor ?? open
        let start = selectable.firstIndex(of: origin) ?? end
        ids = Set(selectable[min(start, end)...max(start, end)])
        anchor = selectable[start]
    }
}

@MainActor final class MergeController: ObservableObject {
    @Published private(set) var isMerging = false
    @Published private(set) var status = ""
    @Published var message = ""
    private var task: Task<Void, Never>?

    /// `save` runs on the main actor, and only if the merge was not cancelled.
    func start(_ sources: [MergeSource], mode: MergeMode, write: @escaping @Sendable (MergedPhoto) throws -> Void,
               save: @escaping @MainActor (MergedPhoto) throws -> Void, failed: @escaping @MainActor (String) -> Void) {
        guard !isMerging else { return }
        isMerging = true; status = "Preparing…"; message = ""
        task = Task { [self] in
            defer { isMerging = false; status = ""; task = nil }
            let report: @Sendable (String) -> Void = { [weak self] text in
                Task { @MainActor [weak self] in if self?.isMerging == true { self?.status = text } }
            }
            let worker = Task.detached(priority: .userInitiated) { () throws -> MergedPhoto in
                let photo = try PhotoMerger.merge(sources, mode: mode, progress: report)
                report("Saving…")
                try write(photo)
                return photo
            }
            do {
                let photo = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                try save(photo)
            } catch is CancellationError {
                message = "Merge cancelled."
            } catch { failed(error.localizedDescription) }
        }
    }
    func cancel() { task?.cancel() }
}
