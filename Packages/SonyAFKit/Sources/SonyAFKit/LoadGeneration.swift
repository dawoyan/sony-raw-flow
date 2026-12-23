import Foundation

/// Prevents results from an earlier image request replacing a newer image.
public struct LoadGeneration: Sendable {
    private var current: UInt64 = 0
    public init() {}
    public mutating func begin() -> UInt64 { current &+= 1; return current }
    public func isCurrent(_ token: UInt64) -> Bool { token == current }
}
