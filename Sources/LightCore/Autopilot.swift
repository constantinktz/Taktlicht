import Foundation
import LightModel

/// Entscheidet wie ein Lichttechniker, welcher Look gerade passt.
///
/// Drop, Break und Spannung greifen sofort. Alles andere wechselt nur an einer Taktgrenze, hält mindestens
/// acht Takte und muss vorher zwei Sekunden lang wirklich gewollt sein. Gezählt werden vergangene Takte,
/// nie die Nummer des Takts, deshalb schadet eine falsche Eins nicht.
final class Autopilot {
    struct Input {
        var time = 0.0, bar = 0.0, bpm = 0.0, confidence = 0.0
        var energy = 0.0, build = 0.0, section = Section.stille
        /// Sekunden seit dem letzten Kick und seit dem letzten Drop
        var sinceKick = 0.0, sinceDrop = 100.0
        var voice = VoiceReading(), feeling = Feeling()
    }
    struct Decision: Equatable {
        var style = ShowStyle.techno, motion = KickMotion.kreis, phraseBars = 8
        /// Wird mit dem Regler Intensität verrechnet, 0.6...1.3
        var punch = 1.0
        /// Kurz und deutsch für die Oberfläche, z. B. "Vocals im Break"
        var reason = ""
    }

    private enum Mode { case groove, hard, vocal, calm, drop, breakdown, tension }
    private static let minBars = 8.0, minWish = 2.0, dropBars = 4.0

    private(set) var current = Decision()
    private var mode = Mode.groove, wish = Mode.groove, wishSince = 0.0
    private var lastTime: Double?, lastBar = 0.0, songTime = 0.0, silence = 0.0
    /// Vergangene Takte seit dem letzten Wechsel von Stil und Kick-Weg
    private var styleBars = 0.0, motionBars = 0.0, clubBars = 0.0
    private var energy = 0.5, energyLong = 0.5, beatness = 0.0, kickRun = 0.0
    private var voiceNow = 0.0, voiceLong = 0.0
    private var bag: [KickMotion] = [], lastBag: [KickMotion] = [], dice: UInt32 = 2463534242, drops = 0, dropSeen = false

    init() {}

    func reset() {
        let keep = dice, count = drops
        let fresh = Autopilot()
        current = fresh.current; mode = .groove; wish = .groove; wishSince = 0
        lastTime = nil; songTime = 0; silence = 0; styleBars = 0; motionBars = 0; clubBars = 0
        energy = 0.5; energyLong = 0.5; beatness = 0; kickRun = 0; voiceNow = 0; voiceLong = 0
        bag = []; lastBag = []; dropSeen = false
        dice = keep; drops = count // Das nächste Lied soll nicht genauso ablaufen wie das letzte
    }

    /// Alle 20 ms. Wechsel nur an sinnvollen Stellen.
    func update(_ i: Input) -> Decision {
        let dt = min(0.1, max(0, i.time - (lastTime ?? i.time)))
        lastTime = i.time
        let step = i.bar - lastBar, crossed = i.bar.rounded(.down) != lastBar.rounded(.down)
        lastBar = i.bar

        if i.section == .stille {
            silence += dt
            if silence > 1.5, songTime > 0 { let t = lastTime, b = lastBar; reset(); lastTime = t; lastBar = b; silence = 2 }
            if silence > 1.5 { current.reason = "" }
            return current
        }
        silence = 0
        songTime += dt

        // Ohne sicheren Takt zählt die Zeit: zwei Sekunden gelten als ein Takt
        let sure = i.confidence >= 0.3 && i.bpm > 0
        let beat = sure ? 60 / i.bpm : 0.5
        let passed = sure ? (step > 0 && step < 0.3 ? step : 0) : dt / 2
        let boundary = sure ? crossed : true
        styleBars += passed; motionBars += passed

        func follow(_ v: inout Double, _ to: Double, up: Double, down: Double) {
            v += (1 - exp(-dt / (to > v ? up : down))) * (to - v)
        }
        let kicking = i.sinceKick < 1.7 * beat
        kickRun = kicking ? kickRun + dt : 0
        follow(&beatness, kicking ? 1 : 0, up: 3, down: 12)
        follow(&energy, i.energy, up: 2, down: 4)
        follow(&energyLong, i.energy, up: 20, down: 20)
        follow(&voiceNow, i.voice.presence, up: 0.5, down: 3)
        follow(&voiceLong, i.voice.presence, up: 6, down: 7)

        choose(i, beat: beat, sure: sure, boundary: boundary)
        dress(i, sure: sure, boundary: boundary, dt: dt)
        return current
    }

    // MARK: Lage erkennen

    private func choose(_ i: Input, beat: Double, sure: Bool, boundary: Bool) {
        // Drop: sofort
        let fresh = i.sinceDrop < 0.6
        if fresh, !dropSeen { dropSeen = true; drops += 1; enter(.drop, i); return }
        if !fresh { dropSeen = false }
        if mode == .drop {
            if styleBars >= Self.dropBars, boundary { enter(steady(i), i) }
            return
        }

        // Break: Kick war da und fehlt seit sechs Schlägen. Kurze Aussetzer am Taktende zählen nicht.
        let hadBeat = beatness > 0.35
        if mode != .breakdown, mode != .tension {
            if hadBeat, mode != .calm, i.sinceKick > 6 * beat { enter(i.build > 0.5 ? .tension : .breakdown, i); return }
        } else {
            // Ein einzelner Fehlkick beendet den Break nicht
            if kickRun > 4 * beat, boundary { enter(steady(i), i); return }
            if mode == .breakdown, i.build > 0.5 { enter(.tension, i) }
            else if mode == .tension, i.build < 0.12 { enter(.breakdown, i) }
            // Kommt der Beat sehr lange nicht wieder, ist es kein Break mehr, sondern ein ruhiges Stück
            else if mode == .breakdown, i.sinceKick > 60, boundary { enter(.calm, i) }
            return
        }

        // Alles andere in Ruhe
        let want = steady(i)
        if want != wish { wish = want; wishSince = songTime }
        let settling = songTime < 14
        // Gleiche Lage, aber das Tempo passt nicht zum Look (langsamer Pop im Techno-Kleid)
        if want == mode, mode == .groove, current.style != .club, style(.groove, i) != current.style, boundary,
           songTime > 3, styleBars >= (settling ? 2 : Self.minBars) { enter(.groove, i); return }
        guard want != mode, boundary, songTime - wishSince >= Self.minWish,
              styleBars >= (settling ? 2 : Self.minBars), songTime > 3 else { return }
        enter(want, i)
    }

    /// Dauerzustand, mit Hysterese zugunsten des laufenden
    private func steady(_ i: Input) -> Mode {
        func over(_ v: Double, _ limit: Double, _ m: Mode, _ gap: Double = 0.08) -> Bool { v > (mode == m ? limit - gap : limit) }
        let calmness = 1 - max(i.feeling.arousal, 0.6 * energy + 0.4 * beatness)
        if over(calmness, 0.55, .calm) || (songTime > 6 && beatness < (mode == .calm ? 0.4 : 0.25)) { return .calm }
        if over(voiceLong, 0.55, .vocal, 0.25) { return .vocal }
        if over(i.feeling.hardness, 0.72, .hard) || (i.confidence >= 0.3 && over(i.bpm, 154, .hard, 4)) { return .hard }
        return .groove
    }

    private func enter(_ m: Mode, _ i: Input) {
        let old = style(mode, i)
        mode = m; wish = m; wishSince = songTime; clubBars = 0
        let new = style(m, i)
        if new != current.style || new != old || m == .drop { styleBars = 0 }
        current.style = new
        switch m {
        case .drop:
            current.motion = .alle; current.phraseBars = 4; current.punch = 1.3; motionBars = 0
        case .groove, .hard:
            if current.motion == .alle { // nach dem Drop wandert der Kick wieder
                current.motion = drops % 2 == 0 ? .pingpong : .kreis
                motionBars = 0
            }
        default: break
        }
    }

    private func style(_ m: Mode, _ i: Input) -> ShowStyle {
        switch m {
        case .calm, .breakdown: return .fluss
        case .vocal: return .puls
        case .tension, .hard: return .techno
        case .drop: return voiceLong > 0.55 && i.bpm < 118 ? .puls : .techno
        case .groove:
            // Langsames, weiches ohne Gesang ist kein Techno
            if mode == .groove, current.style == .club { return .club }
            return i.confidence >= 0.3 && i.bpm < 116 && i.feeling.hardness < 0.6 ? .puls : .techno
        }
    }

    // MARK: Look ausgestalten

    private func dress(_ i: Input, sure: Bool, boundary: Bool, dt: Double) {
        let rising = energy - energyLong
        // Kick-Weg und Farbtempo wechseln zusammen, frühestens nach einer Farbphase
        if sure, boundary, mode == .groove || mode == .hard, motionBars >= Double(max(8, current.phraseBars)) - 0.02 {
            motionBars = 0
            current.motion = nextMotion()
            current.phraseBars = energy > 0.82 || rising > 0.1 || mode == .hard ? 4 : energy < 0.5 ? 16 : 8
        }
        // Lange Strecken unter Volldampf bekommen ein Zwischenspiel im Club-Look
        if sure, boundary, mode == .groove || mode == .hard, i.bpm >= 116 || mode == .hard {
            if current.style == .techno, styleBars >= 64, energy > 0.62 { current.style = .club; styleBars = 0 }
            else if current.style == .club, styleBars >= 16 { current.style = .techno; styleBars = 0 }
        }

        let target: Double
        switch mode {
        case .drop: target = 1.3
        case .hard: target = 1.22
        case .groove: target = 0.88 + 0.28 * energy + min(0.12, max(0, rising * 0.8))
        case .vocal: target = 0.85 + 0.25 * energy
        case .tension: target = 1.1
        case .breakdown: target = 0.8 + 0.1 * voiceNow
        case .calm: target = 0.62 + 0.2 * energy
        }
        // Rauf zügig, runter langsam, so klingt der Drop nach
        current.punch += (1 - exp(-dt / (target > current.punch ? 0.8 : 5))) * (target - current.punch)
        current.punch = min(1.3, max(0.6, current.punch))
        current.reason = reason(i)
    }

    private func reason(_ i: Input) -> String {
        let singing = voiceNow > (current.reason.contains("Vocals") || current.reason.contains("Stimme") ? 0.25 : 0.45)
        switch mode {
        case .drop: return "Drop"
        case .tension: return "Spannung steigt"
        case .breakdown: return singing ? "Vocals im Break" : "Break"
        case .calm: return singing ? "Ruhig, Stimme führt" : "Ruhig"
        case .vocal: return "Stimme führt"
        case .hard: return i.bpm > 150 ? "Hart und schnell" : "Harter Groove"
        case .groove: return current.style == .club ? "Peak Time" : "Groove"
        }
    }

    /// Mischt die Wege in wechselnder Reihenfolge. Kein echter Zufall: gleiche Eingaben, gleicher Ablauf.
    private func nextMotion() -> KickMotion {
        if bag.isEmpty {
            var ways: [KickMotion] = [.kreis, .pingpong, .zufall]
            if energy > 0.75 { ways.append(.alle) }
            repeat {
                for k in stride(from: ways.count - 1, to: 0, by: -1) { ways.swapAt(k, roll(k + 1)) }
            } while ways == lastBag || ways.first == current.motion
            bag = ways; lastBag = ways
        }
        return bag.removeFirst()
    }

    private func roll(_ n: Int) -> Int {
        dice ^= dice << 13; dice ^= dice >> 17; dice ^= dice << 5
        return Int(dice % UInt32(n))
    }
}
