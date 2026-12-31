import LightModel
import SwiftUI

/// Gespeicherte Looks. Antippen oder Zifferntaste schaltet sie an, noch mal schaltet sie aus.
struct SceneBar: View {
    @EnvironmentObject var model: AppModel
    @State private var naming = false
    @State private var name = ""
    @FocusState private var typing: Bool

    var body: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(Array(model.scenes.enumerated()), id: \.element.id) { i, scene in chip(i, scene) }
                }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            Button { naming = true } label: {
                Label("Look speichern", systemImage: "plus").labelStyle(.iconOnly)
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 30, height: 28)
                    .background(Tone.raised, in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(PlainPress())
            .help("Aktuellen Look als Szene speichern")
            .popover(isPresented: $naming, arrowEdge: .top) { saveForm }
        }
        .frame(height: 28)
    }

    private func chip(_ i: Int, _ scene: ShowScene) -> some View {
        let on = model.sceneSwitch.active == scene.id
        return Button { model.toggleScene(scene) } label: {
            HStack(spacing: 7) {
                if i < 9 { Text("\(i + 1)").foregroundStyle(on ? Tone.ink.opacity(0.6) : Tone.soft).monospacedDigit() }
                Text(scene.name).fontWeight(on ? .semibold : .regular)
                if on { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Tone.ink.opacity(0.6)) }
            }
            .font(.system(size: 12)).lineLimit(1).fixedSize()
            .foregroundStyle(on ? Tone.ink : Tone.bone)
            .padding(.horizontal, 10).frame(height: 28)
            .background(on ? Tone.bone : Tone.raised, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(PlainPress())
        .help(on ? "Noch mal antippen: Szene aus" : "Szene einschalten")
        .contextMenu {
            Button("Mit aktuellem Look überschreiben") { model.updateScene(scene) }
            Button("Löschen", role: .destructive) { model.deleteScene(scene) }
        }
        .accessibilityLabel("Szene \(scene.name)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var saveForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Aktuellen Look speichern").font(.system(size: 13, weight: .semibold))
            HStack(spacing: 8) {
                TextField("Name", text: $name).textFieldStyle(.roundedBorder).frame(width: 190).focused($typing).onSubmit(save)
                Button("Speichern", action: save).disabled(clean.isEmpty)
            }
        }
        .padding(14)
        .onAppear { typing = true }
        .preferredColorScheme(.dark)
    }

    private var clean: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func save() {
        guard !clean.isEmpty else { return }
        model.saveScene(name: clean)
        name = ""; naming = false
    }
}
