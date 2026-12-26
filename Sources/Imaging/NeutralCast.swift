import Foundation
import CoreGraphics

/// A blue cast shared by most of the pale, low-color areas of a photo, such as fur, snow or a wall.
/// Warm light is left alone, because it usually belongs to the scene.
public struct NeutralCast: Sendable, Equatable {
    public let redToGreen: Double
    public let blueToGreen: Double

    public var redGain: Double { min(1.05, max(0.9, pow(redToGreen, -0.8))) }
    public var blueGain: Double { min(1, max(0.78, pow(blueToGreen, -0.8))) }

    public static func measure(_ image: CGImage) -> NeutralCast? {
        guard let pixels = try? RetouchBitmap.pixels(image, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
        return measure(width: pixels.width, height: pixels.height, rgba: pixels.rgba)
    }

    static func measure(width: Int, height: Int, rgba: [UInt8]) -> NeutralCast? {
        guard width > 0, height > 0, width <= Int.max / height, rgba.count >= width * height * 4 else { return nil }
        let linear = (0..<256).map { value -> Double in
            let v = Double(value) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        // A few hundred thousand samples are plenty for a median.
        let step = max(1, width * height / 200_000)
        var sampled = 0, reds: [Double] = [], blues: [Double] = []
        for pixel in stride(from: 0, to: width * height, by: step) {
            sampled += 1
            let i = pixel * 4
            let r = linear[Int(rgba[i])], g = linear[Int(rgba[i+1])], b = linear[Int(rgba[i+2])]
            let high = max(r, g, b), low = min(r, g, b)
            guard high < 0.93, 0.2126 * r + 0.7152 * g + 0.0722 * b > 0.08, (high - low) / high < 0.35 else { continue }
            reds.append(r / g); blues.append(b / g)
        }
        // Too few pale areas would let one colored object decide.
        guard reds.count >= 200, reds.count * 100 >= sampled * 15 else { return nil }
        reds.sort(); blues.sort()
        let blue = blues[blues.count / 2]
        guard blue > 1.06 else { return nil }
        return NeutralCast(redToGreen: reds[reds.count / 2], blueToGreen: blue)
    }
}
