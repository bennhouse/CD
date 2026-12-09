import AppKit

/// Sits in front of SwiftUI's own window delegate and caps every proposed size during a drag, so the
/// window never grows past its largest size (SwiftUI keeps putting contentMaxSize back to unlimited,
/// and a frame trimmed after the fact shows as a jump). Everything else goes to SwiftUI's delegate.
final class ResizeLimiter: NSObject, NSWindowDelegate {
    weak var inner: NSWindowDelegate?
    var limit: () -> NSSize = { NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude) }

    init(inner: NSWindowDelegate?) { self.inner = inner }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        var size = inner?.windowWillResize?(sender, to: frameSize) ?? frameSize
        let m = limit()
        size.width = min(size.width, max(m.width, sender.minSize.width))
        size.height = min(size.height, max(m.height, sender.minSize.height))
        return size
    }

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (inner?.responds(to: aSelector) ?? false)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let inner, inner.responds(to: aSelector) { return inner }
        return super.forwardingTarget(for: aSelector)
    }
}
