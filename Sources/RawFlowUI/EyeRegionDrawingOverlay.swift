import SwiftUI
import Core

struct EyeRegionDrawingOverlay: View {
    let onRegion: (FaceRegion) -> Void
    @State private var points: [CGPoint] = []

    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                guard let first = points.first else { return }
                var path = Path(); path.move(to: first)
                for point in points.dropFirst() { path.addLine(to: point) }
                context.stroke(path, with: .color(.yellow), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                if points.isEmpty || hypot(value.location.x-points.last!.x, value.location.y-points.last!.y) > 3 { points.append(value.location) }
            }.onEnded { _ in
                guard let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(), let minY = points.map(\.y).min(), let maxY = points.map(\.y).max() else { return }
                let width = max(0.005, (maxX-minX) / max(1, geometry.size.width))
                let height = max(0.005, (maxY-minY) / max(1, geometry.size.height))
                let x = max(0, min(1-width, (minX+maxX)/2/max(1, geometry.size.width)-width/2))
                let y = max(0, min(1-height, (minY+maxY)/2/max(1, geometry.size.height)-height/2))
                onRegion(FaceRegion(x: x, y: 1 - y - height, width: width, height: height)); points.removeAll()
            })
            .accessibilityLabel("Draw a box around an eye")
        }
    }
}
