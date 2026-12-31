import AppKit
import LightModel
import SwiftUI

struct MainView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var desk: Desk
    @StateObject private var pads = LivePads()
    @StateObject private var history = History()

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                RoomView(feed: model.feed)
                    .overlay(alignment: .top) {
                        HStack(alignment: .top, spacing: 12) {
                            TrackLabel()
                            Spacer(minLength: 0)
                            LampCard()
                        }
                        .padding(.horizontal, 14).padding(.top, 36)
                    }
                    .overlay(alignment: .bottom) { Notices().padding(14) }
                VStack(spacing: 0) {
                    HistoryStrip(history: history).frame(height: 60).padding(.horizontal, 14).padding(.top, 8)
                    Rectangle().fill(Tone.line).frame(height: 1)
                    Readout(feed: model.feed).padding(.horizontal, 16).frame(height: 80)
                    SceneBar().padding(.horizontal, 14).padding(.bottom, 9)
                    PadBoard(pads: pads, feed: model.feed).padding(.horizontal, 14).padding(.bottom, 9)
                }
                .background(Tone.panel)
            }
            Rectangle().fill(Tone.line).frame(width: 1)
            ControlPanel().frame(width: 292)
        }
        .background(Tone.ink)
        .foregroundStyle(Tone.bone)
        .ignoresSafeArea()
        .sheet(item: $desk.sheet) { sheet in
            Group { if sheet == .lamps { LampSheet() } else { SyncSheet() } }
                .environmentObject(model).preferredColorScheme(.dark)
        }
        .onAppear { pads.attach(model); follow(model.phase) }
        .onDisappear { pads.detach(); history.pause() }
        .onChange(of: model.phase) { _, now in follow(now) }
        .onChange(of: desk.sheet) { _, now in if now != nil { pads.releaseAll() } }
    }

    private func follow(_ phase: AppModel.Phase) { phase == .running ? history.run(model.feed) : history.pause() }
}

private struct TrackLabel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let t = model.track {
            HStack(spacing: 10) {
                if let data = t.artwork, let img = NSImage(data: data) {
                    Image(nsImage: img).resizable().scaledToFill()
                        .frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 4))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.title).font(.desk(18, .semibold))
                    Text(t.artist).font(.system(size: 12)).foregroundStyle(Tone.bone.opacity(0.75))
                }
                .lineLimit(1)
            }
            .padding(.vertical, 7).padding(.leading, 7).padding(.trailing, 14)
            .background(Tone.ink.opacity(0.78), in: RoundedRectangle(cornerRadius: 9))
            .frame(maxWidth: 320, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Es läuft \(t.title) von \(t.artist)")
        }
    }
}

/// Immer sichtbar: laufen die echten Lampen mit, und wenn nicht, warum
private struct LampCard: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var desk: Desk

    private var problem: String? {
        if let e = model.lampError { return e }
        if case .failed(let why) = model.bridge { return why }
        guard !model.lampsLive, let area = model.selectedArea else { return nil }
        return model.blockReason(area)
    }
    private var ready: Bool { if case .connected = model.bridge { return model.selectedArea != nil } else { return false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button { desk.sheet = .lamps } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.lampsLive ? "Lampen laufen mit" : model.reconnecting ? "Verbindet neu" : "Nur Vorschau").font(.system(size: 13, weight: .semibold))
                        HStack(spacing: 4) {
                            Text(model.selectedArea?.name ?? "Kein Bereich").lineLimit(1)
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        }
                        .font(.system(size: 12)).foregroundStyle(Tone.bone.opacity(0.75))
                    }
                }
                .buttonStyle(PlainPress())
                .accessibilityHint("Öffnet die Lampenauswahl")
                Spacer(minLength: 0)
                if ready {
                    Toggle("Echte Lampen", isOn: Binding(get: { model.lampsWanted }, set: { model.setLampsLive($0) }))
                        .toggleStyle(LampSwitch(bare: true))
                } else {
                    Button("Einrichten") { desk.sheet = .lamps }.buttonStyle(QuietButton(filled: true))
                }
            }
            if let problem {
                Text(problem).font(.system(size: 12, weight: .medium)).foregroundStyle(Tone.warn)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(width: 272, alignment: .leading)
        .background(Tone.ink.opacity(0.86), in: RoundedRectangle(cornerRadius: 9))
    }
}

/// Höchstens ein Hinweis, der wichtigste zuerst
private struct Notices: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var desk: Desk

    var body: some View {
        if case .failed(let why) = model.phase {
            row(why, "Einstellungen", openPrivacy)
        } else if model.phase == .running, model.hearsNothing {
            row("Ich höre nichts. Läuft Musik? Wenn ja, fehlt die Freigabe für den Systemton.", "Einstellungen", openPrivacy)
        } else if model.lampsLive, !model.deviceTuned {
            row("Licht und Ton sind für \(model.outputName.isEmpty ? "dieses Gerät" : model.outputName) noch nicht abgeglichen.", "Abgleichen") { desk.sheet = .sync }
        }
    }

    private func row(_ text: String, _ action: String, _ run: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Text(text).font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            Button(action, action: run).buttonStyle(InkButton()).fixedSize()
        }
        .foregroundStyle(Tone.ink)
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
        .background(Tone.warn, in: RoundedRectangle(cornerRadius: 9))
        .frame(maxWidth: 560)
    }

    private func openPrivacy() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(url) }
    }
}

private struct InkButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold)).foregroundStyle(Tone.bone)
            .padding(.horizontal, 13).frame(height: 30)
            .background(Tone.ink, in: RoundedRectangle(cornerRadius: 7))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// Was die App gerade hört
private struct Readout: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var feed: LiveFeed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let s = feed.state
        let on = model.phase == .running
        let found = on && s.bpm > 0 && s.beatConfidence > 0.2
        HStack(alignment: .center, spacing: 20) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(found ? "\(Int(s.bpm.rounded()))" : "0")
                    .font(.desk(40, .semibold)).monospacedDigit().foregroundStyle(found ? Tone.bone : Tone.bone.opacity(0.3))
                Text("BPM").font(.system(size: 11)).foregroundStyle(Tone.soft)
            }
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(found ? "\(Int(s.bpm.rounded())) Schläge pro Minute" : "Noch kein Tempo erkannt")

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 4) { ForEach(0..<4, id: \.self) { beat($0, s, found) } }
                    .frame(height: 14)
                    .accessibilityElement().accessibilityLabel("Schlag \(s.beatInBar + 1) von 4")
                ViewThatFits(in: .horizontal) {
                    words(s, on, palette: true)
                    words(s, on, palette: false)
                }
                .frame(height: 28)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(alignment: .bottom, spacing: 12) {
                let sings = on && s.voice.presence > 0.3, leads = on && s.voice.presence > 0.4
                hit(leads ? "Stimme führt" : "Stimme", sings ? max(0.06, s.voice.level) : 0, Tone.voice, width: 66, strong: leads)
                hit("Kick", on ? s.kick : 0, color(s, 0))
                hit("Snare", on ? s.snare : 0, color(s, 3))
                hit("Hat", on ? s.hat : 0, color(s, 1))
            }
        }
    }

    private func words(_ s: LiveState, _ on: Bool, palette: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if on, !s.feeling.name.isEmpty { Text(s.feeling.name).font(.desk(24, .semibold)) }
            Text(on ? s.section.rawValue : "Aus").fontWeight(.semibold)
            // Der Countdown ersetzt Tonart und Palette, sonst wird die Zeile im kleinen Fenster zu breit
            if on, let d = s.dropIn, d > 0 {
                Text("Drop in \(Int(d.rounded(.up))) s").fontWeight(.semibold).monospacedDigit().foregroundStyle(Tone.voice)
            } else if on {
                if s.knownSong { Text("Kenne ich").foregroundStyle(Tone.soft) }
                if palette || !s.knownSong, !s.keyName.isEmpty { Text(s.keyName).foregroundStyle(Tone.soft) }
                if palette, !s.knownSong, !s.paletteName.isEmpty, s.paletteName != s.feeling.name { Text(s.paletteName).foregroundStyle(Tone.soft) }
            }
        }
        .font(.system(size: 13)).lineLimit(1).fixedSize()
    }

    private func color(_ s: LiveState, _ i: Int) -> Color {
        s.paletteColors.indices.contains(i) ? Color(s.paletteColors[i]) : Tone.bone
    }

    private func beat(_ i: Int, _ s: LiveState, _ found: Bool) -> some View {
        let active = found && i == s.beatInBar, past = found && i < s.beatInBar
        return RoundedRectangle(cornerRadius: 3)
            .fill(active ? Tone.bone.opacity(reduceMotion ? 0.8 : 1 - 0.55 * s.beatPhase) : past ? Tone.bone.opacity(0.26) : Tone.raised)
    }

    private func hit(_ name: String, _ v: Double, _ c: Color, width: CGFloat = 30, strong: Bool = false) -> some View {
        VStack(spacing: 5) {
            ZStack(alignment: .bottom) {
                Tone.raised
                c.frame(height: 40 * min(1, max(0, v)))
            }
            .frame(width: width, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            Text(name).font(.system(size: 11, weight: strong ? .semibold : .regular)).foregroundStyle(strong ? c : Tone.soft).fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue("\(Int(v * 100)) Prozent")
    }
}
