import CoreAudio
import XCTest
@testable import SystemAudio

final class PropertyWatchTests: XCTestCase {
    /// Ein leeres, privates Gerät ändert die Geräteliste dieses Prozesses. Es nimmt nichts auf und spielt nichts ab.
    private func changeDeviceList() throws {
        var id = AudioObjectID(kAudioObjectUnknown)
        let settings: [String: Any] = [kAudioAggregateDeviceNameKey: "Taktlicht Test", kAudioAggregateDeviceUIDKey: UUID().uuidString,
                                       kAudioAggregateDeviceIsPrivateKey: true]
        guard AudioHardwareCreateAggregateDevice(settings as CFDictionary, &id) == noErr else { throw XCTSkip("kein Audiodienst") }
        usleep(300_000)
        AudioHardwareDestroyAggregateDevice(id)
        usleep(300_000)
    }

    func testNachDemAbmeldenKommtNichtsMehr() throws {
        let queue = DispatchQueue(label: "test"), system = AudioObjectID(kAudioObjectSystemObject)
        var seen: [AudioObjectPropertySelector] = []
        let watch = PropertyWatch(queue: queue) { id, selector in if id == system { seen.append(selector) } }
        watch.add(system, kAudioHardwarePropertyDevices)
        try changeDeviceList()
        queue.sync { XCTAssertTrue(seen.contains(kAudioHardwarePropertyDevices)); seen = [] }
        watch.remove(system, kAudioHardwarePropertyDevices)
        try changeDeviceList()
        queue.sync { XCTAssertEqual(seen, []) }
    }
}
