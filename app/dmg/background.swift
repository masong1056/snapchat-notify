// Renders the DMG window background (Violet Signal light palette) as a TIFF.
// Usage: swift background.swift <output.tiff> <scale>
// The image is 660 x 420 points; scale 2 gives the Retina image.
//
// Finder draws icon labels in dark text over a picture background in both light and dark mode, so the
// background is light. Finder anchors the picture at the window's top-left and the visible content area is
// slightly shorter than the window frame, so nothing important sits in the bottom 40 points.
import AppKit

let args = CommandLine.arguments
guard args.count == 3, let scale = Int(args[2]), scale == 1 || scale == 2 else {
    FileHandle.standardError.write(Data("usage: background.swift <output.tiff> <1|2>\n".utf8))
    exit(2)
}

let width = 660, height = 420
let iconCenterFromTop: CGFloat = 190 // must match icon_locations in settings.py
let pixelWidth = width * scale, pixelHeight = height * scale

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: pixelWidth, pixelsHigh: pixelHeight, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB,
    bytesPerRow: 0, bitsPerPixel: 0),
    let context = NSGraphicsContext(bitmapImageRep: rep) else { exit(1) }
rep.size = NSSize(width: width, height: height)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))

// y grows upward from the bottom edge.
let canvas = NSRect(x: 0, y: 0, width: width, height: height)
NSGradient(colors: [color(0xF4F3E9), color(0xFFFFFF)])!.draw(in: canvas, angle: 90)

let iconY = CGFloat(height) - iconCenterFromTop
NSGradient(colors: [color(0xFFF1AA, 0.75), color(0xFFF1AA, 0)])!
    .draw(in: NSBezierPath(ovalIn: NSRect(x: 100, y: iconY - 130, width: 460, height: 260)), relativeCenterPosition: .zero)

func draw(_ text: String, size: CGFloat, weight: NSFont.Weight, hex: UInt32, centerY: CGFloat) {
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: color(hex), .paragraphStyle: style,
    ]
    let line = NSAttributedString(string: text, attributes: attributes)
    let box = line.boundingRect(with: NSSize(width: CGFloat(width) - 80, height: 200), options: [.usesLineFragmentOrigin])
    line.draw(in: NSRect(x: 40, y: centerY - box.height / 2, width: CGFloat(width) - 80, height: box.height))
}

draw("Drag Snapchat Notify to Applications", size: 22, weight: .semibold, hex: 0x15150F, centerY: CGFloat(height) - 58)
draw("Then open it from Applications to start the guided setup.", size: 13, weight: .regular, hex: 0x57574F,
     centerY: CGFloat(height) - 88)

// Arrow between the app icon (x = 165) and the Applications folder (x = 495).
let arrowY = iconY + 8
func stroke(_ path: NSBezierPath) {
    path.lineWidth = 6
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    color(0x15150F).setStroke()
    path.stroke()
}
let shaft = NSBezierPath()
shaft.move(to: NSPoint(x: 262, y: arrowY))
shaft.line(to: NSPoint(x: 394, y: arrowY))
stroke(shaft)
let head = NSBezierPath()
head.move(to: NSPoint(x: 377, y: arrowY + 16))
head.line(to: NSPoint(x: 396, y: arrowY))
head.line(to: NSPoint(x: 377, y: arrowY - 16))
stroke(head)

draw("Not notarized: if macOS blocks the first launch, choose Open Anyway in Privacy & Security.",
     size: 11, weight: .regular, hex: 0x706F64, centerY: 72)

NSGraphicsContext.restoreGraphicsState()
guard let data = rep.representation(using: .tiff, properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw]) else { exit(1) }
try data.write(to: URL(fileURLWithPath: args[1]))
