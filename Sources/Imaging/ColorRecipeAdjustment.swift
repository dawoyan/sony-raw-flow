import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Core

/// Floating point tone/color recipe operations performed before the renderer's
/// single output-space conversion. Neutral values return the input unchanged.
enum ColorRecipeAdjustment {
    static func apply(_ image: CIImage, recipe: EditRecipe) throws -> CIImage {
        var output = image
        if recipe.blackPointRed != 0 || recipe.blackPointGreen != 0 || recipe.blackPointBlue != 0 || recipe.whiteBalanceRed != 1 || recipe.whiteBalanceGreen != 1 || recipe.whiteBalanceBlue != 1 {
            let matrix = CIFilter.colorMatrix()
            matrix.inputImage = output
            matrix.rVector = CIVector(x: CGFloat(recipe.whiteBalanceRed), y: 0, z: 0, w: 0)
            matrix.gVector = CIVector(x: 0, y: CGFloat(recipe.whiteBalanceGreen), z: 0, w: 0)
            matrix.bVector = CIVector(x: 0, y: 0, z: CGFloat(recipe.whiteBalanceBlue), w: 0)
            matrix.biasVector = CIVector(x: CGFloat(recipe.blackPointRed), y: CGFloat(recipe.blackPointGreen), z: CGFloat(recipe.blackPointBlue), w: 0)
            guard let adjusted = matrix.outputImage else { throw RenderError.cannotRender }
            output = adjusted
        }
        let hueValues = Array((recipe.hueSaturation + Array(repeating: 0, count: 8)).prefix(8))
        if recipe.blacks != 0 || recipe.whites != 0 || recipe.midtones != 0 || recipe.dehaze != 0 || !recipe.toneCurve.isEmpty || hueValues.contains(where: { $0 != 0 }) {
            let dimension = 32
            var cube = [Float]()
            cube.reserveCapacity(dimension * dimension * dimension * 4)
            for blue in 0..<dimension { for green in 0..<dimension { for red in 0..<dimension {
                var rgb = (Double(red) / Double(dimension - 1), Double(green) / Double(dimension - 1), Double(blue) / Double(dimension - 1))
                rgb = applyTone(rgb, blacks: recipe.blacks, whites: recipe.whites, midtones: recipe.midtones, points: recipe.toneCurve)
                if hueValues.contains(where: { $0 != 0 }) { rgb = adjustHSL(rgb, adjustments: hueValues) }
                cube += [Float(rgb.0), Float(rgb.1), Float(rgb.2), 1]
            } } }
            let filter = CIFilter.colorCube()
            filter.inputImage = output
            filter.cubeDimension = Float(dimension)
            filter.cubeData = cube.withUnsafeBufferPointer { Data(buffer: $0) }
            guard let adjusted = filter.outputImage else { throw RenderError.cannotRender }
            output = adjusted
        }
        if recipe.dehaze != 0 {
            let amount = max(-1, min(1, recipe.dehaze))
            let color = CIFilter.colorControls()
            color.inputImage = output
            color.contrast = Float(1 + amount * 0.24)
            color.saturation = Float(1 + amount * 0.12)
            guard let adjusted = color.outputImage else { throw RenderError.cannotRender }
            output = adjusted
        }
        return output
    }

    static func toneValue(_ value: Double, blacks: Double, whites: Double, midtones: Double, points: [ToneCurvePoint]) -> Double {
        let x = max(0, min(1, value))
        let black = max(-0.08, min(0.08, blacks * 0.08))
        let white = max(-0.15, min(0.15, whites * 0.18))
        func smoothstep(_ low: Double, _ high: Double, _ value: Double) -> Double {
            let t = max(0, min(1, (value - low) / (high - low)))
            return t * t * (3 - 2 * t)
        }
        // Keep each endpoint adjustment confined to its own tonal range.
        // A smooth transition avoids bands and keeps the mapping monotonic.
        let blackWeight = 1 - smoothstep(0.05, 0.40, x)
        let whiteWeight = smoothstep(0.60, 0.95, x)
        var y = max(0, min(1, x - black * blackWeight + white * whiteWeight))
        y = pow(y, pow(2, -max(-1, min(1, midtones)) * 0.75))
        guard !points.isEmpty else { return y }
        let curve = ([ToneCurvePoint(input: 0, output: 0)] + points + [ToneCurvePoint(input: 1, output: 1)])
            .map { ToneCurvePoint(input: max(0, min(1, $0.input)), output: max(0, min(1, $0.output))) }
            .sorted { $0.input < $1.input }
        guard let upperIndex = curve.firstIndex(where: { $0.input >= y }) else { return curve.last?.output ?? y }
        guard upperIndex > 0 else { return curve[0].output }
        let lower = curve[upperIndex - 1], upper = curve[upperIndex]
        let span = max(1e-9, upper.input - lower.input)
        return lower.output + (upper.output - lower.output) * ((y - lower.input) / span)
    }

    private static func applyTone(_ rgb: (Double, Double, Double), blacks: Double, whites: Double, midtones: Double, points: [ToneCurvePoint]) -> (Double, Double, Double) {
        (toneValue(rgb.0, blacks: blacks, whites: whites, midtones: midtones, points: points),
         toneValue(rgb.1, blacks: blacks, whites: whites, midtones: midtones, points: points),
         toneValue(rgb.2, blacks: blacks, whites: whites, midtones: midtones, points: points))
    }

    private static func adjustHSL(_ rgb: (Double, Double, Double), adjustments: [Double]) -> (Double, Double, Double) {
        let maxValue = max(rgb.0, rgb.1, rgb.2), minValue = min(rgb.0, rgb.1, rgb.2)
        let delta = maxValue - minValue
        guard delta > 1e-7 else { return rgb }
        let lightness = (maxValue + minValue) * 0.5
        var hue: Double
        if maxValue == rgb.0 { hue = ((rgb.1 - rgb.2) / delta).truncatingRemainder(dividingBy: 6) }
        else if maxValue == rgb.1 { hue = (rgb.2 - rgb.0) / delta + 2 }
        else { hue = (rgb.0 - rgb.1) / delta + 4 }
        hue = (hue * 60 + 360).truncatingRemainder(dividingBy: 360)
        let saturation = delta / max(1e-8, 1 - abs(2 * lightness - 1))
        let bin = hue / 45
        let lower = Int(floor(bin)) % 8
        let fraction = bin - floor(bin)
        let adjustment = (adjustments[lower] * (1 - fraction) + adjustments[(lower + 1) % 8] * fraction) * 0.5
        let newSaturation = max(0, min(1, saturation + adjustment))
        let chroma = (1 - abs(2 * lightness - 1)) * newSaturation
        let h = hue / 60
        let secondary = chroma * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1))
        let (r1, g1, b1): (Double, Double, Double)
        switch Int(h) {
        case 0: (r1, g1, b1) = (chroma, secondary, 0)
        case 1: (r1, g1, b1) = (secondary, chroma, 0)
        case 2: (r1, g1, b1) = (0, chroma, secondary)
        case 3: (r1, g1, b1) = (0, secondary, chroma)
        case 4: (r1, g1, b1) = (secondary, 0, chroma)
        default: (r1, g1, b1) = (chroma, 0, secondary)
        }
        let m = lightness - chroma * 0.5
        return (r1 + m, g1 + m, b1 + m)
    }
}
