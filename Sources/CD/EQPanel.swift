import AppKit
import SwiftUI

/// "EQ" in the bottom-left corner of the player column, on its own so nothing moves it: lit in the
/// CD's colour while the equalizer changes the sound. A click opens or closes the panel below.
struct EQChip: View {
    @ObservedObject private var eq = Equalizer.shared
    @ObservedObject private var sizer = WindowSizer.shared
    @State private var hover = false

    var body: some View {
        HStack(spacing: 0) {
            Button { sizer.toggleEQ() } label: {
                Text("EQ")
                    .font(.system(size: TypeScale.body, weight: eq.active ? .semibold : .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.primary.opacity(hover ? 0.08 : 0)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(EQChipTone(active: eq.active, hover: hover))
            .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
            .animation(.easeInOut(duration: 0.2), value: eq.active)
            .accessibilityLabel(sizer.eqOpen ? "Hide Equalizer" : "Show Equalizer")
        }
    }
}

private struct EQChipTone: ViewModifier {
    let active: Bool
    let hover: Bool
    func body(content: Content) -> some View {
        if active { content.tone(.tint) } else { content.tone(hover ? Color.soft : Color.quiet) }
    }
}

/// The equalizer: an on/off switch, the level trim, and three bands. Every change goes straight to the
/// audio thread's targets (see Equalizer.swift); the panel coming and going is layout only.
struct EQPanel: View {
    @ObservedObject private var eq = Equalizer.shared
    @ObservedObject private var player = Player.shared
    /// The trim last shown, kept while the label fades out (so it never reads "0 dB").
    @State private var shownTrim: Double = Equalizer.shared.trim

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text("Equalizer").font(.system(size: TypeScale.large, weight: .semibold)).foregroundStyle(Color.white.opacity(0.92))
                Spacer(minLength: 6)
                // The level is lowered by the response's highest point, so boosts don't clip.
                Text(Self.dB(shownTrim))
                    .font(.system(size: TypeScale.body)).monospacedDigit().tone(Color.quiet)
                    .contentTransition(.identity)
                    .opacity(eq.on && eq.trim < 0 ? 1 : 0)
                    .animation(.easeInOut(duration: 0.2), value: eq.on && eq.trim < 0)
                    .accessibilityLabel("Level lowered so that boosts don't clip")
                    .onChange(of: eq.trim) { _, t in if t < 0 { shownTrim = t } }
                Toggle("Equalizer", isOn: Binding(get: { eq.on }, set: { eq.setOn($0) }))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                    .disabled(player.tracks.isEmpty)
            }
            .frame(height: 22)
            // Three knobs, side by side in the middle, however wide the window is.
            HStack(spacing: 18) {
                ForEach(EQBand.allCases, id: \.self) { b in
                    let g = eq.gains[b.rawValue]
                    VStack(spacing: 0) {
                        EQKnob(band: b)
                            .frame(width: EQKnobView.size, height: EQKnobView.size)
                            .padding(.bottom, 7)
                        Text(b.title).font(.system(size: TypeScale.body, weight: .medium))
                            .tone(Color.white.opacity(0.82))
                        // A band that changes the sound shows its value in the CD's colour.
                        Text(Self.dB(g))
                            .font(.system(size: TypeScale.small, weight: .medium)).monospacedDigit()
                            .tone(abs(g) >= 0.05 && eq.on ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.quiet))
                            .contentTransition(.identity)
                            .padding(.top, 2)
                            .animation(.easeInOut(duration: 0.2), value: abs(g) >= 0.05 && eq.on)
                    }
                    .frame(width: 80)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // On the window's black: a thin line above, no panel.
        .overlay(alignment: .top) { Hairline().padding(.horizontal, 12) }
    }

    static func dB(_ v: Double) -> String {
        if abs(v) < 0.05 { return "0 dB" }
        return (v > 0 ? "+" : "−") + String(format: "%.1f dB", abs(v))
    }
}

/// One band: a rotary knob. AppKit, like the volume: no SwiftUI re-layout while turning it, and a
/// drag never moves the window.
struct EQKnob: NSViewRepresentable {
    let band: EQBand
    @ObservedObject private var eq = Equalizer.shared
    @ObservedObject private var player = Player.shared

    func makeNSView(context: Context) -> EQKnobView {
        let v = EQKnobView()
        let band = band
        v.title = band.title
        v.onChange = { value in
            MainActor.assumeIsolated {
                let eq = Equalizer.shared
                // Turning a band while the equalizer is off turns it on: that's what turning it means.
                if !eq.on { eq.setOn(true) }
                eq.set(band, value)
            }
        }
        v.set(eq.gains[band.rawValue], animated: false)
        return v
    }

    func updateNSView(_ v: EQKnobView, context: Context) {
        if !v.dragging { v.set(eq.gains[band.rawValue], animated: v.window != nil) }
        // No CD: nothing to hear, so the knobs stay grey.
        v.lit = eq.on && !player.tracks.isEmpty
        v.accent = player.tint
    }
}

/// A knob with a little depth: a domed cap and its pointer, nothing around it. 270° of travel: 0 dB
/// straight up, −6 dB at the lower left, +6 dB at the lower right; the pointer takes the CD's colour
/// when the band is not at 0 dB. Dragging right (or up) turns it clockwise; ⌥ turns it slowly; a double click puts it
/// back at 0 dB, gliding.
final class EQKnobView: NSView {
    static let size: CGFloat = 46
    /// Points of drag for the whole range.
    private static let dragRange: CGFloat = 170
    var title = ""
    var onChange: ((Double) -> Void)?
    /// What the knob shows (dB). Follows the model, gliding when it jumps (a reset, a change from the menu).
    private(set) var value: Double = 0 { didSet { if value != oldValue { needsDisplay = true } } }
    var accent: NSColor = .controlAccentColor { didSet { if accent != oldValue { needsDisplay = true } } }
    var lit = true { didSet { if lit != oldValue { needsDisplay = true } } }
    private(set) var dragging = false { didSet { if dragging != oldValue { needsDisplay = true } } }
    private var glide: Timer?
    private var dragStart = NSPoint.zero
    private var dragValue = 0.0
    private var raw = 0.0

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isFlipped: Bool { false }

    private var range: ClosedRange<Double> { EQBand.range }
    /// Angle from 12 o'clock, clockwise, in radians (±135°).
    private func angle(_ v: Double) -> CGFloat {
        CGFloat((v - range.lowerBound) / (range.upperBound - range.lowerBound) * 270 - 135) * .pi / 180
    }

    /// Shows `v`; animated, the knob glides there in 0.22 s (ease out).
    func set(_ v: Double, animated: Bool) {
        guard v != value || glide != nil else { return }
        glide?.invalidate()
        glide = nil
        guard animated, abs(v - value) > 1.5 else { value = v; return }
        let from = value, t0 = CACurrentMediaTime(), d = 0.22
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let p = min(1, (CACurrentMediaTime() - t0) / d)
                self.value = from + (v - from) * (1 - pow(1 - p, 3))
                if p >= 1 { timer.invalidate(); self.glide = nil }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        glide = timer
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let active = (window?.isKeyWindow ?? true) && lit
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        let outer = min(bounds.width, bounds.height) / 2
        let capR = outer - 3

        let a1 = angle(value)

        // The cap, in the style of the rest of the window: flat, a faint fill on the black and a
        // hairline ring like the disc's. No dome, no shadow.
        let cap = CGRect(x: c.x - capR, y: c.y - capR, width: capR * 2, height: capR * 2)
        ctx.setFillColor(NSColor.white.withAlphaComponent(dragging ? 0.13 : 0.08).cgColor)
        ctx.fillEllipse(in: cap)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.24).cgColor)
        ctx.setLineWidth(0.75)
        ctx.strokeEllipse(in: cap.insetBy(dx: 0.375, dy: 0.375))
        _ = dark

        // The pointer: a short groove from near the edge towards the centre.
        let dir = CGPoint(x: sin(a1), y: cos(a1))
        let p0 = CGPoint(x: c.x + dir.x * capR * 0.40, y: c.y + dir.y * capR * 0.40)
        let p1 = CGPoint(x: c.x + dir.x * capR * 0.80, y: c.y + dir.y * capR * 0.80)
        ctx.setLineCap(.round)
        ctx.setLineWidth(2.5)
        ctx.setStrokeColor((active && abs(value) >= 0.05 ? accent : NSColor.white.withAlphaComponent(0.88)).cgColor)
        ctx.move(to: p0)
        ctx.addLine(to: p1)
        ctx.strokePath()
    }

    /// Sends a new value: 0.1 dB steps, with a soft notch at 0 dB.
    private func send(_ v: Double) {
        var v = (v * 10).rounded() / 10
        if abs(v) < 0.25 { v = 0 }
        v = min(range.upperBound, max(range.lowerBound, v))
        guard v != value else { return }
        value = v
        onChange?(v)
    }

    override func mouseDown(with event: NSEvent) {
        glide?.invalidate()
        glide = nil
        // Double click: back to 0 dB.
        if event.clickCount == 2 {
            dragging = false
            onChange?(0)
            set(0, animated: true)
            return
        }
        dragging = true
        dragStart = NSEvent.mouseLocation
        dragValue = value
        raw = value
    }
    override func mouseDragged(with event: NSEvent) {
        // Horizontal and vertical movement both turn it (right and up: clockwise), relative to where the
        // drag began, so the knob never jumps under the pointer.
        let dx = event.deltaX, dy = -event.deltaY
        let fine: Double = event.modifierFlags.contains(.option) ? 0.2 : 1
        raw += Double(dx + dy) / Double(Self.dragRange) * (range.upperBound - range.lowerBound) * fine
        raw = min(range.upperBound + 1, max(range.lowerBound - 1, raw))
        send(raw)
    }
    override func mouseUp(with event: NSEvent) { dragging = false }
    override func scrollWheel(with event: NSEvent) {
        let dy = event.scrollingDeltaY, dx = -event.scrollingDeltaX
        let d = abs(dy) > abs(dx) ? dy : dx
        let step = event.hasPreciseScrollingDeltas ? Double(d) / 40 : Double(d) * 0.5
        send(value + step)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(redraw), name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(redraw), name: NSWindow.didResignKeyNotification, object: window)
    }
    @objc private func redraw() { needsDisplay = true }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { title }
    override func accessibilityValue() -> Any? { EQPanel.dB(value) }
    override func accessibilityPerformIncrement() -> Bool { send(value + 0.5); return true }
    override func accessibilityPerformDecrement() -> Bool { send(value - 0.5); return true }
}
