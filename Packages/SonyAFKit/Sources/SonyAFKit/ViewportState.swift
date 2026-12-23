import Foundation

/// Viewport coordinates are top-left view points; image size is in output pixels.
/// Scale is physical display pixels per image pixel.
public struct ViewportState: Sendable {
    public private(set) var imageSize: AFSize
    public private(set) var viewSize: AFSize
    public private(set) var backingScale: Double
    public private(set) var scale: Double
    /// Image position under the view center, normalized to the cropped image.
    public private(set) var center: AFPoint
    public var fitScale: Double { min(viewSize.width/imageSize.width, viewSize.height/imageSize.height)*backingScale }
    public var isFit: Bool { abs(scale-fitScale) < 1e-8 }
    public var imageRect: AFRect {
        let w = imageSize.width*scale/backingScale, h = imageSize.height*scale/backingScale
        return AFRect(x: viewSize.width/2-center.x*w,y: viewSize.height/2-center.y*h,width: w,height: h)
    }
    public init?(imageSize: AFSize, viewSize: AFSize, backingScale: Double) {
        guard [imageSize.width,imageSize.height,viewSize.width,viewSize.height,backingScale].allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        self.imageSize = imageSize; self.viewSize = viewSize; self.backingScale = backingScale
        self.scale = min(viewSize.width/imageSize.width,viewSize.height/imageSize.height)*backingScale
        self.center = AFPoint(x: 0.5,y: 0.5)
    }
    public mutating func restore(scale: Double, center: AFPoint) {
        guard scale.isFinite, center.x.isFinite, center.y.isFinite else { return }
        self.scale = bounded(scale); self.center = center; clamp()
    }
    public mutating func fit() { scale = fitScale; center = AFPoint(x: 0.5,y: 0.5) }
    public mutating func resize(viewSize: AFSize, imageSize: AFSize, backingScale: Double) {
        guard [viewSize.width,viewSize.height,imageSize.width,imageSize.height,backingScale].allSatisfy({ $0.isFinite && $0 > 0 }) else { return }
        let wasFit = isFit
        self.viewSize = viewSize; self.imageSize = imageSize; self.backingScale = backingScale
        if wasFit { fit() } else { scale = bounded(scale); clamp() }
    }
    public mutating func zoom(to requested: Double, at point: AFPoint) {
        guard requested.isFinite, point.x.isFinite, point.y.isFinite else { return }
        let old = imageRect, nx = (point.x-old.x)/old.width, ny = (point.y-old.y)/old.height
        scale = bounded(requested)
        let w = imageSize.width*scale/backingScale, h = imageSize.height*scale/backingScale
        center = AFPoint(x: nx + (viewSize.width/2-point.x)/w,y: ny + (viewSize.height/2-point.y)/h)
        clamp()
    }
    /// Fit the visible intersection of a drag rectangle, preserving aspect ratio.
    @discardableResult public mutating func zoom(from start: AFPoint, to end: AFPoint) -> Bool {
        let rect = imageRect
        let x0 = max(rect.x,min(start.x,end.x)), y0 = max(rect.y,min(start.y,end.y))
        let x1 = min(rect.x+rect.width,max(start.x,end.x)), y1 = min(rect.y+rect.height,max(start.y,end.y))
        guard x1-x0 >= 8, y1-y0 >= 8 else { return false }
        let ratio = min(viewSize.width/(x1-x0),viewSize.height/(y1-y0))
        let target = AFPoint(x: (x0+x1)/2,y: (y0+y1)/2)
        let nx = (target.x-rect.x)/rect.width, ny = (target.y-rect.y)/rect.height
        scale = bounded(scale*ratio); center = AFPoint(x: nx,y: ny); clamp(); return true
    }
    public mutating func pan(dx: Double, dy: Double) {
        guard dx.isFinite, dy.isFinite else { return }
        let r = imageRect
        center = AFPoint(x: center.x-dx/r.width,y: center.y-dy/r.height); clamp()
    }
    public mutating func clamp() {
        let r = imageRect
        func axis(_ value: Double, view: Double, image: Double) -> Double {
            guard image > view else { return 0.5 }
            let half = view/(2*image); return min(1-half,max(half,value))
        }
        center = AFPoint(x: axis(center.x,view:viewSize.width,image:r.width), y: axis(center.y,view:viewSize.height,image:r.height))
    }
    public func step(up: Bool) -> Double {
        let values = ([fitScale] + [0.25,0.5,1,2,4,8].filter { $0 >= fitScale || ($0 == 1 && fitScale > 1) }).sorted()
        if up { return values.first(where: { $0 > scale+1e-8 }) ?? max(8,fitScale) }
        return values.reversed().first(where: { $0 < scale-1e-8 }) ?? min(fitScale,1)
    }
    private func bounded(_ value: Double) -> Double { min(max(8,fitScale),max(min(fitScale,1),value)) }
}
