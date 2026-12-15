import AppKit

/// A small floating panel that asks for one value (an API key, a model id,
/// a server address). Unlike a modal alert it cannot hide behind other apps
/// and freeze the menu: it opens over everything on the screen with the
/// mouse, takes typing and paste at once, and closes on Save or Esc.
final class KeyPrompt: NSObject, NSTextFieldDelegate {
    private static var current: KeyPrompt?

    private let panel: KeyPanel
    private let field: NSTextField
    private let onSave: (String) -> Void

    static func ask(title: String, message: String, placeholder: String, value: String = "", secure: Bool,
                    onSave: @escaping (String) -> Void) {
        current?.panel.orderOut(nil)
        let prompt = KeyPrompt(title: title, message: message, placeholder: placeholder, value: value, secure: secure,
                               onSave: onSave)
        current = prompt
        prompt.show()
    }

    private init(title: String, message: String, placeholder: String, value: String, secure: Bool,
                 onSave: @escaping (String) -> Void) {
        self.onSave = onSave
        let size = NSSize(width: 420, height: 170)
        panel = KeyPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        field = secure ? NSSecureTextField() : NSTextField()
        super.init()
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let root = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        root.material = .popover
        root.state = .active
        panel.contentView = root

        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        heading.frame = NSRect(x: 20, y: size.height - 50, width: size.width - 40, height: 20)
        root.addSubview(heading)
        let note = NSTextField(wrappingLabelWithString: message)
        note.font = .systemFont(ofSize: 12)
        note.textColor = .secondaryLabelColor
        note.frame = NSRect(x: 20, y: size.height - 88, width: size.width - 40, height: 34)
        root.addSubview(note)

        field.frame = NSRect(x: 20, y: 52, width: size.width - 40, height: 26)
        field.placeholderString = placeholder
        field.stringValue = value
        field.bezelStyle = .roundedBezel
        field.delegate = self
        root.addSubview(field)

        let cancel = NSButton(title: L("Cancel", "取消"), target: self, action: #selector(dismiss))
        cancel.bezelStyle = .rounded
        cancel.keyEquivalent = "\u{1b}"
        cancel.frame = NSRect(x: size.width - 200, y: 12, width: 86, height: 30)
        root.addSubview(cancel)
        let save = NSButton(title: L("Save", "保存"), target: self, action: #selector(saveAction))
        save.bezelStyle = .rounded
        save.keyEquivalent = "\r"
        save.frame = NSRect(x: size.width - 108, y: 12, width: 88, height: 30)
        root.addSubview(save)
    }

    private func show() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let f = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: f.midX - panel.frame.width / 2, y: f.midY + 60))
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    @objc private func saveAction() {
        onSave(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        dismiss()
    }

    @objc private func dismiss() {
        panel.orderOut(nil)
        if KeyPrompt.current === self { KeyPrompt.current = nil }
    }
}
