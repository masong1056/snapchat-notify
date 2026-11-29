import Foundation

/// Opaque sRGB colors used by the redesigned shell and Overview.
public struct VioletPalette {
    public let canvas: UInt32
    public let surface: UInt32
    public let raised: UInt32
    public let heroTop: UInt32
    public let selection: UInt32
    public let text: UInt32
    public let secondary: UInt32
    public let accent: UInt32
    public let onAccent: UInt32
    public let hairline: UInt32
    public let controlBorder: UInt32
    public let positive: UInt32
    public let caution: UInt32
    public let attention: UInt32

    public static let dark = VioletPalette(
        canvas: 0x0B0B11, surface: 0x161622, raised: 0x1D1D2A,
        heroTop: 0x29223D, selection: 0x332A4F,
        text: 0xF4F3FA, secondary: 0xB2B1C2, accent: 0xBCA6FF,
        onAccent: 0x121019, hairline: 0x383746, controlBorder: 0x918A9E,
        positive: 0x7DE0B5, caution: 0xEBC17D, attention: 0xFFAFB7
    )

    public static let light = VioletPalette(
        canvas: 0xF7F6FB, surface: 0xFFFFFF, raised: 0xF1EFF8,
        heroTop: 0xEEE7FC, selection: 0xEAE1FC,
        text: 0x121019, secondary: 0x595565, accent: 0x6035C8,
        onAccent: 0xFFFFFF, hairline: 0xCAC5D3, controlBorder: 0x706A7B,
        positive: 0x176847, caution: 0x865000, attention: 0xAA2636
    )
}
