import Accelerate
import AVFoundation
import Foundation
import LightModel
import QuartzCore
import SoundAnalysis

/// Hört die Stimme aus der Musik heraus.
/// Ob jemand singt, entscheidet Apples Klangerkennung (träge, aber verlässlich).
/// Wie die Stimme verläuft, kommt aus eigener Analyse alle 10 ms.
final class VoiceTracker {
    private(set) var current = VoiceReading()

    private let rate: Double, hop: Int
    private let detector: VoiceDetector
    private var pending: [Float] = []
    private var frame = 0

    // Spektrum
    private let n = 2048
    private let fft: FFTSetup
    private var ring: [Float], window: [Float]
    private let lowBin: Int, bins: Int
    private var past: [[Float]] = []        // Beträge der letzten Schritte
    private var background: [Float]         // stehende Klänge wie Flächen und Synths
    private var rest: [Float]               // was die Musik ohne Stimme je Frequenz übrig lässt
    private var top: Float = -70            // lauteste Stimme der letzten Zeit in dB
    private var idle: Float = -70           // Rest, der auch ohne Stimme übrig bleibt
    private var fast = 0.0

    // Tonhöhe
    private let pitch: MelodyFinder
    private var range = VoiceRange()
    /// Grundton in Hz, 0 = gerade unklar (nur zum Prüfen)
    private(set) var hertz = 0.0
    private var lastPitch: Double?, unvoiced = 1.0
    private var held = 0.0, anchor = 0.0
    private var gap = 1.0
    private var known = 0.0                 // 0...1: dieses Lied hat sicher Gesang
    private var moving = 0.0                // nur für die Ersatz-Erkennung

    init(sampleRate: Double) {
        rate = sampleRate
        hop = Int((sampleRate / 100).rounded())
        detector = VoiceDetector(sampleRate: sampleRate)
        pitch = MelodyFinder(sampleRate: sampleRate)
        fft = vDSP_create_fftsetup(11, FFTRadix(kFFTRadix2))!
        ring = [Float](repeating: 0, count: n)
        window = ring
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        lowBin = Int(180 * Double(n) / sampleRate)
        bins = min(n / 2, Int(4000 * Double(n) / sampleRate)) - lowBin
        background = [Float](repeating: 0, count: bins)
        rest = background
    }

    deinit { vDSP_destroy_fftsetup(fft) }

    func reset() {
        current = VoiceReading()
        past = []; top = -70; idle = -70; fast = 0; gap = 1; held = 0; lastPitch = nil; unvoiced = 1; range = VoiceRange(); moving = 0; hertz = 0; known = 0
        pitch.reset()
        background = [Float](repeating: 0, count: bins)
        rest = background
        detector.reset()
    }

    /// Neue Mono-Samples, meist 10 bis 20 ms
    func feed(_ mono: UnsafeBufferPointer<Float>) {
        detector.feed(mono)
        pending.append(contentsOf: mono)
        var offset = 0
        while pending.count - offset >= hop {
            let part = pending[offset..<(offset + hop)]
            ring.removeFirst(hop)
            ring.append(contentsOf: part)
            pitch.feed(part)
            offset += hop
            frame += 1
            step()
        }
        if offset > 0 { pending.removeFirst(offset) }
    }

    private func step() {
        let dt = 0.01
        func smooth(_ v: inout Double, _ to: Double, _ tau: Double) { v += (1 - exp(-dt / tau)) * (to - v) }

        // 1. Ist jemand da?
        // Der lange Blick (1,5 s) ist sicher, der kurze (0,5 s) schnell. Bei einem fremden Lied muss der kurze
        // sehr deutlich sein. Hat das Lied schon Stimme gezeigt, reicht ihm weniger, dann sitzen Einsätze und Rufe.
        let sure = detector.confidence ?? min(0.6, moving * 1.5), hint = detector.hint
        if sure > 0.35 { known = min(1, known + dt / 1.5) } else { known *= exp(-dt / 120) }
        let need = 0.62 - 0.17 * known
        let early = min(0.55 + 0.45 * known, max(0, (hint - need) / 0.2))
        let before = current.presence
        var there = max(min(1, max(0, (sure - 0.12) / 0.33)), early)
        // Der lange Blick hängt nach dem letzten Wort noch nach, der kurze weiß es schon
        let over = known > 0.3 && hint < 0.3 && sure < 0.75
        if over { there *= max(0, (hint - 0.1) / 0.2) }
        smooth(&current.presence, there, there > current.presence ? 0.05 : over ? 0.3 : 0.9)

        // 2. Verlauf: was klingt, aber weder Trommel noch stehende Fläche ist
        let mag = spectrum()
        past.append(mag)
        if past.count > 4 { past.removeFirst() }
        var voice: Float = 0
        if past.count == 4 {
            let old = past[0], mid = past[2]
            // Örtlicher Rauschteppich über 13 Linien
            var sum: Float = 0
            for k in 0..<min(7, bins) { sum += mag[k] }
            var count: Float = Float(min(7, bins))
            let alone = current.presence < 0.08 // niemand singt: Zeit zum Lernen
            let calm = Float(1 - exp(-dt / (current.presence > 0.4 ? 5 : 0.8))), quick = Float(1 - exp(-dt / 0.15))
            for k in 0..<bins {
                // Trommeln sind breitbandig und kurz: beides fällt hier heraus
                let steady = min(mag[k], old[k] * 1.6, mid[k] * 1.6)
                let tone = max(0, steady - 1.7 * sum / count)
                background[k] += (tone > background[k] ? calm : quick) * (tone - background[k])
                let v = max(0, tone - 1.3 * background[k])
                if alone { rest[k] += (v > rest[k] ? 0.02 : 0.004) * (v - rest[k]) }
                let clean = max(0, v - 1.6 * rest[k])
                voice += clean * clean
                if k + 7 < bins { sum += mag[k + 7]; count += 1 }
                if k - 6 >= 0 { sum -= mag[k - 6]; count -= 1 }
            }
        }
        let db = 10 * log10(max(voice, 1e-10))
        if current.presence > 0.3 {
            top = max(top - 0.004, db)
        } else if current.presence < 0.08 {
            // Solange niemand singt, lernen, was Trommeln und Synths hier übrig lassen
            idle += (db > idle ? 0.03 : 0.01) * (db - idle)
            top = max(top - 0.02, -70)
        }
        let bottom = max(top - 24, min(idle + 1, top - 9), -72)
        let open = Double(min(1, max(0, (db - bottom) / max(6, top - 1.5 - bottom))))
        smooth(&fast, open, open > fast ? 0.012 : 0.06)
        current.level = fast * min(1, current.presence * 1.25)

        // 3. Tonhöhe, alle 20 ms
        if frame % 2 == 0 { followPitch(dt: 0.02) }
        // Zwischen Silben den letzten Ton halten, erst nach langer Pause zur Mitte
        if unvoiced > 2.5 { smooth(&current.pitch, 0.5, 1) }

        // 4. Gehalten oder schnelle Silben
        let singing = current.level > 0.15
        let target = singing ? min(1, max(0, (held - 0.16) / 0.3)) : 0
        smooth(&current.sustain, target, target > current.sustain ? 0.08 : 0.12)

        // 5. Neue Zeile nach einer Atempause
        smooth(&current.phrase, 0, 0.6)
        if current.level < 0.14 { gap += dt } else if current.level > 0.3 {
            if gap > 0.4 { current.phrase = 1 }
            gap = 0
        }
        // Kurzer Ruf: Bis er sicher erkannt ist, ist er oft schon vorbei. Dann wenigstens als Aufleuchten zeigen.
        if early > 0.5, before < 0.3, gap > 0.4 { current.phrase = 1; gap = 0 }
    }

    private func followPitch(dt: Double) {
        let m = pitch.find(learn: current.presence < 0.08, range: range)
        guard m.clear > 0.22, fast > 0.12 else {
            hertz = 0
            unvoiced += dt; held = max(0, held - 2 * dt); moving = max(0, moving - 0.15 * dt)
            return
        }
        let p = m.pitch, jump = abs(p - (lastPitch ?? p))
        hertz = pow(2, p)
        // Echte Stimmen gleiten, Synths springen von Ton zu Ton und stehen dann still
        moving += dt * ((jump > 0.004 && jump < 0.08 ? 0.7 : 0) - moving)
        if abs(p - anchor) < 0.09 { held += dt; anchor += 0.1 * (p - anchor) } else { held = 0; anchor = p }
        lastPitch = p; unvoiced = 0
        // Der Umfang gehört der Stimme. Ohne Gesang bleibt der Wert stehen.
        guard current.presence > 0.25 else { return }
        if m.clear > 0.35 { range.add(p, dt: dt) }
        current.pitch += (1 - exp(-dt / 0.03)) * (range.place(p) - current.pitch)
    }

    private func spectrum() -> [Float] {
        let x = vDSP.multiply(ring, window)
        var re = [Float](repeating: 0, count: n / 2), im = re
        var out = [Float](repeating: 0, count: bins)
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                x.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(n / 2)) }
                vDSP_fft_zrip(fft, &split, 1, 11, FFTDirection(FFT_FORWARD))
                var part = DSPSplitComplex(realp: rp.baseAddress! + lowBin, imagp: ip.baseAddress! + lowBin)
                vDSP_zvabs(&part, 1, &out, 1, vDSP_Length(bins))
            }
        }
        return vDSP.multiply(1 / Float(n), out)
    }
}

/// Folgt der Gesangsmelodie von 100 bis 1150 Hz, auch unter vollem Beat.
/// Jeder mögliche Grundton sammelt die Stärke seiner Obertöne ein. Ein Pfad, der nur gleiten darf,
/// hält die Melodie fest und verhindert Oktavsprünge.
private final class MelodyFinder {
    /// Auflösung: 20 Cent
    private static let perOctave = 60
    private static let lowest = 95.0
    private let n = 4096, fft: FFTSetup
    private var ring: [Float], window: [Float]
    private let notes: Int, columns: Int
    private let place: [(bin: Int, part: Float)]     // Tonleiter -> Spektrum
    private let partials: [(offset: Int, weight: Float)]
    private let halfBin: Int
    private let tilt: [Float]                        // unten wohnen Bass und Kick, nicht die Stimme
    private var bed: [Float]                         // stehende Klänge je Ton
    private var path: [Float]
    private var smoothed: Float = 0

    init(sampleRate: Double) {
        fft = vDSP_create_fftsetup(12, FFTRadix(kFFTRadix2))!
        ring = [Float](repeating: 0, count: n)
        window = ring
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        let per = Double(Self.perOctave)
        notes = Int(log2(1150 / Self.lowest) * per)
        columns = Int(log2(5200 / Self.lowest) * per)
        place = (0..<columns).map { c in
            let x = Self.lowest * pow(2, Double(c) / per) * 4096 / sampleRate
            return (Int(x), Float(x - Double(Int(x))))
        }
        partials = (1...9).map { (Int((log2(Double($0)) * per).rounded()), Float(pow(0.83, Double($0 - 1)))) }
        halfBin = Int((log2(1.5) * per).rounded())
        tilt = (0..<columns).map { c in let hz = Self.lowest * pow(2, Double(c) / per); return Float(min(1, max(0.25, (hz - 90) / 130))) }
        bed = [Float](repeating: 0, count: columns)
        path = [Float](repeating: 0, count: notes)
    }
    deinit { vDSP_destroy_fftsetup(fft) }

    func reset() {
        ring = [Float](repeating: 0, count: n); bed = [Float](repeating: 0, count: columns); path = [Float](repeating: 0, count: notes)
        smoothed = 0
    }

    func feed(_ s: ArraySlice<Float>) { ring.removeFirst(s.count); ring.append(contentsOf: s) }

    /// Grundton als log2(Hz) und wie deutlich er heraussticht (0...1). `learn`: gerade singt niemand.
    func find(learn: Bool, range: VoiceRange) -> (pitch: Double, clear: Double) {
        let mag = spectrum()
        // Auf die Tonleiter bringen und den örtlichen Teppich (Trommeln, Rauschen) abziehen
        var tone = [Float](repeating: 0, count: columns)
        for c in 0..<columns { let p = place[c]; if p.bin + 1 < mag.count { tone[c] = mag[p.bin] * (1 - p.part) + mag[p.bin + 1] * p.part } }
        var sums = [Float](repeating: 0, count: columns + 1)
        for c in 0..<columns { sums[c + 1] = sums[c] + tone[c] }
        let reach = 20 // +-4 Halbtöne
        for c in 0..<columns {
            let a = max(0, c - reach), b = min(columns, c + reach + 1)
            let carpet = (sums[b] - sums[a]) / Float(b - a)
            let v = max(0, tone[c] - 1.25 * carpet)
            let steady = v > bed[c] ? (learn ? Float(0.03) : 0.004) : 0.03
            let clean = max(0, v - 0.9 * bed[c])
            bed[c] += steady * (v - bed[c])
            tone[c] = clean.squareRoot() * tilt[c] // Wurzel: starke Einzeltöne nicht alles bestimmen lassen
        }
        var top: Float = 0
        var strength = [Float](repeating: 0, count: notes)
        for k in 0..<notes {
            let fit = Float(0.55 + 0.45 * range.fits(log2(Self.lowest) + Double(k) / Double(Self.perOctave)))
            var sum: Float = 0
            for h in partials where k + h.offset < columns { sum += h.weight * tone[k + h.offset] }
            // Liegt zwischen den Teiltönen auch viel, ist es die falsche Oktave (eine zu tief)
            if k + halfBin < columns { sum -= 0.35 * tone[k + halfBin] }
            strength[k] = max(0, sum) * fit
            top = max(top, strength[k])
        }
        guard top > 1e-6 else { for k in path.indices { path[k] *= 0.9 }; return (0, 0) }
        let mean = vDSP.mean(strength)
        smoothed += 0.02 * (top - smoothed)
        let loud = min(1, top / max(smoothed, 1e-6))
        // Pfad: höchstens 5 Stufen (1 Halbton) je 20 ms gleiten, große Sprünge kosten
        let best = path.max() ?? 0
        var next = [Float](repeating: 0, count: notes)
        for k in 0..<notes {
            var from = best - 0.9
            for d in -5...5 where k + d >= 0 && k + d < notes { from = max(from, path[k + d] - 0.035 * Float(abs(d))) }
            next[k] = 0.86 * from + loud * strength[k] / top
        }
        path = next
        guard let peak = next.max(), let i = next.firstIndex(of: peak) else { return (0, 0) }
        // Fein auf den nächsten echten Gipfel rücken
        var m = i
        for k in max(0, i - 3)...min(notes - 1, i + 3) where strength[k] > strength[m] { m = k }
        var at = Double(m)
        if m > 0, m < notes - 1 {
            let l = strength[m - 1], r = strength[m + 1], den = l - 2 * strength[m] + r
            if den < -1e-9 { at += Double(0.5 * (l - r) / den) }
        }
        let clear = Double(min(1, max(0, (strength[m] / max(mean, 1e-9) - 1.6) / 2.4)))
        return (log2(Self.lowest) + at / Double(Self.perOctave), clear * Double(strength[m] / top))
    }

    private func spectrum() -> [Float] {
        let x = vDSP.multiply(ring, window)
        var re = [Float](repeating: 0, count: n / 2), im = re, out = re
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                x.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(n / 2)) }
                vDSP_fft_zrip(fft, &split, 1, 12, FFTDirection(FFT_FORWARD))
                vDSP_zvabs(&split, 1, &out, 1, vDSP_Length(n / 2))
            }
        }
        return vDSP.multiply(1 / Float(n), out)
    }
}

/// Lernt, wie tief und hoch diese Stimme singt, und legt jeden Ton zwischen 0 und 1.
private struct VoiceRange {
    private var counts = [Double](repeating: 0, count: 80) // Halbe Halbtöne ab 90 Hz
    private var total = 0.0, low = 0.0, high = 0.0
    private static let base = log2(90.0)

    /// Wie gut ein Ton zu dieser Stimme passt: im Umfang 1, eine halbe Oktave daneben 0
    func fits(_ p: Double) -> Double { total < 3 ? 1 : max(0, 1 - max(0, max(low - 0.25 - p, p - high - 0.6)) / 0.4) }

    mutating func add(_ p: Double, dt: Double) {
        let fade = exp(-dt / 45)
        for i in counts.indices { counts[i] *= fade }
        total = total * fade + dt
        counts[min(counts.count - 1, max(0, Int((p - Self.base) * 24)))] += dt
        func quantile(_ q: Double) -> Double {
            var sum = 0.0
            for (i, c) in counts.enumerated() { sum += c; if sum >= q * total { return Self.base + (Double(i) + 0.5) / 24 } }
            return p
        }
        let wantLow = quantile(0.1), wantHigh = quantile(0.9)
        // Am Anfang ist wenig bekannt: eine knappe Oktave um das Gehörte annehmen
        let least = max(0.42, 0.8 - 0.035 * total), extra = max(0, least - (wantHigh - wantLow)) / 2
        let speed = total <= dt * 1.5 ? 1 : 1 - exp(-dt / 0.8)
        low += speed * (wantLow - extra - low); high += speed * (wantHigh + extra - high)
    }
    func place(_ p: Double) -> Double { total > 0 ? min(1, max(0, (p - low) / max(0.3, high - low))) : 0.5 }
}

/// Fragt Apples Klangerkennung, ob gerade gesungen, gerappt oder gesprochen wird.
private final class VoiceDetector: NSObject, SNResultsObserving {
    private static let weights: [String: Double] = [
        "singing": 1, "rapping": 1, "speech": 1, "choir_singing": 1, "yodeling": 1, "humming": 0.9, "shout": 0.8, "whispering": 0.7,
    ]
    private let queue = DispatchQueue(label: "taktlicht.voice", qos: .userInitiated)
    private let lock = NSLock()
    private let format: AVAudioFormat?
    private var value = 0.0, glimpse = 0.0, broken = false
    // Nur auf queue
    private var analyzer: SNAudioStreamAnalyzer?
    private var position: AVAudioFramePosition = 0
    // Nur im Aufrufer
    private var block: [Float] = []
    private let blockSize: Int
    private let rate: Double
    private var started: Double?, fed = 0.0

    init(sampleRate: Double) {
        rate = sampleRate
        blockSize = Int(sampleRate / 10)
        format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)
        super.init()
        queue.async { [weak self] in self?.build() }
    }

    /// nil, wenn die Klangerkennung nicht läuft
    var confidence: Double? { lock.withLock { broken ? nil : value } }
    /// Dasselbe aus nur 0,5 s, schneller, aber unzuverlässiger
    var hint: Double { lock.withLock { broken ? 0 : glimpse } }

    func reset() {
        lock.withLock { value = 0; glimpse = 0 }
        block = []; started = nil; fed = 0
        queue.async { [weak self] in self?.build() }
    }

    func feed(_ mono: UnsafeBufferPointer<Float>) {
        block.append(contentsOf: mono)
        fed += Double(mono.count) / rate
        guard block.count >= blockSize, let format else { return }
        let now = CACurrentMediaTime()
        if started == nil { started = now - fed }
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block.count)) else { return }
        pcm.frameLength = pcm.frameCapacity
        block.withUnsafeBufferPointer { pcm.floatChannelData![0].update(from: $0.baseAddress!, count: $0.count) }
        let count = block.count
        block.removeAll(keepingCapacity: true)
        let work = { [weak self] in
            guard let self, let a = self.analyzer else { return }
            a.analyze(pcm, atAudioFramePosition: self.position)
            self.position += AVAudioFramePosition(count)
        }
        // Dateien laufen schneller als live durch. Dann warten, sonst käme die Erkennung zu spät.
        if fed > 1, fed > 3 * (now - started!) { queue.sync(execute: work) } else { queue.async(execute: work) }
    }

    private func build() {
        analyzer = nil; position = 0
        guard let format else { fail(); return }
        do {
            let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
            // 1,5 s trennen Gesang und Synths im Test sauber, kürzere Fenster schwanken deutlich mehr
            request.windowDuration = CMTime(seconds: 1.5, preferredTimescale: 48000)
            request.overlapFactor = 0.88
            // Dazu ein kurzer Blick, der Einsätze und Rufe schon nach einer Viertelsekunde sieht
            let quick = try SNClassifySoundRequest(classifierIdentifier: .version1)
            quick.windowDuration = CMTime(seconds: 0.5, preferredTimescale: 48000)
            quick.overlapFactor = 0.8
            let a = SNAudioStreamAnalyzer(format: format)
            try a.add(request, withObserver: self)
            try a.add(quick, withObserver: self)
            analyzer = a
            lock.withLock { broken = false }
        } catch { fail() }
    }

    private func fail() { lock.withLock { broken = true } }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let r = result as? SNClassificationResult else { return }
        var none = 1.0 // Chance, dass keine der Stimmarten da ist
        for (name, w) in Self.weights { none *= 1 - w * (r.classification(forIdentifier: name)?.confidence ?? 0) }
        let short = (request as? SNClassifySoundRequest)?.windowDuration.seconds ?? 1.5 < 1
        lock.withLock { if short { glimpse = 1 - none } else { value = 1 - none } }
    }
    func request(_ request: SNRequest, didFailWithError error: Error) { fail() }
}
