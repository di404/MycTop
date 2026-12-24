// 重新生成图标：swift Support/make-icon.swift Support/AppIcon.icns
import AppKit

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let scale = NSAffineTransform()
    scale.scale(by: CGFloat(px) / 1024)
    scale.concat()
    func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }

    let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: color(0.17, 0.24, 0.27), ending: color(0.07, 0.10, 0.12))!.draw(in: plate, angle: -90)

    // Four meters, one of them running hot.
    let levels: [(Double, NSColor)] = [(0.42, color(0.36, 0.78, 0.80)), (0.64, color(0.36, 0.78, 0.80)),
                                       (0.90, color(1.0, 0.70, 0.28)), (0.52, color(0.36, 0.78, 0.80))]
    for (i, (level, tint)) in levels.enumerated() {
        let track = NSRect(x: 249 + Double(i) * 142, y: 272, width: 100, height: 480)
        let shape = NSBezierPath(roundedRect: track, xRadius: 28, yRadius: 28)
        color(1, 1, 1, 0.10).setFill()
        shape.fill()
        tint.setFill()
        NSBezierPath(roundedRect: NSRect(x: track.minX, y: track.minY, width: track.width, height: track.height * level),
                     xRadius: 28, yRadius: 28).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("MycTop-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let tool = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"),
                           arguments: ["-c", "icns", set.path, "-o", CommandLine.arguments[1]])
tool.waitUntilExit()
try FileManager.default.removeItem(at: set)
exit(tool.terminationStatus)
