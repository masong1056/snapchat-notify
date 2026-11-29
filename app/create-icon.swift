import AppKit
import Foundation

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let icons: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
]
for (name, pixels) in icons {
    let size = CGFloat(pixels)
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                        isPlanar: false, colorSpaceName: .deviceRGB,
                                        bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        fatalError("Could not create app icon bitmap")
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    NSColor(srgbRed: 0.96, green: 0.80, blue: 0.27, alpha: 1).setFill()
    NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: size, height: size),
                 xRadius: size * 0.22, yRadius: size * 0.22).fill()
    NSColor(srgbRed: 0.14, green: 0.14, blue: 0.16, alpha: 1).setFill()
    let bell = NSBezierPath()
    bell.move(to: NSPoint(x: size * 0.23, y: size * 0.31))
    bell.curve(to: NSPoint(x: size * 0.31, y: size * 0.48),
               controlPoint1: NSPoint(x: size * 0.29, y: size * 0.36),
               controlPoint2: NSPoint(x: size * 0.31, y: size * 0.40))
    bell.curve(to: NSPoint(x: size * 0.50, y: size * 0.76),
               controlPoint1: NSPoint(x: size * 0.31, y: size * 0.66),
               controlPoint2: NSPoint(x: size * 0.39, y: size * 0.76))
    bell.curve(to: NSPoint(x: size * 0.69, y: size * 0.48),
               controlPoint1: NSPoint(x: size * 0.61, y: size * 0.76),
               controlPoint2: NSPoint(x: size * 0.69, y: size * 0.66))
    bell.curve(to: NSPoint(x: size * 0.77, y: size * 0.31),
               controlPoint1: NSPoint(x: size * 0.69, y: size * 0.40),
               controlPoint2: NSPoint(x: size * 0.71, y: size * 0.36))
    bell.close()
    bell.fill()
    NSBezierPath(ovalIn: NSRect(x: size * 0.43, y: size * 0.20, width: size * 0.14, height: size * 0.14)).fill()
    NSGraphicsContext.restoreGraphicsState()
    guard let data = bitmap.representation(using: .png, properties: [:]) else {
        fatalError("Could not render app icon")
    }
    try data.write(to: directory.appendingPathComponent(name))
}
