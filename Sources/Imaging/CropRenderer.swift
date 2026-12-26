import Foundation
import CoreGraphics
import Core

/// Straightening and cropping run last, so masks, faces and retouching keep
/// their positions relative to the whole photo.
enum CropRenderer {
    static func apply(_ image: CGImage, recipe: EditRecipe) throws -> CGImage {
        let crop = recipe.crop ?? .full
        guard recipe.straighten != 0 || !crop.isFull else { return image }
        let w = Double(image.width), h = Double(image.height)
        let left = min(w - 1, max(0, (crop.x * w).rounded())), top = min(h - 1, max(0, (crop.y * h).rounded()))
        let width = max(1, min(w - left, (crop.width * w).rounded())), height = max(1, min(h - top, (crop.height * h).rounded()))
        if recipe.straighten == 0 {
            guard let cropped = image.cropping(to: CGRect(x: left, y: top, width: width, height: height)) else { throw RenderError.cannotRender }
            return cropped
        }
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        func makeContext(_ space: CGColorSpace?) -> CGContext? {
            guard let space, space.model == .rgb else { return nil }
            return CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info)
        }
        guard let context = makeContext(image.colorSpace) ?? makeContext(CGColorSpace(name: CGColorSpace.sRGB)) else { throw RenderError.cannotRender }
        context.interpolationQuality = .high
        // Core Graphics measures up from the bottom, so clockwise is negative.
        context.translateBy(x: w / 2 - left, y: h / 2 - (h - top - height))
        context.rotate(by: -recipe.straighten * .pi / 180)
        context.draw(image, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
        guard let result = context.makeImage() else { throw RenderError.cannotRender }
        return result
    }
}
