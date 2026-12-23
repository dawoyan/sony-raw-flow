import Foundation

public enum AFConfidence: String, Sendable { case high, medium, low }
public struct AFValue<Value: Sendable>: Sendable {
    public let value: Value
    public let rawValues: [UInt32]
    public let sourceTag: UInt16
    public let confidence: AFConfidence
    public init(_ value: Value, rawValues: [UInt32], sourceTag: UInt16, confidence: AFConfidence = .medium) {
        self.value = value; self.rawValues = rawValues; self.sourceTag = sourceTag; self.confidence = confidence
    }
}
public enum AFMode: Equatable, Sendable {
    case named(String), unknown(UInt32)
}
public enum EyeAFStatus: Sendable { case unknown }
public struct AFPoint: Equatable, Sendable {
    public let x: Double, y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}
public struct AFRect: Equatable, Sendable {
    public let x: Double, y: Double, width: Double, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) { self.x = x; self.y = y; self.width = width; self.height = height }
}
public struct AFSource: Sendable {
    public let tag: UInt16
    public let rawBytes: [UInt8]
    public let confidence: AFConfidence
}
public struct SonyAFInfo: Sendable {
    public var metadataSources: [String: AFSource] = [:]
    public var rawSonyTags: [UInt16: [UInt32]] = [:]
    public var make: String?, model: String?, lens: String?, date: String?
    public var orientation: Int?
    public var focalLength: Double?, aperture: Double?, shutter: Double?, iso: Double?
    public var focusMode: AFValue<AFMode>?, areaMode: AFValue<AFMode>?, tracking: AFValue<AFMode>?, releaseMode: AFValue<AFMode>?, sequenceNumber: AFValue<UInt32>?
    public var flexibleSpot: AFValue<[UInt32]>?
    public var focusPoint: AFValue<AFPoint>?, focusFrame: AFValue<AFRect>?
    public var isPossiblyDefaultCenter = false
    public let eyeAFStatus: EyeAFStatus = .unknown
    public init() {}
}
public struct SonyAFResult: Sendable {
    public var info: SonyAFInfo
    public var warnings: [String]
    public init(info: SonyAFInfo = SonyAFInfo(), warnings: [String] = []) { self.info = info; self.warnings = warnings }
}

/// Compatibility wrapper for normalized square coordinates.
public enum AFCoordinateMapper {
    public static func map(_ point: AFPoint, orientation: Int, crop: AFRect = AFRect(x: 0, y: 0, width: 1, height: 1), rotationRadians: Double = 0) -> AFPoint? {
        guard (0...1).contains(point.x), (0...1).contains(point.y) else { return nil }
        let extent = abs(cos(rotationRadians)) + abs(sin(rotationRadians))
        guard let transform = ImageTransform(sensorSize: AFSize(width: 1, height: 1), viewSize: AFSize(width: extent*crop.width, height: extent*crop.height), orientation: orientation, rotationRadians: rotationRadians, crop: crop), let p = transform.forward(point) else { return nil }
        return AFPoint(x: p.x/(extent*crop.width), y: p.y/(extent*crop.height))
    }
}
