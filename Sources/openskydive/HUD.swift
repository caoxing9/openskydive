import AppKit
import QuartzCore

/// The live session's only UI: a small capsule at the top centre of the
/// screen — an orb that shows what the model is doing, a field to type
/// into (its placeholder says what is happening), activity dots and a stop
/// button — and one caption line under it for what the model says or does,
/// fading after a few seconds. The full transcript goes to the log.
final class HUD: NSObject, NSTextFieldDelegate {
    var onSubmit: ((String) -> Void)?
    var onClose: (() -> Void)?

    private var pill: KeyPanel?
    private var captionPanel: NSPanel?
    private let field = NSTextField()
    private let caption = NSTextField(wrappingLabelWithString: "")
    private let orb = Orb(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
    private let dots = Dots()
    private var captionFade: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?
    private var modelLine = ""
    private var lastWho = ""

    private let size = NSSize(width: 440, height: 46)

    private func build() {
        let pill = KeyPanel(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        pill.isOpaque = false
        pill.backgroundColor = .clear
        pill.hasShadow = true
        pill.level = .statusBar
        pill.hidesOnDeactivate = false
        pill.isReleasedWhenClosed = false
        pill.isMovableByWindowBackground = true
        pill.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        bg.material = .popover
        bg.state = .active
        bg.blendingMode = .behindWindow
        bg.wantsLayer = true
        bg.layer?.cornerRadius = size.height / 2
        bg.layer?.masksToBounds = true
        pill.contentView = bg

        orb.frame = NSRect(x: 9, y: 9, width: 28, height: 28)
        bg.addSubview(orb)

        field.frame = NSRect(x: 46, y: 12, width: size.width - 46 - 84, height: 22)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15)
        field.placeholderString = L("Talk or type", "说话或输入")
        field.delegate = self
        field.target = self
        field.action = #selector(submit)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        bg.addSubview(field)

        dots.frame = NSRect(x: size.width - 78, y: 17, width: 30, height: 12)
        bg.addSubview(dots)

        let stop = StopButton(frame: NSRect(x: size.width - 40, y: 9, width: 28, height: 28))
        stop.onPress = { [weak self] in self?.onClose?() }
        bg.addSubview(stop)

        // The caption under the pill.
        let captionPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 40), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        captionPanel.isOpaque = false
        captionPanel.backgroundColor = .clear
        captionPanel.hasShadow = true
        captionPanel.level = .statusBar
        captionPanel.ignoresMouseEvents = true
        captionPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let cbg = NSVisualEffectView(frame: captionPanel.contentView!.bounds)
        cbg.material = .popover
        cbg.state = .active
        cbg.wantsLayer = true
        cbg.layer?.cornerRadius = 12
        cbg.layer?.masksToBounds = true
        cbg.autoresizingMask = [.width, .height]
        captionPanel.contentView = cbg
        caption.font = .systemFont(ofSize: 13)
        caption.maximumNumberOfLines = 3
        cbg.addSubview(caption)

        self.pill = pill
        self.captionPanel = captionPanel
    }

    /// Top centre of the screen with the mouse, just under the menu bar.
    private func place() {
        guard let pill else { return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let f = screen?.visibleFrame else { return }
        pill.setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.maxY - size.height - 8))
    }

    func show(label: String) {
        hideWork?.cancel()
        if pill == nil { build() }
        place()
        modelLine = ""
        field.stringValue = ""
        field.placeholderString = L("Connecting…", "连接中…")
        orb.mode = .thinking
        dots.active = false
        pill?.orderFrontRegardless()
    }

    func state(_ state: LiveSession.State, label: String) {
        switch state {
        case .connecting:
            field.placeholderString = L("Connecting…", "连接中…")
            orb.mode = .thinking
        case .live:
            field.placeholderString = L("Listening — talk or type", "在听 — 说话或输入")
            orb.mode = .listening
            dots.active = false
        case .acting:
            orb.mode = .thinking
            dots.active = true
        case .ended:
            field.placeholderString = L("Session ended", "会话已结束")
            orb.mode = .idle
            dots.active = false
        }
    }

    func add(_ who: String, _ text: String) {
        guard pill != nil else { return }
        switch who {
        case "turn":
            lastWho = ""
            orb.mode = .listening
            dots.active = false
            field.placeholderString = L("Listening — talk or type", "在听 — 说话或输入")
            fadeCaption(after: 5)
        case "model":
            if lastWho != "model" { modelLine = "" }
            modelLine += text
            lastWho = "model"
            orb.mode = .speaking
            showCaption(modelLine, color: .labelColor)
        case "you":
            lastWho = "you"
            field.placeholderString = Outline.clean(text, 60)
        case "tool":
            lastWho = "tool"
            field.placeholderString = Outline.clean(text, 60)
            dots.active = true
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
        let shown = text.count > 240 ? "…" + String(text.suffix(240)) : text
        caption.stringValue = shown
        caption.textColor = color
        let width: CGFloat = 520
        let height = min(70, caption.sizeThatFits(NSSize(width: width - 28, height: 200)).height) + 16
        caption.frame = NSRect(x: 14, y: 8, width: width - 28, height: height - 16)
        captionPanel.setFrame(
            NSRect(x: pill.frame.midX - width / 2, y: pill.frame.minY - height - 6, width: width, height: height),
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
        onSubmit?(text)
    }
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

/// A round stop button: ends the session.
final class StopButton: NSView {
    var onPress: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.setFill()
        NSBezierPath(ovalIn: bounds).fill()
        NSColor.windowBackgroundColor.setFill()
        let s: CGFloat = 9
        NSBezierPath(
            roundedRect: NSRect(x: bounds.midX - s / 2, y: bounds.midY - s / 2, width: s, height: s), xRadius: 2,
            yRadius: 2
        ).fill()
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onPress?() }
}
