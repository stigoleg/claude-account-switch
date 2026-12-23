import Foundation
import SwiftUI

#if canImport(AppKit)
    import AppKit
#endif

public struct Profile: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var name: String
    public var colorHex: String
    public let createdAt: Date
    /// Bumped on every mutation. Used by the iCloud Drive sync layer to resolve
    /// per-profile conflicts (last-writer-wins). Decoded as `.distantPast` when
    /// missing from older on-disk JSON.
    public var updatedAt: Date
    /// Previous display names accepted by the CLI dispatcher. Project binding
    /// files should prefer the UUID, but aliases keep existing name-based files
    /// working after a rename.
    public var aliases: [String]
    /// Deterministic cross-device revision. Newer counters win; deviceID is a
    /// stable tie-breaker for concurrent edits with the same counter.
    public var revision: ProfileRevision

    public init(
        id: UUID = UUID(),
        name: String,
        colorHex: String = Profile.defaultColors.randomElement()!,
        createdAt: Date = .now,
        updatedAt: Date = .now,
        aliases: [String] = [],
        revision: ProfileRevision = .legacy
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.aliases = aliases
        self.revision = revision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.colorHex = try c.decode(String.self, forKey: .colorHex)
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
        self.aliases = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
        self.revision = try c.decodeIfPresent(ProfileRevision.self, forKey: .revision) ?? .legacy
    }

    public var color: Color { ProfileColor(hex: colorHex)?.color ?? Color(hex: colorHex) ?? .accentColor }

    public static let defaultColors = ProfileColor.allCases.map(\.rawValue)
}

/// The colors to choose from. Saved as hex, and shown as the system's own
/// color, which adapts to Dark Mode and Increase Contrast.
public enum ProfileColor: String, CaseIterable, Sendable {
    case blue = "#007AFF"
    case purple = "#AF52DE"
    case pink = "#FF2D55"
    case red = "#FF3B30"
    case orange = "#FF9500"
    case yellow = "#FFCC00"
    case green = "#34C759"
    case gray = "#8E8E93"

    init?(hex: String) { self.init(rawValue: hex.uppercased()) }

    var color: Color {
        switch self {
        case .blue: return .blue
        case .purple: return .purple
        case .pink: return .pink
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .gray: return .gray
        }
    }

    var name: String {
        switch self {
        case .blue: return "Blue"
        case .purple: return "Purple"
        case .pink: return "Pink"
        case .red: return "Red"
        case .orange: return "Orange"
        case .yellow: return "Yellow"
        case .green: return "Green"
        case .gray: return "Gray"
        }
    }
}

public struct ProfileRevision: Codable, Hashable, Sendable, Comparable {
    public let counter: UInt64
    public let deviceID: String

    public init(counter: UInt64, deviceID: String) {
        self.counter = counter
        self.deviceID = deviceID
    }

    public static let legacy = ProfileRevision(counter: 0, deviceID: "legacy")

    public static func < (lhs: ProfileRevision, rhs: ProfileRevision) -> Bool {
        if lhs.counter != rhs.counter { return lhs.counter < rhs.counter }
        return lhs.deviceID < rhs.deviceID
    }
}

extension Color {
    public init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let value = UInt64(s, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        self = Color(red: r, green: g, blue: b)
    }

    /// Best-effort conversion to a `#RRGGBB` hex string in sRGB. Returns nil
    /// for colors that don't have an sRGB representation (e.g. some dynamic
    /// system colors).
    public var hexString: String? {
        #if canImport(AppKit)
            let nsColor = NSColor(self)
            guard let converted = nsColor.usingColorSpace(.sRGB) else { return nil }
            let r = Int(round(converted.redComponent * 255))
            let g = Int(round(converted.greenComponent * 255))
            let b = Int(round(converted.blueComponent * 255))
            return String(format: "#%02X%02X%02X", r, g, b)
        #else
            return nil
        #endif
    }
}
