import AppKit

/// Drawn stand-in windows, for trying the effect without Screen Recording access.
@MainActor
enum Demo {
    static func items(in size: CGSize, scale: CGFloat) -> [(info: WindowInfo, rect: CGRect, image: CGImage)] {
        let specs: [(String, String, NSColor, CGRect)] = [
            ("Notes", "Packing list", .systemYellow, CGRect(x: 0.08, y: 0.22, width: 0.46, height: 0.62)),
            ("Browser", "Trail map", .systemBlue, CGRect(x: 0.20, y: 0.10, width: 0.70, height: 0.78)),
            ("Terminal", "zsh", .black, CGRect(x: 0.50, y: 0.12, width: 0.42, height: 0.48)),
            ("Music", "Up next", .systemPink, CGRect(x: 0.05, y: 0.08, width: 0.52, height: 0.56)),
            ("Mail", "Inbox", .systemTeal, CGRect(x: 0.28, y: 0.26, width: 0.62, height: 0.64)),
            ("Photos", "Library", .systemPurple, CGRect(x: 0.12, y: 0.14, width: 0.66, height: 0.72)),
        ]
        return specs.enumerated().compactMap { index, spec in
            let (app, title, color, unit) = spec
            let rect = CGRect(x: unit.minX * size.width, y: unit.minY * size.height,
                              width: unit.width * size.width, height: unit.height * size.height).integral
            guard let image = draw(rect.size, scale, title: "\(app) — \(title)", color: color) else { return nil }
            let icon = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [.white]))
            let info = WindowInfo(id: CGWindowID(index), pid: 0, appName: app, title: title, frame: rect, icon: icon)
            return (info, rect, image)
        }
    }

    static func backdrop(_ size: CGSize) -> CGImage? {
        render(size, 1) { bounds in
            NSGradient(colors: [NSColor(red: 0.05, green: 0.16, blue: 0.36, alpha: 1),
                                NSColor(red: 0.16, green: 0.52, blue: 0.62, alpha: 1),
                                NSColor(red: 0.95, green: 0.68, blue: 0.45, alpha: 1)])?.draw(in: bounds, angle: -60)
        }
    }

    private static func draw(_ size: CGSize, _ scale: CGFloat, title: String, color: NSColor) -> CGImage? {
        render(size, scale) { bounds in
            NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).addClip()
            NSColor(white: 0.97, alpha: 1).setFill()
            bounds.fill()
            let body = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height - 40)
            NSGradient(starting: color.blended(withFraction: 0.25, of: .white) ?? color,
                       ending: color.blended(withFraction: 0.35, of: .black) ?? color)?.draw(in: body, angle: -70)
            for (i, dot) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
                dot.setFill()
                NSBezierPath(ovalIn: CGRect(x: 15 + CGFloat(i) * 21, y: bounds.height - 27, width: 13, height: 13)).fill()
            }
            (title as NSString).draw(at: CGPoint(x: 90, y: bounds.height - 29),
                                     withAttributes: [.font: NSFont.boldSystemFont(ofSize: 14), .foregroundColor: NSColor.darkGray])
            NSColor(white: 1, alpha: 0.22).setFill()
            for row in 0..<7 {
                let width = body.width * [0.8, 0.62, 0.72, 0.4, 0.76, 0.55, 0.3][row]
                NSBezierPath(roundedRect: CGRect(x: 32, y: body.height - 60 - CGFloat(row) * 46, width: width, height: 22),
                             xRadius: 6, yRadius: 6).fill()
            }
        }
    }

    private static func render(_ size: CGSize, _ scale: CGFloat, _ body: (CGRect) -> Void) -> CGImage? {
        guard let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        body(CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
}
