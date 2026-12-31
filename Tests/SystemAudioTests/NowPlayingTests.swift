import XCTest
@testable import SystemAudio

final class NowPlayingTests: XCTestCase {
    func testZeilenAuchZerstueckelt() {
        let p = SystemPlayer(); var got: [SystemPlayer.Song] = []; p.onChange = { got.append($0) }
        let a = #"{"app":"x","playing":true,"title":"Über \"uns\"","artist":"A","album":""}"# + "\n", b = a.replacingOccurrences(of: "Über", with: "Unter")
        let all = Data((a + a + "kaputt\n" + b).utf8)
        for i in stride(from: 0, to: all.count, by: 7) { p.receive(Data(all[i..<min(all.count, i + 7)])) }
        XCTAssertEqual(got.map(\.title), ["Über \"uns\"", "Unter \"uns\""])
    }

    func testTitelAufraeumen() {
        func t(_ a: String, _ b: String) -> [String] { let r = CoverSearch.tidy(title: a, artist: b); return [r.title, r.artist] }
        XCTAssertEqual(t("Heartbeat", "Childish Gambino"), ["Heartbeat", "Childish Gambino"])
        XCTAssertEqual(t("Justin Bieber - Sorry (PURPOSE : The Movement)", "JustinBieberVEVO"), ["Sorry", "Justin Bieber"])
        XCTAssertEqual(t("Sorry", "Justin Bieber - Topic"), ["Sorry", "Justin Bieber"])
        XCTAssertEqual(t("Age of Love - Remix", "Charlotte de Witte"), ["Age of Love - Remix", "Charlotte de Witte"])
        XCTAssertEqual(t("Under Pressure (feat. X) - Remastered", "Queen"), ["Under Pressure - Remastered", "Queen"])
        XCTAssertEqual(t("Under Pressure - Remastered", "Queen - Topic"), ["Under Pressure - Remastered", "Queen"])
        XCTAssertEqual(t("Queen - Under Pressure (Official Video)", "Ein Kanal"), ["Under Pressure", "Queen"])
    }

    func testNurPassendesCover() {
        func h(_ a: String, _ t: String, _ c: String) -> CoverSearch.Hit { .init(artistName: a, trackName: t, collectionName: c, artworkUrl100: c) }
        let hits = [h("J. Cole", "She Knows", "Falsch"), h("J. Cole", "She Knows (feat. Amber Coffman)", "Born Sinner (Deluxe Version)"), h("Madonna", "She Knows", "M")]
        XCTAssertEqual(CoverSearch.best(hits, title: "She Knows", artist: "J. Cole", album: "Born Sinner")?.collectionName, "Born Sinner (Deluxe Version)")
        XCTAssertNil(CoverSearch.best(hits, title: "Sorry", artist: "J. Cole", album: ""))
        XCTAssertNil(CoverSearch.best(hits, title: "She Knows", artist: "Adele", album: ""))
    }

    /// Nur von Hand: echte Coversuche im Netz
    func testCoverAusDemNetz() async throws {
        guard ProcessInfo.processInfo.environment["TAKTLICHT_LIVE"] != nil else { throw XCTSkip("nur von Hand") }
        for (t, a, al) in [("Heartbeat", "Childish Gambino", "Camp"), ("She Knows", "J. Cole", "Born Sinner (Deluxe Version)"), ("Justin Bieber - Sorry (PURPOSE : The Movement)", "JustinBieberVEVO", "")] {
            let art = await CoverSearch.cover(title: t, artist: a, album: al), colors = art.map(CoverColors.colors(from:)) ?? []
            print("netz", t, "Bild", art?.count ?? 0, "Farben", colors.map { String(format: "%02X%02X%02X", Int($0.r * 255), Int($0.g * 255), Int($0.b * 255)) })
            XCTAssertEqual(colors.count, 4, t)
        }
    }

    /// Nur von Hand: TAKTLICHT_LIVE=1 liest das gerade laufende Lied und holt das Cover aus dem Netz
    func testLive() async throws {
        guard ProcessInfo.processInfo.environment["TAKTLICHT_LIVE"] != nil else { throw XCTSkip("nur von Hand") }
        let done = expectation(description: "Cover"), n = NowPlaying(), t0 = Date()
        done.assertForOverFulfill = false
        await MainActor.run {
            n.onTrack = { t in
                print("live", String(format: "%.1f s", Date().timeIntervalSince(t0)), t?.title ?? "-", "|", t?.artist ?? "-", "| Bild", t?.artwork?.count ?? 0, "Farben", t?.colors.count ?? 0)
                if t?.artwork != nil { done.fulfill() }
            }
            n.start()
        }
        await fulfillment(of: [done], timeout: 20)
        await MainActor.run { n.stop() }
    }
}
