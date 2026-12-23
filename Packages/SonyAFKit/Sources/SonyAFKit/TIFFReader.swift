import Foundation

struct TIFFEntry {
    let tag: UInt16, type: UInt16
    let count: UInt32
    let valueBytes: Data
    let order: ByteOrder
    func integers() throws -> [UInt32] {
        let size: Int
        switch type { case 1, 7: size = 1; case 3: size = 2; case 4: size = 4; default: throw ParseError.invalid }
        guard count <= 4096, Int(count) <= valueBytes.count / size else { throw ParseError.limit }
        return try (0..<Int(count)).map { try number(valueBytes, $0 * size, size, order) }
    }
    func string() -> String? {
        guard type == 2 else { return nil }
        return String(data: valueBytes.prefix { $0 != 0 }, encoding: .ascii)
    }
    func rational() -> Double? {
        guard type == 5, count >= 1, let a = try? number(valueBytes, 0, 4, order), let b = try? number(valueBytes, 4, 4, order), b != 0 else { return nil }
        return Double(a) / Double(b)
    }
}

final class TIFFReader {
    let file: BinaryReader, base: UInt64, end: UInt64, order: ByteOrder, firstIFD: UInt32
    private var visited = Set<UInt64>()
    init(file: BinaryReader, base: UInt64, end: UInt64) throws {
        guard base <= end, end <= file.size, end - base >= 8 else { throw ParseError.truncated }
        self.file = file; self.base = base; self.end = end
        let header = try file.read(base, 8)
        if header[0] == 0x49 && header[1] == 0x49 { order = .little }
        else if header[0] == 0x4d && header[1] == 0x4d { order = .big }
        else { throw ParseError.invalid }
        guard try number(header, 2, 2, order) == 42 else { throw ParseError.invalid }
        firstIFD = try number(header, 4, 4, order)
    }
    func absolute(_ offset: UInt32, count: UInt64) throws -> UInt64 {
        guard UInt64(offset) <= end - base, count <= end - base - UInt64(offset) else { throw ParseError.truncated }
        return base + UInt64(offset)
    }
    func readIFD(at offset: UInt32, allowed: Set<UInt16>, skip: (UInt16) -> Bool = { _ in false }) throws -> (entries: [UInt16: TIFFEntry], next: UInt32) {
        let pos = try absolute(offset, count: 2)
        guard visited.insert(pos).inserted, visited.count <= 16 else { throw ParseError.limit }
        let count = Int(try number(file.read(pos, 2), 0, 2, order))
        guard count <= 512 else { throw ParseError.limit }
        let length = count * 12 + 4
        guard UInt64(length + 2) <= end - pos else { throw ParseError.truncated }
        let block = try file.read(pos + 2, length)
        var entries: [UInt16: TIFFEntry] = [:]
        for i in 0..<count {
            let p = i * 12
            let tag = UInt16(try number(block, p, 2, order))
            // Skipped tags are never dereferenced, even when their offsets are malformed.
            guard !skip(tag), allowed.contains(tag) else { continue }
            let type = UInt16(try number(block, p + 2, 2, order)), n = try number(block, p + 4, 4, order)
            let unit: UInt64
            switch type { case 1, 2, 7: unit = 1; case 3: unit = 2; case 4, 9: unit = 4; case 5, 10: unit = 8; default: continue }
            let bytes = UInt64(n) * unit
            if tag == 0x927c {
                entries[tag] = TIFFEntry(tag: tag, type: type, count: n, valueBytes: block.subdata(in: (p + 8)..<(p + 12)), order: order)
                continue
            }
            guard bytes <= 65536 else { continue }
            let value: Data
            if bytes <= 4 { value = block.subdata(in: (p + 8)..<(p + 8 + Int(bytes))) }
            else {
                let valueOffset = try number(block, p + 8, 4, order)
                guard let absolute = try? absolute(valueOffset, count: bytes), let data = try? file.read(absolute, Int(bytes)) else { continue }
                value = data
            }
            entries[tag] = TIFFEntry(tag: tag, type: type, count: n, valueBytes: value, order: order)
        }
        return (entries, try number(block, count * 12, 4, order))
    }
}
