// Draws the app icon (a synth panel with an LCD "X50" over a keyboard) and builds AppIcon.icns with iconutil.
// usage: swift make-icon.swift <output dir>      (needs macOS: AppKit + iconutil)
import AppKit

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: 1024, height: 1024)                       // draw in a 1024 design space, scaled to px
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    let g = ctx.cgContext
    g.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)

    func rgb(_ hex: Int, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
    }
    func gradient(_ c: [NSColor], _ r: NSRect, angle: CGFloat = -90) { NSGradient(colors: c)!.draw(in: r, angle: angle) }

    // body
    let body = NSRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
    g.saveGState()
    let shadow = NSShadow(); shadow.shadowColor = NSColor.black.withAlphaComponent(0.45); shadow.shadowBlurRadius = 28; shadow.shadowOffset = NSSize(width: 0, height: -14)
    shadow.set(); rgb(0x1b1e26).setFill(); shape.fill()
    g.restoreGState()
    g.saveGState()
    shape.addClip()
    gradient([rgb(0x353a48), rgb(0x161921)], body)

    // control panel: LCD
    let lcd = NSRect(x: 168, y: 560, width: 420, height: 230)
    let lcdPath = NSBezierPath(roundedRect: lcd, xRadius: 34, yRadius: 34)
    rgb(0x07100d).setFill(); lcdPath.fill()
    gradient([rgb(0x0e2a21), rgb(0x061410)], lcd.insetBy(dx: 8, dy: 8))
    rgb(0x000000, 0.6).setStroke(); lcdPath.lineWidth = 6; lcdPath.stroke()
    let para = NSMutableParagraphStyle(); para.alignment = .center
    let glow = NSShadow(); glow.shadowColor = rgb(0x3dffb0, 0.9); glow.shadowBlurRadius = 22
    let font = NSFont.monospacedSystemFont(ofSize: 190, weight: .heavy)
    NSAttributedString(string: "X50", attributes: [.font: font, .foregroundColor: rgb(0x58ffc2), .paragraphStyle: para, .shadow: glow])
        .draw(in: NSRect(x: lcd.minX, y: lcd.minY + 8, width: lcd.width, height: 220))

    // knobs and a slider
    for (i, x) in [650.0, 748.0, 846.0].enumerated() {
        let k = NSRect(x: x - 34, y: 700, width: 68, height: 68)
        gradient([rgb(0x9aa0ae), rgb(0x3d4250)], k, angle: -60); let kp = NSBezierPath(ovalIn: k)
        g.saveGState(); kp.addClip(); gradient([rgb(0xc9ced9), rgb(0x4a4f5e)], k, angle: -60); g.restoreGState()
        rgb(0x0e1015).setStroke(); kp.lineWidth = 5; kp.stroke()
        let a = CGFloat([0.6, -0.4, 1.1][i])
        let c = NSPoint(x: k.midX, y: k.midY)
        let tick = NSBezierPath(); tick.move(to: c); tick.line(to: NSPoint(x: c.x + 28 * sin(a), y: c.y + 28 * cos(a)))
        rgb(0xff5a3c).setStroke(); tick.lineWidth = 8; tick.lineCapStyle = .round; tick.stroke()
    }
    for (i, x) in [650.0, 748.0, 846.0].enumerated() {
        let trackR = NSRect(x: x - 5, y: 590, width: 10, height: 70)
        rgb(0x0b0d12).setFill(); NSBezierPath(roundedRect: trackR, xRadius: 5, yRadius: 5).fill()
        let capY = 596 + CGFloat([36.0, 8.0, 50.0][i])
        let cap = NSRect(x: x - 20, y: capY, width: 40, height: 22)
        gradient([rgb(0xe9ecf2), rgb(0x8d93a2)], cap); rgb(0x0e1015).setStroke()
        let cp = NSBezierPath(roundedRect: cap, xRadius: 5, yRadius: 5); cp.lineWidth = 3; cp.stroke()
    }

    // accent strip
    rgb(0xe8452c).setFill(); NSRect(x: 100, y: 520, width: 824, height: 16).fill()
    rgb(0x000000, 0.35).setFill(); NSRect(x: 100, y: 504, width: 824, height: 16).fill()

    // keyboard
    let kb = NSRect(x: 100, y: 100, width: 824, height: 404)
    rgb(0x0b0c10).setFill(); kb.fill()
    let n = 7, gap: CGFloat = 6
    let kw = (kb.width - 2 * 36 - gap * CGFloat(n - 1)) / CGFloat(n)
    let x0 = kb.minX + 36
    for i in 0..<n {
        let r = NSRect(x: x0 + CGFloat(i) * (kw + gap), y: kb.minY - 20, width: kw, height: kb.height - 8 + 20)
        let p = NSBezierPath(roundedRect: r, xRadius: 16, yRadius: 16)
        g.saveGState(); p.addClip(); gradient([rgb(0xffffff), rgb(0xd7dbe4)], r); g.restoreGState()
    }
    for after in [0, 1, 3, 4, 5] {
        let cx = x0 + CGFloat(after + 1) * (kw + gap) - gap / 2
        let r = NSRect(x: cx - kw * 0.32, y: kb.minY + 150, width: kw * 0.64, height: 262)
        let p = NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12)
        g.saveGState(); p.addClip(); gradient([rgb(0x2a2d36), rgb(0x050608)], r); g.restoreGState()
        rgb(0xffffff, 0.12).setFill(); NSBezierPath(roundedRect: NSRect(x: r.minX + 8, y: r.minY + 40, width: 8, height: r.height - 70), xRadius: 4, yRadius: 4).fill()
    }

    // soft top gloss
    gradient([NSColor.white.withAlphaComponent(0.10), NSColor.white.withAlphaComponent(0)], NSRect(x: 100, y: 640, width: 824, height: 284))
    g.restoreGState()
    rgb(0xffffff, 0.14).setStroke(); shape.lineWidth = 3; shape.stroke()

    NSGraphicsContext.current = nil
    return rep.representation(using: .png, properties: [:])!
}

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let set = out + "/AppIcon.iconset"
try? FileManager.default.removeItem(atPath: set)
try FileManager.default.createDirectory(atPath: set, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try render(px).write(to: URL(fileURLWithPath: "\(set)/icon_\(name).png"))
}
try render(1024).write(to: URL(fileURLWithPath: out + "/AppIcon-preview.png"))
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set, "-o", out + "/AppIcon.icns"]
try p.run(); p.waitUntilExit()
try? FileManager.default.removeItem(atPath: set)
print(p.terminationStatus == 0 ? "wrote \(out)/AppIcon.icns" : "iconutil failed")
