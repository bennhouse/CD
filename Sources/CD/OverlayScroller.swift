import AppKit
import SwiftUI

/// Gives the track list a thin scroller that shows only while scrolling and floats over the rows,
/// (the only scroll view in the window), whatever the system setting ("Show scroll bars: always" would otherwise narrow the list).
struct OverlayScroller: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ v: Probe, context: Context) { v.apply() }

    final class Probe: NSView {
        private var token: NSObjectProtocol?
        // SwiftUI puts the list back to the system style on its own updates: put it back again at once.
        private var watches: [ObjectIdentifier: NSKeyValueObservation] = [:]

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            apply()
            DispatchQueue.main.async { [weak self] in self?.apply() }
            if token == nil {
                // AppKit puts every scroller back to the system style when that setting (or the mouse) changes.
                token = NotificationCenter.default.addObserver(forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                                                               object: nil, queue: .main) { [weak self] _ in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.apply() } }
                }
            }
        }

        func apply() {
            guard let root = window?.contentView else { return }
            for s in Self.scrollViews(in: root) {
                if s.scrollerStyle != .overlay { s.scrollerStyle = .overlay }
                if watches[ObjectIdentifier(s)] == nil {
                    watches[ObjectIdentifier(s)] = s.observe(\.scrollerStyle) { sv, _ in
                        if sv.scrollerStyle != .overlay { sv.scrollerStyle = .overlay }
                    }
                }
                s.autohidesScrollers = true
                s.hasHorizontalScroller = false
            }
        }

        private static func scrollViews(in v: NSView) -> [NSScrollView] {
            var out: [NSScrollView] = []
            if let s = v as? NSScrollView { out.append(s) }
            for sub in v.subviews { out += scrollViews(in: sub) }
            return out
        }

        deinit { if let token { NotificationCenter.default.removeObserver(token) } }
    }
}

/// Makes every scroll view in the app start out with the overlay style, so the list never lays out
/// once with a scroller column and then widens (a jump to the right when the queue opens).
extension NSScroller {
    @objc class func cdOverlayStyle() -> NSScroller.Style { .overlay }

    static let forceOverlay: Void = {
        guard let a = class_getClassMethod(NSScroller.self, #selector(getter: NSScroller.preferredScrollerStyle)),
              let b = class_getClassMethod(NSScroller.self, #selector(NSScroller.cdOverlayStyle)) else { return }
        method_exchangeImplementations(a, b)
    }()
}
