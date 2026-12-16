import AppKit
import CoreGraphics
import ScreenCaptureKit

/// The one coordinate space agents see: pixels of the main display's
/// screenshot. Screens wider than `maxEdge` points are scaled down so the
/// image stays a size vision models handle well; every frame we report and
/// every x/y we accept is in that space.
enum Screen {
    static let maxEdge: CGFloat = {
        if let raw = ProcessInfo.processInfo.environment["OPENSKYDIVE_MAX_EDGE"], let value = Double(raw), value >= 320 {
            return CGFloat(value)
        }
        return 1280
    }()

    /// The display agents work on: the one holding the focused window
    /// (else the main one), chosen afresh at the start of every call.
    private static var _displayID: CGDirectDisplayID = CGMainDisplayID()
    private static let displayLock = NSLock()
    static var displayID: CGDirectDisplayID { displayLock.withLock { _displayID } }

    static func refresh() {
        var next = CGMainDisplayID()
        if let pid = AX.frontmost?.processIdentifier,
            let window = AX.focusedWindow(AX.application(pid)), let frame = AX.frame(window)
        {
            var id: CGDirectDisplayID = 0
            var count: UInt32 = 0
            let center = CGPoint(x: frame.midX, y: frame.midY)
            if CGGetDisplaysWithPoint(center, 1, &id, &count) == .success, count > 0 {
                next = id
            }
        }
        displayLock.withLock { _displayID = next }
    }

    /// That display in global points (top-left origin, as AX and CGEvent use).
    static var bounds: CGRect { CGDisplayBounds(displayID) }

    /// Points per screenshot pixel.
    static var scale: CGFloat {
        let b = bounds
        let edge = max(b.width, b.height)
        return edge > maxEdge ? edge / maxEdge : 1
    }

    static var imageSize: CGSize {
        let b = bounds
        let s = scale
        return CGSize(width: (b.width / s).rounded(), height: (b.height / s).rounded())
    }

    static func toPixels(_ point: CGPoint) -> CGPoint {
        let b = bounds
        let s = scale
        return CGPoint(x: (point.x - b.minX) / s, y: (point.y - b.minY) / s)
    }

    static func toPoints(_ pixel: CGPoint) -> CGPoint {
        let b = bounds
        let s = scale
        return CGPoint(x: pixel.x * s + b.minX, y: pixel.y * s + b.minY)
    }

    static func toPixels(_ rect: CGRect) -> CGRect {
        let origin = toPixels(rect.origin)
        let s = scale
        return CGRect(x: origin.x, y: origin.y, width: rect.width / s, height: rect.height / s)
    }

    static var canCapture: Bool { CGPreflightScreenCaptureAccess() }

    // MARK: Capture

    private static var cachedFilter: (filter: SCContentFilter, display: CGDirectDisplayID, at: Date)?
    private static let lock = NSLock()

    /// The main display, without our own overlay in it.
    private static func filter() throws -> SCContentFilter {
        let wanted = displayID
        lock.lock()
        defer { lock.unlock() }
        if let cached = cachedFilter, cached.display == wanted, Date().timeIntervalSince(cached.at) < 10 {
            return cached.filter
        }
        let content = try blocking {
            try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        }
        guard let display = content.displays.first(where: { $0.displayID == wanted }) ?? content.displays.first else {
            throw ToolError("No display to capture.")
        }
        let ours = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingApplications: ours, exceptingWindows: [])
        cachedFilter = (filter, wanted, Date())
        return filter
    }

    static func capture(width: Int, height: Int, showsCursor: Bool = true) throws -> CGImage {
        let filter = try filter()
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.showsCursor = showsCursor
        config.scalesToFit = true
        return try blocking {
            try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
    }

    /// A screenshot sized for a model, as JPEG.
    static func screenshot(quality: Double = 0.7) throws -> Data {
        let size = imageSize
        let image = try capture(width: Int(size.width), height: Int(size.height))
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: quality]) else {
            throw ToolError("Could not encode the screenshot.")
        }
        return data
    }

    /// A tiny grayscale-ish fingerprint of the screen, to tell when it has
    /// stopped changing.
    static func thumbnail() -> [UInt8]? {
        guard canCapture, let image = try? capture(width: 96, height: 60, showsCursor: false),
            let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data)
        else { return nil }
        let length = CFDataGetLength(data)
        let bpp = max(1, image.bitsPerPixel / 8)
        var out: [UInt8] = []
        out.reserveCapacity(length / bpp)
        var i = 0
        while i + 2 < length {
            out.append(UInt8((Int(bytes[i]) + Int(bytes[i + 1]) + Int(bytes[i + 2])) / 3))
            i += bpp
        }
        return out
    }
}

/// Runs async work from a plain thread and waits for it.
func blocking<T>(_ operation: @escaping () async throws -> T) throws -> T {
    let semaphore = DispatchSemaphore(value: 0)
    var result: Result<T, Error>?
    Task.detached {
        do {
            result = .success(try await operation())
        } catch {
            result = .failure(error)
        }
        semaphore.signal()
    }
    semaphore.wait()
    return try result!.get()
}
