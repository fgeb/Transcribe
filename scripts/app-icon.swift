// Renders the app icon ("Stretch": a waveform that is pulled wide after the playhead)
// into Transcribe/Assets.xcassets/AppIcon.appiconset at every macOS size.
// Usage: swift scripts/app-icon.swift <path to AppIcon.appiconset>
import AppKit

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "Transcribe/Assets.xcassets/AppIcon.appiconset")

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Draws on a 1024 × 1024 canvas, y pointing down (same coordinates as the design file).
/// The body is Apple's 824 px rounded square with 100 px margin for the shadow.
func drawIcon(_ ctx: CGContext) {
    let background = color(0x141A26)
    let bars = color(0xDCE3EE)
    let accent = color(0xF2A93B)
    let heights: [CGFloat] = [110, 200, 150, 290, 210, 250, 130, 330, 240, 170, 280, 190, 120, 230]

    let body = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                      cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 10), blur: 24, color: color(0x000000, 0.3))
    ctx.addPath(body)
    ctx.setFillColor(background)
    ctx.fillPath()
    ctx.restoreGState()

    func bar(x: CGFloat, width: CGFloat, height: CGFloat, alpha: CGFloat) {
        let h = (height * 0.9).rounded()
        let rect = CGRect(x: x, y: (512 - h / 2).rounded(), width: width, height: h)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: width / 2, cornerHeight: width / 2, transform: nil))
        ctx.setFillColor(bars.copy(alpha: alpha)!)
        ctx.fillPath()
    }
    // Normal speed: dense bars before the playhead.
    var i = 0
    for x in stride(from: CGFloat(214), through: 486, by: 26) {
        bar(x: x, width: 14, height: heights[i % heights.count], alpha: 1)
        i += 1
    }
    // Slowed down: the same shape, twice as wide.
    i = 0
    for x in stride(from: CGFloat(556), through: 800, by: 52) {
        bar(x: x, width: 26, height: heights[i % heights.count], alpha: 0.55)
        i += 1
    }
    // Playhead.
    ctx.setFillColor(accent)
    ctx.addPath(CGPath(roundedRect: CGRect(x: 515, y: 250, width: 12, height: 524),
                       cornerWidth: 6, cornerHeight: 6, transform: nil))
    ctx.fillPath()
    ctx.move(to: CGPoint(x: 493, y: 232))
    ctx.addLine(to: CGPoint(x: 549, y: 232))
    ctx.addLine(to: CGPoint(x: 521, y: 268))
    ctx.closePath()
    ctx.fillPath()
}

func render(pixels: Int, to url: URL) throws {
    guard let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw CocoaError(.fileWriteUnknown) }
    let scale = CGFloat(pixels) / 1024
    ctx.translateBy(x: 0, y: CGFloat(pixels))
    ctx.scaleBy(x: scale, y: -scale)
    drawIcon(ctx)
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try rep.representation(using: .png, properties: [:])!.write(to: url)
}

try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try render(pixels: points * scale, to: outDir.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: outDir.appendingPathComponent("Contents.json"))
print("✓ \(outDir.path)")
