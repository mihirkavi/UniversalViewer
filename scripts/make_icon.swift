// swift scripts/make_icon.swift OUT.iconset  then  iconutil -c icns OUT.iconset -o App/AppIcon.icns
import AppKit
let out = CommandLine.arguments.last!
try! FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func color(_ hex: Int) -> NSColor { NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1) }
func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform(); t.scale(by: CGFloat(px) / 1024); t.concat()
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: color(0x2F6BFF), ending: color(0x0B2A8F))!.draw(in: tile, angle: -90)
    // Three sheets, fanned: many kinds of file, one viewer.
    for (angle, shade) in [(14.0, 0.35), (0.0, 0.6), (-14.0, 1.0)] {
        NSGraphicsContext.saveGraphicsState()
        let r = NSAffineTransform(); r.translateX(by: 512, yBy: 380); r.rotate(byDegrees: angle); r.translateX(by: -512, yBy: -380); r.concat()
        NSColor.white.withAlphaComponent(shade).setFill()
        NSBezierPath(roundedRect: NSRect(x: 352, y: 300, width: 320, height: 430), xRadius: 40, yRadius: 40).fill()
        if shade == 1 {
            color(0x2F6BFF).setStroke()
            let ring = NSBezierPath(ovalIn: NSRect(x: 432, y: 455, width: 160, height: 160)); ring.lineWidth = 36; ring.stroke()
            color(0x2F6BFF).setFill(); NSBezierPath(ovalIn: NSRect(x: 484, y: 507, width: 56, height: 56)).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
    }
    return rep.representation(using: .png, properties: [:])!
}
for size in [16, 32, 128, 256, 512] { for scale in [1, 2] {
    try! draw(size * scale).write(to: URL(fileURLWithPath: "\(out)/icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png")) } }
