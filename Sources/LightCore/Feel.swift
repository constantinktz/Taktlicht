import Accelerate
import Foundation
import LightModel

/// Schätzt das Gefühl der Musik und leitet daraus Farben ab.
///
/// Weg: Klangwerte (träge gemittelt) -> arousal, valence, hardness -> Nähe zu Gefühls-Ankern -> Farbtöne.
/// Alles ist stufenlos. Der Name ist nur ein Etikett mit Hysterese und steuert keine Farbe.
final class FeelTracker {
    struct Input {
        var features: FrameFeatures
        var bpm: Double, beatConfidence: Double
        var energy: Double, section: Section
        var tonic: Int, minor: Bool, keyKnown: Bool // tonic 0 = C
        var voice: VoiceReading
    }

    /// Träge gemittelte Klangwerte, alle 0...1
    struct Stats {
        var bright = 0.4      // Klanghelligkeit
        var rough = 0.3       // Verzerrung und Geräusch
        var busy = 0.3        // wie viel ständig neu dazukommt
        var bass = 0.4        // Anteil unter 150 Hz
        var sweep = 0.0       // wandernder Filter (Acid)
        var tempo = 0.4
        var beat = 0.0        // wie sicher ein gerader Takt läuft
        var energy = 0.4
        var mode = 0.0        // -1 Moll ... 1 Dur
        var longing = 0.0     // gehaltene Stimme
    }

    private(set) var current = Feeling()
    private(set) var stats = Stats()
    /// 3 Grundfarben und 1 Akzent, ändert sich nur langsam und nie sprunghaft
    private(set) var palette = Palette.all[0]

    private let n = 2048
    private let fft = vDSP_create_fftsetup(11, FFTRadix(kFFTRadix2))!
    private var window = [Float](repeating: 0, count: 2048)
    private var pending: [Float] = []
    private var lastLog: [Float] = []
    /// Mittelwerte seit dem letzten update()
    private var sum = (centroid: 0.0, flat: 0.0, flux: 0.0, bass: 0.0, n: 0.0)
    private var peakLog: [Double] = []
    private var age = 0.0
    private var nameAge = 100.0
    private var hues: [Double]?, accentSat = 0.25

    init() { vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM)) }
    deinit { vDSP_destroy_fftsetup(fft) }

    /// Neues Lied: Werte bleiben als Ausgangspunkt stehen, passen sich aber erst einmal schnell an.
    func reset() {
        age = 0; nameAge = 100
        current.name = ""
        peakLog = []; pending = []; lastLog = []
        sum = (0, 0, 0, 0, 0)
    }

    // MARK: Klanganalyse

    func feed(_ mono: UnsafeBufferPointer<Float>, sampleRate: Double) {
        pending.append(contentsOf: mono)
        let hop = n / 2
        var at = 0
        while pending.count - at >= n {
            analyse(Array(pending[at..<(at + n)]), sampleRate)
            at += hop
        }
        if at > 0 { pending.removeFirst(at) }
    }

    private func analyse(_ x: [Float], _ rate: Double) {
        guard vDSP.rootMeanSquare(x) > 0.0006 else { return }
        let w = vDSP.multiply(x, window)
        var re = [Float](repeating: 0, count: n / 2), im = re, p = re
        re.withUnsafeMutableBufferPointer { r in
            im.withUnsafeMutableBufferPointer { i in
                var s = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                w.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &s, 1, vDSP_Length(n / 2)) }
                vDSP_fft_zrip(fft, &s, 1, 11, FFTDirection(FFT_FORWARD))
                s.imagp[0] = 0
                vDSP_zvmags(&s, 1, &p, 1, vDSP_Length(n / 2))
            }
        }
        let hz = rate / Double(n)
        func bin(_ f: Double) -> Int { min(n / 2 - 1, max(1, Int(f / hz))) }
        // Schwerpunkt über Pegel statt Leistung, sonst zählt nur der Bass
        var top = 0.0, bottom = 0.0, low = 0.0, all = 0.0
        for k in 1..<bin(12000) {
            let e = Double(p[k]), m = e.squareRoot(), f = Double(k) * hz
            all += e
            if f < 150 { low += e } else { top += m * f; bottom += m }
        }
        // Flachheit der Mitten: Verzerrung füllt die Lücken zwischen den Tönen. Hi-Hats liegen darüber und zählen nicht.
        var logSum = 0.0, plain = 0.0, count = 0.0
        var bands = [Float](repeating: 0, count: 16)
        let from = bin(250), to = bin(7000), mid = bin(3000)
        for k in from..<to {
            if k < mid { let e = Double(p[k]) + 1e-9; logSum += log(e); plain += e; count += 1 }
            bands[min(15, 16 * (k - from) / (to - from))] += p[k]
        }
        let flat = exp(logSum / count) / (plain / count)
        let logs = bands.map { log(1e-6 + $0) }
        var flux = 0.0
        if lastLog.count == logs.count { for i in logs.indices { flux += Double(min(3, max(0, logs[i] - lastLog[i]))) } }
        lastLog = logs
        // Hellste Stelle zwischen 300 und 4000 Hz, verrät wandernde Filter
        var best = bin(300)
        for k in bin(300)..<bin(4000) where p[k] * Float(k) > p[best] * Float(best) { best = k }
        peakLog.append(log2(Double(best) * hz))
        if peakLog.count > 190 { peakLog.removeFirst() }

        sum.centroid += bottom > 0 ? top / bottom : 500
        sum.flat += log10(flat) // im Logarithmus, damit einzelne Snares nicht alles bestimmen
        sum.flux += flux / Double(logs.count)
        sum.bass += all > 0 ? low / all : 0
        sum.n += 1
    }

    // MARK: Gefühl

    /// Alle 100 ms
    func update(_ i: Input) {
        age += 0.1; nameAge += 0.1
        // Neues Lied: erst schnell, dann träge
        let tau = min(7, 0.5 + age * 0.45)
        func ease(_ v: inout Double, _ to: Double, _ slow: Double = 1) { v += (1 - exp(-0.1 / (tau * slow))) * (to - v) }
        func unit(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(1, max(0, (v - lo) / (hi - lo))) }

        if sum.n > 0 {
            ease(&stats.bright, unit(log2(sum.centroid / sum.n), 8.8, 12.4))
            ease(&stats.rough, unit(sum.flat / sum.n, -2.6, -0.5))
            ease(&stats.busy, unit(sum.flux / sum.n, 0.02, 0.5))
            ease(&stats.bass, unit(sum.bass / sum.n, 0.05, 0.95))
            sum = (0, 0, 0, 0, 0)
        }
        if peakLog.count > 40 {
            // Acid: die hellste Stelle gleitet ständig in kleinen Schritten statt zu springen oder zu stehen
            var steps = 0.0
            for k in 1..<peakLog.count {
                let d = abs(peakLog[k] - peakLog[k - 1])
                if d > 0.02, d < 0.6 { steps += 1 }
            }
            ease(&stats.sweep, unit(steps / Double(peakLog.count), 0.3, 0.6))
        }
        let sure = unit(i.beatConfidence, 0.15, 0.7)
        ease(&stats.beat, sure)
        ease(&stats.tempo, 0.35 * (1 - sure) + sure * unit(i.bpm, 65, 155))
        ease(&stats.energy, i.energy)
        ease(&stats.mode, i.keyKnown ? (i.minor ? -1 : 1) : 0)
        ease(&stats.longing, i.voice.presence * (0.35 + 0.65 * i.voice.sustain))

        let s = stats
        // Tempo treibt nur, wenn auch wirklich etwas schlägt. Klavier auf 136 BPM bleibt eine Ballade.
        let pulse = s.beat * s.tempo * (0.35 + 0.65 * min(1, 2 * s.busy))
        // Tonart fühlt man, wenn Harmonien Platz haben, nicht in Lärm oder reinem Schlagwerk
        let tonal = (1 - 0.8 * s.rough) * min(1, 1.25 - 0.9 * s.busy)
        current.arousal = min(1, max(0, 0.02 + 0.42 * pulse + 0.24 * s.busy + 0.16 * s.energy + 0.16 * s.bright + 0.10 * s.rough))
        current.hardness = min(1, max(0, 0.02 + 0.72 * s.rough + 0.18 * s.busy + 0.12 * pulse - 0.12 * s.longing))
        // Dur, Helligkeit und Schwung heben die Stimmung, Verzerrung und dunkler Bass drücken sie
        current.valence = min(1, max(0, 0.46 + 0.22 * s.mode * tonal + 0.22 * (s.bright - 0.4) + 0.14 * (pulse - 0.3)
                                     - 0.75 * max(0, s.rough - 0.45) - 0.22 * (s.bass - 0.5) - 0.06 * s.longing * (s.mode < 0 ? 1 : -1)))

        let near = Self.closeness(current, stats)
        label(near)
        colour(near, i)
    }

    /// Anker im Gefühlsraum mit ihren Farbtönen (HSV-Grad). Dazwischen wird stufenlos gemischt.
    struct Anchor {
        var name: String
        var a: Double, v: Double, h: Double
        var hues: [Double], accent: (hue: Double, sat: Double)
    }
    static let anchors: [Anchor] = [
        .init(name: "Euphorisch", a: 0.76, v: 0.76, h: 0.42, hues: [318, 22, 190], accent: (45, 0.28)),
        .init(name: "Treibend", a: 0.76, v: 0.55, h: 0.52, hues: [262, 312, 226], accent: (205, 0.22)),
        .init(name: "Hypnotisch", a: 0.56, v: 0.36, h: 0.30, hues: [236, 252, 222], accent: (210, 0.35)),
        .init(name: "Düster", a: 0.60, v: 0.14, h: 0.62, hues: [354, 268, 342], accent: (350, 0.45)),
        .init(name: "Aggressiv", a: 0.84, v: 0.22, h: 0.84, hues: [0, 12, 350], accent: (212, 0.08)),
        .init(name: "Melancholisch", a: 0.20, v: 0.22, h: 0.12, hues: [222, 190, 240], accent: (28, 0.70)),
        .init(name: "Sehnsüchtig", a: 0.38, v: 0.32, h: 0.16, hues: [250, 292, 218], accent: (335, 0.50)),
        .init(name: "Verträumt", a: 0.16, v: 0.62, h: 0.10, hues: [276, 200, 316], accent: (190, 0.30)),
        .init(name: "Entspannt", a: 0.34, v: 0.62, h: 0.22, hues: [14, 338, 200], accent: (40, 0.45)),
        .init(name: "Warm", a: 0.48, v: 0.72, h: 0.28, hues: [32, 346, 18], accent: (40, 0.42)),
        .init(name: "Acid", a: 0.70, v: 0.42, h: 0.50, hues: [106, 84, 132], accent: (70, 0.20)),
    ]

    /// Nähe zu jedem Anker, Summe 1
    static func closeness(_ f: Feeling, _ s: Stats) -> [Double] {
        var w = anchors.map { k -> Double in
            let d = pow(f.arousal - k.a, 2) + 1.3 * pow(f.valence - k.v, 2) + 1.1 * pow(f.hardness - k.h, 2)
            var v = exp(-d / 0.022)
            switch k.name {
            case "Acid": v = 1.6 * exp(-d / 0.08) * max(0, s.sweep - 0.35) / 0.65 * s.beat
            case "Euphorisch": v *= 1.4 - 0.8 * s.busy
            case "Sehnsüchtig": v *= 0.7 + 1.5 * s.longing
            case "Hypnotisch": v *= 0.3 + 0.9 * s.beat
            case "Treibend": v *= (0.3 + 0.9 * s.beat) * (0.5 + s.busy)
            default: break
            }
            return v + 1e-9
        }
        let total = w.reduce(0, +)
        for i in w.indices { w[i] /= total }
        return w
    }

    private func label(_ near: [Double]) {
        guard age > 2.5, let best = near.indices.max(by: { near[$0] < near[$1] }) else { return }
        let name = Self.anchors[best].name
        guard name != current.name else { return }
        let held = Self.anchors.firstIndex { $0.name == current.name }.map { near[$0] } ?? 0
        // Wechsel nur, wenn das neue Gefühl klar vorn liegt und das alte schon eine Weile galt
        if current.name.isEmpty || (near[best] > held * 1.6 + 0.08 && nameAge > (age < 9 ? 3 : 8)) {
            current.name = name; nameAge = 0
        }
    }

    // MARK: Farbe

    /// Zielfarbtöne für Nähe und Tonart
    static func targetHues(_ near: [Double], tonic: Int, minor: Bool, keyKnown: Bool) -> (hues: [Double], sat: Double) {
        var out: [Double] = [], sat = 0.0
        // Quintenzirkel: verwandte Tonarten liegen auch farblich nebeneinander
        let turn = 2 * Double.pi * Double((tonic * 7) % 12) / 12
        let shift = keyKnown ? 15 * sin(turn) + (minor ? -4 : 4) : 0
        let spread = keyKnown ? 1 + 0.30 * cos(turn) : 1
        // Schärfer als beim Namen, damit sich weit entfernte Farben nicht zu etwas Beliebigem mitteln
        let sharp = near.map { $0 * $0 * $0 }, total = sharp.reduce(0, +)
        for c in 0..<4 {
            var x = 0.0, y = 0.0
            for (k, w) in zip(anchors, sharp) {
                // Zweite und dritte Farbe als Abstand zur ersten, die Tonart weitet oder verengt ihn
                let first = k.hues[0]
                let h = c < 3 ? first + wrap(k.hues[c] - first) * spread : k.accent.hue
                x += w * cos(h * .pi / 180); y += w * sin(h * .pi / 180)
                if c == 3 { sat += w * k.accent.sat / total }
            }
            out.append(atan2(y, x) * 180 / .pi + (c < 3 ? shift : 0))
        }
        let acid = sharp[anchors.count - 1] / total
        return (out.enumerated().map { $0.offset < 3 ? avoidGreen($0.element, unless: acid) : $0.element }, sat)
    }

    /// Kürzester Weg auf dem Farbkreis, -180...180
    static func wrap(_ d: Double) -> Double { d - 360 * (d / 360).rounded() }

    /// Gelbgrün wirkt auf Lampen schnell giftig. Das gehört nur zu Acid, sonst wird es zügig übersprungen.
    static func avoidGreen(_ hue: Double, unless acid: Double) -> Double {
        let h = hue - 360 * (hue / 360).rounded(.down)
        let bent: Double
        switch h {
        case 48..<105: bent = 48 + (h - 48) * 6 / 57
        case 105..<118: bent = 54 + (h - 105) * 108 / 13
        case 118..<172: bent = 162 + (h - 118) * 10 / 54
        default: bent = h
        }
        return h + (bent - h) * (1 - min(1, acid * 1.6))
    }

    private func colour(_ near: [Double], _ i: Input) {
        let t = Self.targetHues(near, tonic: i.tonic, minor: i.minor, keyKnown: i.keyKnown)
        var h = hues ?? t.hues
        // Am Liedanfang zügig, danach höchstens 10 Grad pro Sekunde
        let limit = age < 6 ? 5.0 : 1.0, pull = age < 6 ? 0.08 : 0.03
        for c in 0..<4 {
            let d = Self.wrap(t.hues[c] - h[c])
            h[c] += min(limit, max(-limit, d * pull))
        }
        hues = h
        accentSat += 0.03 * (t.sat - accentSat)
        palette = Self.makePalette(h, accentSat: accentSat, name: current.name)
    }

    static func makePalette(_ h: [Double], accentSat: Double, name: String) -> Palette {
        Palette(name: name, colors: (0..<3).map { hsv(h[$0], $0 == 1 ? 0.94 : 1) } + [hsv(h[3], accentSat)])
    }

    static func hsv(_ hue: Double, _ s: Double) -> RGB {
        let h = (hue - 360 * (hue / 360).rounded(.down)) / 60
        func f(_ n: Double) -> Double {
            let k = (n + h).truncatingRemainder(dividingBy: 6)
            return 1 - s * max(0, min(k, 4 - k, 1))
        }
        return RGB(f(5), f(3), f(1))
    }
}
