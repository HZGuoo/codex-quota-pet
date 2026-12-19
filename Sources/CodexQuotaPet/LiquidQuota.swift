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
    private var dragging = false
    private var period: CGFloat = 0
    private var lastSize = CGSize.zero
    private var amplitude: CGFloat = -1
    private var previousTint: Color?
    private var previousDark: Bool?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: CGRect) {
        super.init(frame: frame)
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
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(refreshMotion),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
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
        self.dragging = dragging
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
            let path = CGMutablePath()
            for i in -48...84 {
                let x = CGFloat(i) * period / 32
                let p = CGPoint(x: x, y: amp * sin(CGFloat(i) * .pi / 16))
                if i == -48 { path.move(to: p) } else { path.addLine(to: p) }
            }
            rim.path = path.copy()
            path.addLine(to: CGPoint(x: w * 2, y: h + 12))
            path.addLine(to: CGPoint(x: -w * 1.5, y: h + 12))
            path.closeSubpath()
            front.path = path
            rear.path = path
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

    @objc private func refreshMotion() {
        let running = enabled && period > 0 && fraction > 0 && fraction < 1
            && window?.occlusionState.contains(.visible) == true && !ProcessInfo.processInfo.isLowPowerModeEnabled
        for wave in [front, rear, rim] {
            guard running else {
                wave.removeAnimation(forKey: "drift")
                wave.removeAnimation(forKey: "tilt")
                if !enabled { wave.removeAnimation(forKey: "level") }
                continue
            }
            if wave.animation(forKey: "drift") == nil {
                let drift = CABasicAnimation(keyPath: "transform.translation.x")
                drift.fromValue = 0
                drift.toValue = wave === rear ? period : -period
                drift.duration = 6
                drift.repeatCount = .infinity
                wave.add(drift, forKey: "drift")
            }
            if dragging && wave.animation(forKey: "tilt") == nil {
                let tilt = CAKeyframeAnimation(keyPath: "transform.rotation.z")
                tilt.values = [0, 0.065, 0, -0.065, 0]
                tilt.duration = 0.75
                tilt.repeatCount = .infinity
                wave.add(tilt, forKey: "tilt")
            } else if !dragging { wave.removeAnimation(forKey: "tilt") }
        }
        if !running { glow.removeAnimation(forKey: "light") }
        else if glow.animation(forKey: "light") == nil {
            let light = CABasicAnimation(keyPath: "transform.translation.x")
            light.fromValue = -6
            light.toValue = 6
            light.autoreverses = true
            light.duration = 3
            light.repeatCount = .infinity
            light.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            glow.add(light, forKey: "light")
        }
    }
}
