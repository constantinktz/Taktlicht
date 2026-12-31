import LightModel
import SwiftUI

struct ControlPanel: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var desk: Desk
    @State private var hovered: String?
    @AppStorage("feinheiten") private var fine = false

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 16) {
                start
                styles
                colors
                VStack(spacing: 6) {
                    SliderRow(title: "Intensität", value: $model.settings.intensity, range: 0...1)
                    SliderRow(title: "Stimme", value: $model.settings.voice, range: 0...1)
                        .help("Wie stark Gesang das Licht führt")
                    SliderRow(title: "Farbspiel", value: $model.settings.colorPlay, range: 0...1)
                        .help("Links bleibt es fast einfarbig, rechts bringt jeder Kick eine neue Farbe")
                    SliderRow(title: "Helligkeit", value: $model.settings.maxBrightness, range: 0.1...1)
                }
                sync
                details
            }
            .padding(16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: .infinity)
        .background(Tone.panel)
    }

    private var start: some View {
        let running = model.phase == .running
        return VStack(alignment: .leading, spacing: 7) {
            Button { model.toggle() } label: {
                HStack(spacing: 9) {
                    if model.phase == .starting { ProgressView().controlSize(.small) }
                    else { Image(systemName: running ? "stop.fill" : "play.fill").font(.system(size: 13)) }
                    Text(running ? "Stopp" : model.phase == .starting ? "Startet" : "Start").font(.system(size: 16, weight: .semibold))
                }
                .foregroundStyle(running ? Tone.bone : Tone.ink)
                .frame(maxWidth: .infinity).frame(height: 42)
                .background(running ? Tone.raised : Tone.bone, in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(PlainPress())
            .disabled(model.phase == .starting)
            .help("Befehl + Enter")
            .accessibilityLabel(running ? "Show stoppen" : "Show starten")
            Text(running && !model.outputName.isEmpty ? "Hört mit über \(model.outputName)" : "Hört mit, was dein Mac abspielt")
                .font(.system(size: 12)).foregroundStyle(Tone.soft).lineLimit(1)
        }
    }

    private var styles: some View {
        VStack(alignment: .leading, spacing: 7) {
            AutoCard(feed: model.feed)
            Segments(name: "Stil", items: ShowStyleInfo.all.map { (LookChoice.style($0.style), $0.style.rawValue) }, selection: $model.look, height: 30)
            if !model.settings.autopilot {
                Text(ShowStyleInfo.all.first { $0.style == model.settings.style }?.hint ?? "")
                    .font(.system(size: 12)).foregroundStyle(Tone.soft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Feinheiten

    private var details: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { fine.toggle() } label: {
                HStack {
                    Text("Feinheiten").font(.system(size: 13, weight: .medium))
                    Spacer()
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Tone.soft)
                        .rotationEffect(.degrees(fine ? 180 : 0))
                }
                .frame(height: 24)
            }
            .buttonStyle(PlainPress())
            .accessibilityValue(fine ? "Offen" : "Zu")
            if fine {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Feste Farben").foregroundStyle(Tone.soft)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
                        ForEach(Palette.all.filter { $0.name != Palette.white.name }, id: \.name) { swatch($0) }
                    }
                }
                if !model.settings.autopilot, model.settings.style == .techno {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Weg des Kicks").foregroundStyle(Tone.soft)
                        Segments(name: "Weg des Kicks", items: KickMotion.allCases.map { ($0, $0.rawValue) }, selection: $model.settings.motion)
                    }
                    HStack {
                        Text("Neue Farbe nach").foregroundStyle(Tone.soft).fixedSize()
                        Segments(name: "Takte bis zur neuen Farbe", items: [4, 8, 16, 32].map { ($0, "\($0)") }, selection: $model.settings.phraseBars, height: 24)
                        Text("Takten").foregroundStyle(Tone.soft).fixedSize()
                    }
                }
                if model.settings.autopilot || model.settings.style != .fluss {
                    Toggle(isOn: $model.settings.showHats) {
                        HStack { Text("Hi-Hats zeigen").foregroundStyle(Tone.soft); Spacer() }
                    }
                    .toggleStyle(LampSwitch())
                }
            }
        }
        .font(.system(size: 12))
    }

    // MARK: Farben

    private var colorName: String {
        if let hovered { return hovered }
        switch model.settings.palette {
        case .auto: return "folgt dem Gefühl"
        case .cover: return "folgt dem Cover"
        case .fixed(Palette.white.name): return "ohne Farbe"
        case .fixed(let name): return name
        }
    }

    private var colors: some View {
        let hasCover = !(model.track?.colors.isEmpty ?? true)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Farben").foregroundStyle(Tone.soft)
                Spacer()
                Text(colorName).fontWeight(.medium)
            }
            .font(.system(size: 12))
            HStack(spacing: 6) {
                source("Nach Gefühl", .auto, enabled: true)
                source("Aus Cover", .cover, enabled: hasCover || model.settings.palette == .cover)
                source("Nur Weiß", .fixed(Palette.white.name), enabled: true)
            }
        }
    }

    private func swatch(_ p: Palette) -> some View {
        let on = model.settings.palette == .fixed(p.name)
        return Button { model.settings.palette = .fixed(p.name) } label: {
            HStack(spacing: 0) { ForEach(Array(p.colors.enumerated()), id: \.offset) { Color($1) } }
                .frame(height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .padding(2.5)
                .overlay(RoundedRectangle(cornerRadius: 6.5).strokeBorder(on ? Tone.bone : .clear, lineWidth: 1.5))
        }
        .buttonStyle(PlainPress())
        .help(p.name)
        .onHover { inside in if inside { hovered = p.name } else if hovered == p.name { hovered = nil } }
        .accessibilityLabel("Farben \(p.name)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func source(_ title: String, _ choice: PaletteChoice, enabled: Bool) -> some View {
        let on = model.settings.palette == choice
        return Button { model.settings.palette = choice } label: {
            Text(title).font(.system(size: 12, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? Tone.ink : Tone.bone)
                .frame(maxWidth: .infinity).frame(height: 28)
                .background(on ? Tone.bone : Tone.raised, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(PlainPress())
        .disabled(!enabled).opacity(enabled ? 1 : 0.45)
        .help(enabled ? title : "Braucht einen Titel mit Cover in Apple Music")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var syncNote: String {
        if model.settings.offsetMs != 0 { return "Licht \(offsetText(model.settings.offsetMs))" }
        return model.deviceTuned && !model.outputName.isEmpty ? "Passt für \(model.outputName)" : "Noch nicht eingestellt"
    }

    private var sync: some View {
        Button { desk.sheet = .sync } label: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Licht und Ton abgleichen").font(.system(size: 13, weight: .medium))
                    Text(syncNote)
                        .font(.system(size: 12)).foregroundStyle(Tone.soft)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Tone.soft)
            }
            .padding(.horizontal, 12).frame(height: 44)
            .background(Tone.raised, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(PlainPress())
        .disabled(model.phase == .starting)
    }
}

/// Automatik an oder aus, und was sie gerade warum macht
private struct AutoCard: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var feed: LiveFeed

    var body: some View {
        let on = model.settings.autopilot, live = on && model.phase == .running
        let s = feed.state
        Button { model.look = .auto } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Automatik").font(.desk(20, .semibold))
                    Spacer()
                    if live { Text(s.style.rawValue).font(.system(size: 13, weight: .semibold)) }
                }
                Text(live ? (s.autoReason.isEmpty ? "Hört sich ein" : s.autoReason) : "Wählt Stil und Wucht passend zur Musik")
                    .font(.system(size: 12)).opacity(0.7).lineLimit(1)
            }
            .foregroundStyle(on ? Tone.ink : Tone.bone)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? Tone.bone : Tone.raised, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(PlainPress())
        .accessibilityLabel("Automatik")
        .accessibilityValue(live ? "Gerade \(s.style.rawValue), \(s.autoReason)" : "")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
