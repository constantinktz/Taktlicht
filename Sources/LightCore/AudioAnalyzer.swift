import Accelerate
import Foundation
import LightModel

/// Werte eines Analyse-Schritts (alle 10 ms).
public struct FrameFeatures {
    public var time = 0.0
    public var loudnessDB: Float = -120, bassDB: Float = -120
    /// 0...1, relativ zum lautesten Stück der letzten Zeit
    public var loudness: Float = 0, bass: Float = 0, mid: Float = 0, high: Float = 0
    /// Anstiege pro Bereich, das Rohmaterial für Schläge
    public var flux: Float = 0, kickFlux: Float = 0, snareFlux: Float = 0, hatFlux: Float = 0
    /// Klangabdruck des Anstiegs (dB) in 8 Bereichen von Sub bis Klick, daran erkennt KickFilter einen Kick wieder
    var onsetPrint = SIMD8<Float>(repeating: 0)
    public var silent = true
}

public enum HitKind: Int, CaseIterable, Sendable { case kick, snare, hat }

public struct Hit: Equatable {
    public var kind: HitKind, time: Double, strength: Float, predicted = false
}

/// Zerlegt den Ton alle 10 ms in Frequenzbereiche und misst, wo gerade etwas neu dazukommt.
public final class AudioAnalyzer {
    public static let framesPerSecond = 100.0
    public let sampleRate: Double
    public let hop: Int
    private let n = 2048, log2n: vDSP_Length = 11
    private let fft: FFTSetup
    private var window: [Float], ring: [Float], windowed: [Float]
    private var re: [Float], im: [Float], power: [Float]
    private var pending: [Float] = []
    public private(set) var frameIndex = 0

    /// Bandgrenzen in Hz
    static let edges: [Double] = [30, 60, 90, 120, 150, 200, 260, 330, 420, 530, 670, 850, 1080, 1370,
                                  1740, 2200, 2800, 3550, 4500, 5700, 7200, 9100, 11500, 14500]
    private let bandBins: [Range<Int>]
    private var bandRef: [Float], logPrev: [[Float]], energyPrev: [[Float]]
    private var activeFrames = 0, silentFrames = 0
    private var maxLoud: Float = -60, maxBass: Float = -60, maxMid: Float = -60, maxHigh: Float = -60

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        hop = Int((sampleRate / Self.framesPerSecond).rounded())
        fft = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        ring = [Float](repeating: 0, count: n)
        windowed = ring
        re = [Float](repeating: 0, count: n / 2); im = re; power = re
        let binHz = sampleRate / Double(n)
        var bins: [Range<Int>] = []
        for i in 0..<(Self.edges.count - 1) {
            let lo = max(1, Int((Self.edges[i] / binHz).rounded(.up)))
            let hi = min(n / 2 - 1, Int((Self.edges[i + 1] / binHz).rounded(.up)))
            // Bei niedriger Samplerate gibt es die obersten Bereiche gar nicht, sie bleiben still
            bins.append(lo < n / 2 ? lo..<max(lo + 1, hi) : 0..<0)
        }
        bandBins = bins
        bandRef = [Float](repeating: 1e-7, count: bins.count)
        logPrev = [[Float]](repeating: [Float](repeating: 0, count: bins.count), count: 2)
        energyPrev = logPrev
    }

    deinit { vDSP_destroy_fftsetup(fft) }

    /// Zeitpunkt (s) des neuesten verarbeiteten Samples
    public var time: Double { Double(frameIndex * hop) / sampleRate }
    /// Alles, was angekommen ist, auch der noch nicht ausgewertete Rest
    public var received: Double { time + Double(pending.count) / sampleRate }

    public func process(_ mono: UnsafeBufferPointer<Float>, emit: (FrameFeatures) -> Void) {
        pending.append(contentsOf: mono)
        var offset = 0
        while pending.count - offset >= hop {
            ring.removeFirst(hop)
            ring.append(contentsOf: pending[offset..<(offset + hop)])
            offset += hop
            frameIndex += 1
            emit(analyseFrame())
        }
        if offset > 0 { pending.removeFirst(offset) }
    }

    private func analyseFrame() -> FrameFeatures {
        var f = FrameFeatures()
        f.time = time
        var rms: Float = 0
        ring.withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress! + (n - 2 * hop), 1, &rms, vDSP_Length(2 * hop)) }
        f.loudnessDB = 20 * log10(max(rms, 1e-6))
        silentFrames = f.loudnessDB < -62 ? silentFrames + 1 : 0
        f.silent = silentFrames > 60 || frameIndex < 3
        activeFrames = f.silent ? 0 : activeFrames + 1

        vDSP_vmul(ring, 1, window, 1, &windowed, 1, vDSP_Length(n))
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBytes {
                    vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(n / 2))
                }
                vDSP_fft_zrip(fft, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                split.imagp[0] = 0
                vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(n / 2))
            }
        }
        let scale = 1 / Float(n * n)
        for i in power.indices { power[i] *= scale }

        let count = bandBins.count
        var energy = [Float](repeating: 0, count: count)
        for (b, bins) in bandBins.enumerated() {
            var sum: Float = 0
            for k in bins { sum += power[k] }
            energy[b] = sum / Float(max(1, bins.count))
        }
        // Langsame Bezugsgröße je Band. Nach Stille erst schnell, dann träge.
        let tau = min(10, max(0.4, Double(activeFrames) / Self.framesPerSecond * 0.5))
        let alpha = Float(1 - exp(-1 / (tau * Self.framesPerSecond)))
        let strongest = bandRef.max() ?? 1e-9
        var logE = [Float](repeating: 0, count: count)
        for b in 0..<count {
            if !f.silent { bandRef[b] += alpha * (energy[b] - bandRef[b]) }
            logE[b] = log(1 + 8 * energy[b] / max(bandRef[b], strongest * 2e-5, 1e-11))
        }
        let old = logPrev[0]
        var flux = [Float](repeating: 0, count: count)
        for b in 0..<count {
            var ref = old[b]
            if b > 5 { // Vibrato und gleitende Töne nicht als Anschlag zählen
                ref = max(ref, old[b - 1])
                if b + 1 < count { ref = max(ref, old[b + 1]) }
            }
            flux[b] = max(0, logE[b] - ref)
        }
        logPrev = [logPrev[1], logE]
        // Wo sitzt das neu dazugekommene Rauschen? Snare und Clap: 1 bis 3,5 kHz. Hi-Hat: weit darüber.
        func rise(_ r: Range<Int>) -> Float { r.reduce(0) { $0 + max(0, energy[$1] - energyPrev[0][$1]) } / Float(r.count) }
        let crack = rise(14..<17), sizzle = rise(20..<23)
        let noiseShare = crack / max(1e-14, crack + 0.5 * sizzle)
        let snareLike = min(1, max(0, (noiseShare - 0.35) / 0.3))
        // Was in den letzten 20 ms neu dazukam, in dB und in 8 Bereichen: 4 im Bass, dann Körper bis Klick
        let quietest = max(1e-12, strongest * 1e-4)
        func riseDB(_ r: Range<Int>) -> Float { 10 * log10(rise(r) + quietest) }
        f.onsetPrint = SIMD8(riseDB(0..<1), riseDB(1..<2), riseDB(2..<3), riseDB(3..<4),
                             riseDB(4..<7), riseDB(7..<11), riseDB(11..<15), riseDB(15..<19))
        energyPrev = [energyPrev[1], energy]

        func mean(_ r: Range<Int>) -> Float { r.reduce(0) { $0 + flux[$1] } / Float(r.count) }
        if !f.silent {
            f.kickFlux = mean(0..<4)
            // Snare hat Körper und breites Rauschen zugleich, Akkorde reichen nicht so hoch. Hi-Hats fehlt der Körper, Kicks das Rauschen.
            f.snareFlux = snareLike * (mean(5..<9) * min(mean(12..<14), mean(14..<17))).squareRoot()
            f.hatFlux = mean(20..<23)
            f.flux = 0.5 * f.kickFlux + 0.35 * f.snareFlux + 0.05 * f.hatFlux + 0.1 * mean(8..<13)
        }
        let binHz = sampleRate / Double(n)
        func db(_ lo: Double, _ hi: Double) -> Float {
            var s: Float = 0
            let from = max(1, Int(lo / binHz))
            for k in from..<max(from, min(n / 2, Int(hi / binHz))) { s += power[k] }
            return 10 * log10(max(1e-12, s))
        }
        f.bassDB = db(35, 150)
        let midDB = db(350, 3000), highDB = db(6000, 15000)
        // Bezug sinkt langsam, damit leise Strophen leise bleiben
        let fall = 0.12 / Float(Self.framesPerSecond)
        maxLoud = max(maxLoud - fall, f.loudnessDB, -50)
        maxBass = max(maxBass - fall, f.bassDB, maxLoud - 30)
        maxMid = max(maxMid - fall, midDB, maxLoud - 30)
        maxHigh = max(maxHigh - fall, highDB, maxLoud - 45)
        func level(_ v: Float, _ top: Float, _ range: Float) -> Float { min(1, max(0, (v - top + range) / range)) }
        f.loudness = level(f.loudnessDB, maxLoud, 26)
        f.bass = level(f.bassDB, maxBass, 24)
        f.mid = level(midDB, maxMid, 26)
        f.high = level(highDB, maxHigh, 26)
        return f
    }
}

/// Findet in einer Anstiegskurve die echten Anschläge.
struct OnsetPicker {
    let minGap: Int, sensitivity: Float, floor: Float, share: Float
    private var history = [Float](repeating: 0, count: 100)
    private var pos = 0, a: Float = 0, b: Float = 0, peakRef: Float = 0.2, since = 1000

    /// `share`: so stark muss ein Schlag im Vergleich zu den stärksten letzten sein
    init(minGap: Int, sensitivity: Float, floor: Float, share: Float = 0.3) {
        self.share = share
        self.minGap = minGap; self.sensitivity = sensitivity; self.floor = floor
    }

    /// Der letzte Treffer war doch keiner und soll den nächsten nicht sperren.
    mutating func forgive() { since = 1000 }

    /// Liefert die Stärke, wenn der vorige Schritt ein Anschlag war.
    mutating func push(_ v: Float) -> Float? {
        defer { a = b; b = v; history[pos] = v; pos = (pos + 1) % history.count }
        since += 1
        peakRef = max(peakRef * 0.9985, b, floor * 2)
        let mean = vDSP.mean(history)
        let dev = max(0, vDSP.meanSquare(history) - mean * mean).squareRoot()
        guard b >= v, b > a, b > floor, b > mean + sensitivity * dev, since >= minGap else { return nil }
        let strength = min(1, b / peakRef)
        guard strength > share else { return nil }
        since = 0
        return strength
    }
}
