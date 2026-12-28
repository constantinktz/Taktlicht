import Accelerate
import Foundation
import LightModel

/// Erkennt die Tonart. Daraus entstehen die Farben, gleiches Lied heißt also gleiche Farben.
final class KeyTracker {
    private let n = 8192
    private let sampleRate: Double
    private let fft: FFTSetup
    private var ring: [Float], window: [Float]
    private var chroma = [Float](repeating: 0, count: 12)
    private var binPitch: [Int]
    private var filled = 0.0
    private(set) var tonic = 0
    private(set) var minor = true
    private(set) var known = false
    private var votes = 0, candidate = -1

    static let names = ["C", "Cis", "D", "Es", "E", "F", "Fis", "G", "As", "A", "B", "H"]
    private static let majorProfile: [Float] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    private static let minorProfile: [Float] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        fft = vDSP_create_fftsetup(13, FFTRadix(kFFTRadix2))!
        ring = [Float](repeating: 0, count: n)
        window = ring
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        binPitch = (0..<(n / 2)).map { k in
            let hz = Double(k) * sampleRate / 8192
            guard hz > 100, hz < 1800 else { return -1 }
            let midi = 69 + 12 * log2(hz / 440)
            return abs(midi - midi.rounded()) < 0.35 ? ((Int(midi.rounded()) % 12) + 12) % 12 : -1
        }
    }
    deinit { vDSP_destroy_fftsetup(fft) }

    var name: String {
        guard known else { return "" }
        let n = Self.names[tonic]
        return minor ? n.lowercased() + "-Moll" : n + "-Dur"
    }

    func feed(_ s: UnsafeBufferPointer<Float>) {
        if s.count >= n { ring = Array(s.suffix(n)) } else { ring.removeFirst(s.count); ring.append(contentsOf: s) }
    }

    func reset() { chroma = [Float](repeating: 0, count: 12); filled = 0; known = false; votes = 0 }

    /// Alle 100 ms aufrufen
    func update() {
        let x = vDSP.multiply(ring, window)
        var re = [Float](repeating: 0, count: n / 2), im = re, mag = re
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                x.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(n / 2)) }
                vDSP_fft_zrip(fft, &split, 1, 13, FFTDirection(FFT_FORWARD))
                vDSP_zvabs(&split, 1, &mag, 1, vDSP_Length(n / 2))
            }
        }
        var now = [Float](repeating: 0, count: 12)
        for k in 2..<(n / 2 - 2) where binPitch[k] >= 0 {
            // Nur Spitzen im Spektrum zählen als Ton, Rauschen fällt raus
            if mag[k] > mag[k - 1], mag[k] >= mag[k + 1] { now[binPitch[k]] += mag[k].squareRoot() }
        }
        let sum = now.reduce(0, +)
        guard sum > 0.01 else { return }
        filled += 0.1
        let a = Float(max(0.008, 0.1 / max(filled, 0.1)))
        for i in 0..<12 { chroma[i] += a * (now[i] / sum - chroma[i]) }
        guard filled > 3 else { return }
        var best = 0, bestR: Float = -2, currentR: Float = -2
        for key in 0..<24 {
            let profile = key < 12 ? Self.majorProfile : Self.minorProfile
            let rotated = (0..<12).map { chroma[($0 + key) % 12] }
            let r = Self.correlation(rotated, profile)
            if r > bestR { bestR = r; best = key }
            if known, key == tonic + (minor ? 12 : 0) { currentR = r }
        }
        votes = best == candidate ? votes + 1 : 1
        candidate = best
        if votes >= 15, !known || bestR > currentR + 0.06 {
            tonic = best % 12; minor = best >= 12; known = true
        }
    }

    private static func correlation(_ a: [Float], _ b: [Float]) -> Float {
        let ma = vDSP.mean(a), mb = vDSP.mean(b)
        var num: Float = 0, da: Float = 0, db: Float = 0
        for i in 0..<12 { let x = a[i] - ma, y = b[i] - mb; num += x * y; da += x * x; db += y * y }
        return num / max(1e-9, (da * db).squareRoot())
    }

    var palette: Palette {
        guard known else { return Palette.all[0] }
        let circle = (tonic * 7) % 12 // Quintenzirkel: verwandte Tonarten, verwandte Farben
        return Palette.all[(minor ? 0 : 4) + circle / 3]
    }
}

/// Erkennt den Bogen im Lied: ruhig, Groove, Aufbau, Drop.
final class SectionTracker {
    private(set) var section = Section.stille
    private(set) var energy: Float = 0
    private(set) var build: Float = 0
    /// Zeitpunkt des letzten Drops
    private(set) var lastDrop = -100.0
    private var tenth: (bass: Float, loud: Float, high: Float, flux: Float, n: Float) = (0, 0, 0, 0, 0)
    private var bassLog: [Float] = [], loudLog: [Float] = [], fluxLog: [Float] = []
    private var started = 0.0, wasSilent = true

    func push(_ f: FrameFeatures) {
        if f.silent {
            section = .stille; energy *= 0.98; build = 0; wasSilent = true
            bassLog = []; loudLog = []; fluxLog = []
            return
        }
        if wasSilent { wasSilent = false; started = f.time; section = .ruhig }
        tenth.bass += f.bass; tenth.loud += f.loudness; tenth.high += f.high
        tenth.flux += f.snareFlux + f.hatFlux; tenth.n += 1
        guard tenth.n >= 10 else { return }
        bassLog.append(tenth.bass / 10); loudLog.append(tenth.loud / 10); fluxLog.append(tenth.flux / 10)
        tenth = (0, 0, 0, 0, 0)
        if bassLog.count > 300 { bassLog.removeFirst(); loudLog.removeFirst(); fluxLog.removeFirst() }
        judge(now: f.time)
    }

    private func mean(_ a: [Float], last n: Int, skip: Int = 0) -> Float {
        let end = a.count - skip, start = max(0, end - n)
        return end > start ? a[start..<end].reduce(0, +) / Float(end - start) : 0
    }

    private func judge(now: Double) {
        let loud = mean(loudLog, last: 10), bass = mean(bassLog, last: 10)
        // Lautstärke im Vergleich zum bisherigen Lied, damit auch dicht gemischte Lieder Dynamik zeigen
        let longLoud = mean(loudLog, last: 300), longBass = mean(bassLog, last: 300)
        let target = min(1, max(0, 0.55 * loud + 0.35 * bass + 1.2 * (loud - longLoud) + 0.5 * (bass - longBass)))
        energy += (target > energy ? 0.35 : 0.08) * (target - energy)

        // Aufbau: Bass ist weg, oben wird es dichter
        let bassGone = longBass > 0.2 && mean(bassLog, last: 15) < longBass * 0.62
        let denser = mean(fluxLog, last: 20) > mean(fluxLog, last: 30, skip: 20) * 1.15
        let louder = mean(loudLog, last: 10) > mean(loudLog, last: 20, skip: 20) - 0.01
        if bassGone && denser && louder { build = min(1, build + 0.035) } else { build = max(0, build - (bassGone ? 0.012 : 0.12)) }

        // Drop: Bass kommt nach einer Lücke mit Wucht zurück
        let before = mean(bassLog, last: 20, skip: 2), hit = mean(bassLog, last: 2)
        if now - started > 6, now - lastDrop > 7, bassLog.count > 40,
           hit - before > 0.28, hit > longBass * 1.05, mean(loudLog, last: 2) > longLoud * 0.95 {
            lastDrop = now; build = 0; energy = max(energy, 0.92)
        }
        section = now - lastDrop < 7 && energy > 0.5 ? .drop : build > 0.3 ? .aufbau : energy < 0.36 ? .ruhig : .groove
    }

    func forceDrop(now: Double) { lastDrop = now; build = 0; energy = max(energy, 0.92) }
}
