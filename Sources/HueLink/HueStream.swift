import Foundation
import LightModel
import Network
import Security

/// Verschlüsselter Lichtstrom zur Bridge. Schickt 50 Mal pro Sekunde den letzten Stand.
public final class HueStream: @unchecked Sendable { // geschützt durch lock und queue
    /// Wird nur gerufen, wenn der Strom von selbst abreißt, nicht nach stop().
    public var onClosed: ((String) -> Void)? {
        get { lock.withLock { closedHandler } }
        set {
            // Schon abgerissen, bevor jemand zuhören konnte? Dann jetzt melden, sonst bliebe es unbemerkt.
            let late = lock.withLock { () -> String? in
                closedHandler = newValue
                guard newValue != nil, let why = unreported else { return nil }
                unreported = nil
                return why
            }
            if let late { newValue?(late) }
        }
    }

    private let areaID: String
    private let channels: Set<Int>
    private let release: () async -> Void
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "hue.stream", qos: .userInteractive)
    private let lock = NSLock()
    private var latest: [Int: LampColor] = [:]
    private var closedHandler: ((String) -> Void)?
    private var unreported: String?
    /// Gibt den Bereich genau einmal frei. Gesetzt heißt: beendet.
    private var ending: Task<Void, Never>?
    // Nur auf queue
    private var timer: DispatchSourceTimer?
    private var sequence: UInt8 = 0
    private var opening: CheckedContinuation<Void, Error>?
    private var aborted = false

    init(areaID: String, channels: Set<Int>, host: String, port: UInt16, psk: Data, identity: String,
         release: @escaping () async -> Void) {
        self.areaID = areaID
        self.channels = channels
        self.release = release
        let tls = NWProtocolTLS.Options()
        let o = tls.securityProtocolOptions
        func dispatch(_ d: Data) -> dispatch_data_t { d.withUnsafeBytes { DispatchData(bytes: $0) } as dispatch_data_t }
        sec_protocol_options_add_pre_shared_key(o, dispatch(psk), dispatch(Data(identity.utf8)))
        sec_protocol_options_append_tls_ciphersuite(o, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_min_tls_protocol_version(o, .DTLSv12)
        sec_protocol_options_set_max_tls_protocol_version(o, .DTLSv12)
        let p = NWParameters(dtls: tls, udp: .init())
        (p.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        p.serviceClass = .interactiveVideo
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: p)
    }

    func open(timeout: TimeInterval = 5) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                queue.async { [self] in
                    guard !aborted else { return c.resume(throwing: CancellationError()) }
                    opening = c
                    connection.stateUpdateHandler = { [weak self] in self?.changed($0) }
                    connection.start(queue: queue)
                    queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                        self?.finishOpening(HueError("Die Bridge nimmt den Lichtstrom nicht an."))
                    }
                }
            }
        } onCancel: {
            queue.async { [self] in aborted = true; finishOpening(CancellationError()) }
        }
    }

    private func finishOpening(_ error: Error?) {
        guard let c = opening else { return }
        opening = nil
        if let error { c.resume(throwing: error) } else { c.resume() }
    }

    private func changed(_ state: NWConnection.State) {
        switch state {
        case .ready:
            guard opening != nil else { return }
            let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(1))
            t.setEventHandler { [weak self] in self?.transmit() }
            t.resume()
            timer = t
            listen()
            finishOpening(nil)
        case .failed:
            if opening != nil { finishOpening(HueError("Die Bridge nimmt den Lichtstrom nicht an.")) } else { lost() }
        case .waiting:
            if opening == nil { lost() }
        default: break
        }
    }

    /// Die Bridge schickt keine Daten. Aber nur wer liest, merkt, dass sie den Strom beendet hat.
    private func listen() {
        connection.receiveMessage { [weak self] data, context, _, error in
            if error != nil || (data == nil && context?.isFinal != false) { self?.lost() } else { self?.listen() }
        }
    }

    public func send(_ lamps: [Int: LampColor]) {
        // Kanäle außerhalb des geprüften Bereichs fliegen raus.
        let own = lamps.filter { channels.contains($0.key) }
        lock.withLock { latest = own }
    }

    private func transmit() {
        let lamps = lock.withLock { latest }
        guard !lamps.isEmpty else { return }
        sequence &+= 1
        connection.send(content: Self.packet(areaID: areaID, sequence: sequence, lamps: lamps),
                        completion: .contentProcessed { [weak self] error in if error != nil { self?.lost() } })
    }

    /// HueStream v2: 16 Byte Kopf, 36 Byte Bereich, je Kanal 1 Byte Nummer und 3 mal 16 Bit (x, y, Helligkeit)
    static func packet(areaID: String, sequence: UInt8, lamps: [Int: LampColor]) -> Data {
        var d = Data("HueStream".utf8)
        d.append(contentsOf: [2, 0, sequence, 0, 0, 1, 0]) // Version 2.0, laufende Nummer, 2 frei, xy-Farbraum, frei
        d.append(Data(areaID.utf8))
        for (id, c) in lamps.sorted(by: { $0.key < $1.key }).prefix(20) {
            guard let channel = UInt8(exactly: id) else { continue }
            d.append(channel)
            for v in [c.x, c.y, c.brightness] {
                let n = UInt16((min(1, max(0, v.isFinite ? v : 0)) * 65535).rounded())
                d.append(contentsOf: [UInt8(n >> 8), UInt8(n & 255)])
            }
        }
        return d
    }

    /// first ist nur beim ersten Aufruf true. done endet, wenn die Bridge den Bereich freigegeben hat.
    private func close() -> (first: Bool, done: Task<Void, Never>) {
        let (first, done) = lock.withLock { () -> (Bool, Task<Void, Never>) in
            if let ending { return (false, ending) }
            let t = Task { [release] in await release() }
            ending = t
            return (true, t)
        }
        if first {
            queue.async { [self] in
                timer?.cancel()
                timer = nil
                connection.stateUpdateHandler = nil
                connection.cancel()
                finishOpening(HueError("Der Lichtstrom wurde beendet."))
            }
        }
        return (first, done)
    }

    /// Nicht privat, damit Tests den Abriss auslösen können.
    func lost() {
        let (first, done) = close()
        guard first else { return }
        Task { [self] in
            await done.value
            let why = "Die Verbindung zur Bridge ist abgerissen."
            let handler = lock.withLock { () -> ((String) -> Void)? in
                if closedHandler == nil { unreported = why }
                return closedHandler
            }
            handler?(why)
        }
    }

    /// Kommt erst zurück, wenn der Bereich freigegeben ist, auch wenn der Strom gerade von selbst abreißt.
    public func stop() async { await close().done.value }
}
