import AppKit
import HueLink
import LightModel
import SwiftUI

/// `TaktlichtApp --snapshot bild.png [--view haupt|puls|techno|fehler|abgleich|lampen|sperre|knopf|auswahl|aus] [--size 980x660]`: rendert die Oberfläche mit festen Werten, ohne Ton und Bridge.
@MainActor enum Snapshot {
    static func run(path: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .darkAqua)
        let args = CommandLine.arguments
        let kind = args.firstIndex(of: "--view").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? "haupt"
        // Eigener, leerer Speicher: Die Vorschau darf echte Einstellungen weder lesen noch überschreiben
        let suite = "de.kautz.taktlicht.vorschau"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        let model = AppModel(store: UserDefaults(suiteName: suite)!, silent: true)
        fill(model, kind)

        var size = NSSize(width: 980, height: 660)
        if let i = args.firstIndex(of: "--size"), i + 1 < args.count {
            let p = args[i + 1].split(separator: "x").compactMap { Double($0) }
            if p.count == 2 { size = NSSize(width: p[0], height: p[1]) }
        }
        let root: AnyView
        switch kind {
        case "lampen", "sperre", "knopf", "auswahl": size = NSSize(width: 500, height: 690); root = AnyView(LampSheet())
        case "abgleich": size = NSSize(width: 480, height: 595); root = AnyView(SyncSheet())
        default: root = AnyView(MainView())
        }
        let host = NSHostingView(rootView: root.environmentObject(model).environmentObject(Desk())
            .environment(\.colorScheme, .dark).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { exit(1) }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
        do { try png.write(to: URL(fileURLWithPath: path)) } catch { print(error); exit(1) }
        exit(0)
    }

    private static func fill(_ model: AppModel, _ kind: String) {
        if kind == "knopf" { model.bridge = .pressButton(secondsLeft: 23); return }
        if kind == "auswahl" {
            model.bridge = .choose([FoundBridge(id: "001788fffe23abcd", name: "Hue Bridge - 23ABCD", host: ""),
                                    FoundBridge(id: "001788fffe9f0412", name: "Hue Bridge - 9F0412", host: "")])
            return
        }
        if kind == "aus" { return }
        if kind != "sperre" { model.setLockedNames(LockedNames(text: "Mira, Rosalinde")!) }
        var lamps = [
            Lamp(id: "1", name: "Play links", room: "Zimmer", kind: .playBar), Lamp(id: "2", name: "Play rechts", room: "Zimmer", kind: .playBar),
            Lamp(id: "3", name: "Lightstrip TV", room: "Zimmer", kind: .tvStrip), Lamp(id: "4", name: "Stehlampe", room: "Zimmer", kind: .floorLamp),
            Lamp(id: "5", name: "Regal", room: "Zimmer", kind: .strip),
        ]
        if kind == "lampen" { lamps.append(Lamp(id: "6", name: "Mira Decke", room: "Mira", kind: .ceiling)) }
        let channels: [LightChannel] = [
            .init(id: 0, x: -0.62, y: 0.8, z: -0.45, lampIDs: ["1"]), .init(id: 1, x: 0.62, y: 0.8, z: -0.45, lampIDs: ["2"]),
            .init(id: 2, x: -0.4, y: 1, z: -0.2, lampIDs: ["3"]), .init(id: 3, x: -0.4, y: 1, z: 0.4, lampIDs: ["3"]),
            .init(id: 4, x: 0.4, y: 1, z: 0.4, lampIDs: ["3"]), .init(id: 5, x: 0.4, y: 1, z: -0.2, lampIDs: ["3"]),
            .init(id: 6, x: 0.9, y: -0.1, z: -0.3, lampIDs: ["4"]), .init(id: 7, x: -0.95, y: 0, z: 0.4, lampIDs: ["5"]),
        ]
        let area = EntertainmentArea(id: "a", name: "Mein Zimmer", lamps: lamps, channels: channels, isStreaming: false)
        model.areas = [area]
        model.selectedAreaID = "a"
        model.allowedLampIDs = kind == "lampen" ? ["1", "2", "3", "4"] : ["1", "2", "3", "4", "5"]
        model.bridge = .connected("Hue Bridge")
        model.phase = .running
        model.outputName = "AirPods"
        model.outputLatencyMs = 160
        model.lampsLive = kind == "haupt" || kind == "puls"
        model.deviceTuned = kind != "haupt"
        model.settings = ShowSettings()
        if kind == "techno" { model.sceneSwitch.clear(); model.toggleScene(model.scenes[0]); UserDefaults.standard.setVolatileDomain(["feinheiten": true], forName: UserDefaults.argumentDomain) }
        if kind == "puls" { model.look = .style(.puls); model.settings.palette = .fixed(Palette.white.name); model.settings.offsetMs = -40 }
        if kind == "fehler" {
            model.hearsNothing = true
            model.lampError = "Im Bereich „Mein Zimmer“ steuert gerade eine andere App das Licht, zum Beispiel Hue Sync. Beende sie zuerst."
        }
        History.seed = (0..<History.count).map(point)
        let p = Palette.all[0]
        model.track = Track(title: "Beispieltitel", artist: "Beispielkünstler", artwork: cover(p), colors: p.colors)
        var s = LiveState()
        s.bpm = 140; s.beatConfidence = 0.9; s.beatPhase = 0.55; s.beatInBar = 2; s.section = .groove
        s.energy = 0.7; s.build = 0.2; s.kick = 0.85; s.snare = 0.35; s.hat = 0.5
        s.feeling.name = "Euphorisch"; s.voice.presence = 0.8; s.voice.level = 0.6; s.voice.pitch = 0.6
        s.style = .fluss; s.autoReason = "Vocals im Break"
        s.knownSong = true
        if kind != "techno" { s.dropIn = 7.4 }
        s.keyName = "a-Moll"; s.paletteName = p.name; s.paletteColors = p.colors
        let b = [0.95, 0.9, 0.45, 0.3, 0.35, 0.25], c = [0, 2, 1, 1, 0, 3]
        for i in 0..<8 { s.lamps[i] = LampColor(p.colors[c[i % 6]], brightness: b[i % 6]) }
        model.feed.state = s
    }

    private static func point(_ i: Int) -> History.Point {
        let t = Double(i) / History.perSecond
        var part = LightModel.Section.groove, level = 0.62
        if t >= 6, t < 12 { part = .ruhig; level = 0.25 }
        if t >= 12, t < 18 { part = .aufbau; level = 0.3 + (t - 12) * 0.06 }
        if t >= 18, t < 25 { part = .drop; level = 0.95 }
        let sings = (t > 3 && t < 10) || t > 26
        let pitch: Double = 0.5 + 0.3 * sin(t * 2.1)
        return History.Point(energy: level + 0.05 * sin(t * 5), section: part, voice: sings ? pitch : nil, voiceLevel: 0.5 + 0.5 * sin(t * 3.7))
    }

    private static func cover(_ p: Palette) -> Data? {
        let img = NSImage(size: NSSize(width: 92, height: 92), flipped: false) { r in
            NSColor(Color(p.colors[1])).setFill(); r.fill()
            NSColor(Color(p.colors[2])).setFill(); NSRect(x: 0, y: 0, width: 92, height: 34).fill()
            return true
        }
        return img.tiffRepresentation
    }
}
