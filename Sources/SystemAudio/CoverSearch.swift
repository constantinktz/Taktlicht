import Foundation

/// Sucht das Cover über Apples öffentliche Musiksuche. Dorthin gehen nur Künstler und Titel, kein Konto, keine Kennung.
enum CoverSearch {
    struct Hit: Decodable { var artistName: String?, trackName: String?, collectionName: String?, artworkUrl100: String? }
    private struct Answer: Decodable { var results: [Hit] }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8 // so lange darf nichts ankommen
        c.timeoutIntervalForResource = 20 // so lange darf alles zusammen dauern
        c.httpShouldSetCookies = false
        // Sonst schickt macOS die Sprachliste und die Systemversion mit
        c.httpAdditionalHeaders = ["User-Agent": "Taktlicht", "Accept-Language": "de"]
        return URLSession(configuration: c)
    }()

    /// Folgt Umleitungen nur, wenn sie verschlüsselt bleiben
    private final class OnlyHTTPS: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url?.scheme == "https" ? request : nil)
        }
    }

    /// Lädt nur über https und höchstens `limit` Bytes, sonst nil
    static func load(_ url: URL, limit: Int, session: URLSession = session) async -> Data? {
        guard url.scheme == "https", let (bytes, answer) = try? await session.bytes(from: url, delegate: OnlyHTTPS()) else { return nil }
        defer { bytes.task.cancel() }
        guard (answer as? HTTPURLResponse)?.statusCode == 200, answer.expectedContentLength <= Int64(limit) else { return nil }
        var data = Data()
        do {
            for try await b in bytes {
                guard data.count < limit else { return nil }
                data.append(b)
            }
        } catch { return nil }
        return data
    }

    static func cover(title: String, artist: String, album: String) async -> Data? {
        // Webseiten können beliebig lange Titel melden, die würden das Aufräumen und die Adresse sprengen
        guard [title, artist, album].allSatisfy({ $0.utf8.count <= 500 }) else { return nil }
        let (t, a) = tidy(title: title, artist: artist)
        guard !t.isEmpty, !a.isEmpty else { return nil }
        var u = URLComponents(string: "https://itunes.apple.com/search")!
        u.queryItems = [.init(name: "term", value: "\(a) \(t)"), .init(name: "entity", value: "song"),
                        .init(name: "country", value: "de"), .init(name: "limit", value: "15")]
        guard let url = u.url, let d = await load(url, limit: 2_000_000), let hits = try? JSONDecoder().decode(Answer.self, from: d).results,
              let small = best(hits, title: t, artist: a, album: album)?.artworkUrl100,
              let image = URL(string: small.replacingOccurrences(of: "100x100bb", with: "600x600bb")) else { return nil }
        return await load(image, limit: 10_000_000)
    }

    /// Bei normalen YouTube-Videos steht der Künstler oft im Titel und im Künstlerfeld der Kanal
    static func tidy(title: String, artist: String) -> (title: String, artist: String) {
        var t = title.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        var a = artist.replacingOccurrences(of: #"\s*(- Topic|VEVO)$"#, with: "", options: .regularExpression)
        if let dash = t.range(of: " - ") ?? t.range(of: " – ") {
            let front = String(t[..<dash.lowerBound])
            // „Lied - Remastered“ bleibt beim Künstler, „Künstler - Lied“ wird aufgeteilt
            // Klammern zählen nur hinter dem Strich: „Künstler - Lied (Official Video)“, aber „Lied (feat. X) - Remastered“
            let behind = (title.range(of: " - ") ?? title.range(of: " – ")).map { title[$0.upperBound...] } ?? ""
            if a.isEmpty || plain(front).contains(plain(a)) || artist.hasSuffix("VEVO") || behind.contains(where: { "([".contains($0) }) {
                a = front; t = String(t[dash.upperBound...])
            }
        }
        return (t.trimmingCharacters(in: .whitespaces), a.trimmingCharacters(in: .whitespaces))
    }

    /// Lieber kein Cover als ein falsches: Titel und Künstler müssen passen, das Album entscheidet bei mehreren.
    static func best(_ hits: [Hit], title: String, artist: String, album: String) -> Hit? {
        let t = plain(title), a = plain(artist), al = plain(album)
        guard !t.isEmpty, !a.isEmpty else { return nil }
        let good = hits.filter { h in
            let ht = plain(h.trackName ?? ""), ha = plain(h.artistName ?? "")
            return ht == t && !ha.isEmpty && (a.contains(ha) || ha.contains(a))
        }
        return good.first { !al.isEmpty && plain($0.collectionName ?? "") == al } ?? good.first
    }

    static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }
}
