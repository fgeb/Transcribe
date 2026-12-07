// Renders the background of the installer window: an arrow from the app to Applications.
// Usage: swift dmg-background.swift <output.png> <scale>
import AppKit

let args = CommandLine.arguments
let output = URL(fileURLWithPath: args[1])
let scale = CGFloat(Double(args[2]) ?? 1)
let size = NSSize(width: 600, height: 400)

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = size
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// AppKit's origin is bottom left; Finder icon positions are measured from the top left.
NSColor(calibratedWhite: 0.97, alpha: 1).setFill()
NSRect(origin: .zero, size: size).fill()

// Arrow between the icons (icons sit at y = 190 from the top, x = 150 and 450).
let arrowY = size.height - 190
NSColor(calibratedWhite: 0.55, alpha: 1).setStroke()
NSColor(calibratedWhite: 0.55, alpha: 1).setFill()
let shaft = NSBezierPath()
shaft.lineWidth = 6
shaft.lineCapStyle = .round
shaft.move(to: NSPoint(x: 245, y: arrowY))
shaft.line(to: NSPoint(x: 335, y: arrowY))
shaft.stroke()
let head = NSBezierPath()
head.move(to: NSPoint(x: 360, y: arrowY))
head.line(to: NSPoint(x: 332, y: arrowY + 17))
head.line(to: NSPoint(x: 332, y: arrowY - 17))
head.close()
head.fill()

func draw(_ text: String, y: CGFloat, size fontSize: CGFloat, weight: NSFont.Weight, gray: CGFloat) {
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: fontSize, weight: weight),
        .foregroundColor: NSColor(calibratedWhite: gray, alpha: 1),
        .paragraphStyle: style,
    ]
    NSString(string: text).draw(in: NSRect(x: 20, y: size.height - y - fontSize * 1.5, width: size.width - 40, height: fontSize * 1.5),
                                withAttributes: attributes)
}

draw("Drag Transcribe into the Applications folder", y: 40, size: 18, weight: .semibold, gray: 0.2)
draw("First launch: if macOS blocks the app, open System Settings › Privacy & Security", y: 318, size: 12, weight: .regular, gray: 0.4)
draw("and click „Open Anyway“ next to the message about Transcribe.", y: 336, size: 12, weight: .regular, gray: 0.4)

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: output)
