import Cocoa
let dir = CommandLine.arguments[1]
func draw(_ px: Int, _ name: String) {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    let t = NSAffineTransform(); t.scale(by: CGFloat(px) / 1024); t.concat()
    NSColor.black.setFill()
    NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185).fill()
    // An open book: two mirrored pages with a gap for the spine.
    NSColor.white.setFill()
    for side in [CGFloat(-1), 1] {
        func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: 512 + side * x, y: y) }
        let page = NSBezierPath()
        page.move(to: p(18, 330))
        page.curve(to: p(270, 390), controlPoint1: p(85, 385), controlPoint2: p(180, 400))
        page.line(to: p(270, 700))
        page.curve(to: p(18, 640), controlPoint1: p(180, 710), controlPoint2: p(85, 695))
        page.close()
        page.lineJoinStyle = .round
        page.fill()
    }
    NSGraphicsContext.current!.flushGraphics()
    try! r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
}
for s in [16, 32, 128, 256, 512] { draw(s, "icon_\(s)x\(s)"); draw(s * 2, "icon_\(s)x\(s)@2x") }
