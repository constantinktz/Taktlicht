import XCTest
import LightModel
@testable import LightCore

/// Spielt ganze Lieder als Verlauf durch die Automatik, ohne Ton.
final class AutopilotTests: XCTestCase {
    private struct Part {
        var bars: Double, kick = true, energy = 0.65, build = 0.0, drop = false
        var voice = 0.0, sustain = 0.5, section = Section.groove
    }
    private struct Shot { var t: Double, d: Autopilot.Decision, part: Int, bar: Double }

    private func play(_ parts: [Part], bpm: Double, arousal: Double = 0.7, valence: Double = 0.5, hardness: Double = 0.45,
                      confidence: Double = 0.9, pilot: Autopilot = Autopilot(), start: Double = 0,
                      disturb: ((inout Autopilot.Input) -> Void)? = nil) -> [Shot] {
        var out: [Shot] = []
        let bar = 240 / bpm
        var t = start, musicBar = 0.0, lastKick = start, lastDrop = -100.0
        for (n, p) in parts.enumerated() {
            let end = t + p.bars * bar
            if p.drop { lastDrop = t }
            let from = t
            while t < end {
                if p.kick, (musicBar * 4).truncatingRemainder(dividingBy: 1) < 0.06 { lastKick = t }
                var i = Autopilot.Input()
                i.time = t; i.bar = musicBar; i.bpm = bpm; i.confidence = confidence
                i.energy = p.energy; i.build = p.build * (t - from) / (end - from); i.section = p.section
                i.sinceKick = t - lastKick; i.sinceDrop = t - lastDrop
                i.voice.presence = p.voice; i.voice.level = p.voice; i.voice.sustain = p.sustain
                i.feeling.arousal = arousal; i.feeling.valence = valence; i.feeling.hardness = hardness
                disturb?(&i)
                out.append(Shot(t: t, d: pilot.update(i), part: n, bar: musicBar))
                t += 0.02; musicBar += 0.02 / bar
            }
        }
        return out
    }

    private func changes<T: Equatable>(_ s: [Shot], _ v: (Shot) -> T) -> [(at: Shot, to: T)] {
        zip(s, s.dropFirst()).filter { v($0) != v($1) }.map { ($1, v($1)) }
    }
    private func share(_ s: [Shot], part: Int, skip: Double = 0, _ ok: (Shot) -> Bool) -> Double {
        let p = s.filter { $0.part == part }, from = (p.first?.t ?? 0) + skip, q = p.filter { $0.t >= from }
        return Double(q.filter(ok).count) / Double(max(1, q.count))
    }
    private func show(_ name: String, _ s: [Shot]) {
        print("== \(name)")
        for c in changes(s, { "\($0.d.style.rawValue), \($0.d.motion.rawValue), \($0.d.phraseBars) Takte, \($0.d.reason)" }) {
            print(String(format: "%5.0f s  %@  Wucht %.2f", c.at.t, c.to, c.at.d.punch))
        }
    }

    private let set: [Part] = [
        Part(bars: 32, energy: 0.5), Part(bars: 32, energy: 0.7),
        Part(bars: 14, kick: false, energy: 0.35, section: .ruhig),
        Part(bars: 8, kick: false, energy: 0.5, build: 1, section: .aufbau),
        Part(bars: 40, energy: 0.9, drop: true, section: .drop),
        Part(bars: 16, kick: false, energy: 0.35, voice: 0.9, sustain: 0.8, section: .ruhig),
        Part(bars: 56, energy: 0.85, drop: true, section: .drop), Part(bars: 12, energy: 0.6),
    ]

    func testTechnoSet() {
        let s = play(set, bpm: 136)
        show("Techno-Set", s)
        XCTAssertGreaterThan(share(s, part: 1) { $0.d.style == .techno }, 0.99)
        XCTAssertGreaterThan(share(s, part: 2, skip: 3) { $0.d.style == .fluss && $0.d.reason == "Break" }, 0.95)
        XCTAssertTrue(s.filter { $0.part == 3 }.last!.d.reason == "Spannung steigt")
        XCTAssertGreaterThan(share(s, part: 5, skip: 4) { $0.d.reason == "Vocals im Break" && $0.d.style == .fluss }, 0.95)
        for part in [4, 6] {
            let drop = s.first { $0.part == part }!
            XCTAssertEqual(drop.d.reason, "Drop"); XCTAssertEqual(drop.d.motion, .alle); XCTAssertEqual(drop.d.style, .techno)
            XCTAssertGreaterThan(drop.d.punch, 1.25)
            let later = s.first { $0.part == part && $0.t > drop.t + 5.5 * 240 / 136 }!
            XCTAssertTrue([.kreis, .pingpong].contains(later.d.motion))
        }
        // Stilwechsel je Minute
        let minutes = (s.last!.t - s.first!.t) / 60
        XCTAssertGreaterThan(minutes, 5.9)
        XCTAssertLessThan(Double(changes(s) { $0.d.style }.count) / minutes, 2)
        XCTAssertGreaterThanOrEqual(Set(s.map(\.d.motion)).count, 4)
        // Kick-Weg: außer beim Drop nie vor acht Takten
        let ways = changes(s) { $0.d.motion }
        for (a, b) in zip(ways, ways.dropFirst()) where b.at.d.reason != "Drop" && a.at.d.reason != "Drop" {
            XCTAssertGreaterThan(b.at.bar - a.at.bar, 7.9)
        }
    }

    func testWegeWiederholenSichNichtStur() {
        let s = play([Part(bars: 200, energy: 0.7)], bpm: 134)
        let ways = changes(s) { $0.d.motion }.map(\.to)
        XCTAssertGreaterThan(ways.count, 12)
        let blocks = stride(from: 0, to: ways.count - 2, by: 3).map { Array(ways[$0..<($0 + 3)]) }
        for (a, b) in zip(blocks, blocks.dropFirst()) { XCTAssertNotEqual(a, b) }
        // Gleiche Eingaben, gleicher Ablauf
        XCTAssertEqual(ways, changes(play([Part(bars: 200, energy: 0.7)], bpm: 134)) { $0.d.motion }.map(\.to))
        // Abwechslung beim Stil, aber lange Strecken
        let styles = changes(s) { $0.d.style }
        XCTAssertTrue((1...6).contains(styles.count), "\(styles.count)")
        for (a, b) in zip(styles, styles.dropFirst()) { XCTAssertGreaterThan(b.at.bar - a.at.bar, 7.9) }
        // Immer an der Taktgrenze
        for c in styles { XCTAssertLessThan(c.at.bar.truncatingRemainder(dividingBy: 1), 0.03) }
    }

    func testPopBalladeRapHardcore() {
        let pop = play([Part(bars: 4, energy: 0.4), Part(bars: 16, energy: 0.5, voice: 0.9), Part(bars: 8, energy: 0.85, voice: 1, sustain: 0.8),
                        Part(bars: 4, energy: 0.6), Part(bars: 16, energy: 0.5, voice: 0.9), Part(bars: 16, energy: 0.9, voice: 1, sustain: 0.8)],
                       bpm: 108, arousal: 0.6, valence: 0.75, hardness: 0.35)
        show("Pop", pop)
        XCTAssertEqual(pop.last { $0.part == 0 }!.d.style, .puls)
        XCTAssertGreaterThan(share(pop, part: 2) { $0.d.style == .puls }, 0.95)
        XCTAssertGreaterThan(share(pop, part: 5) { $0.d.reason == "Stimme führt" }, 0.9)
        XCTAssertLessThanOrEqual(changes(pop) { $0.d.style }.count, 3)
        XCTAssertGreaterThan(pop.last!.d.punch, pop.last { $0.part == 1 }!.d.punch)

        let ballad = play([Part(bars: 40, kick: false, energy: 0.3, voice: 0.8, sustain: 0.9, section: .ruhig)], bpm: 70, arousal: 0.25, hardness: 0.1, confidence: 0.2)
        show("Ballade", ballad)
        XCTAssertEqual(ballad.last!.d.style, .fluss); XCTAssertEqual(ballad.last!.d.reason, "Ruhig, Stimme führt")
        XCTAssertLessThan(ballad.last!.d.punch, 0.8); XCTAssertEqual(changes(ballad) { $0.d.style }.count, 1)

        let rap = play([Part(bars: 40, energy: 0.65, voice: 0.85, sustain: 0.1)], bpm: 142, arousal: 0.65, hardness: 0.5)
        show("Rap", rap)
        XCTAssertEqual(rap.last!.d.style, .puls); XCTAssertEqual(rap.last!.d.reason, "Stimme führt")

        let hard = play([Part(bars: 80, energy: 0.95)], bpm: 172, arousal: 0.95, hardness: 0.9)
        show("Hardcore", hard)
        XCTAssertTrue(hard.allSatisfy { [.techno, .club].contains($0.d.style) }); XCTAssertGreaterThan(hard.last!.d.punch, 1.15)
    }

    func testStoerungenMachenNichtsKaputt() {
        // Eins springt alle paar Sekunden, Fehlkick im Break, einzelne Aussetzer vor dem Takt
        var n = 0, shift = 0.0
        let s = play(set, bpm: 136) { i in
            n += 1
            if n % 400 == 0 { shift += 0.25 * Double(n / 400 % 3 + 1) }
            i.bar += shift
            if n % 700 < 8 { i.sinceKick = Double(n % 700) * 0.02 }
        }
        XCTAssertLessThan(changes(s) { $0.d.style }.count, 14)
        XCTAssertGreaterThan(share(s, part: 2, skip: 3) { $0.d.style == .fluss }, 0.9)
        // Unsicherer Takt: der Kick-Weg bleibt, wie er ist
        let vague = play([Part(bars: 60, energy: 0.7)], bpm: 130, confidence: 0.15)
        XCTAssertEqual(changes(vague) { $0.d.motion }.count, 0)
        // Kurzer Aussetzer von einem Takt ist kein Break
        let gap = play([Part(bars: 24), Part(bars: 1, kick: false), Part(bars: 24)], bpm: 136)
        XCTAssertFalse(gap.contains { $0.d.style == .fluss })
        XCTAssertTrue(s.allSatisfy { (0.6...1.3).contains($0.d.punch) })
    }

    func testStilleUndNeuesLied() {
        let p = Autopilot()
        let a = play([Part(bars: 60, energy: 0.9)], bpm: 140, hardness: 0.6, pilot: p)
        let pause = play([Part(bars: 2, kick: false, energy: 0, section: .stille)], bpm: 140, pilot: p, start: a.last!.t + 0.02)
        XCTAssertEqual(pause.last!.d.reason, "")
        let b = play([Part(bars: 24, kick: false, energy: 0.3, voice: 0.8, sustain: 0.9, section: .ruhig)], bpm: 72,
                     arousal: 0.25, hardness: 0.1, confidence: 0.2, pilot: p, start: pause.last!.t + 0.02)
        let calm = b.first { $0.d.style == .fluss }
        XCTAssertNotNil(calm); XCTAssertLessThan((calm?.t ?? 99) - b[0].t, 10)
    }
}
