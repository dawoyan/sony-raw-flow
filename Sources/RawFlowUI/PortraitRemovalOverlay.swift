import SwiftUI
import Core

/// Displays the selected area while using the existing mask brush interaction.
struct PortraitRemovalOverlay: View {
    let mask: SubjectMaskAdjustment
    let subject: SubjectMaskAdjustment
    let candidates: [SubjectMaskAdjustment]
    let selected: Set<Int>
    let diameter: Double
    let protecting: Bool
    let onStroke: ([MaskPoint]) -> Void

    private var maskImage: NSImage? {
        guard mask.width > 0, mask.height > 0, mask.width <= Int.max / mask.height,
              mask.mask.count == mask.width * mask.height, subject.width == mask.width,
              subject.height == mask.height, subject.mask.count == mask.mask.count else { return nil }
        let samples = [UInt8](mask.mask), protected = [UInt8](subject.mask)
        var rgba = [UInt8](repeating: 0, count: samples.count * 4)
        for i in samples.indices {
            if protected[i] > 0 { rgba[i*4+1] = 255; rgba[i*4+3] = protected[i] / 2 }
            if samples[i] > 0 { rgba[i*4] = 255; rgba[i*4+1] = 0; rgba[i*4+3] = samples[i] / 2 }
        }
        for (index, candidate) in candidates.enumerated() where candidate.width == mask.width && candidate.height == mask.height && candidate.mask.count == samples.count {
            let pixels = [UInt8](candidate.mask)
            for y in 0..<mask.height { for x in 0..<mask.width {
                let i = y * mask.width + x
                guard pixels[i] > 0 else { continue }
                let edge = x == 0 || y == 0 || x == mask.width-1 || y == mask.height-1 || pixels[i-1] == 0 || pixels[i+1] == 0 || pixels[i-mask.width] == 0 || pixels[i+mask.width] == 0
                if edge { rgba[i*4] = 255; rgba[i*4+1] = selected.contains(index) ? 150 : 255; rgba[i*4+2] = selected.contains(index) ? 0 : 255; rgba[i*4+3] = 255 }
            } }
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let image = CGImage(width: mask.width, height: mask.height, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: mask.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: mask.width, height: mask.height))
    }

    var body: some View {
        ZStack {
            if let maskImage { Image(nsImage: maskImage).resizable().interpolation(.none).allowsHitTesting(false) }
            SubjectMaskDrawingOverlay(diameter: diameter, include: protecting, onStroke: onStroke)
        }
    }
}
