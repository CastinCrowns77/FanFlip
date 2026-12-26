// swift make-icon.swift <output.iconset>  - draws FanFlip's icon at every size.
import AppKit

let output = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

func draw() {   // 1024-point canvas
    let tile = NSBezierPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: color(0x0D1F47), ending: color(0x237F96))!.draw(in: tile, angle: -60)
    // Back to front: left edge x, bottom, size, colours.
    let cards: [(CGFloat, CGFloat, CGFloat, Int, Int)] = [
        (205, 505, 290, 0xD867EE, 0xA13BB8), (305, 385, 370, 0x62B0FF, 0x1F74CC), (440, 235, 460, 0xFFE061, 0xE0A91B),
    ]
    for (x, y, s, top, bottom) in cards {
        let w = s * 0.84
        // The right edge is shorter, as if turned away from the viewer.
        func point(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
            CGPoint(x: x + u * w, y: y + s * (v + (0.5 - v) * 0.2 * u))
        }
        func panel(_ from: CGFloat, _ to: CGFloat) -> NSBezierPath {
            let path = NSBezierPath()
            path.move(to: point(0, from)); path.line(to: point(1, from)); path.line(to: point(1, to)); path.line(to: point(0, to))
            path.close()
            return path
        }
        let whole = NSBezierPath()
        let corners = [point(0, 0), point(1, 0), point(1, 1), point(0, 1)]
        whole.move(to: CGPoint(x: (corners[3].x + corners[0].x) / 2, y: (corners[3].y + corners[0].y) / 2))
        for i in 0..<4 { whole.appendArc(from: corners[i], to: corners[(i + 1) % 4], radius: s * 0.07) }
        whole.close()

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.45)
        shadow.shadowBlurRadius = 36
        shadow.shadowOffset = CGSize(width: 0, height: -12)
        shadow.set()
        color(bottom).setFill()
        whole.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        whole.addClip()
        NSGradient(starting: color(top), ending: color(bottom))!.draw(in: whole.bounds, angle: -80)
        NSColor(white: 0.98, alpha: 1).setFill()
        panel(0.84, 1).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current!.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        draw()
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
    }
}
