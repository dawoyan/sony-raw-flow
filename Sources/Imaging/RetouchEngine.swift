import Foundation
import Core

public enum RetouchError: LocalizedError {
    case invalidImage, invalidStroke, noSample, donorUnavailable, donorSizeMismatch
    public var errorDescription: String? {
        switch self {
        case .invalidImage: return "The photo could not be prepared for retouching."
        case .invalidStroke: return "The brush stroke is invalid."
        case .noSample: return "No usable nearby sample was found. Try a smaller area or a different source."
        case .donorUnavailable: return "The selected source photo is unavailable. Reconnect its drive or choose it again."
        case .donorSizeMismatch: return "The source photo has a different aspect ratio. Choose a photo of the same scene and framing."
        }
    }
}

/// In-memory RGBA image with a top-left origin. The implementation copies only
/// from real pixels; it does not use generative models or modify source files.
public struct RetouchPixels: Sendable {
    public let width: Int, height: Int
    public var rgba: [UInt8]
    public init(width: Int, height: Int, rgba: [UInt8]) throws {
        guard width > 0, height > 0, width <= Int.max/height, width*height <= Int.max/4, rgba.count == width*height*4 else { throw RetouchError.invalidImage }
        self.width = width; self.height = height; self.rgba = rgba
    }
}
public enum RetouchEngine {
    public static func apply(_ stroke: RetouchStroke, to input: RetouchPixels, donor: RetouchPixels? = nil) throws -> RetouchPixels {
        guard !stroke.points.isEmpty, stroke.points.count <= 10_000, stroke.size.isFinite, stroke.hardness.isFinite, stroke.strength.isFinite,
              stroke.size > 0, stroke.size <= 0.5, (0...1).contains(stroke.hardness), (0...1).contains(stroke.strength),
              stroke.donorOffsetX.isFinite, stroke.donorOffsetY.isFinite, abs(stroke.donorOffsetX) <= 1, abs(stroke.donorOffsetY) <= 1, stroke.points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && (0...1).contains($0.x) && (0...1).contains($0.y) }) else { throw RetouchError.invalidStroke }
        if stroke.donorURL != nil && donor == nil { throw RetouchError.donorUnavailable }
        if stroke.strength == 0 { return input }
        let w = input.width, h = input.height
        if let donor, donor.width != w || donor.height != h { throw RetouchError.donorSizeMismatch }
        let radius = max(1, stroke.size * Double(min(w,h))/2), inner = radius * stroke.hardness
        var mask = [UInt8](repeating: 0, count: w*h)
        func stamp(_ cx: Double, _ cy: Double) {
            let x0 = max(0,Int(floor(cx-radius))), x1 = min(w-1,Int(ceil(cx+radius)))
            let y0 = max(0,Int(floor(cy-radius))), y1 = min(h-1,Int(ceil(cy+radius)))
            guard x0 <= x1, y0 <= y1 else { return }
            for y in y0...y1 { for x in x0...x1 {
                let distance = hypot(Double(x)-cx,Double(y)-cy)
                guard distance <= radius else { continue }
                let opacity = distance <= inner ? 1 : max(0, (radius-distance)/max(0.0001,radius-inner))
                let index = y*w+x; mask[index] = max(mask[index],UInt8(min(255,max(0,Int(opacity*255)))))
            } }
        }
        let coords = stroke.points.map { (x: $0.x*Double(w-1), y: $0.y*Double(h-1)) }
        if let first = coords.first { stamp(first.x,first.y) }
        for (a,b) in zip(coords,coords.dropFirst()) {
            let distance = hypot(b.x-a.x,b.y-a.y), steps = max(1,Int(ceil(distance/max(1,radius/3))))
            for i in 1...steps { let t = Double(i)/Double(steps); stamp(a.x+(b.x-a.x)*t,a.y+(b.y-a.y)*t) }
        }
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            try Task.checkCancellation()
            for x in 0..<w where mask[y*w+x] > 0 { minX = min(minX,x); minY = min(minY,y); maxX = max(maxX,x); maxY = max(maxY,y) }
        }
        guard maxX >= minX, maxY >= minY else { throw RetouchError.invalidStroke }
        let dx: Int, dy: Int
        if donor != nil {
            dx = Int((stroke.donorOffsetX*Double(w)).rounded()); dy = Int((stroke.donorOffsetY*Double(h)).rounded())
            guard minX+dx >= 0, maxX+dx < w, minY+dy >= 0, maxY+dy < h else { throw RetouchError.noSample }
        } else {
            (dx,dy) = try automaticOffset(input, mask: mask, bounds: (minX,minY,maxX,maxY), radius: radius)
        }
        let source = donor?.rgba ?? input.rgba
        // Match the source patch's tone to the unpainted boundary. This keeps
        // texture while reducing obvious light/dark seams around small repairs.
        let correction = donor == nil ? boundaryCorrection(target: input.rgba, source: source, mask: mask, width: w, height: h, bounds: (minX,minY,maxX,maxY), dx: dx, dy: dy) : [0, 0, 0]
        var out = input
        for y in minY...maxY { try Task.checkCancellation(); for x in minX...maxX {
            let alpha = Double(mask[y*w+x])/255*stroke.strength
            guard alpha > 0 else { continue }
            let dst = (y*w+x)*4, src = ((y+dy)*w+x+dx)*4
            for c in 0..<3 {
                let adjusted = min(255,max(0,Double(source[src+c])+correction[c]))
                out.rgba[dst+c] = UInt8(clamping: Int((Double(input.rgba[dst+c])*(1-alpha)+adjusted*alpha).rounded()))
            }
        } }
        return out
    }
    private static func boundaryCorrection(target: [UInt8], source: [UInt8], mask: [UInt8], width: Int, height: Int, bounds: (Int,Int,Int,Int), dx: Int, dy: Int) -> [Double] {
        let (minX,minY,maxX,maxY) = bounds
        let step = max(1,max(maxX-minX+1,maxY-minY+1)/80)
        var differences = [[Double]](repeating: [], count: 3)
        func sample(_ x: Int, _ y: Int) {
            let sx = x+dx, sy = y+dy
            guard x >= 0, x < width, y >= 0, y < height, sx >= 0, sx < width, sy >= 0, sy < height,
                  mask[y*width+x] == 0 else { return }
            let a = (y*width+x)*4, b = (sy*width+sx)*4
            for c in 0..<3 { differences[c].append(Double(target[a+c])-Double(source[b+c])) }
        }
        for x in stride(from: minX, through: maxX, by: step) { sample(x,minY-1); sample(x,maxY+1) }
        for y in stride(from: minY, through: maxY, by: step) { sample(minX-1,y); sample(maxX+1,y) }
        return differences.map { values in
            guard !values.isEmpty else { return 0 }
            let sorted = values.sorted()
            // Avoid extreme adjustments from mismatched scenes.
            return max(-48,min(48,sorted[sorted.count/2]))
        }
    }
    private static func automaticOffset(_ image: RetouchPixels, mask: [UInt8], bounds: (Int,Int,Int,Int), radius: Double) throws -> (Int,Int) {
        let (minX,minY,maxX,maxY) = bounds, w = image.width, h = image.height
        let boxW = maxX-minX+1, boxH = maxY-minY+1
        // Compare the immediate ring around the painted area against nearby,
        // unpainted patches. Use a fixed number of samples to bound work.
        let gap = max(2,Int(radius*0.15)), step = max(1, max(boxW,boxH)/80)
        var ring: [(Int,Int)] = []
        for x in stride(from: max(0,minX-gap), through: min(w-1,maxX+gap), by: step) {
            if minY-gap >= 0 { ring.append((x,minY-gap)) }; if maxY+gap < h { ring.append((x,maxY+gap)) }
        }
        for y in stride(from: max(0,minY-gap), through: min(h-1,maxY+gap), by: step) {
            if minX-gap >= 0 { ring.append((minX-gap,y)) }; if maxX+gap < w { ring.append((maxX+gap,y)) }
        }
        guard !ring.isEmpty else { throw RetouchError.noSample }
        var best: (Int,Int,Double)?
        let xs = [-(boxW+gap), 0, boxW+gap], ys = [-(boxH+gap), 0, boxH+gap]
        for factor in 1...3 { for oy in ys { for ox in xs where ox != 0 || oy != 0 {
            let dx = ox*factor, dy = oy*factor
            guard minX+dx >= 0, maxX+dx < w, minY+dy >= 0, maxY+dy < h else { continue }
            var score = 0.0, count = 0
            for (x,y) in ring {
                let sx = x+dx, sy = y+dy
                guard sx >= 0, sx < w, sy >= 0, sy < h, mask[y*w+x] == 0, mask[sy*w+sx] == 0 else { continue }
                let a = (y*w+x)*4, b = (sy*w+sx)*4
                for c in 0..<3 { let d = Double(image.rgba[a+c])-Double(image.rgba[b+c]); score += d*d }
                count += 1
            }
            guard count >= min(8,ring.count) else { continue }
            score /= Double(count*3)
            if best == nil || score < best!.2 { best = (dx,dy,score) }
        } } }
        guard let best else { throw RetouchError.noSample }
        return (best.0,best.1)
    }
}
