import AudioToolbox
import CoreAudio
import Foundation

public enum SystemAudioError: LocalizedError {
    case noOutputDevice
    case step(String, OSStatus)

    public var errorDescription: String? {
        switch self {
        case .noOutputDevice:
            return "Kein Ausgabegerät gefunden. Bitte Lautsprecher oder Kopfhörer auswählen."
        case let .step(what, status):
            return "\(what) (Fehler \(status)). Prüfe unter Systemeinstellungen > Datenschutz & Sicherheit > "
                + "Bildschirm- & Systemaudioaufnahme, ob Taktlicht den Systemton hören darf."
        }
    }
}

/// Hört mit, was der Mac gerade abspielt. Der Ton selbst bleibt unverändert, das Mikrofon bleibt zu.
public final class SystemAudioTap {
    /// Mono-Samples, Samplerate, Hostzeit (s) des ersten Samples. Kommt auf der Audio-Queue.
    public var onAudio: ((UnsafeBufferPointer<Float>, Double, Double) -> Void)?
    /// Name und Ausgabeverzögerung (s). Kommt auf dem Main-Thread.
    public var onDeviceChange: ((String, Double) -> Void)?

    public var outputName: String { lock.withLock { _outputName } }
    public var outputLatency: Double { lock.withLock { _outputLatency } }
    private var _outputName = ""
    private var _outputLatency = 0.0
    private let lock = NSLock()

    /// Auf- und Abbau laufen nur hier, nie parallel
    private let control = DispatchQueue(label: "de.kautz.taktlicht.tap.control")
    private let audio = DispatchQueue(label: "de.kautz.taktlicht.tap.audio", qos: .userInteractive)

    private var running = false
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var watchedDevice = AudioObjectID(kAudioObjectUnknown)
    private var rebuildWork: DispatchWorkItem?
    private lazy var watcher = PropertyWatch(queue: control) { [weak self] in self?.changed($0, $1) }

    public init() {}

    deinit { if running { teardown(); unwatchSystem() } }

    public func start() throws {
        try control.sync {
            guard !running else { return }
            watchSystem() // vor dem Aufbau, sonst geht ein Gerätewechsel währenddessen verloren
            running = true // vor dem Aufbau, damit er selbst einen neuen Aufbau bestellen kann
            do { try build() } catch { running = false; teardown(); unwatchSystem(); throw error }
        }
    }

    public func stop() {
        control.sync {
            guard running else { return }
            running = false
            rebuildWork?.cancel(); rebuildWork = nil
            unwatchSystem()
            teardown()
        }
    }

    // MARK: Aufbau

    private func build() throws {
        let device: AudioObjectID = try Self.read(AudioObjectID(kAudioObjectSystemObject),
                                                  kAudioHardwarePropertyDefaultOutputDevice,
                                                  AudioObjectID(kAudioObjectUnknown))
        guard device != kAudioObjectUnknown else { throw SystemAudioError.noOutputDevice }
        let uid = try Self.readString(device, kAudioDevicePropertyDeviceUID)
        let name = (try? Self.readString(device, kAudioObjectPropertyName)) ?? "Unbekannt"
        let deviceRate = Self.rate(of: device)

        // Auch uns selbst: Der Kick im Sync-Test geht so denselben Weg wie Musik. Sonst macht die App keinen Ton.
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.name = "Taktlicht"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try Self.check(AudioHardwareCreateProcessTap(description, &tapID), "Der Systemton lässt sich nicht abhören")

        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Taktlicht",
            kAudioAggregateDeviceUIDKey: "de.kautz.taktlicht.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        try Self.check(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregateID),
                       "Das Abhörgerät lässt sich nicht anlegen")

        var format: AudioStreamBasicDescription = (try? Self.read(tapID, kAudioTapPropertyFormat,
                                                                  AudioStreamBasicDescription())) ?? .init()
        let aggregateRate: Double = (try? Self.read(aggregateID, kAudioDevicePropertyNominalSampleRate, 0.0)) ?? 0
        if aggregateRate > 0 { format.mSampleRate = aggregateRate }
        let rate = format.mSampleRate > 0 ? format.mSampleRate : 48000

        // Der Tap liegt hinter den eigenen Eingängen des Geräts (z. B. Mikrofon am Audio-Interface).
        let tapStream = Self.streams(device, kAudioObjectPropertyScopeInput).count
        var tries = 0
        while Self.streams(aggregateID, kAudioObjectPropertyScopeInput).count < tapStream + 1, tries < 50 {
            usleep(20_000); tries += 1
        }

        let capacity = 16384
        let mono = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
        let owner = MonoBuffer(mono)
        var proc: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&proc, aggregateID, audio) { [weak self] now, input, inputTime, _, _ in
            guard let callback = self?.onAudio else { return }
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard let frames = Self.mixDown(buffers, from: tapStream, into: owner.pointer, capacity: capacity) else { return }
            let stamp = inputTime.pointee.mFlags.contains(.hostTimeValid) ? inputTime.pointee : now.pointee
            let seconds = Double(AudioConvertHostTimeToNanos(stamp.mHostTime)) / 1e9
            callback(UnsafeBufferPointer(start: owner.pointer, count: frames), rate, seconds)
        }
        try Self.check(status, "Der Systemton lässt sich nicht lesen")
        procID = proc
        if tapStream > 0, let proc { // Ohne diese Sperre ginge das Mikrofon mit auf, dann lieber gar nicht starten
            try Self.check(Self.useOnlyStream(tapStream, device: aggregateID, proc: proc),
                           "Das Mikrofon des Ausgabegeräts lässt sich nicht ausschließen")
        }
        try Self.check(AudioDeviceStart(aggregateID, proc), "Das Mithören startet nicht")

        watch(device)
        // Wechselt die Samplerate während des Aufbaus, kommt keine Meldung mehr und das Tempo wäre dauerhaft falsch
        if Self.rate(of: device) != deviceRate { scheduleRebuild() }
        let latency = Self.latency(of: device, rate: rate)
        lock.withLock { _outputName = name; _outputLatency = latency }
        DispatchQueue.main.async { [weak self] in self?.onDeviceChange?(name, latency) }
    }

    private func teardown() {
        unwatchDevice()
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    // MARK: Gerätewechsel

    private func changed(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) {
        guard running else { return }
        if id == AudioObjectID(kAudioObjectSystemObject) {
            // Nach einem Neustart des Audiodienstes gelten alte Anmeldungen nicht mehr (steht so in AudioHardware.h)
            if selector == kAudioHardwarePropertyServiceRestarted { unwatchSystem(); watchSystem() }
        } else if id != watchedDevice { return } // Nachzügler vom vorigen Gerät
        scheduleRebuild()
    }

    /// AirPods melden beim Verbinden mehrere Änderungen kurz hintereinander, deshalb kurz sammeln.
    private func scheduleRebuild(after delay: Double = 0.35, attempt: Int = 0) {
        guard running else { return }
        rebuildWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.running else { return }
            self.teardown()
            do { try self.build() } catch {
                self.teardown()
                // Nie ganz aufgeben: Die App zeigt weiter „hört zu“, und nicht jeder Fehler endet mit einer Meldung
                self.scheduleRebuild(after: attempt < 8 ? 1 : 10, attempt: attempt + 1)
            }
        }
        rebuildWork = work
        control.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private static let watched = [kAudioDevicePropertyNominalSampleRate, kAudioDevicePropertyDeviceIsAlive]

    private func watch(_ device: AudioObjectID) {
        watchedDevice = device
        for selector in Self.watched { watcher.add(device, selector) }
    }

    private func unwatchDevice() {
        guard watchedDevice != kAudioObjectUnknown else { return }
        for selector in Self.watched { watcher.remove(watchedDevice, selector) }
        watchedDevice = AudioObjectID(kAudioObjectUnknown)
    }

    private static let watchedSystem = [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyServiceRestarted]

    private func watchSystem() {
        for selector in Self.watchedSystem { watcher.add(AudioObjectID(kAudioObjectSystemObject), selector) }
    }

    private func unwatchSystem() {
        for selector in Self.watchedSystem { watcher.remove(AudioObjectID(kAudioObjectSystemObject), selector) }
    }

    // MARK: Helfer

    /// Mischt den Tap-Stream zu Mono. Kein Speicher anfordern, das läuft im Audiotakt.
    private static func mixDown(_ buffers: UnsafeMutableAudioBufferListPointer, from stream: Int,
                                into out: UnsafeMutablePointer<Float>, capacity: Int) -> Int? {
        guard stream < buffers.count else { return nil }
        let buffer = buffers[stream]
        let channels = Int(buffer.mNumberChannels)
        guard channels > 0, let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { return nil }
        let frames = min(capacity, Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels))
        guard frames > 0 else { return nil }
        let gain = 1 / Float(channels)
        for i in 0..<frames {
            var sum: Float = 0
            for c in 0..<channels { sum += data[i * channels + c] }
            out[i] = sum * gain
        }
        return frames
    }

    private final class MonoBuffer {
        let pointer: UnsafeMutablePointer<Float>
        init(_ p: UnsafeMutablePointer<Float>) { pointer = p }
        deinit { pointer.deallocate() }
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func check(_ status: OSStatus, _ what: String) throws {
        guard status == noErr else { throw SystemAudioError.step(what, status) }
    }

    private static func read<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) throws -> T {
        var a = address(selector, scope), value = initial, size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(id, &a, 0, nil, &size, $0) }
        try check(status, "Audiogerät antwortet nicht")
        return value
    }

    private static func readString(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> String {
        var a = address(selector), value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(id, &a, 0, nil, &size, $0) }
        try check(status, "Audiogerät antwortet nicht")
        return value.map { $0.takeRetainedValue() as String } ?? ""
    }

    private static func streams(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope) -> [AudioObjectID] {
        var a = address(kAudioDevicePropertyStreams, scope), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &list) == noErr else { return [] }
        return list
    }

    /// Schaltet für unseren Lesevorgang alle Eingänge außer dem Tap ab.
    private static func useOnlyStream(_ index: Int, device: AudioObjectID, proc: AudioDeviceIOProcID) -> OSStatus {
        let count = streams(device, kAudioObjectPropertyScopeInput).count
        guard index < count, let flags = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn) else {
            return kAudioHardwareBadStreamError
        }
        let size = flags + count * MemoryLayout<UInt32>.size
        let raw = UnsafeMutableRawPointer.allocate(byteCount: max(size, MemoryLayout<AudioHardwareIOProcStreamUsage>.size),
                                                   alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { raw.deallocate() }
        let usage = raw.bindMemory(to: AudioHardwareIOProcStreamUsage.self, capacity: 1)
        usage.pointee.mIOProc = unsafeBitCast(proc, to: UnsafeMutableRawPointer.self)
        usage.pointee.mNumberStreams = UInt32(count)
        for i in 0..<count {
            raw.storeBytes(of: i == index ? 1 : 0, toByteOffset: flags + i * MemoryLayout<UInt32>.size, as: UInt32.self)
        }
        var a = address(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
        return AudioObjectSetPropertyData(device, &a, 0, nil, UInt32(size), raw)
    }

    /// Zeit vom Mischen bis zum Ohr, soweit das Gerät sie ehrlich meldet
    private static func latency(of device: AudioObjectID, rate: Double) -> Double {
        let out = kAudioObjectPropertyScopeOutput
        var frames = [kAudioDevicePropertyLatency, kAudioDevicePropertySafetyOffset, kAudioDevicePropertyBufferFrameSize]
            .map { (try? read(device, $0, UInt32(0), out)) ?? 0 }
        if let stream = streams(device, out).first { frames.append((try? read(stream, kAudioStreamPropertyLatency, UInt32(0))) ?? 0) }
        let own = Self.rate(of: device)
        return seconds(frames, rate: own > 0 ? own : rate)
    }

    /// Als Kommazahl addieren, UInt32 würde bei unsinnigen Treiberwerten überlaufen und abstürzen.
    /// Über 5 s meldet kein echtes Gerät (AirPlay liegt bei etwa 2 s), dann lieber gar kein Ausgleich.
    static func seconds(_ frames: [UInt32], rate: Double) -> Double {
        let s = frames.reduce(0.0) { $0 + Double($1) } / rate
        return (0...5).contains(s) ? s : 0
    }

    private static func rate(of device: AudioObjectID) -> Double {
        (try? read(device, kAudioDevicePropertyNominalSampleRate, 0.0)) ?? 0
    }
}
