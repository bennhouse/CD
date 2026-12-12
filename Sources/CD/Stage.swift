import AppKit
import SwiftUI

// The window: the disc column, and the queue to its right while music plays.
//
// Showing the queue makes the window wider by the queue's width (and narrower again when it goes).
// During that animation the disc column keeps its width, so nothing inside it moves: the window
// edge simply uncovers (or covers) the queue. Only when the window can't grow (full screen, or no
// room on the screen) does the column make room instead, with a SwiftUI animation.

/// Sizes of the interface, 30% smaller than CD 1.0 (texts and buttons keep their size).
enum Metrics {
    static let queueWidth: CGFloat = 250
    /// The disc column the window aims for while the queue is open (it grows only up to this).
    static let preferredColumn: CGFloat = 390
    /// The title bar needs this much for the volume and the four transport buttons.
    static let minColumn: CGFloat = 320
    static let minHeight: CGFloat = 345
    static let infoHeight: CGFloat = 72
    static let spacing: CGFloat = 12
    static let discMax: CGFloat = 300
    static let discMin: CGFloat = 132
    /// How far around the disc's square the pointer still counts as hovering it.
    static let hoverMargin: CGFloat = 48
    /// The equalizer panel below the disc (the window grows by this much to show it).
    static let eqHeight: CGFloat = 142
    /// Largest disc column and disc stage: past these the disc is already at its largest, so a bigger
    /// window would only add empty black.
    static let maxColumn: CGFloat = 520
    static let maxStage: CGFloat = 480
    /// Bottom strip of the disc column kept for the EQ button: the disc and its texts are centred
    /// above it, so the data line never reaches the button or the panel, whatever the height.
    static let chipRow: CGFloat = 30
    /// Below this window width previous and next leave the title bar (it would otherwise overflow into
    /// a » menu): the volume and play/pause always stay. Measured: the full bar needs 346 pt.
    static let fullToolbarWidth: CGFloat = 352
}

@MainActor
final class WindowSizer: ObservableObject {
    static let shared = WindowSizer()
    weak var window: NSWindow? {
        didSet {
            guard let window, window !== oldValue else { return }
            installLimiter(on: window)
            applyMaxSize()
            // A frame restored after launch, or a size set from outside (accessibility, scripts), may go
            // past the limit: bring it back as soon as it happens.
            NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated {
                    WindowSizer.shared.applyMaxSize(animated: false)
                    WindowSizer.shared.updateToolbar()
                }
            }
            updateToolbar()
            // SwiftUI puts the window's content max back to "unlimited" whenever it updates the minimum
            // (play, the panel, the end of an animation): the limit is set again as a drag begins.
            NotificationCenter.default.addObserver(forName: NSWindow.willStartLiveResizeNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { if let w = WindowSizer.shared.window { WindowSizer.shared.installLimiter(on: w) }; WindowSizer.shared.applyMaxSize(animated: false) }
            }
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { WindowSizer.shared.collapseForSave() }
            }
        }
    }
    /// The disc column's width while the queue comes or goes (animated); free otherwise.
    @Published private(set) var column: CGFloat = 0
    @Published private(set) var columnLocked = false
    /// The queue takes part in the layout (it may still be fading in or out).
    /// The title bar is too narrow for previous and next.
    @Published private(set) var compactToolbar = false
    @Published private(set) var queueShown = false { didSet { if queueShown != oldValue { applyMaxSize() } } }
    @Published private(set) var queueOpacity: Double = 0
    /// How much the window grew to make room for the queue (given back when it goes).
    private var expanded: CGFloat = 0
    private var generation = 0

    // The equalizer panel works the same way, downwards: the window grows by the panel's height while
    // the disc stage keeps its height, so the window's lower edge uncovers the panel and nothing above
    // it moves. Where the window can't grow, the stage makes room instead.
    /// The panel is open (or opening).
    @Published private(set) var eqOpen = false
    /// The panel takes part in the layout (it may still be fading in or out).
    @Published private(set) var eqShown = false { didSet { if eqShown != oldValue { applyMaxSize() } } }
    @Published private(set) var eqOpacity: Double = 0
    /// The disc stage's height while the panel comes or goes; free otherwise.
    @Published private(set) var stage: CGFloat = 0
    @Published private(set) var stageLocked = false
    private var eqExpanded: CGFloat = 0
    private var eqGeneration = 0
    /// Height of the content (below the title bar), as last laid out.
    var contentHeight: CGFloat = 0
    /// Where a running frame animation ends, so that a second one (width and height) composes with it.
    private var frameTarget: NSRect?
    private var frameEnds: CFTimeInterval = 0

    /// Quick start, long soft landing; the same curve for the window frame and the layout inside it.
    private static let duration = 0.46
    private static var animation: Animation { .timingCurve(0.32, 0, 0.12, 1, duration: duration) }

    var minWidth: CGFloat { Metrics.minColumn + (queueShown && !columnLocked ? Metrics.queueWidth : 0) }
    /// The largest content: the disc column and stage at their largest, plus the queue and the panel
    /// while they are shown (so the window can still grow to show them).
    var maxWidth: CGFloat { Metrics.maxColumn + (queueShown ? Metrics.queueWidth : 0) }
    var maxHeight: CGFloat { Metrics.maxStage + (eqShown ? Metrics.eqHeight : 0) }


    /// Sets the window's largest frame from the content's, and brings back a window that is larger
    /// (an old saved frame, or one left large when the queue or the panel went).
    func updateToolbar() {
        guard let w = window else { return }
        let compact = w.frame.width < Metrics.fullToolbarWidth
        guard compact != compactToolbar else { return }
        withAnimation(.timingCurve(0.3, 0, 0.2, 1, duration: 0.3)) { compactToolbar = compact }
    }

    private var limiter: ResizeLimiter?
    /// Wraps the window delegate (again whenever SwiftUI replaces it) so drags stop at the largest size.
    func installLimiter(on w: NSWindow) {
        guard !(w.delegate is ResizeLimiter) else { return }
        let l = ResizeLimiter(inner: w.delegate)
        l.limit = { [weak self, weak w] in
            guard let self, let w else { return NSSize(width: 1e6, height: 1e6) }
            let bar = max(0, w.frame.height - w.contentLayoutRect.height)
            return NSSize(width: self.maxWidth, height: self.maxHeight + bar)
        }
        limiter = l
        w.delegate = l
    }

    func applyMaxSize(animated: Bool = true) {
        guard let w = window else { return }
        let bar = max(0, w.frame.height - w.contentLayoutRect.height)
        let maxFrame = NSSize(width: maxWidth, height: maxHeight + bar)
        // The limit a live resize obeys (contentMaxSize wins over maxSize, so both). Set here rather than
        // through SwiftUI's contentSize resizability: that one counts a 76 pt title bar (empty bands past
        // the content) and re-sizes the window itself whenever the limits change, fighting the panel's
        // own frame animation (a hitch on opening and closing the equalizer).
        func enforce() {
            if w.contentMaxSize != maxFrame { w.contentMaxSize = maxFrame }
            if w.maxSize != maxFrame { w.maxSize = maxFrame }
        }
        enforce()
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                enforce()
                Snapshots.log("max: drag limit \(w.contentMaxSize) frame \(w.frame.size) bar \(bar)")
            }
        }
        // While the user drags, never snap the frame here: the limit above stops the drag.
        guard !w.inLiveResize else { return }
        guard !w.styleMask.contains(.fullScreen) else { return }
        var f = w.frame
        guard f.width > maxFrame.width + 0.5 || f.height > maxFrame.height + 0.5 else { return }
        // Keep the top edge where it is.
        let top = f.maxY
        f.size = NSSize(width: min(f.width, maxFrame.width), height: min(f.height, maxFrame.height))
        f.origin.y = top - f.height
        if animated && w.isVisible {
            w.setFrame(f, display: true, animate: true)
        } else {
            // From a resize notification: on the next turn, not inside AppKit's own resize.
            DispatchQueue.main.async { w.setFrame(f, display: true) }
        }
    }
    var minHeight: CGFloat { Metrics.minHeight + (eqShown && !stageLocked ? Metrics.eqHeight : 0) }

    /// The queue opens beside the disc. It first takes the room the window already has; the window grows
    /// only by what is missing to reach a comfortable size (disc column + queue), and gives exactly that
    /// back when the queue goes.
    func setQueue(_ show: Bool) {
        guard show != queueShown || columnLocked else { return }
        generation += 1
        let gen = generation
        let q = Metrics.queueWidth
        guard let w = window, let content = w.contentView else {
            queueShown = show
            queueOpacity = show ? 1 : 0
            return
        }
        let cw = content.bounds.width
        let current = columnLocked ? column : cw - (queueShown ? q : 0)
        Snapshots.log("setQueue(\(show)) cw=\(cw) frame=\(w.frame.width) expanded=\(expanded) locked=\(columnLocked) shown=\(queueShown)")
        var f = frameTarget ?? w.frame
        let screen = w.screen?.visibleFrame ?? f
        // Not isZoomed: a window at its largest size counts as zoomed, and would then never grow.
        let canResize = !w.styleMask.contains(.fullScreen)
        // Start from where the column is now, without animation.
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            column = current
            columnLocked = true
            if show { queueShown = true }
        }
        // Publishing that may run SwiftUI's change handlers right away, and so another window change
        // (the equalizer's): take the frame only now, so both changes add up.
        f = frameTarget ?? w.frame
        if show {
            var target = max(cw, Metrics.preferredColumn + q)
            if !canResize { target = cw }
            target = min(target, cw + max(0, screen.width - f.width))
            let grow = max(0, target - cw)
            expanded = grow
            withAnimation(Self.animation) { column = max(Metrics.minColumn, target - q) }
            withAnimation(.easeOut(duration: 0.32).delay(0.08)) { queueOpacity = 1 }
            if grow > 0 {
                f.size.width += grow
                if f.maxX > screen.maxX { f.origin.x = max(screen.minX, screen.maxX - f.width) }
                animate(w, to: f) {}
            }
            whenSettled {
                if self.generation == gen { self.columnLocked = false }
            }
        } else {
            let shrink = canResize ? min(expanded, max(0, cw - Metrics.minColumn)) : 0
            expanded = 0
            withAnimation(.easeIn(duration: 0.18)) { queueOpacity = 0 }
            withAnimation(Self.animation) { column = cw - shrink }
            if shrink > 0 {
                f.size.width -= shrink
                animate(w, to: f) {}
            }
            whenSettled {
                guard self.generation == gen else { return }
                self.queueShown = false
                self.columnLocked = false
            }
        }
    }

    func toggleEQ() { setEQ(!eqOpen) }

    /// Opens or closes the equalizer panel below the disc. Only the layout changes: the audio never
    /// hears about it.
    func setEQ(_ show: Bool) {
        guard show != eqOpen else { return }
        eqOpen = show
        eqGeneration += 1
        let gen = eqGeneration
        let p = Metrics.eqHeight
        guard let w = window, contentHeight > 0 else {
            eqShown = show
            eqOpacity = show ? 1 : 0
            return
        }
        let current = stageLocked ? stage : contentHeight - (eqShown ? p : 0)
        var f = frameTarget ?? w.frame
        let screen = w.screen?.visibleFrame ?? f
        // Not isZoomed: a window at its largest size counts as zoomed, and would then never grow.
        let canResize = !w.styleMask.contains(.fullScreen)
        Snapshots.log("setEQ(\(show)) h=\(contentHeight) stage=\(current) frame=\(f.height) expanded=\(eqExpanded)")
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            stage = current
            stageLocked = true
            if show { eqShown = true }
        }
        // See setQueue: the frame is taken after publishing, so a change made meanwhile is kept.
        f = frameTarget ?? w.frame
        if show {
            let grow = canResize ? min(p, max(0, screen.height - f.height)) : 0
            eqExpanded = grow
            // What the window can't add, the stage gives up.
            if grow < p { withAnimation(Self.animation) { stage = max(Metrics.minHeight, current + grow - p) } }
            withAnimation(.easeOut(duration: 0.3).delay(0.1)) { eqOpacity = 1 }
            if grow > 0 {
                // Down from the top edge; up only if the screen ends first.
                f.origin.y -= grow
                f.size.height += grow
                if f.minY < screen.minY { f.origin.y = screen.minY }
                animate(w, to: f) {}
            }
            whenSettled {
                if self.eqGeneration == gen { self.stageLocked = false }
            }
        } else {
            let shrink = canResize ? eqExpanded : 0
            eqExpanded = 0
            withAnimation(.easeIn(duration: 0.16)) { eqOpacity = 0 }
            if shrink < p { withAnimation(Self.animation) { stage = current + p - shrink } }
            if shrink > 0 {
                f.origin.y += shrink
                f.size.height -= shrink
                animate(w, to: f) {}
            }
            whenSettled {
                guard self.eqGeneration == gen else { return }
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) {
                    self.eqShown = false
                    self.stageLocked = false
                }
            }
        }
    }

    /// Runs `block` once the layout animation and any window frame animation are over.
    private func whenSettled(_ block: @escaping @MainActor () -> Void) {
        let wait = max(Self.duration, frameEnds - CACurrentMediaTime()) + 0.02
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            MainActor.assumeIsolated {
                if CACurrentMediaTime() + 0.005 < self.frameEnds { self.whenSettled(block) } else { block() }
            }
        }
    }

    /// Quitting or closing with the queue open: give back what the window grew for it first, so the saved
    /// frame is the window without the queue.
    func collapseForSave() {
        guard queueShown || eqShown, let w = window, !w.styleMask.contains(.fullScreen) else { return }
        var f = frameTarget ?? w.frame
        // The window is going away: hide it first so the panels never visibly fold up before it closes.
        w.alphaValue = 0
        if queueShown { f.size.width = max(Metrics.minColumn, f.width - expanded) }
        if eqShown { f.origin.y += eqExpanded; f.size.height -= eqExpanded }
        generation += 1
        expanded = 0
        queueShown = false
        queueOpacity = 0
        columnLocked = false
        eqGeneration += 1
        eqExpanded = 0
        eqOpen = false
        eqShown = false
        eqOpacity = 0
        stageLocked = false
        frameTarget = nil
        w.setFrame(f, display: false)
        w.saveFrame(usingName: w.frameAutosaveName)
    }

    /// One frame animation at a time: a new one (the queue's width, the equalizer's height) takes over
    /// from wherever the window is, towards the combined target. Two NSWindow animator animations
    /// would run side by side and fight over the frame.
    private let animator = FrameAnimator(duration: duration, curve: (0.32, 0, 0.12, 1))

    private func animate(_ w: NSWindow, to f: NSRect, done: @escaping @MainActor () -> Void) {
        frameTarget = f
        frameEnds = CACurrentMediaTime() + Self.duration
        animator.run(w, to: f) {
            if self.frameTarget == f { self.frameTarget = nil }
            done()
        }
    }
}

/// Animates a window's frame on the display's refresh, along a cubic Bézier timing curve.
@MainActor
final class FrameAnimator: NSObject {
    private let duration: Double
    private let curve: UnitBezier
    private var link: CADisplayLink?
    private weak var window: NSWindow?
    private var from = NSRect.zero, to = NSRect.zero
    private var start: CFTimeInterval = 0
    private var done: (@MainActor () -> Void)?

    init(duration: Double, curve: (Double, Double, Double, Double)) {
        self.duration = duration
        self.curve = UnitBezier(curve.0, curve.1, curve.2, curve.3)
    }

    func run(_ w: NSWindow, to f: NSRect, done: @escaping @MainActor () -> Void) {
        window = w
        from = w.frame
        to = f
        start = CACurrentMediaTime()
        self.done = done
        if link == nil, let v = w.contentView {
            let l = v.displayLink(target: self, selector: #selector(tick(_:)))
            l.add(to: .main, forMode: .common)
            link = l
        }
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard let w = window else { stop(); return }
        let p = min(1, (CACurrentMediaTime() - start) / duration)
        let e = CGFloat(curve.y(atX: p))
        func lerp(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (a + (b - a) * e).rounded() }
        let f = p >= 1 ? to : NSRect(x: lerp(from.minX, to.minX), y: lerp(from.minY, to.minY),
                                     width: lerp(from.width, to.width), height: lerp(from.height, to.height))
        if f != w.frame { w.setFrame(f, display: true) }
        if p >= 1 {
            if w.frame != to { Snapshots.log("frame animation ended at \(w.frame), wanted \(to); min content \(w.contentMinSize)") }
            stop()
        }
    }

    private func stop() {
        link?.invalidate()
        link = nil
        let d = done
        done = nil
        d?()
    }
}

/// CSS-style cubic Bézier easing from (0, 0) to (1, 1).
struct UnitBezier {
    let cx, bx, ax, cy, by, ay: Double
    init(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) {
        cx = 3 * x1; bx = 3 * (x2 - x1) - cx; ax = 1 - cx - bx
        cy = 3 * y1; by = 3 * (y2 - y1) - cy; ay = 1 - cy - by
    }
    private func x(_ t: Double) -> Double { ((ax * t + bx) * t + cx) * t }
    private func dx(_ t: Double) -> Double { (3 * ax * t + 2 * bx) * t + cx }
    func y(atX x0: Double) -> Double {
        var t = x0
        for _ in 0..<8 {
            let e = x(t) - x0
            if abs(e) < 1e-6 { break }
            let d = dx(t)
            if abs(d) < 1e-6 { break }
            t -= e / d
        }
        if abs(x(t) - x0) > 1e-4 {   // bisection fallback
            var lo = 0.0, hi = 1.0
            t = x0
            for _ in 0..<30 { if x(t) < x0 { lo = t } else { hi = t }; t = (lo + hi) / 2 }
        }
        let tt = min(1, max(0, t))
        return ((ay * tt + by) * tt + cy) * tt
    }
}

/// Hands the hosting NSWindow to the sizer.
struct WindowAccessor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ v: NSView, context: Context) {}
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // The window is black whatever the system appearance: the title bar too must draw in dark
            // mode, or in light mode its buttons come out dark grey on black.
            window?.appearance = NSAppearance(named: .darkAqua)
            // Black behind everything: no grey band can ever show around the content.
            window?.backgroundColor = .black
            MainActor.assumeIsolated { WindowSizer.shared.window = window }
        }
    }
}

struct ContentView: View {
    @ObservedObject private var player = Player.shared
    @ObservedObject private var sizer = WindowSizer.shared
    @State private var dropTargeted = false

    var body: some View {
        GeometryReader { geo in
            let col = sizer.columnLocked ? sizer.column : max(Metrics.minColumn, geo.size.width - (sizer.queueShown ? Metrics.queueWidth : 0))
            let stage = sizer.stageLocked ? sizer.stage : geo.size.height - (sizer.eqShown ? Metrics.eqHeight : 0)
            ZStack(alignment: .topLeading) {
                DiscStage()
                    .frame(width: col, height: stage)
                // EQ in the column's bottom-left corner: never moved by the texts above it.
                if !player.tracks.isEmpty {
                    EQChip()
                        .padding(.leading, 10)
                        .padding(.bottom, 8)
                        .frame(width: col, height: stage, alignment: .bottomLeading)
                        .transition(.opacity)
                }
                if sizer.eqShown {
                    EQPanel()
                        .frame(width: col, height: Metrics.eqHeight)
                        .offset(y: stage)
                        .opacity(sizer.eqOpacity)
                        .allowsHitTesting(sizer.eqOpen)
                }
                QueuePanel()
                    .frame(width: Metrics.queueWidth, height: geo.size.height)
                    .offset(x: col)
                    .opacity(sizer.queueOpacity)
                    .allowsHitTesting(sizer.queueShown)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .animation(.easeInOut(duration: 0.3), value: player.tracks.isEmpty)
            .mask { Rectangle().padding(.top, -120) }   // open above: the shadow fades under the title bar
            // Separates the title bar from the body, like the lines beside the queue and above the EQ.
            .overlay(alignment: .top) { Hairline().allowsHitTesting(false) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sizer.contentHeight = $0 }
        .frame(minWidth: sizer.minWidth, minHeight: sizer.minHeight)
        // All black, title bar included: no separate bar and body.
        .background(Color.black.ignoresSafeArea())
        .toolbarBackground(.hidden, for: .windowToolbar)
        // The whole window in dark mode (title bar included), whatever the system uses.
        .preferredColorScheme(.dark)
        .background(WindowAccessor())
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.6), lineWidth: 2)
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            Actions.load(providers)
            return true
        }
        .onChange(of: player.queueVisible) { _, v in sizer.setQueue(v) }
        // The accent colour follows the CD; grey with no CD. SwiftUI colours here: an NSColor tint can
        // come out wrong on the switch.
        .tint(player.accent?.color ?? (player.tracks.isEmpty ? Color.gray : Color.accentColor))
        .toolbar {
            ToolbarItem(placement: .automatic) {
                VolumeSlider()
            }
            // Flexible space: volume on the left, the transport on the right.
            ToolbarItem(placement: .automatic) { Spacer() }
            ToolbarItemGroup(placement: .automatic) {
                // Too narrow for all three: previous and next go, play/pause and the volume stay.
                if !sizer.compactToolbar {
                    Button { player.previous() } label: { Image(systemName: "backward.fill").toolbarIcon() }
                        .disabled(player.state == .stopped)
                        .accessibilityLabel("Previous Track")
                        .transition(.opacity)
                }
                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.state == .playing ? "pause.fill" : "play.fill").toolbarIcon()
                        .frame(width: 22)
                }
                    .disabled(player.tracks.isEmpty)
                    .accessibilityLabel(player.state == .playing ? "Pause" : "Play")
                if !sizer.compactToolbar {
                    Button { player.skip() } label: { Image(systemName: "forward.fill").toolbarIcon() }
                        .disabled(player.state == .stopped)
                        .accessibilityLabel("Next Track")
                        .transition(.opacity)
                }
            }
        }
    }
}

/// A plain volume slider: full (the standard level) to silent, its filled part in the CD's colour.
/// An AppKit view, because in a title bar a drag on a SwiftUI view moves the window instead.
struct VolumeSlider: NSViewRepresentable {
    @ObservedObject private var player = Player.shared

    func makeNSView(context: Context) -> VolumeSliderView {
        let v = VolumeSliderView()
        v.onChange = { value in MainActor.assumeIsolated { Player.shared.volume = value } }
        return v
    }

    func updateNSView(_ v: VolumeSliderView, context: Context) {
        v.value = player.volume
        v.accent = player.tint
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: VolumeSliderView, context: Context) -> CGSize? {
        CGSize(width: VolumeSliderView.width + 12, height: 22)
    }
}

final class VolumeSliderView: NSView {
    static let width: CGFloat = 96
    private let knob: CGFloat = 11
    var onChange: ((Double) -> Void)?
    var value: Double = 1 { didSet { if value != oldValue { needsDisplay = true } } }
    var accent: NSColor = .controlAccentColor { didSet { needsDisplay = true } }
    private var dragging = false

    override var mouseDownCanMoveWindow: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: Self.width + 12, height: 22) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var track: NSRect {
        NSRect(x: (bounds.width - Self.width) / 2, y: 0, width: Self.width, height: bounds.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = track
        let travel = t.width - knob
        let x = t.minX + CGFloat(value) * travel
        let midY = bounds.midY
        let active = window?.isKeyWindow ?? true
        NSColor.labelColor.withAlphaComponent(0.14).setFill()
        NSBezierPath(roundedRect: NSRect(x: t.minX, y: midY - 1.5, width: t.width, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
        (active ? accent : NSColor.secondaryLabelColor.withAlphaComponent(0.6)).setFill()
        NSBezierPath(roundedRect: NSRect(x: t.minX, y: midY - 1.5, width: x - t.minX + knob / 2, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
        let k = NSRect(x: x, y: midY - knob / 2, width: knob, height: knob)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow()
        sh.shadowColor = NSColor.black.withAlphaComponent(dragging ? 0.3 : 0.2)
        sh.shadowBlurRadius = dragging ? 2.5 : 1.5
        sh.shadowOffset = NSSize(width: 0, height: -0.5)
        sh.set()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: k).fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor.black.withAlphaComponent(0.12).setStroke()
        let ring = NSBezierPath(ovalIn: k.insetBy(dx: 0.25, dy: 0.25))
        ring.lineWidth = 0.5
        ring.stroke()
    }

    private func set(from event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let t = track
        let v = Double(min(1, max(0, (p.x - t.minX - knob / 2) / (t.width - knob))))
        value = v
        onChange?(v)
    }

    override func mouseDown(with event: NSEvent) { dragging = true; set(from: event) }
    override func mouseDragged(with event: NSEvent) { set(from: event) }
    override func mouseUp(with event: NSEvent) { dragging = false; needsDisplay = true }
    override func scrollWheel(with event: NSEvent) {
        let d = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 200 : event.scrollingDeltaY / 20
        let v = min(1, max(0, value + Double(d)))
        value = v
        onChange?(v)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.addObserver(self, selector: #selector(redraw), name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(redraw), name: NSWindow.didResignKeyNotification, object: window)
    }
    @objc private func redraw() { needsDisplay = true }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { "Volume" }
    override func accessibilityValue() -> Any? { NSNumber(value: value) }
    override func accessibilityPerformIncrement() -> Bool { value = min(1, value + 0.1); onChange?(value); return true }
    override func accessibilityPerformDecrement() -> Bool { value = max(0, value - 0.1); onChange?(value); return true }
}

/// What the stage shows for one album: its disc and the lines below it.
struct AlbumCard: Identifiable {
    let id: UUID
    let cover: CGImage?
    let title: String
    let subtitle: String?
    let details: String?
    /// Only the essentials (tracks, length); the full line shows while the texts are hovered.
    var brief: String? = nil
    let isEmpty: Bool

    static let empty = AlbumCard(id: UUID(), cover: nil, title: "No Album",
                                 subtitle: "Drop a folder of music here, or click the disc.", details: nil, isEmpty: true)

    @MainActor
    static func from(_ p: Player) -> AlbumCard {
        guard !p.tracks.isEmpty else { return .empty }
        var parts = ["\(p.tracks.count) \(p.tracks.count == 1 ? "track" : "tracks")", Format.long(p.totalDuration)]
        if p.discCount > 1 { parts.insert("\(p.discCount) discs", at: 0) }
        let brief = parts.joined(separator: " · ")
        if let f = p.formatSummary { parts.append(f) }
        return AlbumCard(id: p.albumToken, cover: p.cover, title: p.albumTitle ?? "Unknown Album",
                         subtitle: [p.albumArtist, p.year].compactMap { $0 }.joined(separator: " · ").nilIfEmpty,
                         details: parts.joined(separator: " · "), brief: brief, isEmpty: false)
    }
}

/// The disc and the album, always at the same place in the column.
/// A new album: the old disc leaves to the left, the new one rises from below the window and, as its
/// lower edge passes over the text area, uncovers the new title. Hovering the stopped disc offers to
/// change it: the disc darkens and moves a little to the left; a click opens another folder.
struct DiscStage: View {
    @ObservedObject private var player = Player.shared
    @State private var card = AlbumCard.empty
    @State private var leaving: AlbumCard?
    @State private var arrive: CGFloat = 1
    @State private var leave: CGFloat = 0
    /// The pointer is over the disc's area. Only where the pointer is: what that shows depends on
    /// the player's state at every moment (see `controls`), so a pause under the pointer brings the
    /// buttons back at once, however often it happens.
    @State private var hover = false
    /// The corner buttons and the lift: the pointer is over a CD that isn't playing.
    private var controls: Bool { hover && player.state != .playing }
    /// Test aid: after a simulated hover (CD_ACTIONS hover/unhover) the real pointer, which is elsewhere,
    /// no longer counts.
    @State private var debugHover = false
    /// Hovering the texts below the disc shows the full technical line.
    @State private var infoHover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The album whose CD is rising in (its disc runs the entrance once).
    @State private var entering: UUID?

    var body: some View {
        GeometryReader { geo in
            // The EQ button's strip at the bottom is never used by the disc or its texts.
            let usable = geo.size.height - Metrics.chipRow
            let side = max(Metrics.discMin, min(Metrics.discMax, min(geo.size.width - 36, usable - Metrics.infoHeight - Metrics.spacing - 24)))
            let top = max(8, (usable - side - Metrics.spacing - Metrics.infoHeight) / 2)
            // From its place to just below the bottom of the window.
            let travel = geo.size.height - top + 12
            ZStack(alignment: .top) {
                // The housing: the empty, frosted disc the CDs go into. It never moves, lifts or casts a shadow.
                Housing(side: side)
                // Keyed by album, so the disc that leaves is the very view that was on screen (same angle).
                ForEach([leaving, card].compactMap { $0 }) { c in
                    let isCurrent = c.id == card.id
                    // A CD with a cover moves in Core Animation (its own layers); SwiftUI moves the rest.
                    let layered = c.cover != nil
                    // The empty card ("No Album") doesn't slide out: it just fades where it is.
                    let fadeOnly = !isCurrent && c.isEmpty
                    let exitDistance = geo.size.width / 2 + side / 2 + 30
                    VStack(spacing: Metrics.spacing) {
                        disc(c, side: side, current: isCurrent,
                             enterFrom: isCurrent && entering == c.id ? travel : nil,
                             exitBy: isCurrent ? nil : exitDistance)
                            .offset(y: isCurrent && !layered ? (1 - arrive) * travel : 0)
                            .offset(x: !isCurrent && !layered ? -leave * exitDistance : 0)
                            .opacity(!isCurrent && !layered ? 1 - Double(leave) * 0.4 : 1)
                        info(c, current: isCurrent)
                            .frame(width: max(side + 60, 300), height: Metrics.infoHeight, alignment: .top)
                            .contentShape(Rectangle())
                            .onHover { h in
                                guard isCurrent else { return }
                                withAnimation(.timingCurve(0.3, 0, 0.2, 1, duration: 0.32)) { infoHover = h }
                            }
                            // The new title is uncovered from the disc's lower edge down as the disc rises past it.
                            .mask(alignment: .top) {
                                Rectangle()
                                    .frame(height: Metrics.infoHeight + travel + 40)
                                    .offset(y: isCurrent ? -Metrics.spacing + (1 - arrive) * travel : -Metrics.spacing)
                            }
                            .offset(x: isCurrent || fadeOnly ? 0 : -leave * exitDistance)
                            .opacity(isCurrent ? 1 : fadeOnly ? 1 - Double(min(1, leave * 2.5)) : 1 - Double(leave) * 0.4)
                    }
                    .zIndex(isCurrent ? 1 : 0)
                }
                // Hover anywhere around the disc (its square plus a wide margin), whatever is in it: the CD
                // lifts and the corner buttons appear. No tooltips here. A click on the CD plays or pauses it; on the empty housing it opens a
                // folder too.
                let canChange = player.state != .playing
                let margin = Metrics.hoverMargin
                ZStack(alignment: .center) {
                    Color.clear
                        .frame(width: side, height: side)
                        .contentShape(DiscShape(), eoFill: true)
                        // Click the CD to play it (and again to pause); click the empty housing to open one.
                        .onTapGesture {
                            if card.isEmpty { if canChange { Actions.open() } } else { player.togglePlayPause() }
                        }
                        .accessibilityElement()
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel(card.isEmpty ? "Open Album" : (player.state == .playing ? "Pause" : "Play"))
                        .overlay(alignment: .topLeading) {
                            CornerButton(symbol: card.isEmpty ? "folder" : "arrow.triangle.2.circlepath", shown: controls, delay: 0) {
                                Actions.open()
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if !card.isEmpty {
                                CornerButton(symbol: "xmark", shown: controls, delay: 0.04) { player.eject() }
                            }
                        }
                }
                .frame(width: side + 2 * margin, height: side + 2 * margin)
                .contentShape(Rectangle())
                .onHover { h in if !debugHover { withAnimation(.timingCurve(0.3, 0, 0.2, 1, duration: 0.3)) { hover = h } } }
                .padding(.top, -margin)
                .zIndex(2)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            .padding(.top, top)
        }
        // Clipped at the sides and bottom (CDs come and go there), but open above, so the shadow
        // fades out under the title bar instead of stopping on a straight edge.
        .mask { Rectangle().padding(.top, -120) }
        .onAppear {
            card = AlbumCard.from(player)
            // Test aid: CD_INFOHOVER=<seconds> hovers the texts below the disc after that long.
            if let t = ProcessInfo.processInfo.environment["CD_INFOHOVER"].flatMap(Double.init) {
                DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                    withAnimation(.timingCurve(0.3, 0, 0.2, 1, duration: 0.32)) { infoHover = true }
                }
            }
        }
        .onChange(of: player.albumToken) { _, _ in swap(to: AlbumCard.from(player)) }
        .onReceive(NotificationCenter.default.publisher(for: .cdDebugHover)) { n in
            debugHover = true
            withAnimation(.smooth(duration: 0.28)) { hover = n.object as? Bool ?? false }
        }
    }

    private func swap(to new: AlbumCard) {
        // Reduce Motion: no discs flying in and out, the new album simply fades in over the old.
        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.3)) {
                leaving = nil; leave = 0; card = new; arrive = 1; entering = nil
            }
            return
        }
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            leaving = card
            leave = 0
            card = new
            arrive = 0
            entering = new.id
        }
        let old = leaving?.id
        // Next frame, from those starting values: the old disc speeds away, the new one comes in fast
        // and lands softly.
        DispatchQueue.main.async {
            withAnimation(Swap.animation(Swap.exitCurve, Swap.exitDuration)) { leave = 1 }
            withAnimation(Swap.animation(Swap.enterCurve, Swap.enterDuration).delay(Swap.enterDelay)) { arrive = 1 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if leaving?.id == old { leaving = nil } }
        }
    }

    /// A CD: the cover on a disc, lifted while hovered.
    /// The empty card has no CD: only the housing shows.
    @ViewBuilder
    private func disc(_ c: AlbumCard, side: CGFloat, current: Bool, enterFrom: CGFloat?, exitBy: CGFloat?) -> some View {
        // Shadow and lift only while hovered: never at rest, never on a CD that is leaving.
        let lifted = current && controls
        if let cover = c.cover {
            DiscView(cover: cover, spinning: current && player.state == .playing, lifted: lifted, animateLift: current,
                     label: "", enterFrom: enterFrom, exitBy: exitBy)
                .frame(width: side, height: side)
                .opacity(current && player.missing ? 0.45 : 1)
                .animation(.easeInOut(duration: 0.35), value: player.missing)
                .allowsHitTesting(false)
        } else if !c.isEmpty {
            // An album without a cover: a plain light disc, which lifts like the others.
            DiscShape().fill(Color(nsColor: .controlBackgroundColor), style: FillStyle(eoFill: true))
                .overlay(DiscShape().stroke(Color.primary.opacity(0.1), lineWidth: 1))
                .shadow(color: Color(white: 0.72).opacity(lifted || player.state == .playing ? 0.28 : 0.28 * 0.45), radius: 34, y: 8)
                .animation(.timingCurve(0.3, 0, 0.2, 1, duration: 0.45), value: player.state == .playing)
                .scaleEffect(lifted ? DiscNSView.liftScale : 1)
                .animation(.timingCurve(0.3, 0, 0.2, 1, duration: 0.3), value: lifted)
                .transaction { if !current { $0.animation = nil } }
                .frame(width: side, height: side)
                .allowsHitTesting(false)
        } else {
            Color.clear.frame(width: side, height: side)
        }
    }

    /// Below the disc: the album while the CD is still. Once it plays, the track takes the first line
    /// and the album moves to the second, before the artist. Texts change in place, never moving: the
    /// old one fades out blurring, the new one fades in coming into focus.
    private func info(_ c: AlbumCard, current: Bool) -> some View {
        // The album's files can't be found (its disk was disconnected): said here, with a way to look again.
        let missing = current && !c.isEmpty && player.missing
        let track = current && player.state != .stopped ? player.current : nil
        let title = missing ? "Can't Find the Files" : track?.title ?? c.title
        let subtitle: String? = missing
            ? (player.volumeName.map { "“\($0)” isn't connected." } ?? "\(c.title) was moved or deleted.")
            : track != nil ? ([c.title] + [c.subtitle].compactMap { $0 }).joined(separator: " · ") : c.subtitle
        return VStack(spacing: 3) {
            BlurSwap(value: title) {
                HStack(spacing: 8) {
                    if missing {
                        Image(systemName: "externaldrive.badge.questionmark")
                            .font(.system(size: TypeScale.title - 3, weight: .semibold))
                            .foregroundStyle(Color.soft)
                    }
                    Text(title)
                        .font(.system(size: TypeScale.title, weight: .bold))
                        .foregroundStyle(Color.white.opacity(c.isEmpty ? 0.55 : 1))
                        .multilineTextAlignment(.center)
                        .lineLimit(1)
                }
            }
            if let s = subtitle {
                BlurSwap(value: s) {
                    Text(s).font(.system(size: c.isEmpty ? TypeScale.body : TypeScale.large)).tone(Color.soft).lineLimit(1)
                }
            }
            if missing {
                CheckAgainButton { player.checkFiles() }
                    .padding(.top, 4)
                    .transition(.blurFade.animation(.easeOut(duration: 0.3)))
            } else if let d = c.details {
                // At rest only the essentials. Hovered, the rest comes in on their right: the line is centred,
                // so the essentials glide left to make room while the new part fades in, quickly.
                let brief = c.brief ?? d
                let extra = d.hasPrefix(brief) ? String(d.dropFirst(brief.count)) : ""
                HStack(spacing: 0) {
                    Text(brief)
                    if current && infoHover && !extra.isEmpty {
                        Text(extra)
                            .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.18).delay(0.06)),
                                                    removal: .opacity.animation(.easeIn(duration: 0.1))))
                    }
                }
                .font(.system(size: TypeScale.body)).monospacedDigit().tone(Color.quiet).lineLimit(1)
                .fixedSize()
                .padding(.top, 2)
            }
        }
    }
}


/// "Check Again" below the disc when the album's files are missing. The arrow turns once per click.
struct CheckAgainButton: View {
    let action: () -> Void
    @State private var turns = 0.0
    @State private var hovered = false

    var body: some View {
        Button {
            withAnimation(.timingCurve(0.3, 0, 0.2, 1, duration: 0.6)) { turns += 1 }
            action()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: TypeScale.small, weight: .semibold))
                    .rotationEffect(.degrees(turns * 360))
                Text("Check Again")
                    .font(.system(size: TypeScale.body, weight: .medium))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 4)
            .background(Capsule().fill(.regularMaterial))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(hovered ? 0.22 : 0.12), lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(hovered ? Color.white : Color.soft)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovered = h } }
        .accessibilityHint("Looks for the album's files again")
    }
}

/// Where the CD goes: a frosted, recessed disc. It never moves, lifts or casts a shadow.
struct Housing: View {
    let side: CGFloat

    var body: some View {
        ZStack {
            DiscShape().fill(.regularMaterial, style: FillStyle(eoFill: true))
            // A faint inner edge: a hollow, not a raised disc.
            DiscShape().stroke(Color.primary.opacity(0.10), lineWidth: 1)
        }
        .frame(width: side, height: side)
    }
}

/// A round button in a corner of the disc's square. It comes in rising a little and coming into focus,
/// and leaves quicker, softening in place.
struct CornerButton: View {
    let symbol: String
    let shown: Bool
    let delay: Double
    let action: () -> Void
    @State private var pressedHover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
                .background(Circle().fill(.regularMaterial))
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(symbol == "xmark" ? "Eject" : symbol == "folder" ? "Open Album" : "Change Album")
        .foregroundStyle(pressedHover ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        .scaleEffect(pressedHover ? 1.06 : 1)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { pressedHover = h } }
        .opacity(shown ? 1 : 0)
        .blur(radius: shown ? 0 : 4)
        .offset(y: shown ? 0 : 5)
        .animation(shown ? .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.36).delay(0.06 + delay) : .easeIn(duration: 0.14), value: shown)
        .allowsHitTesting(shown)
        .padding(2)
    }
}


/// Shows `content` for the current `value`; when the value changes, the old text fades out blurring and
/// the new one fades in coming into focus, in the same place (no slide).
struct BlurSwap<Content: View>: View {
    let value: String
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            content()
                .id(value)
                .transition(reduceMotion ? .opacity.animation(.easeInOut(duration: 0.25)) :
                    .asymmetric(insertion: .blurFade.animation(.easeOut(duration: 0.42).delay(0.12)),
                                removal: .blurFade.animation(.easeIn(duration: 0.22))))
        }
        .animation(.easeInOut(duration: 0.4), value: value)
    }
}

struct BlurFadeModifier: ViewModifier {
    let hidden: Bool
    func body(content: Content) -> some View {
        content.opacity(hidden ? 0 : 1).blur(radius: hidden ? 7 : 0)
    }
}

extension AnyTransition {
    static var blurFade: AnyTransition { .modifier(active: BlurFadeModifier(hidden: true), identity: BlurFadeModifier(hidden: false)) }
}
