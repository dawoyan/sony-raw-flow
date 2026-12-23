import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics
import Core

enum SubjectMaskRenderer {
    static func apply(_ image: CIImage, adjustment: SubjectMaskAdjustment?) throws -> CIImage {
        guard let adjustment, adjustment.width > 0, adjustment.height > 0,
              adjustment.width <= Int.max / adjustment.height,
              adjustment.mask.count == adjustment.width * adjustment.height else { return image }
        let extent = image.extent
        guard let gray = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) else { throw RenderError.cannotRender }
        var mask = CIImage(bitmapData: adjustment.mask, bytesPerRow: adjustment.width, size: CGSize(width: adjustment.width, height: adjustment.height), format: .R8, colorSpace: gray)
            .transformed(by: CGAffineTransform(scaleX: extent.width / CGFloat(adjustment.width), y: extent.height / CGFloat(adjustment.height)))
            .cropped(to: extent)
        if adjustment.inverted {
            let inverse = CIFilter.colorInvert(); inverse.inputImage = mask
            guard let result = inverse.outputImage else { throw RenderError.cannotRender }
            mask = result.cropped(to: extent)
        }
        let radius = max(0, min(0.08, adjustment.feather)) * min(extent.width, extent.height)
        if radius > 0.01 {
            let blur = CIFilter.gaussianBlur(); blur.inputImage = mask.clampedToExtent(); blur.radius = Float(radius)
            guard let result = blur.outputImage else { throw RenderError.cannotRender }
            mask = result.cropped(to: extent)
        }
        var changed = image
        if adjustment.exposure != 0 {
            let filter = CIFilter.exposureAdjust(); filter.inputImage = changed; filter.ev = Float(max(-3, min(3, adjustment.exposure)))
            guard let result = filter.outputImage else { throw RenderError.cannotRender }
            changed = result
        }
        if adjustment.shadows != 0 {
            let adjusted = try ToneAdjustment.apply(changed, highlights: 0, shadows: max(-1, min(1, adjustment.shadows)))
            changed = adjusted
        }
        if adjustment.contrast != 1 || adjustment.saturation != 1 {
            let filter = CIFilter.colorControls(); filter.inputImage = changed
            filter.contrast = Float(max(0.4, min(1.8, adjustment.contrast)))
            filter.saturation = Float(max(0, min(2, adjustment.saturation)))
            guard let result = filter.outputImage else { throw RenderError.cannotRender }
            changed = result
        }
        let clarity = max(0, min(1, adjustment.clarity))
        if clarity > 0 {
            let filter = CIFilter.sharpenLuminance(); filter.inputImage = changed; filter.sharpness = Float(clarity)
            guard let result = filter.outputImage else { throw RenderError.cannotRender }
            changed = result
        }
        let texture = max(0, min(1, adjustment.texture))
        if texture > 0 {
            let filter = CIFilter.unsharpMask(); filter.inputImage = changed
            filter.radius = Float(0.4 + texture * 1.2); filter.intensity = Float(texture * 0.65)
            guard let result = filter.outputImage else { throw RenderError.cannotRender }
            changed = result
        }
        let blend = CIFilter.blendWithMask(); blend.inputImage = changed; blend.backgroundImage = image; blend.maskImage = mask
        guard let result = blend.outputImage else { throw RenderError.cannotRender }
        return result.cropped(to: extent)
    }
}
