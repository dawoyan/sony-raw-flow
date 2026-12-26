import Foundation
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Core

/// Whitens teeth inside a mouth. Teeth are much less red than the same person's skin, and lips and
/// gums are redder, so each pixel is weighted by comparing it with that skin. A fixed limit does not
/// work: it missed teeth in dark photos.
public enum TeethWhitening {
    /// Teeth at least this part of the mouth; less is a highlight on closed lips.
    private static let minimumShare = 0.04

    /// From 0 (lips, gums, dark mouth) to 1 (teeth), for linear sRGB. `skin` is red over green.
    static func weight(red: Double, green: Double, blue: Double, skin: Double) -> Double {
        let luma = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        return smoothstep(0.005, 0.02, luma) * (1 - smoothstep(0.72 * skin, 0.92 * skin, red / max(1e-4, green)))
    }
    private static func smoothstep(_ low: Double, _ high: Double, _ value: Double) -> Double {
        let t = max(0, min(1, (value - low) / max(1e-9, high - low)))
        return t * t * (3 - 2 * t)
    }

    /// Nil when no teeth show. `mouth` uses Vision's normalized coordinates.
    public static func find(_ image: CGImage, mouth: FaceRegion, skin: SkinTone) -> TeethRegion? {
        guard let pixels = try? RetouchBitmap.pixels(image, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
        return find(width: pixels.width, height: pixels.height, rgba: pixels.rgba, mouth: mouth, skin: skin)
    }

    static func find(width: Int, height: Int, rgba: [UInt8], mouth: FaceRegion, skin: SkinTone) -> TeethRegion? {
        guard width > 0, height > 0, width <= Int.max / height, rgba.count >= width * height * 4,
              [mouth.x, mouth.y, mouth.width, mouth.height].allSatisfy({ $0.isFinite && (-2...2).contains($0) }),
              mouth.width > 0, mouth.height > 0 else { return nil }
        let centerX = (mouth.x + mouth.width / 2) * Double(width), centerY = (1 - mouth.y - mouth.height / 2) * Double(height)
        let radiusX = mouth.width * Double(width) / 2, radiusY = mouth.height * Double(height) / 2
        let left = max(0, Int(centerX - radiusX)), right = min(width, Int(centerX + radiusX) + 1)
        let top = max(0, Int(centerY - radiusY)), bottom = min(height, Int(centerY + radiusY) + 1)
        guard left < right, top < bottom else { return nil }
        func linear(_ value: UInt8) -> Double {
            let v = Double(value) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        var inside = 0, teeth = 0
        for y in top..<bottom { for x in left..<right {
            let dx = (Double(x) + 0.5 - centerX) / radiusX, dy = (Double(y) + 0.5 - centerY) / radiusY
            guard dx * dx + dy * dy < 1 else { continue }
            inside += 1
            let i = (y * width + x) * 4
            let r = linear(rgba[i]), g = linear(rgba[i+1]), b = linear(rgba[i+2])
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            if luma > skin.luminance * 0.15, weight(red: r, green: g, blue: b, skin: skin.redToGreen) > 0.5 { teeth += 1 }
        } }
        guard inside >= 30, Double(teeth) >= Double(inside) * minimumShare else { return nil }
        return TeethRegion(area: mouth, skinRedness: skin.redToGreen)
    }

    static func apply(_ image: CIImage, regions: [TeethRegion], amount: Double) throws -> CIImage {
        let strength = max(0, min(1, amount))
        var output = image
        for region in regions {
            guard let area = mouthMask(region.area, bounds: image.extent) else { continue }
            let teeth = CIFilter.colorCube()
            teeth.inputImage = image; teeth.cubeDimension = Float(dimension); teeth.cubeData = cube(skin: region.skinRedness)
            let mask = CIFilter.multiplyCompositing()
            mask.inputImage = teeth.outputImage; mask.backgroundImage = area
            let color = CIFilter.colorControls()
            color.inputImage = output; color.saturation = Float(1 - 0.8 * strength)
            let light = CIFilter.exposureAdjust()
            light.inputImage = color.outputImage; light.ev = Float(0.8 * strength)
            let blend = CIFilter.blendWithMask()
            blend.inputImage = light.outputImage; blend.backgroundImage = output; blend.maskImage = mask.outputImage
            guard let result = blend.outputImage else { throw RenderError.cannotRender }
            output = result.cropped(to: image.extent)
        }
        return output
    }

    /// An ellipse that stays at full strength almost to the corners of the mouth.
    private static func mouthMask(_ area: FaceRegion, bounds: CGRect) -> CIImage? {
        let width = CGFloat(area.width) * bounds.width, height = CGFloat(area.height) * bounds.height
        guard width > 0, height > 0 else { return nil }
        let stretch = height / width
        let centerX = bounds.minX + CGFloat(area.x + area.width / 2) * bounds.width
        let centerY = bounds.minY + CGFloat(area.y + area.height / 2) * bounds.height
        let radial = CIFilter.radialGradient()
        radial.center = CGPoint(x: centerX, y: centerY / stretch)
        radial.radius0 = Float(width * 0.38); radial.radius1 = Float(width * 0.5)
        radial.color0 = .white; radial.color1 = .black
        return radial.outputImage?.transformed(by: CGAffineTransform(scaleX: 1, y: stretch)).cropped(to: bounds)
    }

    private static let dimension = 32
    private static func cube(skin: Double) -> Data {
        var values: [Float] = []
        values.reserveCapacity(dimension * dimension * dimension * 4)
        let top = Double(dimension - 1)
        for blue in 0..<dimension { for green in 0..<dimension { for red in 0..<dimension {
            // The renderer works in Display P3; skin was measured in sRGB.
            let r = Double(red) / top, g = Double(green) / top, b = Double(blue) / top
            let v = Float(weight(red: max(0, 1.2249 * r - 0.2249 * g), green: max(0, 1.0420 * g - 0.0420 * r),
                                 blue: max(0, 1.0982 * b - 0.0786 * g - 0.0196 * r), skin: skin))
            values.append(v); values.append(v); values.append(v); values.append(1)
        } } }
        return values.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}
