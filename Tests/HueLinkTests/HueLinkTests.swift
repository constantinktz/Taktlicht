import LightModel
import XCTest
@testable import HueLink

/// Nachgestellte Bridge. Schreibt jeden Zugriff mit, geht nie ins Netz.
final class MockTransport: HueTransport, @unchecked Sendable {
    let lock = NSLock()
    private var log: [(method: String, path: String, body: String)] = []
    var json: [String: String]
    var pairReplies: [String] = []
    var delay: Duration?
    /// Wie URLSession: In einem abgebrochenen Task geht nichts mehr raus.
    var refuseCancelled = false
    /// Die Bridge startet, aber ihre Antwort geht verloren.
    var loseStartReply = false

    init(_ json: [String: String]) { self.json = json }
    var writes: [String] { lock.withLock { log.filter { $0.method != "GET" }.map { "\($0.method) \($0.path) \($0.body)" } } }

    func request(_ method: String, _ path: String, headers: [String: String], body: Data?) async throws -> HueResponse {
        if let delay { try? await Task.sleep(for: delay) }
        if refuseCancelled { try Task.checkCancellation() }
        return try lock.withLock {
            log.append((method, path, body.map { String(decoding: $0, as: UTF8.self) } ?? ""))
            if method == "POST" { return HueResponse(status: 200, body: Data(pairReplies.removeFirst().utf8)) }
            if method == "PUT", loseStartReply, log.last?.body.contains("start") == true { throw HueError("Zeit abgelaufen") }
            if method == "PUT" { return HueResponse(status: 200, body: Data("{}".utf8)) }
            if path == "/auth/v1" { return HueResponse(status: 200, headers: ["hue-application-id": "app-id"], body: Data()) }
            let type = path.split(separator: "/").last.map(String.init) ?? ""
            return HueResponse(status: 200, body: Data((json[type] ?? #"{"data":[]}"#).utf8))
        }
    }
}

let areaID = "11111111-2222-4333-8444-555555555555"

func world(status: String = "inactive", area: String = "Mein Zimmer", second: String = "Lampe 2",
           room2: String = "Zimmer", zone: String = "Oben", extraLight: String = "") -> [String: String] {
    [
        "entertainment_configuration": """
        {"data":[{"id":"\(areaID)","metadata":{"name":"\(area)"},"status":"\(status)",
        "channels":[{"channel_id":0,"position":{"x":-1,"y":1,"z":0},"members":[{"service":{"rid":"e1","rtype":"entertainment"},"index":0}]},
        {"channel_id":1,"position":{"x":1,"y":1,"z":0.5},"members":[{"service":{"rid":"e2","rtype":"entertainment"},"index":0}]}],
        "light_services":[{"rid":"l1","rtype":"light"},{"rid":"l2","rtype":"light"}\(extraLight)]}]}
        """,
        "device": """
        {"data":[{"id":"d1","metadata":{"name":"Lampe 1","archetype":"hue_lightstrip_tv"},"product_data":{"product_archetype":"hue_lightstrip"},"services":[{"rid":"l1","rtype":"light"},{"rid":"e1","rtype":"entertainment"}]},
        {"id":"d2","metadata":{"name":"\(second)"},"product_data":{"product_archetype":"hue_play"},"services":[{"rid":"l2","rtype":"light"}]},
        {"id":"d3","metadata":{"name":"Flur","archetype":"unknown_archetype"},"product_data":{"product_archetype":"hue_play"},"services":[{"rid":"l3","rtype":"light"}]}]}
        """,
        "entertainment": #"{"data":[{"id":"e2","owner":{"rid":"d2","rtype":"device"}}]}"#,
        "room": """
        {"data":[{"id":"r1","metadata":{"name":"Zimmer"},"children":[{"rid":"d1","rtype":"device"}]},
        {"id":"r2","metadata":{"name":"\(room2)"},"children":[{"rid":"d2","rtype":"device"}]}]}
        """,
        "zone": #"{"data":[{"id":"z1","metadata":{"name":"\#(zone)"},"children":[{"rid":"l2","rtype":"light"}]}]}"#,
    ]
}

let creds = BridgeCredentials(bridgeID: "001788fffe000000", name: "Test", host: "127.0.0.1", appKey: "key",
                              clientKey: "000102030405060708090a0b0c0d0e0f", certSHA256: "")

/// Kurze Namen zählen am Wortanfang, lange überall
let locked = LockedNames(text: "Rosalinde, Rosalynde, Mira, Miri, Miro")!

func bridge(_ t: MockTransport, port: UInt16 = 9) -> HueBridge {
    HueBridge(creds, transport: t, streamHost: "127.0.0.1", streamPort: port)
}

final class HueLinkTests: XCTestCase {
    // MARK: Sperre

    func testLockedNames() {
        for n in ["Rosalinde Decke", "ROSALINDES Lampe", "rosalindes", "Zimmer Rosalíndé", "Mira", "Lampe Miri", "Miro links", "LampeRosalinde", "Rosalynde",
                  "Miras Bett", "TV-Mira", "2Mira", "KinderzimmerMira", "LampeMíra", "Ｍｉｒａ", "Zimmer Mirá"] {
            XCTAssertTrue(LampGuard.isLocked(Lamp(id: "a", name: n, room: nil), locked: locked), n)
            XCTAssertTrue(LampGuard.isLocked(Lamp(id: "a", name: "Lampe", room: n), locked: locked), n)
        }
        for n in ["Hue Play links", "Decke", "Almira", "Admiral", "Rosa", "Gradient"] {
            XCTAssertFalse(LampGuard.isLocked(Lamp(id: "a", name: n, room: "Zimmer"), locked: locked), n)
        }
    }

    func testBlockReason() {
        func area(name: String = "A", _ lamps: [Lamp], _ ids: [String]) -> EntertainmentArea {
            EntertainmentArea(id: "x", name: name, lamps: lamps,
                              channels: ids.enumerated().map { LightChannel(id: $0, x: 0, y: 0, z: 0, lampIDs: [$1]) }, isStreaming: false)
        }
        let a = Lamp(id: "a", name: "Eins", room: "Zimmer"), b = Lamp(id: "b", name: "Zwei", room: "Zimmer")
        let j = Lamp(id: "j", name: "Decke", room: "Rosalindes Zimmer")
        XCTAssertNil(LampGuard.blockReason(area([a, b], ["a", "b"]), allowed: ["a", "b"], locked: locked))
        XCTAssertNotNil(LampGuard.blockReason(area([a, b], ["a", "b"]), allowed: ["a"], locked: locked))
        XCTAssertNotNil(LampGuard.blockReason(area([a, b], ["a", "b"]), allowed: [], locked: locked))
        XCTAssertNotNil(LampGuard.blockReason(area([a, j], ["a", "j"]), allowed: ["a", "j"], locked: locked), "gesperrt schlägt freigegeben")
        XCTAssertNotNil(LampGuard.blockReason(area(name: "Mira", [a], ["a"]), allowed: ["a"], locked: locked))
        XCTAssertNotNil(LampGuard.blockReason(area([], []), allowed: ["a"], locked: locked))
        XCTAssertNotNil(LampGuard.blockReason(area([a], ["fremd"]), allowed: ["a", "fremd"], locked: locked))
    }

    func testLockedNamesInput() {
        XCTAssertEqual(LockedNames(text: "  Mira ,, Rosalinde\n, mira, - ")?.names, ["Mira", "Rosalinde"])
        for empty in ["", "  ", ",, ,", "-", " . , ! "] { XCTAssertNil(LockedNames(text: empty), "„\(empty)“ ist keine Antwort") }
        XCTAssertEqual(LockedNames(text: "Mira und Rosalinde/Miro & Gundula")?.names, ["Mira", "Rosalinde", "Miro", "Gundula"])
        // Grenze: 5 Zeichen nur am Wortanfang, 6 überall
        XCTAssertFalse(LockedNames(text: "linde")!.matches("Rosalinde"))
        XCTAssertTrue(LockedNames(text: "linde")!.matches("Zimmer Lindes"))
        XCTAssertTrue(LockedNames(text: "alinde")!.matches("Rosalinde"))
        // Akzente in der Eingabe, Namen aus mehreren Wörtern oder mit Ziffern
        XCTAssertTrue(LockedNames(text: "ZOÉ")!.matches("Zoes Lampe"))
        XCTAssertTrue(LockedNames(text: "Jo An")!.matches("Bett Jo  An"))
        XCTAssertTrue(LockedNames(text: "TV2")!.matches("Lampe TV2"))
    }

    func testUnansweredBlocksEverything() {
        let lamp = Lamp(id: "a", name: "Eins", room: "Zimmer")
        let area = EntertainmentArea(id: "x", name: "A", lamps: [lamp], channels: [LightChannel(id: 0, x: 0, y: 0, z: 0, lampIDs: ["a"])], isStreaming: false)
        XCTAssertTrue(LampGuard.isLocked(lamp, locked: .unanswered))
        XCTAssertTrue(LampGuard.blockReason(area, allowed: ["a"], locked: .unanswered)?.contains("Niemand") == true)
        XCTAssertFalse(LampGuard.isLocked(lamp, locked: .nobody))
        XCTAssertNil(LampGuard.blockReason(area, allowed: ["a"], locked: .nobody))
        XCTAssertNotNil(LampGuard.blockReason(area, allowed: [], locked: .nobody), "Freigabe je Lampe bleibt Pflicht")
        let ghost = Lamp(id: LampGuard.unknownPrefix + "g", name: "Unbekannte Lampe", room: nil)
        XCTAssertTrue(LampGuard.isLocked(ghost, locked: .nobody))
    }

    func testLockedNamesStorage() throws {
        let suite = "huelink-test-\(UUID().uuidString)"
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        XCTAssertEqual(LockedNames.load(from: store), .unanswered)
        for value in [LockedNames.nobody, locked, .unanswered] {
            value.save(to: store)
            XCTAssertEqual(LockedNames.load(from: store), value)
        }
        let broken: [Any] = ["Mira", 7, Data([1, 2]), ["Mira", 7] as [Any], ["a": "b"], ["", " "]]
        for b in broken {
            store.set(b, forKey: "lockedNames")
            XCTAssertEqual(LockedNames.load(from: store), .unanswered, "\(b)")
        }
    }

    func testLampKindMapping() {
        XCTAssertEqual(LampKind(archetype: "hue_lightstrip_tv"), .tvStrip)
        XCTAssertEqual(LampKind(archetype: "hue_play"), .playBar)
        XCTAssertEqual(LampKind(archetype: "pendant_long"), .pendant)
        XCTAssertEqual(LampKind(archetype: ""), .bulb)
        XCTAssertEqual(LampKind(archetype: "etwas_neues"), .bulb)
    }

    func testAreasResolveLamps() async throws {
        let list = try await bridge(MockTransport(world())).areas(locked: locked)
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].lamps, [Lamp(id: "d1", name: "Lampe 1", room: "Zimmer", kind: .tvStrip), Lamp(id: "d2", name: "Lampe 2", room: "Zimmer", kind: .playBar)])
        XCTAssertEqual(list[0].channels.map(\.lampIDs), [["d1"], ["d2"]])
        XCTAssertFalse(list[0].isStreaming)
    }

    /// Kernversprechen: In keinem dieser Fälle geht ein Schreibzugriff raus.
    func testNoWriteWhenBlocked() async {
        let cases: [(String, [String: String], Set<String>)] = [
            ("nichts freigegeben", world(), []),
            ("eine fremde Lampe", world(), ["d1"]),
            ("Lampe heißt wie gesperrt", world(second: "Rosalinde Bett"), ["d1", "d2"]),
            ("Raum heißt wie gesperrt", world(room2: "Miras Zimmer"), ["d1", "d2"]),
            ("Zone heißt wie gesperrt", world(zone: "Rosalinde"), ["d1", "d2"]),
            ("Bereich heißt wie gesperrt", world(area: "Mira TV"), ["d1", "d2"]),
            ("Lampe ohne eigenen Kanal", world(extraLight: #",{"rid":"l3","rtype":"light"}"#), ["d1", "d2"]),
            ("unbekannte Lampe", world(extraLight: #",{"rid":"geist","rtype":"light"}"#), ["d1", "d2", "geist", "unbekannt:geist"]),
            ("andere App streamt", world(status: "active"), ["d1", "d2"]),
        ]
        for (name, json, allowed) in cases {
            let t = MockTransport(json)
            do {
                _ = try await bridge(t).startStream(areaID: areaID, allowed: allowed, locked: locked)
                XCTFail("\(name): hätte nicht starten dürfen")
            } catch { XCTAssertTrue(error is HueError, name) }
            XCTAssertEqual(t.writes, [], name)
        }
        let open = MockTransport(world())
        do { _ = try await bridge(open).startStream(areaID: areaID, allowed: ["d1", "d2"], locked: .unanswered); XCTFail() } catch {}
        XCTAssertEqual(open.writes, [], "Namen nie eingetragen")
        let t = MockTransport(world())
        do { _ = try await bridge(t).startStream(areaID: "gibtsnicht", allowed: ["d1", "d2"], locked: locked); XCTFail() } catch {}
        XCTAssertEqual(t.writes, [])
    }

    // MARK: Protokoll

    func testPacketBytes() {
        let p = HueStream.packet(areaID: areaID, sequence: 7, lamps: [
            1: LampColor(x: 1, y: 0, brightness: 2), 0: LampColor(x: 0.5, y: 0.25, brightness: .nan),
        ])
        var want = Array("HueStream".utf8) + [2, 0, 7, 0, 0, 1, 0] + Array(areaID.utf8)
        want += [0, 0x80, 0x00, 0x40, 0x00, 0, 0]
        want += [1, 0xFF, 0xFF, 0, 0, 0xFF, 0xFF]
        XCTAssertEqual(Array(p), want)
        XCTAssertEqual(p.count, 16 + 36 + 14)
    }

    func testHostAndHex() {
        XCTAssertEqual(HueBridge.localHost(bridgeID: "001788FFFEABCDEF"), "001788abcdef.local")
        XCTAssertNil(HueBridge.localHost(bridgeID: "kaputt"))
        XCTAssertEqual(Data(hex: "00ff10"), Data([0, 255, 16]))
        XCTAssertNil(Data(hex: "0g"))
    }

    func testPairingWaitsForButton() async throws {
        let t = MockTransport([:])
        let wait = #"[{"error":{"type":101,"address":"","description":"link button not pressed"}}]"#
        t.pairReplies = [wait, wait, #"[{"success":{"username":"u","clientkey":"c"}}]"#]
        var ticks: [Int] = []
        let key = try await HueBridge.requestKey(t, seconds: 30, pause: .milliseconds(1)) { ticks.append($0) }
        XCTAssertEqual(key.username, "u")
        XCTAssertEqual(ticks, [30, 29, 28])
        t.pairReplies = [wait, wait]
        do { _ = try await HueBridge.requestKey(t, seconds: 2, pause: .milliseconds(1)) { _ in }; XCTFail() } catch {}
    }

    // MARK: Echte Verschlüsselung gegen openssl auf 127.0.0.1

    static let openssl: String? = {
        let env = ProcessInfo.processInfo.environment
        let dirs = (env["PATH"] ?? "").split(separator: ":").map(String.init)
            + ["/opt/homebrew/bin", "/usr/local/bin", (env["HOME"] ?? "") + "/brew/bin"]
        // Das LibreSSL von macOS kann kein DTLS mit PSK.
        return dirs.filter { $0 != "/usr/bin" }.map { $0 + "/openssl" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    func server(_ args: [String]) throws -> (Process, URL) {
        guard let path = Self.openssl else { throw XCTSkip("openssl fehlt") }
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("huelink-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardInput = Pipe()
        p.standardOutput = try FileHandle(forWritingTo: log)
        p.standardError = p.standardOutput
        try p.run()
        addTeardownBlock { p.terminate(); p.waitUntilExit(); try? FileManager.default.removeItem(at: log) }
        Thread.sleep(forTimeInterval: 0.6)
        return (p, log)
    }

    func testStreamOverRealDTLS() async throws {
        let port = UInt16.random(in: 22000..<30000)
        let (_, log) = try server(["s_server", "-dtls1_2", "-accept", "127.0.0.1:\(port)", "-nocert", "-psk_identity", "app-id",
                                   "-psk", creds.clientKey, "-cipher", "PSK-AES128-GCM-SHA256"])
        let t = MockTransport(world())
        let stream = try await bridge(t, port: port).startStream(areaID: areaID, allowed: ["d1", "d2"], locked: locked)
        XCTAssertEqual(t.writes, [#"PUT /clip/v2/resource/entertainment_configuration/\#(areaID) {"action":"start"}"#])
        stream.send([0: LampColor(x: 0.3, y: 0.3, brightness: 1), 99: .off])
        try await Task.sleep(for: .seconds(1))
        await stream.stop()
        await stream.stop() // zweimal darf nichts doppelt schicken
        XCTAssertEqual(t.writes.count, 2)
        XCTAssertTrue(t.writes[1].hasSuffix(#"\#(areaID) {"action":"stop"}"#))

        let got = try Data(contentsOf: log)
        var count = 0, from = got.startIndex
        while let r = got.range(of: Data("HueStream".utf8), in: from..<got.endIndex) { count += 1; from = r.upperBound }
        XCTAssertTrue((40...60).contains(count), "erwartet rund 50 Pakete pro Sekunde, waren \(count)")
    }

    /// Abriss, bevor die App zuhört: muss trotzdem gemeldet werden, und stop() wartet auf die Freigabe.
    func testEarlyLossIsReported() async throws {
        let port = UInt16.random(in: 38000..<44000)
        _ = try server(["s_server", "-dtls1_2", "-accept", "127.0.0.1:\(port)", "-nocert", "-psk_identity", "app-id",
                        "-psk", creds.clientKey, "-cipher", "PSK-AES128-GCM-SHA256"])
        let t = MockTransport(world())
        let stream = try await bridge(t, port: port).startStream(areaID: areaID, allowed: ["d1", "d2"], locked: locked)
        stream.send([0: LampColor(x: 0.3, y: 0.3, brightness: 1)])
        t.delay = .milliseconds(300)
        stream.lost()
        await stream.stop()
        XCTAssertEqual(t.writes.count, 2, "stop() kam zurück, bevor die Bridge frei war")
        try await Task.sleep(for: .milliseconds(100))
        let told = expectation(description: "gemeldet")
        stream.onClosed = { _ in told.fulfill() }
        await fulfillment(of: [told], timeout: 2)
        XCTAssertEqual(t.writes.count, 2)
    }

    /// Ausgeschaltet oder Sperrliste geändert, während noch gelesen wird: Der Start darf nicht mehr rausgehen.
    func testCancelledStartNeverWrites() async throws {
        let t = MockTransport(world())
        t.delay = .milliseconds(60)
        let start = Task { try await bridge(t).startStream(areaID: areaID, allowed: ["d1", "d2"], locked: locked) }
        try await Task.sleep(for: .milliseconds(100))
        start.cancel()
        if case .success = await start.result { XCTFail("abgebrochen und trotzdem gestartet") }
        XCTAssertEqual(t.writes, [])
    }

    /// Abbruch nach dem Startbefehl: sofort und trotz Abbruch wieder freigeben, nicht erst nach 5 s.
    func testCancelWhileOpeningReleasesArea() async throws {
        let t = MockTransport(world())
        t.refuseCancelled = true
        let port = UInt16.random(in: 44000..<48000)
        let start = Task { try await bridge(t, port: port).startStream(areaID: areaID, allowed: ["d1", "d2"], locked: locked) }
        for _ in 0..<100 where t.writes.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let began = Date()
        start.cancel()
        if case .success = await start.result { XCTFail() }
        XCTAssertLessThan(Date().timeIntervalSince(began), 2)
        XCTAssertEqual(t.writes.count, 2, "Start und wieder Stop")
    }

    func testFailedHandshakeReleasesArea() async throws {
        let t = MockTransport(world())
        do {
            _ = try await bridge(t, port: 9).startStream(areaID: areaID, allowed: ["d1", "d2"], locked: locked)
            XCTFail("ohne Gegenstelle darf es nicht klappen")
        } catch { XCTAssertTrue(error is HueError) }
        XCTAssertEqual(t.writes.count, 2, "Start und wieder Stop")
    }

    func testLostStartReplyReleasesArea() async throws {
        let t = MockTransport(world())
        t.loseStartReply = true
        do { _ = try await bridge(t).startStream(areaID: areaID, allowed: ["d1", "d2"], locked: locked); XCTFail() } catch {}
        XCTAssertEqual(t.writes.count, 2, "Start und wieder Stop")
        XCTAssertTrue(t.writes.last?.contains("stop") == true)
    }

    func testCertificatePinning() async throws {
        guard let path = Self.openssl else { throw XCTSkip("openssl fehlt") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("huelink-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let cert = dir.appendingPathComponent("c.pem").path, key = dir.appendingPathComponent("k.pem").path
        let gen = Process()
        gen.executableURL = URL(fileURLWithPath: path)
        gen.arguments = ["req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes", "-days", "2",
                         "-subj", "/CN=test", "-keyout", key, "-out", cert]
        gen.standardError = FileHandle.nullDevice
        try gen.run(); gen.waitUntilExit()
        let port = UInt16.random(in: 30001..<38000)
        _ = try server(["s_server", "-accept", "127.0.0.1:\(port)", "-cert", cert, "-key", key, "-www"])
        let first = PinnedTransport(host: "127.0.0.1:\(port)", pin: nil)
        let r = try await first.request("GET", "/", headers: [:], body: nil)
        XCTAssertEqual(r.status, 200)
        let pin = try XCTUnwrap(first.certSHA256)
        XCTAssertEqual(pin.count, 64)
        _ = try await PinnedTransport(host: "127.0.0.1:\(port)", pin: pin).request("GET", "/", headers: [:], body: nil)
        do {
            _ = try await PinnedTransport(host: "127.0.0.1:\(port)", pin: String(repeating: "0", count: 64))
                .request("GET", "/", headers: [:], body: nil)
            XCTFail("falsches Zertifikat angenommen")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Zertifikat")) }
    }
}
