import Foundation

public struct RGB: Codable, Hashable, Sendable {
    public var r, g, b: Double // sRGB 0...1
    public init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    public init(hex: UInt32) {
        self.init(Double(hex >> 16 & 255) / 255, Double(hex >> 8 & 255) / 255, Double(hex & 255) / 255)
    }
}

extension RGB {
    /// Farbton in Grad, Sättigung und Helligkeit 0...1
    public var hsv: (h: Double, s: Double, v: Double) {
        let top = max(r, g, b), d = top - min(r, g, b)
        guard d > 1e-6 else { return (0, 0, top) }
        let sector = top == r ? (g - b) / d : top == g ? 2 + (b - r) / d : 4 + (r - g) / d
        return ((sector * 60 + 360).truncatingRemainder(dividingBy: 360), d / top, top)
    }
    public init(hue: Double, s: Double, v: Double) {
        let h = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 60
        func f(_ n: Double) -> Double { let k = (n + h).truncatingRemainder(dividingBy: 6); return v * (1 - s * max(0, min(k, 4 - k, 1))) }
        self.init(f(5), f(3), f(1))
    }
    /// Gleiche Kraft, anderer Farbton
    public func turned(_ degrees: Double) -> RGB { let c = hsv; return RGB(hue: c.h + degrees, s: c.s, v: c.v) }
    /// Übergang über den Farbkreis. Der gerade Weg zwischen zwei Gegenfarben führt durch Grau.
    public func blended(to o: RGB, _ f: Double) -> RGB {
        let a = hsv, b = o.hsv
        let from = a.s < 0.05 ? b.h : a.h, to = b.s < 0.05 ? from : b.h
        let way = (to - from + 540).truncatingRemainder(dividingBy: 360) - 180
        return RGB(hue: from + way * f, s: a.s + (b.s - a.s) * f, v: a.v + (b.v - a.v) * f)
    }
}

/// Lampenfarbe, wie die Bridge sie bekommt: CIE xy und Helligkeit 0...1
public struct LampColor: Hashable, Sendable {
    public var x, y, brightness: Double
    public init(x: Double, y: Double, brightness: Double) { self.x = x; self.y = y; self.brightness = brightness }
    public static let off = LampColor(x: 0.3127, y: 0.3290, brightness: 0)

    public init(_ c: RGB, brightness: Double) {
        func lin(_ v: Double) -> Double { v > 0.04045 ? pow((v + 0.055) / 1.055, 2.4) : v / 12.92 }
        let r = lin(c.r), g = lin(c.g), b = lin(c.b)
        let X = r * 0.4124 + g * 0.3576 + b * 0.1805
        let Y = r * 0.2126 + g * 0.7152 + b * 0.0722
        let Z = r * 0.0193 + g * 0.1192 + b * 0.9505
        let s = X + Y + Z
        self.init(x: s > 0 ? X / s : 0.3127, y: s > 0 ? Y / s : 0.3290, brightness: brightness)
    }

    /// Farbton für die Vorschau, immer mit voller Leuchtkraft. Helligkeit getrennt anwenden.
    public var hue: RGB {
        let yy = max(y, 0.001), X = x / yy, Z = (1 - x - yy) / yy
        var r = X * 3.2406 - 1.5372 - Z * 0.4986
        var g = -X * 0.9689 + 1.8758 + Z * 0.0415
        var b = X * 0.0557 - 0.2040 + Z * 1.0570
        r = max(0, r); g = max(0, g); b = max(0, b)
        let m = max(r, g, b, 1e-6)
        func enc(_ v: Double) -> Double { v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        return RGB(enc(r / m), enc(g / m), enc(b / m))
    }
}

/// Eine echte Lampe (Gerät an der Bridge)
public struct Lamp: Identifiable, Codable, Hashable, Sendable {
    public var id: String, name: String, room: String?
    public var kind: LampKind
    public init(id: String, name: String, room: String?, kind: LampKind = .bulb) {
        self.id = id; self.name = name; self.room = room; self.kind = kind
    }
}

/// Bauform, nur für die Vorschau
public enum LampKind: String, Codable, CaseIterable, Sendable {
    case bulb, spot, strip, tvStrip, tube, playBar, floorLamp, tableLamp, pendant, ceiling, wall, lightChain

    /// `archetype` aus der Hue-Schnittstelle, z. B. "hue_lightstrip_tv"
    public init(archetype: String) {
        switch archetype {
        case "hue_lightstrip": self = .strip
        case "hue_lightstrip_tv", "hue_lightstrip_pc": self = .tvStrip
        case "hue_tube", "ceiling_tube": self = .tube
        case "hue_play": self = .playBar
        case "hue_signe", "floor_shade", "floor_lantern", "bollard", "recessed_floor", "ground_spot": self = .floorLamp
        case "hue_go", "hue_iris", "hue_bloom", "table_shade", "table_wash", "flexible_lamp": self = .tableLamp
        case let a where a.hasPrefix("pendant"): self = .pendant
        case "single_spot", "double_spot", "spot_bulb", "flood_bulb", "hue_centris": self = .spot
        case let a where a.hasPrefix("ceiling") || a == "recessed_ceiling": self = .ceiling
        case let a where a.hasPrefix("wall") || a.hasPrefix("up_and_down"): self = .wall
        case "christmas_tree", "string_light": self = .lightChain
        default: self = .bulb
        }
    }
}

/// Ein steuerbarer Lichtpunkt. x: links -1 ... rechts 1, y: hinten -1 ... vorn (Fernseher) 1, z: Boden -1 ... Decke 1
public struct LightChannel: Identifiable, Codable, Hashable, Sendable {
    public var id: Int, x: Double, y: Double, z: Double, lampIDs: [String]
    public init(id: Int, x: Double, y: Double, z: Double, lampIDs: [String]) {
        self.id = id; self.x = x; self.y = y; self.z = z; self.lampIDs = lampIDs
    }
}

public struct EntertainmentArea: Identifiable, Codable, Hashable, Sendable {
    public var id: String, name: String, lamps: [Lamp], channels: [LightChannel]
    /// true, wenn gerade eine andere App (z. B. Hue Sync) dorthin streamt
    public var isStreaming: Bool
    public init(id: String, name: String, lamps: [Lamp], channels: [LightChannel], isStreaming: Bool) {
        self.id = id; self.name = name; self.lamps = lamps; self.channels = channels; self.isStreaming = isStreaming
    }
}

public enum ShowStyle: String, Codable, CaseIterable, Sendable {
    case techno = "Techno" // dunkler Raum, eine Farbe, jeder Kick wandert, Breaks atmen, Drops knallen
    case puls = "Puls"   // Kick und Snare klar auf getrennten Lampen
    case fluss = "Fluss" // weiche Farbwellen im Takt, für ruhige Musik
    case club = "Club"   // harte Kontraste, Farbsprünge auf jeden Schlag
}

public enum PaletteChoice: Codable, Hashable, Sendable {
    case auto          // aus Tonart und Gefühl
    case cover         // aus dem Albumcover in Apple Music
    case fixed(String) // Palette.name
}

public struct Palette: Codable, Hashable, Sendable {
    public var name: String
    public var colors: [RGB] // 3 Grundfarben + 1 Akzent
    public init(name: String, colors: [RGB]) { self.name = name; self.colors = colors }
    init(_ name: String, _ hex: [UInt32]) { self.init(name: name, colors: hex.map(RGB.init(hex:))) }

    /// Ausschließlich Weiß, nur die Helligkeit spielt
    public static let white = Palette("Nur Weiß", [0xFFFFFF, 0xFFFFFF, 0xFFFFFF, 0xFFFFFF])
    /// true, wenn die Palette nur eine einzige Farbe kennt
    public var isSingleColor: Bool { Set(colors).count == 1 }

    public static let all: [Palette] = [
        Palette("Nachtblau", [0x1030FF, 0x5A1BFF, 0x0090FF, 0xC8E4FF]),
        Palette("Violett", [0x8A00FF, 0xFF1AA8, 0x3A10FF, 0xFFC0EE]),
        Palette("Ozean", [0x0060FF, 0x00C8D8, 0x2A1AFF, 0xC8F6FF]),
        Palette("Rubin", [0xE0002A, 0x8A00C8, 0xFF4A10, 0xFFC4B8]),
        Palette("Gold", [0xFFB000, 0xFF5A1F, 0xFF2A5A, 0xFFEDC0]),
        Palette("Glut", [0xFF3B0A, 0xFF7A00, 0xD1002C, 0xFFD090]),
        Palette("Aurora", [0x00E08A, 0x00A0FF, 0x7A2BFF, 0xC8FFE0]),
        Palette("Neon", [0xFF0A78, 0x6A00FF, 0x00C2FF, 0xFFE0F4]),
        // Techno: fast einfarbig, der Akzent ist kaltes Weiß
        Palette("Warehouse", [0xFF0010, 0xD80000, 0xFF2A00, 0xE8F0FF]),
        Palette("Acid", [0x4CFF00, 0x00FF50, 0xB4FF00, 0xF0FFE0]),
        Palette("Bunker", [0x0018FF, 0x3000FF, 0x0050FF, 0xE8F0FF]),
        Palette("Stahl", [0xBFD4FF, 0x7FA8FF, 0xE0EAFF, 0xFFFFFF]),
        white,
    ]
}

/// Techno: Weg des Kicks durch den Raum
public enum KickMotion: String, Codable, CaseIterable, Sendable {
    case kreis = "Kreis", pingpong = "Ping-Pong", zufall = "Zufall", alle = "Alle"
}

public struct ShowSettings: Codable, Equatable, Sendable {
    public var style = ShowStyle.techno
    public var palette = PaletteChoice.auto
    public var intensity = 0.7      // 0...1
    public var maxBrightness = 1.0  // 0.1...1
    /// Feinkorrektur in ms: plus = Licht später, minus = Licht früher
    public var offsetMs = 0.0
    public var motion = KickMotion.kreis
    public var showHats = true
    /// Techno: Farbwechsel alle 4, 8, 16 oder 32 Takte
    public var phraseBars = 8
    /// Wie stark die Stimme das Licht führt, 0...1
    public var voice = 0.8
    /// Wie bunt es zugeht, 0 = fast einfarbig, 1 = jeder Kick eine andere Farbe
    public var colorPlay = 0.7
    /// Automatik: Stil, Kick-Weg, Wucht und Farbtempo wählt die App selbst. Wer einen Stil antippt, schaltet sie aus.
    public var autopilot = true
    public init() {}

    /// Fehlende Felder bekommen ihren Standardwert, damit ein Update nie die eigenen Einstellungen löscht.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ or: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? or }
        style = get(.style, style); palette = get(.palette, palette); intensity = get(.intensity, intensity)
        maxBrightness = get(.maxBrightness, maxBrightness); offsetMs = get(.offsetMs, offsetMs); motion = get(.motion, motion)
        showHats = get(.showHats, showHats); phraseBars = get(.phraseBars, phraseBars); voice = get(.voice, voice)
        autopilot = get(.autopilot, autopilot); colorPlay = get(.colorPlay, colorPlay)
        // Unsinnige Werte auf den Bereich der Regler holen
        func fit(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, v)) }
        intensity = fit(intensity, 0, 1); maxBrightness = fit(maxBrightness, 0.1, 1); offsetMs = fit(offsetMs, -300, 300)
        voice = fit(voice, 0, 1); colorPlay = fit(colorPlay, 0, 1)
        if ![4, 8, 16, 32].contains(phraseBars) { phraseBars = 8 }
    }
}

/// Gespeicherter Look. Der Versatz gehört zum Ausgabegerät und wird beim Abrufen nie überschrieben.
public struct ShowScene: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID, name: String, settings: ShowSettings
    public init(id: UUID = UUID(), name: String, settings: ShowSettings) { self.id = id; self.name = name; self.settings = settings }
    /// Fehlt ein Feld, bleibt die Szene trotzdem erhalten. Sonst wären mit ihr alle anderen weg.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ or: @autoclosure () -> T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? or() }
        self.init(id: get(.id, UUID()), name: get(.name, "Szene"), settings: get(.settings, ShowSettings()))
    }
    public static func == (a: ShowScene, b: ShowScene) -> Bool { a.id == b.id && a.name == b.name && a.settings == b.settings }
    public func hash(into h: inout Hasher) { h.combine(id) }

    public static let starters: [ShowScene] = {
        func make(_ name: String, _ change: (inout ShowSettings) -> Void) -> ShowScene {
            var s = ShowSettings(); s.autopilot = false; change(&s); return ShowScene(name: name, settings: s)
        }
        return [
            make("Warehouse") { $0.palette = .fixed("Warehouse"); $0.intensity = 0.9; $0.phraseBars = 16; $0.colorPlay = 0.25 },
            make("Weißglut") { $0.palette = .fixed(Palette.white.name); $0.intensity = 1; $0.motion = .zufall },
            make("Peak Time") { $0.intensity = 1; $0.motion = .alle; $0.phraseBars = 4; $0.colorPlay = 1 },
            make("Vocals") { $0.style = .puls; $0.voice = 1; $0.intensity = 0.6 },
            make("Afterhour") { $0.style = .fluss; $0.intensity = 0.45; $0.maxBrightness = 0.6; $0.voice = 0.8 },
        ]
    }()
}

/// Merkt sich, welche Szene an ist und was vorher lief, damit man sie auch wieder abwählen kann.
public struct SceneSwitch: Codable, Equatable, Sendable {
    public private(set) var active: UUID?
    private var before: ShowSettings?
    public init(active: UUID? = nil) { self.active = active }

    /// Antippen: schaltet die Szene ein, noch mal antippen schaltet sie wieder aus. Liefert, was jetzt gelten soll.
    public mutating func press(_ scene: ShowScene, now: ShowSettings) -> ShowSettings {
        var next: ShowSettings
        if active == scene.id {
            // Ohne Vorgeschichte, oder wenn vorher dasselbe lief: zurück zur Automatik
            var auto = ShowSettings()
            auto.maxBrightness = now.maxBrightness
            next = auto
            if var b = before {
                b.offsetMs = scene.settings.offsetMs
                if b != scene.settings { next = b }
            }
            clear()
        } else {
            if active == nil { before = now } // von Szene zu Szene bleibt der Stand davor erhalten
            active = scene.id
            next = scene.settings
        }
        next.offsetMs = now.offsetMs // gehört zum Ausgabegerät, nicht zum Look
        return next
    }

    /// Gerade gespeicherter Look ist gleich als Szene an
    public mutating func saved(_ scene: ShowScene) { if active == nil { before = nil }; active = scene.id }
    /// Szene endet, der Look bleibt (Stil von Hand gewählt, Szene gelöscht)
    public mutating func clear() { active = nil; before = nil }
}

public enum Section: String, Sendable {
    case stille = "Stille", ruhig = "Ruhig", groove = "Groove", aufbau = "Aufbau", drop = "Drop"
}

/// Was die Stimme gerade macht
public struct VoiceReading: Equatable, Sendable {
    /// 0...1: singt oder rappt gerade jemand? Träge und verlässlich.
    public var presence = 0.0
    /// 0...1: Verlauf der Stimme, folgt Silben und gehaltenen Tönen. Ohne Stimme 0.
    public var level = 0.0
    /// 0...1: Tonhöhe innerhalb des Umfangs dieser Stimme, 0.5 wenn unklar
    public var pitch = 0.5
    /// 0...1: gehaltener Ton (1) oder schnelle Silben und Rap (0)
    public var sustain = 0.0
    /// springt beim Beginn einer neuen Zeile auf 1 und klingt ab
    public var phrase = 0.0
    public init() {}
}

/// Gefühl der Musik, träge über mehrere Sekunden
public struct Feeling: Equatable, Sendable {
    /// 0 ruhig ... 1 aufgedreht
    public var arousal = 0.5
    /// 0 traurig oder düster ... 1 fröhlich
    public var valence = 0.5
    /// 0 weich und warm ... 1 hart und rau
    public var hardness = 0.5
    /// z. B. "Euphorisch", "Melancholisch", "Düster", "Hypnotisch", leer wenn unbekannt
    public var name = ""
    public init() {}
}

/// Alles, was die Oberfläche live zeigt (ca. 30 Mal pro Sekunde)
public struct LiveState: Sendable {
    public var bpm = 0.0
    public var beatConfidence = 0.0      // 0...1
    public var beatPhase = 0.0           // 0...1 innerhalb eines Schlags
    public var beatInBar = 0             // 0...3
    public var section = Section.stille
    public var energy = 0.0              // 0...1
    public var build = 0.0               // 0...1, Spannung vor dem Drop
    public var bass = 0.0, mid = 0.0, high = 0.0      // Pegel 0...1
    public var kick = 0.0, snare = 0.0, hat = 0.0     // abklingende Schläge 0...1
    public var voice = VoiceReading()
    public var feeling = Feeling()
    public var keyName = ""              // z. B. "a-Moll"
    public var paletteName = ""
    /// Stil, der gerade läuft (bei Automatik der selbst gewählte), und warum, z. B. "Vocals im Break"
    public var style = ShowStyle.techno
    public var autoReason = ""
    /// true, wenn die App diese Stelle schon einmal gehört hat
    public var knownSong = false
    /// Sekunden bis zum nächsten bekannten Drop, nil wenn unbekannt
    public var dropIn: Double?
    public var paletteColors: [RGB] = []
    public var lamps: [Int: LampColor] = [:] // LightChannel.id -> Farbe
    public init() {}
}

public struct Track: Equatable, Sendable {
    public var title: String, artist: String
    public var artwork: Data?
    public var colors: [RGB] // 4 Farben aus dem Cover, leer wenn kein Cover
    public init(title: String, artist: String, artwork: Data?, colors: [RGB]) {
        self.title = title; self.artist = artist; self.artwork = artwork; self.colors = colors
    }
}
