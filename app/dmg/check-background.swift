// Checks a finished DMG background TIFF: both the 1x and the 2x image must contain the white plates behind the
// app and Applications icons, the yellow arrow pill between them, and the light backdrop elsewhere.
// Usage: swift check-background.swift <background.tiff>
// Positions are in points from the top-left and must match background.swift.
import AppKit

guard CommandLine.arguments.count == 2,
      let data = try? Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])),
      let source = CGImageSourceCreateWithData(data as CFData, nil) else {
    FileHandle.standardError.write(Data("usage: check-background.swift <background.tiff>\n".utf8))
    exit(2)
}

func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (Int, Int, Int)? {
    var raw = [UInt8](repeating: 0, count: 4)
    guard let context = CGContext(data: &raw, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let cropped = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return nil }
    context.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return (Int(raw[0]), Int(raw[1]), Int(raw[2]))
}

guard CGImageSourceGetCount(source) == 2 else {
    FileHandle.standardError.write(Data("Expected a 1x and a 2x image in the background.\n".utf8))
    exit(1)
}

var failures = 0
for index in 0..<2 {
    guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else { exit(1) }
    let scale = image.width / 660
    guard image.width == 660 * scale, image.height == 420 * scale, scale == index + 1 else {
        FileHandle.standardError.write(Data("Image \(index) has the wrong size.\n".utf8))
        exit(1)
    }
    // (name, x, y, expected) in points; "white" is a plate, "yellow" the arrow pill, "light" the backdrop.
    let samples: [(String, Int, Int, String)] = [
        ("app plate", 85, 285, "white"), ("app plate (right)", 245, 135, "white"),
        ("Applications plate", 415, 285, "white"), ("Applications plate (right)", 575, 135, "white"),
        ("arrow pill", 295, 199, "yellow"), ("backdrop", 330, 300, "light"), ("backdrop (left)", 30, 205, "light"),
    ]
    for (name, x, y, expected) in samples {
        guard let (r, g, b) = pixel(image, x * scale, y * scale) else { failures += 1; continue }
        let ok: Bool
        switch expected {
        case "white": ok = r >= 250 && g >= 250 && b >= 250
        case "yellow": ok = r >= 240 && g >= 235 && b <= 60
        default: ok = r >= 240 && g >= 235 && b >= 190 && !(r >= 252 && g >= 252 && b >= 252)
        }
        if !ok {
            FileHandle.standardError.write(Data("Image \(index) (\(scale)x): \(name) is not \(expected).\n".utf8))
            failures += 1
        }
    }
}
exit(failures == 0 ? 0 : 1)
