import XCTest
@testable import HueLink

final class FormerAppTests: XCTestCase {
    /// Freigaben und Sperren kommen mit, schon Eingestelltes bleibt
    func testSettingsMoveIn() throws {
        let old = "test.alt.\(UUID().uuidString)", new = "test.neu.\(UUID().uuidString)"
        let store = try XCTUnwrap(UserDefaults(suiteName: new)), before = try XCTUnwrap(UserDefaults(suiteName: old))
        defer { store.removePersistentDomain(forName: new); store.removePersistentDomain(forName: old) }
        let names = try XCTUnwrap(LockedNames(text: "Mira, Rosalinde"))
        names.save(to: before)
        before.set(["d1"], forKey: "allowedLamps"); before.set("alt", forKey: "area")
        store.set("neu", forKey: "area")
        FormerApp.moveSettings(from: old, to: store)
        XCTAssertEqual(LockedNames.load(from: store), names)
        XCTAssertEqual(store.stringArray(forKey: "allowedLamps"), ["d1"])
        XCTAssertEqual(store.string(forKey: "area"), "neu")
    }

    func testFolderMovesOnlyOnce() throws {
        let files = FileManager.default, base = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: base) }
        let old = base.appendingPathComponent("alt"), new = base.appendingPathComponent("neu"), song = new.appendingPathComponent("lied")
        func fill(_ text: String) throws {
            try files.createDirectory(at: old, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: old.appendingPathComponent("lied"))
        }
        try fill("eins")
        FormerApp.moveFolder(from: old, to: new)
        XCTAssertEqual(try String(contentsOf: song, encoding: .utf8), "eins")
        XCTAssertFalse(files.fileExists(atPath: old.path))
        try fill("zwei")
        FormerApp.moveFolder(from: old, to: new)
        XCTAssertEqual(try String(contentsOf: song, encoding: .utf8), "eins")
    }
}
