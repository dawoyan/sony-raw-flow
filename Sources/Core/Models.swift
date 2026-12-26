import Foundation

public enum MediaKind: String, Codable, CaseIterable, Sendable {
    case raw, jpeg, heif, tiff, video
}

public enum PickFlag: String, Codable, Sendable {
    case unflagged, picked, rejected
}

public struct FaceRegion: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
}

/// A mouth with visible teeth, and how red (red over green, linear sRGB) that person's skin is.
public struct TeethRegion: Codable, Hashable, Sendable {
    public var area: FaceRegion
    public var skinRedness: Double
    public init(area: FaceRegion, skinRedness: Double) { self.area = area; self.skinRedness = skinRedness }
}

public struct MaskPoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

/// A normalized input/output point in the optional luminance tone curve.
public struct ToneCurvePoint: Codable, Hashable, Sendable {
    public var input: Double
    public var output: Double
    public init(input: Double, output: Double) { self.input = input; self.output = output }
}

public struct SubjectMaskAdjustment: Codable, Hashable, Sendable {
    public var width: Int
    public var height: Int
    /// One 8-bit mask sample per pixel, row-major, top-left origin.
    public var mask: Data
    public var inverted: Bool
    public var feather: Double
    public var exposure: Double
    public var shadows: Double
    public var contrast: Double
    public var saturation: Double
    public var texture: Double
    public var clarity: Double
    public init(width: Int, height: Int, mask: Data, inverted: Bool = false, feather: Double = 0.015, exposure: Double = 0, shadows: Double = 0, contrast: Double = 1, saturation: Double = 1, texture: Double = 0, clarity: Double = 0) {
        self.width = width; self.height = height; self.mask = mask; self.inverted = inverted
        self.feather = feather; self.exposure = exposure; self.shadows = shadows
        self.contrast = contrast; self.saturation = saturation; self.texture = texture; self.clarity = clarity
    }
}

public enum SubjectMaskBrush {
    public static func apply(_ adjustment: SubjectMaskAdjustment, points: [MaskPoint], diameter: Double, include: Bool) -> SubjectMaskAdjustment {
        guard adjustment.width > 0, adjustment.height > 0, adjustment.mask.count == adjustment.width * adjustment.height, !points.isEmpty else { return adjustment }
        var result = adjustment
        let radius = max(1, Int((max(0.001, diameter) * Double(min(result.width, result.height)) / 2).rounded()))
        result.mask.withUnsafeMutableBytes { raw in
            guard let pixels = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for point in points {
                let cx = Int((max(0, min(1, point.x)) * Double(result.width - 1)).rounded()), cy = Int((max(0, min(1, point.y)) * Double(result.height - 1)).rounded())
                let lowY = max(0, cy-radius), highY = min(result.height-1, cy+radius)
                let lowX = max(0, cx-radius), highX = min(result.width-1, cx+radius)
                guard lowY <= highY, lowX <= highX else { continue }
                for y in lowY...highY {
                    for x in lowX...highX {
                        let dx = Double(x-cx), dy = Double(y-cy), distance = hypot(dx, dy) / Double(radius)
                        guard distance <= 1 else { continue }
                        let blend = UInt8(max(0, min(255, ((1 - distance) * 255).rounded())))
                        let index = y * result.width + x, old = Double(pixels[index])
                        let target = include ? 255.0 : 0.0
                        pixels[index] = UInt8(max(0, min(255, (old * (1 - Double(blend)/255) + target * Double(blend)/255).rounded())))
                    }
                }
            }
        }
        return result
    }
}
public enum MaskShape: String, Codable, Hashable, Sendable, CaseIterable {
    case oval, rectangle, brush, linearGradient
}
public struct LightingMask: Codable, Hashable, Sendable {
    public var shape: MaskShape
    public var points: [MaskPoint]
    public init(shape: MaskShape, points: [MaskPoint]) { self.shape = shape; self.points = points }
}

public struct LocalColorAdjustment: Codable, Hashable, Sendable {
    public var contrast: Double = 1
    public var highlights: Double = 0
    public var shadows: Double = 0
    public var temperature: Double = 0
    public var tint: Double = 0
    public var saturation: Double = 1
    public init() {}
}

/// Brush points use normalized top-left image coordinates. The optional donor
/// bookmark permits the renderer to revisit the selected photo on export.
public struct RetouchStroke: Codable, Hashable, Sendable {
    public var points: [MaskPoint]
    public var size: Double
    public var hardness: Double
    public var strength: Double
    public var donorURL: URL?
    public var donorBookmark: Data?
    public var donorOffsetX: Double
    public var donorOffsetY: Double
    public init(points: [MaskPoint], size: Double, hardness: Double, strength: Double, donorURL: URL? = nil, donorBookmark: Data? = nil, donorOffsetX: Double = 0, donorOffsetY: Double = 0) {
        self.points = points; self.size = size; self.hardness = hardness; self.strength = strength
        self.donorURL = donorURL; self.donorBookmark = donorBookmark; self.donorOffsetX = donorOffsetX; self.donorOffsetY = donorOffsetY
    }
}

/// Masks are row-major top-left-origin bytes in the uncropped working image.
public struct CleanPortraitEdit: Codable, Hashable, Sendable {
    public var width: Int
    public var height: Int
    public var subject: Data
    public var removal: Data
    public var safetyMargin: Double
    public init(width: Int, height: Int, subject: Data, removal: Data, safetyMargin: Double = 0.01) {
        self.width = width; self.height = height; self.subject = subject
        self.removal = removal; self.safetyMargin = safetyMargin
    }
}

/// Versioned, non-destructive edit settings. The original file is never changed.
public struct EditRecipe: Codable, Hashable, Sendable {
    public var version: Int
    public var exposure: Double
    public var contrast: Double
    public var saturation: Double

    // Added as neutral-by-default recipe fields so existing catalogs remain visually stable.
    public var whites: Double = 0
    public var blacks: Double = 0
    public var midtones: Double = 0
    public var blackPointRed: Double = 0
    public var blackPointGreen: Double = 0
    public var blackPointBlue: Double = 0
    public var whiteBalanceRed: Double = 1
    public var whiteBalanceGreen: Double = 1
    public var whiteBalanceBlue: Double = 1
    public var dehaze: Double = 0
    public var hueSaturation: [Double] = Array(repeating: 0, count: 8)
    public var toneCurve: [ToneCurvePoint] = []
    public var subjectMask: SubjectMaskAdjustment?

    public var highlights: Double = 0
    public var shadows: Double = 0
    public var temperature: Double = 0
    public var tint: Double = 0
    public var vibrance: Double = 0
    public var sharpening: Double = 0
    public var noiseReduction: Double = 0
    public var fringeReduction: Double = 0
    public var lensCorrection: Bool = true
    public var faceSmoothing: Double = 0
    public var faceRegions: [FaceRegion] = []
    public var eyeRegions: [FaceRegion] = []
    public var faceBrightness: Double = 0
    public var eyeClarity: Double = 0
    public var eyeLight: Double = 0
    public var teethRegions: [TeethRegion] = []
    public var teethWhitening: Double = 0
    public var cornerExposure: Double = 0
    public var localExposure: Double = 0
    public var maskFeather: Double = 0.25
    public var lightingMask: LightingMask?
    public var localColor: LocalColorAdjustment?
    public var retouchStrokes: [RetouchStroke] = []
    public var cleanPortrait: CleanPortraitEdit?
    /// Nil keeps the whole photo.
    public var crop: CropRegion?
    /// Degrees, clockwise.
    public var straighten: Double = 0

    public init(version: Int = 1, exposure: Double = 0, contrast: Double = 1, saturation: Double = 1) {
        self.version = version
        self.exposure = exposure
        self.contrast = contrast
        self.saturation = saturation
    }

    private enum CodingKeys: String, CodingKey {
        case version, exposure, contrast, saturation, whites, blacks, midtones, blackPointRed, blackPointGreen, blackPointBlue, whiteBalanceRed, whiteBalanceGreen, whiteBalanceBlue, dehaze, hueSaturation, toneCurve, subjectMask, highlights, shadows, temperature, tint, vibrance, sharpening, noiseReduction, fringeReduction, lensCorrection, faceSmoothing, faceRegions, eyeRegions, faceBrightness, eyeClarity, eyeLight, teethRegions, teethWhitening, cornerExposure, localExposure, maskFeather, lightingMask, localColor, retouchStrokes, cleanPortrait, crop, straighten
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        exposure = try c.decodeIfPresent(Double.self, forKey: .exposure) ?? 0
        contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 1
        saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 1
        whites = try c.decodeIfPresent(Double.self, forKey: .whites) ?? 0
        blacks = try c.decodeIfPresent(Double.self, forKey: .blacks) ?? 0
        midtones = try c.decodeIfPresent(Double.self, forKey: .midtones) ?? 0
        blackPointRed = try c.decodeIfPresent(Double.self, forKey: .blackPointRed) ?? 0
        blackPointGreen = try c.decodeIfPresent(Double.self, forKey: .blackPointGreen) ?? 0
        blackPointBlue = try c.decodeIfPresent(Double.self, forKey: .blackPointBlue) ?? 0
        whiteBalanceRed = try c.decodeIfPresent(Double.self, forKey: .whiteBalanceRed) ?? 1
        whiteBalanceGreen = try c.decodeIfPresent(Double.self, forKey: .whiteBalanceGreen) ?? 1
        whiteBalanceBlue = try c.decodeIfPresent(Double.self, forKey: .whiteBalanceBlue) ?? 1
        dehaze = try c.decodeIfPresent(Double.self, forKey: .dehaze) ?? 0
        let decodedHue = try c.decodeIfPresent([Double].self, forKey: .hueSaturation) ?? []
        hueSaturation = Array((decodedHue + Array(repeating: 0, count: 8)).prefix(8))
        toneCurve = try c.decodeIfPresent([ToneCurvePoint].self, forKey: .toneCurve) ?? []
        subjectMask = try c.decodeIfPresent(SubjectMaskAdjustment.self, forKey: .subjectMask)
        highlights = try c.decodeIfPresent(Double.self, forKey: .highlights) ?? 0
        shadows = try c.decodeIfPresent(Double.self, forKey: .shadows) ?? 0
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 0
        tint = try c.decodeIfPresent(Double.self, forKey: .tint) ?? 0
        vibrance = try c.decodeIfPresent(Double.self, forKey: .vibrance) ?? 0
        sharpening = try c.decodeIfPresent(Double.self, forKey: .sharpening) ?? 0
        noiseReduction = try c.decodeIfPresent(Double.self, forKey: .noiseReduction) ?? 0
        fringeReduction = try c.decodeIfPresent(Double.self, forKey: .fringeReduction) ?? 0
        lensCorrection = try c.decodeIfPresent(Bool.self, forKey: .lensCorrection) ?? true
        faceSmoothing = try c.decodeIfPresent(Double.self, forKey: .faceSmoothing) ?? 0
        faceRegions = try c.decodeIfPresent([FaceRegion].self, forKey: .faceRegions) ?? []
        eyeRegions = try c.decodeIfPresent([FaceRegion].self, forKey: .eyeRegions) ?? []
        faceBrightness = try c.decodeIfPresent(Double.self, forKey: .faceBrightness) ?? 0
        eyeClarity = try c.decodeIfPresent(Double.self, forKey: .eyeClarity) ?? 0
        eyeLight = try c.decodeIfPresent(Double.self, forKey: .eyeLight) ?? 0
        // The first version saved plain areas that could be fingers; those are dropped.
        teethRegions = (try? c.decodeIfPresent([TeethRegion].self, forKey: .teethRegions)) ?? []
        teethWhitening = try c.decodeIfPresent(Double.self, forKey: .teethWhitening) ?? 0
        cornerExposure = try c.decodeIfPresent(Double.self, forKey: .cornerExposure) ?? 0
        localExposure = try c.decodeIfPresent(Double.self, forKey: .localExposure) ?? 0
        maskFeather = try c.decodeIfPresent(Double.self, forKey: .maskFeather) ?? 0.25
        lightingMask = try c.decodeIfPresent(LightingMask.self, forKey: .lightingMask)
        localColor = try c.decodeIfPresent(LocalColorAdjustment.self, forKey: .localColor)
        retouchStrokes = try c.decodeIfPresent([RetouchStroke].self, forKey: .retouchStrokes) ?? []
        cleanPortrait = try c.decodeIfPresent(CleanPortraitEdit.self, forKey: .cleanPortrait)
        crop = try c.decodeIfPresent(CropRegion.self, forKey: .crop)
        straighten = try c.decodeIfPresent(Double.self, forKey: .straighten) ?? 0
    }

}
