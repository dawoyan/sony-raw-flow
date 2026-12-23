import Foundation

public enum SonyAFReader {
    public static func read(url: URL) -> SonyAFResult {
        var result = SonyAFResult()
        if ["heic", "heif", "hif"].contains(url.pathExtension.lowercased()) {
            result.warnings.append("HEIF is unsupported."); return result
        }
        do {
            let file = try BinaryReader(url: url)
            let prefix = try file.read(0, 2)
            var base: UInt64 = 0, end = file.size
            if prefix == Data([0xff, 0xd8]) {
                guard let range = try jpegEXIF(file) else { result.warnings.append("JPEG EXIF not found."); return result }
                base = range.0; end = range.1
            }
            let tiff = try TIFFReader(file: file, base: base, end: end)
            let root = try tiff.readIFD(at: tiff.firstIFD, allowed: [0x010f, 0x0110, 0x0112, 0x0132, 0x8769])
            let r = root.entries
            func record(_ name: String, _ tag: UInt16, _ entries: [UInt16: TIFFEntry]) {
                if let entry = entries[tag] { result.info.metadataSources[name] = AFSource(tag: tag, rawBytes: Array(entry.valueBytes), confidence: .high) }
            }
            for (name, tag): (String, UInt16) in [("make",0x010f),("model",0x0110),("orientation",0x0112),("date",0x0132)] { record(name, tag, r) }
            result.info.make = r[0x010f]?.string(); result.info.model = r[0x0110]?.string()
            result.info.date = r[0x0132]?.string()
            result.info.orientation = r[0x0112].flatMap { try? $0.integers().first }.map(Int.init)
            if root.next == tiff.firstIFD && root.next != 0 { result.warnings.append("TIFF IFD loop detected.") }
            guard let exifOffset = r[0x8769].flatMap({ try? $0.integers().first }) else {
                result.warnings.append("EXIF IFD missing; AF data partial."); return result
            }
            let exif = try tiff.readIFD(at: exifOffset, allowed: [0x829a, 0x829d, 0x8827, 0x9003, 0x920a, 0x927c, 0xa434]).entries
            for (name, tag): (String, UInt16) in [("lens",0xa434),("date",0x9003),("focalLength",0x920a),("aperture",0x829d),("shutter",0x829a),("iso",0x8827)] { record(name, tag, exif) }
            result.info.lens = exif[0xa434]?.string()
            result.info.date = exif[0x9003]?.string() ?? result.info.date
            result.info.focalLength = exif[0x920a]?.rational()
            result.info.aperture = exif[0x829d]?.rational()
            result.info.shutter = exif[0x829a]?.rational()
            result.info.iso = exif[0x8827].flatMap { try? $0.integers().first }.map(Double.init)
            guard result.info.make?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "SONY" else {
                result.warnings.append("Sony camera make not found; MakerNote skipped."); return result
            }
            guard let maker = exif[0x927c], maker.count >= 2, maker.type == 7 || maker.type == 1,
                  let makerOffset = try? number(maker.valueBytes, 0, 4, tiff.order),
                  let start = try? tiff.absolute(makerOffset, count: UInt64(maker.count)) else {
                result.warnings.append("MakerNote missing or invalid; AF data partial."); return result
            }
            let header = try file.read(start, min(Int(maker.count), 12))
            let hasPrefix = header.starts(with: Data("SONY DSC ".utf8)) || header.starts(with: Data("SONY CAM ".utf8))
            let shift: UInt32 = hasPrefix ? 12 : 0
            guard maker.count >= shift + 2, makerOffset <= UInt32.max - shift else { throw ParseError.truncated }
            let countBytes = try file.read(start + UInt64(shift), 2)
            let entryCount = try number(countBytes, 0, 2, tiff.order)
            guard entryCount <= 512, UInt64(shift) + 2 + UInt64(entryCount) * 12 + 4 <= UInt64(maker.count) else { throw ParseError.truncated }
            let tags: Set<UInt16> = [0x201b, 0x201c, 0x201d, 0x2021, 0x2027, 0x204a, 0x2037, 0xb049, 0xb04a]
            let parsed = try tiff.readIFD(at: makerOffset + shift, allowed: tags, skip: SonyMakerNoteReader.isSkipped)
            SonyMakerNoteReader.decode(parsed.entries, into: &result)
            if parsed.next != 0 { result.warnings.append("Additional MakerNote IFD not followed.") }
            result.warnings.append("Camera model and coordinate convention unverified; AF data may be partial.")
        } catch {
            result.warnings.append("Metadata incomplete or invalid: \(error).")
        }
        return result
    }

    private static func jpegEXIF(_ file: BinaryReader) throws -> (UInt64, UInt64)? {
        var offset: UInt64 = 2
        for _ in 0..<512 {
            guard offset <= file.size, file.size - offset >= 4 else { return nil }
            let header = try file.read(offset, 4)
            guard header[0] == 0xff else { throw ParseError.invalid }
            let marker = header[1]
            if marker == 0xda || marker == 0xd9 { return nil }
            let length = Int(try number(header, 2, 2, .big))
            guard length >= 2, UInt64(length) <= file.size - offset - 2 else { throw ParseError.truncated }
            if marker == 0xe1 && length >= 8, try file.read(offset + 4, 6) == Data([0x45,0x78,0x69,0x66,0,0]) {
                return (offset + 10, offset + 2 + UInt64(length))
            }
            offset += UInt64(length) + 2
        }
        throw ParseError.limit
    }
}
