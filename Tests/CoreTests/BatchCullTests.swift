import XCTest
@testable import RawFlowUI

final class BatchCullTests: XCTestCase {
    func observation(_ name: String, _ time: Double?, _ hash: UInt64?, _ sharp: Double, _ penalty: Double = 0) -> BatchCullObservation {
        BatchCullObservation(id: UUID(), filename: name, date: time.map(Date.init(timeIntervalSince1970:)), fingerprint: hash, sharpness: sharp, exposurePenalty: penalty, focusPenalty: 0, reasons: [])
    }
    func testSimilarBurstSuggestsBestWithoutFlaggingDistantPhotos() {
        let a = observation("a.jpg", 100, 0x1234, 5), b = observation("b.jpg", 102, 0x1235, 50)
        let distant = observation("c.jpg", 110, 0x1234, 100)
        let results = BatchCull.suggestions([a,b,distant])
        XCTAssertTrue(results[b.id]!.contains { $0.contains("Suggested best") })
        XCTAssertTrue(results[a.id]!.contains { $0.contains("b.jpg") })
        XCTAssertTrue(results[distant.id]!.isEmpty)
    }
    func testMissingIdentityAndDifferentImagesAreNotGrouped() {
        let a = observation("a", 1, 0, 10), b = observation("b", 2, UInt64.max, 20), c = observation("c", nil, 0, 30)
        let result = BatchCull.suggestions([a,b,c]); XCTAssertTrue(result.values.allSatisfy(\.isEmpty))
    }
    func testExposurePenaltyInfluencesBest() {
        let a = observation("a", 1, 0, 100, 2), b = observation("b", 2, 0, 20)
        let result = BatchCull.suggestions([a,b]); XCTAssertTrue(result[b.id]!.contains { $0.contains("Suggested best") })
    }
}
