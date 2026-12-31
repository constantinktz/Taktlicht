import XCTest
@testable import SystemAudio

final class LatencyTests: XCTestCase {
    func testUnsinnigeTreiberwerte() {
        XCTAssertEqual(SystemAudioTap.seconds([4800, 0, 480, 0], rate: 48000), 0.11, accuracy: 1e-9)
        XCTAssertEqual(SystemAudioTap.seconds([96000], rate: 48000), 2)
        XCTAssertEqual(SystemAudioTap.seconds([.max, .max, 512, 1], rate: 48000), 0)
        for rate in [0, -1, Double.nan] { XCTAssertEqual(SystemAudioTap.seconds([512], rate: rate), 0) }
        XCTAssertEqual(SystemAudioTap.seconds([0], rate: 0), 0)
    }
}
