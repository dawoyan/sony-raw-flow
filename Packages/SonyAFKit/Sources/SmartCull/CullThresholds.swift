import Foundation

public struct CullThresholds: Sendable {
    /// Provisional Laplacian variance on 8-bit luminance. Not calibrated on photos.
    public var sharpness: Double = 35
    public init() {}
}
