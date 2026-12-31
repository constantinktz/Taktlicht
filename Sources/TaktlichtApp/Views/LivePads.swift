import AppKit
import LightModel
import SwiftUI

/// Welches Blatt offen ist, damit Menü und Fenster dasselbe öffnen
@MainActor final class Desk: ObservableObject {
    enum Sheet: String, Identifiable { case lamps, sync; var id: String { rawValue } }
    @Published var sheet: Sheet?
}

/// Hält fest, welche Flächen gerade gedrückt sind, egal ob Maus oder Taste.
/// Verliert die App den Fokus, wird alles losgelassen. So bleibt nie etwas hängen.
@MainActor final class LivePads: ObservableObject {
    enum Pad: Hashable { case drop, build, blackout, strobe }
    enum Source: Hashable { case mouse, key }

    @Published private(set) var held: Set<Pad> = []
    private var sources: [Pad: Set<Source>] = [:]
    private weak var model: AppModel?
    private var monitor: Any?
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    func attach(_ model: AppModel) {
        self.model = model
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) ?? false } ? nil : event
        }
        let app = NotificationCenter.default, mac = NSWorkspace.shared.notificationCenter
        let moments: [(NotificationCenter, Notification.Name)] = [
            (app, NSApplication.didResignActiveNotification), (app, NSWindow.didResignKeyNotification), (app, NSMenu.didBeginTrackingNotification),
            // Ruhezustand, Bildschirm aus oder Benutzerwechsel: Das Loslassen kommt dann nicht mehr an
            (mac, NSWorkspace.willSleepNotification), (mac, NSWorkspace.screensDidSleepNotification), (mac, NSWorkspace.sessionDidResignActiveNotification),
        ]
        for (center, name) in moments {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.releaseAll() }
            }))
        }
    }

    func detach() {
        releaseAll()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for o in observers { o.center.removeObserver(o.token) }
        observers = []
    }

    func press(_ pad: Pad, _ source: Source) {
        guard let model, model.phase == .running else { return }
        sources[pad, default: []].insert(source)
        guard held.insert(pad).inserted else { return }
        switch pad {
        case .drop: model.triggerDrop()
        case .build: model.setManualBuild(true)
        case .blackout: model.setBlackout(true)
        case .strobe: model.setStrobe(true)
        }
    }

    func release(_ pad: Pad, _ source: Source) {
        sources[pad]?.remove(source)
        guard sources[pad]?.isEmpty ?? true, held.remove(pad) != nil else { return }
        switch pad {
        case .drop: break
        case .build: model?.setManualBuild(false)
        case .blackout: model?.setBlackout(false)
        case .strobe: model?.setStrobe(false)
        }
    }

    func releaseAll() {
        // Hier hat niemand bewusst losgelassen, also kein Drop
        if held.remove(.build) != nil { sources[.build] = []; model?.cancelManualBuild() }
        for pad in held { sources[pad] = []; release(pad, .key) }
    }

    private static func pad(for event: NSEvent) -> Pad? {
        switch event.charactersIgnoringModifiers?.lowercased() {
        case " ": .drop
        case "n": .build
        case "b": .blackout
        case "s": .strobe
        default: nil
        }
    }

    /// Nur das freie Hauptfenster: kein offenes Blatt, kein Aufklappfenster
    private static func isStage(_ w: NSWindow) -> Bool { w.sheetParent == nil && w.attachedSheet == nil && w.parent == nil }

    /// Ziffern 1 bis 9 schalten Szenen an und aus
    private func scene(for event: NSEvent) -> ShowScene? {
        guard let w = event.window, Self.isStage(w), let model,
              let key = event.charactersIgnoringModifiers, let n = Int(key), n >= 1, n <= model.scenes.count else { return nil }
        return model.scenes[n - 1]
    }

    /// true = Taste gehört dem Pult
    private func handle(_ event: NSEvent) -> Bool {
        let command = !event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        if event.type == .flagsChanged {
            // Mit gedrückter Befehlstaste meldet macOS das Loslassen anderer Tasten nicht mehr
            if command { for pad in held { release(pad, .key) } }
            return false
        }
        // Beim Tippen in ein Textfeld gehören alle Tasten dem Text, Loslassen zählt trotzdem
        let typing = event.window?.firstResponder is NSText
        if event.type == .keyDown, !typing, !command, let scene = scene(for: event) {
            if !event.isARepeat { model?.toggleScene(scene) }
            return true
        }
        guard let pad = Self.pad(for: event) else { return false }
        if event.type == .keyUp {
            let mine = sources[pad]?.contains(.key) ?? false
            release(pad, .key)
            return mine
        }
        guard !command, !typing, model?.phase == .running, let w = event.window, Self.isStage(w) else { return false }
        if !event.isARepeat { press(pad, .key) }
        return true
    }
}

/// Die großen Flächen unter dem Raum
struct PadBoard: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var pads: LivePads
    let feed: LiveFeed

    var body: some View {
        let on = model.phase == .running
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                PadFace(pads: pads, pad: .build, title: "Aufbau", note: "Halten, dann Drop", brief: "Halten", key: "N") { held in
                    BuildFill(feed: feed, held: held)
                }
                PadFace(pads: pads, pad: .drop, title: "Drop", note: "Sofort", brief: "Sofort", key: "Leer") { held in
                    held ? Color.white : Tone.bone
                }
                PadFace(pads: pads, pad: .strobe, title: "Strobe", note: "Halten, wird schneller", brief: "Halten", key: "S") { held in
                    held ? Tone.bone.opacity(0.42) : Tone.raised
                }
                PadFace(pads: pads, pad: .blackout, title: "Blackout", note: "Dunkel beim Halten", brief: "Halten", key: "B") { _ in
                    Color.black
                }
            }
            .frame(height: 74)
            Text("Strobe kann bei lichtempfindlichen Menschen Anfälle auslösen.")
                .font(.system(size: 11)).foregroundStyle(Tone.soft).lineLimit(1)
        }
        .disabled(!on)
        .opacity(on ? 1 : 0.38)
        .onChange(of: model.phase) { _, now in if now != .running { pads.releaseAll() } }
    }
}

private struct PadFace<Fill: View>: View {
    @ObservedObject var pads: LivePads
    let pad: LivePads.Pad, title: String, note: String, brief: String, key: String
    var tap: Bool { pad == .drop }
    @ViewBuilder let fill: (Bool) -> Fill
    @GestureState private var down = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let held = pads.held.contains(pad)
        let ink = pad == .drop
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.desk(24, .semibold))
                Spacer(minLength: 6)
                Text(key).font(.system(size: 11, weight: .medium)).opacity(0.6)
            }
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                Text(note).fixedSize()
                Text(brief)
            }
            .font(.system(size: 12)).opacity(0.72)
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .foregroundStyle(ink ? Tone.ink : Tone.bone)
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 11)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(fill(held))
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(held ? Color.white : Tone.bone.opacity(ink ? 0 : 0.18), lineWidth: held ? 2 : 1))
        .scaleEffect(held && !reduceMotion ? 0.98 : 1)
        .animation(held ? nil : .easeOut(duration: 0.18), value: held)
        .contentShape(Rectangle())
        // GestureState fällt auch bei abgebrochener Geste zurück, deshalb bleibt nichts gedrückt
        .gesture(DragGesture(minimumDistance: 0).updating($down) { _, s, _ in s = true })
        .onChange(of: down) { _, now in now && enabled ? pads.press(pad, .mouse) : pads.release(pad, .mouse) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        // Mit VoiceOver lässt sich nichts halten: Einmal drücken schaltet ein, noch mal aus
        .accessibilityHint(tap ? note : held ? "Noch mal drücken lässt los" : "Einmal drücken hält, noch mal drücken lässt los")
        .accessibilityAddTraits(held ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction {
            if tap { pads.press(pad, .mouse); pads.release(pad, .mouse) }
            else if held { pads.release(pad, .mouse) } else { pads.press(pad, .mouse) }
        }
    }
}

/// Füllt sich mit der Spannung der Musik in der aktuellen Farbe
private struct BuildFill: View {
    @ObservedObject var feed: LiveFeed
    let held: Bool

    var body: some View {
        let s = feed.state
        GeometryReader { g in
            ZStack(alignment: .leading) {
                held ? Tone.bone.opacity(0.24) : Tone.raised
                Rectangle().fill(s.paletteColors.first.map { Color($0, opacity: 0.75) } ?? Tone.soft)
                    .frame(width: g.size.width * min(1, max(0, s.build)))
            }
        }
    }
}
