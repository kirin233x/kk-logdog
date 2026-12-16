// 用 AppKit 画应用图标并输出 iconset 的各个尺寸：swift scripts/make_icon.swift <out.iconset>
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = s * 0.09
    let rect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * 0.225
    let bg = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    NSGradient(colors: [NSColor(srgbRed: 0.10, green: 0.12, blue: 0.17, alpha: 1),
                        NSColor(srgbRed: 0.16, green: 0.19, blue: 0.27, alpha: 1)])!.draw(in: bg, angle: -90)

    // 日志行
    let colors: [NSColor] = [
        NSColor(srgbRed: 0.52, green: 0.91, blue: 0.62, alpha: 1),
        NSColor(srgbRed: 0.47, green: 0.72, blue: 1.0, alpha: 1),
        NSColor(srgbRed: 1.0, green: 0.83, blue: 0.24, alpha: 1),
        NSColor(srgbRed: 1.0, green: 0.48, blue: 0.45, alpha: 1),
        NSColor(srgbRed: 0.70, green: 0.57, blue: 0.94, alpha: 1),
    ]
    let widths: [CGFloat] = [0.62, 0.45, 0.70, 0.38, 0.55]
    let lineH = rect.height * 0.075
    let left = rect.minX + rect.width * 0.14
    for i in 0..<5 {
        let y = rect.maxY - rect.height * 0.22 - CGFloat(i) * lineH * 1.9
        colors[i].withAlphaComponent(0.95).setFill()
        NSBezierPath(roundedRect: NSRect(x: left, y: y, width: lineH * 1.2, height: lineH), xRadius: lineH / 2, yRadius: lineH / 2).fill()
        NSColor.white.withAlphaComponent(0.28).setFill()
        let w = rect.width * widths[i]
        NSBezierPath(roundedRect: NSRect(x: left + lineH * 1.7, y: y, width: w, height: lineH), xRadius: lineH / 2, yRadius: lineH / 2).fill()
    }
    // 放大镜
    let c = NSPoint(x: rect.maxX - rect.width * 0.30, y: rect.minY + rect.height * 0.30)
    let r = rect.width * 0.15
    let ring = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
    NSColor(srgbRed: 0.10, green: 0.12, blue: 0.17, alpha: 0.85).setFill()
    ring.fill()
    ring.lineWidth = rect.width * 0.045
    NSColor(srgbRed: 0.35, green: 0.78, blue: 1.0, alpha: 1).setStroke()
    ring.stroke()
    let handle = NSBezierPath()
    handle.move(to: NSPoint(x: c.x + r * 0.72, y: c.y - r * 0.72))
    handle.line(to: NSPoint(x: c.x + r * 1.55, y: c.y - r * 1.55))
    handle.lineWidth = rect.width * 0.06
    handle.lineCapStyle = .round
    handle.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
print("icon written to \(out)")
