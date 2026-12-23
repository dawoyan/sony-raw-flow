import Foundation
import AppKit
import ImageIO
import SonyAFKit
import SonyAFVision

func escape(_ value: String) -> String { value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;") }
func rectJSON(_ r: AFRect) -> [String: Double] { ["x":r.x,"y":r.y,"width":r.width,"height":r.height] }
func overlay(_ image: CGImage, result: SonyAFResult, sensorSize: AFSize?, space: SonyCoordinateSpace, url: URL) throws -> [String: Double]? {
    let w = image.width, h = image.height
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw NSError(domain: "sonyaf-validate", code: 1) }
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = context
    NSImage(cgImage: image, size: NSSize(width: w,height: h)).draw(in: NSRect(x: 0,y: 0,width: w,height: h))
    var mapped: [String: Double]?
    if let focus = result.info.focusPoint, focus.rawValues.count >= 2,
       let transform = ImageTransform(sensorSize: sensorSize ?? AFSize(width: Double(focus.rawValues[0]), height: Double(focus.rawValues[1])), viewSize: AFSize(width: Double(w), height: Double(h)), orientation: result.info.orientation ?? 1, coordinateSpace: space), let point = transform.forward(focus.value) {
        mapped = ["x":point.x/Double(w),"y":point.y/Double(h)]
        NSColor.systemOrange.setStroke()
        let p = NSBezierPath(rect: NSRect(x: point.x-12,y: Double(h)-point.y-12,width: 24,height: 24)); p.lineWidth = 3
        if focus.confidence == .low { p.setLineDash([5,4], count: 2, phase: 0) }; p.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw NSError(domain: "sonyaf-validate", code: 2) }
    try png.write(to: url, options: .atomic)
    return mapped
}
func run() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    guard args.count == 3, args[1] == "--output" else {
        fputs("Usage: sonyaf-validate <folder> --output <folder>\n", stderr); throw NSError(domain: "sonyaf-validate", code: 3)
    }
    let input = URL(fileURLWithPath: args[0], isDirectory: true).standardizedFileURL, output = URL(fileURLWithPath: args[2], isDirectory: true).standardizedFileURL
    guard input != output else { throw NSError(domain: "Input and output folders must differ", code: 4) }
    if FileManager.default.fileExists(atPath: output.path), !(try FileManager.default.contentsOfDirectory(atPath: output.path)).isEmpty { throw NSError(domain: "Output folder must be empty", code: 5) }
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let files = try FileManager.default.contentsOfDirectory(at: input, includingPropertiesForKeys: nil).filter { $0.pathExtension.lowercased() == "arw" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    var html = "<!doctype html><meta charset=\"utf-8\"><title>Sony AF validation</title><h1>Sony AF validation</h1><p>Both coordinate assumptions are unverified. Select neither automatically.</p>"
    if files.isEmpty { html += "<p>No ARW files found.</p>" }
    for (index, url) in files.enumerated() {
        let result = SonyAFReader.read(url: url), stem = String(format:"%04d", index)
        var unrotated: [String: Double]?, oriented: [String: Double]?, sensorSize: AFSize?
        var warnings = result.warnings
        if let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache:false] as CFDictionary),
           let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageIfAbsent:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:1600] as CFDictionary) {
            if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
               let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
               let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, width > 0, height > 0 {
                sensorSize = AFSize(width: width, height: height)
                let swaps = (5...8).contains(result.info.orientation ?? 1)
                let expected = swaps ? height/width : width/height
                if abs((Double(image.width)/Double(image.height))/expected - 1) > 0.005 {
                    warnings.append("Preview aspect differs from full image; overlay alignment is unverified.")
                }
            }
            unrotated = try overlay(image, result: result, sensorSize: sensorSize, space: .unrotated, url: output.appendingPathComponent("\(stem)-unrotated.png"))
            oriented = try overlay(image, result: result, sensorSize: sensorSize, space: .displayOriented, url: output.appendingPathComponent("\(stem)-display.png"))
        }
        let vision = try? FocusAnalyzer.analyze(url: url, focusPoint: result.info.focusPoint?.value, orientation: result.info.orientation ?? 1)
        let tags = Dictionary(uniqueKeysWithValues: result.info.rawSonyTags.map { (String(format:"0x%04x", Int($0.key)), $0.value) })
        var report: [String: Any] = ["file":url.lastPathComponent,"model":result.info.model ?? "unknown","orientation":result.info.orientation ?? 1,"rawTags":tags,"warnings":warnings,"coordinateSpaceVerified":false,"faces":vision?.faces.map(rectJSON) ?? [],"eyes":vision?.eyes.map { rectJSON($0.rect) } ?? []]
        if let sensorSize { report["sourceImageSize"] = [sensorSize.width, sensorSize.height] }
        if let p = result.info.focusPoint { report["rawFocusLocation"] = p.rawValues; report["confidence"] = p.confidence.rawValue; if p.rawValues.count >= 2 { report["referenceSize"] = [p.rawValues[0],p.rawValues[1]] } }
        report["unrotatedMappedPoint"] = unrotated; report["displayOrientedMappedPoint"] = oriented
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted,.sortedKeys]).write(to: output.appendingPathComponent("\(stem).json"), options: .atomic)
        if unrotated == nil && oriented == nil && !FileManager.default.fileExists(atPath: output.appendingPathComponent("\(stem)-unrotated.png").path) {
            html += "<h2>\(escape(url.lastPathComponent))</h2><p>Preview unavailable.</p><a href=\"\(stem).json\">Metadata</a>"
            continue
        }
        html += "<h2>\(escape(url.lastPathComponent))</h2><div style=\"display:flex;gap:1em\"><figure><figcaption>Unrotated</figcaption><img style=\"max-width:45vw\" src=\"\(stem)-unrotated.png\"></figure><figure><figcaption>Display oriented</figcaption><img style=\"max-width:45vw\" src=\"\(stem)-display.png\"></figure></div><a href=\"\(stem).json\">Metadata</a>"
    }
    try html.write(to: output.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    print("Processed \(files.count) ARW file(s); output: \(output.path). ExifTool comparison is not implemented.")
}
do { try run() } catch { fputs("sonyaf-validate: \(error)\n", stderr); exit(1) }
