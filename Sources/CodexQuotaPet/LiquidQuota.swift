import SwiftUI
import CodexQuotaPetCore

extension AuroraStyle {
    static func quotaTint(_ window: QuotaWindow?, weekly: Bool, stale: Bool, dark: Bool) -> Color {
        guard let percent = window?.remainingPercent, !stale else { return .gray }
        if percent < 10 { return dark ? Color(red: 1, green: 0.47, blue: 0.5) : Color(red: 0.76, green: 0.08, blue: 0.16) }
        if percent < 20 { return dark ? .orange : Color(red: 0.75, green: 0.33, blue: 0) }
        return dark && weekly ? week : accent
    }
}

extension Notification.Name {
    static let quotaPetDragMoved = Notification.Name("CodexQuotaPet.dragMoved")
}

struct LiquidQuota: NSViewRepresentable {
    let fraction: CGFloat
    let alertTint: Color?
    @Environment(\.colorScheme) private var scheme
    let dragging: Bool
    let visible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    func makeNSView(context: Context) -> WaterView { WaterView(frame: .zero) }

    func updateNSView(_ view: WaterView, context: Context) {
        view.configure(fraction: fraction, tint: alertTint, dark: scheme == .dark,
                       dragging: dragging, enabled: visible && !reduced)
    }
}

final class WaterView: NSView {
    private let container = CALayer()
    private let rear = CAShapeLayer()
    private let front = CAShapeLayer()
    private let rim = CAShapeLayer()
    private let liquid = CALayer()
    private let depth = CAGradientLayer()
    private let glow = CAGradientLayer()
    private var fraction: CGFloat = 0
    private var enabled = false
    private var dragSample: (point: CGPoint, time: CFTimeInterval)?
    private var motionEnabled = false
    private var period: CGFloat = 0
    private var lastSize = CGSize.zero
    private var crest: CGPath?
    private var fill: CGPath?
    private var amplitude: CGFloat = -1
    private var previousTint: Color?
    private var previousDark: Bool?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: CGRect) {
        super.init(frame: frame)
        ripple.keyTimes = [0, 0.06, 1]
        ripple.duration = 1.5
        ripple.timingFunctions = [CAMediaTimingFunction(name: .easeOut),
                          CAMediaTimingFunction(name: .easeInEaseOut)]
        drift.duration = 1.5
        wantsLayer = true
        layer?.addSublayer(container)
        container.masksToBounds = true
        container.addSublayer(rear)
        container.addSublayer(liquid)
        liquid.mask = front
        liquid.addSublayer(depth)
        liquid.addSublayer(glow)
        container.addSublayer(rim)
        front.fillColor = NSColor.black.cgColor
        rim.fillColor = nil
        rim.lineWidth = 0.85
        glow.type = .radial
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 0.5)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshMotion),
            name: .NSProcessInfoPowerStateDidChange, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: window)
        NotificationCenter.default.removeObserver(self, name: .quotaPetDragMoved, object: window)
        dragSample = nil
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(refreshMotion),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(dragMoved),
                name: .quotaPetDragMoved, object: window)
        }
        refreshMotion()
    }

    override func layout() {
        super.layout()
        if lastSize != bounds.size { updateGeometry(animated: false) }
    }

    func configure(fraction: CGFloat, tint: Color?, dark: Bool, dragging: Bool, enabled: Bool) {
        let changed = self.fraction != fraction
        let animate = enabled && self.enabled && previousDark != nil && lastSize != .zero
        self.fraction = fraction
        self.enabled = enabled
        if dragging, dragSample == nil {
            dragSample = (NSEvent.mouseLocation, CACurrentMediaTime())
        } else if !dragging {
            // Keep the last impulse running through release and gesture cancellation.
            dragSample = nil
        }
        if previousDark != dark || previousTint != tint {
            previousDark = dark
            previousTint = tint
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
                let foam = NSColor(tint ?? AuroraStyle.foam)
                rear.fillColor = foam.withAlphaComponent(dark ? 0.34 : 0.6).cgColor
                depth.colors = [foam.withAlphaComponent(0.68).cgColor,
                                NSColor(tint ?? AuroraStyle.depth).withAlphaComponent(0.92).cgColor]
                let highlight = NSColor(tint ?? AuroraStyle.highlight)
                glow.colors = [highlight.withAlphaComponent(0.86).cgColor, highlight.withAlphaComponent(0).cgColor]
                container.opacity = dark ? 0.45 : 0.93
            }
            CATransaction.commit()
        }
        if changed || lastSize != bounds.size { updateGeometry(animated: animate) }
        else { refreshMotion() }
    }

    private func updateGeometry(animated: Bool) {
        let w = bounds.width, h = bounds.height
        guard w > 0, h > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let resized = lastSize != bounds.size
        lastSize = bounds.size
        container.frame = bounds
        container.cornerRadius = min(w, h) / 2
        liquid.frame = container.bounds
        depth.frame = liquid.bounds
        depth.startPoint = CGPoint(x: 0.4, y: 1 - fraction)
        depth.endPoint = CGPoint(x: 1, y: 1)
        glow.bounds = CGRect(x: 0, y: 0, width: 66, height: 66)
        glow.position = CGPoint(x: w * 0.22, y: h * 0.86)
        let amp = min(1, min(fraction, 1 - fraction) * 12) * 1.8
        period = w * 2 / 3
        // An extra wavelength on either side permits seamless translation in both directions.
        if resized || amplitude != amp {
            amplitude = amp
            // Equal vertex counts let Core Animation interpolate back to a flat surface.
            func paths(_ height: CGFloat) -> (CGPath, CGPath) {
                let path = CGMutablePath()
                for i in -48...84 {
                    let p = CGPoint(x: CGFloat(i) * period / 32, y: height * sin(CGFloat(i) * .pi / 16))
                    if i == -48 { path.move(to: p) } else { path.addLine(to: p) }
                }
                let edge = path.copy()!
                path.addLine(to: CGPoint(x: w * 2, y: h + 12))
                path.addLine(to: CGPoint(x: -w * 1.5, y: h + 12))
                path.closeSubpath()
                return (edge, path)
            }
            (crest, fill) = paths(amp)
            let flat = paths(0)
            rim.path = flat.0
            front.path = flat.1
            rear.path = flat.1
            for wave in [front, rear, rim] { wave.removeAnimation(forKey: "ripple") }
        }
        rim.strokeColor = NSColor.white.withAlphaComponent(0.95 * min(1, amp / 1.8)).cgColor
        for wave in [front, rear, rim] {
            let oldY = wave.presentation()?.position.y ?? wave.position.y
            wave.position = CGPoint(x: wave === rear ? period * 0.18 : 0, y: h * (1 - fraction))
            if resized { wave.removeAnimation(forKey: "drift") }
            if animated && !resized {
                let move = CABasicAnimation(keyPath: "position.y")
                move.fromValue = oldY
                move.toValue = wave.position.y
                move.duration = 0.8
                move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                wave.add(move, forKey: "level")
            }
        }
        refreshMotion()
    }

    // CALayer copies animations on add. Reuse the templates across impulses.
    private let ripple = CAKeyframeAnimation(keyPath: "path")
    private let drift = CABasicAnimation(keyPath: "position.x")
    private let tiltAnimation = WaterView.spring("transform.rotation.z")
    private let liftAnimation = WaterView.spring("transform.translation.y")

    private static func spring(_ path: String) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: path)
        animation.keyTimes = [0, 0.04, 0.21, 0.38, 0.55, 0.72, 0.88, 1]
        animation.timingFunctions = [CAMediaTimingFunction(name: .easeOut)]
            + Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 6)
        animation.duration = 1.5
        return animation
    }

    // Leave enough time between impulses for the first peak to become visible.
    @objc private func dragMoved() {
        guard motionEnabled else { return }
        let point = NSEvent.mouseLocation
        let now = CACurrentMediaTime()
        guard let previous = dragSample else {
            dragSample = (point, now)
            return
        }
        let elapsed = now - previous.time
        let dx = point.x - previous.point.x
        let dy = point.y - previous.point.y
        guard elapsed >= 0.065, dx != 0 || dy != 0 else { return }
        dragSample = (point, now)
        let dt = min(elapsed, 0.1)
        let tilt = 0.40 * tanh(dx / (dt * 440))
        let lift = 3.5 * tanh(dy / (dt * 420))
        rebound(container, key: "tilt", animation: tiltAnimation, presentation: container.presentation(), target: tilt)
        for wave in [front, rear, rim] {
            let presentation = wave.presentation()
            if let rest = wave.path, let peak = (wave === rim ? crest : fill) {
                ripple.values = [presentation?.path ?? rest, peak, rest]
                wave.add(ripple, forKey: "ripple")
                let offset = (presentation?.position.x ?? wave.position.x) - wave.position.x
                let x = wave.position.x + offset.truncatingRemainder(dividingBy: period)
                drift.fromValue = x
                drift.toValue = x + (wave === rear ? period : -period) / 4
                wave.add(drift, forKey: "drift")
            }
            rebound(wave, key: "lift", animation: liftAnimation, presentation: presentation, target: lift)
        }
    }

    private func rebound(_ layer: CALayer, key: String, animation: CAKeyframeAnimation,
                         presentation: CALayer?, target: CGFloat) {
        guard let path = animation.keyPath else { return }
        let current = (presentation?.value(forKeyPath: path) as? NSNumber)?.doubleValue ?? 0
        animation.values = [current, target, -target * 0.68, target * 0.44, -target * 0.26, target * 0.13, -target * 0.05, 0]
        layer.add(animation, forKey: key)
    }

    @objc private func refreshMotion() {
        let running = enabled && period > 0 && fraction > 0 && fraction < 1
            && window?.occlusionState.contains(.visible) == true && !ProcessInfo.processInfo.isLowPowerModeEnabled
        motionEnabled = running
        guard !running else { return }
        container.removeAnimation(forKey: "tilt")
        for wave in [front, rear, rim] {
            for key in ["lift", "ripple", "drift"] { wave.removeAnimation(forKey: key) }
            if !enabled { wave.removeAnimation(forKey: "level") }
        }
    }
}
