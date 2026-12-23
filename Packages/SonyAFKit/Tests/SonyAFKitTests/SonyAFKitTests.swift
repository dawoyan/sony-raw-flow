import XCTest
@testable import SonyAFKit

final class SonyAFKitTests: XCTestCase {
    func synthetic(_ big: Bool = false, frameValid: UInt16 = 1, center: Bool = false) -> Data {
        var b = [UInt8](repeating: 0, count: 800)
        func put(_ at: Int, _ value: UInt32, _ size: Int) {
            for i in 0..<size { let shift = big ? 8 * (size - 1 - i) : 8 * i; b[at+i] = UInt8((value >> shift) & 255) }
        }
        func entry(_ at: Int, _ tag: UInt16, _ type: UInt16, _ count: UInt32, _ value: UInt32) {
            put(at, UInt32(tag), 2); put(at+2, UInt32(type), 2); put(at+4, count, 4); put(at+8, value, 4)
        }
        func inline8(_ at: Int, _ tag: UInt16, _ value: UInt8) {
            entry(at, tag, 1, 1, 0); b[at+8] = value
        }
        func inline16(_ at: Int, _ tag: UInt16, _ value: UInt16) {
            entry(at, tag, 3, 1, 0); put(at+8, UInt32(value), 2)
        }
        b[0] = big ? 0x4d : 0x49; b[1] = b[0]; put(2,42,2); put(4,8,4)
        put(8,4,2)
        entry(10,0x010f,2,5,80); entry(22,0x0110,2,9,90); inline16(34,0x0112,6); entry(46,0x8769,4,1,128)
        b.replaceSubrange(80..<85, with: Array("SONY\0".utf8)); b.replaceSubrange(90..<99, with: Array("ILCE-X1\0\0".utf8))
        put(128,1,2); entry(130,0x927c,7,160,256)
        b.replaceSubrange(256..<265, with: Array("SONY DSC ".utf8)); put(268,11,2)
        inline8(270,0x201b,3); inline8(282,0x201c,3)
        entry(294,0x201d,3,2,0); put(302,22,2); put(304,33,2)
        inline8(306,0x2021,1); entry(318,0x2027,3,4,500); entry(330,0x204a,3,4,510); entry(342,0x2037,3,3,520)
        inline16(354,0xb049,2); inline16(366,0xb04a,42)
        entry(378,0x2010,7,999999,UInt32.max); entry(390,0x9401,7,999999,UInt32.max)
        for (i,v) in [1000,800,center ? 500 : 300,center ? 400 : 200].enumerated() { put(500+i*2,UInt32(v),2) }
        for (i,v) in [1000,800,400,300].enumerated() { put(510+i*2,UInt32(v),2) }
        for (i,v) in [UInt16(80),60,frameValid].enumerated() { put(520+i*2,UInt32(v),2) }
        return Data(b)
    }
    func read(_ data: Data, extension ext: String = "arw") throws -> SonyAFResult {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        return SonyAFReader.read(url: url)
    }
    func testBothByteOrdersAndTags() throws {
        for big in [false, true] {
            let r = try read(synthetic(big))
            XCTAssertEqual(r.info.make, "SONY"); XCTAssertEqual(r.info.model, "ILCE-X1")
            XCTAssertEqual(r.info.orientation, 6)
            XCTAssertEqual(r.info.focusMode?.value, .named("AF-C")); XCTAssertEqual(r.info.areaMode?.value, .named("Flexible Spot"))
            XCTAssertEqual(r.info.tracking?.value, .named("Face tracking")); XCTAssertEqual(r.info.releaseMode?.value, .named("Continuous"))
            XCTAssertEqual(r.info.sequenceNumber?.value, 42); XCTAssertEqual(r.info.flexibleSpot?.value, [22,33])
            XCTAssertEqual(r.info.focusPoint?.value, AFPoint(x: 0.3, y: 0.25)); XCTAssertEqual(r.info.focusPoint?.sourceTag, 0x2027)
            XCTAssertEqual(r.info.focusFrame?.value.width ?? 0, 0.08, accuracy: 1e-9)
        }
    }
    func testJPEGAndFallbacks() throws {
        let tiff = synthetic(); let length = tiff.count + 8
        var jpeg = Data([0xff,0xd8,0xff,0xe1,UInt8(length >> 8),UInt8(length & 255),0x45,0x78,0x69,0x66,0,0]); jpeg.append(tiff)
        XCTAssertNotNil(try read(jpeg, extension: "jpg").info.focusPoint)
        XCTAssertNil(try read(synthetic(frameValid: 0)).info.focusFrame)
        let center = try read(synthetic(center: true)); XCTAssertTrue(center.info.isPossiblyDefaultCenter); XCTAssertEqual(center.info.focusPoint?.confidence, .low)
        var fallback = synthetic(); fallback[318] = 0; fallback[319] = 0
        XCTAssertEqual(try read(fallback).info.focusPoint?.sourceTag, 0x204a)
        var unknown = synthetic(); unknown[278] = 99
        XCTAssertEqual(try read(unknown).info.focusMode?.value, .unknown(99))
    }
    func testOrientationsAndCrop() {
        let p = AFPoint(x: 0.2, y: 0.3)
        let expected: [(Double, Double)] = [(0.2,0.3),(0.8,0.3),(0.8,0.7),(0.2,0.7),(0.3,0.2),(0.7,0.2),(0.7,0.8),(0.3,0.8)]
        for (i, e) in expected.enumerated() {
            let mapped = AFCoordinateMapper.map(p, orientation: i+1, crop: AFRect(x: 0.1,y: 0.1,width: 0.8,height: 0.8))
            XCTAssertEqual(mapped?.x ?? -1, (e.0-0.1)/0.8, accuracy: 1e-8)
            XCTAssertEqual(mapped?.y ?? -1, (e.1-0.1)/0.8, accuracy: 1e-8)
        }
        XCTAssertNil(AFCoordinateMapper.map(p, orientation: 9))
    }
    func testTruncationAndMutations() throws {
        let source = synthetic()
        for n in [0,1,7,8,31,128,267,400,799] { XCTAssertFalse(try read(source.prefix(n)).warnings.isEmpty) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("arw")
        defer { try? FileManager.default.removeItem(at: url) }
        var state: UInt64 = 1
        for _ in 0..<10_000 {
            state = state &* 6364136223846793005 &+ 1
            var mutated = source
            let index = Int((state >> 16) % UInt64(mutated.count))
            mutated[index] ^= UInt8(truncatingIfNeeded: state >> 32)
            try mutated.write(to: url)
            _ = SonyAFReader.read(url: url)
        }
    }
    func testUnsupportedHEIF() throws { XCTAssertTrue(try read(Data(), extension: "heic").warnings.first?.contains("unsupported") == true) }
    func testMalformedOffsetsAndIFDLoops() throws {
        var bad = synthetic(); bad[54] = 0xff; bad[55] = 0xff; bad[56] = 0xff; bad[57] = 0xff
        XCTAssertFalse(try read(bad).warnings.isEmpty)
        var loop = synthetic(); loop[54] = 8; loop[55] = 0; loop[56] = 0; loop[57] = 0
        XCTAssertFalse(try read(loop).warnings.isEmpty)
        var count = synthetic(); count[268] = 0xff; count[269] = 0xff
        XCTAssertFalse(try read(count).warnings.isEmpty)
        XCTAssertTrue(SonyMakerNoteReader.isSkipped(0x2010)); XCTAssertTrue(SonyMakerNoteReader.isSkipped(0x900b)); XCTAssertTrue(SonyMakerNoteReader.isSkipped(0x9050))
        for tag in UInt16(0x9400)...UInt16(0x94ff) { XCTAssertTrue(SonyMakerNoteReader.isSkipped(tag)) }
    }

    func testStandardExifAndRawProvenance() throws {
        var d = synthetic()
        func put(_ at: Int, _ value: UInt32, _ size: Int) {
            for i in 0..<size { d[at+i] = UInt8((value >> (8*i)) & 255) }
        }
        func entry(_ at: Int, _ tag: UInt32, _ type: UInt32, _ count: UInt32, _ value: UInt32) {
            put(at, tag, 2); put(at+2, type, 2); put(at+4, count, 4); put(at+8, value, 4)
        }
        put(128, 7, 2)
        entry(142, 0x829a, 5, 1, 540); entry(154, 0x829d, 5, 1, 548)
        entry(166, 0x920a, 5, 1, 556); entry(178, 0x8827, 3, 1, 800)
        entry(190, 0xa434, 2, 7, 564); entry(202, 0x9003, 2, 6, 572)
        put(540,1,4); put(544,250,4); put(548,28,4); put(552,10,4); put(556,50,4); put(560,1,4)
        d.replaceSubrange(564..<571, with: Array("Lens X\0".utf8))
        d.replaceSubrange(572..<578, with: Array("2026!\0".utf8))
        let r = try read(d)
        XCTAssertEqual(r.info.shutter ?? 0, 1.0/250, accuracy: 1e-10)
        XCTAssertEqual(r.info.aperture ?? 0, 2.8, accuracy: 1e-10)
        XCTAssertEqual(r.info.focalLength, 50); XCTAssertEqual(r.info.iso, 800)
        XCTAssertEqual(r.info.lens, "Lens X"); XCTAssertEqual(r.info.date, "2026!")
        XCTAssertEqual(r.info.metadataSources["shutter"]?.tag, 0x829a)
    }
    func testRotationAndInvalidPoints() {
        let p = AFCoordinateMapper.map(AFPoint(x: 0.75, y: 0.5), orientation: 1, rotationRadians: .pi/2)
        XCTAssertEqual(p?.x ?? -1, 0.5, accuracy: 1e-8)
        XCTAssertEqual(p?.y ?? -1, 0.75, accuracy: 1e-8)
        XCTAssertNil(AFCoordinateMapper.map(AFPoint(x: -0.1, y: 0.5), orientation: 1))
        XCTAssertNil(AFCoordinateMapper.map(AFPoint(x: 0.1, y: 0.1), orientation: 1, crop: AFRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)))
    }

}
