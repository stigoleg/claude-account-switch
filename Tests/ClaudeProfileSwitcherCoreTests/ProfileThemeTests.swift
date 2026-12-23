import SwiftUI
import XCTest

@testable import ClaudeProfileSwitcherCore

final class ProfileThemeTests: XCTestCase {
    /// The eight to choose from, two that version 1 used, and the hardest ones
    /// someone can pick in the color picker.
    private let colors =
        ProfileColor.allCases.map(\.rawValue) + ["#5B8DEF", "#E07856"]
        + [
            "#FFFFFF", "#000000", "#FFFF00", "#00FFFF", "#0000FF", "#00FF00", "#FF00FF", "#808080", "#FFFFF0",
            "#000080", "#003366", "#200040",
        ]

    private var palettes: [ThemePalette] { colors.map { ThemePalette($0) } + AppTheme.allCases.compactMap(\.palette) }

    func testEverythingIsReadableInEveryColor() {
        for palette in palettes {
            let hex = palette.accent
            for dark in [false, true] {
                for increased in [false, true] {
                    let theme = ProfileTheme(palette, dark: dark, increasedContrast: increased)
                    let text = increased ? 7.0 : 4.5
                    let shape = increased ? 4.5 : 2.2
                    let frame = [theme.frameTop, theme.frameBottom, theme.selection]
                    if !increased && theme.onButton == .white {
                        XCTAssertGreaterThanOrEqual(theme.button.contrast(with: theme.card), 3, "button shape, \(hex)")
                        XCTAssertGreaterThanOrEqual(theme.button.contrast(with: theme.sheet), 3, "button shape, \(hex)")
                    }
                    let pairs: [(String, ThemeColor, [ThemeColor], Double)] = [
                        ("text on the frame", theme.onFrame, frame, text),
                        ("small text on the frame", theme.onFrameSecondary, frame, text),
                        ("tint", theme.tint, [theme.page, theme.card, theme.sheet], text),
                        ("button", theme.onButton, [theme.button], increased ? 7 : 4),
                        ("circle", theme.mark, [theme.page, theme.card, theme.sheet], shape),
                        ("circle on the frame", theme.frameMark, frame, shape),
                        ("letter in the circle", theme.onMark, [theme.mark], 3),
                        ("text on the page", dark ? .white : .black, [theme.page, theme.card, theme.sheet], 12),
                    ]
                    for (name, color, backgrounds, ratio) in pairs {
                        for background in backgrounds {
                            XCTAssertGreaterThanOrEqual(
                                color.contrast(with: background), ratio,
                                "\(name), \(hex)\(dark ? ", dark" : "")\(increased ? ", increased contrast" : "")")
                        }
                    }
                }
            }
        }
    }

    func testContrastAndConversionAreRight() throws {
        XCTAssertEqual(ThemeColor.white.contrast(with: .black), 21, accuracy: 0.1)
        let gray = try XCTUnwrap(ThemeColor(hex: "#767676"))
        XCTAssertEqual(gray.contrast(with: .white), 4.54, accuracy: 0.02)
        for hex in colors {
            let color = try XCTUnwrap(ThemeColor(hex: hex))
            XCTAssertEqual(color.color.hexString, hex, "there and back")
        }
        XCTAssertNil(ThemeColor(hex: "blue"))
    }

    func testKeepsThePickedColorWhereItCan() throws {
        for preset in ProfileColor.allCases {
            let picked = try XCTUnwrap(ThemeColor(hex: preset.rawValue))
            for dark in [false, true] {
                let mark = ProfileTheme(hex: preset.rawValue, dark: dark).mark
                XCTAssertEqual(mark.hue, picked.hue, accuracy: 0.01, preset.name)
            }
        }
        // A damaged value still gives a usable app.
        XCTAssertEqual(ProfileTheme(hex: "?"), ProfileTheme(hex: ProfileTheme.brand))
    }

    /// The page is white or dark, never tinted, and without a hard edge to the
    /// frame around it.
    func testThePageIsNeutralAndCloseToTheFrame() {
        for dark in [false, true] {
            for palette in palettes {
                let hex = palette.accent
                let theme = ProfileTheme(palette, dark: dark)
                XCTAssertEqual(theme.page.chroma, 0)
                XCTAssertEqual(theme.card.chroma, 0)
                XCTAssertEqual(theme.sheet.chroma, 0)
                for frame in [theme.frameTop, theme.frameBottom] {
                    XCTAssertLessThan(theme.page.contrast(with: frame), 1.35, "\(hex)\(dark ? ", dark" : "")")
                }
            }
        }
    }

    /// The sidebar shows every profile's circle on the active one's frame.
    func testCirclesStandOutOnEveryFrame() {
        for dark in [false, true] {
            let themes = palettes.map { ProfileTheme($0, dark: dark) }
            for one in themes {
                for frame in themes.flatMap({ [$0.frameTop, $0.frameBottom] }) {
                    XCTAssertGreaterThan(one.frameMark.contrast(with: frame), 1.9)
                }
            }
        }
    }

    func testProfilesHaveDifferentFrames() {
        for dark in [false, true] {
            let frames = ProfileColor.allCases.map { ProfileTheme(hex: $0.rawValue, dark: dark).frameBottom.rgb }
            for (index, one) in frames.enumerated() {
                for other in frames.dropFirst(index + 1) {
                    let distance = abs(one.red - other.red) + abs(one.green - other.green) + abs(one.blue - other.blue)
                    // Pink and red are the closest.
                    XCTAssertGreaterThan(distance, 0.01)
                }
            }
        }
    }

    func testTheThemeIsRemembered() throws {
        let name = "theme-test-\(UUID().uuidString)"
        let settings = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { settings.removePersistentDomain(forName: name) }
        XCTAssertEqual(AppTheme(savedIn: settings), .profile, "the default")
        for theme in AppTheme.allCases {
            theme.save(in: settings)
            XCTAssertEqual(AppTheme(savedIn: settings), theme)
        }
        for key in settings.dictionaryRepresentation().keys where key.hasPrefix("com.stigole.") {
            settings.set("from-a-newer-version", forKey: key)
        }
        XCTAssertEqual(AppTheme(savedIn: settings), .profile)
    }

    /// Side by side in Settings, each must be a real choice.
    func testThemesLookDifferent() {
        let palettes = AppTheme.allCases.compactMap(\.palette)
        XCTAssertEqual(palettes.count, AppTheme.allCases.count - 1, "only one follows the profile")
        for palette in palettes {
            for hex in [palette.accent, palette.frameTop, palette.frameBottom] {
                XCTAssertNotNil(hex.flatMap(ThemeColor.init(hex:)), "\(palette)")
            }
        }
        for dark in [false, true] {
            let themes = palettes.map { ProfileTheme($0, dark: dark) }
            for (index, one) in themes.enumerated() {
                for other in themes.dropFirst(index + 1) {
                    let distance = zip(
                        [one.frameTop, one.frameBottom, one.button], [other.frameTop, other.frameBottom, other.button]
                    ).reduce(0.0) { sum, pair in
                        let (a, b) = (pair.0.rgb, pair.1.rgb)
                        return sum + abs(a.red - b.red) + abs(a.green - b.green) + abs(a.blue - b.blue)
                    }
                    XCTAssertGreaterThan(distance, 0.2)
                }
            }
        }
    }

    func testTheNewColorEndsUpEverywhere() {
        let window = CGRect(x: 0, y: 0, width: 860, height: 640)
        for origin in [CGPoint(x: 28, y: 70), CGPoint(x: 28, y: 600), CGPoint(x: -50, y: 900)] {
            let start = Flow(origin: origin, progress: 0).path(in: window)
            XCTAssertFalse(start.contains(CGPoint(x: 430, y: 320)))
            let last = Flow(origin: origin, progress: 0.9999).path(in: window)
            for corner in [CGPoint(x: 1, y: 1), CGPoint(x: 859, y: 1), CGPoint(x: 1, y: 639), CGPoint(x: 859, y: 639)] {
                XCTAssertTrue(last.contains(corner), "\(origin) \(corner)")
            }
        }
    }
}
