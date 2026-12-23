import SwiftUI
import Imaging

struct ToneHistogramView: View {
    let analysis: ToneAnalysis
    var body: some View {
        Canvas { context, size in
            guard let maximum = analysis.histogram.max(), maximum > 0 else { return }
            for (index, value) in analysis.histogram.enumerated() {
                let x = CGFloat(index) / CGFloat(analysis.histogram.count) * size.width
                let height = CGFloat(value) / CGFloat(maximum) * (size.height - 3)
                let rect = CGRect(x: x, y: size.height-height, width: max(1, size.width/CGFloat(analysis.histogram.count)), height: height)
                context.fill(Path(rect), with: .color(.secondary.opacity(0.72)))
            }
            if analysis.clippedFraction > 0.001 {
                context.fill(Path(CGRect(x: size.width-4, y: 0, width: 4, height: size.height)), with: .color(.red.opacity(0.9)))
            }
        }
        .frame(height: 50)
        .accessibilityLabel("Luminance histogram, clipped highlights \(Int(analysis.clippedFraction * 1000) / 10) percent")
    }
}
