import Foundation

/// Interleaved scene-linear RGB. Values are not clipped to the display range.
public struct RGBFrame: Sendable {
    public let width: Int, height: Int
    public let pixels: [Float]
    public init(width: Int, height: Int, pixels: [Float]) throws {
        guard width > 0, height > 0, width <= Int.max / height, width * height <= Int.max / 3,
              pixels.count == width * height * 3, pixels.allSatisfy(\.isFinite) else { throw MergeError.invalidFrame }
        self.width = width; self.height = height; self.pixels = pixels
    }
    public func luminance() throws -> LinearFrame {
        var out = [Float](); out.reserveCapacity(width * height)
        for i in stride(from: 0, to: pixels.count, by: 3) { out.append(0.2289746 * pixels[i] + 0.6917385 * pixels[i+1] + 0.0792869 * pixels[i+2]) }
        return try LinearFrame(width: width, height: height, pixels: out)
    }
}
public struct SubpixelTranslation: Equatable, Sendable {
    public let x: Double, y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}
public struct RGBBurstResult: Sendable {
    public let frame: RGBFrame
    /// Fraction of non-reference samples discarded at each pixel.
    public let rejectionMask: [Float]
}

public enum RGBMerger {
    /// The first image is the reference. A single RGB-distance decision is used
    /// for all channels; outside samples are omitted. Sigma is in linear units.
    public static func merge(_ frames: [RGBFrame], translations: [SubpixelTranslation], noiseSigma: Float, shotNoise: Float = 0) throws -> RGBBurstResult {
        guard (2...8).contains(frames.count), translations.count == frames.count else { throw MergeError.insufficientFrames }
        guard noiseSigma.isFinite, noiseSigma > 0, shotNoise.isFinite, shotNoise >= 0, translations.allSatisfy({ $0.x.isFinite && $0.y.isFinite }), translations[0] == SubpixelTranslation(x: 0, y: 0) else { throw MergeError.invalidFrame }
        let w = frames[0].width, h = frames[0].height
        guard frames.allSatisfy({ $0.width == w && $0.height == h }) else { throw MergeError.dimensionsMismatch }
        var output = frames[0].pixels, mask = [Float](repeating: 0, count: w*h)
        for y in 0..<h {
            try Task.checkCancellation()
            for x in 0..<w {
                let i = (y*w+x)*3
                let ref = (output[i], output[i+1], output[i+2])
                var sums = [Double(ref.0), Double(ref.1), Double(ref.2)], accepted = 1, eligible = 0, rejected = 0
                for k in 1..<frames.count {
                    let sx = Double(x)+translations[k].x, sy = Double(y)+translations[k].y
                    guard sx >= 0, sy >= 0, sx <= Double(w-1), sy <= Double(h-1) else { continue }
                    eligible += 1
                    let x0 = Int(sx), y0 = Int(sy), x1 = min(x0+1,w-1), y1 = min(y0+1,h-1)
                    let dx = Float(sx-Double(x0)), dy = Float(sy-Double(y0)), px = frames[k].pixels
                    func sample(_ c: Int) -> Float {
                        let a = px[(y0*w+x0)*3+c]*(1-dx) + px[(y0*w+x1)*3+c]*dx
                        let b = px[(y1*w+x0)*3+c]*(1-dx) + px[(y1*w+x1)*3+c]*dx
                        return a*(1-dy)+b*dy
                    }
                    let rgb = [sample(0), sample(1), sample(2)]
                    let difference = (pow(rgb[0]-ref.0,2)+pow(rgb[1]-ref.1,2)+pow(rgb[2]-ref.2,2))/3
                    let luminance = max(0, 0.2289746*ref.0 + 0.6917385*ref.1 + 0.0792869*ref.2)
                    let variance = noiseSigma*noiseSigma + shotNoise*luminance
                    if difference > 18*variance { rejected += 1; continue }
                    for c in 0..<3 { sums[c] += Double(rgb[c]) }; accepted += 1
                }
                for c in 0..<3 { output[i+c] = Float(sums[c]/Double(accepted)) }
                if eligible > 0 { mask[y*w+x] = Float(rejected)/Float(eligible) }
            }
        }
        return RGBBurstResult(frame: try RGBFrame(width: w, height: h, pixels: output), rejectionMask: mask)
    }
}
