import SwiftUI
import AppKit
import Catalog
import Core

/// Every imported photo, in groups that open and close. Library filters do not apply here.
struct LibrarySidebar: View {
    let assets: [CatalogAsset]
    let selectedID: UUID?
    let selection: Set<UUID>
    let busy: Bool
    @Binding var collapsed: Set<String>
    let onShowLibrary: () -> Void
    let onImport: () -> Void
    /// Photo, modifier keys, and the sidebar order used for range selection.
    let onClick: (CatalogAsset, NSEvent.ModifierFlags, [UUID]) -> Void
    let onOpen: (CatalogAsset) -> Void
    let menuItems: (CatalogAsset) -> [ClickMenuItem]
    @AppStorage("RawFlow.sidebar.grouping") private var grouping: LibraryGrouping = .dateTaken
    @AppStorage("RawFlow.sidebar.sort") private var sort: LibrarySort = .newest

    init(assets: [CatalogAsset], selectedID: UUID?, selection: Set<UUID>, busy: Bool, collapsed: Binding<Set<String>>,
         onShowLibrary: @escaping () -> Void, onImport: @escaping () -> Void,
         onClick: @escaping (CatalogAsset, NSEvent.ModifierFlags, [UUID]) -> Void,
         onOpen: @escaping (CatalogAsset) -> Void, menuItems: @escaping (CatalogAsset) -> [ClickMenuItem]) {
        self.assets = assets; self.selectedID = selectedID; self.selection = selection; self.busy = busy
        _collapsed = collapsed
        self.onShowLibrary = onShowLibrary; self.onImport = onImport
        self.onClick = onClick; self.onOpen = onOpen; self.menuItems = menuItems
    }

    private func makeGroups() -> [LibraryGroup] {
        let items = assets.map { asset in
            LibraryPhoto(id: asset.id, filename: asset.filename, folder: asset.sourceURL.deletingLastPathComponent().path,
                        kind: asset.mediaKind, rating: asset.rating, captured: asset.captureDate, imported: asset.importedAt)
        }
        return LibraryGroup.make(items, by: grouping, sort: sort)
    }

    var body: some View {
        let groups = makeGroups()
        let lookup = Dictionary(assets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let order = groups.flatMap { group in group.items.map(\.id) }
        List {
            Button { onShowLibrary() } label: { Label("Library", systemImage: "photo.on.rectangle") }.disabled(busy)
            Button { onImport() } label: { Label("Import folder…", systemImage: "square.and.arrow.down") }.disabled(busy)
            if !assets.isEmpty {
                Section("All photos (\(assets.count))") {
                    controls(groups)
                    ForEach(groups) { group in
                        groupRow(group, lookup: lookup, order: order)
                    }
                }
            }
        }
    }

    @ViewBuilder private func controls(_ groups: [LibraryGroup]) -> some View {
        Picker("Group", selection: $grouping) {
            ForEach(LibraryGrouping.allCases) { value in Text(value.rawValue).tag(value) }
        }
        Picker("Sort", selection: $sort) {
            ForEach(LibrarySort.allCases) { value in Text(value.rawValue).tag(value) }
        }
        HStack {
            Button("Expand all") { collapsed.subtract(groups.map(\.id)) }
            Button("Collapse all") { collapsed.formUnion(groups.map(\.id)) }
        }.buttonStyle(.link).font(.caption)
    }

    private func groupRow(_ group: LibraryGroup, lookup: [UUID: CatalogAsset], order: [UUID]) -> some View {
        let isOpen = Binding<Bool>(get: { !collapsed.contains(group.id) },
                                   set: { open in if open { collapsed.remove(group.id) } else { collapsed.insert(group.id) } })
        return DisclosureGroup(isExpanded: isOpen) {
            ForEach(group.items, id: \.id) { item in
                if let asset = lookup[item.id] { photoRow(asset, order: order) }
            }
        } label: {
            HStack {
                Text(verbatim: group.title).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(verbatim: "\(group.items.count)").foregroundStyle(.secondary).monospacedDigit()
            }
            .contentShape(Rectangle())
            .onTapGesture { isOpen.wrappedValue.toggle() }
            .help(group.title)
        }
    }

    private func photoRow(_ asset: CatalogAsset, order: [UUID]) -> some View {
        let highlighted: Bool = selectedID == asset.id || selection.contains(asset.id)
        return HStack(spacing: 6) {
            Thumbnail(url: asset.sourceURL, source: nil, bookmark: asset.bookmark, height: 26, maxSize: 80).frame(width: 38)
            Text(verbatim: asset.filename).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if asset.rating > 0 { Text(verbatim: "\(asset.rating)★").font(.caption).foregroundStyle(Color.yellow) }
            if asset.flag == PickFlag.picked.rawValue { Image(systemName: "flag.fill").font(.caption).foregroundStyle(Color.green) }
            if asset.flag == PickFlag.rejected.rawValue { Image(systemName: "xmark.circle.fill").font(.caption).foregroundStyle(Color.red) }
        }
        .padding(.horizontal, 4).padding(.vertical, 2)
        .background(highlighted ? Color.accentColor.opacity(0.4) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        .overlay {
            ModifierClickArea(onClick: { flags in onClick(asset, flags, order) }, onDoubleClick: { onOpen(asset) }, menuItems: { menuItems(asset) })
        }
        .help(asset.filename)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .accessibilityAction { onClick(asset, [], order) }
    }
}
