import XCTest
import LightModel
@testable import LightCore

final class SongMemoryTests: XCTestCase {
    private var folder: URL!

    override func setUp() { folder = FileManager.default.temporaryDirectory.appendingPathComponent("taktlicht-test-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    /// Techno mit einer Melodie, die sich nicht wiederholt
    private static func song(_ seed: UInt64, _ seconds: Double) -> [Float] {
        var s = Synth(seconds: seconds), x = seed &* 0x9E37_79B9_7F4A_7C15 | 1, t = 0.1, i = 0
        func roll(_ n: UInt64) -> Int { x ^= x << 13; x ^= x >> 7; x ^= x << 17; return Int(x % n) }
        while t < seconds - 0.6 {
            s.kick(t); if i % 2 == 1 { s.snare(t) }
            for k in 0..<2 { s.tone(220 * pow(2, Double(roll(36)) / 12), t + Double(k) * 0.23, 0.2, 0.15) }
            t += 0.46; i += 1
        }
        return s.audio
    }
    private static let a = song(1, 42), b = song(2, 20)

    private struct Heard { var first: Double?, lost: Double?, drops: [Double] = [] }
    /// Spielt `audio` ab `from`; `clock` ist die Musikzeit des Gedächtnisses
    @discardableResult
    private func play(_ m: SongMemory, _ audio: [Float], from: Double = 0, to: Double? = nil, gain: Float = 1, clock: inout Double, drop: Double? = nil) -> Heard {
        var h = Heard(), n = 0, marked = false
        let part = audio[Int(from * 48000)..<min(audio.count, Int((to ?? 1e6) * 48000))].map { $0 * gain }, start = clock
        part.withUnsafeBufferPointer { p in
            for i in stride(from: 0, to: p.count - 479, by: 480) {
                m.feed(UnsafeBufferPointer(rebasing: p[i..<(i + 480)]), sampleRate: 48000)
                clock += 0.01; n += 1
                let at = from + clock - start
                if n % 10 == 0 { m.note(.init(energy: 0.5, bass: 0.4, voice: 0.2, section: at > (drop ?? 30) ? .drop : .groove), time: clock - 0.018) }
                if let d = drop, !marked, at > d + 0.3, from < d { m.markDrop(at: start + d - from); marked = true }
                if m.knows, h.first == nil { h.first = clock - start }
                if !m.knows, h.lost == nil { h.lost = clock - start }
                if let d = m.nextDrop(after: clock) { h.drops.append(d - start + from) }
            }
        }
        return h
    }

    func testErkenntAbMitteLeiserNachNeustart() throws {
        var clock = 0.0
        let first = SongMemory(folder: folder)
        XCTAssertNil(play(first, Self.a, clock: &clock, drop: 30).first, "Beim ersten Hören ist nichts bekannt")
        first.save()
        let m = SongMemory(folder: folder)
        clock = 0
        let h = play(m, Self.a, from: 15.003, to: 24, gain: 0.2, clock: &clock)
        XCTAssertLessThan(try XCTUnwrap(h.first), 6)
        XCTAssertFalse(h.drops.isEmpty)
        for d in h.drops { XCTAssertEqual(d, 30, accuracy: 0.01) }
        let ahead = try XCTUnwrap(m.moment(at: clock + 10))
        XCTAssertEqual(ahead.section, .drop)
        XCTAssertEqual(ahead.bass, 0.4, accuracy: 0.01)
        XCTAssertNil(m.nextDrop(after: clock + 10))
    }

    func testLiedwechselUndUnbekanntes() throws {
        var clock = 0.0
        let m = SongMemory(folder: nil)
        play(m, Self.a, to: 24, clock: &clock, drop: 20); m.save()
        XCTAssertNil(play(m, Self.b, to: 12, clock: &clock).first, "Unbekanntes darf nicht erkannt werden")
        m.save()
        XCTAssertNotNil(play(m, Self.a, from: 4, to: 12, clock: &clock).first)
        XCTAssertTrue(m.knows)
        XCTAssertLessThanOrEqual(try XCTUnwrap(play(m, Self.b, from: 13, to: 15, clock: &clock).lost), 1)
        XCTAssertNil(m.nextDrop(after: clock))
    }

    /// Ein Takt im Kreis: Welche Runde läuft, ist nicht zu hören, also darf kein Drop vorhergesagt werden
    func testSchleifeSagtNichtsVoraus() {
        let bar = Array(Self.a[48000..<(48000 + 88320)])
        let loop = Array(repeatElement(bar, count: 20).joined())
        var clock = 0.0
        let m = SongMemory(folder: nil)
        XCTAssertTrue(play(m, loop, clock: &clock, drop: 25).drops.isEmpty)
        m.save()
        XCTAssertTrue(play(m, loop, from: 7.36, to: 24, clock: &clock).drops.isEmpty)
    }

    func testUnbestaetigterDropVerschwindet() {
        var clock = 0.0
        let m = SongMemory(folder: nil)
        play(m, Self.a, to: 22, clock: &clock, drop: 14); m.save()
        XCTAssertFalse(play(m, Self.a, from: 3, to: 20, clock: &clock).drops.isEmpty); m.save()
        XCTAssertTrue(play(m, Self.a, from: 3, to: 13, clock: &clock).drops.isEmpty)
    }

    func testKaputteDateiWirdUebergangen() throws {
        var clock = 0.0
        let first = SongMemory(folder: folder)
        play(first, Self.a, to: 16, clock: &clock, drop: 14); first.save()
        let good = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        let data = try Data(contentsOf: good)
        try data.prefix(data.count / 2 / 4 * 4).write(to: folder.appendingPathComponent("band-0-halb.hmb"))
        var bent = data; bent[data.count / 2] ^= 0xff
        try bent.write(to: folder.appendingPathComponent("band-1-krumm.hmb"))
        try Data("HMBAND01".utf8).write(to: folder.appendingPathComponent("band-2-leer.hmb"))
        let m = SongMemory(folder: folder)
        clock = 0
        XCTAssertNotNil(play(m, Self.a, from: 3, to: 10, clock: &clock).first)
        XCTAssertEqual(try XCTUnwrap(m.nextDrop(after: clock)), 11, accuracy: 0.01)
    }
}
