import LightModel
import SwiftUI

/// Farben des Raums: warmes Schwarz und Kalkweiß. Bunt ist nur das Licht selbst.
enum Tone {
    static let ink = Color(red: 0.047, green: 0.044, blue: 0.042)
    static let panel = Color(red: 0.082, green: 0.077, blue: 0.073)
    static let raised = Color(red: 0.135, green: 0.127, blue: 0.120)
    static let line = Color(red: 0.93, green: 0.90, blue: 0.85).opacity(0.11)
    static let bone = Color(red: 0.93, green: 0.90, blue: 0.85)
    static let soft = Color(red: 0.93, green: 0.90, blue: 0.85).opacity(0.62)
    static let live = Color(red: 0.47, green: 0.80, blue: 0.50)
    static let voice = Color(red: 1.0, green: 0.52, blue: 0.42)
    static let warn = Color(red: 0.98, green: 0.68, blue: 0.36)
}

extension Color {
    init(_ c: RGB, opacity: Double = 1) { self.init(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: opacity) }
}

extension Font {
    static func desk(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight).width(.condensed)
    }
}

struct ShowStyleInfo: Identifiable {
    let style: ShowStyle, hint: String
    var id: ShowStyle { style }
    static let all = [
        ShowStyleInfo(style: .techno, hint: "Dunkler Raum, der Kick wandert, Drops knallen"),
        ShowStyleInfo(style: .puls, hint: "Kick und Snare auf eigenen Lampen"),
        ShowStyleInfo(style: .fluss, hint: "Weiche Farbwellen im Takt"),
        ShowStyleInfo(style: .club, hint: "Harte Kontraste, Farbe auf jeden Schlag"),
    ]
}

/// Was in der Stilauswahl gewählt ist: Automatik oder ein fester Stil
enum LookChoice: Hashable { case auto, style(ShowStyle) }

extension AppModel {
    var look: LookChoice {
        get { settings.autopilot ? .auto : .style(settings.style) }
        set {
            var s = settings // nur einmal zuweisen, damit das Licht nicht zweimal umschaltet
            switch newValue {
            case .auto: s.autopilot = true
            case .style(let style): s.autopilot = false; s.style = style
            }
            settings = s
            sceneSwitch.clear() // Automatik oder Stil gewählt: Szene ist damit vorbei
        }
    }
    func nudgeOffset(_ ms: Double) {
        settings.offsetMs = min(300, max(-300, settings.offsetMs + ms))
    }
}

struct PlainPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Kleiner Knopf für Nebenaktionen
struct QuietButton: ButtonStyle {
    var filled = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(filled ? Tone.ink : Tone.bone)
            .padding(.horizontal, 14).frame(height: 32)
            .background(filled ? Tone.bone : Tone.raised, in: RoundedRectangle(cornerRadius: 7))
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
    }
}

/// Schalter, der auch im inaktiven Fenster klar zeigt, ob er an ist
struct LampSwitch: ToggleStyle {
    /// Ohne sichtbaren Text, VoiceOver liest ihn trotzdem
    var bare = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 10) {
                if !bare { configuration.label }
                Capsule().fill(on ? Tone.live : Tone.bone.opacity(0.16))
                    .frame(width: 36, height: 21)
                    .overlay(alignment: on ? .trailing : .leading) {
                        Circle().fill(on ? Color.white : Tone.bone.opacity(0.75)).padding(2.5)
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: on)
                    .opacity(enabled ? 1 : 0.4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// Auswahl aus wenigen Werten nebeneinander
struct Segments<Value: Hashable>: View {
    let name: String
    let items: [(value: Value, title: String)]
    @Binding var selection: Value
    var height: CGFloat = 26

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.value) { item in
                let on = selection == item.value
                Button { selection = item.value } label: {
                    Text(item.title)
                        .font(.system(size: height > 28 ? 13 : 12, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? Tone.ink : Tone.bone.opacity(0.85))
                        .lineLimit(1).fixedSize()
                        .frame(maxWidth: .infinity).frame(height: height)
                        .background(on ? Tone.bone : .clear, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(PlainPress())
                .accessibilityLabel("\(name) \(item.title)")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Tone.raised, in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Eine Zeile: Name, Systemregler, Wert
struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        HStack(spacing: 10) {
            Text(title).foregroundStyle(Tone.soft).frame(width: 66, alignment: .leading)
            Slider(value: $value, in: range) { Text(title) }.labelsHidden().controlSize(.small).tint(Tone.bone)
                .accessibilityValue("\(Int((value * 100).rounded())) Prozent")
            Text("\(Int((value * 100).rounded())) %").monospacedDigit().frame(width: 42, alignment: .trailing)
        }
        .font(.system(size: 12))
        .frame(height: 22)
    }
}

func offsetText(_ ms: Double) -> String {
    let v = Int(ms.rounded())
    return v == 0 ? "0 ms" : "\(abs(v)) ms \(v > 0 ? "später" : "früher")"
}
