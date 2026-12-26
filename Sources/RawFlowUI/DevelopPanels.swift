import SwiftUI
import Core

/// A titled group that opens and closes; the choice is remembered on this Mac.
struct DevelopSection<Content: View>: View {
    private let title: String
    private let icon: String
    private let content: Content
    @AppStorage private var expanded: Bool

    init(_ title: String, icon: String, id: String, initiallyExpanded: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title; self.icon = icon; self.content = content()
        _expanded = AppStorage(wrappedValue: initiallyExpanded, "RawFlow.develop.section.\(id)")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() } } label: {
                HStack {
                    Label(title, systemImage: icon).font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary).rotationEffect(.degrees(expanded ? 90 : 0))
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded { content }
            Divider()
        }
    }
}

enum CropRatio: String, CaseIterable, Identifiable {
    case free = "Free", original = "Original", square = "1:1", threeTwo = "3:2", fourThree = "4:3", fiveFour = "5:4", wide = "16:9"
    var id: String { rawValue }
    /// Width over height, turned to match the photo's orientation.
    func value(width: Double, height: Double) -> Double? {
        let ratio: Double
        switch self {
        case .free: return nil
        case .original: return width / height
        case .square: return 1
        case .threeTwo: ratio = 3.0 / 2
        case .fourThree: ratio = 4.0 / 3
        case .fiveFour: ratio = 5.0 / 4
        case .wide: ratio = 16.0 / 9
        }
        return width >= height ? ratio : 1 / ratio
    }
}

/// Crop frame drawn over the whole, straightened photo.
struct CropOverlay: View {
    let crop: CropRegion
    let degrees: Double
    let imageWidth: Double
    let imageHeight: Double
    let ratio: Double?
    let onBegin: () -> Void
    let onChange: (CropRegion) -> Void
    let onEnd: () -> Void
    @State private var drag: (start: CropRegion, last: CropRegion, handle: Handle)?

    init(crop: CropRegion, degrees: Double, imageWidth: Double, imageHeight: Double, ratio: Double?,
         onBegin: @escaping () -> Void, onChange: @escaping (CropRegion) -> Void, onEnd: @escaping () -> Void) {
        self.crop = crop; self.degrees = degrees; self.imageWidth = imageWidth; self.imageHeight = imageHeight; self.ratio = ratio
        self.onBegin = onBegin; self.onChange = onChange; self.onEnd = onEnd
    }

    private struct Handle: Equatable { let horizontal: Int, vertical: Int }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let frame = CGRect(x: crop.x * size.width, y: crop.y * size.height, width: crop.width * size.width, height: crop.height * size.height)
            ZStack {
                Path { path in
                    // Extends past the photo to dim corners turned outside its frame.
                    path.addRect(CGRect(origin: .zero, size: size).insetBy(dx: -size.width, dy: -size.height)); path.addRect(frame)
                }.fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                Path { path in
                    for i in 1...2 {
                        let x = frame.minX + frame.width * CGFloat(i) / 3, y = frame.minY + frame.height * CGFloat(i) / 3
                        path.move(to: CGPoint(x: x, y: frame.minY)); path.addLine(to: CGPoint(x: x, y: frame.maxY))
                        path.move(to: CGPoint(x: frame.minX, y: y)); path.addLine(to: CGPoint(x: frame.maxX, y: y))
                    }
                }.stroke(Color.white.opacity(0.45), lineWidth: 1)
                Rectangle().stroke(Color.white, lineWidth: 1.5).frame(width: frame.width, height: frame.height).position(x: frame.midX, y: frame.midY)
                ForEach(0..<4, id: \.self) { corner in
                    Circle().fill(Color.white).frame(width: 12, height: 12)
                        .position(x: corner % 2 == 0 ? frame.minX : frame.maxX, y: corner < 2 ? frame.minY : frame.maxY)
                }
            }
            .contentShape(Rectangle().inset(by: -16))
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { value in
                    if drag == nil {
                        guard let handle = findHandle(at: value.startLocation, frame: frame) else { return }
                        drag = (crop, crop, handle); onBegin()
                    }
                    guard let active = drag else { return }
                    let next = moved(active.start, last: active.last, handle: active.handle,
                                     dx: value.translation.width / size.width, dy: value.translation.height / size.height)
                    drag = (active.start, next, active.handle)
                    onChange(next)
                }
                .onEnded { _ in if drag != nil { drag = nil; onEnd() } })
        }.accessibilityLabel("Crop frame")
    }

    /// Zero in both directions means moving the whole frame.
    private func findHandle(at point: CGPoint, frame: CGRect) -> Handle? {
        let reach: CGFloat = 16
        guard frame.insetBy(dx: -reach, dy: -reach).contains(point) else { return nil }
        let left = abs(point.x - frame.minX), right = abs(point.x - frame.maxX), top = abs(point.y - frame.minY), bottom = abs(point.y - frame.maxY)
        let horizontal = min(left, right) <= reach ? (left < right ? -1 : 1) : 0
        let vertical = min(top, bottom) <= reach ? (top < bottom ? -1 : 1) : 0
        // With a fixed ratio only corners resize; an edge moves the frame.
        if ratio != nil, horizontal == 0 || vertical == 0 { return Handle(horizontal: 0, vertical: 0) }
        return Handle(horizontal: horizontal, vertical: vertical)
    }

    private func moved(_ start: CropRegion, last: CropRegion, handle: Handle, dx: Double, dy: Double) -> CropRegion {
        func limit(_ from: CropRegion, _ to: CropRegion) -> CropRegion {
            CropMath.constrained(from: from, to: to, degrees: degrees, width: imageWidth, height: imageHeight)
        }
        if handle.horizontal == 0 && handle.vertical == 0 {
            // One axis at a time lets the frame slide along an edge.
            var target = last; target.x = start.x + dx
            let sideways = limit(last, target)
            target = sideways; target.y = start.y + dy
            return limit(sideways, target)
        }
        let minimum = CropMath.minimumSize
        var width = start.width, height = start.height
        if handle.horizontal != 0 { width = max(minimum, start.width + dx * Double(handle.horizontal)) }
        if handle.vertical != 0 { height = max(minimum, start.height + dy * Double(handle.vertical)) }
        if let ratio {
            let normalized = ratio * imageHeight / imageWidth
            width = max(width, height * normalized, minimum, minimum * normalized)
            height = width / normalized
        }
        let target = CropRegion(x: handle.horizontal < 0 ? start.x + start.width - width : start.x,
                                y: handle.vertical < 0 ? start.y + start.height - height : start.y, width: width, height: height)
        if ratio != nil { return limit(start, target) }
        var sideways = start
        sideways.x = target.x; sideways.width = target.width
        let first = limit(start, sideways)
        var both = first
        both.y = target.y; both.height = target.height
        return limit(first, both)
    }
}
