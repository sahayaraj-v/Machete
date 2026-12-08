// Draws Machete's app icon and writes App/Resources/AppIcon.icns (plus a PNG preview in Config/).
//
//   swift scripts/make-icon.swift            (run from the repository root)
//
// The icon is drawn as vectors at every size an .icns holds, so small sizes stay crisp. It follows
// the macOS icon grid: a 1024-point canvas with an 824-point rounded square, inset 100 points.
import AppKit

let canvas: CGFloat = 1024

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

func drawIcon(in ctx: CGContext) {
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)

    // Tile with a soft drop shadow, as macOS draws app icons.
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = .black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = 24
    shadow.shadowOffset = NSSize(width: 0, height: -10)
    shadow.set()
    color(0x151A24).setFill()
    tilePath.fill()
    NSGraphicsContext.restoreGraphicsState()

    // Background: deep slate gradient.
    NSGraphicsContext.saveGraphicsState()
    tilePath.addClip()
    NSGradient(colors: [color(0x2A3344), color(0x10141C)])!.draw(in: tile, angle: -90)

    // Hex dump texture. The first bytes are the Mach-O 64-bit magic, CF FA ED FE.
    let rows = [
        "CF FA ED FE 0C 00 00 01", "00 00 00 00 02 00 00 00", "19 00 00 00 48 00 00 00",
        "5F 5F 54 45 58 54 00 00", "00 00 00 00 01 00 00 00", "00 40 00 00 00 00 00 00",
        "0C 00 00 00 38 00 00 00", "2F 75 73 72 2F 6C 69 62", "1B 00 00 00 18 00 00 00",
        "1D 00 00 00 10 00 00 00", "32 00 00 00 20 00 00 00",
    ]
    let font = NSFont.monospacedSystemFont(ofSize: 42, weight: .semibold)
    for (i, row) in rows.enumerated() {
        let y = 790 - CGFloat(i) * 64
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: color(0x5FD4C4, i == 0 ? 0.55 : 0.16),
        ]
        NSAttributedString(string: row, attributes: attributes).draw(at: CGPoint(x: 178, y: y))
    }

    // Faint highlight along the top edge of the tile.
    NSGradient(colors: [.white.withAlphaComponent(0.10), .white.withAlphaComponent(0)])!
        .draw(in: CGRect(x: tile.minX, y: tile.maxY - 260, width: tile.width, height: 260), angle: -90)

    // The machete, drawn horizontally around the origin, then rotated across the tile.
    ctx.saveGState()
    ctx.translateBy(x: 512, y: 500)
    ctx.rotate(by: .pi / 4.6)
    drawMachete()
    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()

    // Thin inner stroke keeps the edge defined on light and dark backgrounds.
    color(0xFFFFFF, 0.08).setStroke()
    let edge = NSBezierPath(roundedRect: tile.insetBy(dx: 1.5, dy: 1.5), xRadius: 184, yRadius: 184)
    edge.lineWidth = 3
    edge.stroke()
}

func drawMachete() {
    // Blade: straight spine on top, a belly that widens toward the tip, then a swept point.
    let blade = NSBezierPath()
    blade.move(to: CGPoint(x: -150, y: 34))                     // spine at the bolster
    blade.line(to: CGPoint(x: 330, y: 52))                      // spine
    blade.curve(to: CGPoint(x: 420, y: 6),                      // tip
                controlPoint1: CGPoint(x: 385, y: 56), controlPoint2: CGPoint(x: 412, y: 36))
    blade.curve(to: CGPoint(x: 250, y: -92),                    // belly
                controlPoint1: CGPoint(x: 420, y: -48), controlPoint2: CGPoint(x: 340, y: -96))
    blade.curve(to: CGPoint(x: -150, y: -40),                   // edge back to the bolster
                controlPoint1: CGPoint(x: 120, y: -86), controlPoint2: CGPoint(x: -40, y: -46))
    blade.close()

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = .black.withAlphaComponent(0.55)
    shadow.shadowBlurRadius = 30
    shadow.shadowOffset = NSSize(width: 8, height: -16)
    shadow.set()
    color(0xC9D2DC).setFill()
    blade.fill()
    NSGraphicsContext.restoreGraphicsState()

    // Steel: bright along the spine, darker toward the edge.
    NSGradient(colors: [color(0xF4F7FA), color(0xC3CCD6), color(0x8C98A6)])!.draw(in: blade, angle: -90)

    // Ground bevel along the cutting edge.
    NSGraphicsContext.saveGraphicsState()
    blade.addClip()
    let bevel = NSBezierPath()
    bevel.move(to: CGPoint(x: -150, y: -14))
    bevel.curve(to: CGPoint(x: 250, y: -56),
                controlPoint1: CGPoint(x: -40, y: -20), controlPoint2: CGPoint(x: 120, y: -50))
    bevel.curve(to: CGPoint(x: 405, y: 0),
                controlPoint1: CGPoint(x: 330, y: -60), controlPoint2: CGPoint(x: 395, y: -30))
    bevel.line(to: CGPoint(x: 440, y: -120))
    bevel.line(to: CGPoint(x: -160, y: -120))
    bevel.close()
    NSGradient(colors: [color(0xE6ECF2), color(0x7D8996)])!.draw(in: bevel, angle: -90)
    // Glint on the spine.
    color(0xFFFFFF, 0.85).setFill()
    NSBezierPath(rect: CGRect(x: -150, y: 26, width: 470, height: 7)).fill()
    NSGraphicsContext.restoreGraphicsState()

    color(0x5A6573, 0.9).setStroke()
    blade.lineWidth = 3
    blade.stroke()

    // Bolster.
    let bolster = NSBezierPath(roundedRect: CGRect(x: -178, y: -52, width: 36, height: 98),
                               xRadius: 10, yRadius: 10)
    NSGradient(colors: [color(0x9AA4AF), color(0x4A525C)])!.draw(in: bolster, angle: -90)

    // Handle: orange grip, the classic machete colour, with a darker pommel.
    let handle = NSBezierPath()
    handle.move(to: CGPoint(x: -176, y: 40))
    handle.line(to: CGPoint(x: -420, y: 44))
    handle.curve(to: CGPoint(x: -440, y: -48),
                 controlPoint1: CGPoint(x: -462, y: 40), controlPoint2: CGPoint(x: -466, y: -40))
    handle.line(to: CGPoint(x: -176, y: -46))
    handle.close()
    NSGradient(colors: [color(0xFFA24A), color(0xF26B1D), color(0xB8470C)])!.draw(in: handle, angle: -90)

    NSGraphicsContext.saveGraphicsState()
    handle.addClip()
    // Grip grooves.
    color(0x7A2E05, 0.35).setFill()
    for x in stride(from: CGFloat(-390), through: -230, by: 40) {
        NSBezierPath(roundedRect: CGRect(x: x, y: -60, width: 10, height: 120), xRadius: 5, yRadius: 5).fill()
    }
    NSGraphicsContext.restoreGraphicsState()

    // Rivets.
    for x: CGFloat in [-360, -250] {
        let rivet = NSBezierPath(ovalIn: CGRect(x: x - 15, y: -15, width: 30, height: 30))
        NSGradient(colors: [color(0xF2F4F6), color(0x8E98A3)])!.draw(in: rivet, angle: -60)
        color(0x4A525C, 0.8).setStroke()
        rivet.lineWidth = 2
        rivet.stroke()
    }
}

func png(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let ctx = context.cgContext
    ctx.scaleBy(x: CGFloat(pixels) / canvas, y: CGFloat(pixels) / canvas)
    drawIcon(in: ctx)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let root = URL(fileURLWithPath: fm.currentDirectoryPath)
let resources = root.appendingPathComponent("App/Resources")
let iconset = fm.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
try fm.createDirectory(at: resources, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: iconset) }

for points in [16, 32, 128, 256, 512] {
    try png(pixels: points).write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try png(pixels: points * 2).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
try png(pixels: 1024).write(to: root.appendingPathComponent("Config/AppIcon.png")) // preview for the README

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
print("Wrote App/Resources/AppIcon.icns and Config/AppIcon.png")
