import CoreAudio
import Foundation

/// Meldet Änderungen an Audio-Objekten auf einer festen Queue.
/// Nimmt mit Absicht die C-Funktionen: Swift verpackt einen Block bei jeder Übergabe neu, deshalb findet
/// AudioObjectRemovePropertyListenerBlock ihn nicht wieder und meldet trotzdem Erfolg.
final class PropertyWatch {
    typealias Handler = (AudioObjectID, AudioObjectPropertySelector) -> Void

    private final class Target {
        let queue: DispatchQueue
        weak var watch: PropertyWatch?
        init(_ queue: DispatchQueue) { self.queue = queue }
    }

    private let handler: Handler
    /// Wird nie freigegeben: Eine Meldung kann beim Abmelden noch unterwegs sein.
    private let context: UnsafeMutableRawPointer

    init(queue: DispatchQueue, handler: @escaping Handler) {
        self.handler = handler
        let target = Target(queue)
        context = Unmanaged.passRetained(target).toOpaque()
        target.watch = self
    }

    private static let proc: AudioObjectPropertyListenerProc = { id, count, addresses, context in
        guard let context else { return noErr }
        let target = Unmanaged<Target>.fromOpaque(context).takeUnretainedValue()
        let selectors = (0..<Int(count)).map { addresses[$0].mSelector }
        target.queue.async { for s in selectors { target.watch?.handler(id, s) } }
        return noErr
    }

    func add(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) {
        var a = Self.address(selector)
        AudioObjectAddPropertyListener(id, &a, Self.proc, context)
    }

    func remove(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) {
        var a = Self.address(selector)
        AudioObjectRemovePropertyListener(id, &a, Self.proc, context)
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }
}
