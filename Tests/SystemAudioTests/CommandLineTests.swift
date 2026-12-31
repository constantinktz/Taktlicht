import XCTest

final class CommandLineTests: XCTestCase {
    private func run(_ args: [String]) throws -> (code: Int32, out: String, err: String) {
        let tool = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("taktlicht")
        guard FileManager.default.isExecutableFile(atPath: tool.path) else { throw XCTSkip("taktlicht ist nicht gebaut") }
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = tool; p.arguments = args; p.standardOutput = out; p.standardError = err
        try p.run()
        let o = out.fileHandleForReading.readDataToEndOfFile(), e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationReason, .exit, "abgestürzt: \(args)")
        return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: e, as: UTF8.self))
    }

    func testFalscheAufrufe() throws {
        for args in [[], ["--json"], ["--jsno", "a.wav"], ["a.wav", "b.wav"]] {
            let r = try run(args)
            XCTAssertEqual(r.code, 2, "\(args)"); XCTAssertEqual(r.out, "")
            XCTAssertTrue(r.err.contains("Aufruf: taktlicht"), r.err)
        }
        let help = try run(["--help"])
        XCTAssertEqual(help.code, 0); XCTAssertTrue(help.out.hasPrefix("Aufruf: taktlicht")); XCTAssertEqual(help.err, "")
    }

    /// CAF speichert die Samplerate als Kommazahl, eine kaputte Datei kann dort NaN haben
    func testKaputteSamplerateStuerztNichtAb() throws {
        var d = Data("caff".utf8)
        func add<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
        add(UInt16(1)); add(UInt16(0)); d += Data("desc".utf8); add(Int64(32)); add(Double.nan.bitPattern); d += Data("lpcm".utf8)
        for v in [UInt32(0), 2, 1, 1, 16] { add(v) }
        d += Data("data".utf8); add(Int64(4004)); add(UInt32(0)); d.append(Data(count: 4000))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("taktlicht-\(UUID().uuidString).caf")
        try d.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let r = try run([url.path])
        XCTAssertEqual(r.code, 1); XCTAssertTrue(r.err.hasPrefix("taktlicht: "), r.err); XCTAssertFalse(r.err.contains("Fatal error"), r.err)
    }
}
