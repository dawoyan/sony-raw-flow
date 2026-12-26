import XCTest
@testable import RawFlowUI

final class LibraryGroupingTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }
    private func item(_ name: String, day: Int?, hour: Int = 12, folder: String = "/Photos/Trip/RAW", kind: String = "raw", rating: Int = 0, importedDay: Int = 20) -> LibraryPhoto {
        func date(_ day: Int, _ hour: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))! }
        return LibraryPhoto(id: UUID(), filename: name, folder: folder, kind: kind, rating: rating,
                           captured: day.map { date($0, hour) }, imported: date(importedDay, 9))
    }
    private func names(_ groups: [LibraryGroup]) -> [[String]] { groups.map { $0.items.map(\.filename) } }

    func testDaysFollowTheSortAndUndatedPhotosComeLast() {
        let items = [item("none.jpg", day: nil), item("b.arw", day: 10, hour: 15), item("a.arw", day: 10, hour: 8), item("c.arw", day: 12)]
        let newest = LibraryGroup.make(items, by: .dateTaken, sort: .newest, calendar: calendar)
        XCTAssertEqual(names(newest), [["c.arw"], ["b.arw", "a.arw"], ["none.jpg"]])
        XCTAssertEqual(newest.last?.title, "No date")
        let oldest = LibraryGroup.make(items, by: .dateTaken, sort: .oldest, calendar: calendar)
        XCTAssertEqual(names(oldest), [["a.arw", "b.arw"], ["c.arw"], ["none.jpg"]])
        XCTAssertEqual(Set(newest.map(\.id)), Set(oldest.map(\.id)), "Sorting must not change which groups are open")
    }

    func testNameSortIsNaturalAndRatingSortPutsBestFirst() {
        let items = [item("IMG_10.jpg", day: 1, rating: 2), item("IMG_9.jpg", day: 1, rating: 0), item("IMG_2.jpg", day: 1, rating: 5)]
        XCTAssertEqual(names(LibraryGroup.make(items, by: .dateTaken, sort: .name, calendar: calendar)), [["IMG_2.jpg", "IMG_9.jpg", "IMG_10.jpg"]])
        XCTAssertEqual(names(LibraryGroup.make(items, by: .dateTaken, sort: .rating, calendar: calendar)), [["IMG_2.jpg", "IMG_10.jpg", "IMG_9.jpg"]])
    }

    func testFolderTypeAndRatingGroupsKeepEveryPhoto() {
        let items = [item("a.arw", day: 1, folder: "/A/RAW", rating: 3), item("b.arw", day: 2, folder: "/B/RAW"),
                     item("c.jpg", day: 3, folder: "/B/RAW", kind: "jpeg", rating: 3)]
        let folders = LibraryGroup.make(items, by: .folder, sort: .name, calendar: calendar)
        XCTAssertEqual(folders.map(\.title), ["A / RAW", "B / RAW"])
        XCTAssertEqual(LibraryGroup.make(items, by: .type, sort: .name, calendar: calendar).map(\.title), ["JPEG", "RAW"])
        XCTAssertEqual(LibraryGroup.make(items, by: .rating, sort: .name, calendar: calendar).map(\.title), ["3 stars", "Unrated"])
        for grouping in LibraryGrouping.allCases {
            let ids = LibraryGroup.make(items, by: grouping, sort: .newest, calendar: calendar).flatMap { $0.items.map(\.id) }
            XCTAssertEqual(ids.count, items.count)
            XCTAssertEqual(Set(ids), Set(items.map(\.id)))
        }
    }
}
