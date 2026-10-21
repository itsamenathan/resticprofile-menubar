import AppKit

enum ResticBrand {
    static let symbol = NSImage(systemSymbolName: "externaldrive.badge.timemachine", accessibilityDescription: nil) == nil
        ? "externaldrive" : "externaldrive.badge.timemachine"

    /// Code-drawn artwork shared by every iconset resolution, in a 1024-point canvas.
    static func drawApplicationIcon() {
        let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 184, yRadius: 184)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.26)
        shadow.shadowBlurRadius = 25
        shadow.shadowOffset = NSSize(width: 0, height: -14)
        shadow.set()
        NSColor(calibratedRed: 0.06, green: 0.15, blue: 0.13, alpha: 1).setFill()
        tile.fill()
        NSGraphicsContext.restoreGraphicsState()

        let gradient = NSGradient(starting: NSColor(calibratedRed: 0.08, green: 0.18, blue: 0.16, alpha: 1),
                                  ending: NSColor(calibratedRed: 0.18, green: 0.32, blue: 0.27, alpha: 1))!
        gradient.draw(in: tile, angle: 90)
        NSColor.white.withAlphaComponent(0.13).setStroke()
        tile.lineWidth = 2
        tile.stroke()

        // A separate image lets the source-in tint affect only the glyph.
        let glyphSize = NSSize(width: 630, height: 510)
        let glyph = NSImage(size: glyphSize, flipped: false) { rect in
            let symbolImage = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!
                .withSymbolConfiguration(.init(pointSize: 500, weight: .regular))!
            let ratio = min(rect.width / symbolImage.size.width, rect.height / symbolImage.size.height)
            let size = NSSize(width: symbolImage.size.width * ratio, height: symbolImage.size.height * ratio)
            symbolImage.draw(in: NSRect(x: (rect.width - size.width) / 2, y: (rect.height - size.height) / 2, width: size.width, height: size.height))
            NSColor(calibratedRed: 0.60, green: 0.92, blue: 0.77, alpha: 1).setFill()
            rect.fill(using: .sourceIn)
            return true
        }
        NSGraphicsContext.saveGraphicsState()
        let glyphShadow = NSShadow()
        glyphShadow.shadowColor = NSColor.black.withAlphaComponent(0.24)
        glyphShadow.shadowBlurRadius = 14
        glyphShadow.shadowOffset = NSSize(width: 0, height: -8)
        glyphShadow.set()
        glyph.draw(in: NSRect(x: 197, y: 257, width: glyphSize.width, height: glyphSize.height))
        NSGraphicsContext.restoreGraphicsState()
    }
}
