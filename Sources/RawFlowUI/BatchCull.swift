import Foundation
import CoreGraphics
import ImageIO
import Analysis
import SonyAFKit
import SonyAFVision
import SmartCull

/// Advisory data only; no method in this file changes a photo, rating, or flag.
struct BatchCullObservation: Sendable {
    let id: UUID
    let filename: String
    let date: Date?
    let fingerprint: UInt64?
    let sharpness: Double
    let exposurePenalty: Double
    let focusPenalty: Double
    let reasons: [String]
}

enum BatchCull {
    static func analyze(id: UUID, url: URL, bookmark: Data?, date: Date?) throws -> BatchCullObservation {
        var stale = false
        let resolved = bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) } ?? url
        let access = resolved.startAccessingSecurityScopedResource()
        defer { if access { resolved.stopAccessingSecurityScopedResource() } }
        let exposure = try CullAnalyzer.analyze(url: resolved, bookmark: nil)
        let af = SonyAFReader.read(url: resolved)
        let detected = try? FocusAnalyzer.analyze(url: resolved, focusPoint: af.info.focusPoint?.value, orientation: af.info.orientation ?? 1)
        var reasons = exposure.tags
        var focusPenalty = 0.0
        if let detected {
            let mapped = af.info.focusPoint.flatMap { value in
                AFCoordinateMapper.map(value.value, orientation: af.info.orientation ?? 1).map { AFValue($0, rawValues: value.rawValues, sourceTag: value.sourceTag, confidence: value.confidence) }
            }
            let selection = FocusRegionSelector.select(sony: mapped, eyes: detected.eyes.map(\.rect), faces: detected.faces, saliency: detected.saliency)
            // Preview-size sharpness is not equivalent to a one-to-one pixel crop;
            // do not apply SmartCull's full-resolution sharpness thresholds to it.
            let decision = CullDecision.evaluate(selection: selection, sonyConfidence: af.info.focusPoint?.confidence,
                focusOffFace: detected.relationship == .focusOffFace, hasFace: !detected.faces.isEmpty,
                focusSharpness: nil, faceSharpness: nil, eyeSharpness: nil)
            if case .review(let findings) = decision {
                reasons += findings.map { "Focus review: " + $0.rawValue }
                if findings.contains(.afMissedSubject) { focusPenalty = 2 }
            }
        }
        let metrics = exposure.metrics
        let penalty = (metrics?.clippedShadows ?? 0) + (metrics?.clippedHighlights ?? 0) + ((metrics?.mean ?? 128) < 12 ? 1 : 0)
        return BatchCullObservation(id: id, filename: url.lastPathComponent, date: date, fingerprint: fingerprint(resolved),
            sharpness: metrics?.laplacianVariance ?? 0, exposurePenalty: penalty, focusPenalty: focusPenalty, reasons: reasons)
    }

    static func suggestions(_ observations: [BatchCullObservation]) -> [UUID: [String]] {
        var result = Dictionary(uniqueKeysWithValues: observations.map { ($0.id, $0.reasons) })
        let sorted = observations.filter { $0.date != nil && $0.fingerprint != nil }.sorted { $0.date! < $1.date! }
        var used = Set<UUID>()
        for anchor in sorted where !used.contains(anchor.id) {
            let group = sorted.filter { candidate in
                !used.contains(candidate.id) && abs(candidate.date!.timeIntervalSince(anchor.date!)) <= 3 &&
                    (anchor.fingerprint! ^ candidate.fingerprint!).nonzeroBitCount <= 8
            }
            guard group.count > 1 else { continue }
            used.formUnion(group.map(\.id))
            func score(_ x: BatchCullObservation) -> Double { log1p(max(0, x.sharpness)) - 3*x.exposurePenalty - x.focusPenalty }
            let best = group.max { a, b in
                let sa = score(a), sb = score(b)
                return sa == sb ? a.filename > b.filename : sa < sb
            }!
            for item in group {
                result[item.id, default: []].append(item.id == best.id ? "Suggested best of \(group.count) similar photos" : "Similar photo; suggested best: \(best.filename)")
            }
        }
        return result
    }

    private static func fingerprint(_ url: URL) -> UInt64? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 128] as CFDictionary) else { return nil }
        var bytes = [UInt8](repeating: 0, count: 9*8)
        let success = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 9, height: 8, bitsPerComponent: 8, bytesPerRow: 9, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .high; context.draw(image, in: CGRect(x: 0, y: 0, width: 9, height: 8)); return true
        }
        guard success else { return nil }
        var hash: UInt64 = 0
        for y in 0..<8 { for x in 0..<8 { if bytes[y*9+x] > bytes[y*9+x+1] { hash |= UInt64(1) << (y*8+x) } } }
        return hash
    }
}
