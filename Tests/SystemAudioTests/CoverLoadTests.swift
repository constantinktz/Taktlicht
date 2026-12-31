import XCTest
@testable import SystemAudio

/// Beantwortet alle Anfragen selbst, es geht nichts ins Netz.
private final class FakeWeb: URLProtocol {
    static var asked: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        Self.asked.append(url.absoluteString)
        func answer(_ code: Int, _ headers: [String: String] = [:]) -> HTTPURLResponse {
            HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers)!
        }
        func send(_ r: HTTPURLResponse, _ size: Int) {
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(count: size))
            client?.urlProtocolDidFinishLoading(self)
        }
        func move(to target: String) {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: target)!), redirectResponse: answer(302, ["Location": target]))
        }
        switch url.path {
        case "/genau": send(answer(200), 1000)
        case "/gross": send(answer(200), 1001)
        case "/angekuendigt": send(answer(200, ["Content-Length": "5000"]), 10)
        case "/fehlt": send(answer(404), 10)
        case "/offen": move(to: "http://bild.test/genau")
        case "/umzug": move(to: "https://bild.test/genau")
        default: client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
        }
    }
}

final class CoverLoadTests: XCTestCase {
    private func size(_ address: String) async -> Int? {
        FakeWeb.asked = []
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FakeWeb.self]; c.timeoutIntervalForRequest = 2; c.timeoutIntervalForResource = 2
        return await CoverSearch.load(URL(string: address)!, limit: 1000, session: URLSession(configuration: c))?.count
    }

    func testGroessenlimitUndStatus() async {
        let exact = await size("https://bild.test/genau"), big = await size("https://bild.test/gross")
        let announced = await size("https://bild.test/angekuendigt"), missing = await size("https://bild.test/fehlt")
        XCTAssertEqual(exact, 1000)
        XCTAssertNil(big); XCTAssertNil(announced); XCTAssertNil(missing)
    }

    func testNurVerschluesselt() async {
        let plain = await size("http://bild.test/genau")
        XCTAssertNil(plain); XCTAssertEqual(FakeWeb.asked, [])
        let open = await size("https://bild.test/offen")
        XCTAssertNil(open); XCTAssertEqual(FakeWeb.asked, ["https://bild.test/offen"])
        let moved = await size("https://bild.test/umzug")
        XCTAssertEqual(moved, 1000)
    }

    /// Webseiten bestimmen den Titel selbst. Ohne Grenze liefe das Aufräumen hier minutenlang.
    func testRiesigerTitelWirdNichtGesucht() async {
        let start = Date()
        let art = await CoverSearch.cover(title: String(repeating: "(", count: 1_000_000), artist: "A", album: "")
        let other = await CoverSearch.cover(title: "T", artist: "A", album: String(repeating: "(", count: 1_000_000))
        XCTAssertNil(art); XCTAssertNil(other)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }
}
