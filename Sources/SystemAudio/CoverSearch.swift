import Foundation

/// Sucht das Cover über Apples öffentliche Musiksuche. Dorthin gehen nur Künstler und Titel, kein Konto, keine Kennung.
enum CoverSearch {
    struct Hit: Decodable { var artistName: String?, trackName: String?, collectionName: String?, artworkUrl100: String? }
    private struct Answer: Decodable { var results: [Hit] }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8; c.httpShouldSetCookies = false
        return URLSession(configuration: c)
    }()

    static func cover(title: String, artist: String, album: String) async -> Data? {
        let (t, a) = tidy(title: title, artist: artist)
        guard !t.isEmpty, !a.isEmpty else { return nil }
        var u = URLComponents(string: "https://itunes.apple.com/search")!
        u.queryItems = [.init(name: "term", value: "\(a) \(t)"), .init(name: "entity", value: "song"),
                        .init(name: "country", value: "de"), .init(name: "limit", value: "15")]
        guard let url = u.url, let (d, _) = try? await session.data(from: url), let hits = try? JSONDecoder().decode(Answer.self, from: d).results,
              let small = best(hits, title: t, artist: a, album: album)?.artworkUrl100,
              let image = URL(string: small.replacingOccurrences(of: "100x100bb", with: "600x600bb")), image.scheme == "https",
              let (art, answer) = try? await session.data(from: image), (answer as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return art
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
