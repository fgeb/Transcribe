import AppKit
import SwiftUI

/// Waveform with marks, loop region and playhead. With `isOverview` it shows the whole
/// file plus the currently visible window, which can be dragged.
struct WaveformView: NSViewRepresentable {
    let model: PlayerModel
    var peaks: Peaks?
    var duration: Double
    var position: Double
    var marks: [Int: Double]
    var loopRange: ClosedRange<Double>?
    var viewStart: Double
    var viewDuration: Double
    var isOverview = false

    func makeNSView(context: Context) -> WaveformNSView {
        WaveformNSView()
    }

    func updateNSView(_ view: WaveformNSView, context: Context) {
        view.config = self
        view.needsDisplay = true
    }
}

private enum Palette {
    static let background = CGColor(gray: 0.11, alpha: 1)
    static let wave = CGColor(srgbRed: 0.36, green: 0.68, blue: 1.0, alpha: 1)
    static let waveOverview = CGColor(srgbRed: 0.36, green: 0.68, blue: 1.0, alpha: 0.65)
    static let centerLine = CGColor(gray: 1, alpha: 0.12)
    static let loop = CGColor(srgbRed: 1.0, green: 0.84, blue: 0.2, alpha: 0.17)
    static let mark = CGColor(srgbRed: 1.0, green: 0.62, blue: 0.1, alpha: 1)
    static let playhead = CGColor(srgbRed: 1.0, green: 0.28, blue: 0.28, alpha: 1)
    static let ruler = CGColor(gray: 0.16, alpha: 1)
    static let tick = CGColor(gray: 1, alpha: 0.4)
    static let viewportFill = CGColor(gray: 1, alpha: 0.08)
    static let viewportStroke = CGColor(gray: 1, alpha: 0.6)
}

final class WaveformNSView: NSView {
    var config: WaveformView?

    private enum Drag {
        case none
        case scrub
        case mark(Int)
        case viewport(offset: Double)
    }

    private struct CacheKey: Equatable {
        let peaksID: UUID
        let start: Double
        let duration: Double
        let size: CGSize
        let scale: CGFloat
    }

    private var drag = Drag.none
    private var dragMoved = false
    private var cache: (key: CacheKey, image: CGImage)?

    private let flagSize: CGFloat = 16
    private let rulerHeight: CGFloat = 18

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Geometry

    private var isOverview: Bool { config?.isOverview ?? false }
    private var visibleStart: Double { isOverview ? 0 : (config?.viewStart ?? 0) }
    private var visibleDuration: Double {
        guard let config else { return 1 }
        return max(isOverview ? config.duration : config.viewDuration, 0.001)
    }

    private var waveRect: CGRect {
        if isOverview { return bounds.insetBy(dx: 0, dy: 2) }
        let top = flagSize + 2
        return CGRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top - rulerHeight))
    }

    private func xPosition(_ t: Double) -> CGFloat {
        CGFloat((t - visibleStart) / visibleDuration) * bounds.width
    }

    private func time(atX x: CGFloat) -> Double {
        visibleStart + Double(x / max(bounds.width, 1)) * visibleDuration
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(Palette.background)
        ctx.fill(bounds)
        guard let config, config.duration > 0 else { return }

        if let loop = config.loopRange {
            let x0 = xPosition(loop.lowerBound)
            let x1 = xPosition(loop.upperBound)
            ctx.setFillColor(Palette.loop)
            ctx.fill(CGRect(x: x0, y: 0, width: x1 - x0, height: bounds.height))
        }

        let rect = waveRect
        ctx.setFillColor(Palette.centerLine)
        ctx.fill(CGRect(x: 0, y: rect.midY, width: bounds.width, height: 0.5))
        if let image = waveformImage(in: rect) {
            // The view is flipped; draw the bitmap in unflipped coordinates.
            ctx.saveGState()
            ctx.translateBy(x: 0, y: rect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: CGRect(x: rect.minX, y: 0, width: rect.width, height: rect.height))
            ctx.restoreGState()
        }

        if !isOverview { drawRuler(ctx) }
        drawMarks(ctx, config)

        if isOverview {
            let x0 = xPosition(config.viewStart)
            let x1 = xPosition(config.viewStart + config.viewDuration)
            let viewport = CGRect(x: x0, y: 0.5, width: max(2, x1 - x0), height: bounds.height - 1)
            ctx.setFillColor(Palette.viewportFill)
            ctx.fill(viewport)
            ctx.setStrokeColor(Palette.viewportStroke)
            ctx.stroke(viewport, width: 1)
        }

        let x = xPosition(config.position)
        ctx.setFillColor(Palette.playhead)
        ctx.fill(CGRect(x: x - 0.75, y: 0, width: 1.5, height: bounds.height))
    }

    /// Renders the waveform into a cached bitmap; it only changes when zooming or panning.
    private func waveformImage(in rect: CGRect) -> CGImage? {
        guard let peaks = config?.peaks, !peaks.maxs.isEmpty else { return nil }
        let scale = window?.backingScaleFactor ?? 2
        let key = CacheKey(peaksID: peaks.id, start: visibleStart, duration: visibleDuration, size: rect.size, scale: scale)
        if let cache, cache.key == key { return cache.image }

        let width = Int(rect.width * scale)
        let height = Int(rect.height * scale)
        guard width > 0, height > 0,
              let ctx = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        ctx.setFillColor(isOverview ? Palette.waveOverview : Palette.wave)
        let mid = CGFloat(height) / 2
        let amplitude = CGFloat(height) / 2 * 0.95
        let binsPerSecond = 1 / peaks.secondsPerBin
        let count = peaks.maxs.count
        let secondsPerPixel = visibleDuration / Double(width)
        let start = visibleStart

        peaks.mins.withUnsafeBufferPointer { mins in
            peaks.maxs.withUnsafeBufferPointer { maxs in
                for px in 0..<width {
                    let t0 = start + Double(px) * secondsPerPixel
                    let b0 = max(0, Int((t0 * binsPerSecond).rounded(.down)))
                    if b0 >= count { break }
                    let b1 = min(count, max(b0 + 1, Int(((t0 + secondsPerPixel) * binsPerSecond).rounded(.up))))
                    var lo: Float = 0
                    var hi: Float = 0
                    for b in b0..<b1 {
                        if mins[b] < lo { lo = mins[b] }
                        if maxs[b] > hi { hi = maxs[b] }
                    }
                    let y0 = mid + CGFloat(lo) * amplitude
                    let y1 = mid + CGFloat(hi) * amplitude
                    ctx.fill(CGRect(x: CGFloat(px), y: y0, width: 1, height: max(1, y1 - y0)))
                }
            }
        }

        guard let image = ctx.makeImage() else { return nil }
        cache = (key, image)
        return image
    }

    private func drawRuler(_ ctx: CGContext) {
        let y = bounds.height - rulerHeight
        ctx.setFillColor(Palette.ruler)
        ctx.fill(CGRect(x: 0, y: y, width: bounds.width, height: rulerHeight))

        let steps: [Double] = [0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800]
        let pointsPerSecond = Double(bounds.width) / visibleDuration
        let step = steps.first { $0 * pointsPerSecond >= 80 } ?? 3600
        let decimals = step < 0.1 ? 2 : step < 1 ? 1 : 0
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor(white: 0.75, alpha: 1),
        ]

        ctx.setFillColor(Palette.tick)
        var index = (visibleStart / step).rounded(.down)
        while index * step <= visibleStart + visibleDuration {
            let t = index * step
            let x = xPosition(t)
            ctx.fill(CGRect(x: x, y: y, width: 1, height: 5))
            (formatTime(t, decimals: decimals) as NSString).draw(at: CGPoint(x: x + 3, y: y + 3), withAttributes: attributes)
            index += 1
        }
    }

    private func drawMarks(_ ctx: CGContext, _ config: WaveformView) {
        let labelAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .bold),
            .foregroundColor: NSColor.black,
        ]
        for (slot, t) in config.marks.sorted(by: { $0.value < $1.value }) {
            let x = xPosition(t)
            guard x >= -flagSize, x <= bounds.width else { continue }
            ctx.setFillColor(Palette.mark)
            ctx.fill(CGRect(x: x - 0.5, y: 0, width: 1, height: isOverview ? bounds.height : waveRect.maxY))
            guard !isOverview else { continue }

            let flag = CGRect(x: x, y: 0, width: flagSize, height: flagSize)
            ctx.addPath(CGPath(roundedRect: flag, cornerWidth: 3, cornerHeight: 3, transform: nil))
            ctx.fillPath()
            let label = "\(slot)" as NSString
            let size = label.size(withAttributes: labelAttributes)
            label.draw(
                at: CGPoint(x: flag.midX - size.width / 2, y: flag.midY - size.height / 2),
                withAttributes: labelAttributes)
        }
    }

    // MARK: Mouse

    private func markFlag(at point: CGPoint) -> Int? {
        guard !isOverview, let config, point.y <= flagSize + 2 else { return nil }
        return config.marks
            .filter { _, t in
                let x = xPosition(t)
                return point.x >= x - 3 && point.x <= x + flagSize + 3
            }
            .min { abs(xPosition($0.value) + flagSize / 2 - point.x) < abs(xPosition($1.value) + flagSize / 2 - point.x) }?
            .key
    }

    override func mouseDown(with event: NSEvent) {
        // Take focus away from text fields so number keys reach the mark shortcuts.
        window?.makeFirstResponder(nil)
        guard let model = config?.model, model.duration > 0 else { return }
        let point = convert(event.locationInWindow, from: nil)
        let t = time(atX: point.x)
        dragMoved = false

        if isOverview {
            let viewRange = model.viewStart...(model.viewStart + model.viewDuration)
            if viewRange.contains(t) {
                drag = .viewport(offset: t - model.viewStart)
            } else {
                drag = .viewport(offset: model.viewDuration / 2)
                model.setView(start: t - model.viewDuration / 2, duration: model.viewDuration)
            }
            return
        }
        if let slot = markFlag(at: point) {
            drag = .mark(slot)
            return
        }
        drag = .scrub
        model.scrub(to: t, final: false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let model = config?.model else { return }
        let t = time(atX: convert(event.locationInWindow, from: nil).x)
        switch drag {
        case .scrub:
            model.scrub(to: t, final: false)
        case .mark(let slot):
            dragMoved = true
            model.moveMark(slot, to: t)
        case .viewport(let offset):
            model.setView(start: t - offset, duration: model.viewDuration)
        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let model = config?.model else { return }
        let t = time(atX: convert(event.locationInWindow, from: nil).x)
        switch drag {
        case .scrub:
            model.scrub(to: t, final: true)
        case .mark(let slot) where !dragMoved:
            model.jump(toMark: slot)
        default:
            break
        }
        drag = .none
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let slot = markFlag(at: convert(event.locationInWindow, from: nil)) else { return nil }
        let menu = NSMenu()
        let play = menu.addItem(withTitle: "Play from Mark \(slot)", action: #selector(playFromMarkItem(_:)), keyEquivalent: "")
        play.target = self
        play.tag = slot
        let delete = menu.addItem(withTitle: "Delete Mark \(slot)", action: #selector(deleteMarkItem(_:)), keyEquivalent: "")
        delete.target = self
        delete.tag = slot
        return menu
    }

    @objc private func playFromMarkItem(_ item: NSMenuItem) {
        config?.model.jump(toMark: item.tag)
    }

    @objc private func deleteMarkItem(_ item: NSMenuItem) {
        config?.model.deleteMark(item.tag)
    }

    // MARK: Scroll & zoom

    override func scrollWheel(with event: NSEvent) {
        guard let model = config?.model, model.duration > 0 else { return }
        let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        let dx = event.scrollingDeltaX * multiplier
        let dy = event.scrollingDeltaY * multiplier
        let flags = event.modifierFlags

        if flags.contains(.command) || flags.contains(.option) {
            let anchor = isOverview ? nil : time(atX: convert(event.locationInWindow, from: nil).x)
            model.zoom(by: exp(Double(dy) * 0.01), around: anchor)
            return
        }
        let delta = abs(dx) > abs(dy) ? dx : dy
        let secondsPerPoint = (isOverview ? model.duration : model.viewDuration) / Double(max(bounds.width, 1))
        let direction: Double = isOverview ? 1 : -1
        model.setView(start: model.viewStart + direction * Double(delta) * secondsPerPoint, duration: model.viewDuration)
    }

    override func magnify(with event: NSEvent) {
        guard let model = config?.model else { return }
        let anchor = isOverview ? nil : time(atX: convert(event.locationInWindow, from: nil).x)
        model.zoom(by: 1 + Double(event.magnification), around: anchor)
    }
}

func formatTime(_ seconds: Double, decimals: Int = 2) -> String {
    let t = max(0, seconds)
    let minutes = Int(t) / 60
    let rest = t - Double(minutes * 60)
    let width = decimals > 0 ? 3 + decimals : 2
    return String(format: "%d:%0\(width).\(decimals)f", minutes, rest)
}
