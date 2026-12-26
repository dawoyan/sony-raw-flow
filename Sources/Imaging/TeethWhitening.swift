import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins

/// Whitens teeth inside a mouth region. Lips, gums and tongue share the region but are far redder
/// than teeth, so each pixel is weighted by its own color.
enum TeethWhitening {
    /// From 0 (lips, gums, dark mouth) to 1 (teeth), for linear color.
    static func weight(red: Double, green: Double, blue: Double) -> Double {
        func smoothstep(_ low: Double, _ high: Double, _ value: Double) -> Double {
            let t = max(0, min(1, (value - low) / (high - low)))
            return t * t * (3 - 2 * t)
        }
        let luma = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        return smoothstep(0.03, 0.12, luma) * (1 - smoothstep(1.6, 2.2, red / max(1e-4, green)))
    }

    private static let dimension = 32
    private static let cube: Data = {
        var values: [Float] = []
        values.reserveCapacity(dimension * dimension * dimension * 4)
        let top = Double(dimension - 1)
        for blue in 0..<dimension { for green in 0..<dimension { for red in 0..<dimension {
            let v = Float(weight(red: Double(red) / top, green: Double(green) / top, blue: Double(blue) / top))
            values.append(v); values.append(v); values.append(v); values.append(1)
        } } }
        return values.withUnsafeBufferPointer { Data(buffer: $0) }
    }()

    static func apply(_ image: CIImage, region: CIImage, amount: Double) throws -> CIImage {
        let strength = max(0, min(1, amount))
        let teeth = CIFilter.colorCube()
        teeth.inputImage = image; teeth.cubeDimension = Float(dimension); teeth.cubeData = cube
        let mask = CIFilter.multiplyCompositing()
        mask.inputImage = teeth.outputImage; mask.backgroundImage = region
        let color = CIFilter.colorControls()
        color.inputImage = image; color.saturation = Float(1 - 0.7 * strength)
        let light = CIFilter.exposureAdjust()
        light.inputImage = color.outputImage; light.ev = Float(0.3 * strength)
        let blend = CIFilter.blendWithMask()
        blend.inputImage = light.outputImage; blend.backgroundImage = image; blend.maskImage = mask.outputImage
        guard let result = blend.outputImage else { throw RenderError.cannotRender }
        return result.cropped(to: image.extent)
    }
}
