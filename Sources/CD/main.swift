import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct CDApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var player = Player.shared

    var body: some Scene {
        Window("CD", id: "main") {
            ContentView()
        }
        .defaultSize(width: 390, height: 430)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open…") { Actions.open() }.keyboardShortcut("o")
            }
            CommandMenu("Controls") {
                Button(player.state == .playing ? "Pause" : "Play") { player.togglePlayPause() }
                    .keyboardShortcut(.space, modifiers: [])
                    .disabled(player.tracks.isEmpty)
                Button("Stop") { player.stop() }.keyboardShortcut(".")
                    .disabled(player.state == .stopped)
                Divider()
                Button("Next Track") { player.skip() }.keyboardShortcut(.rightArrow)
                    .disabled(player.state == .stopped)
                Button("Previous Track") { player.previous() }.keyboardShortcut(.leftArrow)
                    .disabled(player.state == .stopped)
                Divider()
                EQMenuItems()
            }
        }
    }
}

/// The equalizer's menu items, in a view of their own so that moving a band doesn't rebuild the menus.
struct EQMenuItems: View {
    @ObservedObject private var sizer = WindowSizer.shared
    @ObservedObject private var eq = EQSwitch.shared
    @ObservedObject private var player = Player.shared

    var body: some View {
        Button(sizer.eqOpen ? "Hide Equalizer" : "Show Equalizer") { sizer.toggleEQ() }
            .keyboardShortcut("e", modifiers: [.command, .option])
        Button(eq.on ? "Turn Equalizer Off" : "Turn Equalizer On") { Equalizer.shared.toggle() }
            .keyboardShortcut("e", modifiers: .command)
            .disabled(player.tracks.isEmpty)
    }
}

/// The queue: double click a track to play it, drag to reorder.
struct QueuePanel: View {
    @ObservedObject private var player = Player.shared
    /// Left edge of the number column's two-digit numbers (measured), so the header lines up with them.
    static let titleInset: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Tracks").font(.system(size: TypeScale.large, weight: .semibold)).foregroundStyle(Color.white.opacity(0.92))
                Spacer()
                if let t = player.current { TimeLabel(duration: t.duration) }
            }
            // "Tracks" starts on the number column, level with the left edge of a two-digit number.
            .padding(.leading, Self.titleInset)
            .padding(.trailing, 20)
            .padding(.top, 10)
            .padding(.bottom, 8)
            Hairline().padding(.horizontal, 12)
            // No selection: a track is played with the ▶ that replaces its number on hover; rows are
            // dragged to reorder. The playing track is marked in the accent colour.
            List {
                ForEach(player.tracks) { t in
                    let current = t.id == player.currentID
                    QueueRow(track: t, index: (player.tracks.firstIndex(of: t) ?? 0) + 1,
                             current: current, playing: player.state == .playing,
                             failed: player.failed.contains(t.id)) { player.jump(to: t.id) }
                        .listRowSeparator(.hidden)
                        // No gaps between rows: each row's hover area reaches the next row.
                        .listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10))
                        .listRowBackground(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(.tint.opacity(current ? 0.16 : 0))
                                .padding(.horizontal, 6)
                        )
                }
                .onMove { player.move(from: $0, to: $1) }
                // Empty room after the last track, so the list does not end flush with the window.
                Color.clear
                    .frame(height: 28)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    .accessibilityHidden(true)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(OverlayScroller())
        }
        // On the window's black, divided from the player by a thin line only.
        .overlay(alignment: .leading) { Hairline(vertical: true) }
    }
}

struct TimeLabel: View {
    @ObservedObject private var clock = Clock.shared
    let duration: Double
    var body: some View {
        Text("\(Format.time(Double(clock.seconds))) / \(Format.time(duration))")
            .font(.system(size: TypeScale.body)).monospacedDigit().tone(Color.quiet)
    }
}

struct QueueRow: View {
    let track: Track
    let index: Int
    let current: Bool
    let playing: Bool
    let failed: Bool
    let play: () -> Void
    @State private var hover = false

    var body: some View {
        let showPlay = hover && !failed && !(current && playing)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            // The number column keeps its size whatever it shows, so rows never move: the number, the
            // speaker of the playing track and the hover ▶ are drawn on top of each other.
            // Small and light, centred in its column: right under the speaker of the playing track.
            Text("\(track.number ?? index)")
                .font(.system(size: TypeScale.body, weight: .medium).monospacedDigit())
                .tone(Color.white.opacity(0.6))
                .opacity(current || showPlay ? 0 : 1)
                .frame(width: 22, alignment: .center)
                .overlay {
                    Image(systemName: playing ? "speaker.wave.2.fill" : "speaker.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tint)
                        .opacity(current && !showPlay ? 1 : 0)
                }
                .overlay {
                    // On hover the number becomes a small play button: the way to play another track.
                    Button(action: play) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(.tint.opacity(0.18)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
                    .accessibilityLabel("Play \(track.title)")
                    .scaleEffect(showPlay ? 1 : 0.7)
                    .opacity(showPlay ? 1 : 0)
                    .allowsHitTesting(showPlay)
                }
            // Fixed columns: the title takes what the number and the time leave, so every row has
            // the same width and the times line up.
            Text(track.title).font(.system(size: TypeScale.large, weight: current ? .semibold : .regular)).foregroundStyle(Color.white.opacity(failed ? 0.4 : 0.95)).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            // A step smaller than the title, in fixed-width digits, quieter.
            Text(failed ? "Can't play" : Format.time(track.duration))
                .font(.system(size: TypeScale.body, weight: .medium).monospacedDigit())
                .tone(Color.white.opacity(0.6))
                .fixedSize()
                .frame(minWidth: 38, alignment: .trailing)
        }
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
        // Test aid: CD_ROWHOVER=<n> shows row n as hovered.
        .onAppear { if ProcessInfo.processInfo.environment["CD_ROWHOVER"].flatMap(Int.init) == index { hover = true } }
    }
}

enum Format {
    static func time(_ t: Double) -> String {
        let s = max(0, Int(t.rounded(.down)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
    static func long(_ t: Double) -> String {
        let m = Int((t / 60).rounded())
        return m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min"
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

@MainActor
enum Actions {
    static func open() {
        let panel = NSOpenPanel()
        panel.title = "Open Album"
        panel.message = "Choose a folder of music, or some tracks."
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.folder, .audio]
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        Player.shared.open(panel.urls)
    }

    static func load(_ providers: [NSItemProvider]) {
        var urls: [URL] = []
        let group = DispatchGroup()
        let lock = NSLock()
        for p in providers {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { u, _ in
                if let u { lock.lock(); urls.append(u); lock.unlock() }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            MainActor.assumeIsolated { if !urls.isEmpty { Player.shared.open(urls) } }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) { NSScroller.forceOverlay }
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            _ = Equalizer.shared   // the saved settings reach the audio before anything plays
            Snapshots.startIfRequested()
            let env = ProcessInfo.processInfo.environment
            let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") && FileManager.default.fileExists(atPath: $0) }
            if let p = env["CD_OPEN"] {
                Player.shared.open([URL(fileURLWithPath: p)])
            } else if !args.isEmpty {
                Player.shared.open(args.map { URL(fileURLWithPath: $0) })
            }
            if let d = env["CD_PLAY"].flatMap(Double.init) {
                DispatchQueue.main.asyncAfter(deadline: .now() + d) { MainActor.assumeIsolated { Player.shared.play() } }
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { Player.shared.open(urls) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { WindowSizer.shared.collapseForSave() }
    }
}

if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "--tags" {
    // CD --tags FILE|FOLDER...: the tags the app reads for each file.
    for t in Library.sort(Library.audioFiles(in: CommandLine.arguments.dropFirst(2).map { URL(fileURLWithPath: $0) }).compactMap(Library.read)) {
        let n: String = t.number.map { String($0) } ?? "-"
        let d: String = t.disc.map { "disc " + String($0) } ?? "-"
        let parts: [String] = [n, t.title, t.artist ?? "-", t.album ?? "-", t.albumArtist ?? "-", d, t.year ?? "-", t.genre ?? "-"]
        print(parts.joined(separator: " | "))
    }
    exit(0)
}
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "--accent" {
    // CD --accent IMAGE|AUDIO|FOLDER...: the accent colour of each cover and its contrast.
    for a in CommandLine.arguments.dropFirst(2) {
        let u = URL(fileURLWithPath: a)
        var img: CGImage?
        if let d = try? Data(contentsOf: u), let i = Library.downscale(d, 900) { img = i }
        if img == nil { img = Library.cover(for: Library.audioFiles(in: [u]).compactMap(Library.read)) }
        func hex(_ c: NSColor) -> String { String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255)) }
        if let acc = Accent.from(img) {
            let l = RGB(Double(acc.light.redComponent), Double(acc.light.greenComponent), Double(acc.light.blueComponent))
            let d = RGB(Double(acc.dark.redComponent), Double(acc.dark.greenComponent), Double(acc.dark.blueComponent))
            print(String(format: "%@  light %@ (%.2f:1)  dark %@ (%.2f:1)", u.lastPathComponent, hex(acc.light), l.contrast(with: Accent.lightBackground),
                         hex(acc.dark), d.contrast(with: Accent.darkBackground)))
        } else {
            print("\(u.lastPathComponent)  system accent (\(img == nil ? "no cover" : "no colour"))")
        }
    }
    exit(0)
}
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "--render" {
    exit(MainActor.assumeIsolated { CLI.render(Array(CommandLine.arguments.dropFirst(2))) })
} else {
    CDApp.main()
}
