import XCTest
import LightModel
@testable import LightCore

/// Prüft die Regie direkt, ohne Ton: Stimme, Blackout, Aufbau, Kick-Wege.
final class DirectorTests: XCTestCase {
    private let room = (0..<6).map { LightChannel(id: $0, x: Double($0 % 3) - 1, y: $0 < 3 ? 1 : -1, z: $0 < 3 ? -0.5 : 0.5, lampIDs: []) }

    private func run(_ style: ShowStyle, seconds: Double, voice: Double = 0.6, motion: KickMotion = .kreis,
                     kicks: Bool = false, change: (inout Director.Input, Double) -> Void) -> [[Int: LampColor]] {
        let d = Director(); d.channels = room
        var out: [[Int: LampColor]] = []
        var next = 0.0
        for n in 0..<Int(seconds * 50) {
            let t = Double(n) / 50
            var i = Director.Input()
            i.time = t; i.energy = 0.7; i.section = .groove; i.confidence = 1; i.period = 0.42
            i.beat = t / 0.42; i.bar = i.beat / 4
            i.settings.style = style; i.settings.voice = voice; i.settings.motion = motion
            if kicks, t >= next { d.hit(Hit(kind: .kick, time: t, strength: 0.9), style: style); next += 0.42 }
            change(&i, t)
            out.append(d.render(i))
        }
        return out
    }
    private func mean(_ f: ArraySlice<[Int: LampColor]>) -> Double {
        f.map { $0.values.map(\.brightness).reduce(0, +) / Double($0.count) }.reduce(0, +) / Double(f.count)
    }

    func testStimmeHebtDasLicht() {
        for style in ShowStyle.allCases {
            let f = run(style, seconds: 6) { i, t in if t > 3 { i.voice.presence = 1; i.voice.level = 0.9; i.voice.sustain = 0.8 } }
            XCTAssertGreaterThan(mean(f[200...]), mean(f[100..<150]) + 0.1, "\(style)")
            let off = run(style, seconds: 6, voice: 0) { i, t in if t > 3 { i.voice.presence = 1; i.voice.level = 0.9 } }
            XCTAssertLessThan(abs(mean(off[200...]) - mean(off[100..<150])), 0.12, "\(style)")
        }
    }

    /// Geht die Stimme hoch, klettert das Licht: höhere Lampen, heller, andere Farbe. In jedem Stil.
    func testMelodieKlettert() {
        let stairs = (0..<6).map { LightChannel(id: $0, x: 0, y: 0.5, z: Double($0) / 2.5 - 1, lampIDs: []) }
        for style in ShowStyle.allCases {
            func look(_ pitch: Double) -> (center: Double, sum: Double, top: LampColor) {
                let d = Director(); d.channels = stairs
                var last: [Int: LampColor] = [:]
                for n in 0..<150 {
                    var i = Director.Input()
                    i.time = Double(n) / 50; i.energy = 0.6; i.section = .groove; i.confidence = 1; i.period = 0.5
                    i.beat = i.time * 2; i.bar = i.beat / 4
                    i.settings.style = style; i.settings.voice = 0.8
                    i.voice.presence = 1; i.voice.level = 0.8; i.voice.pitch = pitch
                    last = d.render(i)
                }
                let sum = last.values.map(\.brightness).reduce(0, +)
                return (last.map { Double($0.key) * $0.value.brightness }.reduce(0, +) / sum, sum, last[5]!)
            }
            let low = look(0.05), mid = look(0.5), high = look(0.98)
            print("melodie", style, low.center, mid.center, high.center, "summe", low.sum, mid.sum, high.sum)
            XCTAssertGreaterThan(mid.center, low.center + 0.15, "\(style)")
            XCTAssertGreaterThan(high.sum, low.sum * 1.35, "\(style)")
            XCTAssertGreaterThan(high.top.brightness, 0.75, "\(style)")
            XCTAssertGreaterThan(hypot(high.top.x - low.top.x, high.top.y - low.top.y), 0.05, "\(style)")
        }
    }

    func testKickWege() {
        for motion in KickMotion.allCases {
            let f = run(.techno, seconds: 8, motion: motion, kicks: true) { _, _ in }
            // Wie viele Lampen je Kick voll aufgehen, und dass jede Lampe drankommt
            let peaks = f.map { $0.filter { $0.value.brightness > 0.65 }.map(\.key) }.filter { !$0.isEmpty }
            XCTAssertEqual(Set(peaks.flatMap { $0 }).count, 6, "\(motion)")
            XCTAssertEqual(peaks.map(\.count).max(), motion == .alle ? 6 : 2, "\(motion)")
        }
    }

    /// „Nur Weiß“ heißt nur Weiß: auch bei Stimme, Aufbau, Snare und Stille
    func testNurWeiss() {
        for style in ShowStyle.allCases {
            let f = run(style, seconds: 6, kicks: true) { i, t in
                i.palette = .white
                i.voice.presence = 1; i.voice.level = 0.8; i.voice.pitch = 0.9
                if t > 2 { i.build = 0.7 }
                if t > 4 { i.section = .stille }
            }
            for l in f.dropFirst(100).flatMap(\.values) {
                XCTAssertEqual(l.x, 0.3127, accuracy: 0.002); XCTAssertEqual(l.y, 0.329, accuracy: 0.002)
            }
        }
    }

    func testBlackoutUndAufbau() {
        let e = Engine(sampleRate: 48000); e.director.channels = room
        var s = Synth(seconds: 8); for i in 0..<18 { s.kick(Double(i) * 0.43) }
        var dark: [Double] = [], build = 0.0, afterDrop = 0.0
        s.audio.withUnsafeBufferPointer { p in
            for i in stride(from: 0, to: p.count - 960, by: 960) {
                let t = Double(i) / 48000
                e.process(UnsafeBufferPointer(rebasing: p[i..<(i + 960)]))
                e.blackout = t > 2 && t < 3
                if t > 4, t < 6.5 { e.setManualBuild(true) } else { e.setManualBuild(false) }
                let l = e.render(at: e.heard - 0.1)
                let top = l.lamps.values.map(\.brightness).max() ?? 0
                if t > 2.02, t < 2.98 { dark.append(top) }
                if t > 6, t < 6.4 { build = max(build, l.build) }
                if t > 6.5, t < 6.7 { afterDrop = max(afterDrop, l.lamps.values.map(\.brightness).min() ?? 0) }
            }
        }
        XCTAssertEqual(dark.max(), 0); XCTAssertGreaterThan(build, 0.4); XCTAssertGreaterThan(afterDrop, 0.6)
    }

    /// So wie die Lampen es sehen: nur jedes zweite Bild (25 pro Sekunde), beide möglichen Taktlagen.
    /// Auch bei 185 BPM muss jeder Kick voll ankommen und der Raum dazwischen dunkel werden.
    /// Die Lampen bekommen nur jedes zweite Bild. Trotzdem muss jeder Kick ankommen.
    func testSchnellerTechnoUeberFunk() {
        let tempi = [150.0, 165, 175, 185], lock = NSLock()
        var results: [(bpm: Double, found: Double, peak: Double, valley: Double, notes: [String])] = []
        DispatchQueue.concurrentPerform(iterations: tempi.count) { index in
            let bpm = tempi[index], b = 60 / bpm
            let e = Engine(sampleRate: 48000); e.director.channels = room
            var s = Synth(seconds: 14)
            for i in 0..<Int(14 / b) {
                let t = Double(i) * b
                s.kick(t, 0.8); s.hat(t + b / 2, 0.15); if i % 2 == 1 { s.snare(t, 0.25) }
                for k in 1..<4 { s.tone(46, t + Double(k) * b / 4, b / 4.5, 0.16) }
            }
            var seen: [[(t: Double, top: Double, look: String)]] = [[], []], n = 0
            s.audio.withUnsafeBufferPointer { p in
                for i in stride(from: 0, to: p.count - 960, by: 960) {
                    e.process(UnsafeBufferPointer(rebasing: p[i..<(i + 960)]))
                    let t = e.heard - 0.1, l = e.render(at: t)
                    seen[n % 2].append((t, l.lamps.values.map(\.brightness).max() ?? 0, "\(l.style) \(l.section) \(l.autoReason)")); n += 1
                }
            }
            for lane in seen {
                var peaks: [Double] = [], valleys: [Double] = [], notes: [String] = []
                for k in s.kicks where k > 7 && k + b < 13.5 {
                    let beat = lane.filter { $0.t >= k - 0.015 && $0.t < k + b - 0.015 }
                    let top = beat.map(\.top).max() ?? 0
                    peaks.append(top); valleys.append(beat.map(\.top).min() ?? 1)
                    if top < 0.7 { notes.append(String(format: "%.2f s: %.2f ", k, top) + (beat.first?.look ?? "")) }
                }
                lock.lock()
                results.append((bpm, e.clock.bpm, peaks.min()!, valleys.reduce(0, +) / Double(valleys.count), notes))
                lock.unlock()
            }
        }
        XCTAssertEqual(results.count, 2 * tempi.count)
        for r in results.sorted(by: { $0.bpm < $1.bpm }) {
            print("funk", r.bpm, "->", r.found, "schwächster Kick", r.peak, "dunkelster Moment im Mittel", r.valley, r.notes)
            XCTAssertGreaterThan(r.peak, 0.7, "\(r.bpm) \(r.notes)")
            XCTAssertLessThan(r.valley, 0.3, "\(r.bpm)")
            XCTAssertEqual(r.found, r.bpm, accuracy: 2)
        }
    }

    func testAufbauAbbrechenOhneDrop() {
        let e = Engine(sampleRate: 48000); e.director.channels = room
        let still = [Float](repeating: 0.001, count: 960)
        var top = 0.0
        for n in 0..<200 {
            still.withUnsafeBufferPointer { e.process($0) }
            if n == 50 { e.setManualBuild(true) }
            if n == 150 { e.cancelManualBuild(); e.setManualBuild(false) }
            let l = e.render(at: e.heard)
            if n > 160 { top = max(top, l.lamps.values.map(\.brightness).min() ?? 0) }
        }
        XCTAssertLessThan(top, 0.5)
    }

    func testSyncTestBlitztAlleGleich() {
        let d = Director(); d.channels = room
        d.hit(Hit(kind: .kick, time: 0, strength: 1), style: .techno)
        var i = Director.Input(); i.settings.maxBrightness = 0.8
        let l = d.renderSyncTest(i)
        XCTAssertEqual(Set(l.values).count, 1); XCTAssertGreaterThan(l[0]!.brightness, 0.5); XCTAssertLessThanOrEqual(l[0]!.brightness, 0.8)
    }

    /// Abgleich: ein Kick alle 1, 2 oder 3 s, genau ein Blitz je Kick, mit AirPods und mit Lautsprechern
    func testAbgleichMitPausen() {
        let cases: [(Double, Double)] = [(1, -0.1), (2, -0.1), (3, -0.1), (1, 0.065), (2, 0.065), (3, 0.065)], lock = NSLock()
        var results: [(pause: Double, lead: Double, at: [Double])] = []
        DispatchQueue.concurrentPerform(iterations: cases.count) { n in
            let (pause, lead) = cases[n]
            let e = Engine(sampleRate: 48000); e.director.channels = room
            e.syncTest = true; e.syncInterval = pause
            var s = Synth(seconds: pause * 5 + 0.5)
            for k in 0..<5 { s.kick(0.5 + Double(k) * pause, 0.5) }
            var flashes: [Double] = [], before = 0.0
            s.audio.withUnsafeBufferPointer { p in
                for i in stride(from: 0, to: p.count - 960, by: 960) {
                    e.process(UnsafeBufferPointer(rebasing: p[i..<(i + 960)]))
                    let t = e.heard + lead, now = e.render(at: t).lamps[0]!.brightness
                    if now > before + 0.4 { flashes.append(t) }
                    before = now
                }
            }
            lock.withLock { results.append((pause, lead, flashes.filter { $0 < 0.5 + 4 * pause + 0.2 })) }
        }
        XCTAssertEqual(results.count, cases.count)
        for r in results {
            print("abgleich", r.pause, r.lead, r.at.map { String(format: "%.3f", $0) })
            // Muss das Licht vorauseilen, dient der erste Kick nur zum Einmessen
            XCTAssertEqual(r.at.count, r.lead < 0 ? 5 : 4, "\(r.pause) \(r.lead)")
            for f in r.at { XCTAssertLessThan(abs((f - 0.5) - ((f - 0.5) / r.pause).rounded() * r.pause), 0.022) }
        }
    }

    /// Durch den Funk gesehen (alle 40 ms ein Bild): jeder Blitz kommt an und dazwischen wird es wirklich dunkel
    func testStrobeKnalltUeberFunk() {
        let tempi = [90.0, 128, 140, 150, 165, 185], lock = NSLock()
        var lines: [(bpm: Double, wait: Double, whole: Double, halves: Double, dark: Int, together: Bool)] = []
        DispatchQueue.concurrentPerform(iterations: tempi.count) { index in
            let b = 60 / tempi[index], press = 7.13
            let e = Engine(sampleRate: 48000); e.director.channels = room
            var s = Synth(seconds: press + 16 * b + 0.5); for k in 0..<Int(s.audio.count) / Int(48000 * b) { s.kick(Double(k) * b, 0.8); s.hat(Double(k) * b + b / 2, 0.15) }
            var seen: [(t: Double, l: [Double])] = []
            s.audio.withUnsafeBufferPointer { p in
                for i in stride(from: 0, to: p.count - 960, by: 960) {
                    e.process(UnsafeBufferPointer(rebasing: p[i..<(i + 960)]))
                    let t = e.heard - 0.1; if t >= press { e.strobe = true }
                    let l = e.render(at: t).lamps
                    if t >= press { seen.append((t, room.map { l[$0.id]!.brightness })) }
                }
            }
            func starts(_ n: Int, _ from: Double, _ to: Double) -> Int { zip(seen, seen.dropFirst()).filter { $1.t >= from && $1.t < to && $0.l[n] < 0.5 && $1.l[n] > 0.5 }.count }
            var dark = 99
            for lane in 0..<2 { for n in room.indices {
                let radio = stride(from: lane, to: seen.count, by: 2).map { seen[$0].l[n] > 0.5 }
                var run = 0, begun = false
                for on in radio { if on { if begun, run > 0 { dark = min(dark, run) }; begun = true; run = 0 } else { run += 1 } }
                // Jeder gesendete Blitz ist auch im Funk zu sehen
                let sent = zip(seen, seen.dropFirst()).filter { $0.l[n] < 0.5 && $1.l[n] > 0.5 }.count, got = zip(radio, radio.dropFirst()).filter { !$0 && $1 }.count
                if got < sent - 1 { dark = -1 }
            } }
            let mid = press + 4 * b
            let together = seen.filter { $0.t < mid - 0.1 }.allSatisfy { f in f.l.allSatisfy { ($0 > 0.5) == (f.l[0] > 0.5) } }
            let whole = Double(starts(0, press + 0.05, mid)) / (4 * b), halves = Double(starts(0, mid + b, mid + 9 * b) + starts(1, mid + b, mid + 9 * b)) / (8 * b)
            lock.withLock { lines.append((tempi[index], (seen.first { $0.l[0] > 0.5 }?.t ?? 99) - press, whole, halves, dark, together)) }
        }
        XCTAssertEqual(lines.count, tempi.count)
        for r in lines.sorted(by: { $0.bpm < $1.bpm }) {
            print("strobe", r.bpm, String(format: "ab Druck %.0f ms, erst %.1f, dann %.1f Blitze/s, mindestens %d Funkbilder dunkel", r.wait * 1000, r.whole, r.halves, r.dark), r.together)
            XCTAssertLessThan(r.wait, 0.03, "\(r.bpm)")
            XCTAssertGreaterThanOrEqual(r.dark, 2, "\(r.bpm)")
            XCTAssertTrue(r.together, "\(r.bpm)")
            XCTAssertGreaterThan(r.halves, r.whole * 1.6, "\(r.bpm)")
        }
    }

    func testEinstellungenUeberlebenUpdates() throws {
        let old = #"{"intensity":0.33,"style":"Club","palette":{"auto":{}},"maxBrightness":0.5,"offsetMs":42}"#
        let s = try JSONDecoder().decode(ShowSettings.self, from: Data(old.utf8))
        XCTAssertEqual(s.intensity, 0.33); XCTAssertEqual(s.style, .club); XCTAssertEqual(s.offsetMs, 42); XCTAssertTrue(s.autopilot)
        let scene = ShowScene.starters[1]
        XCTAssertEqual(try JSONDecoder().decode(ShowScene.self, from: JSONEncoder().encode(scene)), scene)
    }

    func testSzeneAbwaehlen() {
        let a = ShowScene.starters[0], b = ShowScene.starters[1]
        var mine = ShowSettings(); mine.intensity = 0.42; mine.offsetMs = -40
        var w = SceneSwitch(), now = w.press(a, now: mine)
        XCTAssertEqual(now.palette, a.settings.palette); XCTAssertEqual(now.offsetMs, -40); XCTAssertEqual(w.active, a.id)
        now = w.press(b, now: now); now.voice = 0.1; now.offsetMs = 15 // Regler bewegt, die Szene bleibt an
        XCTAssertEqual(w.active, b.id)
        now = w.press(b, now: now)
        mine.offsetMs = 15
        XCTAssertEqual(now, mine); XCTAssertNil(w.active)

        // Nach dem Update oder nach dem Speichern gibt es kein Vorher: dann Automatik
        var old = SceneSwitch(active: a.id)
        XCTAssertTrue(old.press(a, now: a.settings).autopilot); XCTAssertNil(old.active)
        var fresh = SceneSwitch(); fresh.saved(a)
        XCTAssertTrue(fresh.press(a, now: a.settings).autopilot)
        var same = SceneSwitch(); _ = same.press(a, now: a.settings)
        XCTAssertTrue(same.press(a, now: a.settings).autopilot)
    }
}
