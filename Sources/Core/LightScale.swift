import Foundation

/// Maps the Light sliders (-100 to 100) to stored recipe values. Recipes keep
/// exposure in stops, so photos edited before this scale look the same.
public enum LightScale {
    /// Stops at the end of the exposure slider, where the photo is fully white or black.
    public static let maximumExposure = 10.0
    private static let curve = 1.8

    /// Fine control near the middle, full range at the ends.
    public static func exposure(percent: Double) -> Double {
        let amount = min(1, abs(percent) / 100)
        return (percent < 0 ? -1 : 1) * maximumExposure * pow(amount, curve)
    }
    public static func percent(exposure: Double) -> Double {
        let amount = min(1, abs(exposure) / maximumExposure)
        return (exposure < 0 ? -1 : 1) * 100 * pow(amount, 1 / curve)
    }
    /// Recipes historically store positive black point as darkening; the UI uses
    /// Lightroom's direction, where increasing Blacks brightens shadows.
    public static func blacksControl(stored: Double) -> Double { -stored }
    public static func storedBlacks(control: Double) -> Double { -control }
    public static func contrast(percent: Double) -> Double { 1 + 0.5 * percent / 100 }
    public static func percent(contrast: Double) -> Double { (contrast - 1) * 200 }
}
