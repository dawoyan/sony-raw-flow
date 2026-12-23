import Foundation

public enum SonyCoordinateSpace: Sendable { case unrotated, displayOriented }
public struct AFSize: Equatable, Sendable {
    public let width: Double, height: Double
    public init(width: Double, height: Double) { self.width = width; self.height = height }
}
/// Top-left origin throughout. Sony coordinate convention remains unverified.
/// Rotation is clockwise in screen coordinates. Crop is normalized in the rotated
/// image bounding box; zoom is relative to fit, and pan is in view points.
public struct ImageTransform: Sendable {
    public let sensorSize: AFSize, viewSize: AFSize
    public let orientation: Int, coordinateSpace: SonyCoordinateSpace
    public let rotationRadians: Double, crop: AFRect, zoom: Double, pan: AFPoint
    public init?(sensorSize: AFSize, viewSize: AFSize, orientation: Int = 1, coordinateSpace: SonyCoordinateSpace = .unrotated,
                 rotationRadians: Double = 0, crop: AFRect = AFRect(x: 0, y: 0, width: 1, height: 1),
                 zoom: Double = 1, pan: AFPoint = AFPoint(x: 0, y: 0)) {
        let numbers = [sensorSize.width,sensorSize.height,viewSize.width,viewSize.height,rotationRadians,crop.x,crop.y,crop.width,crop.height,zoom,pan.x,pan.y]
        guard numbers.allSatisfy(\.isFinite), sensorSize.width > 0, sensorSize.height > 0, viewSize.width > 0, viewSize.height > 0, (1...8).contains(orientation), crop.width > 0, crop.height > 0, crop.x >= 0, crop.y >= 0, crop.x+crop.width <= 1.00000001, crop.y+crop.height <= 1.00000001, zoom > 0 else { return nil }
        self.sensorSize = sensorSize; self.viewSize = viewSize; self.orientation = orientation; self.coordinateSpace = coordinateSpace
        self.rotationRadians = rotationRadians; self.crop = crop; self.zoom = zoom; self.pan = pan
    }
    public var orientedSize: AFSize { (5...8).contains(orientation) ? AFSize(width: sensorSize.height, height: sensorSize.width) : sensorSize }
    public var rotatedSize: AFSize {
        let o = orientedSize, c = abs(cos(rotationRadians)), s = abs(sin(rotationRadians))
        return AFSize(width: o.width*c+o.height*s, height: o.width*s+o.height*c)
    }
    public var viewImageRect: AFRect {
        let r = rotatedSize, width = r.width*crop.width, height = r.height*crop.height
        let scale = min(viewSize.width/width, viewSize.height/height)*zoom
        let w = width*scale, h = height*scale
        return AFRect(x: (viewSize.width-w)/2+pan.x, y: (viewSize.height-h)/2+pan.y, width: w, height: h)
    }
    /// Input is normalized to the selected Sony coordinate space; output is in view points.
    public func forward(_ point: AFPoint, clip: Bool = true) -> AFPoint? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        let p = coordinateSpace == .unrotated ? orient(point, orientation) : point
        let o = orientedSize, r = rotatedSize, c = cos(rotationRadians), s = sin(rotationRadians)
        let x = (p.x-0.5)*o.width, y = (p.y-0.5)*o.height
        let q = AFPoint(x: (c*x-s*y)/r.width+0.5, y: (s*x+c*y)/r.height+0.5)
        let cropped = AFPoint(x: (q.x-crop.x)/crop.width, y: (q.y-crop.y)/crop.height)
        if clip && (!(0...1).contains(cropped.x) || !(0...1).contains(cropped.y)) { return nil }
        let v = viewImageRect
        return AFPoint(x: v.x+cropped.x*v.width, y: v.y+cropped.y*v.height)
    }
    public func inverse(_ viewPoint: AFPoint, clip: Bool = true) -> AFPoint? {
        let v = viewImageRect
        let x = (viewPoint.x-v.x)/v.width, y = (viewPoint.y-v.y)/v.height
        guard x.isFinite, y.isFinite, !clip || ((0...1).contains(x) && (0...1).contains(y)) else { return nil }
        let qx = (crop.x+x*crop.width-0.5)*rotatedSize.width, qy = (crop.y+y*crop.height-0.5)*rotatedSize.height
        let c = cos(rotationRadians), s = sin(rotationRadians), o = orientedSize
        let oriented = AFPoint(x: (c*qx+s*qy)/o.width+0.5, y: (-s*qx+c*qy)/o.height+0.5)
        return coordinateSpace == .unrotated ? orient(oriented, inverseOrientation(orientation)) : oriented
    }
    /// Rotation turns rectangles into quadrilaterals. Keep the corners for exact inverse mapping.
    public func forwardCorners(_ rect: AFRect) -> [AFPoint] {
        [AFPoint(x: rect.x,y: rect.y), AFPoint(x: rect.x+rect.width,y: rect.y), AFPoint(x: rect.x+rect.width,y: rect.y+rect.height), AFPoint(x: rect.x,y: rect.y+rect.height)].compactMap { forward($0, clip: false) }
    }
    public func forwardBounds(_ rect: AFRect) -> AFRect? {
        let p = forwardCorners(rect)
        guard p.count == 4, let minX = p.map(\.x).min(), let maxX = p.map(\.x).max(), let minY = p.map(\.y).min(), let maxY = p.map(\.y).max() else { return nil }
        return AFRect(x: minX, y: minY, width: maxX-minX, height: maxY-minY)
    }
    public func inverseCorners(_ points: [AFPoint]) -> [AFPoint] { points.compactMap { inverse($0, clip: false) } }
    /// Returns the bounding box in source coordinates. For exact recovery after
    /// arbitrary rotation, use inverseCorners with the original quadrilateral.
    public func inverseBounds(_ rect: AFRect) -> AFRect? {
        let p = inverseCorners([AFPoint(x: rect.x,y: rect.y), AFPoint(x: rect.x+rect.width,y: rect.y), AFPoint(x: rect.x+rect.width,y: rect.y+rect.height), AFPoint(x: rect.x,y: rect.y+rect.height)])
        guard p.count == 4, let minX = p.map(\.x).min(), let maxX = p.map(\.x).max(), let minY = p.map(\.y).min(), let maxY = p.map(\.y).max() else { return nil }
        return AFRect(x: minX,y: minY,width: maxX-minX,height: maxY-minY)
    }
    public func panToCenter(_ point: AFPoint) -> AFPoint {
        AFPoint(x: pan.x + viewSize.width/2-point.x, y: pan.y + viewSize.height/2-point.y)
    }
    /// Zoom at which one sensor pixel covers one physical display pixel.
    public func zoomForActualPixels(backingScaleFactor: Double) -> Double? {
        guard backingScaleFactor.isFinite, backingScaleFactor > 0 else { return nil }
        let fit = viewImageRect.width / (rotatedSize.width*crop.width) / zoom
        return 1/(fit*backingScaleFactor)
    }
}
private func inverseOrientation(_ orientation: Int) -> Int { orientation == 6 ? 8 : orientation == 8 ? 6 : orientation }
private func orient(_ p: AFPoint, _ orientation: Int) -> AFPoint {
    switch orientation {
    case 2: return AFPoint(x: 1-p.x,y: p.y)
    case 3: return AFPoint(x: 1-p.x,y: 1-p.y)
    case 4: return AFPoint(x: p.x,y: 1-p.y)
    case 5: return AFPoint(x: p.y,y: p.x)
    case 6: return AFPoint(x: 1-p.y,y: p.x)
    case 7: return AFPoint(x: 1-p.y,y: 1-p.x)
    case 8: return AFPoint(x: p.y,y: 1-p.x)
    default: return p
    }
}

public enum ZoomTargetSource: String, Sendable { case focusPoint, eye, face, center }
public struct ZoomTarget: Sendable {
    public let point: AFPoint
    public let source: ZoomTargetSource
}
public enum ZoomTargetSelector {
    /// Sony and Vision inputs use their respective source coordinate spaces.
    public static func select(sony: AFValue<AFPoint>?, eyes: [AFRect], faces: [AFRect], sonyTransform: ImageTransform, visionTransform: ImageTransform) -> ZoomTarget {
        if let sony, sony.confidence != .low, let p = sonyTransform.forward(sony.value) { return ZoomTarget(point: p, source: .focusPoint) }
        func visible(_ rects: [AFRect]) -> AFPoint? {
            for r in rects {
                if let p = visionTransform.forward(AFPoint(x: r.x+r.width/2,y: r.y+r.height/2)) { return p }
            }
            return nil
        }
        if let p = visible(eyes) { return ZoomTarget(point: p, source: .eye) }
        if let p = visible(faces) { return ZoomTarget(point: p, source: .face) }
        return ZoomTarget(point: AFPoint(x: sonyTransform.viewSize.width/2,y: sonyTransform.viewSize.height/2), source: .center)
    }
}
