import Foundation

/// Namen, deren Lampen nie angehen dürfen. Der Mensch trägt sie selbst ein, im Code steht keiner.
/// Solange die Frage nie beantwortet wurde, gilt alles als gesperrt.
public struct LockedNames: Equatable, Sendable {
    /// Wie eingegeben, zum Anzeigen. Leer heißt: bewusst niemand. nil heißt: nie beantwortet.
    public let names: [String]?
    private let terms: [String]

    public static let unanswered = LockedNames(names: nil)
    public static let nobody = LockedNames(names: [])

    private init(names: [String]?) {
        self.names = names
        terms = (names ?? []).map(Self.plain)
    }

    /// Eingabe mit Kommas, auch „und“, „oder“ und Schrägstrich trennen. nil, wenn kein brauchbarer Name dabei ist: „niemand“ muss man ausdrücklich bestätigen.
    public init?(text: String) {
        let commas = text.replacingOccurrences(of: #"\s(und|oder)\s"#, with: ",", options: [.regularExpression, .caseInsensitive])
        // „Mira,und Rosalinde“: Ein Bindewort am Rand gehört nicht zum Namen, sonst träfe er nie.
        self.init(list: commas.components(separatedBy: CharacterSet(charactersIn: ",;/&+").union(.newlines)).map {
            $0.replacingOccurrences(of: #"^\s*(und|oder)\s+(?=\S)|(?<=\S)\s+(und|oder)\s*$"#, with: "", options: [.regularExpression, .caseInsensitive])
        })
    }

    public init?(list: [String]) {
        var seen = Set<String>()
        let clean = list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { name in
            let p = Self.plain(name)
            // Nur Satzzeichen würden zufällig irgendwas treffen
            return p.contains { !$0.isWhitespace && !$0.isPunctuation } && seen.insert(p).inserted
        }
        guard !clean.isEmpty else { return nil }
        self.init(names: clean)
    }

    public var isAnswered: Bool { names != nil }
    public var text: String { (names ?? []).joined(separator: ", ") }

    /// Groß und klein, Akzente und Breite sind egal. Ab 6 Zeichen zählt ein Treffer irgendwo im Text,
    /// kürzere Namen nur am Wortanfang, sonst träfen sie zu viel. „ZimmerMira“ und „TVMira“ zählen dabei als zwei Wörter.
    public func matches(_ text: String?) -> Bool {
        guard isAnswered else { return true }
        guard let text else { return false }
        let split = text.replacingOccurrences(of: #"(\p{Ll}\p{M}*)(\p{Lu})"#, with: "$1 $2", options: .regularExpression)
        let caps = split.replacingOccurrences(of: #"(\p{Lu}\p{M}*)(\p{Lu}\p{M}*\p{Ll})"#, with: "$1 $2", options: .regularExpression)
        return hits(Self.plain(text)) || hits(Self.plain(split)) || hits(Self.plain(caps))
    }

    private func hits(_ plain: String) -> Bool {
        terms.contains { term in
            if term.count >= 6 { return plain.contains(term) }
            return plain.indices.contains { i in
                (i == plain.startIndex || !plain[plain.index(before: i)].isLetter) && plain[i...].hasPrefix(term)
            }
        }
    }

    private static func plain(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "de_DE"))
            .lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: Speichern

    private static let key = "lockedNames"

    /// Fehlt der Eintrag oder ist er unlesbar, gilt die Frage als nie beantwortet.
    public static func load(from store: UserDefaults) -> LockedNames {
        guard let list = store.object(forKey: key) as? [String] else { return .unanswered }
        return list.isEmpty ? .nobody : LockedNames(list: list) ?? .unanswered
    }

    public func save(to store: UserDefaults) {
        if let names { store.set(names, forKey: Self.key) } else { store.removeObject(forKey: Self.key) }
    }
}
