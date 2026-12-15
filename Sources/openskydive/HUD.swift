import AppKit
import QuartzCore

/// The live session's only UI, after Skydive: a compact glass capsule at
/// the top centre — a field to talk or type into (its placeholder says what
/// is happening), a mic that shows it is listening, a black stop button that
/// stops the current action, a small close button on its corner that ends
/// the session — and a small pill under it with what the model says.
final class HUD: NSObject, NSTextFieldDelegate {
    var onSubmit: ((String) -> Void)?
    var onClose: (() -> Void)?

    private var pill: KeyPanel?
    /// While it works the capsule shrinks to this: a small orb with a
    /// spinning ring that stops the action when clicked (as Skydive does).
    private var mini: NSPanel?
    private var collapsed = false
    private var captionPanel: NSPanel?
    private var captionGlass: NSView?
    private let field = NSTextField()
    private let caption = NSTextField(labelWithString: "")
    private let mic = NSImageView()
    private let dots = Dots()
    private var captionFade: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?
    private var modelLine = ""
    private var lastWho = ""

    private var capsule = NSSize(width: 300, height: 40)
    private let minWidth: CGFloat = 300
    private let maxWidth: CGFloat = 560
    private var glassView: NSView?
    private var closeButton: CloseButton?
    private let inset: CGFloat = 9  // room for the close button on the corner

    private static func glass(_ size: NSSize, radius: CGFloat) -> (outer: NSView, content: NSView) {
        let content = NSView(frame: NSRect(origin: .zero, size: size))
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: size))
            glass.cornerRadius = radius
            // Light and a little milky, as Skydive's: readable over any page.
            glass.tintColor = NSColor.white.withAlphaComponent(0.32)
            content.autoresizingMask = [.width, .height]
            glass.contentView = content
            return (glass, content)
        }
        let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        bg.material = .hudWindow
        bg.state = .active
        bg.blendingMode = .behindWindow
        bg.wantsLayer = true
        bg.layer?.cornerRadius = radius
        bg.layer?.masksToBounds = true
        content.autoresizingMask = [.width, .height]
        bg.addSubview(content)
        return (bg, content)
    }

    private static func panel(_ size: NSSize) -> KeyPanel {
        let panel = KeyPanel(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        return panel
    }

    private func build() {
        let total = NSSize(width: capsule.width + inset, height: capsule.height + inset)
        let pill = HUD.panel(total)
        pill.isMovableByWindowBackground = true
        let root = NSView(frame: NSRect(origin: .zero, size: total))
        pill.contentView = root

        let (outer, content) = HUD.glass(capsule, radius: capsule.height / 2)
        outer.frame.origin = NSPoint(x: inset, y: 0)
        root.addSubview(outer)
        glassView = outer

        let w = capsule.width, h = capsule.height
        field.frame = NSRect(x: 18, y: (h - 20) / 2, width: w - 18 - 48, height: 20)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15, weight: .medium)
        field.placeholderString = L("Control computer", "控制电脑")
        field.delegate = self
        field.target = self
        field.action = #selector(submit)
        // Grows wider with the text, then wraps onto more lines (relayout).
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.cell?.usesSingleLineMode = false
        field.lineBreakMode = .byWordWrapping
        field.maximumNumberOfLines = 5
        content.addSubview(field)

        mic.image = NSImage(systemSymbolName: "mic", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        mic.contentTintColor = .secondaryLabelColor
        mic.frame = NSRect(x: w - 36, y: (h - 20) / 2, width: 20, height: 20)
        content.addSubview(mic)
        dots.frame = NSRect(x: w - 46, y: (h - 12) / 2, width: 30, height: 12)
        dots.isHidden = true
        content.addSubview(dots)

        // No stop button while it listens: acting shrinks to the orb, which
        // is the stop button.
        let close = CloseButton(frame: NSRect(x: 0, y: total.height - 22, width: 22, height: 22))
        close.onPress = { [weak self] in self?.onClose?() }
        root.addSubview(close)
        closeButton = close

        // The small pill under the capsule.
        let captionPanel = HUD.panel(NSSize(width: 200, height: 32))
        captionPanel.ignoresMouseEvents = true
        caption.font = .systemFont(ofSize: 14, weight: .semibold)
        caption.alignment = .center
        caption.maximumNumberOfLines = 2
        caption.lineBreakMode = .byTruncatingHead

        self.pill = pill
        self.captionPanel = captionPanel

        let side: CGFloat = 40
        let mini = HUD.panel(NSSize(width: side, height: side))
        let (orb, orbContent) = HUD.glass(NSSize(width: side, height: side), radius: side / 2)
        mini.contentView = orb
        let ring = Spinner(frame: NSRect(x: 4, y: 4, width: side - 8, height: side - 8))
        orbContent.addSubview(ring)
        let miniStop = StopButton(frame: NSRect(x: 11, y: 11, width: side - 22, height: side - 22))
        miniStop.onPress = { Takeover.trigger() }
        orbContent.addSubview(miniStop)
        self.mini = mini
    }

    func controlTextDidChange(_ obj: Notification) { relayout() }

    /// Sizes the capsule to what is typed: wider first, then more lines.
    private func relayout() {
        guard let pill, let glassView, let closeButton else { return }
        let font = field.font ?? .systemFont(ofSize: 15)
        let text = field.stringValue.isEmpty ? (field.placeholderString ?? "") : field.stringValue
        let textWidth = ceil((text as NSString).size(withAttributes: [.font: font]).width) + 8
        let chrome: CGFloat = 18 + 48
        let width = min(maxWidth, max(minWidth, textWidth + chrome))
        let fieldWidth = width - chrome
        let lines = textWidth > fieldWidth
            ? ceil(field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: fieldWidth, height: 1000)).height ?? 20) : 20
        let fieldHeight = min(lines, 20 * 5)
        let height = max(40, fieldHeight + 20)
        guard width != capsule.width || height != capsule.height else { return }
        let top = pill.frame.maxY, mid = pill.frame.minX + inset + capsule.width / 2
        capsule = NSSize(width: width, height: height)
        let total = NSSize(width: width + inset, height: height + inset)
        pill.setFrame(NSRect(x: mid - width / 2 - inset, y: top - total.height, width: total.width, height: total.height), display: false)
        pill.contentView?.frame = NSRect(origin: .zero, size: total)
        glassView.frame = NSRect(x: inset, y: 0, width: width, height: height)
        if #available(macOS 26, *), let glass = glassView as? NSGlassEffectView {
            glass.cornerRadius = height > 40 ? 20 : height / 2
        } else {
            glassView.layer?.cornerRadius = height > 40 ? 20 : height / 2
        }
        field.frame = NSRect(x: 18, y: height - 10 - fieldHeight, width: fieldWidth, height: fieldHeight)
        mic.frame = NSRect(x: width - 36, y: height > 40 ? 10 : (height - 20) / 2, width: 20, height: 20)
        dots.frame = NSRect(x: width - 46, y: height > 40 ? 14 : (height - 12) / 2, width: 30, height: 12)
        closeButton.frame.origin = NSPoint(x: 0, y: total.height - 22)
        pill.display()
    }

    /// Top centre of the screen with the mouse, just under the menu bar.
    private func place() {
        guard let pill else { return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let f = screen?.visibleFrame else { return }
        pill.setFrameOrigin(NSPoint(x: f.midX - capsule.width / 2 - inset, y: f.maxY - pill.frame.height - 6))
    }

    /// Draws the capsule with a caption onto a backdrop, for docs.
    func snapshot(to path: String, caption text: String?, typed: String = "", backdrop: NSColor) {
        build()
        field.placeholderString = L("Control computer", "控制电脑")
        field.stringValue = typed
        relayout()
        guard let root = pill?.contentView else { return }
        let pad: CGFloat = 28
        let canvas = NSView(frame: NSRect(x: 0, y: 0, width: root.frame.width + pad * 2 + 80, height: root.frame.height + 90))
        canvas.wantsLayer = true
        canvas.layer?.backgroundColor = backdrop.cgColor
        root.removeFromSuperview()
        root.frame.origin = NSPoint(x: pad + 40 - inset / 2, y: canvas.frame.height - root.frame.height - 18)
        // Glass doesn't draw offscreen: a frosted capsule stands in for it.
        let glass = NSView(frame: NSRect(x: root.frame.minX + inset, y: root.frame.minY, width: capsule.width, height: capsule.height))
        glass.wantsLayer = true
        glass.layer?.cornerRadius = capsule.height / 2
        glass.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.72).cgColor
        glass.layer?.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
        glass.layer?.borderWidth = 1
        canvas.addSubview(glass)
        canvas.addSubview(root)
        let label = NSTextField(labelWithString: text ?? "")
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.alignment = .center
        label.sizeToFit()
        let w = label.frame.width + 32
        let bubble = NSView(frame: NSRect(x: root.frame.minX + inset + capsule.width / 2 - w / 2, y: root.frame.minY - 42, width: w, height: 32))
        bubble.wantsLayer = true
        bubble.layer?.cornerRadius = 16
        bubble.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.9).cgColor
        label.frame = NSRect(x: 16, y: 7, width: label.frame.width, height: 18)
        bubble.addSubview(label)
        if text != nil { canvas.addSubview(bubble) }
        canvas.layoutSubtreeIfNeeded()
        guard let rep = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) else { return }
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    func show(label: String) {
        hideWork?.cancel()
        if pill == nil { build() }
        place()
        modelLine = ""
        field.stringValue = ""
        field.placeholderString = L("Connecting…", "连接中…")
        working(false)
        pill?.orderFrontRegardless()
    }

    /// Shrinks to the orb while acting, so the capsule doesn't sit over what
    /// is being worked on; back to the capsule when it listens again.
    private func collapse(_ on: Bool) {
        guard let pill, let mini, on != collapsed else { return }
        collapsed = on
        if on {
            let capsuleMidX = pill.frame.minX + inset + capsule.width / 2
            mini.setFrameOrigin(NSPoint(x: capsuleMidX - mini.frame.width / 2, y: pill.frame.maxY - mini.frame.height))
            mini.alphaValue = 0
            mini.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                pill.animator().alphaValue = 0
                mini.animator().alphaValue = 1
            } completionHandler: {
                if self.collapsed { pill.orderOut(nil) }
            }
        } else {
            pill.alphaValue = 0
            pill.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                pill.animator().alphaValue = 1
                mini.animator().alphaValue = 0
            } completionHandler: {
                if !self.collapsed { mini.orderOut(nil) }
            }
        }
    }

    private func working(_ on: Bool) {
        collapse(on)
        dots.isHidden = !on
        dots.active = on
        mic.isHidden = on
    }

    func state(_ state: LiveSession.State, label: String) {
        switch state {
        case .connecting:
            field.placeholderString = L("Connecting…", "连接中…")
        case .live:
            field.placeholderString = L("Control computer", "控制电脑")
            mic.contentTintColor = .labelColor
            working(false)
        case .acting:
            working(true)
        case .ended:
            field.placeholderString = L("Session ended", "会话已结束")
            mic.contentTintColor = .tertiaryLabelColor
            working(false)
        }
    }

    func add(_ who: String, _ text: String) {
        guard pill != nil else { return }
        switch who {
        case "turn":
            lastWho = ""
            working(false)
            field.placeholderString = L("Control computer", "控制电脑")
            fadeCaption(after: 2.5)
        case "model":
            if lastWho != "model" { modelLine = "" }
            modelLine += text
            lastWho = "model"
            showCaption(modelLine, color: .labelColor)
        case "you":
            // What you said isn't echoed back: captions are the model talking to you.
            lastWho = "you"
        case "tool":
            lastWho = "tool"
            working(true)
        case "error":
            lastWho = "error"
            showCaption(text, color: .systemRed)
            fadeCaption(after: 8)
        default:
            break
        }
    }

    private func showCaption(_ text: String, color: NSColor) {
        guard let captionPanel, let pill else { return }
        captionFade?.cancel()
        caption.stringValue = text.trimmingCharacters(in: .whitespacesAndNewlines)
        caption.textColor = color
        let maxWidth: CGFloat = 360
        let fit = caption.sizeThatFits(NSSize(width: maxWidth - 32, height: 200))
        let width = min(maxWidth, max(80, ceil(fit.width) + 32))
        let lines = caption.sizeThatFits(NSSize(width: width - 32, height: 200)).height
        let height = min(52, ceil(lines)) + 14
        let (outer, content) = HUD.glass(NSSize(width: width, height: height), radius: min(height / 2, 18))
        caption.frame = NSRect(x: 16, y: 7, width: width - 32, height: height - 14)
        caption.removeFromSuperview()
        content.addSubview(caption)
        captionPanel.contentView = outer
        let capsuleMidX = pill.frame.minX + inset + capsule.width / 2
        let bottom = collapsed ? (mini?.frame.minY ?? pill.frame.minY) : pill.frame.minY
        captionPanel.setFrame(
            NSRect(x: capsuleMidX - width / 2, y: bottom - height - 8, width: width, height: height),
            display: true)
        captionPanel.alphaValue = 1
        captionPanel.orderFrontRegardless()
    }

    private func fadeCaption(after seconds: Double) {
        captionFade?.cancel()
        let work = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.4
                self?.captionPanel?.animator().alphaValue = 0
            } completionHandler: {
                self?.captionPanel?.orderOut(nil)
            }
        }
        captionFade = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func hideSoon() {
        state(.ended, label: "")
        let work = DispatchWorkItem { [weak self] in
            self?.collapsed = false
            self?.mini?.orderOut(nil)
            self?.pill?.alphaValue = 1
            self?.pill?.orderOut(nil)
            self?.captionPanel?.orderOut(nil)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    @objc private func submit() {
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        field.stringValue = ""
        relayout()
        onSubmit?(text)
    }
}

/// A ring that turns around the mini orb while it works.
final class Spinner: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let ring = CAShapeLayer()
        ring.frame = bounds
        ring.path = CGPath(ellipseIn: bounds.insetBy(dx: 1.5, dy: 1.5), transform: nil)
        ring.fillColor = nil
        ring.strokeColor = NSColor.systemPurple.cgColor
        ring.lineWidth = 2.5
        ring.lineCap = .round
        ring.strokeStart = 0
        ring.strokeEnd = 0.3
        layer?.addSublayer(ring)
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = -2 * Double.pi
        spin.duration = 0.9
        spin.repeatCount = .infinity
        ring.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        ring.position = CGPoint(x: bounds.midX, y: bounds.midY)
        ring.add(spin, forKey: "spin")
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// The small round close button on the capsule's corner: ends the session.
final class CloseButton: NSView {
    var onPress: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 1)
        NSColor.windowBackgroundColor.withAlphaComponent(0.92).setFill()
        NSBezierPath(ovalIn: r).fill()
        NSColor.separatorColor.setStroke()
        NSBezierPath(ovalIn: r).stroke()
        let s: CGFloat = 3.6
        let x = NSBezierPath()
        x.move(to: NSPoint(x: bounds.midX - s, y: bounds.midY - s))
        x.line(to: NSPoint(x: bounds.midX + s, y: bounds.midY + s))
        x.move(to: NSPoint(x: bounds.midX - s, y: bounds.midY + s))
        x.line(to: NSPoint(x: bounds.midX + s, y: bounds.midY - s))
        x.lineWidth = 1.6
        x.lineCapStyle = .round
        NSColor.labelColor.setStroke()
        x.stroke()
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onPress?() }
}

/// A gradient orb: breathes while listening, turns while thinking or
/// acting, pulses while speaking.
final class Orb: NSView {
    enum Mode { case idle, listening, thinking, speaking }

    private let gradient = CAGradientLayer()
    private let ring = CAShapeLayer()

    var mode: Mode = .idle {
        didSet { if mode != oldValue { animate() } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let root = layer!
        gradient.frame = bounds
        gradient.type = .conic
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        gradient.colors = [
            NSColor(red: 0.62, green: 0.38, blue: 1, alpha: 1).cgColor,
            NSColor(red: 0.35, green: 0.55, blue: 1, alpha: 1).cgColor,
            NSColor(red: 0.85, green: 0.45, blue: 0.95, alpha: 1).cgColor,
            NSColor(red: 0.62, green: 0.38, blue: 1, alpha: 1).cgColor,
        ]
        gradient.cornerRadius = bounds.width / 2
        gradient.masksToBounds = true
        root.addSublayer(gradient)

        ring.path = CGPath(ellipseIn: bounds.insetBy(dx: 1, dy: 1), transform: nil)
        ring.fillColor = nil
        ring.strokeColor = NSColor.white.withAlphaComponent(0.55).cgColor
        ring.lineWidth = 1.5
        root.addSublayer(ring)
        animate()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.bounds = bounds
        gradient.position = CGPoint(x: bounds.midX, y: bounds.midY)
        gradient.cornerRadius = bounds.width / 2
        ring.frame = bounds
        ring.path = CGPath(ellipseIn: bounds.insetBy(dx: 1, dy: 1), transform: nil)
        CATransaction.commit()
        animate()
    }

    private func animate() {
        gradient.removeAllAnimations()
        layer?.removeAllAnimations()
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        gradient.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.position = center
        switch mode {
        case .idle:
            break
        case .listening:
            let breathe = CABasicAnimation(keyPath: "transform.scale")
            breathe.fromValue = 0.86
            breathe.toValue = 1.0
            breathe.duration = 1.4
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            gradient.add(breathe, forKey: "m")
        case .thinking:
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = -2 * Double.pi
            spin.duration = 1.1
            spin.repeatCount = .infinity
            gradient.add(spin, forKey: "m")
        case .speaking:
            let pulse = CAKeyframeAnimation(keyPath: "transform.scale")
            pulse.values = [0.9, 1.05, 0.94, 1.08, 0.9]
            pulse.duration = 0.9
            pulse.repeatCount = .infinity
            gradient.add(pulse, forKey: "m")
        }
    }
}

/// Four dots that ripple while something is underway.
final class Dots: NSView {
    private var layers: [CALayer] = []

    var active = false {
        didSet { if active != oldValue { update() } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for i in 0..<4 {
            let dot = CALayer()
            dot.frame = CGRect(x: CGFloat(i) * 8, y: 4, width: 4, height: 4)
            dot.cornerRadius = 2
            dot.backgroundColor = NSColor.secondaryLabelColor.cgColor
            layer!.addSublayer(dot)
            layers.append(dot)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func update() {
        for (i, dot) in layers.enumerated() {
            dot.removeAllAnimations()
            guard active else { continue }
            let hop = CABasicAnimation(keyPath: "position.y")
            hop.fromValue = 6
            hop.toValue = 10
            hop.duration = 0.35
            hop.autoreverses = true
            hop.repeatCount = .infinity
            hop.beginTime = CACurrentMediaTime() + Double(i) * 0.1
            dot.add(hop, forKey: "hop")
        }
    }
}

/// The round black stop button: stops the current action.
final class StopButton: NSView {
    var onPress: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        NSBezierPath(ovalIn: bounds).fill()
        NSColor.white.setFill()
        let s: CGFloat = 10
        NSBezierPath(
            roundedRect: NSRect(x: bounds.midX - s / 2, y: bounds.midY - s / 2, width: s, height: s), xRadius: 2,
            yRadius: 2
        ).fill()
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onPress?() }
}
