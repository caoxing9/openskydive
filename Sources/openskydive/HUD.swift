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
    private var stopButton: StopButton?
    /// The newest reply was closed: hidden until the next one.
    private var bubbleClosed = false
    private var captionText = ""
    private var captionColor = NSColor.labelColor
    private var captionPanel: NSPanel?
    private var captionRoot: NSView?
    private var captionHolder: HoverView?
    private var captionBody: NSView?
    private var captionClose: CloseButton?
    private let field = NSTextField()
    private let caption = NSTextField(labelWithString: "")
    private let mic = MicButton()
    /// The mic was clicked: turn listening on or off.
    var onMic: (() -> Void)?
    private var micOn = false
    private let dots = Dots()
    private var captionFade: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?
    private var follow: Timer?
    private var typing: Timer?
    private var lastTypedText: String?
    private var keyObservers: [NSObjectProtocol] = []
    /// Working: the stop button sits beside the mic.
    private var busy = false
    private var modelLine = ""
    /// Earlier replies, still shown above the newest one for a while.
    private var lastWho = ""

    private var capsule = NSSize(width: 270, height: 36)
    private let minWidth: CGFloat = 270
    private let maxWidth: CGFloat = 560
    private var glassView: NSView?
    private var closeButton: CloseButton?
    /// The blue outline while the field has focus, as Skydive's.
    private let ring = PassThrough()
    private let ringLayer = CALayer()
    private let inset: CGFloat = 9  // room for the close button on the corner
    private let margin: CGFloat = 4  // room for the focus outline's glow, right and below

    deinit {
        follow?.invalidate()
        typing?.invalidate()
        hideWork?.cancel()
        captionFade?.cancel()
        unheard?.cancel()
        for observer in keyObservers { NotificationCenter.default.removeObserver(observer) }
    }

    private static func glass(_ size: NSSize, radius: CGFloat) -> (outer: NSView, content: NSView) {
        let content = NSView(frame: NSRect(origin: .zero, size: size))
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: size))
            glass.cornerRadius = radius
            // Clear glass in its light look, as Skydive's: it takes the colours
            // of what is behind it instead of going grey over dark windows.
            glass.appearance = NSAppearance(named: .aqua)
            glass.tintColor = NSColor.white.withAlphaComponent(0.3)
            // The system glass goes dark over dark windows whatever its tint;
            // a milky layer inside keeps it light, as Skydive's stays.
            content.wantsLayer = true
            content.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.55).cgColor
            content.layer?.cornerRadius = radius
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
        // Light glass whatever the system look, as Skydive's.
        panel.appearance = NSAppearance(named: .aqua)
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        return panel
    }

    private func build() {
        let total = NSSize(width: capsule.width + inset + margin, height: capsule.height + inset + margin)
        let pill = HUD.panel(total)
        pill.isMovableByWindowBackground = true
        let root = HoverView(frame: NSRect(origin: .zero, size: total))
        pill.contentView = root

        let (outer, content) = HUD.glass(capsule, radius: capsule.height / 2)
        outer.frame.origin = NSPoint(x: inset, y: margin)
        root.addSubview(outer)
        glassView = outer
        // A fine blue line just outside the glass with a soft glow, as Skydive's.
        ring.frame = root.bounds
        ring.autoresizingMask = [.width, .height]
        ring.wantsLayer = true
        ringLayer.borderWidth = 2
        ringLayer.borderColor = NSColor.systemBlue.withAlphaComponent(0.8).cgColor
        ringLayer.shadowColor = NSColor.systemBlue.cgColor
        ringLayer.shadowOpacity = 0.5
        ringLayer.shadowRadius = 3
        ringLayer.shadowOffset = .zero
        ringLayer.opacity = 0
        ring.layer?.addSublayer(ringLayer)
        placeRing(outer.frame, radius: capsule.height / 2)
        root.addSubview(ring)
        for (name, on) in [(NSWindow.didBecomeKeyNotification, true), (NSWindow.didResignKeyNotification, false)] {
            keyObservers.append(
                NotificationCenter.default.addObserver(forName: name, object: pill, queue: .main) { [weak self] _ in
                    self?.focusRing(on)
                }
            )
        }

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

        mic.onPress = { [weak self] in self?.onMic?() }
        listening(false)
        mic.frame = NSRect(x: w - 36, y: (h - 20) / 2, width: 20, height: 20)
        content.addSubview(mic)
        dots.frame = NSRect(x: w - 46, y: (h - 12) / 2, width: 30, height: 12)
        dots.isHidden = true
        content.addSubview(dots)

        let stop = StopButton(frame: NSRect(x: w - 36, y: (h - 28) / 2, width: 28, height: 28))
        stop.onPress = { Takeover.trigger() }
        stop.isHidden = true
        stop.autoresizingMask = [.minXMargin, .minYMargin]
        content.addSubview(stop)
        stopButton = stop

        let close = CloseButton(frame: NSRect(x: 0, y: total.height - 22, width: 22, height: 22))
        close.onPress = { [weak self] in self?.onClose?() }
        root.addSubview(close)
        closeButton = close
        // As Skydive: the close button only shows while the pointer is on the capsule.
        close.alphaValue = 0
        root.onHover = { [weak close] inside in
            NSAnimationContext.runAnimationGroup { $0.duration = 0.15; close?.animator().alphaValue = inside ? 1 : 0 }
        }

        // The small pill under the capsule.
        let captionPanel = HUD.panel(NSSize(width: 200, height: 32))
        captionPanel.ignoresMouseEvents = true
        // The window's own shadow drew a dark band round every bubble.
        captionPanel.hasShadow = false
        caption.font = .systemFont(ofSize: 14, weight: .semibold)
        caption.alignment = .center
        caption.maximumNumberOfLines = 2
        caption.lineBreakMode = .byTruncatingHead

        self.pill = pill
        self.captionPanel = captionPanel


    }

    private func placeRing(_ glass: NSRect, radius: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ringLayer.frame = glass.insetBy(dx: -1.5, dy: -1.5)
        ringLayer.cornerRadius = radius + 1.5
        CATransaction.commit()
    }

    /// The outline springs into place, a little wide first, as Skydive's.
    private func focusRing(_ on: Bool) {
        ringLayer.removeAllAnimations()
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = ringLayer.presentation()?.opacity ?? ringLayer.opacity
        fade.toValue = on ? 1 : 0
        fade.duration = on ? 0.12 : 0.2
        ringLayer.opacity = on ? 1 : 0
        ringLayer.add(fade, forKey: "fade")
        guard on else { return }
        let spring = CASpringAnimation(keyPath: "transform.scale")
        spring.fromValue = 1.06
        spring.toValue = 1
        spring.mass = 1
        spring.stiffness = 260
        spring.damping = 11
        spring.initialVelocity = 0
        spring.duration = spring.settlingDuration
        ringLayer.add(spring, forKey: "spring")
    }

    private var thinkingShown = false
    /// Ends thinking when what was heard brings nothing (see `add`).
    private var unheard: DispatchWorkItem?
    /// Whether the model has said anything since the last turn ended.
    private var spokeThisTurn = false
    private var statusPanel: NSPanel?
    private let statusLabel = NSTextField(labelWithString: "")
    private var statusMark: CALayer?

    /// Thinking or working: the status line is up; replies step down for it.
    private func think(_ on: Bool) {
        let was = thinkingShown
        // Set first: status(nil) keeps the line up while thinking is on.
        thinkingShown = on
        if on { status(statusLabel.stringValue.isEmpty || !was ? L("Thinking…", "思考中…") : nil) }
        else { status(nil) }
        guard was != on else { return }
        if let captionPanel, captionPanel.isVisible, !captionText.isEmpty {
            showCaption(captionText, color: captionColor)
        }
    }

    /// The status line under the capsule, as Skydive's: a small glass pill
    /// with Aries's circle being cast and what is happening now ("思考中…",
    /// "点击 发送"). nil hides it; a nil text while up keeps the last one.
    private func status(_ text: String?) {
        guard let pill else { return }
        guard text != nil || thinkingShown || statusPanel?.isVisible == true else { return }
        if text == nil && !thinkingShown {
            if let orb = statusMark?.sublayers?.first(where: { $0.name == "orb" }) { Overlay.stopCast(orb) }
            statusPanel?.orderOut(nil)
            statusLabel.stringValue = ""
            return
        }
        if statusPanel == nil {
            let panel = HUD.panel(NSSize(width: 160, height: 30))
            panel.ignoresMouseEvents = true
            panel.hasShadow = false
            statusPanel = panel
            statusLabel.font = .systemFont(ofSize: 13, weight: .medium)
            statusLabel.textColor = .labelColor
            statusLabel.lineBreakMode = .byTruncatingTail
        }
        guard let panel = statusPanel else { return }
        if let text { statusLabel.stringValue = text }
        let height: CGFloat = 30
        let textWidth = min(320, ceil(statusLabel.intrinsicContentSize.width))
        let size = NSSize(width: 34 + textWidth + 14, height: height)
        let (outer, content) = HUD.glass(size, radius: height / 2)
        content.wantsLayer = true
        statusLabel.removeFromSuperview()
        statusLabel.frame = NSRect(x: 34, y: (height - 17) / 2, width: textWidth + 4, height: 17)
        content.addSubview(statusLabel)
        let mark = statusMark ?? {
            let m = Overlay.pointer()
            m.opacity = 1
            Overlay.show(arrow: false, on: m)
            m.setAffineTransform(CGAffineTransform(scaleX: 0.72, y: 0.72))
            return m
        }()
        if let orb = mark.sublayers?.first(where: { $0.name == "orb" }), !Overlay.isCasting(orb) {
            Overlay.cast(orb, thinking: true)
        }
        statusMark = mark
        mark.removeFromSuperlayer()
        mark.position = CGPoint(x: 17, y: height / 2)
        content.layer?.addSublayer(mark)
        panel.contentView = outer
        let x = pill.frame.minX + inset + capsule.width / 2 - size.width / 2
        panel.setFrame(NSRect(x: x, y: pill.frame.minY + margin - 8 - height, width: size.width, height: height), display: true)
        panel.orderFrontRegardless()
    }

    func controlTextDidChange(_ obj: Notification) { relayout() }

    /// Sizes the capsule to what is typed: wider first, then more lines.
    private func relayout(force: Bool = false) {
        guard let pill, let glassView, let closeButton else { return }
        let font = field.font ?? .systemFont(ofSize: 15)
        // The editor's text includes what an input method is still composing.
        let typed = (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
        lastTypedText = typed
        let text = typed.isEmpty ? (field.placeholderString ?? "") : typed
        let textWidth = ceil((text as NSString).size(withAttributes: [.font: font]).width) + 8
        let chrome: CGFloat = 18 + (busy ? 80 : 48)
        let width = min(maxWidth, max(minWidth, textWidth + chrome))
        let fieldWidth = width - chrome
        var lines: CGFloat = 20
        if textWidth > fieldWidth {
            // Past the widest, ask the editor how it really wrapped (composing
            // text included): an estimate disagrees at the edge and the capsule jumps.
            if let editor = field.currentEditor() as? NSTextView, let manager = editor.layoutManager,
                let container = editor.textContainer, abs(field.frame.width - fieldWidth) < 1
            {
                manager.ensureLayout(for: container)
                lines = max(20, ceil(manager.usedRect(for: container).height))
            } else {
                lines = ceil((text as NSString).boundingRect(
                    with: NSSize(width: fieldWidth - 4, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: [.font: font]).height) + 2
            }
        }
        let fieldHeight = min(lines, 20 * 5)
        let height = max(36, fieldHeight + 16)
        guard force || width != capsule.width || height != capsule.height else { return }
        let top = pill.frame.maxY, mid = pill.frame.minX + inset + capsule.width / 2
        capsule = NSSize(width: width, height: height)
        let total = NSSize(width: width + inset + margin, height: height + inset + margin)
        pill.setFrame(NSRect(x: mid - width / 2 - inset, y: top - total.height, width: total.width, height: total.height), display: false)
        pill.contentView?.frame = NSRect(origin: .zero, size: total)
        glassView.frame = NSRect(x: inset, y: margin, width: width, height: height)
        placeRing(glassView.frame, radius: height > 36 ? 18 : height / 2)
        if #available(macOS 26, *), let glass = glassView as? NSGlassEffectView {
            glass.cornerRadius = height > 36 ? 18 : height / 2
            glass.contentView?.layer?.cornerRadius = glass.cornerRadius
        } else {
            glassView.layer?.cornerRadius = height > 36 ? 18 : height / 2
        }
        field.frame = NSRect(x: 18, y: height - 8 - fieldHeight, width: fieldWidth, height: fieldHeight)
        mic.frame = NSRect(x: width - (busy ? 70 : 36), y: height > 36 ? 10 : (height - 20) / 2, width: 20, height: 20)
        stopButton?.frame = NSRect(x: width - 36, y: height > 36 ? 6 : (height - 28) / 2, width: 28, height: 28)
        dots.frame = NSRect(x: width - 46, y: height > 36 ? 14 : (height - 12) / 2, width: 30, height: 12)
        closeButton.frame.origin = NSPoint(x: 0, y: total.height - 22)
        pill.display()
    }

    /// Top centre of the screen with the mouse, just under the menu bar.
    private func place() {
        guard let pill else { return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let f = screen?.visibleFrame else { return }
        pill.setFrameOrigin(NSPoint(x: f.midX - capsule.width / 2 - inset, y: f.maxY - pill.frame.height - 6 + margin))
    }

    private func followMouse() {
        guard let pill, pill.isVisible else { return }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }),
            !screen.frame.contains(NSPoint(x: pill.frame.midX, y: pill.frame.midY))
        else { return }
        let before = pill.frame.origin
        place()
        if statusPanel?.isVisible == true { status(nil) }
        // The replies go along, staying under it.
        if let captionPanel, captionPanel.isVisible {
            captionPanel.setFrameOrigin(NSPoint(x: captionPanel.frame.minX + pill.frame.minX - before.x,
                                                y: captionPanel.frame.minY + pill.frame.minY - before.y))
        }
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
        let glass = NSView(frame: NSRect(x: root.frame.minX + inset, y: root.frame.minY + margin, width: capsule.width, height: capsule.height))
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
        hideWork = nil
        if pill == nil { build() }
        place()
        lastTypedText = nil
        // Two displays: the capsule goes with the pointer to the other one.
        follow?.invalidate()
        follow = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.followMouse() }
        typing?.invalidate()
        typing = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            guard let self, let editor = self.field.currentEditor() as? NSTextView else { return }
            let current = editor.string
            guard current != self.lastTypedText else { return }
            self.lastTypedText = current
            self.relayout()
        }
        modelLine = ""
        field.stringValue = ""
        field.placeholderString = L("Connecting…", "连接中…")
        working(false)
        pill?.orderFrontRegardless()
    }

    private func stopTimers() {
        follow?.invalidate()
        follow = nil
        typing?.invalidate()
        typing = nil
        unheard?.cancel()
        unheard = nil
        lastTypedText = nil
    }

    /// Off: a struck-through mic. On: a filled red one, and the field says
    /// it is listening until the first words show up there.
    func listening(_ on: Bool) {
        micOn = on
        mic.image = NSImage(systemSymbolName: on ? "mic.fill" : "mic.slash", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        mic.contentTintColor = on ? .systemRed : .secondaryLabelColor
        mic.toolTip = on ? L("Listening — each pause sends; click to stop", "正在听 — 每停顿一次就发送；点击停止") : L("Click to talk", "点击说话")
        field.placeholderString = on ? L("Listening…", "正在听…") : L("Control computer", "控制电脑")
        relayout()
    }

    /// Dictated words so far, shown in the field as they come.
    func dictated(_ text: String) {
        field.stringValue = text
        relayout()
    }

    /// Sends what is in the field, as if Return was pressed.
    func send() { submit() }

    private func working(_ on: Bool) {
        // The stop button only appears once it is doing something, beside the
        // mic. Starting work brings the orb under the capsule once; after that
        // the arrow goes from target to target without coming back.
        stopButton?.isHidden = !on
        mic.isHidden = false
        guard busy != on else { return }
        think(on)
        busy = on
        relayout(force: true)
    }

    func state(_ state: LiveSession.State, label: String) {
        switch state {
        case .connecting:
            field.placeholderString = L("Connecting…", "连接中…")
        case .live:
            field.placeholderString = L("Control computer", "控制电脑")
            listening(micOn)
            working(false)
        case .acting:
            working(true)
        case .ended:
            stopTimers()
            field.placeholderString = L("Session ended", "会话已结束")
            // Nothing is coming: no "Thinking…" left hanging under it.
            unheard?.cancel()
            think(false)
            listening(false)
            mic.contentTintColor = .tertiaryLabelColor
            working(false)
        }
    }

    func add(_ who: String, _ text: String) {
        guard pill != nil else { return }
        switch who {
        case "turn":
            lastWho = ""
            spokeThisTurn = false
            working(false)
            think(false)
            field.placeholderString = L("Control computer", "控制电脑")
            fadeCaption(after: min(12, 2.5 + Double(modelLine.count) / 25))
        case "model":
            if lastWho != "model" {
                // One bubble: a new reply takes the place of the last one,
                // and within a turn what is said after acting replaces what
                // came before (not "好的…" then "已为您…", nor "好了" three times).
                spokeThisTurn = true
                modelLine = ""
                bubbleClosed = false
                if !busy { think(false) }
            }
            modelLine += text
            lastWho = "model"
            showCaption(modelLine, color: .labelColor)
        case "you":
            // What you said isn't echoed back: captions are the model talking to you.
            if lastWho != "you" { think(true) }
            lastWho = "you"
            // The model keeps quiet to what wasn't for it, and then ends no
            // turn: thinking that brings no reply and no step goes away.
            unheard?.cancel()
            let check = DispatchWorkItem { [weak self] in
                guard let self, self.lastWho == "you", !self.busy else { return }
                self.think(false)
            }
            unheard = check
            DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: check)
        case "tool":
            lastWho = "tool"
            working(true)
            status(text)
        case "error":
            lastWho = "error"
            if !busy { think(false) }
            showCaption(text, color: .systemRed)
            fadeCaption(after: 8)
        default:
            break
        }
    }

    private func ensureCaptionViews() {
        guard captionRoot == nil, let captionPanel else { return }
        caption.font = NSFont.systemFont(ofSize: 17, weight: .regular)
        caption.alignment = .left
        caption.maximumNumberOfLines = 12
        caption.lineBreakMode = .byWordWrapping
        caption.cell?.truncatesLastVisibleLine = true

        let body = NSView(frame: .zero)
        body.wantsLayer = true
        body.layer?.backgroundColor = NSColor.white.cgColor
        body.layer?.borderColor = NSColor.black.withAlphaComponent(0.06).cgColor
        body.layer?.borderWidth = 0.5
        body.layer?.shadowColor = NSColor.black.cgColor
        body.layer?.shadowOpacity = 0.12
        body.layer?.shadowRadius = 6
        body.layer?.shadowOffset = CGSize(width: 0, height: -2)
        body.addSubview(caption)

        // Room on the corner for the bubble's own close button.
        let holder = HoverView(frame: .zero)
        holder.addSubview(body)

        let close = CloseButton(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        close.onPress = { [weak self] in self?.closeBubble(-1) }
        close.alphaValue = 0
        holder.addSubview(close)
        holder.onHover = { [weak close] inside in
            NSAnimationContext.runAnimationGroup { $0.duration = 0.15; close?.animator().alphaValue = inside ? 1 : 0 }
        }

        let root = NSView(frame: .zero)
        root.addSubview(holder)
        captionPanel.contentView = root
        captionPanel.ignoresMouseEvents = false

        captionRoot = root
        captionHolder = holder
        captionBody = body
        captionClose = close
    }

    /// What the model says, as Skydive shows it: a white bubble under the
    /// capsule, the latest reply only, several lines at most, with a close
    /// button that shows on hover.
    private func showCaption(_ text: String, color: NSColor) {
        guard let captionPanel, let pill else { return }
        captionText = text
        captionColor = color
        captionFade?.cancel()
        let font = NSFont.systemFont(ofSize: 17, weight: .regular)
        let maxWidth: CGFloat = 460, padX: CGFloat = 20, padY: CGFloat = 12, corner: CGFloat = 10, maxLines = 12
        let lineHeight = ceil(font.ascender - font.descender + font.leading) + 2

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Long speech keeps its newest part.
        let line = trimmed.count > 600 ? "…" + String(trimmed.suffix(600)) : trimmed
        guard !bubbleClosed, !line.isEmpty else {
            captionPanel.orderOut(nil)
            return
        }

        ensureCaptionViews()
        guard let root = captionRoot, let holder = captionHolder, let body = captionBody, let close = captionClose else { return }

        let wasVisible = captionPanel.isVisible
        caption.textColor = color == .labelColor ? .black : color
        caption.stringValue = line
        let fit = caption.sizeThatFits(NSSize(width: maxWidth - padX * 2, height: 2000))
        let bubbleWidth = min(maxWidth, ceil(fit.width) + padX * 2)
        let textHeight = min(
            ceil(caption.sizeThatFits(NSSize(width: bubbleWidth - padX * 2, height: 2000)).height),
            lineHeight * CGFloat(maxLines))
        let size = NSSize(width: bubbleWidth, height: textHeight + padY * 2)
        let holderSize = NSSize(width: size.width + corner, height: size.height + corner)
        let shadowRoom: CGFloat = 12
        let width = holderSize.width + shadowRoom
        let height = holderSize.height + shadowRoom

        root.frame = NSRect(x: 0, y: 0, width: width, height: height)
        holder.frame = NSRect(x: 0, y: height - holderSize.height, width: holderSize.width, height: holderSize.height)
        body.frame = NSRect(x: corner, y: 0, width: size.width, height: size.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body.layer?.cornerRadius = min(size.height / 2, 24)
        CATransaction.commit()
        caption.frame = NSRect(x: padX, y: padY, width: size.width - padX * 2, height: textHeight)
        close.frame.origin = NSPoint(x: 0, y: holderSize.height - 22)
        if !wasVisible { close.alphaValue = 0 }

        // Under the capsule, kept on its screen.
        // The status line's place is always kept, so replies don't jump when it comes and goes.
        let below: CGFloat = 46
        // Bubbles line up with the capsule's left edge; their close buttons
        // sit in the same column as the capsule's own.
        var origin = NSPoint(x: pill.frame.minX + inset - corner, y: pill.frame.minY + margin - below - height)
        if let f = pill.screen?.visibleFrame {
            origin.x = min(max(origin.x, f.minX + 8), f.maxX - width - 8)
        }
        captionPanel.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)
        captionPanel.alphaValue = 1
        captionPanel.orderFrontRegardless()
    }

    private func closeBubble(_ which: Int) {
        bubbleClosed = true
        let top = captionPanel?.frame.maxY
        showCaption(captionText, color: captionColor)
        // The ones left stay where they were.
        if let captionPanel, let top { captionPanel.setFrameOrigin(NSPoint(x: captionPanel.frame.minX, y: top - captionPanel.frame.height)) }
    }

    private func fadeCaption(after seconds: Double) {
        captionFade?.cancel()
        let work = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.4
                self?.captionPanel?.animator().alphaValue = 0
            } completionHandler: {
                if self?.captionPanel?.alphaValue == 0 {
                    self?.captionPanel?.orderOut(nil)
                }
            }
        }
        captionFade = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func hideSoon() {
        hideWork?.cancel()
        state(.ended, label: "")
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stopTimers()
            if let orb = self.statusMark?.sublayers?.first(where: { $0.name == "orb" }) { Overlay.stopCast(orb) }
            self.statusPanel?.orderOut(nil)
            self.pill?.orderOut(nil)
            self.captionPanel?.orderOut(nil)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    @objc private func submit() {
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        field.stringValue = ""
        relayout()
        // Sent: the cloud comes out under the capsule while it thinks.
        think(true)
        onSubmit?(text)
    }
}

/// Drawn on top but lets every click through to what is under it.
final class PassThrough: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Tells when the pointer comes onto it and leaves, even with the app inactive.
final class HoverView: NSView {
    var onHover: ((Bool) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}

/// The capsule's mic: a click turns listening on or off.
final class MicButton: NSImageView {
    var onPress: (() -> Void)?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onPress?() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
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
