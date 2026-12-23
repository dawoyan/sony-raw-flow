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

/// Coordinates use a top-left origin. Crop is in oriented normalized coordinates.
public enum AFCoordinateMapper {
    public static func map(_ point: AFPoint, orientation: Int, crop: AFRect = AFRect(x: 0, y: 0, width: 1, height: 1), rotationRadians: Double = 0) -> AFPoint? {
        guard point.x.isFinite, point.y.isFinite, (0...1).contains(point.x), (0...1).contains(point.y), crop.width > 0, crop.height > 0, crop.x.isFinite, crop.y.isFinite, crop.width.isFinite, crop.height.isFinite, rotationRadians.isFinite else { return nil }
        let x = point.x, y = point.y
        let p: AFPoint
        switch orientation {
        case 1: p = AFPoint(x: x, y: y)
        case 2: p = AFPoint(x: 1-x, y: y)
        case 3: p = AFPoint(x: 1-x, y: 1-y)
        case 4: p = AFPoint(x: x, y: 1-y)
        case 5: p = AFPoint(x: y, y: x)
        case 6: p = AFPoint(x: 1-y, y: x)
        case 7: p = AFPoint(x: 1-y, y: 1-x)
        case 8: p = AFPoint(x: y, y: 1-x)
        default: return nil
        }
        let cx = (p.x - crop.x) / crop.width - 0.5, cy = (p.y - crop.y) / crop.height - 0.5
        let c = cos(rotationRadians), s = sin(rotationRadians)
        let out = AFPoint(x: 0.5 + cx*c - cy*s, y: 0.5 + cx*s + cy*c)
        guard (0...1).contains(out.x), (0...1).contains(out.y) else { return nil }
        return out
    }
}
