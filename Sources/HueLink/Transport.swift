import CryptoKit
import Foundation

public struct HueError: LocalizedError, Equatable {
    public var message: String
    init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

struct HueResponse {
    var status: Int
    var headers: [String: String] = [:] // Schlüssel klein geschrieben
    var body: Data
}

/// Austauschbar, damit Tests jeden Zugriff mitschreiben können.
protocol HueTransport: Sendable {
    func request(_ method: String, _ path: String, headers: [String: String], body: Data?) async throws -> HueResponse
}

/// HTTPS zur Bridge. Das Zertifikat wird beim ersten Kontakt gemerkt und danach erzwungen.
/// Mit bridgeID muss es schon beim ersten Kontakt auf diese ID ausgestellt sein.
final class PinnedTransport: NSObject, HueTransport, URLSessionTaskDelegate, @unchecked Sendable {
    /// Weit über dem, was eine volle Bridge schickt
    private static let maxBody = 8 << 20

    private let host: String
    private let bridgeID: String?
    private let lock = NSLock()
    private var pin: String?
    /// Warum das letzte Zertifikat abgelehnt wurde
    private var refusal: String?
    private var session: URLSession!

    init(host: String, pin: String?, bridgeID: String? = nil) {
        self.host = host
        self.pin = pin
        self.bridgeID = bridgeID
        super.init()
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 5
        c.timeoutIntervalForResource = 10
        c.httpMaximumConnectionsPerHost = 2
        c.connectionProxyDictionary = [:]
        // Die Sperrprüfung braucht immer den echten Stand der Bridge.
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }

    /// Ohne das hält die URLSession sich und ihren Delegate für immer fest.
    func invalidate() { session.finishTasksAndInvalidate() }

    var certSHA256: String? { lock.withLock { pin } }

    func request(_ method: String, _ path: String, headers: [String: String], body: Data?) async throws -> HueResponse {
        guard let url = URL(string: "https://\(host)\(path)") else { throw HueError("Die Adresse der Bridge ist ungültig.") }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.httpBody = body
        if body != nil { r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        do {
            // Ohne delegate fragt bytes(for:) nicht nach dem Zertifikat und lehnt jede Bridge ab.
            let (bytes, resp) = try await session.bytes(for: r, delegate: self)
            defer { bytes.task.cancel() } // tut nichts, wenn alles gelesen ist
            guard let http = resp as? HTTPURLResponse else { throw HueError("Die Bridge antwortet unverständlich.") }
            var h: [String: String] = [:]
            for (k, v) in http.allHeaderFields { h["\(k)".lowercased()] = "\(v)" }
            let tooBig = HueError("Die Antwort der Bridge ist zu groß.")
            if http.expectedContentLength > Self.maxBody { throw tooBig }
            var data = Data()
            for try await b in bytes {
                if data.count >= Self.maxBody { throw tooBig }
                data.append(b)
            }
            return HueResponse(status: http.statusCode, headers: h, body: data)
        } catch let e as HueError {
            throw e
        } catch {
            // Ein abgelehntes Zertifikat kommt hier als Abbruch an. Alles andere ist ein gewöhnlicher Ausfall.
            if (error as? URLError)?.code == .cancelled, let why = lock.withLock({ refusal }) { throw HueError(why) }
            throw HueError("Die Bridge ist nicht erreichbar. Prüfe, ob Taktlicht unter Systemeinstellungen, Datenschutz, Lokales Netzwerk erlaubt ist.")
        }
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler done: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
            return done(.cancelAuthenticationChallenge, nil)
        }
        let hash = SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02x", $0) }.joined()
        let ok = lock.withLock { () -> Bool in
            refusal = nil
            if let pin {
                if pin != hash {
                    refusal = "Das Zertifikat der Bridge hat sich geändert. Zur Sicherheit wird nicht verbunden. Kopple die Bridge neu, wenn du sie getauscht oder zurückgesetzt hast."
                }
            } else if let bridgeID, Self.commonName(leaf)?.lowercased() != bridgeID.lowercased() {
                refusal = "Das Zertifikat gehört nicht zu der gefundenen Bridge. Zur Sicherheit wird nicht gekoppelt."
            } else {
                pin = hash
            }
            return refusal == nil
        }
        ok ? done(.useCredential, URLCredential(trust: trust)) : done(.cancelAuthenticationChallenge, nil)
    }

    private static func commonName(_ cert: SecCertificate) -> String? {
        var name: CFString?
        return SecCertificateCopyCommonName(cert, &name) == errSecSuccess ? name as String? : nil
    }

    /// Die Bridge leitet nie um. Ein fremdes Ziel bekäme sonst den Schlüssel, bei http sogar ohne Zertifikat.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler done: @escaping (URLRequest?) -> Void) { done(nil) }
}
