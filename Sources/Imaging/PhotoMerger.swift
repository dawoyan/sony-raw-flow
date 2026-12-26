import Foundation
import CoreImage
import CoreGraphics
import ImageIO
import Metal
import Vision
import simd

public enum MergeMode: String, CaseIterable, Sendable {
    case hdr = "HDR", crisp = "Crisp", best = "Best"
    public var summary: String {
        switch self {
        case .hdr: return "Combine different exposures to keep both highlight and shadow detail"
        case .crisp: return "Take the sharpest areas from each photo"
        case .best: return "Combine exposure, sharpness and noise reduction from all photos"
        }
    }
}

public struct MergeSource: Sendable {
    public let url: URL
    public let bookmark: Data?
    public init(url: URL, bookmark: Data?) { self.url = url; self.bookmark = bookmark }

    /// Core Image reads lazily, so rendering must also happen inside `work`.
    func withAccess<T>(_ work: (URL) throws -> T) rethrows -> T {
        var stale = false
        let resolved = bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) } ?? url
        let access = resolved.startAccessingSecurityScopedResource()
        defer { if access { resolved.stopAccessingSecurityScopedResource() } }
        return try work(resolved)
    }
}

public struct MergedPhoto: @unchecked Sendable {
    /// 16-bit Display P3.
    public let image: CGImage
    /// The input that supplied framing, and the position of any moving subject.
    public let referenceIndex: Int
    public let mergedCount: Int
    public let skipped: [String]
}

public enum PhotoMergeError: LocalizedError {
    case tooFewPhotos, tooManyPhotos, metalUnavailable, unsupportedSize
    case cannotDecode(String), sizeMismatch(String), differentScenes, gpuFailed(String)
    public var errorDescription: String? {
        switch self {
        case .tooFewPhotos: return "Select at least two photos to merge."
        case .tooManyPhotos: return "Select at most \(PhotoMerger.maximumPhotos) photos to merge."
        case .metalUnavailable: return "Merging needs a Metal-capable GPU."
        case .unsupportedSize: return "These photos are too small or too large to merge."
        case .cannotDecode(let name): return "\(name) could not be decoded."
        case .sizeMismatch(let name): return "\(name) has different dimensions. Select photos from the same camera and orientation."
        case .differentScenes: return "These photos could not be aligned. Select photos of the same scene."
        case .gpuFailed(let reason): return "The merge could not be completed: \(reason)"
        }
    }
}

/// Aligned multi-resolution fusion. Frames are processed one at a time, so GPU
/// memory depends on photo size and not on the number of photos.
public enum PhotoMerger {
    public static let maximumPhotos = 20
    private static let previewSize: CGFloat = 2400
    /// Exposure differences below this many stops are treated as equal.
    private static let sameExposure = 0.15
    private static let minimumCorrelation = 0.35

    public static func merge(_ sources: [MergeSource], mode: MergeMode, progress: @Sendable (String) -> Void = { _ in }) throws -> MergedPhoto {
        guard sources.count >= 2 else { throw PhotoMergeError.tooFewPhotos }
        guard sources.count <= maximumPhotos else { throw PhotoMergeError.tooManyPhotos }
        let gpu = try MergeGPU.shared()

        // 1. Exposure of every frame, in stops.
        var thumbnails: [GrayImage] = []
        for (index, source) in sources.enumerated() {
            try Task.checkCancellation()
            progress("Reading photo \(index + 1) of \(sources.count)…")
            thumbnails.append(try autoreleasepool {
                try source.withAccess { try gpu.gray(decode($0).image, maximumDimension: 256) }
            })
        }
        let stops = exposureStops(sources, thumbnails: thumbnails)
        let middle = stops.sorted()[stops.count / 2]

        // 2. Exposure-matched previews, used to choose a reference and align.
        var previews: [GrayImage] = []
        for (index, source) in sources.enumerated() {
            try Task.checkCancellation()
            progress("Analyzing photo \(index + 1) of \(sources.count)…")
            previews.append(try autoreleasepool {
                try source.withAccess { try gpu.gray(decode($0, stops: middle - stops[index]).image, maximumDimension: previewSize) }
            })
        }
        let reference = chooseReference(mode: mode, stops: stops, middle: middle, thumbnails: thumbnails, previews: previews)
        guard previews.allSatisfy({ $0.width == previews[reference].width && $0.height == previews[reference].height }) else {
            let odd = previews.firstIndex { $0.width != previews[reference].width || $0.height != previews[reference].height } ?? 0
            throw PhotoMergeError.sizeMismatch(sources[odd].url.lastPathComponent)
        }

        // 3. Align each frame to the reference.
        var alignments: [Int: simd_double3x3] = [:]
        var skipped: [String] = []
        for index in sources.indices where index != reference {
            try Task.checkCancellation()
            progress("Aligning photo \(index + 1) of \(sources.count)…")
            if let alignment = autoreleasepool(invoking: { align(previews[index], to: previews[reference]) }) { alignments[index] = alignment }
            else { skipped.append(sources[index].url.lastPathComponent) }
        }
        guard !alignments.isEmpty else { throw PhotoMergeError.differentScenes }

        // 4. Fuse at full resolution, reference first. Sorting lets equal exposures share one reference render.
        let order = [reference] + sources.indices.filter { alignments[$0] != nil }.sorted { stops[$0] < stops[$1] }
        var replacementStops: Double?
        var fusion: MergeFusion?
        var whiteBalance: SIMD2<Float>?
        for (position, index) in order.enumerated() {
            try Task.checkCancellation()
            progress("Merging photo \(position + 1) of \(order.count)…")
            try autoreleasepool {
                try sources[index].withAccess { url in
                    let shift = stops[reference] - stops[index]
                    let exposureDiffers = abs(shift) >= sameExposure
                    let matched = try decode(url, stops: exposureDiffers ? shift : 0, whiteBalance: whiteBalance)
                    let extent = matched.image.extent
                    if fusion == nil {
                        whiteBalance = matched.whiteBalance
                        fusion = try MergeFusion(gpu: gpu, width: Int(extent.width), height: Int(extent.height), mode: mode)
                    }
                    guard let active = fusion else { throw PhotoMergeError.metalUnavailable }
                    guard Int(extent.width) == active.width, Int(extent.height) == active.height else {
                        throw PhotoMergeError.sizeMismatch(url.lastPathComponent)
                    }
                    let toSource = alignments[index].map { fullSize($0, preview: previews[reference], width: active.width, height: active.height) }
                    // Crisp uses one brightness throughout; HDR and Best benefit from each original exposure.
                    let original = exposureDiffers && mode != .crisp ? try decode(url, whiteBalance: whiteBalance).image : nil
                    if original != nil, replacementStops.map({ abs($0 + shift) >= 0.01 }) ?? true {
                        // Moved areas come from the reference photo, developed to match this exposure.
                        try sources[reference].withAccess { try active.loadReplacement(decode($0, stops: -shift, whiteBalance: whiteBalance).image) }
                        replacementStops = -shift
                    }
                    try active.add(matched: matched.image, original: original, toSource: toSource)
                }
            }
        }
        guard let completed = fusion else { throw PhotoMergeError.tooFewPhotos }
        try Task.checkCancellation()
        progress("Finishing…")
        return MergedPhoto(image: try completed.finish(), referenceIndex: reference, mergedCount: order.count, skipped: skipped)
    }

    // MARK: Decoding

    private struct Decoded { let image: CIImage; let whiteBalance: SIMD2<Float>? }

    /// For RAW the exposure shift happens before the tone curve, so matched frames look alike.
    private static func decode(_ url: URL, stops: Double = 0, whiteBalance: SIMD2<Float>? = nil) throws -> Decoded {
        var image: CIImage
        var used: SIMD2<Float>?
        if url.pathExtension.lowercased() == "arw", let raw = CIRAWFilter(imageURL: url) {
            if raw.isLensCorrectionSupported { raw.isLensCorrectionEnabled = true }
            raw.exposure = Float(stops)
            if let whiteBalance { raw.neutralTemperature = whiteBalance.x; raw.neutralTint = whiteBalance.y }
            used = SIMD2<Float>(raw.neutralTemperature, raw.neutralTint)
            guard let output = raw.outputImage else { throw PhotoMergeError.cannotDecode(url.lastPathComponent) }
            image = output
        } else if let input = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) {
            image = stops == 0 ? input : input.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: stops])
        } else { throw PhotoMergeError.cannotDecode(url.lastPathComponent) }
        let extent = image.extent.integral
        guard !extent.isEmpty, extent.width.isFinite, extent.height.isFinite, extent.width < 100_000, extent.height < 100_000 else {
            throw PhotoMergeError.cannotDecode(url.lastPathComponent)
        }
        image = image.cropped(to: extent).transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        return Decoded(image: image, whiteBalance: used)
    }

    /// Prefer camera settings; estimate from brightness if any photo lacks them.
    private static func exposureStops(_ sources: [MergeSource], thumbnails: [GrayImage]) -> [Double] {
        struct Settings { let time: Double, iso: Double, aperture: Double? }
        let settings: [Settings] = sources.compactMap { source in
            source.withAccess { (url: URL) -> Settings? in
                guard let file = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                      let properties = CGImageSourceCopyPropertiesAtIndex(file, 0, nil) as? [CFString: Any],
                      let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
                      let time = (exif[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue, time > 0,
                      let iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.doubleValue, iso > 0 else { return nil }
                let aperture = (exif[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue
                return Settings(time: time, iso: iso, aperture: aperture.flatMap { $0 > 0 ? $0 : nil })
            }
        }
        if settings.count == sources.count {
            let useAperture = settings.allSatisfy { $0.aperture != nil }
            return settings.map { value in
                let aperture = useAperture ? (value.aperture ?? 1) : 1
                return log2(value.time * value.iso / (aperture * aperture))
            }
        }
        return thumbnails.map { log2($0.meanLinear + 0.0005) }
    }

    // MARK: Reference choice

    private static func chooseReference(mode: MergeMode, stops: [Double], middle: Double, thumbnails: [GrayImage], previews: [GrayImage]) -> Int {
        if mode == .hdr {
            return stops.indices.min { a, b in
                let da = abs(stops[a] - middle), db = abs(stops[b] - middle)
                return da == db ? previews[a].sharpness > previews[b].sharpness : da < db
            } ?? 0
        }
        let scores = stops.indices.map { index -> Double in
            let distance = abs(stops[index] - middle)
            let exposed = max(0.01, thumbnails[index].fractionWellExposed)
            let sharp = previews[index].sharpness
            switch mode {
            // Distance dominates, so sharpness only separates frames of nearly equal exposure.
            case .hdr: return sharp / pow(100, distance)
            case .crisp: return sharp * exposed / (1 + distance)
            case .best: return sharp * exposed * exposed / (1 + distance)
            }
        }
        return scores.indices.max { scores[$0] < scores[$1] } ?? 0
    }

    // MARK: Alignment

    /// Returns a map from reference to source, in top-left preview coordinates.
    private static func align(_ source: GrayImage, to reference: GrayImage) -> simd_double3x3? {
        var candidates = [matrix_identity_double3x3]
        if let sourceImage = source.cgImage, let referenceImage = reference.cgImage {
            let request = VNHomographicImageRegistrationRequest(targetedCGImage: sourceImage)
            try? VNImageRequestHandler(cgImage: referenceImage).perform([request])
            if let warp = request.results?.first?.warpTransform {
                let w = simd_double3x3(columns: (vector(warp.columns.0), vector(warp.columns.1), vector(warp.columns.2)))
                // Vision uses a bottom-left origin.
                let flip = simd_double3x3(rows: [SIMD3<Double>(1, 0, 0), SIMD3<Double>(0, -1, Double(reference.height)), SIMD3<Double>(0, 0, 1)])
                if abs(w.determinant) > 1e-9 {
                    candidates.append(flip * w.inverse * flip)
                    candidates.append(flip * w * flip)
                }
            }
        }
        // Measure every candidate rather than trusting the registration result.
        var best: (map: simd_double3x3, score: Double)?
        for candidate in candidates where isPlausible(candidate, width: reference.width, height: reference.height) {
            let score = correlation(reference, source, map: candidate)
            if score > (best?.score ?? -1) { best = (candidate, score) }
        }
        guard let chosen = best, chosen.score >= minimumCorrelation else { return nil }
        return chosen.map
    }

    private static func vector(_ value: SIMD3<Float>) -> SIMD3<Double> { SIMD3<Double>(Double(value.x), Double(value.y), Double(value.z)) }

    private static func project(_ map: simd_double3x3, _ x: Double, _ y: Double) -> SIMD2<Double>? {
        let p = map * SIMD3<Double>(x, y, 1)
        guard p.z.isFinite, abs(p.z) > 1e-6 else { return nil }
        return SIMD2<Double>(p.x / p.z, p.y / p.z)
    }

    private static func isPlausible(_ map: simd_double3x3, width: Int, height: Int) -> Bool {
        let w = Double(width), h = Double(height), limit = 0.2 * max(w, h)
        return [(0.0, 0.0), (w, 0.0), (0.0, h), (w, h)].allSatisfy { corner in
            guard let p = project(map, corner.0, corner.1) else { return false }
            return p.x.isFinite && p.y.isFinite && abs(p.x - corner.0) < limit && abs(p.y - corner.1) < limit
        }
    }

    /// Normalized correlation, which ignores remaining brightness differences.
    private static func correlation(_ reference: GrayImage, _ source: GrayImage, map: simd_double3x3) -> Double {
        let step = max(1, max(reference.width, reference.height) / 300)
        var n = 0.0, sa = 0.0, sb = 0.0, saa = 0.0, sbb = 0.0, sab = 0.0
        for y in stride(from: step, to: reference.height - step, by: step) {
            for x in stride(from: step, to: reference.width - step, by: step) {
                guard let p = project(map, Double(x) + 0.5, Double(y) + 0.5),
                      let b = source.sample(p.x - 0.5, p.y - 0.5) else { continue }
                let a = Double(reference.pixels[y * reference.width + x])
                n += 1; sa += a; sb += b; saa += a * a; sbb += b * b; sab += a * b
            }
        }
        guard n > 100 else { return -1 }
        let va = saa - sa * sa / n, vb = sbb - sb * sb / n
        guard va > 0, vb > 0 else { return -1 }
        return (sab - sa * sb / n) / (va * vb).squareRoot()
    }

    private static func fullSize(_ map: simd_double3x3, preview: GrayImage, width: Int, height: Int) -> simd_double3x3 {
        let sx = Double(preview.width) / Double(width), sy = Double(preview.height) / Double(height)
        let down = simd_double3x3(diagonal: SIMD3<Double>(sx, sy, 1))
        let up = simd_double3x3(diagonal: SIMD3<Double>(1 / sx, 1 / sy, 1))
        return up * map * down
    }
}

/// Top-left 8-bit gray image with gamma 2.2.
private struct GrayImage {
    let width: Int, height: Int
    let pixels: [UInt8]

    var cgImage: CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2), let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
    var meanLinear: Double {
        var sum = 0.0
        for value in pixels { sum += pow(Double(value) / 255, 2.2) }
        return sum / Double(max(1, pixels.count))
    }
    var fractionWellExposed: Double {
        var count = 0
        for value in pixels where value > 12 && value < 243 { count += 1 }
        return Double(count) / Double(max(1, pixels.count))
    }
    /// Average gradient across a few pixels, relative to image brightness.
    var sharpness: Double {
        guard width > 8, height > 8 else { return 0 }
        var total = 0.0, brightness = 1.0
        for y in stride(from: 2, to: height - 2, by: 4) {
            for x in stride(from: 2, to: width - 2, by: 4) {
                let i = y * width + x
                let dx = Int(pixels[i + 1]) - Int(pixels[i - 1]), dy = Int(pixels[i + width]) - Int(pixels[i - width])
                total += Double(dx * dx + dy * dy); brightness += Double(pixels[i])
            }
        }
        return total / brightness
    }
    func sample(_ x: Double, _ y: Double) -> Double? {
        guard x >= 0, y >= 0, x < Double(width - 1), y < Double(height - 1) else { return nil }
        let ix = Int(x), iy = Int(y), fx = x - Double(ix), fy = y - Double(iy), i = iy * width + ix
        let top = Double(pixels[i]) * (1 - fx) + Double(pixels[i + 1]) * fx
        let bottom = Double(pixels[i + width]) * (1 - fx) + Double(pixels[i + width + 1]) * fx
        return top * (1 - fy) + bottom * fy
    }
}

// MARK: - GPU

/// Layouts must match the structs in MergeShaders.
private struct WarpParams { var row0: SIMD4<Float>, row1: SIMD4<Float>, row2: SIMD4<Float>; var width: UInt32, height: UInt32, identity: UInt32, pad: UInt32 = 0 }
private struct WeightParams { var exposurePower: Float, sharpnessPower: Float; var isReference: UInt32, pad: UInt32 = 0 }
private struct MotionParams { var base: UInt32, useFineBand: UInt32, radius: UInt32, pad: UInt32 = 0 }
private struct LevelParams { var width: UInt32, height: UInt32, level: UInt32, isLast: UInt32; var detailGain: Float; var pad0: UInt32 = 0, pad1: UInt32 = 0, pad2: UInt32 = 0 }

private final class MergeGPU: @unchecked Sendable {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let context: CIContext
    private let pipelines: [String: MTLComputePipelineState]
    private static let cached = Result { try MergeGPU() }
    static func shared() throws -> MergeGPU { try cached.get() }

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw PhotoMergeError.metalUnavailable }
        self.device = device; self.queue = queue
        context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        let library = try device.makeLibrary(source: MergeShaders.source, options: nil)
        var states: [String: MTLComputePipelineState] = [:]
        for name in ["mergeWarp", "mergeDetail", "mergeCompare", "mergeMotion", "mergeGrow", "mergeCompose", "mergeWeight", "mergeAccumulate", "mergeCollapse", "mergeStore"] {
            guard let function = library.makeFunction(name: name) else { throw PhotoMergeError.gpuFailed("missing \(name)") }
            states[name] = try device.makeComputePipelineState(function: function)
        }
        pipelines = states
    }

    func gray(_ image: CIImage, maximumDimension: CGFloat) throws -> GrayImage {
        let extent = image.extent
        let scale = min(1, maximumDimension / max(extent.width, extent.height))
        let width = max(1, Int((extent.width * scale).rounded())), height = max(1, Int((extent.height * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) else { throw PhotoMergeError.metalUnavailable }
        let scaled = image.clampedToExtent().transformed(by: CGAffineTransform(scaleX: CGFloat(width) / extent.width, y: CGFloat(height) / extent.height), highQualityDownsample: true)
        // Core Image bitmap rows are padded to a multiple of 4 bytes.
        let rowBytes = (width + 3) / 4 * 4
        var padded = [UInt8](repeating: 0, count: rowBytes * height)
        padded.withUnsafeMutableBytes { buffer in
            if let base = buffer.baseAddress {
                context.render(scaled, toBitmap: base, rowBytes: rowBytes, bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .L8, colorSpace: space)
            }
        }
        guard rowBytes != width else { return GrayImage(width: width, height: height, pixels: padded) }
        var pixels: [UInt8] = []; pixels.reserveCapacity(width * height)
        for y in 0..<height { pixels.append(contentsOf: padded[(y * rowBytes)..<(y * rowBytes + width)]) }
        return GrayImage(width: width, height: height, pixels: pixels)
    }

    func texture(_ format: MTLPixelFormat, width: Int, height: Int, mipmapped: Bool) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: mipmapped)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw PhotoMergeError.gpuFailed("not enough graphics memory") }
        return texture
    }

    func run(_ work: (MTLCommandBuffer) throws -> Void) throws {
        guard let commands = queue.makeCommandBuffer() else { throw PhotoMergeError.metalUnavailable }
        try work(commands)
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw PhotoMergeError.gpuFailed(error.localizedDescription) }
    }

    func compute(_ commands: MTLCommandBuffer, _ name: String, width: Int, height: Int, _ bind: (MTLComputeCommandEncoder) -> Void) throws {
        guard let state = pipelines[name], let encoder = commands.makeComputeCommandEncoder() else { throw PhotoMergeError.metalUnavailable }
        encoder.setComputePipelineState(state)
        bind(encoder)
        let across = state.threadExecutionWidth
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: across, height: max(1, state.maxTotalThreadsPerThreadgroup / across), depth: 1))
        encoder.endEncoding()
    }

    func makeMipmaps(_ commands: MTLCommandBuffer, _ texture: MTLTexture) throws {
        guard let blit = commands.makeBlitCommandEncoder() else { throw PhotoMergeError.metalUnavailable }
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
    }
}

/// Weighted Laplacian pyramid accumulator. The first frame added is the reference.
private final class MergeFusion {
    let width: Int, height: Int
    private let gpu: MergeGPU
    private let exposurePower: Float, sharpnessPower: Float, detailGain: Float
    private let pixels: MTLBuffer
    private let sums: [MTLBuffer]
    private let referenceImage: MTLTexture, referenceDetail: MTLTexture
    private let matchedImage: MTLTexture, matchedDetail: MTLTexture
    private let weights: MTLTexture
    private let scratchImage: MTLTexture
    private var replacementImage: MTLTexture?
    private let compared: MTLTexture, motion: MTLTexture, grownMotion: MTLTexture
    private let motionParameters: MotionParams
    private var hasReference = false

    init(gpu: MergeGPU, width: Int, height: Int, mode: MergeMode) throws {
        guard min(width, height) >= 64, max(width, height) <= 16_384 else { throw PhotoMergeError.unsupportedSize }
        self.gpu = gpu; self.width = width; self.height = height
        switch mode {
        case .hdr: exposurePower = 1; sharpnessPower = 1; detailGain = 1.05
        case .crisp: exposurePower = 0; sharpnessPower = 8; detailGain = 1.15
        case .best: exposurePower = 1; sharpnessPower = 2; detailGain = 1.1
        }
        guard let pixels = gpu.device.makeBuffer(length: width * height * 8, options: .storageModeShared) else { throw PhotoMergeError.gpuFailed("not enough memory") }
        self.pixels = pixels
        var levels = 1
        while min(width, height) >> levels >= 4 { levels += 1 }
        var sums: [MTLBuffer] = []
        for level in 0..<levels {
            guard let buffer = gpu.device.makeBuffer(length: (width >> level) * (height >> level) * 16, options: .storageModePrivate) else { throw PhotoMergeError.gpuFailed("not enough memory") }
            sums.append(buffer)
        }
        self.sums = sums
        referenceImage = try gpu.texture(.rgba16Float, width: width, height: height, mipmapped: true)
        referenceDetail = try gpu.texture(.r16Float, width: width, height: height, mipmapped: true)
        matchedImage = try gpu.texture(.rgba16Float, width: width, height: height, mipmapped: true)
        matchedDetail = try gpu.texture(.r16Float, width: width, height: height, mipmapped: true)
        weights = try gpu.texture(.r16Float, width: width, height: height, mipmapped: true)
        scratchImage = try gpu.texture(.rgba16Float, width: width, height: height, mipmapped: true)
        // Movement is judged at about 1400 pixels on the long edge.
        let base = max(0, Int(log2(Double(max(width, height)) / 1400).rounded()))
        motionParameters = MotionParams(base: UInt32(base), useFineBand: mode == .crisp ? 0 : 1, radius: 8)
        compared = try gpu.texture(.rgba16Float, width: width >> base, height: height >> base, mipmapped: true)
        motion = try gpu.texture(.r16Float, width: width >> base, height: height >> base, mipmapped: true)
        grownMotion = try gpu.texture(.r16Float, width: width >> base, height: height >> base, mipmapped: true)
        try gpu.run { commands in
            guard let blit = commands.makeBlitCommandEncoder() else { throw PhotoMergeError.metalUnavailable }
            for buffer in sums { blit.fill(buffer: buffer, range: 0..<buffer.length, value: 0) }
            blit.endEncoding()
        }
    }

    /// `original` is nil when the frame already has the brightness used for output.
    func add(matched: CIImage, original: CIImage?, toSource: simd_double3x3?) throws {
        let isReference = !hasReference
        let image = isReference ? referenceImage : matchedImage
        let detail = isReference ? referenceDetail : matchedDetail
        try load(matched, into: image, toSource: toSource)
        try gpu.run { commands in
            try gpu.compute(commands, "mergeDetail", width: width, height: height) { encoder in
                encoder.setTexture(image, index: 0); encoder.setTexture(detail, index: 1)
            }
            try gpu.makeMipmaps(commands, detail)
        }
        var contribution = image
        if !isReference {
            try findMotion()
            var frame = matchedImage, replacement = referenceImage
            contribution = scratchImage
            if let original {
                guard let developed = replacementImage else { throw PhotoMergeError.gpuFailed("missing reference exposure") }
                try load(original, into: scratchImage, toSource: toSource)
                // The matched version is no longer needed, so its texture takes the result.
                frame = scratchImage; replacement = developed; contribution = matchedImage
            }
            let output = contribution, input = frame, fallback = replacement
            try gpu.run { commands in
                try gpu.compute(commands, "mergeCompose", width: width, height: height) { encoder in
                    encoder.setTexture(input, index: 0); encoder.setTexture(fallback, index: 1)
                    encoder.setTexture(motion, index: 2); encoder.setTexture(output, index: 3)
                }
                try gpu.makeMipmaps(commands, output)
            }
        }
        let composed = contribution
        try gpu.run { commands in
            var parameters = WeightParams(exposurePower: exposurePower, sharpnessPower: sharpnessPower, isReference: isReference ? 1 : 0)
            try gpu.compute(commands, "mergeWeight", width: width, height: height) { encoder in
                encoder.setTexture(composed, index: 0); encoder.setTexture(referenceImage, index: 1)
                encoder.setTexture(detail, index: 2); encoder.setTexture(referenceDetail, index: 3)
                encoder.setTexture(weights, index: 4)
                encoder.setBytes(&parameters, length: MemoryLayout<WeightParams>.stride, index: 0)
            }
            try gpu.makeMipmaps(commands, weights)
            for level in sums.indices {
                var parameters = levelParameters(level)
                try gpu.compute(commands, "mergeAccumulate", width: width >> level, height: height >> level) { encoder in
                    encoder.setTexture(composed, index: 0); encoder.setTexture(weights, index: 1)
                    encoder.setBuffer(sums[level], offset: 0, index: 0)
                    encoder.setBytes(&parameters, length: MemoryLayout<LevelParams>.stride, index: 1)
                }
            }
        }
        hasReference = true
    }

    /// The reference photo at another frame's exposure.
    func loadReplacement(_ image: CIImage) throws {
        let texture = try replacementImage ?? gpu.texture(.rgba16Float, width: width, height: height, mipmapped: true)
        replacementImage = texture
        try load(image, into: texture, toSource: nil)
    }

    /// Leaves the areas where `matchedImage` disagrees with the reference in `motion`.
    private func findMotion() throws {
        var parameters = motionParameters
        let length = MemoryLayout<MotionParams>.stride
        try gpu.run { commands in
            try gpu.compute(commands, "mergeCompare", width: compared.width, height: compared.height) { encoder in
                encoder.setTexture(matchedImage, index: 0); encoder.setTexture(referenceImage, index: 1); encoder.setTexture(compared, index: 2)
                encoder.setBytes(&parameters, length: length, index: 0)
            }
            try gpu.makeMipmaps(commands, compared)
            try gpu.compute(commands, "mergeMotion", width: motion.width, height: motion.height) { encoder in
                encoder.setTexture(compared, index: 0); encoder.setTexture(motion, index: 1)
            }
            try gpu.makeMipmaps(commands, motion)
            for (input, output) in [(motion, grownMotion), (grownMotion, motion)] {
                try gpu.compute(commands, "mergeGrow", width: output.width, height: output.height) { encoder in
                    encoder.setTexture(input, index: 0); encoder.setTexture(output, index: 1)
                    encoder.setBytes(&parameters, length: length, index: 0)
                }
                try gpu.makeMipmaps(commands, output)
            }
        }
    }

    func finish() throws -> CGImage {
        var coarser = try gpu.texture(.rgba16Float, width: 1, height: 1, mipmapped: false)
        try gpu.run { commands in
            for level in sums.indices.reversed() {
                var parameters = levelParameters(level)
                let output = try gpu.texture(.rgba16Float, width: width >> level, height: height >> level, mipmapped: false)
                let input = coarser
                try gpu.compute(commands, "mergeCollapse", width: width >> level, height: height >> level) { encoder in
                    encoder.setBuffer(sums[level], offset: 0, index: 0)
                    encoder.setBytes(&parameters, length: MemoryLayout<LevelParams>.stride, index: 1)
                    encoder.setTexture(input, index: 0); encoder.setTexture(output, index: 1)
                }
                coarser = output
            }
            var parameters = levelParameters(0)
            let result = coarser
            try gpu.compute(commands, "mergeStore", width: width, height: height) { encoder in
                encoder.setTexture(result, index: 0)
                encoder.setBuffer(pixels, offset: 0, index: 0)
                encoder.setBytes(&parameters, length: MemoryLayout<LevelParams>.stride, index: 1)
            }
        }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        guard let space = CGColorSpace(name: CGColorSpace.displayP3),
              let provider = CGDataProvider(data: Data(bytes: pixels.contents(), count: width * height * 8) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: width * 8, space: space,
                                  bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw PhotoMergeError.gpuFailed("no output image") }
        return image
    }

    private func levelParameters(_ level: Int) -> LevelParams {
        LevelParams(width: UInt32(width >> level), height: UInt32(height >> level), level: UInt32(level), isLast: level == sums.count - 1 ? 1 : 0, detailGain: level < 2 ? detailGain : 1)
    }

    private func load(_ image: CIImage, into texture: MTLTexture, toSource: simd_double3x3?) throws {
        guard let space = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) else { throw PhotoMergeError.metalUnavailable }
        gpu.context.render(image, toBitmap: pixels.contents(), rowBytes: width * 8, bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAh, colorSpace: space)
        let map = toSource ?? matrix_identity_double3x3
        func row(_ index: Int) -> SIMD4<Float> { SIMD4<Float>(Float(map.columns.0[index]), Float(map.columns.1[index]), Float(map.columns.2[index]), 0) }
        var parameters = WarpParams(row0: row(0), row1: row(1), row2: row(2), width: UInt32(width), height: UInt32(height), identity: toSource == nil ? 1 : 0)
        try gpu.run { commands in
            try gpu.compute(commands, "mergeWarp", width: width, height: height) { encoder in
                encoder.setBuffer(pixels, offset: 0, index: 0)
                encoder.setBytes(&parameters, length: MemoryLayout<WarpParams>.stride, index: 1)
                encoder.setTexture(texture, index: 0)
            }
            try gpu.makeMipmaps(commands, texture)
        }
    }
}
