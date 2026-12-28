import XCTest
import LightModel
@testable import LightCore

final class RhythmTests: XCTestCase {
    private let base = EngineTests()

    /// Hi-Hat direkt auf dem Kick darf nicht als Snare zählen, ein Clap auf dem Kick schon.
    func testKickMitHatIstKeineSnare() {
        let b = 60 / 138.0
        var s = Synth(seconds: 22)
        for i in 0..<Int(22 / b) {
            let t = 0.2 + Double(i) * b
            s.kick(t); s.hat(t, 0.15); s.hat(t + b / 2, 0.15)
            if i % 4 == 3 { s.snare(t, 0.25) }
        }
        let run = base.play(s.audio, lead: -0.1)
        let r = base.score(run.hits.filter { $0.kind == .snare }.map(\.time), s.snares, from: 5, tol: 0.04)
        XCTAssertGreaterThan(r.recall, 0.9); XCTAssertGreaterThan(r.precision, 0.85)
    }

    /// 30 s Break nur mit Fläche: Die Uhr zählt durch und sitzt beim Drop noch auf dem Schlag.
    func testUhrLaeuftImBreakDurch() {
        let b = 60 / 140.0, from = 48 * b, to = 116 * b
        var s = Synth(seconds: 128 * b)
        for i in 0..<128 {
            let t = Double(i) * b
            if t < from - 0.01 || t > to - 0.01 { s.kick(t); s.hat(t + b / 2) }
            // Fläche mit Einsätzen neben dem Raster, die den Takt nicht verziehen dürfen
            if i % 8 == 0 { s.chord([57, 60, 64], t + 0.31 * b, 7.5 * b, 0.05) }
        }
        let e = Engine(sampleRate: 48000)
        var jumpsBefore = -1, worst = 0.0
        s.audio.withUnsafeBufferPointer { p in
            for i in stride(from: 0, to: p.count - 960, by: 960) {
                e.process(UnsafeBufferPointer(rebasing: p[i..<(i + 960)]))
                if e.heard > from - 1, jumpsBefore < 0 { jumpsBefore = e.clock.jumps }
                if e.heard > from, e.heard < to + 0.5 {
                    let pos = e.clock.beat(at: (e.heard / b).rounded() * b)
                    worst = max(worst, abs(pos - pos.rounded()) * b)
                }
            }
        }
        XCTAssertEqual(e.clock.jumps, jumpsBefore, "Uhr ist gesprungen")
        XCTAssertLessThan(worst, 0.06)
    }

    /// Bass zwischen den Kicks (Offbeat oder rollende Sechzehntel) darf nicht als Kick blitzen.
    func testBassIstKeinKick() {
        let b = 60 / 140.0
        for (name, slots) in [("offbeat", [0.5]), ("rolling", [0.25, 0.5, 0.75])] {
            var s = Synth(seconds: 20)
            for i in 0..<Int(20 / b) {
                let t = 0.2 + Double(i) * b
                s.kick(t); s.hat(t + b / 2); if i % 2 == 1 { s.snare(t, 0.25) }
                for x in slots { s.tone([55, 55, 65.4, 49][i % 4], t + x * b, b * 0.22, 0.25) }
            }
            let run = base.play(s.audio, lead: -0.1), found = run.hits.filter { $0.kind == .kick }.map(\.time)
            let r = base.score(found, s.kicks, from: 8, tol: 0.04)
            print("bass", name, r)
            XCTAssertGreaterThan(r.recall, 0.97, name); XCTAssertGreaterThan(r.precision, 0.93, name)
        }
    }

    /// Zusätzliche echte Kicks im geraden Beat (Fill alle 4 Takte) kommen durch.
    func testKickFillBleibt() {
        let b = 60 / 138.0
        var s = Synth(seconds: 28), fills: [Double] = []
        for i in 0..<Int(28 / b) {
            let t = 0.2 + Double(i) * b
            s.kick(t); s.hat(t + b / 2)
            if i % 16 == 15 { s.kick(t + b / 2); fills.append(t + b / 2) }
        }
        let run = base.play(s.audio, lead: -0.1)
        let r = base.score(run.hits.filter { $0.kind == .kick }.map(\.time), fills, from: 8, tol: 0.04)
        print("fill", r)
        XCTAssertEqual(r.recall, 1)
    }

    func testTaktSitztSchnell() {
        let s = base.house(bpm: 140, seconds: 8), e = Engine(sampleRate: 48000)
        var ready: Double?
        s.audio.withUnsafeBufferPointer { p in
            for i in stride(from: 0, to: p.count - 960, by: 960) where ready == nil {
                e.process(UnsafeBufferPointer(rebasing: p[i..<(i + 960)]))
                if e.clock.confidence > 0.35 { ready = e.heard }
            }
        }
        XCTAssertLessThan(ready ?? 99, 3.5)
    }
}
