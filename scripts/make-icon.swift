// Draws Huddle's app icon: three people on a warm blue tile. Usage: swift make-icon.swift <out.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func render(_ size: CGFloat) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = size * 0.09
    let rect = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    NSGraphicsContext.current?.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
    shadow.shadowBlurRadius = size * 0.03
    shadow.shadowOffset = NSSize(width: 0, height: -size * 0.012)
    shadow.set()
    NSColor.black.setFill()
    path.fill()
    NSGraphicsContext.current?.restoreGraphicsState()
    NSGradient(colors: [NSColor(red: 0.13, green: 0.55, blue: 1.0, alpha: 1), NSColor(red: 0.05, green: 0.30, blue: 0.78, alpha: 1)])!
        .draw(in: path, angle: -90)
    // Speech bubble behind the people.
    let bubble = NSBezierPath(roundedRect: NSRect(x: rect.minX + rect.width * 0.16, y: rect.minY + rect.height * 0.40,
                                                  width: rect.width * 0.68, height: rect.height * 0.42),
                              xRadius: rect.width * 0.2, yRadius: rect.width * 0.2)
    NSColor.white.withAlphaComponent(0.16).setFill()
    bubble.fill()
    if let symbol = NSImage(systemSymbolName: "person.3.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: size * 0.34, weight: .semibold)) {
        let tinted = NSImage(size: symbol.size, flipped: false) { r in
            symbol.draw(in: r)
            NSColor.white.set()
            r.fill(using: .sourceAtop)
            return true
        }
        let w = rect.width * 0.62
        let h = w * symbol.size.height / symbol.size.width
        tinted.draw(in: NSRect(x: rect.midX - w / 2, y: rect.minY + rect.height * 0.20, width: w, height: h))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = CGFloat(base * scale)
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try render(px).write(to: out.appendingPathComponent(name))
    }
}
