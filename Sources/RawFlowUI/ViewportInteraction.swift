import SwiftUI
import AppKit
import SonyAFKit

/// Captures pointer input only inside the photo canvas.
struct ViewportInteraction: NSViewRepresentable {
    var zoomTool: Bool
    var imageRect: AFRect
    var sampleMode: Bool = false
    var onDoubleClick: (AFPoint) -> Void
    var onRectangle: (AFPoint, AFPoint) -> Void
    var onZoom: (Double, AFPoint) -> Void
    var onStepOut: (AFPoint) -> Void
    var onPan: (Double, Double) -> Void
    var onExitTool: () -> Void
    var onBackingScale: (Double) -> Void
    var onSample: (AFPoint) -> Void = { _ in }
    func makeNSView(context: Context) -> InputView { InputView() }
    func updateNSView(_ view: InputView, context: Context) {
        view.zoomTool = zoomTool; view.sampleMode = sampleMode; view.imageRect = imageRect
        view.onDoubleClick = onDoubleClick; view.onRectangle = onRectangle
        view.onZoom = onZoom; view.onStepOut = onStepOut; view.onPan = onPan; view.onExitTool = onExitTool; view.onBackingScale = onBackingScale; view.onSample = onSample
        view.window?.invalidateCursorRects(for: view)
    }
    final class InputView: NSView {
        var zoomTool = false, sampleMode = false, spaceDown = false, dragged = false
        var imageRect = AFRect(x: 0,y: 0,width: 0,height: 0)
        var onDoubleClick: (AFPoint) -> Void = { _ in }
        var onRectangle: (AFPoint,AFPoint) -> Void = { _,_ in }
        var onZoom: (Double,AFPoint) -> Void = { _,_ in }
        var onStepOut: (AFPoint) -> Void = { _ in }
        var onPan: (Double,Double) -> Void = { _,_ in }
        var onExitTool: () -> Void = {}
        var onBackingScale: (Double) -> Void = { _ in }
        var onSample: (AFPoint) -> Void = { _ in }
        private var start: NSPoint?, last: NSPoint?, selection: NSRect?
        private var drawing = false
        private var spaceEvent: NSEvent?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let factor = window?.backingScaleFactor { DispatchQueue.main.async { [weak self] in self?.onBackingScale(factor) } }
        }
        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            if let factor = window?.backingScaleFactor { onBackingScale(factor) }
        }
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        private var toolCursor: NSCursor {
            if sampleMode { return .crosshair }
            if zoomTool { if #available(macOS 15, *) { return .zoomIn }; return .crosshair }
            return .openHand
        }
        override func resetCursorRects() { addCursorRect(bounds, cursor: toolCursor) }
        private func point(_ event: NSEvent) -> NSPoint { convert(event.locationInWindow, from: nil) }
        private func af(_ p: NSPoint) -> AFPoint { AFPoint(x: p.x,y: p.y) }
        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            let p = point(event)
            if event.clickCount == 2 { start = nil; selection = nil; onDoubleClick(af(p)); needsDisplay = true; return }
            if sampleMode { start = p; last = p; dragged = false; return }
            if zoomTool && event.modifierFlags.contains(.option) { onStepOut(af(p)); return }
            start = p; last = p; dragged = false
            drawing = !spaceDown && (zoomTool || event.modifierFlags.contains(.command))
            if !drawing { NSCursor.closedHand.set() }
        }
        override func mouseDragged(with event: NSEvent) {
            guard let start, let last else { return }
            let p = point(event); dragged = true
            if sampleMode { return }
            if drawing {
                let proposed = NSRect(x: min(start.x,p.x),y: min(start.y,p.y),width: abs(start.x-p.x),height: abs(start.y-p.y))
                selection = proposed.intersection(NSRect(x: imageRect.x,y: imageRect.y,width: imageRect.width,height: imageRect.height))
                needsDisplay = true
            } else { onPan(p.x-last.x,p.y-last.y) }
            self.last = p
        }
        override func mouseUp(with event: NSEvent) {
            if sampleMode, !dragged, let start, NSRect(x: imageRect.x, y: imageRect.y, width: imageRect.width, height: imageRect.height).contains(start) { onSample(af(start)) }
            defer { start = nil; last = nil; selection = nil; drawing = false; needsDisplay = true; toolCursor.set() }
            if drawing, dragged, let start { onRectangle(af(start),af(point(event))) }
        }
        override func draw(_ dirtyRect: NSRect) {
            guard let selection, !selection.isNull else { return }
            NSColor.black.withAlphaComponent(0.45).setFill()
            let shade = NSBezierPath(rect: bounds); shade.appendRect(selection); shade.windingRule = .evenOdd; shade.fill()
            NSColor.white.setStroke(); let border = NSBezierPath(rect: selection); border.lineWidth = 1; border.stroke()
        }
        override func magnify(with event: NSEvent) { onZoom(max(0.1,1+event.magnification), af(point(event))) }
        override func scrollWheel(with event: NSEvent) {
            if event.modifierFlags.contains(.option) { onZoom(exp(event.scrollingDeltaY*0.015),af(point(event))) }
            else { onPan(event.scrollingDeltaX,event.scrollingDeltaY) }
        }
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 49 { if !spaceDown { spaceDown = true; dragged = false; spaceEvent = event }; return }
            if event.keyCode == 53 { if selection != nil { selection = nil; start = nil; needsDisplay = true } else { onExitTool() }; return }
            super.keyDown(with: event)
        }
        override func keyUp(with event: NSEvent) {
            if event.keyCode == 49 { spaceDown = false; if !dragged, let original = spaceEvent { nextResponder?.keyDown(with: original) }; spaceEvent = nil; return }
            super.keyUp(with: event)
        }
    }
}
