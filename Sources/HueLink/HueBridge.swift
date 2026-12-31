import Foundation
import LightModel
import Network

public struct FoundBridge: Identifiable, Hashable, Sendable {
    public var id: String, name: String, host: String
    public init(id: String, name: String, host: String) { self.id = id; self.name = name; self.host = host }
}

/// Liest die Bridge und startet den Lichtstrom. Schaltet nie einzelne Lampen, Räume, Gruppen oder Szenen.
public final class HueBridge {
    private let credentials: BridgeCredentials
    private let transport: HueTransport
    private let streamHost: String
    private let streamPort: UInt16

    public convenience init(_ c: BridgeCredentials) {
        self.init(c, transport: PinnedTransport(host: c.host, pin: c.certSHA256), streamHost: c.host, streamPort: 2100)
    }

    init(_ c: BridgeCredentials, transport: HueTransport, streamHost: String, streamPort: UInt16) {
        credentials = c
        self.transport = transport
        self.streamHost = streamHost
        self.streamPort = streamPort
    }

    deinit { (transport as? PinnedTransport)?.invalidate() }

    // MARK: Finden und koppeln

    /// Stand der Suche, nur auf deren Queue anfassen
    private final class Search: @unchecked Sendable {
        var found: [String: FoundBridge] = [:]
        private let browser: NWBrowser
        private var cont: CheckedContinuation<[FoundBridge], Never>?
        init(_ browser: NWBrowser, _ cont: CheckedContinuation<[FoundBridge], Never>) { self.browser = browser; self.cont = cont }
        func finish() {
            guard let cont else { return }
            self.cont = nil
            browser.cancel()
            cont.resume(returning: found.values.sorted { $0.name < $1.name })
        }
    }

    public static func discover(timeout: TimeInterval) async -> [FoundBridge] {
        let queue = DispatchQueue(label: "hue.discover")
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_hue._tcp", domain: nil), using: .tcp)
        return await withCheckedContinuation { cont in
            let search = Search(browser, cont)
            browser.browseResultsChangedHandler = { results, _ in
                for r in results {
                    guard case let .service(name, _, _, _) = r.endpoint, case let .bonjour(txt) = r.metadata,
                          let id = txt["bridgeid"]?.lowercased(), let host = localHost(bridgeID: id) else { continue }
                    if search.found.isEmpty { queue.asyncAfter(deadline: .now() + 0.8) { search.finish() } }
                    search.found[id] = FoundBridge(id: id, name: name, host: host)
                }
            }
            browser.stateUpdateHandler = { if case .failed = $0 { search.finish() } }
            browser.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { search.finish() }
        }
    }

    /// 001788fffeabcdef -> 001788abcdef.local
    static func localHost(bridgeID: String) -> String? {
        let id = Array(bridgeID.lowercased())
        guard id.count == 16, id.allSatisfy(\.isHexDigit), String(id[6..<10]) == "fffe" else { return nil }
        return String(id[0..<6] + id[10..<16]) + ".local"
    }

    public static func pair(_ b: FoundBridge, tick: @escaping (Int) -> Void) async throws -> BridgeCredentials {
        let t = PinnedTransport(host: b.host, pin: nil, bridgeID: b.id)
        defer { t.invalidate() }
        let key = try await requestKey(t, seconds: 30, tick: tick)
        guard let cert = t.certSHA256 else { throw HueError("Das Zertifikat der Bridge ließ sich nicht lesen.") }
        return BridgeCredentials(bridgeID: b.id, name: b.name, host: b.host,
                                 appKey: key.username, clientKey: key.clientkey, certSHA256: cert)
    }

    struct Key: Decodable { var username, clientkey: String }

    static func requestKey(_ t: HueTransport, seconds: Int, pause: Duration = .seconds(1),
                           tick: @escaping (Int) -> Void) async throws -> Key {
        struct Reply: Decodable {
            struct Failure: Decodable { var type: Int }
            var success: Key?, error: Failure?
        }
        let body = Data(#"{"devicetype":"taktlicht#mac","generateclientkey":true}"#.utf8)
        for left in stride(from: seconds, to: 0, by: -1) {
            try Task.checkCancellation()
            tick(left)
            let r = try await t.request("POST", "/api", headers: [:], body: body)
            let reply = try? JSONDecoder().decode([Reply].self, from: r.body).first
            if let key = reply?.success {
                guard !key.username.isEmpty, Data(hex: key.clientkey)?.count == 16 else {
                    throw HueError("Die Bridge hat einen unbrauchbaren Schlüssel geschickt. Versuch es noch einmal.")
                }
                return key
            }
            guard reply?.error?.type == 101 else { throw HueError("Die Bridge hat das Koppeln abgelehnt.") }
            try await Task.sleep(for: pause)
        }
        throw HueError("Der Knopf auf der Bridge wurde nicht rechtzeitig gedrückt. Versuch es noch einmal.")
    }

    // MARK: Lesen

    private struct Ref: Decodable { var rid: String, rtype: String }
    private struct Meta: Decodable { var name: String, archetype: String? }
    private struct Product: Decodable { var product_archetype: String? }
    private struct List<T: Decodable>: Decodable {
        struct Failure: Decodable {}
        var data: [T], errors: [Failure]?
    }
    private struct Device: Decodable {
        var id: String, metadata: Meta, services: [Ref], product_data: Product?
        /// Nur für die Vorschau. In der Hue-App gewählte Bauform zuerst, sonst die vom Hersteller.
        var kind: LampKind {
            let chosen = metadata.archetype.flatMap { $0 == "unknown_archetype" ? nil : $0 }
            return LampKind(archetype: chosen ?? product_data?.product_archetype ?? "")
        }
    }
    private struct Service: Decodable { var id: String, owner: Ref }
    private struct Group: Decodable { var id: String, metadata: Meta, children: [Ref] }
    private struct Config: Decodable {
        struct Position: Decodable { var x, y, z: Double }
        struct Member: Decodable { var service: Ref }
        struct Channel: Decodable { var channel_id: Int, position: Position, members: [Member] }
        struct Locations: Decodable { var service_locations: [Member] }
        var id: String, metadata: Meta, status: String
        var channels: [Channel]
        var light_services: [Ref]?
        var locations: Locations?
    }

    private func get<T: Decodable>(_ type: String, as: T.Type) async throws -> [T] {
        let r = try await transport.request("GET", "/clip/v2/resource/\(type)",
                                            headers: ["hue-application-key": credentials.appKey], body: nil)
        if r.status == 401 || r.status == 403 { throw HueError("Die Bridge kennt Taktlicht nicht mehr. Bitte neu koppeln.") }
        // Meldet die Bridge Fehler, kann etwas fehlen, zum Beispiel ein gesperrter Raum. Dann lieber gar nicht.
        guard r.status == 200, let list = try? JSONDecoder().decode(List<T>.self, from: r.body), list.errors?.isEmpty != false else {
            throw HueError("Die Bridge hat eine unerwartete Antwort geschickt (\(type), Code \(r.status)).")
        }
        return list.data
    }

    public func areas(locked: LockedNames) async throws -> [EntertainmentArea] {
        let configs = try await get("entertainment_configuration", as: Config.self)
        let devices = try await get("device", as: Device.self)
        let services = try await get("entertainment", as: Service.self)
        let rooms = try await get("room", as: Group.self)
        let zones = try await get("zone", as: Group.self)

        let deviceByID = Dictionary(devices.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var deviceOfService: [String: String] = [:]
        for s in services where s.owner.rtype == "device" { deviceOfService[s.id] = s.owner.rid }
        for d in devices { for s in d.services { deviceOfService[s.rid] = d.id } }

        func lamp(_ ref: Ref) -> Lamp {
            let id = ref.rtype == "device" ? ref.rid : deviceOfService[ref.rid]
            guard let id, let d = deviceByID[id] else {
                return Lamp(id: LampGuard.unknownPrefix + ref.rid, name: "Unbekannte Lampe", room: nil)
            }
            let own = Set(d.services.map(\.rid) + [d.id])
            let inRooms = rooms.filter { $0.children.contains { own.contains($0.rid) } }.map(\.metadata.name)
            var place = inRooms.first { locked.matches($0) } ?? inRooms.first
            // Steht die Lampe in einer gesperrten Zone, muss man das hier sehen, sonst greift die Sperre nicht.
            let lockedZone = zones.first { z in
                locked.matches(z.metadata.name) && z.children.contains { own.contains($0.rid) }
            }
            if let z = lockedZone?.metadata.name { place = [place, z].compactMap { $0 }.joined(separator: ", ") }
            return Lamp(id: d.id, name: d.metadata.name, room: place, kind: d.kind)
        }

        return configs.map { c in
            var lamps: [Lamp] = []
            func add(_ ref: Ref) -> String {
                let l = lamp(ref)
                if !lamps.contains(where: { $0.id == l.id }) { lamps.append(l) }
                return l.id
            }
            let channels = c.channels.map { ch in
                LightChannel(id: ch.channel_id, x: ch.position.x, y: ch.position.y, z: ch.position.z,
                             lampIDs: ch.members.map { add($0.service) })
            }
            // Auch Lampen ohne eigenen Kanal gehören zum Bereich und gehen beim Start mit an.
            for r in c.light_services ?? [] { _ = add(r) }
            for l in c.locations?.service_locations ?? [] { _ = add(l.service) }
            return EntertainmentArea(id: c.id, name: c.metadata.name, lamps: lamps, channels: channels,
                                     isStreaming: c.status == "active")
        }
    }

    // MARK: Streamen

    /// Wird der umgebende Task abgebrochen, geht kein Start mehr raus, oder ein schon gesendeter wird zurückgenommen.
    public func startStream(areaID: String, allowed: Set<String>, locked: LockedNames) async throws -> HueStream {
        // Immer frisch lesen: der Bereich kann in der Hue-App geändert worden sein.
        let all = try await areas(locked: locked)
        guard let area = all.first(where: { $0.id == areaID }) else {
            throw HueError("Den gewählten Bereich gibt es auf der Bridge nicht mehr.")
        }
        if let reason = LampGuard.blockReason(area, allowed: allowed, locked: locked) { throw HueError(reason) }
        if let busy = all.first(where: \.isStreaming) {
            throw HueError("Im Bereich „\(busy.name)“ steuert gerade eine andere App das Licht, zum Beispiel Hue Sync. Beende sie zuerst.")
        }
        guard let psk = Data(hex: credentials.clientKey), psk.count == 16 else {
            throw HueError("Der Schlüssel der Bridge ist beschädigt. Bitte neu koppeln.")
        }
        let auth = try? await transport.request("GET", "/auth/v1",
                                                headers: ["hue-application-key": credentials.appKey], body: nil)
        let identity = auth?.headers["hue-application-id"] ?? credentials.appKey

        try Task.checkCancellation()
        try await setStreaming(areaID, on: true)
        let stream = HueStream(areaID: areaID, channels: Set(area.channels.map(\.id)),
                               host: streamHost, port: streamPort, psk: psk, identity: identity,
                               release: { [self] in try? await setStreaming(areaID, on: false) })
        do { try await stream.open() } catch {
            await stream.stop()
            throw error
        }
        return stream
    }

    /// Der einzige Schreibzugriff neben dem Koppeln. Nur aus startStream heraus, nach der Sperrprüfung.
    private func setStreaming(_ areaID: String, on: Bool) async throws {
        // Eigener Task: Ein Abbruch darf den Zugriff nicht mittendrin kappen, sonst bliebe der Bereich an.
        let sent = await Task { [transport, key = credentials.appKey] in
            try await transport.request("PUT", "/clip/v2/resource/entertainment_configuration/\(areaID)",
                                        headers: ["hue-application-key": key],
                                        body: Data(#"{"action":"\#(on ? "start" : "stop")"}"#.utf8))
        }.result
        // Ohne Antwort ist offen, ob die Bridge gestartet hat. Sicherheitshalber wieder freigeben.
        if on, case .failure = sent { try? await setStreaming(areaID, on: false) }
        let r = try sent.get()
        guard (200..<300).contains(r.status) else {
            throw HueError("Die Bridge hat den Lichtstrom nicht \(on ? "gestartet" : "beendet") (Code \(r.status)).")
        }
    }
}

extension Data {
    init?(hex: String) {
        let c = Array(hex.utf8)
        guard c.count % 2 == 0, hex.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        self.init()
        for i in stride(from: 0, to: c.count, by: 2) {
            guard let b = UInt8(String(decoding: c[i..<i + 2], as: UTF8.self), radix: 16) else { return nil }
            append(b)
        }
    }
}
