import XCTest
import LightModel
@testable import LightCore

/// Fehler, die erst im Alltag auffallen: Stille beim Start, stundenlanges Rauschen, alte Einstellungen, träge Platte.
final class ReleaseTests: XCTestCase {
    private var folder: URL!
    override func setUp() { folder = FileManager.default.temporaryDirectory.appendingPathComponent("taktlicht-test-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func feed(_ m: SongMemory, _ audio: [Float]) {
        audio.withUnsafeBufferPointer { p in
            for i in stride(from: 0, to: p.count - 479, by: 480) { m.feed(UnsafeBufferPointer(rebasing: p[i..<(i + 480)]), sampleRate: 48000) }
        }
    }
    private func noise(_ seconds: Double, _ level: Float) -> [Float] {
        var x: UInt64 = 7
        return (0..<Int(seconds * 48000)).map { _ in
            x ^= x << 13; x ^= x >> 7; x ^= x << 17
            return level * (Float(x % 20001) / 10000 - 1)
        }
    }

    // MARK: Gedächtnis

    /// In völliger Stille ist jede Frequenz gleich laut. Früher galt dann jede als Spitze und das Gedächtnis lief voll.
    func testStilleFuelltDasGedaechtnisNicht() {
        let start = SongMemory(folder: nil)
        feed(start, [Float](repeating: 0, count: 48000))
        XCTAssertEqual(start.entries, 0, "Stille gleich nach dem Start")

        // Ein leises Knacken weckt das Gedächtnis, danach kommt wieder nichts
        let click = SongMemory(folder: nil)
        click.save()
        var audio = [Float](repeating: 0, count: 48000); audio[4800] = 0.01
        feed(click, audio)
        XCTAssertLessThan(click.entries, 500, "Stille nach einem Knacken")
    }

    /// Leises Rauschen gilt der Analyse als Stille, dann kommt nie ein note(). Das Band muss trotzdem begrenzt bleiben.
    func testDauerrauschenBleibtBegrenzt() {
        let m = SongMemory(folder: nil, limits: .init(entries: 300, piece: 1000, longest: 2000))
        var most = 0
        for _ in 0..<6 { feed(m, noise(10, 0.001)); most = max(most, m.entries) }
        XCTAssertGreaterThan(m.entries, 0)
        XCTAssertLessThan(most, 3000)
    }

    /// Eine träge Platte darf das Licht nicht anhalten: In der Pause schreibt eine eigene Queue
    func testSchreibenHaeltDasLichtNichtAuf() throws {
        let m = SongMemory(folder: folder)
        func files() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: folder.path).count) ?? 0 }
        feed(m, noise(3, 0.3))
        m.disk.suspend()
        m.save(wait: false)
        XCTAssertEqual(files(), 0, "noch nichts geschrieben, aber auch nicht gewartet")
        m.disk.resume()
        m.save()
        XCTAssertEqual(files(), 1)
        XCTAssertGreaterThan(SongMemory(folder: folder).entries, 50)
    }

    /// Ging das Schreiben schief, versucht es die nächste Pause noch einmal
    func testSchreibfehlerWirdNachgeholt() throws {
        try Data().write(to: folder) // eine Datei, wo der Ordner hin soll
        let m = SongMemory(folder: folder)
        feed(m, noise(3, 0.3))
        m.save()
        try FileManager.default.removeItem(at: folder)
        m.save()
        XCTAssertEqual(SongMemory(folder: folder).entries, m.entries)
    }

    // MARK: Einstellungen

    private func settings(_ json: String) throws -> ShowSettings { try JSONDecoder().decode(ShowSettings.self, from: Data(json.utf8)) }

    func testUnsinnigeEinstellungenBleibenImRahmen() throws {
        let high = try settings(#"{"intensity":9,"maxBrightness":50,"offsetMs":1e300,"voice":7,"colorPlay":1e9,"phraseBars":9000000000}"#)
        XCTAssertEqual([high.intensity, high.maxBrightness, high.offsetMs, high.voice, high.colorPlay], [1, 1, 300, 1, 1])
        XCTAssertEqual(high.phraseBars, 8)
        let low = try settings(#"{"intensity":-9,"maxBrightness":-1,"offsetMs":-1e300,"voice":-7,"colorPlay":-3,"phraseBars":0}"#)
        XCTAssertEqual([low.intensity, low.maxBrightness, low.offsetMs, low.voice, low.colorPlay], [0, 0.1, -300, 0, 0])
        XCTAssertEqual(low.phraseBars, 8)
        // Gültiges bleibt, Fehlendes und Unbekanntes bekommt den Standard
        let mixed = try settings(#"{"style":"Zukunft","phraseBars":32,"intensity":0.3,"neu":[1,2],"palette":{"regenbogen":{}}}"#)
        var want = ShowSettings(); want.phraseBars = 32; want.intensity = 0.3
        XCTAssertEqual(mixed, want)
    }

    /// Fehlt einer Szene ein Feld, dürfen nicht alle eigenen Szenen verschwinden
    func testSzenenMitFehlendenFeldernBleibenErhalten() throws {
        let id = UUID()
        let json = #"[{"id":"\#(id)","name":"Meine","settings":{"intensity":0.2}},{"id":"\#(UUID())","name":"Ohne Werte"},{"name":"Ohne Nummer","settings":{}}]"#
        let scenes = try JSONDecoder().decode([ShowScene].self, from: Data(json.utf8))
        XCTAssertEqual(scenes.map(\.name), ["Meine", "Ohne Werte", "Ohne Nummer"])
        XCTAssertEqual(scenes[0].id, id)
        XCTAssertEqual(scenes[0].settings.intensity, 0.2)
        XCTAssertEqual(scenes[1].settings, ShowSettings())
        XCTAssertEqual(try JSONDecoder().decode([ShowScene].self, from: JSONEncoder().encode(ShowScene.starters)), ShowScene.starters)
    }

    // MARK: Engine

    private func engine(after seconds: Double) -> Engine {
        let e = Engine(sampleRate: 48000)
        e.director.channels = [LightChannel(id: 0, x: 0, y: 0, z: 0, lampIDs: [])]
        for _ in 0..<Int(seconds * 50) { noise(0.02, 0.3).withUnsafeBufferPointer(e.process) }
        return e
    }

    /// AirPlay spielt rund zwei Sekunden später. Das Licht muss dann auch zwei Sekunden alte Werte zeigen.
    func testGrosseVerzoegerungZeigtDenRichtigenMoment() {
        let e = engine(after: 4)
        for _ in 0..<90 { [Float](repeating: 0, count: 960).withUnsafeBufferPointer(e.process) }
        XCTAssertEqual(e.render(at: e.heard).section, .stille)
        XCTAssertNotEqual(e.render(at: e.heard - 2).section, .stille)
    }

    /// Von Hand aufgebaut, während das Ohr noch zurückliegt: Die Spannung darf nicht unter 0 fallen
    func testSpannungNieNegativ() {
        let e = engine(after: 3)
        e.setManualBuild(true)
        XCTAssertGreaterThanOrEqual(e.render(at: e.heard - 2).build, 0)
    }

    /// Ein kaputter Versatz aus den Einstellungen darf die App nicht abstürzen lassen
    func testUnsinnigeZeitStuerztNichtAb() {
        let e = engine(after: 1)
        for t in [-1e300, 1e300, .nan, .infinity, -.infinity] {
            for l in e.render(at: t).lamps.values { XCTAssertTrue(l.x.isFinite && l.y.isFinite && (0...1).contains(l.brightness), "\(t)") }
        }
        XCTAssertTrue(e.render(at: e.heard).lamps.values.allSatisfy { $0.brightness.isFinite })
    }
}
