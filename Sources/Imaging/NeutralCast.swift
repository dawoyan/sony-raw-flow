import Foundation
import CoreGraphics
import Core

/// A blue cast shared by most of the pale, low-color areas of a photo, such as fur, snow or a wall.
/// Warm light is left alone, because it usually belongs to the scene.
public struct NeutralCast: Sendable, Equatable {
    public let redToGreen: Double
    public let blueToGreen: Double

    public var redGain: Double { min(1.05, max(0.9, pow(redToGreen, -0.8))) }
    public var blueGain: Double { min(1, max(0.78, pow(blueToGreen, -0.8))) }

    /// With `animal`, the fur counts as much as the whole photo. It can be lit differently from a
    /// wall behind it, and correcting by the wall alone turned white fur yellow.
    public static func measure(_ image: CGImage, animal: SubjectMaskAdjustment? = nil) -> NeutralCast? {
        guard let pixels = try? RetouchBitmap.pixels(image, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
        return measure(width: pixels.width, height: pixels.height, rgba: pixels.rgba, animal: animal)
    }

    static func measure(width: Int, height: Int, rgba: [UInt8], animal: SubjectMaskAdjustment? = nil) -> NeutralCast? {
        guard let scene = ratios(width: width, height: height, rgba: rgba, inside: nil), scene.blue > 1.06 else { return nil }
        guard let animal, let fur = ratios(width: width, height: height, rgba: rgba, inside: animal) else {
            return NeutralCast(redToGreen: scene.red, blueToGreen: scene.blue)
        }
        return NeutralCast(redToGreen: (scene.red * fur.red).squareRoot(), blueToGreen: (scene.blue * fur.blue).squareRoot())
    }

    /// Median red and blue over green of the pale areas, or nil when there are too few of them.
    private static func ratios(width: Int, height: Int, rgba: [UInt8], inside mask: SubjectMaskAdjustment?) -> (red: Double, blue: Double)? {
        guard width > 0, height > 0, width <= Int.max / height, rgba.count >= width * height * 4 else { return nil }
        if let mask {
            guard mask.width > 0, mask.height > 0, mask.width <= Int.max / mask.height, mask.mask.count == mask.width * mask.height else { return nil }
        }
        let selected = mask.map { [UInt8]($0.mask) } ?? []
        let linear = (0..<256).map { value -> Double in
            let v = Double(value) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        // A few hundred thousand samples are plenty for a median.
        let step = max(1, width * height / 200_000)
        var sampled = 0, reds: [Double] = [], blues: [Double] = []
        for pixel in stride(from: 0, to: width * height, by: step) {
            if let mask {
                let x = pixel % width * mask.width / width, y = pixel / width * mask.height / height
                guard selected[y * mask.width + x] >= 192 else { continue }
            }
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
        return (reds[reds.count / 2], blues[blues.count / 2])
    }
}
