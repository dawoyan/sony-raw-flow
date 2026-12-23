import SwiftUI
import Core

struct SubjectMaskDrawingOverlay: View {
    let diameter: Double
    let include: Bool
    let onStroke: ([MaskPoint]) -> Void
    @State private var stroke: [MaskPoint] = []
    @State private var hover: CGPoint?

    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                let brushWidth = max(1, diameter * min(size.width, size.height))
                if let first = stroke.first {
                    var path = Path()
                    path.move(to: CGPoint(x: first.x * size.width, y: first.y * size.height))
                    for point in stroke.dropFirst() { path.addLine(to: CGPoint(x: point.x * size.width, y: point.y * size.height)) }
                    context.stroke(path, with: .color(include ? .green.opacity(0.55) : .red.opacity(0.55)), style: StrokeStyle(lineWidth: brushWidth, lineCap: .round, lineJoin: .round))
                }
                if let point = hover {
                    let circle = Path(ellipseIn: CGRect(x: point.x-brushWidth/2, y: point.y-brushWidth/2, width: brushWidth, height: brushWidth))
                    context.stroke(circle, with: .color(.black.opacity(0.9)), lineWidth: 3)
                    context.stroke(circle, with: .color(include ? .green : .white), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase { case .active(let location): hover = location; case .ended: hover = nil }
            }
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                hover = value.location
                let point = MaskPoint(x: max(0, min(1, value.location.x / max(1, geometry.size.width))), y: max(0, min(1, value.location.y / max(1, geometry.size.height))))
                if stroke.isEmpty || hypot(point.x - stroke.last!.x, point.y - stroke.last!.y) > max(0.0005, diameter / 12) { stroke.append(point) }
            }.onEnded { _ in if !stroke.isEmpty { onStroke(stroke) }; stroke.removeAll() })
            .accessibilityLabel(include ? "Paint subject into mask" : "Erase subject from mask")
        }
    }
}
