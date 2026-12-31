import XCTest
import LightModel
@testable import LightCore

/// Ungewöhnliche Eingaben: seltsame Sampleraten, kaputte Messwerte, beschädigte Dateien, Dauerbetrieb.
final class RobustTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("taktlicht-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private static let room = (0..<6).map { LightChannel(id: $0, x: Double($0 % 3) - 1, y: $0 < 3 ? 1 : -1, z: $0 < 3 ? -1 : 1, lampIDs: []) }
    /// 120 BPM: Kick mit Klick und ein Ton, direkt in der gewünschten Samplerate gerechnet
    private static func beat(_ rate: Double, _ seconds: Double) -> [Float] {
        (0..<Int(rate * seconds)).map { n in
            let t = Double(n) / rate, x = t.truncatingRemainder(dividingBy: 0.5)
            return Float(0.6 * exp(-x / 0.1) * sin(2 * .pi * 55 * x) + 0.2 * exp(-x / 0.003) * sin(2 * .pi * 2500 * x) + 0.05 * sin(2 * .pi * 440 * t))
        }
    }
    @discardableResult
    private func play(_ e: Engine, _ audio: [Float], block: Int) -> LiveState {
        e.director.channels = Self.room
        var last = LiveState()
        audio.withUnsafeBufferPointer { p in
            for i in stride(from: 0, to: p.count, by: block) {
                e.process(UnsafeBufferPointer(rebasing: p[i..<min(p.count, i + block)]))
                last = e.render(at: e.heard - 0.1)
            }
        }
        return last
    }
    private func check(rate: Double) {
        let e = Engine(sampleRate: rate)
        let s = play(e, Self.beat(rate, 12), block: 512)
        XCTAssertEqual(e.received, 12, accuracy: 0.001, "\(rate)")
        XCTAssertEqual(e.sampleRate, rate)
        XCTAssertEqual(e.clock.bpm, 120, accuracy: 1.5, "\(rate)")
        XCTAssertGreaterThan(e.clock.confidence, 0.3, "\(rate)")
        XCTAssertEqual(s.lamps.count, 6)
        for l in s.lamps.values { XCTAssertTrue(l.x.isFinite && l.y.isFinite && l.brightness.isFinite) }
    }

    /// Kopfhörer im Telefonmodus liefern 8 bis 24 kHz
    func testNiedrigeSampleraten() { for r in [8000.0, 11025, 16000, 22050, 24000] { check(rate: r) } }
    /// Gute Wandler laufen mit bis zu 384 kHz und mehr
    func testHoheSampleraten() { for r in [88200.0, 96000, 176400, 192000, 384000] { check(rate: r) } }

    /// Ein einziger kaputter Wert darf die Show nicht für den Rest des Abends lahmlegen
    func testKaputteWerteImTon() {
        for bad in [Float.nan, .infinity, -.infinity, 3e38] {
            var audio = Self.beat(48000, 16)
            for i in 144_000..<144_100 { audio[i] = bad }
            let e = Engine(sampleRate: 48000), s = play(e, audio, block: 480)
            XCTAssertEqual(e.clock.bpm, 120, accuracy: 1.5, "\(bad)")
            XCTAssertGreaterThan(e.clock.confidence, 0.3, "\(bad)")
            XCTAssertGreaterThan(s.energy, 0.2, "\(bad)")
            for l in s.lamps.values { XCTAssertTrue(l.x.isFinite && l.y.isFinite && l.brightness.isFinite, "\(bad)") }
        }
    }

    func testDoppelteKanalnummerImSyncTest() {
        let e = Engine(sampleRate: 48000)
        e.director.channels = [Self.room[0], Self.room[0]]
        e.syncTest = true
        XCTAssertEqual(e.render(at: 1).lamps.count, 1)
    }

    // MARK: Gedächtnis

    private func words(_ w: [UInt32]) -> Data {
        var d = Data("HMBAND01".utf8)
        (w + [w.reduce(2166136261) { ($0 ^ $1) &* 16777619 }]).withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }

    /// Kopf voller Unsinn: Prüfsumme stimmt, die Länge passt aber nicht aufs Band
    func testUnmoeglicheLaengeImGedaechtnis() throws {
        try words([.max, 0, 0, 0, 0, 0]).write(to: folder.appendingPathComponent("band-1.hmb"))
        try words([.max, 0, 0, 0, 0]).write(to: folder.appendingPathComponent("band-2.hmb"))
        try words([100, 1, 0, 0, 0, .max, 7]).write(to: folder.appendingPathComponent("band-3.hmb"))
        try words([100, 0, 0, 0, 1, .max]).write(to: folder.appendingPathComponent("band-4.hmb"))
        XCTAssertFalse(SongMemory(folder: folder).knows)
    }

    /// Die Obergrenze darf sich nicht von einer kaputten Datei täuschen lassen und gute löschen
    func testKaputteDateiLoeschtKeineGuten() throws {
        let good = folder.appendingPathComponent("band-1.hmb")
        try words([100, 0, 0, 0, 0]).write(to: good)
        try (Data("HMBAND01".utf8) + Data(repeating: 0xff, count: 64)).write(to: folder.appendingPathComponent("band-2.hmb"))
        _ = SongMemory(folder: folder)
        XCTAssertTrue(FileManager.default.fileExists(atPath: good.path))
    }

    /// Auch über Tage darf das Band im Speicher nicht endlos wachsen, mit und ohne Pausen zwischen den Liedern
    func testBandBleibtBegrenzt() {
        var s = Synth(seconds: 60), x: UInt64 = 99
        for i in 0..<230 {
            x ^= x << 13; x ^= x >> 7; x ^= x << 17
            s.tone(220 * pow(2, Double(x % 36) / 12), 0.1 + Double(i) * 0.26, 0.2, 0.3)
        }
        for pause in [true, false] {
            let m = SongMemory(folder: nil, limits: .init(entries: 300, piece: 1000, longest: 2000))
            var most = 0, clock = 0.0, n = 0
            s.audio.withUnsafeBufferPointer { p in
                for i in stride(from: 0, to: p.count - 479, by: 480) {
                    m.feed(UnsafeBufferPointer(rebasing: p[i..<(i + 480)]), sampleRate: 48000)
                    clock += 0.01; n += 1
                    if n % 10 == 0 { m.note(.init(), time: clock - 0.018) }
                    if pause, n % 1000 == 0 { m.save() }
                    most = max(most, m.entries)
                }
            }
            XCTAssertGreaterThan(m.entries, 50)
            XCTAssertLessThan(most, 900, "Pausen: \(pause)")
        }
    }

    // MARK: Kommandozeile

    private func run(_ args: [String]) throws -> (code: Int32, out: String, err: String) {
        let tool = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("taktlicht")
        guard FileManager.default.isExecutableFile(atPath: tool.path) else { throw XCTSkip("taktlicht ist nicht gebaut") }
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = tool; p.arguments = args; p.standardOutput = out; p.standardError = err
        try p.run()
        let o = out.fileHandleForReading.readDataToEndOfFile(), e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationReason, .exit, "abgestürzt: \(args)")
        return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: e, as: UTF8.self))
    }
    /// Von Hand geschrieben, weil AVAudioFile seltsame Sampleraten beim Schreiben stillschweigend ändert
    private func wav(_ audio: [Float], rate: Double) throws -> String {
        var d = Data()
        func text(_ t: String) { d.append(contentsOf: t.utf8) }
        func long(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func short(_ v: Int) { withUnsafeBytes(of: Int16(v).littleEndian) { d.append(contentsOf: $0) } }
        text("RIFF"); long(36 + 2 * audio.count); text("WAVEfmt "); long(16); short(1); short(1)
        long(Int(rate)); long(Int(rate) * 2); short(2); short(16); text("data"); long(2 * audio.count)
        for v in audio { short(Int(max(-1, min(1, v)) * 32767)) }
        let url = folder.appendingPathComponent("\(UUID().uuidString).wav")
        try d.write(to: url)
        return url.path
    }

    func testKommandozeileMeldetUnbrauchbareDateien() throws {
        let text = folder.appendingPathComponent("text.mp3")
        try Data("kein Ton".utf8).write(to: text)
        for path in [try wav([], rate: 48000), try wav(Self.beat(48000, 0.05), rate: 48000), try wav(Self.beat(1000, 3), rate: 1000),
                     text.path, folder.appendingPathComponent("fehlt.wav").path] {
            for flags in [[], ["--json"]] {
                let r = try run([path] + flags)
                XCTAssertEqual(r.code, 1, path)
                XCTAssertTrue(r.err.hasPrefix("taktlicht: "), r.err)
                XCTAssertFalse(r.err.contains("Fatal error"), r.err)
                XCTAssertEqual(r.out, "")
            }
        }
    }

    func testKommandozeileKurzeUndSeltsameDateien() throws {
        for (seconds, rate) in [(0.5, 48000.0), (3, 16000), (3, 192000)] {
            let path = try wav(Self.beat(rate, seconds), rate: rate)
            let r = try run([path, "--json"])
            XCTAssertEqual(r.code, 0, r.err)
            let j = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any])
            XCTAssertEqual(try XCTUnwrap(j["dauer"] as? Double), seconds, accuracy: 0.03)
            XCTAssertNotNil(j["bpm"] as? Double)
        }
    }
}
