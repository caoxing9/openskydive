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

        // The agent's pointer, after Skydive's: a small grey cloud that turns
        // slowly while it works.
        let cursor = CAShapeLayer()
        let path = CGMutablePath()
        let lobes = 7, radius: CGFloat = 15
        for i in 0...96 {
            let a = CGFloat(i) / 96 * 2 * .pi
            let r = radius * (1 + 0.11 * sin(CGFloat(lobes) * a))
            let q = CGPoint(x: cos(a) * r, y: sin(a) * r)
            if i == 0 { path.move(to: q) } else { path.addLine(to: q) }
        }
        path.closeSubpath()
        cursor.path = path
        cursor.bounds = CGRect(x: -radius * 1.2, y: -radius * 1.2, width: radius * 2.4, height: radius * 2.4)
        cursor.fillColor = NSColor(white: 0.55, alpha: 0.88).cgColor
        cursor.strokeColor = NSColor.white.withAlphaComponent(0.75).cgColor
        cursor.lineWidth = 1.5
        cursor.shadowColor = NSColor.black.cgColor
        cursor.shadowOpacity = 0.3
        cursor.shadowRadius = 4
        cursor.shadowOffset = CGSize(width: 0, height: -1)
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = 2 * CGFloat.pi
        spin.duration = 6
        spin.repeatCount = .infinity
        cursor.add(spin, forKey: "spin")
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
                }
                CATransaction.commit()
            }
            hide = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
        }
    }

    /// Where the agent's own pointer is, in Cocoa screen coordinates; nil while hidden.
    private(set) var cursor: NSPoint?
    private let lock = NSLock()
    private var last: CGPoint?
    private var idle: DispatchWorkItem?
    private var busy = false

    /// The agent's pointer glides to `point` (top-left global coordinates)
    /// and, with `click`, ripples there. Off the main thread it returns once
    /// the pointer has arrived, so the action lands after it.
    func point(_ point: CGPoint, click: Bool) {
        guard installed else { return }
        let own = Input.ownPointer
        lock.lock()
        let from = last ?? Input.location
        last = own ? point : nil
        lock.unlock()
        let distance = hypot(point.x - from.x, point.y - from.y)
        let duration = own && distance > 4 ? min(0.5, 0.2 + Double(distance) / 3000) : 0
        DispatchQueue.main.async { [self] in
            guard let (layer, p) = locate(point), let root = layer.panel.contentView?.layer else { return }
            let pointer = layer.cursor
            for other in layers where other.panel !== layer.panel { other.cursor.opacity = 0 }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if own, pointer.opacity == 0 || locate(from)?.0.panel !== layer.panel {
                // Appears where the person's pointer is, or at the edge of this display.
                if let (start, q) = locate(from), start.panel === layer.panel { pointer.position = q } else { pointer.position = p }
            }
            let start = pointer.position
            pointer.position = p
            pointer.opacity = own ? 1 : 0
            CATransaction.commit()
            if duration > 0 {
                let move = CABasicAnimation(keyPath: "position")
                move.fromValue = NSValue(point: start)
                move.toValue = NSValue(point: p)
                move.duration = duration
                move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                pointer.add(move, forKey: "glide")
            }
            cursor = own ? NSPoint(x: layer.panel.frame.minX + p.x, y: layer.panel.frame.minY + p.y) : nil
            restartIdle()
            guard click else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { self.ripple(at: p, in: root, below: pointer) }
        }
        if duration > 0, !Thread.isMainThread { usleep(useconds_t((duration + 0.03) * 1_000_000)) }
    }

    /// While the agent works its pointer spins faster and breathes; it shows
    /// up where the person's pointer is if it isn't out yet.
    func thinking(_ on: Bool, at spot: CGPoint? = nil) {
        guard installed, Input.ownPointer else { return }
        DispatchQueue.main.async { [self] in
            busy = on
            if !on { restartIdle() }
            for layer in layers {
                let c = layer.cursor
                if on {
                    let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                    spin.fromValue = 0
                    spin.toValue = 2 * CGFloat.pi
                    spin.duration = 1.6
                    spin.repeatCount = .infinity
                    c.add(spin, forKey: "spin")
                    let breathe = CABasicAnimation(keyPath: "transform.scale")
                    breathe.fromValue = 0.88
                    breathe.toValue = 1.1
                    breathe.duration = 0.6
                    breathe.autoreverses = true
                    breathe.repeatCount = .infinity
                    breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    c.add(breathe, forKey: "breathe")
                } else {
                    let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                    spin.fromValue = 0
                    spin.toValue = 2 * CGFloat.pi
                    spin.duration = 6
                    spin.repeatCount = .infinity
                    c.add(spin, forKey: "spin")
                    c.removeAnimation(forKey: "breathe")
                }
            }
            guard on, cursor == nil else { return }
            // Out it comes where asked (under the capsule), else a little off the person's pointer.
            let m = NSEvent.mouseLocation
            guard let primary = NSScreen.screens.first else { return }
            let at = spot ?? CGPoint(x: m.x + 28, y: primary.frame.maxY - m.y + 28)
            guard let (layer, p) = locate(at) else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.cursor.position = p
            CATransaction.commit()
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.25)
            layer.cursor.opacity = 1
            CATransaction.commit()
            cursor = NSPoint(x: layer.panel.frame.minX + p.x, y: layer.panel.frame.minY + p.y)
            lock.lock()
            last = at
            lock.unlock()
            restartIdle()
        }
    }

    /// The real pointer is about to move (a drag): the drawn one steps aside.
    func hideCursor() {
        lock.lock()
        last = nil
        lock.unlock()
        DispatchQueue.main.async { [self] in
            for layer in layers { layer.cursor.opacity = 0 }
            cursor = nil
        }
    }

    /// A few seconds without an action and the agent's pointer fades away;
    /// the next one starts again from the person's.
    private func restartIdle() {
        idle?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.busy else { return }
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.5)
            for layer in self.layers { layer.cursor.opacity = 0 }
            CATransaction.commit()
            self.cursor = nil
            self.lock.lock()
            self.last = nil
            self.lock.unlock()
        }
        idle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    private func ripple(at p: CGPoint, in root: CALayer, below pointer: CALayer) {
        let ripple = CAShapeLayer()
        let r: CGFloat = 18
        ripple.path = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2), transform: nil)
        ripple.position = p
        ripple.fillColor = NSColor.systemPurple.withAlphaComponent(0.25).cgColor
        ripple.strokeColor = NSColor.systemPurple.cgColor
        ripple.lineWidth = 2
        root.insertSublayer(ripple, below: pointer)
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
