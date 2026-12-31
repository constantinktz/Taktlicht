import AppKit
import HueLink
import SwiftUI

@main enum Main {
    static func main() {
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            MainActor.assumeIsolated { Snapshot.run(path: CommandLine.arguments[i + 1]) }
        } else {
            FormerApp.moveIn() // bevor irgendetwas Einstellungen liest
            TaktlichtApp.main()
        }
    }
}

struct TaktlichtApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var desk = Desk()
    @NSApplicationDelegateAdaptor private var quit: QuitDelegate

    var body: some Scene {
        Window("Taktlicht", id: "main") {
            MainView()
                .environmentObject(model)
                .environmentObject(desk)
                .preferredColorScheme(.dark)
                .frame(minWidth: 900, minHeight: 620)
                .onAppear { quit.model = model; model.restore() }
        }
        .defaultSize(width: 1120, height: 740)
        .windowStyle(.hiddenTitleBar)
        .commands { ShowCommands(model: model, desk: desk) }

        MenuBarExtra {
            MenuBarContent().environmentObject(model)
        } label: {
            Image(systemName: model.phase == .running ? "lightbulb.2.fill" : "lightbulb.2")
                .accessibilityLabel("Taktlicht")
                .onAppear { quit.model = model } // auch wenn das Fenster nie aufging
        }
    }
}

struct ShowCommands: Commands {
    @ObservedObject var model: AppModel
    @ObservedObject var desk: Desk
    @Environment(\.openWindow) private var openWindow

    /// Holt auch das Fenster nach vorn, sonst täte der Befehl bei geschlossenem Fenster nichts
    private func open(_ sheet: Desk.Sheet) { openWindow(id: "main"); desk.sheet = sheet }

    var body: some Commands {
        CommandMenu("Show") {
            Button(model.phase == .running ? "Stoppen" : "Starten") { model.toggle() }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(model.phase == .starting)
            Divider()
            Button("Automatik") { model.look = .auto }
                .keyboardShortcut("1", modifiers: .command)
            ForEach(Array(ShowStyleInfo.all.enumerated()), id: \.offset) { i, info in
                Button("Stil \(info.style.rawValue)") { model.look = .style(info.style) }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 2)")), modifiers: .command)
            }
            Divider()
            Button("Lampen einrichten") { open(.lamps) }
                .keyboardShortcut("l", modifiers: .command)
            Button("Licht und Ton abgleichen") { open(.sync) }
                .keyboardShortcut("t", modifiers: .command)
                .disabled(model.phase == .starting)
            Button("Licht 10 ms früher") { model.nudgeOffset(-10) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Button("Licht 10 ms später") { model.nudgeOffset(10) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
        }
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(model.phase == .running ? "Stoppen" : "Starten") { model.toggle() }
            .disabled(model.phase == .starting)
        Button("Drop auslösen") { model.triggerDrop() }
            .disabled(model.phase != .running)
        Picker("Stil", selection: $model.look) {
            Text("Automatik").tag(LookChoice.auto)
            ForEach(ShowStyleInfo.all) { Text($0.style.rawValue).tag(LookChoice.style($0.style)) }
        }
        Menu("Szene") {
            ForEach(model.scenes) { scene in
                Toggle(scene.name, isOn: Binding(get: { model.sceneSwitch.active == scene.id }, set: { _ in model.toggleScene(scene) }))
            }
        }
        .disabled(model.scenes.isEmpty)
        Divider()
        Button("Fenster öffnen") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Taktlicht beenden") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

/// Gibt die Lampen frei, bevor die App zugeht.
final class QuitDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?
    private var leaving = false
    /// Immer über shutdown: Auch nach dem Stoppen kann noch ein Zugriff auf die Bridge offen sein.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        guard !leaving else { return .terminateLater }
        leaving = true
        // Notausgang, falls der Hauptthread selbst feststeckt und shutdown gar nicht zum Zug kommt
        DispatchQueue.global().asyncAfter(deadline: .now() + 7) { _exit(0) }
        Task { @MainActor in
            await model.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
