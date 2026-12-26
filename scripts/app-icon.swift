import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let dark = NSColor(srgbRed: 0.06, green: 0.20, blue: 0.23, alpha: 1)
let mint = NSColor(srgbRed: 0.55, green: 0.94, blue: 0.87, alpha: 1)
let ivory = NSColor(srgbRed: 0.90, green: 0.97, blue: 0.95, alpha: 1)

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = base * scale
        let image = NSImage(size: NSSize(width: pixels, height: pixels), flipped: false) { rect in
            let unit = rect.width / 100
            func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x * unit, y: y * unit) }
            func path(_ points: [NSPoint], color: NSColor) {
                guard let first = points.first else { return }
                let line = NSBezierPath()
                line.move(to: first)
                for p in points.dropFirst() { line.line(to: p) }
                line.lineWidth = 6 * unit
                line.lineCapStyle = .round
                line.lineJoinStyle = .round
                color.setStroke()
                line.stroke()
            }
            dark.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 6 * unit, dy: 6 * unit), xRadius: 19 * unit, yRadius: 19 * unit).fill()
            path([point(36, 68), point(25, 68), point(25, 32), point(36, 32)], color: ivory)
            path([point(64, 68), point(75, 68), point(75, 32), point(64, 32)], color: ivory)
            path([point(39, 50), point(59, 50)], color: mint)
            for x in [39.0, 61.0] {
                mint.setFill()
                NSBezierPath(ovalIn: NSRect(x: (x - 5) * unit, y: 45 * unit, width: 10 * unit, height: 10 * unit)).fill()
            }
            return true
        }
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let suffix = scale == 1 ? "" : "@2x"
        try png.write(to: output.appendingPathComponent("icon_\(base)x\(base)\(suffix).png"))
    }
}
