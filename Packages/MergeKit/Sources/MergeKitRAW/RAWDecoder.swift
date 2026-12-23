import Foundation
import CoreImage
import CoreGraphics
import ImageIO
import MergeKit

public enum RAWDecodeError: Error { case unsupported, noImage, badRegion, colorSpaceUnavailable }
public struct WhiteBalance: Sendable {
    public let temperature: Float, tint: Float
    public init(temperature: Float, tint: Float) { self.temperature = temperature; self.tint = tint }
}
/// Render regions on demand rather than materializing a full-resolution burst.
public final class RAWDecoder {
    public let metadata: FrameMetadata
    public let date: String?
    public let originalOrientation: CGImagePropertyOrientation
    public let whiteBalance: WhiteBalance
    public let warnings: [String]
    private let image: CIImage
    private let context: CIContext
    private let colorSpace: CGColorSpace

    public init(url: URL, whiteBalance: WhiteBalance? = nil) throws {
        guard url.pathExtension.lowercased() == "arw", let raw = CIRAWFilter(imageURL: url),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { throw RAWDecodeError.unsupported }
        guard let space = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) else { throw RAWDecodeError.colorSpaceUnavailable }
        colorSpace = space
        context = CIContext(options: [.workingColorSpace: space, .outputColorSpace: space])
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let orientationNumber = (properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        originalOrientation = CGImagePropertyOrientation(rawValue: orientationNumber) ?? .up
        raw.orientation = .up
        raw.isDraftModeEnabled = false; raw.scaleFactor = 1
        raw.boostAmount = 0; raw.boostShadowAmount = 1
        raw.isGamutMappingEnabled = false
        raw.isLensCorrectionEnabled = false
        var warnings: [String] = []
        if raw.isLocalToneMapSupported { raw.localToneMapAmount = 0 } else { warnings.append("Local tone map adjustment unavailable.") }
        if raw.isSharpnessSupported { raw.sharpnessAmount = 0 } else { warnings.append("Sharpness adjustment unavailable.") }
        if raw.isLuminanceNoiseReductionSupported { raw.luminanceNoiseReductionAmount = 0 } else { warnings.append("Luminance noise reduction adjustment unavailable.") }
        if raw.isColorNoiseReductionSupported { raw.colorNoiseReductionAmount = 0 } else { warnings.append("Color noise reduction adjustment unavailable.") }
        if raw.isContrastSupported { raw.contrastAmount = 0 } else { warnings.append("Contrast adjustment unavailable.") }
        if raw.isDetailSupported { raw.detailAmount = 0 } else { warnings.append("Detail adjustment unavailable.") }
        if raw.isMoireReductionSupported { raw.moireReductionAmount = 0 } else { warnings.append("Moiré reduction adjustment unavailable.") }
        if raw.isDespeckleSupported { raw.despeckleAmount = 0 } else { warnings.append("Despeckle adjustment unavailable.") }
        if #available(macOS 26, *) { if raw.isHighlightRecoverySupported { raw.isHighlightRecoveryEnabled = false } else { warnings.append("Highlight recovery adjustment unavailable.") } }
        else { warnings.append("Highlight recovery control unavailable on this macOS version.") }
        if let whiteBalance { raw.neutralTemperature = whiteBalance.temperature; raw.neutralTint = whiteBalance.tint }
        self.whiteBalance = WhiteBalance(temperature: raw.neutralTemperature, tint: raw.neutralTint)
        guard let output = raw.outputImage, !output.extent.isEmpty, output.extent.width.isFinite, output.extent.height.isFinite else { throw RAWDecodeError.noImage }
        image = output
        self.warnings = warnings
        let iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.doubleValue
        metadata = FrameMetadata(camera: tiff[kCGImagePropertyTIFFModel] as? String,
                                 lens: exif[kCGImagePropertyExifLensModel] as? String,
                                 focalLength: (exif[kCGImagePropertyExifFocalLength] as? NSNumber)?.doubleValue,
                                 aperture: (exif[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue,
                                 focusDistance: nil,
                                 exposureTime: (exif[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue,
                                 iso: iso, width: Int(output.extent.width), height: Int(output.extent.height))
        date = exif[kCGImagePropertyExifDateTimeOriginal] as? String
    }
    /// Bounds are integral coordinates in the unoriented Core Image output.
    public func render(region: CGRect) throws -> RGBFrame {
        guard region == region.integral, region.width > 0, region.height > 0, image.extent.contains(region),
              region.width <= 100_000, region.height <= 100_000 else { throw RAWDecodeError.badRegion }
        let width = Int(region.width), height = Int(region.height)
        guard width <= Int.max / height, width*height <= Int.max/4 else { throw RAWDecodeError.badRegion }
        var rgba = [Float](repeating: 0, count: width*height*4)
        rgba.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress { context.render(image, toBitmap: base, rowBytes: width*16, bounds: region, format: .RGBAf, colorSpace: colorSpace) }
        }
        var rgb = [Float](); rgb.reserveCapacity(width*height*3)
        for i in stride(from: 0, to: rgba.count, by: 4) { rgb.append(rgba[i]); rgb.append(rgba[i+1]); rgb.append(rgba[i+2]) }
        return try RGBFrame(width: width, height: height, pixels: rgb)
    }
}
