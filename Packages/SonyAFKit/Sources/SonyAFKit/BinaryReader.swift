import Foundation

enum ParseError: Error { case truncated, invalid, limit }
enum ByteOrder { case little, big }

/// Random-access metadata reader. No single read exceeds 1 MiB and the total
/// read budget is bounded, regardless of file size or attacker-controlled counts.
final class BinaryReader {
    let handle: FileHandle
    let size: UInt64
    private var budget = 4 * 1024 * 1024
    init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        size = try handle.seekToEnd()
    }
    deinit { try? handle.close() }
    func read(_ offset: UInt64, _ count: Int) throws -> Data {
        guard count >= 0, count <= 1024 * 1024, count <= budget,
              offset <= size, UInt64(count) <= size - offset else { throw ParseError.truncated }
        budget -= count
        try handle.seek(toOffset: offset)
        guard let data = try handle.read(upToCount: count), data.count == count else { throw ParseError.truncated }
        return data
    }
}

func number(_ data: Data, _ index: Int, _ count: Int, _ order: ByteOrder) throws -> UInt32 {
    guard index >= 0, count > 0, count <= 4, index <= data.count, count <= data.count - index else { throw ParseError.truncated }
    var value: UInt32 = 0
    for i in 0..<count {
        let byte = UInt32(data[data.startIndex + index + i])
        if order == .little { value |= byte << (8 * i) } else { value = (value << 8) | byte }
    }
    return value
}
