import Foundation

enum SonyMakerNoteReader {
    static func isSkipped(_ tag: UInt16) -> Bool {
        tag == 0x2010 || tag == 0x900b || tag == 0x9050 || (0x9400...0x94ff).contains(tag)
    }
    static func decode(_ entries: [UInt16: TIFFEntry], into result: inout SonyAFResult) {
        for (tag, entry) in entries where !isSkipped(tag) {
            if let values = try? entry.integers() { result.info.rawSonyTags[tag] = values }
        }
        func raw(_ tag: UInt16, type: UInt16, count: Int) -> [UInt32]? {
            guard let e = entries[tag], e.type == type, e.count == UInt32(count), let v = try? e.integers(), v.count == count else { return nil }
            return v
        }
        func mode(_ tag: UInt16, type: UInt16, names: [UInt32: String]) -> AFValue<AFMode>? {
            guard let values = raw(tag, type: type, count: 1), let n = values.first else { return nil }
            return AFValue(names[n].map { .named($0) } ?? .unknown(n), rawValues: values, sourceTag: tag)
        }
        result.info.focusMode = mode(0x201b, type: 1, names: [0:"Manual", 2:"AF-S", 3:"AF-C", 4:"AF-A", 6:"DMF", 7:"AF-D"])
        let model = result.info.model?.uppercased() ?? ""
        if model.hasPrefix("ILCE") || model.hasPrefix("ZV") {
            result.info.areaMode = mode(0x201c, type: 1, names: [0:"Wide", 1:"Center", 3:"Flexible Spot", 11:"Zone", 12:"Expanded Flexible Spot", 13:"Custom AF Area"])
        } else if entries[0x201c] != nil { result.warnings.append("AF area mode model profile unverified.") }
        result.info.tracking = mode(0x2021, type: 1, names: [0:"Off", 1:"Face tracking", 2:"Lock On AF"])
        result.info.releaseMode = mode(0xb049, type: 3, names: [0:"Normal", 2:"Continuous", 5:"Exposure Bracketing", 65535:"n/a"])
        if let v = raw(0xb04a, type: 3, count: 1), let n = v.first { result.info.sequenceNumber = AFValue(n, rawValues: v, sourceTag: 0xb04a) }
        if case .named("Flexible Spot")? = result.info.areaMode?.value, let v = raw(0x201d, type: 3, count: 2) {
            result.info.flexibleSpot = AFValue(v, rawValues: v, sourceTag: 0x201d, confidence: .low)
        }
        let location: (UInt16, [UInt32])?
        if let v = raw(0x2027, type: 3, count: 4) { location = (0x2027, v) }
        else if let v = raw(0x204a, type: 3, count: 4) { location = (0x204a, v) }
        else { location = nil }
        if let (tag, v) = location {
            let w = v[0], h = v[1], x = v[2], y = v[3]
            guard w > 0, h > 0, x < w, y < h else { result.warnings.append("Invalid focus coordinates."); return }
            let central = x * 2 == w && y * 2 == h
            result.info.isPossiblyDefaultCenter = central
            let point = AFPoint(x: Double(x)/Double(w), y: Double(y)/Double(h))
            result.info.focusPoint = AFValue(point, rawValues: v, sourceTag: tag, confidence: central ? .low : .medium)
            if let frame = raw(0x2037, type: 3, count: 3), frame[2] != 0 {
                let fw = Double(frame[0])/Double(w), fh = Double(frame[1])/Double(h)
                if fw > 0, fh > 0, fw <= 1, fh <= 1 {
                    result.info.focusFrame = AFValue(AFRect(x: point.x-fw/2, y: point.y-fh/2, width: fw, height: fh), rawValues: frame, sourceTag: 0x2037, confidence: central ? .low : .medium)
                } else { result.warnings.append("Invalid focus frame size.") }
            }
        } else { result.warnings.append("Focus location missing; AF data partial.") }
    }
}
