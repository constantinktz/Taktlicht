import CoreGraphics
import XCTest
@testable import SystemAudio

/// Läuft mit kleinen Shell-Skripten statt osascript, fragt also nichts vom System ab.
final class SystemPlayerTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("huemusik-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    /// Jeder Start hängt seine Prozessnummer an die Datei an
    private func player(_ body: String, retry: Double = 0.05, silence: Double = 30, stable: Double = 60) -> SystemPlayer {
        SystemPlayer(command: ["/bin/sh", "-c", "echo $$ >> \"$0\"; \(body)", folder.appendingPathComponent("pids").path],
                     retry: retry, silence: silence, stable: stable)
    }
    private var pids: [pid_t] {
        ((try? String(contentsOf: folder.appendingPathComponent("pids"), encoding: .utf8)) ?? "").split(separator: "\n").compactMap { pid_t($0) }
    }
    private func wait(_ seconds: Double = 5, until done: () -> Bool) -> Bool {
        let end = Date() + seconds
        while !done() { if Date() > end { return false }; RunLoop.main.run(until: Date() + 0.02) }
        return true
    }
    private func gone(_ pid: pid_t) -> Bool { kill(pid, 0) != 0 }

    func testGibtNachVierFehlversuchenAuf() {
        let p = player("exit 1"); p.start()
        XCTAssertTrue(wait { pids.count == 4 })
        XCTAssertFalse(wait(0.6) { pids.count > 4 })
        p.stop()
    }

    func testLangeLaufzeitLoeschtFehlversuche() {
        let p = player("exit 1", stable: 0); p.start()
        XCTAssertTrue(wait { pids.count >= 7 })
        p.stop()
    }

    func testStartetNeuWennDasSkriptHaengt() {
        let p = player("exec sleep 60", silence: 0.3); p.start()
        XCTAssertTrue(wait { pids.count >= 2 })
        XCTAssertTrue(wait { gone(pids[0]) })
        p.stop()
    }

    func testRegelmaessigeZeilenSindKeinHaenger() {
        let p = player("while true; do echo '{}'; sleep 0.1; done", silence: 1); p.start()
        XCTAssertFalse(wait(2.5) { pids.count > 1 })
        XCTAssertEqual(pids.count, 1)
        p.stop()
    }

    func testStopBeendetProzessOhneNeustart() {
        let p = player("exec sleep 60"); p.start()
        XCTAssertTrue(wait { pids.count == 1 })
        p.stop()
        XCTAssertTrue(wait { gone(pids[0]) })
        XCTAssertFalse(wait(0.4) { pids.count > 1 })
    }

    func testFreigabeOhneStopBeendetProzess() {
        var p: SystemPlayer? = player("exec sleep 60"); p?.start()
        XCTAssertTrue(wait { pids.count == 1 })
        p = nil
        XCTAssertTrue(wait { gone(pids[0]) })
    }

    func testFarbenAusBild() throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        let colors = CoverColors.colors(from: try XCTUnwrap(ctx.makeImage()))
        XCTAssertEqual(colors.count, 4)
        XCTAssertGreaterThan(colors[0].r, 0.9)
        XCTAssertLessThan(colors[0].g, 0.2)
    }
}
