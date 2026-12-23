import Foundation

public enum MediaKind: String, Codable, CaseIterable, Sendable {
    case raw, jpeg, heif, video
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

public struct MaskPoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}
public enum MaskShape: String, Codable, Hashable, Sendable, CaseIterable {
    case oval, rectangle, brush
}
public struct LightingMask: Codable, Hashable, Sendable {
    public var shape: MaskShape
    public var points: [MaskPoint]
    public init(shape: MaskShape, points: [MaskPoint]) { self.shape = shape; self.points = points }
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

/// Versioned, non-destructive edit settings. The original file is never changed.
public struct EditRecipe: Codable, Hashable, Sendable {
    public var version: Int
    public var exposure: Double
    public var contrast: Double
    public var saturation: Double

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
    public var cornerExposure: Double = 0
    public var localExposure: Double = 0
    public var maskFeather: Double = 0.25
    public var lightingMask: LightingMask?
    public var retouchStrokes: [RetouchStroke] = []

    public init(version: Int = 1, exposure: Double = 0, contrast: Double = 1, saturation: Double = 1) {
        self.version = version
        self.exposure = exposure
        self.contrast = contrast
        self.saturation = saturation
    }

    private enum CodingKeys: String, CodingKey {
        case version, exposure, contrast, saturation, highlights, shadows, temperature, tint, vibrance, sharpening, noiseReduction, fringeReduction, lensCorrection, faceSmoothing, faceRegions, eyeRegions, faceBrightness, eyeClarity, cornerExposure, localExposure, maskFeather, lightingMask, retouchStrokes
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        exposure = try c.decodeIfPresent(Double.self, forKey: .exposure) ?? 0
        contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 1
        saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 1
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
        cornerExposure = try c.decodeIfPresent(Double.self, forKey: .cornerExposure) ?? 0
        localExposure = try c.decodeIfPresent(Double.self, forKey: .localExposure) ?? 0
        maskFeather = try c.decodeIfPresent(Double.self, forKey: .maskFeather) ?? 0.25
        lightingMask = try c.decodeIfPresent(LightingMask.self, forKey: .lightingMask)
        retouchStrokes = try c.decodeIfPresent([RetouchStroke].self, forKey: .retouchStrokes) ?? []
    }
}
