import AppKit
import SwiftUI

/// The moving ship, wheel and boxes of `ThinkingLoader` as Core Animation
/// layers. The window server plays the loops, so a working agent costs
/// Portside nothing per frame; the Canvas they replace redrew the Top Notch
/// 24 times a second on the main thread. The shapes and timing match the
/// Canvas drawing, which still draws the paused picture.
struct ThinkingLoaderLayers: NSViewRepresentable {
    let style: ThinkingLoader.Style
    let size: CGSize
    let color: Color
    let frameRate: Double

    func makeNSView(context: Context) -> ThinkingLoaderLayerView { ThinkingLoaderLayerView() }

    func updateNSView(_ view: ThinkingLoaderLayerView, context: Context) {
        view.show(.init(style: style, size: size, color: NSColor(color), frameRate: Float(frameRate)))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ThinkingLoaderLayerView, context: Context) -> CGSize? { size }
}

final class ThinkingLoaderLayerView: NSView {
    struct Content: Equatable {
        let style: ThinkingLoader.Style
        let size: CGSize
        let color: NSColor
        let frameRate: Float
    }

    private var content: Content?
    /// Laid out from the top left, like the Canvas. Internal for tests.
    let root = CALayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        root.isGeometryFlipped = true
        root.masksToBounds = true
        layer?.addSublayer(root)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ next: Content) {
        guard next != content else { return }
        content = next
        rebuild()
    }

    // Leaving a window drops the running animations.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        rebuild()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        rebuild()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        rebuild()
    }

    private func rebuild() {
        // `cgColor` picks a dynamic color's light or dark form right here.
        effectiveAppearance.performAsCurrentDrawingAppearance { build() }
    }

    private func build() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        guard let content, content.size.width >= 4, content.size.height >= 4 else { return }
        root.frame = CGRect(origin: .zero, size: content.size)
        switch content.style {
        case .ship: buildShip(content)
        case .wheel: buildWheel(content)
        case .snakeBoxes: buildBoxes(content)
        case .dots: break
        }
    }

    // MARK: - Shapes

    private func shape(_ path: CGPath, fill: NSColor? = nil, stroke: NSColor? = nil, lineWidth: CGFloat = 0) -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.path = path
        layer.fillColor = fill?.cgColor
        layer.strokeColor = stroke?.cgColor
        layer.lineWidth = lineWidth
        layer.lineCap = .round
        layer.lineJoin = .round
        layer.contentsScale = window?.backingScaleFactor ?? 2
        return layer
    }

    private func buildShip(_ content: Content) {
        let w = content.size.width, h = content.size.height, u = h
        // One wave length longer than the frame, so sliding by one loops.
        let wave = w / 1.5
        let water = CGMutablePath()
        let steps = 64
        for step in 0...steps {
            let x = Double(step) / Double(steps) * (w + wave)
            let point = CGPoint(x: x, y: (0.88 + 0.035 * sin(2 * .pi * x / wave)) * h)
            if step == 0 { water.move(to: point) } else { water.addLine(to: point) }
        }
        let waves = shape(water, stroke: content.color.withAlphaComponent(content.color.alphaComponent * 0.6), lineWidth: max(1, h * 0.07))
        add(to: waves, "transform.translation.x", duration: 2.5, steps: 1) { -wave * $0 / 2.5 }
        root.addSublayer(waves)

        // The boat turns about its middle, about halfway up the sails.
        let boat = CALayer()
        boat.position = CGPoint(x: 0.5 * w, y: 0.82 * h - 0.36 * u)
        let sail = content.color.withAlphaComponent(content.color.alphaComponent * 0.85)
        for (path, color) in [(Self.hull(u), content.color), (Self.jib(u), sail), (Self.mainSail(u), sail)] {
            let part = shape(path, fill: color)
            part.position = CGPoint(x: 0, y: 0.36 * u)
            boat.addSublayer(part)
        }
        add(to: boat, "transform.rotation.z", duration: 6, steps: 36) { -3 * cos(2 * .pi * $0 / 6) * .pi / 180 }
        let rest = boat.position.y
        add(to: boat, "position.y", duration: 3, steps: 24) { rest + 0.016 * (1 - cos(2 * .pi * $0 / 3)) / 2 * h }
        root.addSublayer(boat)
    }

    private static func hull(_ u: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: [CGPoint(x: -0.36 * u, y: -0.13 * u), CGPoint(x: 0.36 * u, y: -0.13 * u),
                                CGPoint(x: 0.24 * u, y: 0.02 * u), CGPoint(x: -0.26 * u, y: 0.02 * u)])
        path.closeSubpath()
        return path
    }

    private static func jib(_ u: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: [CGPoint(x: -0.03 * u, y: -0.78 * u), CGPoint(x: -0.03 * u, y: -0.19 * u), CGPoint(x: -0.33 * u, y: -0.19 * u)])
        path.closeSubpath()
        return path
    }

    private static func mainSail(_ u: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0.03 * u, y: -0.78 * u))
        path.addQuadCurve(to: CGPoint(x: 0.03 * u, y: -0.24 * u), control: CGPoint(x: 0.5 * u, y: -0.56 * u))
        path.closeSubpath()
        return path
    }

    private func buildWheel(_ content: Content) {
        let side = min(content.size.width, content.size.height)
        let r = side / 2, line = max(1, side * 0.09)
        let wheel = CALayer()
        wheel.position = CGPoint(x: content.size.width / 2, y: content.size.height / 2)
        let spokes = CGMutablePath(), solid = CGMutablePath()
        for k in 0..<8 {
            let a = Double(k) * .pi / 4
            spokes.move(to: CGPoint(x: cos(a) * r * 0.18, y: sin(a) * r * 0.18))
            spokes.addLine(to: CGPoint(x: cos(a) * r * 0.86, y: sin(a) * r * 0.86))
            let knob = r * 0.13
            solid.addEllipse(in: CGRect(x: cos(a) * r * 0.86 - knob, y: sin(a) * r * 0.86 - knob, width: knob * 2, height: knob * 2))
        }
        let hub = r * 0.2, rim = r * 0.6
        solid.addEllipse(in: CGRect(x: -hub, y: -hub, width: hub * 2, height: hub * 2))
        wheel.addSublayer(shape(spokes, stroke: content.color, lineWidth: line))
        wheel.addSublayer(shape(solid, fill: content.color))
        wheel.addSublayer(shape(CGPath(ellipseIn: CGRect(x: -rim, y: -rim, width: rim * 2, height: rim * 2), transform: nil),
                                stroke: content.color, lineWidth: line * 1.2))
        add(to: wheel, "transform.rotation.z", duration: 5, steps: 60) { .pi * (1 - cos(.pi * min($0 / 2.25, 1))) / 2 }
        root.addSublayer(wheel)
    }

    private func buildBoxes(_ content: Content) {
        let size = content.size
        let gap = max(1, min(size.width, size.height) * 0.1)
        let cell = min((size.width - gap) / 2, (size.height - gap * 2) / 3)
        guard cell >= 1 else { return }
        let origin = CGPoint(x: (size.width - cell * 2 - gap) / 2, y: (size.height - cell * 3 - gap * 2) / 2)
        let count = ThinkingLoader.snakePath.count
        for (index, place) in ThinkingLoader.snakePath.enumerated() {
            let box = CALayer()
            box.frame = CGRect(x: origin.x + CGFloat(place.0) * (cell + gap), y: origin.y + CGFloat(place.1) * (cell + gap), width: cell, height: cell)
            box.backgroundColor = content.color.cgColor
            // The empty cell walks the loop, one step every 0.11 s.
            let blink = CAKeyframeAnimation(keyPath: "opacity")
            blink.calculationMode = .discrete
            blink.values = (0..<count).map { $0 == index ? 0 : 1 }
            blink.keyTimes = (0...count).map { NSNumber(value: Double($0) / Double(count)) }
            loop(blink, on: box, duration: 0.11 * Double(count))
            root.addSublayer(box)
        }
    }

    // MARK: - Loops

    /// Plays `value` of the time in seconds, sampled `steps` times a loop.
    private func add(to layer: CALayer, _ keyPath: String, duration: Double, steps: Int, value: (Double) -> Double) {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = (0...steps).map { value(duration * Double($0) / Double(steps)) }
        animation.calculationMode = .linear
        loop(animation, on: layer, duration: duration)
    }

    private func loop(_ animation: CAKeyframeAnimation, on layer: CALayer, duration: Double) {
        animation.duration = duration
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        // By the clock, so a rebuilt loader carries on where it was.
        animation.timeOffset = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: duration)
        let rate = content?.frameRate ?? 24
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: min(rate, 10), maximum: rate, preferred: rate)
        layer.add(animation, forKey: animation.keyPath)
    }
}
