import AppKit

/// `openskydive doctor`: what the server would be able to do from here.
enum Doctor {
    static func run() {
        let ax = AX.isTrusted
        Screen.refresh()
        let screen = Screen.canCapture
        let size = Screen.imageSize
        print("openskydive \(Version.string)")
        print("Accessibility:    \(ax ? "granted" : "MISSING — allow your terminal in Privacy & Security → Accessibility")")
        print("Screen Recording: \(screen ? "granted" : "missing — screenshots off; allow it in Privacy & Security → Screen Recording")")
        print(String(format: "Working display:  %.0f×%.0f pt → %d×%d screenshot px", Screen.bounds.width, Screen.bounds.height, Int(size.width), Int(size.height)))
        if let front = AX.frontmost {
            print("Front app:        \(front.localizedName ?? "?") (\(front.bundleIdentifier ?? "?"))")
        }
        guard ax else { return }
        let start = Date()
        let text = Toolbox().outline(scope: .window, maxNodes: 300)
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        let lines = text.split(separator: "\n")
        print("Outline:          \(lines.count) lines in \(ms) ms\n")
        for line in lines.prefix(25) { print("  " + line) }
        if lines.count > 25 { print("  …") }
    }
}
