import Foundation

/// Part of the photo to keep, normalized with a top-left origin. It is measured
/// after straightening, in a frame the size of the uncropped photo.
public struct CropRegion: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public static let full = CropRegion(x: 0, y: 0, width: 1, height: 1)
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public var isFull: Bool { x < 1e-6 && y < 1e-6 && width > 1 - 1e-6 && height > 1 - 1e-6 }
}

/// Keeps a crop inside the straightened photo, so no empty corners appear.
/// Angles are degrees, clockwise on screen. Sizes are in image pixels.
public enum CropMath {
    public static let minimumSize = 0.05

    public static func isInside(_ crop: CropRegion, degrees: Double, width: Double, height: Double) -> Bool {
        let angle = degrees * .pi / 180, c = cos(angle), s = sin(angle)
        let slack = 1e-6 * max(width, height)
        for (u, v) in [(crop.x, crop.y), (crop.x + crop.width, crop.y), (crop.x, crop.y + crop.height), (crop.x + crop.width, crop.y + crop.height)] {
            let px = (u - 0.5) * width, py = (v - 0.5) * height
            guard abs(c * px + s * py) <= width / 2 + slack, abs(-s * px + c * py) <= height / 2 + slack else { return false }
        }
        return true
    }

    /// Shrink around the crop's center until it fits.
    public static func fitted(_ crop: CropRegion, degrees: Double, width: Double, height: Double) -> CropRegion {
        if isInside(crop, degrees: degrees, width: width, height: height) { return crop }
        var cx = crop.x + crop.width / 2, cy = crop.y + crop.height / 2
        if !isInside(CropRegion(x: cx, y: cy, width: 0, height: 0), degrees: degrees, width: width, height: height) { cx = 0.5; cy = 0.5 }
        func scaled(_ t: Double) -> CropRegion {
            CropRegion(x: cx - crop.width * t / 2, y: cy - crop.height * t / 2, width: crop.width * t, height: crop.height * t)
        }
        return scaled(largest { isInside(scaled($0), degrees: degrees, width: width, height: height) })
    }

    /// Move from a valid crop toward a proposed one, stopping at the photo's edge.
    public static func constrained(from start: CropRegion, to end: CropRegion, degrees: Double, width: Double, height: Double) -> CropRegion {
        if isInside(end, degrees: degrees, width: width, height: height) { return end }
        func between(_ t: Double) -> CropRegion {
            CropRegion(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t,
                       width: start.width + (end.width - start.width) * t, height: start.height + (end.height - start.height) * t)
        }
        return between(largest { isInside(between($0), degrees: degrees, width: width, height: height) })
    }

    /// Largest crop with a pixel aspect ratio that fits inside `region`, sharing its center.
    public static func withRatio(_ ratio: Double, in region: CropRegion, width: Double, height: Double) -> CropRegion {
        guard ratio > 0, width > 0, height > 0 else { return region }
        let normalized = ratio * height / width
        let w = min(region.width, region.height * normalized), h = w / normalized
        return CropRegion(x: region.x + (region.width - w) / 2, y: region.y + (region.height - h) / 2, width: w, height: h)
    }

    private static func largest(_ fits: (Double) -> Bool) -> Double {
        var low = 0.0, high = 1.0
        for _ in 0..<30 {
            let middle = (low + high) / 2
            if fits(middle) { low = middle } else { high = middle }
        }
        return low
    }
}
