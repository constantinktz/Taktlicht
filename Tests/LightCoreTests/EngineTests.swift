import XCTest
import LightModel
@testable import LightCore

final class EngineTests: XCTestCase {
    struct Run { var hits: [Hit] = []; var frames: [(t: Double, s: LiveState)] = []; var engine: Engine }

    /// Spielt wie live: alle 20 ms neuer Ton, dann ein Lichtbild mit `lead` Sekunden Vorlauf.
    func play(_ audio: [Float], lead: Double, settings: ShowSettings = .init()) -> Run {
        let e = Engine(sampleRate: 48000)
        e.settings = settings
        e.director.channels = (0..<6).map { LightChannel(id: $0, x: Double($0 % 3) - 1, y: $0 < 3 ? 1 : -1, z: $0 < 3 ? -1 : 1, lampIDs: []) }
        var run = Run(engine: e)
        e.onHit = { run.hits.append($0) }
        audio.withUnsafeBufferPointer { p in
            for i in stride(from: 0, to: p.count - 960, by: 960) {
                e.process(UnsafeBufferPointer(rebasing: p[i..<(i + 960)]))
                let t = e.heard + lead
                if t > 0 { run.frames.append((t, e.render(at: t))) }
            }
        }
        return run
    }

    func score(_ found: [Double], _ truth: [Double], from: Double, tol: Double) -> (recall: Double, precision: Double, bias: Double) {
        let a = found.filter { $0 > from }, b = truth.filter { $0 > from }
        let hit = b.compactMap { t in a.map { $0 - t }.filter { abs($0) <= tol }.min { abs($0) < abs($1) } }
        let ok = a.filter { x in b.contains { abs($0 - x) <= tol } }
        return (Double(hit.count) / Double(max(1, b.count)), Double(ok.count) / Double(max(1, a.count)),
                hit.reduce(0, +) / Double(max(1, hit.count)))
    }

    /// Momente, in denen die Kick-Lampen sichtbar aufleuchten
    func flashes(_ run: Run) -> [Double] {
        zip(run.frames, run.frames.dropFirst()).filter { $1.s.kick > $0.s.kick + 0.12 }.map { $0.1.t }
    }

    func house(bpm: Double = 126, seconds: Double = 24) -> Synth {
        var s = Synth(seconds: seconds); let b = 60 / bpm
        for i in 0..<Int(seconds / b) {
            let t = 0.2 + Double(i) * b
            s.kick(t); if i % 2 == 1 { s.snare(t) }
            s.hat(t + b / 2)
            if i % 4 == 0 { s.chord([57, 60, 64], t, b * 4 * 0.95) }
        }
        return s
    }

    /// Rap mit halbem Tempo: Snare auf 3, unregelmäßige Kicks, schnelle Hats, 808
    func trap(seconds: Double = 28) -> Synth {
        var s = Synth(seconds: seconds); let b = 60 / 140.0, bar = 4 * b
        for i in 0..<Int(seconds / bar) {
            let t = 0.3 + Double(i) * bar
            for k in [0.0, 0.75, 2.5] { s.kick(t + k * b); s.tone(55, t + k * b, 0.3, 0.12) }
            s.snare(t + 2 * b)
            for h in 0..<8 { s.hat(t + Double(h) * b / 2) }
            s.chord([57, 60, 64], t, bar * 0.95, 0.04)
        }
        return s
    }

    func testTempoUndSchlaegeHouse() {
        let s = house(), run = play(s.audio, lead: -0.1)
        XCTAssertEqual(run.engine.clock.bpm, 126, accuracy: 1)
        let k = score(run.hits.filter { $0.kind == .kick }.map(\.time), s.kicks, from: 3, tol: 0.04)
        let n = score(run.hits.filter { $0.kind == .snare }.map(\.time), s.snares, from: 3, tol: 0.04)
        print("house kick", k, "snare", n, "conf", run.engine.clock.confidence)
        XCTAssertGreaterThan(k.recall, 0.95); XCTAssertGreaterThan(k.precision, 0.9); XCTAssertLessThan(abs(k.bias), 0.012)
        XCTAssertGreaterThan(n.recall, 0.9)
    }

    func testTempoUndSchlaegeTrap() {
        let s = trap(), run = play(s.audio, lead: -0.1)
        let bpm = run.engine.clock.bpm
        print("trap bpm", bpm, "conf", run.engine.clock.confidence)
        XCTAssertTrue(abs(bpm - 140) < 1.5 || abs(bpm - 70) < 1, "\(bpm)")
        let k = score(run.hits.filter { $0.kind == .kick }.map(\.time), s.kicks, from: 3, tol: 0.04)
        let n = score(run.hits.filter { $0.kind == .snare }.map(\.time), s.snares, from: 3, tol: 0.04)
        print("trap kick", k, "snare", n)
        XCTAssertGreaterThan(k.recall, 0.85); XCTAssertGreaterThan(n.recall, 0.9); XCTAssertGreaterThan(n.precision, 0.85)
    }

    func testLichtSitztBeiAirPods() {
        for (name, s) in [("house", house()), ("trap", trap())] {
            let r = score(flashes(play(s.audio, lead: -0.1)), s.kicks, from: 5, tol: 0.05)
            print("airpods", name, r)
            XCTAssertGreaterThan(r.recall, 0.85); XCTAssertLessThan(abs(r.bias), 0.025)
        }
    }

    /// Lautsprecher: Licht muss 65 ms in die Zukunft zeigen, das geht nur über das gemerkte Muster.
    func testLichtSitztBeiLautsprechern() {
        for (name, s) in [("house", house()), ("trap", trap())] {
            let r = score(flashes(play(s.audio, lead: 0.065)), s.kicks, from: 11, tol: 0.05)
            print("speaker", name, r)
            XCTAssertGreaterThan(r.recall, 0.8); XCTAssertGreaterThan(r.precision, 0.8)
        }
    }

    func testDropUndAufbau() {
        var s = Synth(seconds: 40); let b = 60 / 126.0
        for i in 0..<Int(40 / b) {
            let t = Double(i) * b
            let pause = t > 16 && t < 24
            if !pause { s.kick(t); if i % 2 == 1 { s.snare(t) }; s.tone(55, t + b / 2, b * 0.4, 0.15) }
            else {
                let p = (t - 16) / 8, n = p < 0.5 ? 2 : 4
                for k in 0..<n { s.snare(t + Double(k) * b / Double(n), 0.1 + 0.25 * Float(p)) }
            }
            s.hat(t + b / 2); s.chord([57, 60, 64], t, b * 0.95)
        }
        let run = play(s.audio, lead: -0.1)
        let drops = zip(run.frames, run.frames.dropFirst()).filter { $0.s.section != .drop && $1.s.section == .drop }.map { $0.1.t }
        let build = run.frames.filter { $0.t > 18 && $0.t < 24 }.map(\.s.build).max() ?? 0
        print("drops", drops, "build", build)
        XCTAssertTrue(drops.contains { abs($0 - 24) < 0.6 }, "\(drops)")
        XCTAssertLessThanOrEqual(drops.count, 2)
        XCTAssertGreaterThan(build, 0.3)
    }

    /// 145 BPM, Rumble unter dem Kick, Claps auf 2 und 4, Offbeat-Hats, Break ohne Kick, dann Drop
    func testTechno() {
        let tempi = [132.0, 145, 158]
        DispatchQueue.concurrentPerform(iterations: tempi.count) { index in
            let bpm = tempi[index], b = 60 / bpm, breakAt = 48.0 * b, dropAt = 80.0 * b, end = 112.0 * b
            var s = Synth(seconds: end)
            for i in 0..<112 {
                let t = Double(i) * b
                s.hat(t + b / 2, 0.15); s.tone(110, t, b * 0.9, 0.03)
                if t < breakAt - 0.01 || t > dropAt - 0.01 {
                    s.kick(t, 0.8); for k in 1..<4 { s.tone(46, t + Double(k) * b / 4, b / 4.5, 0.16) }
                    if i % 2 == 1 { s.snare(t, 0.25) }
                } else { s.chord([57, 60, 64, 69], t, b * 0.98, 0.05) }
            }
            let run = play(s.audio, lead: -0.1), k = score(flashes(run), s.kicks, from: 6, tol: 0.05)
            let drops = zip(run.frames, run.frames.dropFirst()).filter { $0.s.section != .drop && $1.s.section == .drop }.map { $0.1.t }
            func room(_ a: Double, _ z: Double) -> [Double] { run.frames.filter { $0.t > a && $0.t < z }.map { $0.s.lamps.values.map(\.brightness).max() ?? 0 } }
            let groove = room(breakAt - 8 * b, breakAt), pause = room(breakAt + 6 * b, dropAt - 2 * b)
            print("techno", bpm, "->", run.engine.clock.bpm, k, "drops", drops, "soll", dropAt, "groove", groove.min()!, groove.max()!, "break", pause.max()!)
            XCTAssertEqual(run.engine.clock.bpm, bpm, accuracy: 1.5)
            XCTAssertGreaterThan(k.recall, 0.95); XCTAssertGreaterThan(k.precision, 0.9)
            XCTAssertTrue(drops.contains { abs($0 - dropAt) < 0.5 })
            XCTAssertGreaterThan(groove.max()!, 0.75); XCTAssertLessThan(groove.min()!, 0.3); XCTAssertLessThan(pause.max()!, 0.6)
        }
    }

    /// Zweites Hören: Der Drop ist bekannt. Countdown, ein Schlag dunkel, dann auf den Punkt.
    func testKenntDenDropBeimZweitenMal() {
        let bpm = 140.0, b = 60 / bpm, breakAt = 48.0 * b, dropAt = 80.0 * b, end = 104.0 * b, pause = 4.0
        var one = Synth(seconds: end)
        for i in 0..<104 {
            let t = Double(i) * b
            s(&one, i, t, b, breakAt, dropAt)
        }
        let audio = one.audio + [Float](repeating: 0, count: Int(48000 * pause)) + one.audio
        let run = play(audio, lead: -0.1), offset = Double(one.audio.count) / 48000 + pause, drop = offset + dropAt
        func top(_ a: Double, _ z: Double) -> Double { run.frames.filter { $0.t > drop + a && $0.t < drop + z }.map { $0.s.lamps.values.map(\.brightness).max() ?? 0 }.max() ?? 0 }
        XCTAssertTrue(run.frames.allSatisfy { $0.t > offset || $0.s.dropIn == nil }, "beim ersten Hören darf nichts angesagt werden")
        let said = run.frames.filter { $0.t > offset && $0.s.dropIn != nil }
        print("gedächtnis angesagt ab", said.first.map { drop - $0.t } ?? -1, "s vorher, dunkel", top(-0.8 * b, -0.03), "drop", top(-0.02, 0.1))
        var last = -1.0
        for f in said where abs(f.t + f.s.dropIn! - last) > 0.1 { last = f.t + f.s.dropIn!; print("ansage", f.t - offset, "->", last - offset, "soll", dropAt, f.s.section) }
        XCTAssertGreaterThan(said.count, 100)
        for f in said where f.t < drop - 0.1 { XCTAssertEqual(f.t + f.s.dropIn!, drop, accuracy: 0.06) }
        XCTAssertLessThan(top(-0.8 * b, -0.03), 0.05)
        XCTAssertGreaterThan(top(-0.02, 0.1), 0.8)
    }
    private func s(_ s: inout Synth, _ i: Int, _ t: Double, _ b: Double, _ breakAt: Double, _ dropAt: Double) {
        s.hat(t + b / 2, 0.15); s.tone([110, 98, 131, 87][(i / 4) % 4], t, b * 0.9, 0.05)
        if t < breakAt - 0.01 || t > dropAt - 0.01 {
            s.kick(t, 0.8); for k in 1..<4 { s.tone(46, t + Double(k) * b / 4, b / 4.5, 0.16) }
            if i % 2 == 1 { s.snare(t, 0.25) }
        } else { s.chord([57 + (i / 4) % 5, 60 + (i / 8) % 3, 64, 69 + (i / 2) % 4], t, b * 0.98, 0.05) }
    }

    func testStilleUndLeise() {
        var s = house(seconds: 12)
        s.audio += [Float](repeating: 0, count: 48000 * 6)
        let run = play(s.audio, lead: -0.1), end = run.frames.last!.s
        XCTAssertEqual(end.section, .stille)
        XCTAssertTrue(end.lamps.values.allSatisfy { $0.brightness < 0.1 })
        // Gleiche Musik bei 5 % Lautstärke muss genauso erkannt werden
        let quiet = house(), q = play(quiet.audio.map { $0 * 0.05 }, lead: -0.1)
        XCTAssertEqual(q.engine.clock.bpm, 126, accuracy: 1)
    }

    func testGrenzenUndHelligkeit() {
        var set = ShowSettings(); set.maxBrightness = 0.4; set.style = .club; set.intensity = 1
        for f in play(house(seconds: 10).audio, lead: -0.1, settings: set).frames {
            for l in f.s.lamps.values {
                XCTAssertTrue((0...0.4001).contains(l.brightness)); XCTAssertTrue((0...0.8).contains(l.x) && (0...0.9).contains(l.y))
            }
        }
    }

    func testTonart() {
        var s = Synth(seconds: 12)
        for i in 0..<3 { for (k, c) in [[57, 60, 64], [62, 65, 69], [64, 68, 71], [57, 60, 64]].enumerated() { s.chord(c, Double(i * 4 + k), 0.98, 0.1) } }
        let run = play(s.audio, lead: -0.1)
        XCTAssertEqual(run.engine.keyName, "a-Moll")
    }
}
