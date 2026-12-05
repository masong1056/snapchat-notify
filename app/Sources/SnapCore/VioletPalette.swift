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
    public let action: UInt32
    public let onAction: UInt32
    public let hairline: UInt32
    public let controlBorder: UInt32
    public let positive: UInt32
    public let caution: UInt32
    public let attention: UInt32

    public static let dark = VioletPalette(
        canvas: 0x0B0B0D, surface: 0x171719, raised: 0x202021,
        heroTop: 0x33311A, selection: 0x38341C,
        text: 0xF5F5F2, secondary: 0xBCBCB5, accent: 0xF6DB35,
        action: 0xFFFC00, onAction: 0x12120B, hairline: 0x3B3B38, controlBorder: 0x96968A,
        positive: 0x7DE0B5, caution: 0xEBC17D, attention: 0xFFAFB7
    )

    public static let light = VioletPalette(
        canvas: 0xFAFAF5, surface: 0xFFFFFF, raised: 0xF4F3E9,
        heroTop: 0xFFF9D1, selection: 0xFFF1AA,
        text: 0x15150F, secondary: 0x57574F, accent: 0x6E5300,
        action: 0xFFFC00, onAction: 0x12120B, hairline: 0xCAC9BE, controlBorder: 0x706F64,
        positive: 0x176847, caution: 0x865000, attention: 0xAA2636
    )
}
