import Foundation

/// Tags are stored in the catalog as one string, in order of importance.
public enum PhotoTags {
    private static let separator = "|"

    /// Accepts what a person types (commas, semicolons, new lines) and the stored form.
    public static func parse(_ text: String) -> [String] {
        unique(text.components(separatedBy: CharacterSet(charactersIn: ",;|\n")))
    }
    public static func unique(_ tags: [String]) -> [String] {
        var seen: Set<String> = []
        return tags.compactMap { tag in
            let value = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, seen.insert(value.lowercased()).inserted else { return nil }
            return value
        }
    }
    public static func stored(_ tags: [String]) -> String {
        unique(tags.map { $0.replacingOccurrences(of: separator, with: " ") }).joined(separator: separator)
    }

    /// Every word must appear in the file name or a tag.
    public static func matches(search: String, filename: String, tags: [String]) -> Bool {
        search.split(whereSeparator: { $0.isWhitespace || $0 == "," }).allSatisfy { word in
            filename.localizedCaseInsensitiveContains(word) || tags.contains { $0.localizedCaseInsensitiveContains(word) }
        }
    }

    /// "2026-12-23_11-26-48_german-shepherd_2.jpg". The number separates photos taken in the same second.
    public static func exportName(date: Date, tag: String?, position: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        var name = formatter.string(from: date)
        if let tag {
            let words = tag.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            if !words.isEmpty { name += "_" + String(words.joined(separator: "-").prefix(40)) }
        }
        if position > 1 { name += "_\(position)" }
        return name + ".jpg"
    }
}
