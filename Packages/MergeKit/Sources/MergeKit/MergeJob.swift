import Foundation

public struct RejectedFrame: Sendable {
    public let index: Int
    public let reason: String
}

public struct CleanBurstJobResult: Sendable {
    public let result: BurstResult
    public let includedIndices: [Int]
    public let rejected: [RejectedFrame]
}

/// Experimental test-image orchestration. This does not decode files or write output.
public enum MergeJob {
    public static func cleanBurst(frames: [LinearFrame], referenceIndex: Int = 0, maxShift: Int = 8, noiseStandardDeviation: Float? = nil) async throws -> CleanBurstJobResult {
        guard frames.count >= 2, frames.indices.contains(referenceIndex) else { throw MergeError.insufficientFrames }
        let reference = frames[referenceIndex]
        var accepted = [reference], offsets = [Translation(x: 0, y: 0)], indices = [referenceIndex]
        var rejected: [RejectedFrame] = []
        for (index, frame) in frames.enumerated() where index != referenceIndex {
            try Task.checkCancellation()
            do {
                let alignment = try Aligner.align(reference: reference, source: frame, maxShift: maxShift)
                accepted.append(frame); offsets.append(alignment.translation); indices.append(index)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                rejected.append(RejectedFrame(index: index, reason: String(describing: error)))
            }
        }
        try Task.checkCancellation()
        let result = try Merger.cleanBurst(accepted, translations: offsets, noiseStandardDeviation: noiseStandardDeviation)
        return CleanBurstJobResult(result: result, includedIndices: indices, rejected: rejected)
    }
}
