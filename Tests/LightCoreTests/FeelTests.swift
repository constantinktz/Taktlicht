import CoreGraphics
import ImageIO
import XCTest
import LightModel
@testable import LightCore

private var tables: [Int: [Double]] = [:]
private let lockTables = NSLock()

/// Klänge, die Synth nicht hat
private extension Synth {
    mutating func voice(_ t: Double, _ len: Double, _ f: (Double) -> Double) {
        let a = Int(t * sr), n = Int(len * sr)
        for i in 0..<n where a + i < audio.count { audio[a + i] += Float(f(Double(i) / sr)) }
    }
    /// Sägezahn aus `partials` Obertönen, je mehr desto heller
    mutating func saw(_ midi: Int, _ t: Double, _ len: Double, _ g: Double, partials: Int, decay: Double = 9) {
        let hz = 440 * pow(2, Double(midi - 69) / 12), top = min(partials, Int(16000 / hz))
        let table = Self.table(max(1, top))
        voice(t, len) { x in
            let p = (hz * x).truncatingRemainder(dividingBy: 1) * 2048, i = Int(p), f = p - Double(i)
            let s = table[i] * (1 - f) + table[i + 1] * f
            return g * s * min(1, x / 0.005) * min(1, (len - x) / 0.02) * exp(-x / decay)
        }
    }
    /// Eine Periode vorab berechnet, sonst dauern die Tests ewig
    static func table(_ top: Int) -> [Double] {
        if let t = lockTables.withLock({ tables[top] }) { return t }
        let t: [Double] = (0...2048).map { i in (1...top).reduce(0.0) { $0 + sin(2 * .pi * Double($1 * i) / 2048) / Double($1) } }
        lockTables.withLock { tables[top] = t }
        return t
    }
    /// 303: Sägezahn mit wandernder Resonanz
    mutating func acid(_ midi: Int, _ t: Double, _ len: Double, _ g: Double, cutoff: Double) {
        let hz = 440 * pow(2, Double(midi - 69) / 12)
        voice(t, len) { x in
            var s = 0.0
            let c = cutoff * (0.6 + 1.2 * exp(-x / 0.06))
            for k in 1...22 {
                let f = hz * Double(k)
                s += sin(2 * .pi * f * x) / Double(k) * (exp(-pow(f / c, 2)) + 5 * exp(-pow((f - c) / (0.12 * c), 2)))
            }
            return g * s * min(1, x / 0.004) * min(1, (len - x) / 0.01)
        }
    }
    mutating func hiss(_ t: Double, _ len: Double, _ g: Double) {
        var seed = UInt64(t * 1000) &+ 7
        voice(t, len) { x in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return g * Double(Int64(bitPattern: seed) >> 40) / Double(1 << 23) * min(1, (len - x) / 0.02)
        }
    }
    mutating func distort(_ drive: Float) { for i in audio.indices { audio[i] = tanh(audio[i] * drive) * 0.7 } }
}

final class FeelTests: XCTestCase {
    static let length = 25.0
    struct Out { var end = Feeling(); var names: [String] = []; var palettes: [Palette] = []; var stats = FeelTracker.Stats() }

    /// Baut die Stücke. Alle laufen durch die echte Engine, nur das Gefühl wird ausgelesen.
    static let pieces: [(String, () -> Synth)] = [
        ("minimal", {
            var s = Synth(seconds: length); let b = 60 / 126.0
            for i in 0..<Int(length / b) {
                let t = Double(i) * b
                s.kick(t, 0.6); s.hat(t + b / 2, 0.04); s.tone(55, t + b / 2, b * 0.4, 0.14)
                if i % 2 == 0 { s.saw(57, t + 0.75 * b, 0.18, 0.05, partials: 4); s.saw(60, t + 0.75 * b, 0.18, 0.04, partials: 4); s.saw(64, t + 0.75 * b, 0.18, 0.04, partials: 4) }
            }
            return s
        }),
        ("industrial", {
            var s = Synth(seconds: length); let b = 60 / 138.0
            for i in 0..<Int(length / b) {
                let t = Double(i) * b
                s.kick(t, 0.9); s.hiss(t + b / 4, b * 0.5, 0.05); s.saw(33, t, b * 0.98, 0.22, partials: 30)
                if i % 4 == 2 { s.saw(34, t, b * 0.9, 0.12, partials: 40) }
            }
            s.distort(3.5); return s
        }),
        ("peaktime", {
            var s = Synth(seconds: length); let b = 60 / 136.0
            for i in 0..<Int(length / b) {
                let t = Double(i) * b
                s.kick(t, 0.7); s.hat(t + b / 2, 0.22); if i % 2 == 1 { s.snare(t, 0.25) }
                for k in 0..<4 { s.hat(t + Double(k) * b / 4, 0.09); if k > 0 { s.saw(45, t + Double(k) * b / 4, b / 5, 0.10, partials: 12) } }
                s.saw([69, 72, 76, 72][i % 4], t + b / 2, b * 0.3, 0.07, partials: 14)
            }
            return s
        }),
        ("trance", {
            var s = Synth(seconds: length); let b = 60 / 138.0
            let chords = [[60, 64, 67], [55, 59, 62], [57, 60, 64], [53, 57, 60]]
            for i in 0..<Int(length / b) {
                let t = Double(i) * b, c = chords[(i / 4) % 4]
                s.kick(t, 0.55); s.hat(t + b / 2, 0.18); if i % 2 == 1 { s.snare(t, 0.16) }
                for k in 0..<4 { s.saw(c[k % 3] + 24, t + Double(k) * b / 4, b / 4.4, 0.08, partials: 12) }
                for m in c { s.saw(m + 12, t, b * 0.96, 0.05, partials: 20) }
            }
            return s
        }),
        ("acid", {
            var s = Synth(seconds: length); let b = 60 / 130.0
            let line = [45, 45, 57, 45, 48, 45, 55, 45, 45, 57, 45, 52, 45, 48, 57, 45]
            for i in 0..<Int(length / b) {
                let t = Double(i) * b
                s.kick(t, 0.6); s.hat(t + b / 2, 0.12)
                for k in 0..<4 {
                    let n = i * 4 + k
                    s.acid(line[n % 16], t + Double(k) * b / 4, b / 4.2, 0.09, cutoff: 900 + 700 * sin(Double(n) / 20))
                }
            }
            return s
        }),
        ("ballade", {
            var s = Synth(seconds: length); let b = 60 / 68.0
            let chords = [[57, 60, 64], [53, 57, 60], [50, 53, 57], [52, 55, 59]]
            for i in 0..<Int(length / b) {
                let t = Double(i) * b, c = chords[(i / 4) % 4]
                s.saw(c[i % 3], t, b * 1.8, 0.16, partials: 4, decay: 0.7)
                if i % 4 == 0 { s.saw(c[0] - 12, t, b * 3.8, 0.14, partials: 3, decay: 1.4) }
            }
            return s
        }),
        ("soul", {
            var s = Synth(seconds: length); let b = 60 / 96.0
            let chords = [[60, 64, 67, 71], [65, 69, 72, 76], [60, 64, 67, 69], [55, 59, 62, 67]]
            for i in 0..<Int(length / b) {
                let t = Double(i) * b
                if i % 2 == 0 { s.kick(t, 0.4) } else { s.snare(t, 0.12) }
                s.hat(t + b / 2, 0.05)
                if i % 2 == 0 { for m in chords[(i / 4) % 4] { s.saw(m, t, b * 1.8, 0.06, partials: 6, decay: 0.9) } }
            }
            return s
        }),
        ("ambient", {
            var s = Synth(seconds: length)
            for i in 0..<7 { for m in [[60, 67, 76], [65, 72, 79]][i % 2] { s.voice(Double(i) * 4, 4.6) { x in
                0.08 * sin(2 * .pi * 440 * pow(2, Double(m - 69) / 12) * x) * min(1, x / 1.2) * min(1, (4.6 - x) / 1.2) } } }
            return s
        }),
        ("hardcore", {
            var s = Synth(seconds: length); let b = 60 / 170.0
            for i in 0..<Int(length / b) {
                let t = Double(i) * b
                s.kick(t, 0.9); s.hiss(t + b / 2, b * 0.4, 0.35); if i % 2 == 1 { s.snare(t, 0.7) }
                s.saw([40, 41, 40, 46][(i / 2) % 4], t, b * 0.95, 0.30, partials: 60)
            }
            s.distort(5); return s
        }),
    ]

    static let results: [String: Out] = {
        var out = [String: Out](), lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: pieces.count) { n in
            let s = pieces[n].1(), e = Engine(sampleRate: 48000), probe = FeelTracker()
            var o = Out(), k = 0
            s.audio.withUnsafeBufferPointer { p in
                for i in stride(from: 0, to: p.count - 960, by: 960) {
                    let part = UnsafeBufferPointer(rebasing: p[i..<(i + 960)])
                    e.process(part); probe.feed(part, sampleRate: 48000)
                    k += 1
                    guard k % 5 == 0 else { continue }
                    let l = e.render(at: e.heard)
                    let key = KeyTracker.names.firstIndex { l.keyName.lowercased().hasPrefix($0.lowercased() + "-") }
                    probe.update(.init(features: FrameFeatures(), bpm: e.clock.bpm, beatConfidence: Double(e.clock.confidence),
                                       energy: l.energy, section: l.section, tonic: key ?? 0, minor: l.keyName.hasSuffix("Moll"),
                                       keyKnown: key != nil, voice: VoiceReading()))
                    o.names.append(probe.current.name); o.palettes.append(probe.palette)
                }
            }
            o.end = probe.current; o.stats = probe.stats
            lock.withLock { out[pieces[n].0] = o }
        }
        return out
    }()

    func testGefuehlJeStueck() {
        for (name, _) in Self.pieces {
            let r = Self.results[name]!, f = r.end, s = r.stats
            print("feel", name, "->", f.name, String(format: "a %.2f v %.2f h %.2f | hell %.2f rau %.2f dicht %.2f bass %.2f sweep %.2f tempo %.2f beat %.2f energie %.2f dur %.1f",
                  f.arousal, f.valence, f.hardness, s.bright, s.rough, s.busy, s.bass, s.sweep, s.tempo, s.beat, s.energy, s.mode))
        }
        func ok(_ piece: String, _ names: Set<String>) { XCTAssertTrue(names.contains(Self.results[piece]!.end.name), "\(piece): \(Self.results[piece]!.end.name)") }
        ok("minimal", ["Hypnotisch"]); ok("industrial", ["Düster", "Aggressiv"]); ok("peaktime", ["Treibend"])
        ok("trance", ["Euphorisch"]); ok("acid", ["Acid"]); ok("ballade", ["Melancholisch", "Sehnsüchtig"])
        ok("soul", ["Warm", "Entspannt"]); ok("ambient", ["Verträumt", "Entspannt"]); ok("hardcore", ["Aggressiv"])
        func a(_ p: String) -> Double { Self.results[p]!.end.arousal }
        func v(_ p: String) -> Double { Self.results[p]!.end.valence }
        func h(_ p: String) -> Double { Self.results[p]!.end.hardness }
        XCTAssertGreaterThan(a("peaktime"), a("minimal")); XCTAssertGreaterThan(a("minimal"), a("ballade") + 0.15)
        XCTAssertGreaterThan(v("trance"), v("industrial") + 0.25); XCTAssertGreaterThan(v("soul"), v("ballade") + 0.2)
        XCTAssertGreaterThan(h("hardcore"), h("minimal") + 0.3)
    }

    func testNameFlackertNicht() {
        for (name, r) in Self.results {
            let late = Array(r.names.dropFirst(55)) // ab 5,5 s, also gut 20 s
            let changes = zip(late, late.dropFirst()).filter { $0 != $1 }.count
            XCTAssertLessThanOrEqual(changes, 1, "\(name): \(changes)")
            XCTAssertFalse(late.contains(""))
        }
    }

    func testFarbenSattUndOhneSpruenge() {
        for (name, r) in Self.results {
            for (n, p) in r.palettes.enumerated() {
                XCTAssertEqual(p.colors.count, 4)
                for c in p.colors.prefix(3) {
                    XCTAssertGreaterThan(1 - min(c.r, c.g, c.b) / max(c.r, c.g, c.b), 0.9, name)
                }
                guard n > 0 else { continue }
                for (x, y) in zip(p.colors, r.palettes[n - 1].colors) {
                    XCTAssertLessThan(max(abs(x.r - y.r), abs(x.g - y.g), abs(x.b - y.b)), 0.12, name)
                }
            }
        }
    }

    /// Gleiche Musik gibt gleiche Farben, andere Tonart verschiebt sie sichtbar, aber nicht völlig
    func testTonartVerschiebtFarbe() {
        for k in FeelTracker.anchors.indices {
            var near = [Double](repeating: 0, count: FeelTracker.anchors.count); near[k] = 1
            let all = (0..<12).map { FeelTracker.targetHues(near, tonic: $0, minor: true, keyKnown: true).hues }
            XCTAssertEqual(Set(all.map { "\($0.prefix(3).map { Int($0 * 10) })" }).count, 12)
            for h in all { XCTAssertLessThan(abs(FeelTracker.wrap(h[0] - all[0][0])), 45) }
        }
    }

    /// Bild zum Ansehen: Zeilen = Gefühle, Spalten = Tonarten im Quintenzirkel. Nur wenn PALETTEN_PNG gesetzt ist.
    func testPalettenBild() throws {
        guard let path = ProcessInfo.processInfo.environment["PALETTEN_PNG"] else { return }
        let rows = FeelTracker.anchors.count, cell = 84, high = 46
        let g = CGContext(data: nil, width: 13 * cell, height: (rows + 1) * high, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        func fill(_ c: RGB, _ r: CGRect) { g.setFillColor(red: c.r, green: c.g, blue: c.b, alpha: 1); g.fill(r) }
        for k in 0..<rows {
            var near = [Double](repeating: 0, count: rows); near[k] = 1
            for col in 0..<13 {
                let t = FeelTracker.targetHues(near, tonic: ((col - 1) * 7 + 12) % 12, minor: k % 2 == 1, keyKnown: col > 0)
                let p = FeelTracker.makePalette(t.hues, accentSat: t.sat, name: "")
                for (n, c) in p.colors.enumerated() {
                    fill(c, CGRect(x: col * cell + n * 20 + 2, y: (rows - k) * high + 3, width: 20, height: high - 6))
                }
            }
        }
        for (col, piece) in Self.pieces.enumerated() { // unterste Zeile: Endpaletten der Teststücke
            for (n, c) in Self.results[piece.0]!.palettes.last!.colors.enumerated() {
                fill(c, CGRect(x: col * cell + n * 20 + 2, y: 3, width: 20, height: high - 6))
            }
        }
        let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, g.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(d))
    }
}
