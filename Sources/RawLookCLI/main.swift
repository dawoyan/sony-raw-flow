import Foundation
import AppKit
import ImageIO
import CoreImage
import UniformTypeIdentifiers
import Core
import Imaging

private struct LookMetrics: Codable {
    var file: String
    var previewSource: String
    var rawFlowBackend: String
    var dimensions: [Int]
    var rawDecoderDefaults: [String: Double]
    var stages: [String: StageMetrics]
    var zeroEditDifferenceFromPlain: Double
    var autoReason: String
}

private struct StageMetrics: Codable {
    var lumaPercentiles: [String: Double]
    var clippedDarkFraction: Double
    var clippedLightFraction: Double
    var averageDeltaE2000FromCamera: Double
}

private enum LookError: Error { case usage, image(String) }

private func run() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    guard args.count == 3, args[1] == "--output" else {
        throw LookError.usage
    }
    let folder = URL(fileURLWithPath: args[0], isDirectory: true)
    let output = URL(fileURLWithPath: args[2], isDirectory: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        .filter { $0.pathExtension.lowercased() == "arw" }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    guard !urls.isEmpty else { throw LookError.image("No ARW files found in \(folder.path)") }

    var reports: [LookMetrics] = []
    var cards: [(String, String, CGImage)] = []
    for url in urls {
        do {
            guard let camera = embeddedPreview(url, maximumDimension: 1600) else { throw LookError.image("No embedded camera preview in \(url.lastPathComponent)") }
            let edge = CGFloat(max(camera.width, camera.height))
            let plainRender = try PhotoRenderer.renderPlainRAWWithReport(url: url, maximumDimension: edge)
            let plain = plainRender.image
            let neutral = try PhotoRenderer.render(url: url, recipe: EditRecipe(), maximumDimension: edge)
            let auto = try autoImage(url: url, maximumDimension: edge)
            let normalized = [camera, plain, neutral, auto.image].map { resize($0, width: camera.width, height: camera.height) }
            let card = try makeCard(normalized)
            let name = url.deletingPathExtension().lastPathComponent
            try writePNG(card, to: output.appendingPathComponent(name + "-comparison.png"))
            cards.append((name, plainRender.backend, card))
            let compare = pixelData(normalized[0])
            let stages = Dictionary(uniqueKeysWithValues: zip(["cameraPreview", "plainSystemRender", "rawflowZeroEdits", "rawflowAuto"], normalized).map { key, image in
                (key, metrics(image, reference: compare))
            })
            reports.append(LookMetrics(file: url.lastPathComponent, previewSource: "ImageIO embedded preview when present",
                                       rawFlowBackend: plainRender.backend,
                                       dimensions: [camera.width, camera.height], rawDecoderDefaults: decoderDefaults(url),
                                       stages: stages, zeroEditDifferenceFromPlain: averageDelta(normalized[1], normalized[2]), autoReason: auto.reason))
            print("Rendered \(url.lastPathComponent) — \(camera.width)x\(camera.height); B/C ΔE: \(reports.last!.zeroEditDifferenceFromPlain); \(plainRender.backend)")
        } catch {
            fputs("Skipped \(url.lastPathComponent): \(error)\n", stderr)
        }
    }
    guard !reports.isEmpty else { throw LookError.image("No ARWs could be rendered.") }
    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(reports).write(to: output.appendingPathComponent("metrics.json"), options: .atomic)
    try writeIndex(cards, output: output)
}

private func embeddedPreview(_ url: URL, maximumDimension: Int) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maximumDimension,
        kCGImageSourceShouldCacheImmediately: true
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        ?? CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                           kCGImageSourceCreateThumbnailWithTransform: true,
                                                           kCGImageSourceThumbnailMaxPixelSize: maximumDimension] as CFDictionary)
}

private func autoImage(url: URL, maximumDimension: CGFloat) throws -> (image: CGImage, reason: String) {
    let rendered = try PhotoRenderer.renderPlainRAWWithReport(url: url, maximumDimension: maximumDimension)
    let base = rendered.image
    guard !rendered.backend.contains("Embedded camera preview") else {
        return (base, "No correction needed — RAW decoder unavailable; kept the camera preview unchanged")
    }
    guard let suggestion = HazeCastAnalyzer.estimate(base), !suggestion.skipped, suggestion.confidence >= 0.62 else {
        let reason = HazeCastAnalyzer.estimate(base)?.reason ?? "No correction needed: analysis confidence is low"
        return (base, "No correction needed — \(reason)")
    }
    var recipe = EditRecipe()
    recipe.blackPointRed = suggestion.blackOffsetsLinear.0
    recipe.blackPointGreen = suggestion.blackOffsetsLinear.1
    recipe.blackPointBlue = suggestion.blackOffsetsLinear.2
    recipe.whiteBalanceRed = suggestion.whiteBalanceGains.0
    recipe.whiteBalanceGreen = suggestion.whiteBalanceGains.1
    recipe.whiteBalanceBlue = suggestion.whiteBalanceGains.2
    if let adjusted = try? PhotoRenderer.render(url: url, recipe: recipe, maximumDimension: maximumDimension) {
        return (adjusted, suggestion.reason)
    }
    return (base, "No correction needed: custom adjustment graph could not render; preserved Apple's default render")
}

private func decoderDefaults(_ url: URL) -> [String: Double] {
    guard let raw = CIRAWFilter(imageURL: url) else { return [:] }
    var result: [String: Double] = ["boostAmount": Double(raw.boostAmount), "boostShadowAmount": Double(raw.boostShadowAmount),
                                    "baselineExposure": Double(raw.baselineExposure), "shadowBias": Double(raw.shadowBias),
                                    "gamutMappingEnabled": raw.isGamutMappingEnabled ? 1 : 0]
    if raw.isLocalToneMapSupported { result["localToneMapAmount"] = Double(raw.localToneMapAmount) }
    return result
}

private func resize(_ image: CGImage, width: Int, height: Int) -> CGImage {
    if image.width == width && image.height == height { return image }
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}

private func makeCard(_ images: [CGImage]) throws -> CGImage {
    guard let first = images.first else { throw LookError.image("No panels to compose") }
    let width = first.width * images.count, height = first.height
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw LookError.image("Could not create comparison canvas") }
    context.interpolationQuality = .high
    for (index, image) in images.enumerated() { context.draw(image, in: CGRect(x: index * first.width, y: 0, width: first.width, height: first.height)) }
    guard let result = context.makeImage() else { throw LookError.image("Could not finish comparison canvas") }
    return result
}

private func writePNG(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw LookError.image("Cannot write \(url.lastPathComponent)") }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw LookError.image("Cannot finish \(url.lastPathComponent)") }
}

private struct Pixels { let width: Int; let height: Int; let rgba: [UInt8] }
private func pixelData(_ image: CGImage) -> Pixels {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    bytes.withUnsafeMutableBytes { storage in
        guard let context = CGContext(data: storage.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return Pixels(width: image.width, height: image.height, rgba: bytes)
}

private func metrics(_ image: CGImage, reference: Pixels) -> StageMetrics {
    let p = pixelData(image), n = min(p.width * p.height, reference.width * reference.height)
    var histogram = [Int](repeating: 0, count: 256), dark = 0, light = 0, deltaSum = 0.0
    for i in 0..<n {
        let j = i * 4
        let l = Int((0.2126 * Double(p.rgba[j]) + 0.7152 * Double(p.rgba[j+1]) + 0.0722 * Double(p.rgba[j+2])).rounded())
        histogram[max(0, min(255, l))] += 1
        if l <= 1 { dark += 1 }; if l >= 254 { light += 1 }
        if image.width == reference.width && image.height == reference.height {
            deltaSum += deltaE2000(lab(p.rgba[j], p.rgba[j+1], p.rgba[j+2]), lab(reference.rgba[j], reference.rgba[j+1], reference.rgba[j+2]))
        }
    }
    func percentile(_ q: Double) -> Double {
        let target = max(0, min(n-1, Int(Double(n-1) * q)))
        var total = 0
        for i in histogram.indices { total += histogram[i]; if total > target { return Double(i) } }
        return 255
    }
    return StageMetrics(lumaPercentiles: ["p0_1": percentile(0.001), "p50": percentile(0.5), "p99_9": percentile(0.999)],
                        clippedDarkFraction: Double(dark)/Double(max(n, 1)), clippedLightFraction: Double(light)/Double(max(n, 1)),
                        averageDeltaE2000FromCamera: deltaSum/Double(max(n, 1)))
}

private func averageDelta(_ left: CGImage, _ right: CGImage) -> Double {
    let a = pixelData(left), b = pixelData(right), count = min(a.width*a.height, b.width*b.height)
    guard a.width == b.width && a.height == b.height && count > 0 else { return .infinity }
    var total = 0.0
    for i in 0..<count { let j=i*4; total += deltaE2000(lab(a.rgba[j],a.rgba[j+1],a.rgba[j+2]),lab(b.rgba[j],b.rgba[j+1],b.rgba[j+2])) }
    return total/Double(count)
}

private func lab(_ r8: UInt8, _ g8: UInt8, _ b8: UInt8) -> (Double, Double, Double) {
    func linear(_ v: UInt8) -> Double { let x = Double(v)/255; return x <= 0.04045 ? x/12.92 : pow((x+0.055)/1.055, 2.4) }
    let r = linear(r8), g = linear(g8), b = linear(b8)
    let x = (0.4124564*r + 0.3575761*g + 0.1804375*b) / 0.95047
    let y = (0.2126729*r + 0.7151522*g + 0.0721750*b)
    let z = (0.0193339*r + 0.1191920*g + 0.9503041*b) / 1.08883
    func f(_ t: Double) -> Double { t > 0.008856451679 ? pow(t, 1.0/3) : 7.787037*t + 16.0/116 }
    let fx = f(x), fy = f(y), fz = f(z)
    return (116*fy-16, 500*(fx-fy), 200*(fy-fz))
}

private func deltaE2000(_ p: (Double, Double, Double), _ q: (Double, Double, Double)) -> Double {
    let (l1,a1,b1) = p, (l2,a2,b2) = q
    let c1 = hypot(a1,b1), c2 = hypot(a2,b2), cbar = (c1+c2)/2
    let g = 0.5 * (1 - sqrt(pow(cbar,7)/(pow(cbar,7)+pow(25.0,7))))
    let ap1=(1+g)*a1, ap2=(1+g)*a2, cp1=hypot(ap1,b1), cp2=hypot(ap2,b2)
    func hue(_ a: Double,_ b: Double) -> Double { let h=atan2(b,a)*180/Double.pi; return h < 0 ? h+360 : h }
    let h1=hue(ap1,b1), h2=hue(ap2,b2), dl=l2-l1, dc=cp2-cp1
    let dh: Double
    if cp1*cp2 == 0 { dh=0 } else if abs(h2-h1)<=180 { dh=h2-h1 } else if h2<=h1 { dh=h2-h1+360 } else { dh=h2-h1-360 }
    let dH=2*sqrt(cp1*cp2)*sin(dh*Double.pi/360), lb=(l1+l2)/2, cb=(cp1+cp2)/2
    let hb: Double
    if cp1*cp2 == 0 { hb=h1+h2 } else if abs(h1-h2)<=180 { hb=(h1+h2)/2 } else if h1+h2<360 { hb=(h1+h2+360)/2 } else { hb=(h1+h2-360)/2 }
    let t=1-0.17*cos((hb-30)*Double.pi/180)+0.24*cos(2*hb*Double.pi/180)+0.32*cos((3*hb+6)*Double.pi/180)-0.20*cos((4*hb-63)*Double.pi/180)
    let sl=1+0.015*pow(lb-50,2)/sqrt(20+pow(lb-50,2)), sc=1+0.045*cb, sh=1+0.015*cb*t
    let rt = -2*sqrt(pow(cb,7)/(pow(cb,7)+pow(25.0,7)))*sin(60*Double.pi/180*exp(-pow((hb-275)/25,2)))
    let x=dl/sl, y=dc/sc, z=dH/sh
    return sqrt(max(0, x*x+y*y+z*z+rt*y*z))
}

private func writeIndex(_ cards: [(String, String, CGImage)], output: URL) throws {
    let rows = cards.map { name, backend, _ in
        "<section><h2>\(escape(name))</h2><p>Camera preview · \(escape(backend)) · RawFlow zero edits · RawFlow Auto</p><img src=\"\(escape(name))-comparison.png\"></section>"
    }.joined(separator: "\n")
    let html = "<!doctype html><meta charset=\"utf-8\"><title>RawFlow look comparison</title><style>body{font:14px system-ui;background:#202124;color:#eee;margin:2rem}section{margin:2rem 0}img{display:block;width:100%;height:auto}p{color:#aaa}</style><h1>RawFlow look comparison</h1>\(rows)"
    try Data(html.utf8).write(to: output.appendingPathComponent("index.html"), options: .atomic)
}

private func escape(_ value: String) -> String { value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") }

do { try run() } catch LookError.usage { fputs("Usage: rawflow-look <folder> --output <folder>\n", stderr); exit(64) } catch { fputs("rawflow-look: \(error)\n", stderr); exit(1) }
