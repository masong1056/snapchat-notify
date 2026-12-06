// Renders the DMG window background as a TIFF in the app's own look: the yellow accent of the app and its icon
// on the light surface palette (see SnapCore/VioletPalette.swift, light scheme).
// Usage: swift background.swift <output.tiff> <scale> [title] [subtitle]
// The title and subtitle default to the Snapchat Notify wording; the Remote app's image passes its own.
// The image is 660 x 420 points; scale 2 gives the Retina image.
//
// Finder draws icon labels in dark text over a picture background in light and dark mode, so the picture is
// light and each icon sits on a white plate that keeps its label readable. Finder anchors the picture at the
// top-left of the window and the visible content area is about 30 points shorter than the window frame
// (the title bar), so nothing important sits below y = 380 measured from the top.
import AppKit

let args = CommandLine.arguments
guard args.count == 3 || args.count == 5, let scale = Int(args[2]), scale == 1 || scale == 2 else {
    FileHandle.standardError.write(Data("usage: background.swift <output.tiff> <1|2> [title subtitle]\n".utf8))
    exit(2)
}

let width = 660, height = 420
// These must match icon_locations in settings.py (centers, measured from the top-left).
let appCenter = CGPoint(x: 165, y: 205), applicationsCenter = CGPoint(x: 495, y: 205)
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

// Drawing helpers take top-left coordinates, like Finder's icon locations.
func flipY(_ y: CGFloat) -> CGFloat { CGFloat(height) - y }

// Light surface with the app's yellow hero tint fading down from the top.
let canvas = NSRect(x: 0, y: 0, width: width, height: height)
NSGradient(colors: [color(0xFAFAF5), color(0xFFF9D1)])!.draw(in: canvas, angle: 90)

func draw(_ text: String, size: CGFloat, weight: NSFont.Weight, hex: UInt32, centerY: CGFloat) {
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: color(hex), .paragraphStyle: style,
    ]
    let line = NSAttributedString(string: text, attributes: attributes)
    let box = line.boundingRect(with: NSSize(width: CGFloat(width) - 80, height: 200), options: [.usesLineFragmentOrigin])
    line.draw(in: NSRect(x: 40, y: flipY(centerY) - box.height / 2, width: CGFloat(width) - 80, height: box.height))
}

draw(args.count == 5 ? args[3] : "Install Snapchat Notify", size: 24, weight: .bold, hex: 0x15150F, centerY: 46)
draw(args.count == 5 ? args[4] : "Drag the app onto Applications, then open it to start setup.", size: 13, weight: .regular, hex: 0x57574F,
     centerY: 76)

// One white plate behind each icon and its label.
for center in [appCenter, applicationsCenter] {
    let plate = NSBezierPath(roundedRect: NSRect(x: center.x - 100, y: flipY(center.y + 98), width: 200, height: 184),
                             xRadius: 26, yRadius: 26)
    color(0x15150F, 0.07).setFill()
    NSBezierPath(roundedRect: plate.bounds.offsetBy(dx: 0, dy: -3), xRadius: 26, yRadius: 26).fill()
    color(0xFFFFFF).setFill()
    plate.fill()
    color(0xCAC9BE).setStroke()
    plate.lineWidth = 1
    plate.stroke()
}

// Yellow pill with a dark arrow between the plates, pointing at Applications.
let pillCenterY = flipY(appCenter.y - 6)
let pill = NSBezierPath(roundedRect: NSRect(x: 285, y: pillCenterY - 24, width: 90, height: 48), xRadius: 24, yRadius: 24)
color(0xFFFC00).setFill()
pill.fill()
color(0x12120B, 0.25).setStroke()
pill.lineWidth = 1
pill.stroke()
let arrow = NSBezierPath()
arrow.move(to: NSPoint(x: 305, y: pillCenterY))
arrow.line(to: NSPoint(x: 354, y: pillCenterY))
arrow.move(to: NSPoint(x: 341, y: pillCenterY + 12))
arrow.line(to: NSPoint(x: 355, y: pillCenterY))
arrow.line(to: NSPoint(x: 341, y: pillCenterY - 12))
arrow.lineWidth = 6
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
color(0x12120B).setStroke()
arrow.stroke()

draw("Not notarized: if macOS blocks the first launch, choose Open Anyway in Privacy & Security.",
     size: 11, weight: .regular, hex: 0x706F64, centerY: 340)

NSGraphicsContext.restoreGraphicsState()
guard let data = rep.representation(using: .tiff, properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw]) else { exit(1) }
try data.write(to: URL(fileURLWithPath: args[1]))
