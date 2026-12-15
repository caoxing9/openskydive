import AppKit
import QuartzCore

/// What the person sees while an agent drives: a glowing border around the
/// screen and a cursor of the agent's own with a ripple on each click. It
/// never takes clicks or focus, and screenshots leave it out.
final class Overlay {
    static let shared = Overlay()

    /// One transparent panel per display, each with its border and cursor.
    private struct Layer {
        let panel: NSPanel
        let border: CALayer
        let cursor: CAShapeLayer
    }

    private var layers: [Layer] = []
    private var hide: DispatchWorkItem?
    private var installed = false
    /// While a live session runs the border stays up.
    private var held = false

    func hold(_ on: Bool) {
        DispatchQueue.main.async { [self] in
            held = on
            active()
        }
    }

    func install() {
        guard Thread.isMainThread else {
            DispatchQueue.main.sync { install() }
            return
        }
        build()
        installed = true
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.build() }
    }

    private func build() {
        for layer in layers { layer.panel.orderOut(nil) }
        layers = NSScreen.screens.map(make)
    }

    private func make(_ screen: NSScreen) -> Layer {
        let panel = NSPanel(
            contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.setFrame(screen.frame, display: false)

        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        panel.contentView = view
        let root = view.layer!

        let border = CALayer()
        border.frame = root.bounds
        // No frame around the screen while working: the moving pointer and
        // the capsule say enough (as Skydive does).
        border.borderWidth = 0
        border.borderColor = NSColor.systemPurple.withAlphaComponent(0.85).cgColor
        border.shadowColor = NSColor.systemPurple.cgColor
        border.shadowRadius = 12
        border.shadowOpacity = 0
        border.shadowOffset = .zero
        border.opacity = 0
        root.addSublayer(border)

        let cursor = CAShapeLayer()
        let path = CGMutablePath()
        // An arrow pointer with its tip at (0, 0).
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: 0, y: -22))
        path.addLine(to: CGPoint(x: 6, y: -16))
        path.addLine(to: CGPoint(x: 10, y: -25))
        path.addLine(to: CGPoint(x: 14, y: -23))
        path.addLine(to: CGPoint(x: 10, y: -15))
        path.addLine(to: CGPoint(x: 17, y: -15))
        path.closeSubpath()
        cursor.path = path
        cursor.fillColor = NSColor.systemPurple.cgColor
        cursor.strokeColor = NSColor.white.cgColor
        cursor.lineWidth = 1.5
        cursor.shadowColor = NSColor.black.cgColor
        cursor.shadowOpacity = 0.35
        cursor.shadowRadius = 3
        cursor.shadowOffset = CGSize(width: 0, height: -1)
        cursor.opacity = 0
        root.addSublayer(cursor)

        panel.orderFrontRegardless()
        return Layer(panel: panel, border: border, cursor: cursor)
    }

    /// The panel holding a global top-left point, and the point in its space.
    private func locate(_ point: CGPoint) -> (Layer, CGPoint)? {
        guard let primary = NSScreen.screens.first else { return nil }
        let cocoa = CGPoint(x: point.x, y: primary.frame.maxY - point.y)
        guard let layer = layers.first(where: { $0.panel.frame.contains(cocoa) }) ?? layers.first else { return nil }
        return (layer, CGPoint(x: cocoa.x - layer.panel.frame.minX, y: cocoa.y - layer.panel.frame.minY))
    }

    /// Shows the agent at work; it fades out a little after the last action.
    func active() {
        guard installed else { return }
        DispatchQueue.main.async { [self] in
            hide?.cancel()
            let shown = Screen.bounds
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.2)
            for layer in layers {
                // The border marks the display the agent works on.
                let frame = layer.panel.frame
                let primary = NSScreen.screens.first?.frame.maxY ?? 0
                let global = CGRect(x: frame.minX, y: primary - frame.maxY, width: frame.width, height: frame.height)
                layer.border.opacity = global.intersects(shown) ? 1 : 0
            }
            CATransaction.commit()
            let work = DispatchWorkItem { [weak self] in
                if self?.held == true { return }
                CATransaction.begin()
                CATransaction.setAnimationDuration(0.6)
                for layer in self?.layers ?? [] {
                    layer.border.opacity = 0
                    layer.cursor.opacity = 0
                }
                CATransaction.commit()
            }
            hide = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
        }
    }

    func point(_ point: CGPoint, click: Bool) {
        guard installed else { return }
        DispatchQueue.main.async { [self] in
            guard let (layer, p) = locate(point), let root = layer.panel.contentView?.layer else { return }
            let cursor = layer.cursor
            for other in layers where other.panel !== layer.panel { other.cursor.opacity = 0 }
            CATransaction.begin()
            CATransaction.setAnimationDuration(cursor.opacity == 0 ? 0 : 0.14)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            cursor.position = p
            // The real pointer moves now; the drawn arrow would only double it.
            cursor.opacity = 0
            CATransaction.commit()
            guard click else { return }

            let ripple = CAShapeLayer()
            let r: CGFloat = 18
            ripple.path = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2), transform: nil)
            ripple.position = p
            ripple.fillColor = NSColor.systemPurple.withAlphaComponent(0.25).cgColor
            ripple.strokeColor = NSColor.systemPurple.cgColor
            ripple.lineWidth = 2
            root.insertSublayer(ripple, below: cursor)
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.3
            scale.toValue = 1.6
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            let group = CAAnimationGroup()
            group.animations = [scale, fade]
            group.duration = 0.45
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ripple.opacity = 0
            ripple.add(group, forKey: "ripple")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { ripple.removeFromSuperlayer() }
        }
    }
}

/// Esc takes the controls back: the action underway stops at its next step,
/// and the agent is told the person stepped in.
enum Takeover {
    private static let lock = NSLock()
    private static var flag = false
    private static var pressedAt = Date.distantPast
    private static var monitor: Any?

    static func install() {
        DispatchQueue.main.async {
            monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
                guard event.keyCode == 53 else { return }
                if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == Input.tag { return }
                lock.lock()
                flag = true
                pressedAt = Date()
                lock.unlock()
            }
        }
    }

    static var requested: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    /// The capsule's stop button: stop the current action as Esc would.
    static func trigger() {
        lock.lock()
        flag = true
        pressedAt = Date()
        lock.unlock()
    }

    /// Reports and clears a takeover.
    static func consume() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        // An Esc from long ago (closing a menu before asking) isn't a takeover.
        let was = flag && Date().timeIntervalSince(pressedAt) < 8
        flag = false
        return was
    }
}
