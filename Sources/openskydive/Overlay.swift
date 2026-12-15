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
        let cursor: CALayer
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

        let cursor = Overlay.pointer()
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
        // Slow enough to follow by eye.
        let duration = own && distance > 4 ? min(0.7, 0.3 + Double(distance) / 2500) : 0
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
            if own { Overlay.show(arrow: true, on: pointer) }
            guard click else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
                self.ripple(at: p, in: root, below: pointer)
                Overlay.press(pointer)
            }
        }
        if duration > 0, !Thread.isMainThread { usleep(useconds_t((duration + 0.03) * 1_000_000)) }
    }

    /// The agent's pointer and its loading mark in one: a small orb, a white
    /// core in a ring of the icon's purple running into blue and pink. The
    /// ring turns slowly; while the agent thinks or works it spins and the
    /// core breathes. Centred on (0, 0), where it clicks.
    static func pointer() -> CALayer {
        let root = CALayer()
        root.bounds = .zero
        let orb = CALayer()
        orb.name = "orb"
        root.addSublayer(orb)
        let size: CGFloat = 22, line: CGFloat = 3.5
        let box = CGRect(x: -size / 2, y: -size / 2, width: size, height: size)

        // A soft halo of the same colours.
        let halo = CALayer()
        halo.frame = box
        halo.cornerRadius = size / 2
        halo.backgroundColor = NSColor.white.withAlphaComponent(0.4).cgColor
        halo.shadowColor = NSColor(calibratedRed: 0.55, green: 0.38, blue: 1, alpha: 1).cgColor
        halo.shadowOpacity = 0.55
        halo.shadowRadius = 7
        halo.shadowOffset = .zero
        orb.addSublayer(halo)

        let ring = CAGradientLayer()
        ring.name = "ring"
        ring.type = .conic
        ring.frame = box
        ring.startPoint = CGPoint(x: 0.5, y: 0.5)
        ring.endPoint = CGPoint(x: 0.5, y: 0)
        ring.colors = [
            NSColor(calibratedRed: 0.49, green: 0.30, blue: 0.98, alpha: 1),
            NSColor(calibratedRed: 0.27, green: 0.55, blue: 1.00, alpha: 1),
            NSColor(calibratedRed: 0.93, green: 0.42, blue: 0.82, alpha: 1),
            NSColor(calibratedRed: 0.49, green: 0.30, blue: 0.98, alpha: 1),
        ].map(\.cgColor)
        let band = CAShapeLayer()
        band.frame = CGRect(origin: .zero, size: box.size)
        band.path = CGPath(ellipseIn: band.bounds.insetBy(dx: line / 2, dy: line / 2), transform: nil)
        band.fillColor = nil
        band.strokeColor = NSColor.black.cgColor
        band.lineWidth = line
        ring.mask = band
        ring.add(Overlay.turn(seconds: 4), forKey: "turn")
        orb.addSublayer(ring)

        let core = CALayer()
        core.name = "core"
        let c: CGFloat = size - line * 2 - 3
        core.frame = CGRect(x: -c / 2, y: -c / 2, width: c, height: c)
        core.cornerRadius = c / 2
        core.backgroundColor = NSColor.white.cgColor
        core.shadowColor = NSColor.black.cgColor
        core.shadowOpacity = 0.15
        core.shadowRadius = 1.5
        core.shadowOffset = CGSize(width: 0, height: -0.5)
        orb.addSublayer(core)

        root.addSublayer(arrow())
        root.opacity = 0
        return root
    }

    /// The pointer while it acts: an arrow like the system's, filled with the
    /// orb's colours, a white edge and a soft shadow; its tip at (0, 0).
    static func arrow() -> CALayer {
        let group = CALayer()
        group.name = "arrow"
        group.opacity = 0
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: 0, y: -21))
        path.addLine(to: CGPoint(x: 4.8, y: -16.4))
        path.addLine(to: CGPoint(x: 8.3, y: -24.2))
        path.addLine(to: CGPoint(x: 11.7, y: -22.7))
        path.addLine(to: CGPoint(x: 8.3, y: -15.1))
        path.addLine(to: CGPoint(x: 14.8, y: -15.1))
        path.closeSubpath()
        let box = path.boundingBoxOfPath

        let edge = CAShapeLayer()
        edge.path = path
        edge.fillColor = NSColor.white.cgColor
        edge.strokeColor = NSColor.white.cgColor
        edge.lineWidth = 3
        edge.lineJoin = .round
        edge.shadowColor = NSColor.black.cgColor
        edge.shadowOpacity = 0.4
        edge.shadowRadius = 2.5
        edge.shadowOffset = CGSize(width: 0.5, height: -1.5)
        group.addSublayer(edge)

        let fill = CAGradientLayer()
        fill.frame = box
        fill.colors = [
            NSColor(calibratedRed: 0.49, green: 0.30, blue: 0.98, alpha: 1),
            NSColor(calibratedRed: 0.27, green: 0.55, blue: 1.00, alpha: 1),
            NSColor(calibratedRed: 0.93, green: 0.42, blue: 0.82, alpha: 1),
        ].map(\.cgColor)
        fill.startPoint = CGPoint(x: 0, y: 1)
        fill.endPoint = CGPoint(x: 1, y: 0)
        let mask = CAShapeLayer()
        mask.frame = CGRect(origin: .zero, size: box.size)
        mask.path = path.copy(using: [CGAffineTransform(translationX: -box.minX, y: -box.minY)])
        fill.mask = mask
        group.addSublayer(fill)
        return group
    }

    /// Which face the pointer shows: the arrow while it acts, the orb while it thinks.
    static func show(arrow: Bool, on pointer: CALayer) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.15)
        for part in pointer.sublayers ?? [] {
            if part.name == "arrow" { part.opacity = arrow ? 1 : 0 }
            if part.name == "orb" { part.opacity = arrow ? 0 : 1 }
        }
        CATransaction.commit()
    }

    /// A click, as felt: the arrow dips and springs back.
    static func press(_ pointer: CALayer) {
        guard let arrow = pointer.sublayers?.first(where: { $0.name == "arrow" }) else { return }
        let dip = CASpringAnimation(keyPath: "transform.scale")
        dip.fromValue = 0.78
        dip.toValue = 1
        dip.stiffness = 400
        dip.damping = 12
        dip.duration = dip.settlingDuration
        arrow.add(dip, forKey: "press")
    }

    static func turn(seconds: Double) -> CABasicAnimation {
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = -2 * CGFloat.pi
        turn.duration = seconds
        turn.repeatCount = .infinity
        return turn
    }

    /// While the agent works its orb spins fast and breathes; it shows
    /// up where the person's pointer is if it isn't out yet.
    func thinking(_ on: Bool, at spot: CGPoint? = nil) {
        guard installed, Input.ownPointer else { return }
        DispatchQueue.main.async { [self] in
            busy = on
            if !on {
                // Done thinking: the orb goes at once, so it never sits on the replies.
                for layer in layers {
                    let orb = layer.cursor.sublayers?.first { $0.name == "orb" }
                    if let orb, orb.opacity > 0 {
                        CATransaction.begin()
                        CATransaction.setAnimationDuration(0.2)
                        layer.cursor.opacity = 0
                        CATransaction.commit()
                        cursor = nil
                        lock.lock()
                        last = nil
                        lock.unlock()
                    }
                }
                restartIdle()
            }
            for layer in layers {
                let parts = layer.cursor.sublayers ?? []
                parts.first { $0.name == "ring" }?.add(Overlay.turn(seconds: on ? 0.9 : 4), forKey: "turn")
                let core = parts.first { $0.name == "core" }
                if on {
                    let breathe = CABasicAnimation(keyPath: "transform.scale")
                    breathe.fromValue = 1
                    breathe.toValue = 0.7
                    breathe.duration = 0.7
                    breathe.autoreverses = true
                    breathe.repeatCount = .infinity
                    breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    core?.add(breathe, forKey: "breathe")
                } else {
                    core?.removeAnimation(forKey: "breathe")
                }
            }
            // Thinking has its place under the capsule, wherever the orb was.
            guard on, cursor == nil || spot != nil else { return }
            let m = NSEvent.mouseLocation
            guard let primary = NSScreen.screens.first else { return }
            let at = spot ?? CGPoint(x: m.x + 28, y: primary.frame.maxY - m.y + 28)
            guard let (layer, p) = locate(at) else { return }
            for other in layers where other.panel !== layer.panel { other.cursor.opacity = 0 }
            let shown = layer.cursor.opacity > 0
            Overlay.show(arrow: false, on: layer.cursor)
            CATransaction.begin()
            CATransaction.setDisableActions(!shown)
            CATransaction.setAnimationDuration(0.3)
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
