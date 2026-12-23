import Foundation

/// A released version: "2.1.0", or "2.1.0-rc.1" for a prerelease.
public struct AppVersion: Comparable, Sendable, CustomStringConvertible {
    private let numbers: [Int]
    private let prerelease: String?

    /// Accepts a git tag ("v2.1.0") too.
    public init?(_ text: String) {
        let parts = (text.hasPrefix("v") ? text.dropFirst() : text[...]).split(separator: "-", maxSplits: 1)
        guard let core = parts.first else { return nil }
        let fields = core.split(separator: ".", omittingEmptySubsequences: false)
        numbers = fields.compactMap { Int($0) }
        guard fields.count == 3, numbers.count == 3 else { return nil }
        prerelease = parts.count == 2 ? String(parts[1]) : nil
    }

    /// `Scripts/version.sh` stamps untagged builds as 0.0.0-dev.
    var isDevelopmentBuild: Bool { numbers == [0, 0, 0] }

    public var description: String {
        numbers.map(String.init).joined(separator: ".") + (prerelease.map { "-\($0)" } ?? "")
    }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        if lhs.numbers != rhs.numbers { return lhs.numbers.lexicographicallyPrecedes(rhs.numbers) }
        switch (lhs.prerelease, rhs.prerelease) {
        case (let left?, let right?): return left.compare(right, options: .numeric) == .orderedAscending
        case (.some, nil): return true
        case (nil, _): return false
        }
    }
}
