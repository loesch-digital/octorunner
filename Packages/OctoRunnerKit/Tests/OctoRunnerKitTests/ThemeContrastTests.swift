import AppKit
import CoreModels
import DesignSystem
import Foundation
import SwiftUI
import Testing

@MainActor
struct ThemeContrastTests {
    private typealias RGB = (Double, Double, Double)

    private static let surfaces = [OctoTheme.surfaceLowest, OctoTheme.surfaceLow, OctoTheme.surface, OctoTheme.surfaceHigh]

    /// AppKit returns the increased appearances by name only while the system setting is on.
    private final class IncreasedContrast: NSAppearance, @unchecked Sendable {
        var match = NSAppearance.Name.accessibilityHighContrastAqua
        override func bestMatch(from appearances: [NSAppearance.Name]) -> NSAppearance.Name? {
            appearances.contains(match) ? match : super.bestMatch(from: appearances)
        }
    }

    private static func rgb(_ color: Color, in name: NSAppearance.Name) throws -> RGB {
        try rgb(color, in: #require(NSAppearance(named: name)))
    }

    private static func rgb(_ color: Color, in appearance: NSAppearance) -> RGB {
        var result: RGB = (0, 0, 0)
        appearance.performAsCurrentDrawingAppearance {
            let value = NSColor(color).usingColorSpace(.sRGB)!
            result = (value.redComponent, value.greenComponent, value.blueComponent)
        }
        return result
    }

    private static func ratio(_ foreground: RGB, _ background: RGB) -> Double {
        OctoTheme.wcagContrastRatio(foregroundRGB: foreground, backgroundRGB: background)
    }

    @Test("Secondary text and accents reach 4.5:1 on every surface", arguments: [NSAppearance.Name.aqua, .darkAqua])
    func text(name: NSAppearance.Name) throws {
        for surface in Self.surfaces {
            let background = try Self.rgb(surface, in: name)
            for color in [OctoTheme.secondaryText, OctoTheme.accentBlue, OctoTheme.onlineGreen] {
                #expect(Self.ratio(try Self.rgb(color, in: name), background) >= 4.5)
            }
        }
    }

    @Test("Badge text reaches 4.5:1 on its own tint", arguments: [NSAppearance.Name.aqua, .darkAqua])
    func badges(name: NSAppearance.Name) throws {
        let alpha = OctoTheme.badgeTintOpacity
        for status in RunnerStatus.allCases {
            let text = try Self.rgb(OctoTheme.statusColor(for: status), in: name)
            for surface in [OctoTheme.surfaceLowest, OctoTheme.surfaceLow, OctoTheme.surface] {
                let base = try Self.rgb(surface, in: name)
                let tinted = (text.0 * alpha + base.0 * (1 - alpha), text.1 * alpha + base.1 * (1 - alpha),
                              text.2 * alpha + base.2 * (1 - alpha))
                #expect(Self.ratio(text, tinted) >= 4.5, "\(status), \(name.rawValue)")
            }
        }
    }

    @Test("White text on filled actions reaches 4.5:1", arguments: [NSAppearance.Name.aqua, .darkAqua])
    func filledActions(name: NSAppearance.Name) throws {
        #expect(Self.ratio((1, 1, 1), try Self.rgb(OctoTheme.accentFill, in: name)) >= 4.5)
    }

    @Test("Increase Contrast raises the contrast of text and outlines", arguments: [
        (NSAppearance.Name.aqua, NSAppearance.Name.accessibilityHighContrastAqua),
        (.darkAqua, .accessibilityHighContrastDarkAqua)
    ])
    func increasedContrast(normal: NSAppearance.Name, increased: NSAppearance.Name) throws {
        let appearance = try #require(IncreasedContrast(appearanceNamed: normal, bundle: nil))
        appearance.match = increased
        for color in [OctoTheme.secondaryText, OctoTheme.accentBlue, OctoTheme.onlineGreen, OctoTheme.warningOrange,
                      OctoTheme.errorRed, OctoTheme.outlineVariant] {
            let before = Self.ratio(try Self.rgb(color, in: normal), try Self.rgb(OctoTheme.surface, in: normal))
            let after = Self.ratio(Self.rgb(color, in: appearance), Self.rgb(OctoTheme.surface, in: appearance))
            #expect(after > before + 1)
        }
    }

    @Test("Views take text colors from the theme, not from the system palette")
    func themeColorsOnly() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/AppShellFeature")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
            where line.contains(/foregroundStyle\(\.(secondary|red|green|orange|yellow|blue)\)/) {
                // Text in a selectable list has to follow the selection color.
                #expect(line.contains("// follows the selected row"), "\(file.lastPathComponent): \(line)")
            }
        }
    }
}
