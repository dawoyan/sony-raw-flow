import Foundation
import CoreGraphics

/// Convert to a top-left RGBA bitmap in the image's RGB color space.
enum RetouchBitmap {
    static func pixels(_ image: CGImage, width: Int? = nil, height: Int? = nil, colorSpace: CGColorSpace? = nil) throws -> RetouchPixels {
        let w = width ?? image.width, h = height ?? image.height
        guard w > 0, h > 0, w <= Int.max/h, w*h <= Int.max/4,
              let space = rgbColorSpace(colorSpace ?? image.colorSpace) else { throw RetouchError.invalidImage }
        var bytes = [UInt8](repeating: 0, count: w*h*4)
        let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
            let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4, space: space, bitmapInfo: info) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0,y: 0,width: w,height: h))
            return true
        }
        guard ok else { throw RetouchError.invalidImage }
        return try RetouchPixels(width: w,height: h,rgba: bytes)
    }
    static func image(_ pixels: RetouchPixels, colorSpace: CGColorSpace? = nil) throws -> CGImage {
        guard let space = rgbColorSpace(colorSpace),
              let provider = CGDataProvider(data: Data(pixels.rgba) as CFData),
              let image = CGImage(width: pixels.width, height: pixels.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: pixels.width*4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw RetouchError.invalidImage }
        return image
    }
    private static func rgbColorSpace(_ proposed: CGColorSpace?) -> CGColorSpace? {
        if let proposed, proposed.model == .rgb {
            let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            if CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: proposed, bitmapInfo: info) != nil { return proposed }
        }
        return CGColorSpace(name: CGColorSpace.sRGB)
    }
}
