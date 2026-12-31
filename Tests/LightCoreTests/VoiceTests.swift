import AVFoundation
import LightModel
import XCTest
@testable import LightCore

final class VoiceTests: XCTestCase {
    /// Lässt den Mac einen Satz in eine Datei sprechen (es ist nichts zu hören).
    private func speech(_ text: String) throws -> [Float] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("taktlicht-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = ["-o", url.path, "--data-format=LEF32@48000", text]
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0, let f = try? AVAudioFile(forReading: url), f.length > 48000,
              let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))
        else { throw XCTSkip("Keine Sprachausgabe verfügbar") }
        try f.read(into: b)
        return Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
    }

    private func techno(_ seconds: Double) -> [Float] {
        var s = Synth(seconds: seconds); let b = 60 / 132.0
        for i in 0..<Int(seconds / b) {
            let t = Double(i) * b
            s.kick(t); if i % 2 == 1 { s.snare(t, 0.25) }
            s.hat(t + b / 2); s.tone(55, t + b / 2, b * 0.4, 0.12)
            if i % 4 == 0 { s.chord([57, 60, 64], t, b * 3.8) }
        }
        return s.audio
    }

    private func run(_ audio: [Float]) -> [VoiceReading] {
        let v = VoiceTracker(sampleRate: 48000)
        return audio.withUnsafeBufferPointer { p in
            stride(from: 0, to: p.count - 480, by: 480).map { v.feed(UnsafeBufferPointer(rebasing: p[$0..<($0 + 480)])); return v.current }
        }
    }

    func testTechnoOhneGesangBleibtStumm() {
        let r = run(techno(8))
        XCTAssertLessThan(r.map(\.presence).max()!, 0.2)
        XCTAssertLessThan(r.map(\.level).max()!, 0.2)
        XCTAssertFalse(r.contains { $0.phrase > 0.5 })
    }

    func testStimmeUeberTechno() throws {
        let voice = try speech("Ich lauf durch die Nacht, die Lichter sind an. Der Bass trifft mich hart, bis keiner mehr kann.")
        var mix = techno(Double(voice.count) / 48000 + 7)
        for i in voice.indices { mix[i + 3 * 48000] += 0.8 * voice[i] }
        let r = run(mix), end = 3 + Double(voice.count) / 48000
        func at(_ a: Double, _ b: Double) -> [VoiceReading] { Array(r[Int(a * 100)..<min(r.count, Int(b * 100))]) }
        XCTAssertLessThan(at(0, 3).map(\.presence).max()!, 0.2)
        let start = Double(r.firstIndex { $0.presence > 0.5 } ?? 99999) / 100 - 3
        print("Stimme erkannt nach", start, "s")
        XCTAssertLessThan(start, 1)
        XCTAssertGreaterThan(at(4, end - 0.3).map(\.presence).min()!, 0.4)
        XCTAssertLessThan(at(end + 3.5, end + 4).map(\.presence).max()!, 0.35)
        let levels = at(4, end - 0.3).map(\.level)
        XCTAssertGreaterThan(levels.max()!, 0.6)                       // Silben kommen durch
        XCTAssertLessThan(levels.min()!, 0.15)                         // Pausen auch
        XCTAssertTrue(at(3, end).contains { $0.phrase > 0.9 })
        for x in r { for v in [x.presence, x.level, x.pitch, x.sustain, x.phrase] { XCTAssertTrue((0...1).contains(v)) } }
    }

    /// Gesungene Melodie von 196 bis 988 Hz mit Vibrato über vollem Techno: Der Grundton muss stimmen, auch im Falsett.
    func testMelodieBisInsFalsett() {
        let notes: [Double] = [196, 262, 330, 392, 523, 659, 784, 988, 784, 587, 440, 294]
        var mix = techno(9), truth = [Double](repeating: 0, count: 900), phase = 0.0
        for i in 48000..<(48000 * 8) {
            let t = Double(i) / 48000 - 1, n = Int(t / 0.5) % notes.count, x = t.truncatingRemainder(dividingBy: 0.5)
            let from = notes[(n + notes.count - 1) % notes.count], glide = min(1, x / 0.05)
            let hz = from * pow(notes[n] / from, glide) * pow(2, 0.3 / 12 * sin(2 * .pi * 5.5 * t))
            phase += 2 * .pi * hz / 48000
            let loud = min(1, x / 0.03) * min(1, (0.5 - x) / 0.04)
            var v = 0.0
            for h in 1...8 { v += sin(Double(h) * phase) / pow(Double(h), hz > 600 ? 1.8 : 1.1) }
            mix[i] += Float(0.16 * loud * v)
            if i % 480 == 0, x > 0.12, x < 0.44 { truth[i / 480] = hz }
        }
        let v = VoiceTracker(sampleRate: 48000)
        var right = 0, all = 0, octave = 0
        mix.withUnsafeBufferPointer { p in
            for (n, i) in stride(from: 0, to: p.count - 480, by: 480).enumerated() {
                v.feed(UnsafeBufferPointer(rebasing: p[i..<(i + 480)]))
                guard n > 200, n - 5 < truth.count, truth[n - 5] > 0 else { continue } // 50 ms Verzug
                let off = v.hertz > 0 ? abs(12 * log2(v.hertz / truth[n - 5])) : 99
                all += 1; right += off < 1 ? 1 : 0; octave += abs(off - 12) < 1 ? 1 : 0
            }
        }
        print("Melodie getroffen", Double(right) / Double(all), "Oktavfehler", Double(octave) / Double(all))
        XCTAssertGreaterThan(Double(right) / Double(all), 0.8)
        XCTAssertLessThan(Double(octave) / Double(all), 0.05)
    }

    func testStilleUndReset() {
        let v = VoiceTracker(sampleRate: 44100)
        [Float](repeating: 0, count: 44100).withUnsafeBufferPointer { v.feed($0) }
        XCTAssertEqual(v.current.level, 0, accuracy: 0.01)
        v.reset()
        XCTAssertEqual(v.current, VoiceReading())
    }
}
