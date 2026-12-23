import XCTest
import MergeKitRAW
final class RAWDecoderTests: XCTestCase {
    func testCorruptRAWIsRejectedWithoutChangingFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("arw")
        let data = Data([1,2,3,4])
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        XCTAssertThrowsError(try RAWDecoder(url: url))
        XCTAssertEqual(try Data(contentsOf: url), data)
    }
    func testRealRAWFixtureAvailability() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let directory = root.appendingPathComponent("Fixtures/burst")
        let paths = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        guard let first = paths.first(where: { $0.pathExtension.lowercased() == "arw" }) else { throw XCTSkip("No ARW fixtures in Fixtures/burst; real RAW decoding unverified.") }
        _ = try RAWDecoder(url: first)
    }
}
