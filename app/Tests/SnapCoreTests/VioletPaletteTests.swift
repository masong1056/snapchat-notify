import XCTest
@testable import SnapCore

final class VioletPaletteTests: XCTestCase {
    private func components(_ value: UInt32) -> [Double] {
        [16, 8, 0].map { Double((value >> $0) & 0xFF) / 255 }
    }

    private func luminance(_ color: [Double]) -> Double {
        zip(color, [0.2126, 0.7152, 0.0722]).reduce(0) { total, pair in
            let value = pair.0 <= 0.04045 ? pair.0 / 12.92 : pow((pair.0 + 0.055) / 1.055, 2.4)
            return total + value * pair.1
        }
    }

    private func contrast(_ foreground: UInt32, _ background: [Double]) -> Double {
        let a = luminance(components(foreground)), b = luminance(background)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    func testOpaqueTokensMeetContrastInBothAppearances() {
        for palette in [VioletPalette.dark, .light] {
            let backgrounds = [palette.canvas, palette.surface, palette.raised, palette.heroTop, palette.selection]
            for background in backgrounds {
                for foreground in [palette.text, palette.secondary, palette.accent,
                                   palette.positive, palette.caution, palette.attention] {
                    XCTAssertGreaterThanOrEqual(contrast(foreground, components(background)), 4.5,
                                                "Text/status \(foreground) on \(background)")
                }
                for foreground in [palette.controlBorder, palette.accent] {
                    XCTAssertGreaterThanOrEqual(contrast(foreground, components(background)), 3,
                                                "Control/focus \(foreground) on \(background)")
                }
            }
            XCTAssertGreaterThanOrEqual(contrast(palette.onAction, components(palette.action)), 4.5)

            let top = components(palette.heroTop), bottom = components(palette.surface)
            for step in 0...100 {
                let fraction = Double(step) / 100
                let background = zip(top, bottom).map { $0 + ($1 - $0) * fraction }
                for foreground in [palette.text, palette.secondary, palette.accent,
                                   palette.positive, palette.caution, palette.attention] {
                    XCTAssertGreaterThanOrEqual(contrast(foreground, background), 4.5,
                                                "Hero gradient step \(step), foreground \(foreground)")
                }
            }
        }
    }
}
