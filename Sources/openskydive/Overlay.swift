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
        for layer in layers {
            Overlay.stopOrb(on: layer.cursor)
            layer.panel.orderOut(nil)
        }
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
            for other in layers where other.panel !== layer.panel {
                other.cursor.opacity = 0
                Overlay.stopOrb(on: other.cursor)
            }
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
            if own { Overlay.show(arrow: true, on: pointer) } else { Overlay.stopOrb(on: pointer) }
            guard click else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
                self.ripple(at: p, in: root, below: pointer)
                Overlay.press(pointer)
            }
        }
        if duration > 0, !Thread.isMainThread { usleep(useconds_t((duration + 0.03) * 1_000_000)) }
    }

    /// Aries's neon: hot pink into cyan, as on its icon.
    static let neon: [CGColor] = [
        NSColor(srgbRed: 1.00, green: 0.31, blue: 0.78, alpha: 1),
        NSColor(srgbRed: 1.00, green: 0.44, blue: 0.68, alpha: 1),
        NSColor(srgbRed: 0.22, green: 0.88, blue: 1.00, alpha: 1),
    ].map(\.cgColor)
    static let pink = NSColor(srgbRed: 1.00, green: 0.31, blue: 0.78, alpha: 1)

    /// A stroke in the neon gradient: the gradient, masked by the path.
    private static func neonStroke(_ path: CGPath, width: CGFloat, box: CGRect, name: String) -> CAGradientLayer {
        let g = CAGradientLayer()
        g.name = name
        g.frame = box
        g.colors = neon
        g.startPoint = CGPoint(x: 0, y: 1)
        g.endPoint = CGPoint(x: 1, y: 0)
        let shape = CAShapeLayer()
        shape.frame = CGRect(origin: .zero, size: box.size)
        shape.path = path
        shape.fillColor = nil
        shape.strokeColor = NSColor.black.cgColor
        shape.lineWidth = width
        shape.lineCap = .round
        shape.lineJoin = .round
        g.mask = shape
        return g
    }

    /// The agent's pointer and its loading mark in one. Thinking, it is Aries's
    /// magic circle in small — two rings and the eight-pointed star on a dark
    /// disc, in neon — cast as Aries casts it while it loads: the rings turn one
    /// way, the star the other, drawn in its one stroke and drawn again.
    /// Acting, it is the arrow (`arrow()`). Centred on (0, 0), where it clicks.
    static func pointer() -> CALayer {
        let root = CALayer()
        root.bounds = .zero
        let orb = CALayer()
        orb.name = "orb"
        orb.shadowColor = pink.cgColor
        orb.shadowOpacity = 0.8
        orb.shadowRadius = 5
        orb.shadowOffset = .zero
        root.addSublayer(orb)

        let r: CGFloat = 15
        let box = CGRect(x: -r, y: -r, width: r * 2, height: r * 2)
        let disc = CALayer()
        disc.frame = box
        disc.cornerRadius = r
        disc.backgroundColor = NSColor(srgbRed: 0.07, green: 0.09, blue: 0.22, alpha: 0.92).cgColor
        orb.addSublayer(disc)

        let rings = CGMutablePath()
        rings.addEllipse(in: CGRect(x: 1.6, y: 1.6, width: r * 2 - 3.2, height: r * 2 - 3.2))
        rings.addEllipse(in: CGRect(x: 4, y: 4, width: r * 2 - 8, height: r * 2 - 8))
        orb.addSublayer(neonStroke(rings, width: 1.1, box: box, name: "rings"))

        // {8/3}: from the top, every third of eight points, in one stroke.
        let star = CGMutablePath()
        let sr: CGFloat = r - 5
        for i in 0...8 {
            let a = (-90 + CGFloat((i * 3) % 8) * 45) * .pi / 180
            let q = CGPoint(x: r + cos(a) * sr, y: r - sin(a) * sr)
            if i == 0 { star.move(to: q) } else { star.addLine(to: q) }
        }
        orb.addSublayer(neonStroke(star, width: 1.1, box: box, name: "star"))

        root.addSublayer(arrow())
        root.opacity = 0
        return root
    }

    /// The circle's motion: slow at rest; thinking, the rings and the star
    /// turn against each other and the star is drawn, held, and let go.
    static func cast(_ orb: CALayer, thinking: Bool) {
        let parts = orb.sublayers ?? []
        let rings = parts.first { $0.name == "rings" }
        let star = parts.first { $0.name == "star" }
        rings?.add(turn(seconds: thinking ? 2.4 : 10), forKey: "turn")
        let back = turn(seconds: thinking ? 3.2 : 14)
        back.toValue = 2 * CGFloat.pi
        star?.add(back, forKey: "turn")
        guard let shape = star?.mask as? CAShapeLayer else { return }
        if thinking {
            let draw = CAKeyframeAnimation(keyPath: "strokeEnd")
            draw.values = [0, 1, 1, 0]
            draw.keyTimes = [0, 0.55, 0.85, 1]
            draw.duration = 1.8
            draw.repeatCount = .infinity
            draw.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut), .init(name: .linear), .init(name: .easeIn)]
            shape.add(draw, forKey: "draw")
        } else {
            shape.removeAnimation(forKey: "draw")
        }
    }

    /// Removes the orb's repeating animations when hidden/idle so CoreAnimation
    /// does not composite invisible layers continuously.
    static func stopCast(_ orb: CALayer) {
        let parts = orb.sublayers ?? []
        parts.first { $0.name == "rings" }?.removeAnimation(forKey: "turn")
        let star = parts.first { $0.name == "star" }
        star?.removeAnimation(forKey: "turn")
        (star?.mask as? CAShapeLayer)?.removeAnimation(forKey: "draw")
    }

    static func isCasting(_ orb: CALayer) -> Bool {
        orb.sublayers?.first(where: { $0.name == "rings" })?.animation(forKey: "turn") != nil
    }

    private static func stopOrb(on pointer: CALayer) {
        if let orb = pointer.sublayers?.first(where: { $0.name == "orb" }) {
            stopCast(orb)
        }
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
        edge.shadowColor = Overlay.pink.cgColor
        edge.shadowOpacity = 0.7
        edge.shadowRadius = 4
        edge.shadowOffset = .zero
        group.addSublayer(edge)

        let fill = CAGradientLayer()
        fill.frame = box
        fill.colors = Overlay.neon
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
            if part.name == "orb" {
                part.opacity = arrow ? 0 : 1
                if arrow { stopCast(part) }
            }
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

    /// While the agent thinks its circle is cast (see `cast`); it shows
    /// up where the person's pointer is if it isn't out yet.
    func thinking(_ on: Bool, at spot: CGPoint? = nil) {
        guard installed, Input.ownPointer else { return }
        DispatchQueue.main.async { [self] in
            busy = on
            if !on {
                // Done thinking: the orb goes at once, so it never sits on the replies.
                for layer in layers {
                    let orb = layer.cursor.sublayers?.first { $0.name == "orb" }
                    if let orb, orb.opacity > 0, layer.cursor.opacity > 0 {
                        CATransaction.begin()
                        CATransaction.setAnimationDuration(0.2)
                        CATransaction.setCompletionBlock {
                            if layer.cursor.opacity == 0 { Overlay.stopCast(orb) }
                        }
                        layer.cursor.opacity = 0
                        CATransaction.commit()
                        cursor = nil
                        lock.lock()
                        last = nil
                        lock.unlock()
                    } else if let orb {
                        Overlay.stopCast(orb)
                    }
                }
                restartIdle()
                return
            }
            // Thinking has its place under the capsule, wherever the orb was.
            guard cursor == nil || spot != nil else {
                for layer in layers {
                    if let orb = layer.cursor.sublayers?.first(where: { $0.name == "orb" }) {
                        if layer.cursor.opacity > 0 && orb.opacity > 0 {
                            Overlay.cast(orb, thinking: true)
                        } else {
                            Overlay.stopCast(orb)
                        }
                    }
                }
                return
            }
            let m = NSEvent.mouseLocation
            guard let primary = NSScreen.screens.first else { return }
            let at = spot ?? CGPoint(x: m.x + 28, y: primary.frame.maxY - m.y + 28)
            guard let (layer, p) = locate(at) else { return }
            for other in layers where other.panel !== layer.panel {
                other.cursor.opacity = 0
                Overlay.stopOrb(on: other.cursor)
            }
            let shown = layer.cursor.opacity > 0
            Overlay.show(arrow: false, on: layer.cursor)
            if let orb = layer.cursor.sublayers?.first(where: { $0.name == "orb" }) {
                Overlay.cast(orb, thinking: true)
            }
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
            for layer in layers {
                layer.cursor.opacity = 0
                Overlay.stopOrb(on: layer.cursor)
            }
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
            CATransaction.setCompletionBlock { [weak self] in
                for layer in self?.layers ?? [] where layer.cursor.opacity == 0 {
                    Overlay.stopOrb(on: layer.cursor)
                }
            }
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
        ripple.fillColor = Overlay.pink.withAlphaComponent(0.2).cgColor
        ripple.strokeColor = Overlay.pink.cgColor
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
