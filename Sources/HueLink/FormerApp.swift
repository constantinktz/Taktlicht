import Foundation

/// Taktlicht hieß bis 0.1 HueMusik. Beim ersten Start zieht einmal alles um, vor allem Freigaben und gesperrte Namen.
public enum FormerApp {
    static let id = "de.kautz.huemusik", done = "umgezogen"

    public static func moveIn(store: UserDefaults = .standard) {
        guard !store.bool(forKey: done) else { return }
        moveSettings(from: id, to: store)
        if let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            moveFolder(from: base.appendingPathComponent("HueMusik"), to: base.appendingPathComponent("Taktlicht"))
        }
        // Nur einmal: macOS fragt dabei nach, und nach „Trennen“ soll der alte Schlüssel nicht wiederkommen
        store.set(true, forKey: done)
        if CredentialStore.load() == nil, let c = CredentialStore.load(service: id) { try? CredentialStore.save(c) }
    }

    static func moveSettings(from old: String, to store: UserDefaults) {
        for (key, value) in store.persistentDomain(forName: old) ?? [:] where store.object(forKey: key) == nil { store.set(value, forKey: key) }
    }

    static func moveFolder(from old: URL, to new: URL) {
        let files = FileManager.default
        guard files.fileExists(atPath: old.path), !files.fileExists(atPath: new.path) else { return }
        try? files.moveItem(at: old, to: new)
    }
}
