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
final class PinnedTransport: NSObject, HueTransport, URLSessionDelegate, @unchecked Sendable {
    private let host: String
    private let lock = NSLock()
    private var pin: String?
    private var mismatch = false
    private var session: URLSession!

    init(host: String, pin: String?) {
        self.host = host
        self.pin = pin
        super.init()
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 5
        c.timeoutIntervalForResource = 10
        c.httpMaximumConnectionsPerHost = 2
        c.connectionProxyDictionary = [:]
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
            let (data, resp) = try await session.data(for: r)
            guard let http = resp as? HTTPURLResponse else { throw HueError("Die Bridge antwortet unverständlich.") }
            var h: [String: String] = [:]
            for (k, v) in http.allHeaderFields { h["\(k)".lowercased()] = "\(v)" }
            return HueResponse(status: http.statusCode, headers: h, body: data)
        } catch let e as HueError {
            throw e
        } catch {
            if lock.withLock({ mismatch }) {
                throw HueError("Das Zertifikat der Bridge hat sich geändert. Zur Sicherheit wird nicht verbunden. Kopple die Bridge neu, wenn du sie getauscht oder zurückgesetzt hast.")
            }
            throw HueError("Die Bridge ist nicht erreichbar. Prüfe, ob HueMusik unter Systemeinstellungen, Datenschutz, Lokales Netzwerk erlaubt ist.")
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
            if pin == nil { pin = hash }
            if pin != hash { mismatch = true }
            return pin == hash
        }
        ok ? done(.useCredential, URLCredential(trust: trust)) : done(.cancelAuthenticationChallenge, nil)
    }
}
