import Foundation
import CoreGraphics
import ImageIO

public struct CullMetrics: Sendable {
    public let mean: Double
    public let clippedShadows: Double
    public let clippedHighlights: Double
    public let laplacianVariance: Double
}

public struct CullResult: Sendable {
    public let tags: [String]
    public let metrics: CullMetrics?
    public init(tags: [String], metrics: CullMetrics?) { self.tags = tags; self.metrics = metrics }
}

public enum CullError: LocalizedError {
    case unavailable, unsupportedVideo
    public var errorDescription: String? {
        switch self {
        case .unavailable: return "File is unavailable or cannot be read. Check that its drive is connected."
        case .unsupportedVideo: return "Video analysis is not supported yet."
        }
    }
}

public enum CullAnalyzer {
    /// Luminance values are 0...255, sampled from a bounded preview. Thresholds are provisional.
    public static func analyzeLuminance(_ pixels: [UInt8], width: Int, height: Int) -> CullResult {
        guard width >= 3, height >= 3, pixels.count == width * height else { return CullResult(tags: ["Preview unavailable"], metrics: nil) }
        var sum = 0.0, dark = 0, bright = 0
        for value in pixels {
            sum += Double(value)
            if value <= 3 { dark += 1 }
            if value >= 252 { bright += 1 }
        }
        let count = Double(pixels.count)
        let mean = sum / count
        let darkFraction = Double(dark) / count
        let brightFraction = Double(bright) / count
        var lapSum = 0.0, lapSquare = 0.0, lapCount = 0
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let i = y * width + x
                let lap = Double(Int(pixels[i - 1]) + Int(pixels[i + 1]) + Int(pixels[i - width]) + Int(pixels[i + width]) - 4 * Int(pixels[i]))
                lapSum += lap; lapSquare += lap * lap; lapCount += 1
            }
        }
        let variance = max(0, lapSquare / Double(lapCount) - pow(lapSum / Double(lapCount), 2))
        var tags: [String] = []
        if mean < 12 { tags.append("Very dark") }
        else if darkFraction > 0.55 { tags.append("Shadow clipping") }
        if brightFraction > 0.25 { tags.append("Highlight clipping") }
        if variance < 35 && mean >= 12 && mean < 245 { tags.append("Possibly soft") }
        return CullResult(tags: tags, metrics: CullMetrics(mean: mean, clippedShadows: darkFraction, clippedHighlights: brightFraction, laplacianVariance: variance))
    }

    public static func analyze(url: URL, bookmark: Data?) throws -> CullResult {
        if ["mp4", "mov", "mxf"].contains(url.pathExtension.lowercased()) { throw CullError.unsupportedVideo }
        var stale = false
        let resolved = bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) } ?? url
        let access = resolved.startAccessingSecurityScopedResource()
        defer { if access { resolved.stopAccessingSecurityScopedResource() } }
        guard FileManager.default.isReadableFile(atPath: resolved.path) else { throw CullError.unavailable }
        let size = (try? resolved.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size == 0 { return CullResult(tags: ["Empty file"], metrics: nil) }
        guard let source = CGImageSourceCreateWithURL(resolved as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageIfAbsent: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 512] as CFDictionary) else { return CullResult(tags: ["Preview unavailable"], metrics: nil) }
        let width = image.width, height = image.height
        guard width >= 3, height >= 3 else { return CullResult(tags: ["Preview unavailable"], metrics: nil) }
        var pixels = [UInt8](repeating: 0, count: width * height)
        let success = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard success else { throw CullError.unavailable }
        return analyzeLuminance(pixels, width: width, height: height)
    }
}
