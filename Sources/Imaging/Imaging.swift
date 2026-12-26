import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics
import ImageIO
import Metal
import Core

public enum RenderError: LocalizedError {
    case cannotDecode, cannotRender, rawDecodeUnavailable
    public var errorDescription: String? {
        switch self {
        case .cannotDecode: return "This photo could not be decoded. Check that the drive is connected and the format is supported."
        case .cannotRender: return "This photo could not be rendered."
        case .rawDecodeUnavailable: return "The RAW photo could not be decoded; its embedded preview was not exported."
        }
    }
}

public struct PlainRAWRenderResult {
    public let image: CGImage
    public let backend: String
    public init(image: CGImage, backend: String) { self.image = image; self.backend = backend }
}

/// Shared context avoids repeatedly creating expensive Metal resources.
public enum PhotoRenderer {
    private static let outputColorSpace = CGColorSpace(name: CGColorSpace.displayP3)!
    private static let context: CIContext = {
        let options: [CIContextOption: Any] = [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!, .outputColorSpace: outputColorSpace]
        if let device = MTLCreateSystemDefaultDevice() { return CIContext(mtlDevice: device, options: options) }
        return CIContext(options: options)
    }()

    private static let softwareContext = CIContext(options: [.useSoftwareRenderer: true, .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!, .outputColorSpace: outputColorSpace])

    /// `maximumDimension` limits the long edge after cropping.
    public static func render(url: URL, recipe: EditRecipe, maximumDimension: CGFloat = 1600) throws -> CGImage {
        try Task.checkCancellation()
        if isUnedited(recipe) {
            if url.pathExtension.lowercased() == "arw" {
                return try renderPlainRAW(url: url, maximumDimension: maximumDimension)
            }
            if let original = renderOriginalRaster(url: url, maximumDimension: maximumDimension) { return original }
        }
        return try CropRenderer.apply(renderUncropped(url: url, recipe: recipe, maximumDimension: maximumDimension), recipe: recipe)
    }

    /// Plain system RAW rendering, with all per-file CIRAWFilter defaults intact.
    /// The only explicit conversion is the final conversion to the app output profile.
    public static func renderPlainRAW(url: URL, maximumDimension: CGFloat = .greatestFiniteMagnitude) throws -> CGImage {
        try renderPlainRAWWithReport(url: url, maximumDimension: maximumDimension).image
    }

    public static func renderPlainRAWWithReport(url: URL, maximumDimension: CGFloat = .greatestFiniteMagnitude) throws -> PlainRAWRenderResult {
        guard url.pathExtension.lowercased() == "arw" else { throw RenderError.cannotDecode }
        if let raw = CIRAWFilter(imageURL: url), let rawImage = raw.outputImage {
            let extent = rawImage.extent.integral
            let scale = min(1, maximumDimension / max(extent.width, extent.height))
            let scaled = scale < 1 ? rawImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : rawImage
            if let image = context.createCGImage(scaled, from: scaled.extent, format: .RGBA8, colorSpace: outputColorSpace)
                ?? softwareContext.createCGImage(scaled, from: scaled.extent, format: .RGBA8, colorSpace: outputColorSpace),
               hasVisiblePixels(image) {
                return PlainRAWRenderResult(image: image, backend: "CIRAWFilter per-file defaults")
            }
        }
        throw RenderError.rawDecodeUnavailable
    }

    private static func hasVisiblePixels(_ image: CGImage) -> Bool {
        guard let pixels = try? RetouchBitmap.pixels(image, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return false }
        return stride(from: 0, to: pixels.rgba.count, by: 4).contains { i in pixels.rgba[i] > 2 || pixels.rgba[i+1] > 2 || pixels.rgba[i+2] > 2 }
    }

    private static func imageIOSystemDecode(url: URL, maximumDimension: CGFloat) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { throw RenderError.cannotDecode }
        let limit: Int
        if maximumDimension.isFinite { limit = max(1, Int(min(maximumDimension, CGFloat(Int.max / 4)))) }
        else {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 1
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 1
            limit = max(1, max(width, height))
        }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary) else { throw RenderError.cannotRender }
        return image
    }

    private static func embeddedCameraPreview(url: URL, maximumDimension: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let limit = maximumDimension.isFinite ? max(1, Int(min(maximumDimension, CGFloat(Int.max / 4)))) : 1600
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    private static func renderCPUFallback(url: URL, recipe: EditRecipe, maximumDimension: CGFloat) throws -> CGImage {
        let source: CGImage
        if url.pathExtension.lowercased() == "arw" { source = try imageIOSystemDecode(url: url, maximumDimension: maximumDimension) }
        else if let raster = renderOriginalRaster(url: url, maximumDimension: maximumDimension) { source = raster }
        else { throw RenderError.cannotDecode }
        let pixels = try RetouchBitmap.pixels(source, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        var bytes = pixels.rgba
        let exposure = pow(2, max(-10, min(10, recipe.exposure)))
        for i in stride(from: 0, to: bytes.count, by: 4) {
            if recipe.exposure >= 10 { bytes[i] = 255; bytes[i+1] = 255; bytes[i+2] = 255; continue }
            if recipe.exposure <= -10 { bytes[i] = 0; bytes[i+1] = 0; bytes[i+2] = 0; continue }
            var rgb = (linear(Double(bytes[i]) / 255), linear(Double(bytes[i+1]) / 255), linear(Double(bytes[i+2]) / 255))
            rgb.0 = max(0, (rgb.0 * recipe.whiteBalanceRed + recipe.blackPointRed) * exposure)
            rgb.1 = max(0, (rgb.1 * recipe.whiteBalanceGreen + recipe.blackPointGreen) * exposure)
            rgb.2 = max(0, (rgb.2 * recipe.whiteBalanceBlue + recipe.blackPointBlue) * exposure)
            let luma = 0.2126*rgb.0 + 0.7152*rgb.1 + 0.0722*rgb.2
            let shadowMask = pow(max(0, 1 - min(1, luma / 0.75)), 2)
            let highlightMask = pow(max(0, min(1, (luma - 0.35) / 0.65)), 2)
            let shadowGain = 1 + max(-0.9, min(2.5, recipe.shadows)) * shadowMask * 0.8
            let highlightGain = 1 - max(-1, min(1, recipe.highlights)) * highlightMask * 1.4
            let gain = max(0, shadowGain * highlightGain)
            let adjustedLuma = 0.2126*rgb.0 + 0.7152*rgb.1 + 0.0722*rgb.2
            let sat = max(0, min(2, recipe.saturation))
            let contrastGain = pow(2, ToneAdjustment.contrastStops(luminance: adjustedLuma * gain, contrast: recipe.contrast))
            for c in 0..<3 {
                var v = [rgb.0, rgb.1, rgb.2][c] * gain
                v = (adjustedLuma * (1-sat) + v*sat)
                v *= contrastGain
                bytes[i+c] = UInt8(max(0, min(255, (srgb(v) * 255).rounded())))
            }
        }
        return try RetouchBitmap.image(RetouchPixels(width: pixels.width, height: pixels.height, rgba: bytes), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    private static func linear(_ x: Double) -> Double { x <= 0.04045 ? x/12.92 : pow((x+0.055)/1.055, 2.4) }
    private static func srgb(_ x: Double) -> Double { let v=max(0,min(1,x)); return v <= 0.0031308 ? 12.92*v : 1.055*pow(v,1/2.4)-0.055 }

    private static func isUnedited(_ recipe: EditRecipe) -> Bool {
        recipe.exposure == 0 && recipe.contrast == 1 && recipe.saturation == 1 && recipe.whites == 0 && recipe.blacks == 0 && recipe.midtones == 0 &&
        recipe.blackPointRed == 0 && recipe.blackPointGreen == 0 && recipe.blackPointBlue == 0 &&
        recipe.whiteBalanceRed == 1 && recipe.whiteBalanceGreen == 1 && recipe.whiteBalanceBlue == 1 && recipe.dehaze == 0 &&
        recipe.hueSaturation.allSatisfy { $0 == 0 } && recipe.toneCurve.isEmpty && recipe.subjectMask == nil &&
        recipe.highlights == 0 && recipe.shadows == 0 && recipe.temperature == 0 && recipe.tint == 0 && recipe.vibrance == 0 &&
        recipe.sharpening == 0 && recipe.noiseReduction == 0 && recipe.fringeReduction == 0 && recipe.lensCorrection &&
        recipe.faceSmoothing == 0 && recipe.faceRegions.isEmpty && recipe.eyeRegions.isEmpty && recipe.faceBrightness == 0 &&
        recipe.eyeClarity == 0 && recipe.eyeLight == 0 && recipe.teethRegions.isEmpty && recipe.teethWhitening == 0 && recipe.cornerExposure == 0 && recipe.localExposure == 0 &&
        recipe.lightingMask == nil && recipe.retouchStrokes.isEmpty && recipe.cleanPortrait == nil && recipe.crop == nil && recipe.straighten == 0
    }

    private static func renderOriginalRaster(url: URL, maximumDimension: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? maximumDimension
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? maximumDimension
        let limit = maximumDimension.isFinite ? max(1, Int(min(maximumDimension, max(width, height)))) : max(1, Int(max(width, height)))
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    private static func rawOutput(_ raw: CIRAWFilter) throws -> CIImage {
        guard let output = raw.outputImage else { throw RenderError.cannotDecode }
        return output
    }

    private static func renderUncropped(url: URL, recipe: EditRecipe, maximumDimension: CGFloat) throws -> CGImage {
        let image: CIImage
        // RAW exposure works best before the tone curve; the rest is applied as plain gain.
        var appliedExposure = 0.0
        if url.pathExtension.lowercased() == "arw" {
            guard let raw = CIRAWFilter(imageURL: url) else { throw RenderError.rawDecodeUnavailable }
            if !recipe.lensCorrection && raw.isLensCorrectionSupported { raw.isLensCorrectionEnabled = false }
            appliedExposure = max(-5, min(5, recipe.exposure))
            raw.exposure = Float(appliedExposure)
            image = try rawOutput(raw)
        } else if let input = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) {
            image = input
        } else { throw RenderError.cannotDecode }
        let extent = image.extent
        guard !extent.isEmpty, extent.width.isFinite, extent.height.isFinite else { throw RenderError.cannotDecode }
        let kept = recipe.crop ?? .full
        let scale = min(1, maximumDimension / max(1, extent.width * CGFloat(kept.width), extent.height * CGFloat(kept.height)))
        var cleaned = image
        let noiseStrength = max(0, min(1, recipe.noiseReduction))
        if noiseStrength > 0 {
            let filter = CIFilter.noiseReduction()
            filter.inputImage = image.clampedToExtent()
            filter.noiseLevel = Float(noiseStrength * 0.1)
            filter.sharpness = 0
            guard let reduced = filter.outputImage else { throw RenderError.cannotRender }
            cleaned = reduced.cropped(to: extent)
        }
        let proxy = cleaned.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let exposed = try ToneAdjustment.expose(proxy, stops: recipe.exposure, applied: appliedExposure)
        // Version-1 recipes store highlight reduction as a positive number.
        // The UI displays its inverse so moving right always brightens highlights.
        let toned = try ToneAdjustment.apply(exposed, highlights: -recipe.highlights, shadows: recipe.shadows)
        let colorAdjusted = try ColorRecipeAdjustment.apply(toned, recipe: recipe)
        var output = colorAdjusted
        if recipe.contrast != 1 || recipe.saturation != 1 {
            let color = CIFilter.colorControls()
            color.inputImage = try ToneAdjustment.applyContrast(output, contrast: recipe.contrast)
            color.saturation = Float(recipe.saturation)
            // Saturation can push dark tones below zero, which later steps would turn into odd colors.
            let floor = CIFilter.colorClamp(); floor.inputImage = color.outputImage
            floor.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0); floor.maxComponents = CIVector(x: 64, y: 64, z: 64, w: 1)
            guard let clamped = floor.outputImage else { throw RenderError.cannotRender }
            output = clamped
        }
        if recipe.fringeReduction > 0 {
            output = try reduceColorFringing(output, strength: recipe.fringeReduction)
        }
        if recipe.temperature != 0 || recipe.tint != 0 {
            let filter = CIFilter.temperatureAndTint()
            filter.inputImage = output
            filter.neutral = CIVector(x: 6500, y: 0)
            filter.targetNeutral = CIVector(x: 6500 - recipe.temperature, y: recipe.tint)
            guard let adjusted = filter.outputImage else { throw RenderError.cannotRender }; output = adjusted
        }
        if recipe.vibrance != 0 {
            let filter = CIFilter.vibrance(); filter.inputImage = output; filter.amount = Float(recipe.vibrance)
            guard let adjusted = filter.outputImage else { throw RenderError.cannotRender }; output = adjusted
        }
        if recipe.faceSmoothing > 0 && !recipe.faceRegions.isEmpty {
            let bounds = output.extent
            let strength = min(0.6, max(0, recipe.faceSmoothing))
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = output.clampedToExtent()
            blur.radius = Float(max(0.5, min(bounds.width, bounds.height) * 0.0025))
            guard let blurred = blur.outputImage?.cropped(to: bounds) else { throw RenderError.cannotRender }
            var mask = CIImage(color: .black).cropped(to: bounds)
            for face in recipe.faceRegions {
                let width = CGFloat(face.width) * bounds.width
                let height = CGFloat(face.height) * bounds.height
                guard width > 0, height > 0 else { continue }
                let cx = bounds.minX + CGFloat(face.x + face.width / 2) * bounds.width
                let cy = bounds.minY + CGFloat(face.y + face.height / 2) * bounds.height
                let stretch = height / width
                let radial = CIFilter.radialGradient()
                radial.center = CGPoint(x: cx, y: cy / stretch)
                radial.radius0 = Float(width * 0.22)
                radial.radius1 = Float(width * 0.48)
                radial.color0 = CIColor(red: strength, green: strength, blue: strength, alpha: 1)
                radial.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 1)
                guard let spot = radial.outputImage?.transformed(by: CGAffineTransform(scaleX: 1, y: stretch)).cropped(to: bounds) else { throw RenderError.cannotRender }
                let maxBlend = CIFilter.maximumCompositing(); maxBlend.inputImage = spot; maxBlend.backgroundImage = mask
                guard let combined = maxBlend.outputImage else { throw RenderError.cannotRender }; mask = combined.cropped(to: bounds)
            }
            let blend = CIFilter.blendWithMask(); blend.inputImage = blurred; blend.backgroundImage = output; blend.maskImage = mask
            guard let smoothed = blend.outputImage else { throw RenderError.cannotRender }; output = smoothed.cropped(to: bounds)
        }
        if recipe.faceBrightness > 0 && !recipe.faceRegions.isEmpty {
            let mask = try regionMask(recipe.faceRegions, bounds: output.extent)
            output = try exposureBlend(output, mask: mask, ev: min(0.8, recipe.faceBrightness))
        }
        if recipe.eyeClarity > 0 && !recipe.eyeRegions.isEmpty {
            let mask = try regionMask(recipe.eyeRegions, bounds: output.extent)
            let sharp = CIFilter.sharpenLuminance(); sharp.inputImage = output
            sharp.sharpness = Float(min(1, recipe.eyeClarity))
            let blend = CIFilter.blendWithMask(); blend.inputImage = sharp.outputImage; blend.backgroundImage = output; blend.maskImage = mask
            guard let adjusted = blend.outputImage else { throw RenderError.cannotRender }
            output = adjusted.cropped(to: output.extent)
            output = try exposureBlend(output, mask: mask, ev: min(0.2, recipe.eyeClarity * 0.2))
        }
        if recipe.eyeLight > 0 && !recipe.eyeRegions.isEmpty {
            let mask = try regionMask(recipe.eyeRegions, bounds: output.extent)
            output = try exposureBlend(output, mask: mask, ev: min(2, recipe.eyeLight))
        }
        if recipe.teethWhitening > 0 && !recipe.teethRegions.isEmpty {
            output = try TeethWhitening.apply(output, region: regionMask(recipe.teethRegions, bounds: output.extent), amount: recipe.teethWhitening)
        }
        if recipe.cornerExposure != 0 {
            let bounds = output.extent
            let gradient = CIFilter.radialGradient()
            gradient.center = CGPoint(x: bounds.midX, y: bounds.midY)
            gradient.radius0 = Float(min(bounds.width, bounds.height) * 0.18)
            gradient.radius1 = Float(hypot(bounds.width, bounds.height) * 0.5)
            gradient.color0 = .black; gradient.color1 = .white
            guard let mask = gradient.outputImage?.cropped(to: bounds) else { throw RenderError.cannotRender }
            output = try exposureBlend(output, mask: mask, ev: recipe.cornerExposure)
        }
        if let selection = recipe.lightingMask {
            let mask = try makeMask(selection, bounds: output.extent, feather: recipe.maskFeather)
            var changed = output
            if recipe.localExposure != 0 {
                let filter = CIFilter.exposureAdjust(); filter.inputImage = changed; filter.ev = Float(recipe.localExposure)
                guard let result = filter.outputImage else { throw RenderError.cannotRender }; changed = result
            }
            if let local = recipe.localColor {
                changed = try ToneAdjustment.apply(changed, highlights: -local.highlights, shadows: local.shadows)
                let color = CIFilter.colorControls(); color.inputImage = try ToneAdjustment.applyContrast(changed, contrast: local.contrast)
                color.saturation = Float(local.saturation)
                guard let adjusted = color.outputImage else { throw RenderError.cannotRender }; changed = adjusted
                if local.temperature != 0 || local.tint != 0 {
                    let balance = CIFilter.temperatureAndTint(); balance.inputImage = changed
                    balance.neutral = CIVector(x: 6500, y: 0)
                    balance.targetNeutral = CIVector(x: 6500 - local.temperature, y: local.tint)
                    guard let adjusted = balance.outputImage else { throw RenderError.cannotRender }; changed = adjusted
                }
            }
            let blend = CIFilter.blendWithMask(); blend.inputImage = changed; blend.backgroundImage = output; blend.maskImage = mask
            guard let result = blend.outputImage else { throw RenderError.cannotRender }; output = result.cropped(to: output.extent)
        }
        if recipe.sharpening > 0 {
            let filter = CIFilter.sharpenLuminance(); filter.inputImage = output; filter.sharpness = Float(recipe.sharpening)
            guard let adjusted = filter.outputImage else { throw RenderError.cannotRender }; output = adjusted
        }
        output = try SubjectMaskRenderer.apply(output, adjustment: recipe.subjectMask)
        guard let result = context.createCGImage(output, from: output.extent, format: .RGBA8, colorSpace: outputColorSpace) ?? softwareContext.createCGImage(output, from: output.extent, format: .RGBA8, colorSpace: outputColorSpace) else { throw RenderError.cannotRender }
        guard !recipe.retouchStrokes.isEmpty else { return try CleanPortraitRenderer.apply(result, edit: recipe.cleanPortrait) }
        let retouchColorSpace = result.colorSpace?.model == .rgb ? result.colorSpace : CGColorSpace(name: CGColorSpace.sRGB)
        var pixels = try RetouchBitmap.pixels(result, colorSpace: retouchColorSpace)
        var donors: [URL: RetouchPixels] = [:]
        for stroke in recipe.retouchStrokes {
            try Task.checkCancellation()
            var donorPixels: RetouchPixels?
            if let donorURL = stroke.donorURL {
                if let cached = donors[donorURL] { donorPixels = cached }
                else {
                    var stale = false
                    let resolved = stroke.donorBookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) } ?? donorURL
                    let access = resolved.startAccessingSecurityScopedResource()
                    defer { if access { resolved.stopAccessingSecurityScopedResource() } }
                    guard FileManager.default.isReadableFile(atPath: resolved.path) else { throw RetouchError.donorUnavailable }
                    var donorRecipe = recipe
                    donorRecipe.retouchStrokes = []; donorRecipe.cleanPortrait = nil; donorRecipe.faceRegions = []; donorRecipe.eyeRegions = []; donorRecipe.teethRegions = []; donorRecipe.lightingMask = nil; donorRecipe.localColor = nil
                    let donorImage = try renderUncropped(url: resolved, recipe: donorRecipe, maximumDimension: maximumDimension)
                    let baseAspect = Double(result.width)/Double(result.height), donorAspect = Double(donorImage.width)/Double(donorImage.height)
                    guard abs(baseAspect/donorAspect - 1) < 0.01 else { throw RetouchError.donorSizeMismatch }
                    let prepared = try RetouchBitmap.pixels(donorImage, width: result.width, height: result.height, colorSpace: retouchColorSpace)
                    donors[donorURL] = prepared; donorPixels = prepared
                }
            }
            pixels = try RetouchEngine.apply(stroke, to: pixels, donor: donorPixels)
        }
        return try CleanPortraitRenderer.apply(RetouchBitmap.image(pixels, colorSpace: retouchColorSpace), edit: recipe.cleanPortrait)
    }
    private static func exposureBlend(_ image: CIImage, mask: CIImage, ev: Double) throws -> CIImage {
        let filter = CIFilter.exposureAdjust(); filter.inputImage = image; filter.ev = Float(max(-3, min(3, ev)))
        let blend = CIFilter.blendWithMask(); blend.inputImage = filter.outputImage; blend.backgroundImage = image; blend.maskImage = mask
        guard let result = blend.outputImage else { throw RenderError.cannotRender }
        return result.cropped(to: image.extent)
    }

    private static func reduceColorFringing(_ image: CIImage, strength: Double) throws -> CIImage {
        let size = 32
        let amount = Float(max(0, min(1, strength)))
        var values: [Float] = []
        values.reserveCapacity(size * size * size * 4)
        for b in 0..<size { for g in 0..<size { for r in 0..<size {
            let red = Float(r) / Float(size - 1), green = Float(g) / Float(size - 1), blue = Float(b) / Float(size - 1)
            let purple = max(0, min(red, blue) - green)
            let greenFringe = max(0, green - max(red, blue))
            let weight = min(1, max(purple, greenFringe) * 2) * amount
            let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
            values += [red + (luminance - red) * weight, green + (luminance - green) * weight, blue + (luminance - blue) * weight, 1]
        } } }
        let cube = CIFilter.colorCube(); cube.inputImage = image; cube.cubeDimension = Float(size)
        cube.cubeData = values.withUnsafeBufferPointer { Data(buffer: $0) }
        let edges = CIFilter.edges(); edges.inputImage = image; edges.intensity = 3
        let blur = CIFilter.gaussianBlur(); blur.inputImage = edges.outputImage; blur.radius = 1.5
        let blend = CIFilter.blendWithMask(); blend.inputImage = cube.outputImage; blend.backgroundImage = image; blend.maskImage = blur.outputImage
        guard let result = blend.outputImage else { throw RenderError.cannotRender }
        return result.cropped(to: image.extent)
    }

    private static func regionMask(_ regions: [FaceRegion], bounds: CGRect) throws -> CIImage {
        var mask = CIImage(color: .black).cropped(to: bounds)
        for region in regions {
            let width = CGFloat(region.width) * bounds.width, height = CGFloat(region.height) * bounds.height
            guard width > 0, height > 0 else { continue }
            let cx = bounds.minX + CGFloat(region.x + region.width / 2) * bounds.width
            let cy = bounds.minY + CGFloat(region.y + region.height / 2) * bounds.height
            let stretch = height / width
            let radial = CIFilter.radialGradient(); radial.center = CGPoint(x: cx, y: cy / stretch)
            radial.radius0 = Float(width * 0.18); radial.radius1 = Float(width * 0.5)
            radial.color0 = .white; radial.color1 = .black
            guard let spot = radial.outputImage?.transformed(by: CGAffineTransform(scaleX: 1, y: stretch)).cropped(to: bounds) else { throw RenderError.cannotRender }
            let merge = CIFilter.maximumCompositing(); merge.inputImage = spot; merge.backgroundImage = mask
            guard let result = merge.outputImage else { throw RenderError.cannotRender }; mask = result.cropped(to: bounds)
        }
        return mask
    }

    private static func makeMask(_ mask: LightingMask, bounds: CGRect, feather: Double) throws -> CIImage {
        guard !mask.points.isEmpty else { throw RenderError.cannotRender }
        if mask.shape == .linearGradient {
            guard mask.points.count >= 2 else { throw RenderError.cannotRender }
            let a = mask.points[0], b = mask.points[1]
            let gradient = CIFilter.linearGradient()
            gradient.point0 = CGPoint(x: bounds.minX + a.x * bounds.width, y: bounds.minY + a.y * bounds.height)
            gradient.point1 = CGPoint(x: bounds.minX + b.x * bounds.width, y: bounds.minY + b.y * bounds.height)
            gradient.color0 = .white; gradient.color1 = .black
            guard let image = gradient.outputImage else { throw RenderError.cannotRender }
            return image.cropped(to: bounds)
        }
        let scale = min(1, 1024 / max(bounds.width, bounds.height))
        let width = max(1, Int(bounds.width * scale)), height = max(1, Int(bounds.height * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw RenderError.cannotRender }
        context.setFillColor(gray: 0, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 1, alpha: 1); context.setStrokeColor(gray: 1, alpha: 1)
        func point(_ p: MaskPoint) -> CGPoint { CGPoint(x: min(1, max(0, p.x)) * Double(width), y: min(1, max(0, p.y)) * Double(height)) }
        if mask.shape == .brush {
            context.setLineWidth(CGFloat(min(width, height)) * 0.08); context.setLineCap(.round); context.setLineJoin(.round)
            let first = point(mask.points[0]); context.move(to: first)
            for p in mask.points.dropFirst() { context.addLine(to: point(p)) }
            if mask.points.count == 1 { context.addLine(to: CGPoint(x: first.x + 0.01, y: first.y)) }
            context.strokePath()
        } else if mask.points.count >= 2 {
            let a = point(mask.points[0]), b = point(mask.points[1])
            let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            if mask.shape == .oval { context.fillEllipse(in: rect) } else { context.fill(rect) }
        }
        guard let cg = context.makeImage() else { throw RenderError.cannotRender }
        let blur = CIFilter.gaussianBlur(); blur.inputImage = CIImage(cgImage: cg).clampedToExtent()
        blur.radius = Float(max(0, min(1, feather)) * Double(min(width, height)) * 0.08)
        guard let soft = blur.outputImage?.cropped(to: CGRect(x: 0, y: 0, width: width, height: height)) else { throw RenderError.cannotRender }
        return soft.transformed(by: CGAffineTransform(scaleX: bounds.width / CGFloat(width), y: bounds.height / CGFloat(height))).transformed(by: CGAffineTransform(translationX: bounds.minX, y: bounds.minY)).cropped(to: bounds)
    }

}
