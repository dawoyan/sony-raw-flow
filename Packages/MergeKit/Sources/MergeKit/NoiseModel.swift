import Foundation

/// Provisional luminance-dependent noise model: variance = read² + shot * luminance.
/// Estimate from already aligned, same-exposure samples; motion and image structure
/// can bias this estimator, so its result is not a camera calibration.
public struct NoiseModel: Sendable {
    public let readNoise: Float
    public let shotNoise: Float
    public init(readNoise: Float, shotNoise: Float) throws {
        guard readNoise.isFinite, readNoise > 0, shotNoise.isFinite, shotNoise >= 0 else { throw MergeError.invalidFrame }
        self.readNoise = readNoise; self.shotNoise = shotNoise
    }
    public func sigma(luminance: Float) -> Float { sqrt(readNoise*readNoise + shotNoise * max(0, luminance)) }
    public static func estimate(reference: RGBFrame, comparison: RGBFrame) throws -> NoiseModel {
        guard reference.width == comparison.width, reference.height == comparison.height else { throw MergeError.dimensionsMismatch }
        var bins = [[Float]](repeating: [], count: 8)
        let count = reference.width * reference.height, strideSize = max(1, count / 500_000)
        for i in stride(from: 0, to: count, by: strideSize) {
            let p = i * 3
            let a = 0.2289746 * reference.pixels[p] + 0.6917385 * reference.pixels[p+1] + 0.0792869 * reference.pixels[p+2]
            let b = 0.2289746 * comparison.pixels[p] + 0.6917385 * comparison.pixels[p+1] + 0.0792869 * comparison.pixels[p+2]
            let lum = (a+b)/2
            guard lum >= 0, lum < 1 else { continue }
            bins[min(7,Int(lum*8))].append(abs(a-b))
        }
        var points: [(Double, Double)] = []
        for (i, var values) in bins.enumerated() where values.count >= 64 {
            values.sort()
            let median = Double(values[values.count/2])
            // MAD / 0.67449 estimates sigma of pair differences, then divide by sqrt(2).
            let sigma = median / (0.67448975 * sqrt(2))
            points.append(((Double(i)+0.5)/8, sigma*sigma))
        }
        guard points.count >= 2 else { throw MergeError.invalidFrame }
        let n = Double(points.count), mx = points.reduce(0) { $0+$1.0 }/n, my = points.reduce(0) { $0+$1.1 }/n
        let denominator = points.reduce(0) { $0+pow($1.0-mx,2) }
        guard denominator > 0 else { throw MergeError.invalidFrame }
        let slope = max(0,points.reduce(0) { $0+($1.0-mx)*($1.1-my) } / denominator)
        let intercept = max(1e-12,my-slope*mx)
        return try NoiseModel(readNoise: Float(sqrt(intercept)), shotNoise: Float(slope))
    }
}
