import Foundation

public enum MergeError: Error, Equatable {
    case invalidFrame, insufficientFrames, dimensionsMismatch, noOverlap, alignmentFailed
}

/// A linear single-channel image. Values are scene-referred and are not clamped.
/// This initial CPU implementation is intended for algorithm testing, not full RAWs.
public struct LinearFrame: Sendable {
    public let width: Int
    public let height: Int
    public let pixels: [Float]

    public init(width: Int, height: Int, pixels: [Float]) throws {
        guard width > 0, height > 0, width <= Int.max / height,
              pixels.count == width * height, pixels.allSatisfy(\.isFinite) else {
            throw MergeError.invalidFrame
        }
        self.width = width
        self.height = height
        self.pixels = pixels
    }
}

/// A displacement from a reference pixel to the corresponding source pixel.
public struct Translation: Equatable, Sendable {
    public let x: Int
    public let y: Int
    public init(x: Int, y: Int) { self.x = x; self.y = y }
}

public struct Alignment: Sendable {
    public let translation: Translation
    public let meanSquaredError: Float
}

/// Integer translation search, suitable for small, already normalized test images.
/// It deliberately fails low-texture inputs rather than reporting a spurious alignment.
public enum Aligner {
    public static func align(reference: LinearFrame, source: LinearFrame, maxShift: Int = 8) throws -> Alignment {
        guard reference.width == source.width, reference.height == source.height else { throw MergeError.dimensionsMismatch }
        guard maxShift >= 0, maxShift < min(reference.width, reference.height) / 3 else { throw MergeError.invalidFrame }
        let w = reference.width, h = reference.height
        let count = (w - 2 * maxShift) * (h - 2 * maxShift)
        guard count >= 16 else { throw MergeError.invalidFrame }
        var sum: Double = 0, sum2: Double = 0
        for y in maxShift..<(h - maxShift) {
            for x in maxShift..<(w - maxShift) {
                let v = Double(reference.pixels[y * w + x]); sum += v; sum2 += v * v
            }
        }
        let variance = sum2 / Double(count) - pow(sum / Double(count), 2)
        guard variance > 1e-8 else { throw MergeError.alignmentFailed }
        var best: (Int, Int, Double)?
        for dy in -maxShift...maxShift {
            try Task.checkCancellation()
            for dx in -maxShift...maxShift {
                var error: Double = 0
                for y in maxShift..<(h - maxShift) {
                    for x in maxShift..<(w - maxShift) {
                        let a = Double(reference.pixels[y * w + x])
                        let b = Double(source.pixels[(y + dy) * w + x + dx])
                        error += (a - b) * (a - b)
                    }
                }
                error /= Double(count)
                if best == nil || error < best!.2 { best = (dx, dy, error) }
            }
        }
        // A provisional relative-error gate; real scene validation needs richer features.
        guard let best, best.2 / variance < 0.5 else { throw MergeError.alignmentFailed }
        return Alignment(translation: Translation(x: best.0, y: best.1), meanSquaredError: Float(best.2))
    }
}

public struct BurstResult: Sendable {
    public let frame: LinearFrame
    /// Intersection of aligned input frames, in reference coordinates.
    public let origin: Translation
}

public enum Merger {
    /// Average only the common intersection; samples outside any input are never synthesized.
    public static func cleanBurst(_ frames: [LinearFrame], translations: [Translation], noiseStandardDeviation: Float? = nil) throws -> BurstResult {
        guard frames.count >= 2, translations.count == frames.count else { throw MergeError.insufficientFrames }
        if let noiseStandardDeviation, (!noiseStandardDeviation.isFinite || noiseStandardDeviation <= 0) { throw MergeError.invalidFrame }
        let width = frames[0].width, height = frames[0].height
        guard frames.allSatisfy({ $0.width == width && $0.height == height }) else { throw MergeError.dimensionsMismatch }
        guard translations.allSatisfy({ $0.x > -width && $0.x < width && $0.y > -height && $0.y < height }) else { throw MergeError.noOverlap }
        let left = translations.map { max(0, -$0.x) }.max() ?? 0
        let top = translations.map { max(0, -$0.y) }.max() ?? 0
        let right = translations.map { min(width, width - $0.x) }.min() ?? 0
        let bottom = translations.map { min(height, height - $0.y) }.min() ?? 0
        guard left < right, top < bottom else { throw MergeError.noOverlap }
        var output = [Float]()
        output.reserveCapacity((right - left) * (bottom - top))
        for y in top..<bottom {
            try Task.checkCancellation()
            for x in left..<right {
                let samples = zip(frames, translations).map { frame, offset in
                    Double(frame.pixels[(y + offset.y) * width + x + offset.x])
                }
                var accepted = samples
                if let sigma = noiseStandardDeviation, samples.count >= 3 {
                    let sorted = samples.sorted()
                    let median = sorted[sorted.count / 2]
                    // Noise level is supplied by the caller, not inferred from movement.
                    accepted = samples.filter { abs($0 - median) <= 3 * Double(sigma) }
                }
                output.append(Float(accepted.reduce(0, +) / Double(accepted.count)))
            }
        }
        return BurstResult(frame: try LinearFrame(width: right - left, height: bottom - top, pixels: output), origin: Translation(x: left, y: top))
    }
}
