import Foundation

/// A project key: one upper-case letter, then up to five letters or digits (`MA`, `SHOP2`).
public enum ProjectKey {
    public static let maxLength = 6

    public static func isValid(_ key: String) -> Bool {
        let scalars = Array(key.unicodeScalars)
        guard (1...maxLength).contains(scalars.count), let first = scalars.first, isLetter(first) else {
            return false
        }
        return scalars.dropFirst().allSatisfy { isLetter($0) || ("0"..."9").contains($0) }
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        ("A"..."Z").contains(scalar)
    }
}

/// The readable ID of a remark: project key, dash, number (`MA-12`).
public struct RemarkID: Hashable, Sendable, CustomStringConvertible {
    public let projectKey: String
    public let sequence: Int

    public init(projectKey: String, sequence: Int) {
        self.projectKey = projectKey
        self.sequence = sequence
    }

    /// Reads `MA-12` or `ma-12`. Returns `nil` for any other format.
    public init?(_ string: String) {
        let text = string.trimmingCharacters(in: .whitespaces).uppercased()
        guard let dash = text.lastIndex(of: "-") else { return nil }
        let key = String(text[..<dash])
        guard ProjectKey.isValid(key),
              let sequence = Int(text[text.index(after: dash)...]),
              sequence > 0 else { return nil }
        self.projectKey = key
        self.sequence = sequence
    }

    public var description: String { "\(projectKey)-\(sequence)" }
}
