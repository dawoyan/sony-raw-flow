import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins

/// Exposure, highlights and shadows as brightness gains. Multiplying all channels
/// by the same positive gain keeps hue, so bright areas cannot turn another color.
enum ToneAdjustment {
    /// Tones above this luminance count as highlights, and below it as shadows (stops from white).
    private static let pivot = -1.7
    private static let softness = 0.5
    /// Highest luminance the lookup covers; RAW highlights can exceed 1.
    private static let ceiling = 8.0
    private static let gainScale = 5.0 // stops
    private static let nodes = 64

    /// Change in stops for a linear luminance. Positive amounts brighten; both run from -1 to 1.
    static func stops(luminance: Double, highlights: Double, shadows: Double) -> Double {
        let x = log2(max(luminance, pow(2, -12)))
        let below = softness * log1p(exp((pivot - x) / softness)), above = softness * log1p(exp((x - pivot) / softness))
        let s = pow(min(1, abs(shadows)), 1.1), h = pow(min(1, abs(highlights)), 1.1)
        // Lifting stays below one stop per stop, so tones never swap order.
        let shadowStops = shadows > 0 ? 0.68 * s * below : -2.5 * s * below
        let highlightStops = highlights > 0 ? 2.5 * h * above : -0.75 * h * above
        return min(gainScale, max(-14, shadowStops + highlightStops))
    }

    /// Contrast as a change in stops around mid-gray. It eases off towards black and white, so dark
    /// hair keeps its detail; adding contrast to linear values pushed those tones below zero.
    static func contrastStops(luminance: Double, contrast: Double) -> Double {
        let middle = log2(0.18), white = -middle
        let distance = log2(max(luminance, pow(2, -14))) - middle
        let amount = 1.6 * max(-0.6, min(0.6, contrast - 1))
        // Both halves have a slope of one at mid-gray, and never more, so tones keep their order.
        if distance < 0 { return amount * 2 * tanh(distance / 2) }
        return distance < white ? amount * white / Double.pi * sin(Double.pi * distance / white) : 0
    }

    static func applyContrast(_ image: CIImage, contrast: Double) throws -> CIImage {
        guard contrast != 1 else { return image }
        let index = try toneIndex(image)
        let gain = try lookup(index, nodeLuminances.map { pow(2, contrastStops(luminance: $0, contrast: contrast) - gainScale) })
        return try brighten(image, gain: gain).cropped(to: image.extent)
    }

    private static var nodeLuminances: [Double] {
        (0..<nodes).map { ceiling * pow(Double($0) / Double(nodes - 1), 4) }
    }
    /// A fourth root spreads the lookup's steps evenly over the tones.
    private static func toneIndex(_ image: CIImage) throws -> CIImage {
        let clamp = CIFilter.colorClamp(); clamp.inputImage = try luminance(image, scale: 1 / ceiling)
        clamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0); clamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
        let root = CIFilter.gammaAdjust(); root.inputImage = clamp.outputImage; root.power = 0.25
        return try result(root.outputImage)
    }

    /// Exposure still to apply after `applied` stops, ending in pure white or black.
    static func expose(_ image: CIImage, stops: Double, applied: Double) throws -> CIImage {
        var output = image
        if abs(stops - applied) > 1e-6 {
            let filter = CIFilter.exposureAdjust(); filter.inputImage = output; filter.ev = Float(stops - applied)
            output = try result(filter.outputImage)
        }
        // Gain alone leaves true black black, so the last part of the range blends to the end tone.
        let blend = min(1, max(0, (abs(stops) - 6) / 4))
        guard blend > 0 else { return output }
        let keep = CGFloat(1 - blend), bias = stops > 0 ? CGFloat(ceiling * blend) : 0
        let matrix = CIFilter.colorMatrix(); matrix.inputImage = output
        matrix.rVector = CIVector(x: keep, y: 0, z: 0, w: 0)
        matrix.gVector = CIVector(x: 0, y: keep, z: 0, w: 0)
        matrix.bVector = CIVector(x: 0, y: 0, z: keep, w: 0)
        matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        matrix.biasVector = CIVector(x: bias, y: bias, z: bias, w: 0)
        return try result(matrix.outputImage).cropped(to: image.extent)
    }

    static func apply(_ image: CIImage, highlights: Double, shadows: Double) throws -> CIImage {
        guard highlights != 0 || shadows != 0 else { return image }
        let extent = image.extent
        let gray = try luminance(image, scale: 1)
        let index = try toneIndex(image)
        let changes = nodeLuminances.map { stops(luminance: $0, highlights: highlights, shadows: shadows) }
        let gain = try lookup(index, changes.map { pow(2, $0 - gainScale) })
        let colored = try brighten(image, gain: gain)
        guard shadows > 0 else { return colored.cropped(to: extent) }
        // Strongly lifted shadows would show exaggerated color, so soften it as they rise.
        let blend = CIFilter.blendWithMask()
        blend.inputImage = colored; blend.backgroundImage = try brighten(gray, gain: gain)
        blend.maskImage = try lookup(index, changes.map { pow(2, -0.22 * max(0, $0)) })
        return try result(blend.outputImage).cropped(to: extent)
    }

    private static func brighten(_ image: CIImage, gain: CIImage) throws -> CIImage {
        let multiply = CIFilter.multiplyCompositing(); multiply.inputImage = gain; multiply.backgroundImage = image
        let restore = CIFilter.exposureAdjust(); restore.inputImage = multiply.outputImage; restore.ev = Float(gainScale)
        return try result(restore.outputImage)
    }

    private static func luminance(_ image: CIImage, scale: Double) throws -> CIImage {
        let weights = CIVector(x: CGFloat(0.2126 * scale), y: CGFloat(0.7152 * scale), z: CGFloat(0.0722 * scale), w: 0)
        let matrix = CIFilter.colorMatrix(); matrix.inputImage = image
        matrix.rVector = weights; matrix.gVector = weights; matrix.bVector = weights
        matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1); matrix.biasVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        return try result(matrix.outputImage)
    }

    /// One-dimensional lookup for a gray image. The cube only varies along red.
    private static func lookup(_ image: CIImage, _ values: [Double]) throws -> CIImage {
        let row: [Float] = values.flatMap { value -> [Float] in let v = Float(value); return [v, v, v, 1] }
        let rowData = row.withUnsafeBufferPointer { Data(buffer: $0) }
        var plane = Data(capacity: rowData.count * nodes)
        for _ in 0..<nodes { plane.append(rowData) }
        var cubeData = Data(capacity: plane.count * nodes)
        for _ in 0..<nodes { cubeData.append(plane) }
        let cube = CIFilter.colorCube(); cube.inputImage = image; cube.cubeDimension = Float(nodes); cube.cubeData = cubeData
        return try result(cube.outputImage)
    }

    private static func result(_ image: CIImage?) throws -> CIImage {
        guard let image else { throw RenderError.cannotRender }
        return image
    }
}
