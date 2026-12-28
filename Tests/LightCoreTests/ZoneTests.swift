import XCTest
import LightModel
@testable import LightCore

/// Der Fernseher mit seinen Zonen und das Farbspiel
final class ZoneTests: XCTestCase {
    // Absichtlich durcheinander nummeriert: Die Reihenfolge muss aus der Lage kommen
    private let tv = [(3, -0.4, -0.3), (0, -0.4, 0.1), (5, -0.25, 0.4), (1, 0.0, 0.4), (6, 0.25, 0.4), (2, 0.4, 0.1), (4, 0.4, -0.3)]
        .map { LightChannel(id: $0.0, x: $0.1, y: 1, z: $0.2, lampIDs: ["tv"]) }
    private let lamps = (0..<4).map { LightChannel(id: 10 + $0, x: Double($0) / 1.5 - 1, y: 0, z: 0, lampIDs: ["l\($0)"]) }
    private var order: [Int] { tv.map(\.id) }

    private func run(_ style: ShowStyle = .techno, bars: Double = 8, kicks: Bool = true, change: (inout Director.Input) -> Void = { _ in }) -> (frames: [(t: Double, l: [Int: LampColor])], tricks: Set<ZoneShow.Trick>) {
        let d = Director(), period = 0.44; d.channels = tv + lamps
        var out: [(Double, [Int: LampColor])] = [], tricks: Set<ZoneShow.Trick> = [], beat = -1
        for n in 0..<Int(bars * 4 * period * 50) {
            var i = Director.Input()
            i.time = Double(n) / 50; i.energy = 0.8; i.section = .groove; i.confidence = 1; i.period = period
            i.beat = i.time / period; i.bar = i.beat / 4; i.settings.style = style; i.settings.voice = 0.8; i.freeHue = true
            if kicks, Int(i.beat) != beat { beat = Int(i.beat); d.hit(Hit(kind: .kick, time: i.time, strength: 0.9), style: style) }
            change(&i)
            out.append((i.time, d.render(i))); tricks.insert(d.strips[0].trick)
        }
        return (out, tricks)
    }

    func testErkenntDieLeisteUndIhreReihenfolge() {
        let d = Director(); d.channels = lamps + tv
        XCTAssertEqual(d.strips.count, 1)
        XCTAssertEqual(d.strips[0].zones.map { d.channels[$0].id }, order)
        XCTAssertEqual(d.render(Director.Input()).count, tv.count + lamps.count)
        d.channels = lamps
        XCTAssertTrue(d.strips.isEmpty)
        d.channels = tv // nur der Fernseher im Bereich
        d.hit(Hit(kind: .kick, time: 0, strength: 1), style: .techno)
        XCTAssertEqual(d.render(Director.Input()).count, tv.count)
    }

    /// Erste vier Takte: jede Welle startet in der Mitte und erreicht die Enden später. Auch im Funk (jedes 2. Bild) sichtbar.
    func testWelleLaeuftDurchDieZonen() {
        let r = run(bars: 4), period = 0.44
        for lane in 0..<2 {
            let seen = r.frames.enumerated().filter { $0.offset % 2 == lane }.map(\.element)
            for k in 4..<15 {
                let a = Double(k) * period, part = seen.filter { $0.t >= a - 0.001 && $0.t < a + period - 0.01 }
                func peak(_ id: Int) -> (t: Double, b: Double) { part.map { ($0.t - a, $0.l[id]!.brightness) }.max { $0.1 < $1.1 }! }
                let mid = peak(order[3]), end = peak(order[0]), other = peak(order[6])
                XCTAssertGreaterThan(min(mid.b, end.b, other.b), 0.7, "Kick \(k)")
                XCTAssertGreaterThan(end.t, mid.t + 0.07); XCTAssertEqual(end.t, other.t, accuracy: 0.03)
                XCTAssertLessThan(part.map { $0.l[order[3]]!.brightness }.min()!, 0.35)
            }
        }
        XCTAssertGreaterThanOrEqual(run(bars: 26).tricks.count, 6)
    }

    private func shades(_ f: ArraySlice<(t: Double, l: [Int: LampColor])>, _ ids: [Int]) -> Int {
        var found: [(Double, Double)] = []
        for x in f { for id in ids { let c = x.l[id]!; if c.brightness > 0.3, !found.contains(where: { hypot($0.0 - c.x, $0.1 - c.y) < 0.07 }) { found.append((c.x, c.y)) } } }
        return found.count
    }

    func testFarbspiel() {
        for style in [ShowStyle.techno, .club, .puls] {
            let calm = run(style, bars: 8) { $0.settings.colorPlay = 0 }, wild = run(style, bars: 8) { $0.settings.colorPlay = 1 }
            let ids = lamps.map(\.id), a = shades(calm.frames[100...], ids), b = shades(wild.frames[100...], ids), z = shades(wild.frames[100...], order)
            print("farben", style, "Lampen", a, "->", b, "TV", z)
            XCTAssertGreaterThanOrEqual(b, a + 2, "\(style)"); XCTAssertGreaterThanOrEqual(z, 5, "\(style)")
        }
        // Nur Weiß bleibt weiß, egal wie bunt der Regler steht
        for style in ShowStyle.allCases {
            let r = run(style, bars: 6) { $0.palette = .white; $0.freeHue = false; $0.settings.colorPlay = 1; $0.voice.presence = 1; $0.voice.level = 0.7 }
            for f in r.frames { for c in f.l.values { XCTAssertLessThan(hypot(c.x - 0.3127, c.y - 0.329), 0.01, "\(style)") } }
        }
    }

    func testStimmeUndAufbauFuellenDieLeiste() {
        func level(_ change: @escaping (inout Director.Input) -> Void) -> [Double] {
            let f = run(bars: 6, kicks: false, change: change).frames.suffix(100)
            return order.map { id in f.map { $0.l[id]!.brightness }.reduce(0, +) / 100 }
        }
        let deep = level { $0.voice.presence = 1; $0.voice.level = 0.9; $0.voice.pitch = 0.05 }
        let high = level { $0.voice.presence = 1; $0.voice.level = 0.9; $0.voice.pitch = 0.98 }
        XCTAssertGreaterThan(high[3], deep[3] + 0.3); XCTAssertGreaterThan(high.reduce(0, +), deep.reduce(0, +) * 1.4)
        let early = level { $0.build = 0.45 }, late = level { $0.build = 0.98 }
        XCTAssertGreaterThan(min(early[0], early[6]), early[3] + 0.2); XCTAssertGreaterThan(late[3], 0.4)
    }

    func testHelligkeitBleibtInGrenzen() {
        for style in ShowStyle.allCases {
            for f in run(style, bars: 6, change: { $0.settings.maxBrightness = 0.4; $0.build = $0.bar > 4 ? 0.8 : 0 }).frames {
                for c in f.l.values { XCTAssertTrue((0...0.4001).contains(c.brightness)); XCTAssertTrue((0...0.8).contains(c.x) && (0...0.9).contains(c.y)) }
            }
        }
    }
}
