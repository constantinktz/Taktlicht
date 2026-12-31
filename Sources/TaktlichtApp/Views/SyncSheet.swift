import SwiftUI

/// Gleichmäßiger Kick, alle Lampen blitzen dazu. Der Regler schiebt das Licht, bis beides eins ist.
struct SyncSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let ms = model.settings.offsetMs
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Licht und Ton abgleichen").font(.desk(24, .semibold))
                Spacer()
                Button("Passt") { dismiss() }.buttonStyle(QuietButton(filled: true)).keyboardShortcut(.defaultAction)
            }
            .padding(20)
            Rectangle().fill(Tone.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 18) {
                Text("Du hörst alle paar Sekunden einen Kick, und alle Lampen blitzen einmal dazu. Schieb das Licht, bis beides genau zusammenfällt.")
                    .fixedSize(horizontal: false, vertical: true)
                Text("Pausiere dafür deine Musik. Den Kick spielt Taktlicht selbst.").fontWeight(.semibold)
                if let why = problem {
                    Text(why).foregroundStyle(Tone.warn).fixedSize(horizontal: false, vertical: true)
                }
                KickFlash(feed: model.feed, real: model.lampsLive)
                HStack {
                    Text("Pause zwischen den Kicks")
                    Spacer()
                    Segments(name: "Pause", items: [1.0, 2, 3].map { ($0, "\(Int($0)) s") }, selection: $model.syncPause).frame(width: 150)
                }
                Text("Blitzt es **nach** dem Kick, kommt das Licht zu spät. Blitzt es **vor** dem Kick, kommt es zu früh.")
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 10) {
                    Text(offsetText(ms)).font(.desk(34, .semibold)).monospacedDigit().frame(maxWidth: .infinity)
                    Slider(value: Binding(get: { ms }, set: { model.settings.offsetMs = ($0 / 5).rounded() * 5 }), in: -300...300) { Text("Versatz") }
                        .labelsHidden().controlSize(.large).tint(Tone.bone.opacity(0.4))
                        .accessibilityValue(offsetText(ms))
                    HStack {
                        Text("Licht früher"); Spacer(); Text("Licht später")
                    }
                    .font(.system(size: 11)).foregroundStyle(Tone.soft)
                }
                HStack(spacing: 8) {
                    nudge("Licht kommt zu spät", "10 ms früher", -10)
                    nudge("Licht kommt zu früh", "10 ms später", 10)
                }
                HStack {
                    Text(model.outputName.isEmpty ? "Wird für dein Ausgabegerät gemerkt." : "Wird für \(model.outputName) gemerkt.")
                        .foregroundStyle(Tone.soft)
                    Spacer()
                    Button("Auf 0") { model.settings.offsetMs = 0 }.buttonStyle(QuietButton()).disabled(ms == 0)
                }
                .font(.system(size: 12))
            }
            .padding(20)
        }
        .frame(width: 480)
        .background(Tone.panel)
        .foregroundStyle(Tone.bone)
        .font(.system(size: 13))
        .onAppear { model.setSyncTest(true) }
        .onDisappear { model.setSyncTest(false) }
    }

    private var problem: String? {
        if case .failed(let why) = model.phase { return why }
        if model.syncFailed { return "Der Kick lässt sich nicht abspielen. Prüf das Ausgabegerät und öffne dieses Fenster noch mal." }
        return model.phase == .off ? "Taktlicht ist gestoppt. Schließ dieses Fenster und öffne es noch mal." : nil
    }

    private func nudge(_ title: String, _ note: String, _ ms: Double) -> some View {
        Button { model.nudgeOffset(ms) } label: {
            VStack(spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(note).font(.system(size: 12)).foregroundStyle(Tone.soft)
            }
            .frame(maxWidth: .infinity).frame(height: 56)
            .background(Tone.raised, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(PlainPress())
        .buttonRepeatBehavior(.enabled)
        .keyboardShortcut(ms < 0 ? .leftArrow : .rightArrow, modifiers: [])
    }
}

private struct KickFlash: View {
    @ObservedObject var feed: LiveFeed
    let real: Bool
    @Environment(\.accessibilityDimFlashingLights) private var dim

    var body: some View {
        RoundedRectangle(cornerRadius: 9).fill(Color.black)
            .overlay(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(min(1, feed.state.kick) * (dim ? 0.4 : 1))))
            .overlay {
                Text(real ? "Schau auf deine Lampen, nicht hierhin" : "Lampen sind aus, der Blitz kommt hier")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(feed.state.kick > 0.5 && !dim ? Color.black : Tone.soft)
            }
            .frame(height: 64)
            .accessibilityHidden(true)
    }
}
