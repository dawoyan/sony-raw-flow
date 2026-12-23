import Foundation

/// Camera metadata must be supplied by the caller; missing identity fields cannot
/// establish that two images came from the same camera setup.
public struct FrameMetadata: Sendable {
    public let camera: String?
    public let lens: String?
    public let focalLength: Double?
    public let aperture: Double?
    public let focusDistance: Double?
    public let exposureTime: Double?
    public let iso: Double?
    public let width: Int
    public let height: Int

    public init(camera: String?, lens: String?, focalLength: Double?, aperture: Double?, focusDistance: Double?, exposureTime: Double?, iso: Double?, width: Int, height: Int) {
        self.camera = camera; self.lens = lens; self.focalLength = focalLength
        self.aperture = aperture; self.focusDistance = focusDistance
        self.exposureTime = exposureTime; self.iso = iso; self.width = width; self.height = height
    }
}

public struct ValidationResult: Sendable {
    public let errors: [String]
    public let warnings: [String]
    public var canMerge: Bool { errors.isEmpty }
}

public enum FrameValidator {
    /// Clean Burst requires all three exposure settings to be present and equal.
    public static func validateSameExposure(_ frames: [FrameMetadata]) -> ValidationResult {
        let base = validate(frames)
        var errors = base.errors
        for (label, values) in [("Exposure time", frames.map(\.exposureTime)), ("Aperture", frames.map(\.aperture)), ("ISO", frames.map(\.iso))] {
            let valid = values.compactMap { $0 }.filter { $0.isFinite && $0 > 0 }
            if valid.count != frames.count || valid.isEmpty { errors.append("Missing \(label).") }
            else if let low = valid.min(), let high = valid.max(), high / low > 1.01 { errors.append("\(label) differs.") }
        }
        return ValidationResult(errors: Array(Set(errors)).sorted(), warnings: base.warnings)
    }

    public static func validate(_ frames: [FrameMetadata]) -> ValidationResult {
        guard frames.count >= 2 else { return ValidationResult(errors: ["Select at least two frames."], warnings: []) }
        var errors: [String] = [], warnings: [String] = []
        let first = frames[0]
        if frames.contains(where: { $0.width <= 0 || $0.height <= 0 || $0.width != first.width || $0.height != first.height }) { errors.append("Dimensions differ or are invalid.") }
        func checkText(_ values: [String?], _ label: String) {
            let valid = values.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
            if valid.count != values.count { errors.append("Missing \(label).") }
            else if Set(valid).count != 1 { errors.append("\(label) differs.") }
        }
        checkText(frames.map(\.camera), "Camera")
        checkText(frames.map(\.lens), "Lens")
        func numeric(_ values: [Double?], _ label: String, tolerance: Double, missingIsError: Bool, changeIsError: Bool) {
            let valid = values.compactMap { $0 }.filter { $0.isFinite && $0 > 0 }
            if valid.count != values.count {
                if missingIsError { errors.append("Missing \(label).") } else { warnings.append("Missing \(label).") }
            } else if let low = valid.min(), let high = valid.max(), high / low > 1 + tolerance {
                if changeIsError { errors.append("\(label) differs.") } else { warnings.append("\(label) differs.") }
            }
        }
        numeric(frames.map(\.focalLength), "Focal length", tolerance: 0.01, missingIsError: true, changeIsError: true)
        numeric(frames.map(\.aperture), "Aperture", tolerance: 0.01, missingIsError: false, changeIsError: false)
        numeric(frames.map(\.focusDistance), "Focus distance", tolerance: 0.05, missingIsError: false, changeIsError: false)
        numeric(frames.map(\.exposureTime), "Exposure time", tolerance: 0.01, missingIsError: false, changeIsError: false)
        numeric(frames.map(\.iso), "ISO", tolerance: 0.01, missingIsError: false, changeIsError: false)
        return ValidationResult(errors: errors, warnings: warnings)
    }
}
