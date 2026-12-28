import Foundation
import LightModel

/// Regie für eine Leiste mit vielen Zonen, etwa hinter dem Fernseher. Hier läuft das Licht, statt nur zu blinken.
/// Die Bridge funkt alle 40 ms, deshalb braucht eine Welle rund 0,2 s von einem Ende zum anderen.
struct ZoneShow {
    /// Wechselt alle vier Takte, damit sich nichts totläuft
    enum Trick: CaseIterable { case druckwelle, lauf, haelften, zange, komet, wuerfel }

    struct Scene {
        var dt = 0.02, time = 0.0, bar = 0.0, beat = 0.0, period = 0.5, sure = false
        var energy = 0.0, glow = 0.0, build = 0.0, dropAge = 100.0, power = 1.0
        /// 0 = harter Groove, 1 = ruhig: dann ziehen Farbschleier statt Schlägen
        var calm = 0.0
        /// Nachklang eines Schlags in s
        var tail = 0.09
        var snare = 0.0, hat = 0.0, hats = 0, snares = 0, showHats = true
        /// Wie viel die Stimme zu sagen hat, wie laut und wie hoch sie ist
        var voice = 0.0, voiceLevel = 0.0, height = 0.5
        var color = 0.0, play = 0.7
    }
    struct Zone { var level = 0.0, color = 0.0, white = 0.0, sung = 0.0, rung = 0.0 }

    /// Stellen in `Director.channels`, von links unten über die Mitte nach rechts unten
    let zones: [Int]
    private(set) var trick = Trick.druckwelle
    private var ink: [Double]
    private var wave: (age: Double, strength: Double, color: Double, number: Int) = (10, 0, 0, 0)
    private var turn: Int?, turns = 0

    init(zones: [Int]) { self.zones = zones; ink = zones.indices.map { Double($0) * 0.2 } }

    mutating func kick(_ strength: Double, color: Double, number: Int) { wave = (0, strength, color, number) }
    mutating func drop() { turns = 0; trick = .druckwelle }

    /// Bunt gewürfelt, aber jedes Mal gleich
    private static func dice(_ a: Int, _ b: Int) -> Int {
        var h = UInt32(truncatingIfNeeded: a &* 73_856_093 ^ b &* 19_349_663)
        h ^= h >> 13; h = h &* 0x5bd1_e995; h ^= h >> 15
        return Int(h & 0xffff)
    }

    mutating func render(_ s: Scene) -> [Zone] {
        let part = Int((s.bar / 4).rounded(.down))
        if part != turn {
            if turn != nil { turns += 1; trick = Trick.allCases[turns % Trick.allCases.count] }
            turn = part
        }
        defer { wave.age += s.dt }
        let n = zones.count, travel = min(0.2, 0.42 * s.period)
        let half = s.beat * 2, eighth = half - half.rounded(.down)
        return (0..<n).map { k in
            let u = Double(k) / Double(max(1, n - 1)), out = abs(2 * u - 1), rung = 1 - out
            var z = Zone(level: (0.05 + 0.15 * s.glow * s.energy) * (1 - s.calm), rung: rung)

            // Kick: eine Welle malt die Leiste jedes Mal in einer neuen Farbe an, die Farbe bleibt als Glimmen stehen
            let delay: Double?
            switch trick {
            case .druckwelle: delay = out * travel
            case .zange: delay = (1 - out) * travel
            case .lauf: delay = (wave.number % 2 == 0 ? u : 1 - u) * travel * 1.25
            case .haelften: delay = out < 0.01 || (u < 0.5) == (wave.number % 2 == 0) ? 0 : nil
            case .wuerfel: delay = Self.dice(k, wave.number) % 100 < 45 || k == Self.dice(wave.number, 7) % n ? 0 : nil
            case .komet: delay = out * travel * 0.5
            }
            if let delay, wave.age >= delay {
                let age = wave.age - delay
                if age < s.dt * 1.5 { ink[k] = wave.color + 1.1 * s.play * (u - 0.5) }
                let env = age < Director.hold ? 1 : exp(-(age - Director.hold) / s.tail)
                z.level += env * wave.strength * s.power * (trick == .komet ? 0.55 : 1) * (1 - 0.75 * s.calm)
            }
            z.color = ink[k]
            if trick == .komet, s.calm < 0.5 {
                // Ein Komet kreist, eine Runde in zwei Schlägen, mit buntem Schweif
                let lap = (s.sure ? s.beat / 2 : s.time), head = (lap - lap.rounded(.down)) * Double(n)
                let behind = (head - Double(k) + Double(n)).truncatingRemainder(dividingBy: Double(n))
                let body = exp(-behind / 1.3) * (0.35 + 0.65 * s.energy) * s.power
                if body > z.level { z.level = body; z.color = s.color + s.play * behind * 0.35 }
            }

            // Snare: jede zweite Zone blitzt weiß, beim nächsten Mal die anderen. Hats: einzelne Funken.
            let odd = (k + s.snares) % 2 == 0
            z.level += s.snare * s.power * (odd ? 0.8 : 0.12) * (1 - 0.5 * s.calm)
            if odd { z.white = 0.85 * s.snare * (1 - 0.55 * s.play) }
            if s.showHats, s.energy > 0.25, Self.dice(s.hats, 3) % n == k {
                z.level += 0.5 * s.hat * s.power * (1 - s.calm); z.white = max(z.white, 0.5 * s.hat)
            }

            // Ruhig: zwei Farbschleier ziehen gegeneinander
            if s.calm > 0.01 {
                let a = 0.5 + 0.5 * sin(2 * .pi * (s.bar * 0.25 + u * 1.1)), b = 0.5 + 0.5 * sin(2 * .pi * (0.3 + u * 0.7 - s.bar * 0.17))
                z.level += s.calm * (0.07 + 0.55 * a * (0.35 + 0.65 * b) * (0.45 + 0.55 * s.glow))
                z.color += s.calm * (s.color + s.play * (1.3 * u + 0.8 * b) - z.color)
            }

            // Stimme: Die Leiste füllt sich von unten, je höher der Ton, desto weiter. Ganz oben schließt sich der Bogen.
            if s.voice > 0.01 {
                let filled = min(1, max(0, (s.height + 0.14 - rung) / 0.16)), tip = exp(-pow((rung - s.height) / 0.2, 2))
                let sung = pow(s.voiceLevel, 0.8) * (0.4 * filled + 0.7 * tip) * (0.75 + 0.4 * s.height)
                z.level = z.level * (1 - (0.45 + 0.4 * s.calm) * s.voice) + s.voice * sung
                z.sung = min(1, s.voice * sung * 1.5)
            }

            // Aufbau: von beiden Enden nach oben volllaufen, immer schneller pulsend, zum Schluss weiß
            if s.build > 0.02 {
                let lit = min(1, max(0, (out - (1 - 1.15 * s.build)) / 0.14 + 0.5))
                let phase = s.build > 0.6 ? (eighth * 2).truncatingRemainder(dividingBy: 1) : eighth
                let level = 0.03 + lit * (0.3 + 0.7 * s.build) * (s.sure ? 0.35 + 0.65 * pow(1 - phase, 1.5) : 0.7)
                let k = min(1, s.build * 1.6)
                z.level += k * (level - z.level)
                z.color += k * (s.color + 1.6 * s.play * out - z.color)
                z.white = max(z.white, s.build * s.build * lit); z.sung *= 1 - k
            }

            // Drop: weiße Explosion aus der Mitte, danach kreisen die Farben acht Takte lang
            let since = s.dropAge - out * 0.16
            if since >= 0, since < 1.6 {
                let env = since < Director.hold ? 1 : exp(-(since - Director.hold) / 0.34)
                z.level = max(z.level, env); z.white = max(z.white, since < 0.12 ? 1 : 0.35 * env); z.sung *= 1 - env
            }
            if s.dropAge < 32 * s.period { z.color += s.play * (s.beat * 0.5 + u * 0.8) }
            return z
        }
    }
}
