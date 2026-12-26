import Foundation

enum LibraryGrouping: String, CaseIterable, Identifiable {
    case dateTaken = "Date taken", dateImported = "Date imported", folder = "Folder", type = "File type", rating = "Rating"
    var id: String { rawValue }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case newest = "Newest first", oldest = "Oldest first", name = "Name", rating = "Highest rated"
    var id: String { rawValue }
}

/// The catalog fields the sidebar needs, separate from the catalog so grouping can be tested.
struct LibraryPhoto: Equatable {
    let id: UUID
    let filename: String
    let folder: String
    let kind: String
    let rating: Int
    let captured: Date?
    let imported: Date
}

struct LibraryGroup: Identifiable, Equatable {
    /// Stable while photos come and go, so open groups stay open.
    let id: String
    let title: String
    let items: [LibraryPhoto]

    static func make(_ items: [LibraryPhoto], by grouping: LibraryGrouping, sort: LibrarySort, calendar: Calendar = .current) -> [LibraryGroup] {
        let buckets = Dictionary(grouping: items) { key(for: $0, by: grouping, calendar: calendar) }
        let keys = buckets.keys.sorted { precedes($0, $1, grouping: grouping, sort: sort) }
        return keys.map { key in
            let members = buckets[key] ?? []
            return LibraryGroup(id: grouping.rawValue + "|" + key.text, title: title(for: key, grouping: grouping),
                                items: sorted(members, by: sort, imported: grouping == .dateImported))
        }
    }

    private struct Key: Hashable {
        var text: String
        var date: Date?
    }

    private static func key(for item: LibraryPhoto, by grouping: LibraryGrouping, calendar: Calendar) -> Key {
        switch grouping {
        case .dateTaken: return dayKey(item.captured, calendar: calendar)
        case .dateImported: return dayKey(item.imported, calendar: calendar)
        case .folder: return Key(text: item.folder, date: nil)
        case .type: return Key(text: item.kind, date: nil)
        case .rating: return Key(text: String(item.rating), date: nil)
        }
    }
    private static func dayKey(_ date: Date?, calendar: Calendar) -> Key {
        guard let date else { return Key(text: "none", date: nil) }
        let day = calendar.startOfDay(for: date)
        return Key(text: String(Int(day.timeIntervalSince1970)), date: day)
    }

    private static func precedes(_ left: Key, _ right: Key, grouping: LibraryGrouping, sort: LibrarySort) -> Bool {
        switch grouping {
        case .dateTaken, .dateImported:
            // Undated photos always come last.
            guard let a = left.date else { return false }
            guard let b = right.date else { return true }
            return sort == .oldest ? a < b : a > b
        case .rating:
            return (Int(left.text) ?? 0) > (Int(right.text) ?? 0)
        case .folder, .type:
            let order = left.text.localizedStandardCompare(right.text)
            return order == .orderedSame ? left.text < right.text : order == .orderedAscending
        }
    }

    private static func title(for key: Key, grouping: LibraryGrouping) -> String {
        switch grouping {
        case .dateTaken, .dateImported:
            guard let date = key.date else { return "No date" }
            return date.formatted(date: .abbreviated, time: .omitted)
        case .folder:
            // Imports share the names RAW and Other Originals, so the parent folder is needed too.
            let parts = key.text.split(separator: "/").suffix(2)
            return parts.isEmpty ? "/" : parts.joined(separator: " / ")
        case .type:
            return key.text == "video" ? "Video" : key.text.uppercased()
        case .rating:
            let stars = Int(key.text) ?? 0
            if stars <= 0 { return "Unrated" }
            return stars == 1 ? "1 star" : "\(stars) stars"
        }
    }

    private static func sorted(_ items: [LibraryPhoto], by sort: LibrarySort, imported: Bool) -> [LibraryPhoto] {
        func byName(_ a: LibraryPhoto, _ b: LibraryPhoto) -> Bool {
            let order = a.filename.localizedStandardCompare(b.filename)
            return order == .orderedSame ? a.id.uuidString < b.id.uuidString : order == .orderedAscending
        }
        return items.sorted { a, b in
            switch sort {
            case .name: return byName(a, b)
            case .rating: return a.rating == b.rating ? byName(a, b) : a.rating > b.rating
            case .newest, .oldest:
                let left: Date? = imported ? a.imported : a.captured
                let right: Date? = imported ? b.imported : b.captured
                guard let first = left else { return right == nil && byName(a, b) }
                guard let second = right else { return true }
                if first == second { return byName(a, b) }
                return sort == .oldest ? first < second : first > second
            }
        }
    }
}
