import Foundation

public struct SubpixelAlignment: Sendable {
    public let translation: SubpixelTranslation
    public let meanSquaredError: Double
}
/// Luminance-only, translation-only pyramid search. No rotation or local warp yet.
public enum PyramidAligner {
    public static func align(reference: LinearFrame, source: LinearFrame, maxShift: Int = 32) throws -> SubpixelAlignment {
        guard reference.width == source.width, reference.height == source.height else { throw MergeError.dimensionsMismatch }
        guard maxShift >= 0, maxShift <= min(reference.width, reference.height)/4, min(reference.width,reference.height) >= 32 else { throw MergeError.invalidFrame }
        var references = [reference], sources = [source]
        while references.count < 5 && min(references.last!.width, references.last!.height) >= 64 {
            references.append(try downsample(references.last!)); sources.append(try downsample(sources.last!))
        }
        var x = 0.0, y = 0.0, bestError = Double.infinity
        for level in stride(from: references.count-1, through: 0, by: -1) {
            try Task.checkCancellation()
            let ref = references[level], src = sources[level]
            if level != references.count-1 { x *= 2; y *= 2 }
            let radius = level == references.count-1 ? max(1, Int(ceil(Double(maxShift)/pow(2,Double(level))))) : 2
            var candidate = (x,y,Double.infinity)
            for dy in -radius...radius { for dx in -radius...radius {
                let tx = x+Double(dx), ty = y+Double(dy)
                let e = error(ref, src, tx, ty)
                if e < candidate.2 { candidate = (tx,ty,e) }
            } }
            x = candidate.0; y = candidate.1; bestError = candidate.2
        }
        let anchorX = x, anchorY = y
        for j in -8...8 { for i in -8...8 {
            let tx = anchorX+Double(i)/8, ty = anchorY+Double(j)/8
            let e = error(reference, source, tx, ty)
            if e < bestError { x = tx; y = ty; bestError = e }
        } }
        let pixels = reference.pixels
        let mean = pixels.reduce(0.0) { $0+Double($1) } / Double(pixels.count)
        let variance = pixels.reduce(0.0) { $0+pow(Double($1)-mean,2) } / Double(pixels.count)
        guard variance > 1e-8, bestError.isFinite, bestError/variance < 0.5,
              abs(x) <= Double(maxShift)+1, abs(y) <= Double(maxShift)+1 else { throw MergeError.alignmentFailed }
        return SubpixelAlignment(translation: .init(x: x, y: y), meanSquaredError: bestError)
    }
    private static func downsample(_ frame: LinearFrame) throws -> LinearFrame {
        let w = frame.width/2, h = frame.height/2
        var pixels = [Float](); pixels.reserveCapacity(w*h)
        for y in 0..<h { for x in 0..<w {
            let i = 2*y*frame.width+2*x
            pixels.append((frame.pixels[i]+frame.pixels[i+1]+frame.pixels[i+frame.width]+frame.pixels[i+frame.width+1])/4)
        } }
        return try LinearFrame(width: w, height: h, pixels: pixels)
    }
    private static func error(_ a: LinearFrame, _ b: LinearFrame, _ dx: Double, _ dy: Double) -> Double {
        let w = a.width, h = a.height, margin = max(2, Int(ceil(max(abs(dx),abs(dy))))+1)
        guard w > 2*margin, h > 2*margin else { return .infinity }
        let step = max(1, min(w,h)/128)
        var sum = 0.0, count = 0
        for y in stride(from: margin, to: h-margin, by: step) { for x in stride(from: margin, to: w-margin, by: step) {
            let sx = Double(x)+dx, sy = Double(y)+dy, ix = Int(sx), iy = Int(sy)
            let fx = sx-Double(ix), fy = sy-Double(iy)
            let p = b.pixels
            let top = Double(p[iy*w+ix])*(1-fx)+Double(p[iy*w+ix+1])*fx
            let bottom = Double(p[(iy+1)*w+ix])*(1-fx)+Double(p[(iy+1)*w+ix+1])*fx
            let d = Double(a.pixels[y*w+x])-(top*(1-fy)+bottom*fy)
            sum += d*d; count += 1
        } }
        return count > 0 ? sum/Double(count) : .infinity
    }
}
