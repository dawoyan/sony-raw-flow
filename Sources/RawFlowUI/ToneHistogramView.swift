import SwiftUI
import Imaging
import Core

struct ToneHistogramView: View {
    let analysis: ToneAnalysis
    @Binding var blacks: Double
    @Binding var whites: Double
    let onBegin: () -> Void
    let onEnd: () -> Void
    @State private var dragStart: Double?

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let usableWidth = max(1, width - 36)
            let blackX = 18 + usableWidth * (0.05 + 0.35 * (min(1, max(-1, LightScale.blacksControl(stored: blacks))) + 1) / 2)
            let whiteX = 18 + usableWidth * (0.60 + 0.35 * (min(1, max(-1, whites)) + 1) / 2)
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    guard let maximum = analysis.histogram.max(), maximum > 0 else { return }
                    for (index, value) in analysis.histogram.enumerated() {
                        let x = CGFloat(index) / CGFloat(analysis.histogram.count) * size.width
                        let height = CGFloat(value) / CGFloat(maximum) * (size.height - 3)
                        let rect = CGRect(x: x, y: size.height - height, width: max(1, size.width / CGFloat(analysis.histogram.count)), height: height)
                        context.fill(Path(rect), with: .color(.secondary.opacity(0.72)))
                    }
                    if analysis.clippedFraction > 0.001 {
                        context.fill(Path(CGRect(x: size.width - 4, y: 0, width: 4, height: size.height)), with: .color(.red.opacity(0.9)))
                    }
                }.allowsHitTesting(false)
                handle(isBlack: true, x: blackX, width: width, height: geometry.size.height)
                handle(isBlack: false, x: whiteX, width: width, height: geometry.size.height)
            }
        }
        .frame(height: 70)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Luminance histogram, clipped highlights \(Int(analysis.clippedFraction * 1000) / 10) percent")
    }

    private func handle(isBlack: Bool, x: CGFloat, width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            Rectangle().fill(Color.orange).frame(width: 2)
            Circle().fill(Color.orange).frame(width: 9, height: 9).frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(width: 36, height: height)
        .contentShape(Rectangle())
        .position(x: min(max(18, x), max(18, width - 18)), y: height / 2)
        .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                if dragStart == nil { dragStart = isBlack ? blacks : whites; onBegin() }
                guard let start = dragStart else { return }
                let delta = Double(value.translation.width / max(1, max(1, width - 36) * 0.175))
                if isBlack { blacks = min(1, max(-1, start - delta)) }
                else { whites = min(1, max(-1, start + delta)) }
            }
            .onEnded { _ in dragStart = nil; onEnd() })
        .help(isBlack ? "Drag to adjust blacks" : "Drag to adjust whites")
        .accessibilityLabel(isBlack ? "Blacks" : "Whites")
        .accessibilityValue(String(format: "%.2f", isBlack ? LightScale.blacksControl(stored: blacks) : whites))
        .accessibilityAdjustableAction { direction in
            onBegin()
            let change: Double = direction == .increment ? 0.05 : -0.05
            if isBlack { blacks = min(1, max(-1, blacks - change)) }
            else { whites = min(1, max(-1, whites + change)) }
            onEnd()
        }
    }
}
