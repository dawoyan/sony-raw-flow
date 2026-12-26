import Foundation
import CoreGraphics
import Core

/// Measured skin color of one face, in linear sRGB. Used only to spot a blue light cast and to
/// avoid overexposing a face; it never sets a target brightness, which would lighten dark skin.
public struct SkinTone: Sendable, Equatable {
    public let luminance: Double
    public let blueToGreen: Double
    public let redToGreen: Double

    /// Skin of any tone reflects less blue than green. Close to equal means the light is blue.
    public var blueGain: Double {
        guard blueToGreen > 0.85 else { return 1 }
        return max(0.8, 0.8 / blueToGreen)
    }
    /// Stops this face can be brightened before it starts to lose detail.
    public var headroom: Double { max(0, log2(0.45 / max(0.001, luminance))) }

    public init(luminance: Double, blueToGreen: Double, redToGreen: Double = 1.9) {
        self.luminance = luminance; self.blueToGreen = blueToGreen; self.redToGreen = redToGreen
    }

    /// `face` uses Vision's normalized coordinates, with the origin at the bottom left.
    public static func measure(_ image: CGImage, face: FaceRegion) -> SkinTone? {
        guard let pixels = try? RetouchBitmap.pixels(image, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
        return measure(width: pixels.width, height: pixels.height, rgba: pixels.rgba, face: face)
    }

    static func measure(width: Int, height: Int, rgba: [UInt8], face: FaceRegion) -> SkinTone? {
        guard width > 0, height > 0, width <= Int.max / height, rgba.count >= width * height * 4,
              [face.x, face.y, face.width, face.height].allSatisfy({ $0.isFinite && (-2...2).contains($0) }),
              face.width > 0, face.height > 0 else { return nil }
        // The middle of the face avoids hair and background.
        let left = max(0, Int((face.x + face.width * 0.25) * Double(width)))
        let right = min(width, Int((face.x + face.width * 0.75) * Double(width)))
        let top = max(0, Int((1 - face.y - face.height * 0.75) * Double(height)))
        let bottom = min(height, Int((1 - face.y - face.height * 0.2) * Double(height)))
        guard left < right, top < bottom else { return nil }
        func linear(_ value: UInt8) -> Double {
            let v = Double(value) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        var lumas: [Double] = [], ratios: [Double] = [], reds: [Double] = []
        for y in top..<bottom { for x in left..<right {
            let i = (y * width + x) * 4
            guard max(rgba[i], rgba[i+1], rgba[i+2]) < 250 else { continue }
            let r = linear(rgba[i]), g = linear(rgba[i+1]), b = linear(rgba[i+2])
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            // Eyes, brows and shadows are dark or not reddish.
            guard luma > 0.01, r > g * 1.08 else { continue }
            lumas.append(luma); ratios.append(b / max(1e-6, g)); reds.append(r / max(1e-6, g))
        } }
        guard lumas.count >= 64, lumas.count * 5 >= (right - left) * (bottom - top) else { return nil }
        lumas.sort(); ratios.sort(); reds.sort()
        return SkinTone(luminance: lumas[lumas.count / 2], blueToGreen: ratios[ratios.count / 2], redToGreen: reds[reds.count / 2])
    }
}
