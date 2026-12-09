import AppKit

// Draws Tidy's icon into an .iconset folder for iconutil.
let output = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func render(_ pixels: Int) -> Data {
    let size = CGFloat(pixels)
    let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
        let inset = size * 0.1
        let rect = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
        let shape = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)

        NSGraphicsContext.current?.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
        shadow.shadowBlurRadius = size * 0.03
        shadow.shadowOffset = NSSize(width: 0, height: -size * 0.012)
        shadow.set()
        NSColor.black.setFill()
        shape.fill()
        NSGraphicsContext.current?.restoreGraphicsState()

        NSGradient(colors: [
            NSColor(srgbRed: 0.37, green: 0.92, blue: 0.83, alpha: 1),
            NSColor(srgbRed: 0.23, green: 0.51, blue: 0.96, alpha: 1),
            NSColor(srgbRed: 0.42, green: 0.26, blue: 0.85, alpha: 1),
        ])!.draw(in: shape, angle: -55)

        NSGraphicsContext.current?.saveGraphicsState()
        shape.addClip()
        NSGradient(colors: [NSColor.white.withAlphaComponent(0.28), NSColor.white.withAlphaComponent(0)])!
            .draw(in: NSBezierPath(ovalIn: NSRect(x: rect.minX - rect.width * 0.2, y: rect.midY, width: rect.width * 1.1, height: rect.height * 0.9)), angle: -90)
        NSGraphicsContext.current?.restoreGraphicsState()

        let config = NSImage.SymbolConfiguration(pointSize: size * 0.42, weight: .semibold)
            .applying(.init(paletteColors: [.white]))
        if let symbol = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
            let symbolSize = symbol.size
            symbol.draw(in: NSRect(x: (size - symbolSize.width) / 2, y: (size - symbolSize.height) / 2, width: symbolSize.width, height: symbolSize.height))
        }
        return true
    }
    let bitmap = NSBitmapImageRep(cgImage: image.cgImage(forProposedRect: nil, context: nil, hints: nil)!)
    return bitmap.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try render(base).write(to: output.appending(path: "icon_\(base)x\(base).png"))
    try render(base * 2).write(to: output.appending(path: "icon_\(base)x\(base)@2x.png"))
}
