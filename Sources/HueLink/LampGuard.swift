import Foundation
import LightModel

/// Sperre für fremde Lampen. Ohne grünes Licht von hier geht kein einziger Schreibzugriff an die Bridge.
public enum LampGuard {
    /// Lampen, die sich an der Bridge nicht zuordnen ließen, bekommen diese Kennung und sind immer gesperrt.
    static let unknownPrefix = "unbekannt:"

    public static func isLocked(_ lamp: Lamp, locked: LockedNames) -> Bool {
        !locked.isAnswered || lamp.id.hasPrefix(unknownPrefix) || locked.matches(lamp.name) || locked.matches(lamp.room)
    }

    /// nil heißt: alle Lampen im Bereich sind freigegeben. Sonst der Grund in Klartext.
    public static func blockReason(_ area: EntertainmentArea, allowed: Set<String>, locked: LockedNames) -> String? {
        guard locked.isAnswered else {
            return "Trag unter „Lampen einrichten“ zuerst ein, wessen Lampen nie angehen dürfen, oder bestätige dort „Niemand“."
        }
        if locked.matches(area.name) { return "Der Bereich „\(area.name)“ ist gesperrt." }
        guard !area.lamps.isEmpty, !area.channels.isEmpty else {
            return "Im Bereich „\(area.name)“ sind keine Lampen."
        }
        let known = Set(area.lamps.map(\.id))
        let unresolved = area.lamps.contains { $0.id.isEmpty || $0.id.hasPrefix(unknownPrefix) }
            || area.channels.contains { $0.lampIDs.isEmpty || !known.isSuperset(of: $0.lampIDs) }
        if unresolved {
            return "Im Bereich „\(area.name)“ ist eine Lampe, die sich nicht zuordnen lässt. Zur Sicherheit bleibt er aus."
        }
        let blocked = area.lamps.filter { isLocked($0, locked: locked) }
        if !blocked.isEmpty {
            return "Gesperrte Lampen im Bereich: \(names(blocked)). Nimm sie in der Hue-App aus dem Bereich heraus."
        }
        let missing = area.lamps.filter { !allowed.contains($0.id) }
        if !missing.isEmpty { return "Noch nicht freigegeben: \(names(missing))." }
        return nil
    }

    private static func names(_ lamps: [Lamp]) -> String {
        lamps.map { l in l.room.map { "\(l.name) (\($0))" } ?? l.name }.joined(separator: ", ")
    }
}
