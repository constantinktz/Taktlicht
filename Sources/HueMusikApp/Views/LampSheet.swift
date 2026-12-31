import HueLink
import LightModel
import SwiftUI

struct LampSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var draft = ""

    private var asking: Bool { editing || !model.lockedNames.isAnswered }
    private var linked: Bool { if case .connected = model.bridge { return true } else { return false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Lampen").font(.desk(24, .semibold))
                Spacer()
                // Getippte Namen gehen beim Schließen nicht verloren
                Button("Fertig") { if linked { saveNames() }; dismiss() }.buttonStyle(QuietButton())
                    .keyboardShortcut(linked && asking ? nil : .defaultAction)
            }
            .padding(20)
            Rectangle().fill(Tone.line).frame(height: 1)
            Group {
                if case .connected(let name) = model.bridge { connected(name) } else { connect }
            }
            .padding(20)
            Spacer(minLength: 0)
            Rectangle().fill(Tone.line).frame(height: 1)
            opening.padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 500, height: 690)
        .tint(Tone.live)
        .background(Tone.panel)
        .foregroundStyle(Tone.bone)
        .font(.system(size: 13))
    }

    private var opening: some View {
        VStack(spacing: 10) {
            // Ohne Zuhören gehen auch keine Lampen von selbst an, sonst bliebe der zweite Schalter ausgegraut an
            Toggle(isOn: Binding(get: { model.autoStart }, set: { model.autoStart = $0; if !$0 { model.autoLamps = false } })) { HStack { Text("Beim Öffnen gleich zuhören"); Spacer() } }
            Toggle(isOn: $model.autoLamps) {
                HStack { Text("Lampen gleich mit anschalten").foregroundStyle(model.autoStart ? Tone.bone : Tone.soft); Spacer() }
            }
            .disabled(!model.autoStart)
        }
        .toggleStyle(LampSwitch())
    }

    // MARK: Verbinden

    @ViewBuilder private var connect: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch model.bridge {
            case .none:
                Text("Verbinde einmal deine Hue Bridge. Danach wählst du jede Lampe einzeln aus. Ohne deine Freigabe bleibt alles dunkel.")
                Button("Bridge suchen") { model.connectBridge() }.buttonStyle(QuietButton(filled: true))
            case .searching:
                HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Suche im Heimnetz") }
                Text("Fragt macOS nach dem lokalen Netzwerk, bitte erlauben.").foregroundStyle(Tone.soft)
                cancel
            case .choose(let found):
                choice(found)
                cancel
            case .pressButton(let left):
                Text("Drück jetzt den runden Knopf auf der Bridge").font(.system(size: 17, weight: .semibold))
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(left)").font(.desk(52, .semibold)).monospacedDigit()
                    Text("Sekunden").foregroundStyle(Tone.soft)
                }
                .accessibilityElement(children: .combine)
                cancel
            case .failed(let why):
                Text(why).foregroundStyle(Tone.warn)
                Button("Nochmal versuchen") { model.connectBridge() }.buttonStyle(QuietButton(filled: true))
            case .connected:
                EmptyView()
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var cancel: some View { Button("Abbrechen") { model.cancelPairing() }.buttonStyle(QuietButton()) }

    /// Nur bei mehreren Bridges im Netz
    @ViewBuilder private func choice(_ found: [FoundBridge]) -> some View {
        Text("Welche Bridge ist deine?").font(.system(size: 17, weight: .semibold))
        Text("\(found.count) gefunden. Danach drückst du auf der gewählten den runden Knopf.").foregroundStyle(Tone.soft)
        ScrollView {
            VStack(spacing: 0) {
                ForEach(found) { b in
                    Button { model.pair(b) } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(b.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                Text("Kennung \(b.id.suffix(6).uppercased())").font(.system(size: 12)).foregroundStyle(Tone.soft)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Tone.soft)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 14).frame(height: 46)
                    }
                    .buttonStyle(PlainPress())
                    if b != found.last { Rectangle().fill(Tone.line).frame(height: 1).padding(.leading, 14) }
                }
            }
        }
        .frame(height: min(282, Double(found.count) * 47 - 1))
        .background(Tone.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 9))
    }

    // MARK: Auswählen

    private func connected(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Text(name).foregroundStyle(Tone.soft)
                Spacer()
                Button("Neu laden") { model.reloadAreas() }.buttonStyle(QuietButton())
                Button("Trennen") { model.forgetBridge() }.buttonStyle(QuietButton())
            }
            if asking { question } else { lockedRow }
            if asking {
                EmptyView()
            } else if model.areas.isEmpty, let problem = model.lampError {
                Text(problem).foregroundStyle(Tone.warn).fixedSize(horizontal: false, vertical: true)
            } else if model.areas.isEmpty, model.loadingAreas {
                HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Lade die Bereiche") }
            } else if model.areas.isEmpty {
                Text("Noch kein Entertainment-Bereich da. Leg in der Hue-App einen an, nur mit deinen eigenen Lampen, und lade dann neu.")
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack {
                    Text("Bereich")
                    Spacer()
                    Picker("Bereich", selection: Binding(get: { model.selectedAreaID }, set: { model.selectArea($0) })) {
                        Text("Keiner").tag(String?.none)
                        ForEach(model.areas) { Text($0.name).tag(String?.some($0.id)) }
                    }
                    .labelsHidden().frame(maxWidth: 230)
                }
                if let area = model.selectedArea { areaDetail(area) } else {
                    if let problem = model.lampError { Text(problem).foregroundStyle(Tone.warn).fixedSize(horizontal: false, vertical: true) }
                    Text("Wähl den Bereich, in dem nur deine Lampen sind.").foregroundStyle(Tone.soft)
                }
            }
        }
    }

    // MARK: Sperren

    private var question: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Wessen Lampen dürfen nie angehen?").font(.system(size: 17, weight: .semibold))
            Text("Trag die Namen ein, zum Beispiel von Mitbewohnern. Kommt einer davon bei Lampe, Raum, Zone oder Bereich vor, bleibt alles davon aus.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                TextField("Gesperrte Namen", text: $draft, prompt: Text("Mira, Rosalinde"))
                    .labelsHidden().textFieldStyle(.roundedBorder).controlSize(.large)
                Text("Mit Komma trennen, Spitznamen auch. Unter 6 Zeichen zählt ein Name nur am Wortanfang.").font(.system(size: 12)).foregroundStyle(Tone.soft)
            }
            HStack(spacing: 8) {
                Button("Speichern", action: saveNames).buttonStyle(QuietButton(filled: true))
                    .keyboardShortcut(.defaultAction).disabled(LockedNames(text: draft) == nil)
                Button("Niemand") { model.setLockedNames(.nobody); closeQuestion() }.buttonStyle(QuietButton())
                    .accessibilityHint("Bestätigt, dass keine Namen gesperrt werden")
                Spacer()
                if editing { Button("Abbrechen", action: closeQuestion).buttonStyle(QuietButton()) }
            }
        }
    }

    private var lockedRow: some View {
        HStack(spacing: 12) {
            Text("Nie anschalten")
            Spacer()
            Text(model.lockedNames.names?.isEmpty == false ? model.lockedNames.text : "Niemand")
                .foregroundStyle(Tone.soft).lineLimit(2).multilineTextAlignment(.trailing)
            Button("Ändern") { draft = model.lockedNames.text; editing = true }.buttonStyle(QuietButton())
                .accessibilityLabel("Gesperrte Namen ändern")
        }
    }

    private func saveNames() {
        guard asking, let new = LockedNames(text: draft) else { return }
        model.setLockedNames(new)
        closeQuestion()
    }
    private func closeQuestion() { editing = false; draft = "" }

    @ViewBuilder private func areaDetail(_ area: EntertainmentArea) -> some View {
        HStack {
            Text("Welche Lampen dürfen mitmachen?")
            Spacer()
            Text("\(area.lamps.filter { model.allowedLampIDs.contains($0.id) && !model.isLocked($0) }.count) von \(area.lamps.count)")
                .foregroundStyle(Tone.soft).monospacedDigit()
        }
        ScrollView {
            VStack(spacing: 0) {
                ForEach(area.lamps) { lamp in
                    LampRow(lamp: lamp)
                    if lamp != area.lamps.last { Rectangle().fill(Tone.line).frame(height: 1).padding(.leading, 14) }
                }
            }
        }
        .frame(maxHeight: min(282, Double(area.lamps.count) * 47 - 1))
        .background(Tone.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 9))

        let reason = model.blockReason(area)
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { model.lampsWanted }, set: { model.setLampsLive($0) })) {
                HStack {
                    Text("Echte Lampen").font(.system(size: 14, weight: .semibold))
                    Spacer()
                }
            }
            .toggleStyle(LampSwitch())
            .disabled(reason != nil && !model.lampsWanted)
            if let text = model.lampError ?? reason {
                Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(Tone.warn).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Es leuchten nur Lampen aus diesem Bereich, die du freigegeben hast.")
                    .font(.system(size: 12)).foregroundStyle(Tone.soft)
            }
        }
    }
}

private struct LampRow: View {
    @EnvironmentObject var model: AppModel
    let lamp: Lamp

    var body: some View {
        let locked = model.isLocked(lamp)
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(lamp.name).font(.system(size: 13, weight: .medium))
                Text(locked ? "Gesperrt, bleibt immer unberührt" : lamp.room ?? "Kein Raum").font(.system(size: 12)).foregroundStyle(Tone.soft)
            }
            Spacer()
            if locked {
                Image(systemName: "lock.fill").foregroundStyle(Tone.soft).accessibilityLabel("Gesperrt")
            } else {
                Toggle("\(lamp.name) freigeben", isOn: Binding(
                    get: { model.allowedLampIDs.contains(lamp.id) }, set: { model.setAllowed(lamp, $0) }))
                    .toggleStyle(LampSwitch(bare: true))
            }
        }
        .padding(.horizontal, 14).frame(height: 46)
        .accessibilityElement(children: .contain)
    }
}
