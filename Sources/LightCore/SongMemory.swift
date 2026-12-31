import Accelerate
import Foundation
import LightModel

/// Merkt sich Gehörtes als Fingerabdruck und Lichtverlauf und erkennt es beim nächsten Mal am Klang wieder.
/// Alles bleibt auf dem Mac, es wird kein Ton gespeichert.
///
/// Alles Gehörte liegt hintereinander auf einem Band. Aus Paaren von Spektralspitzen entstehen Hashes mit Bandzeit.
/// Treffen viele Hashes mit demselben Versatz (Bandzeit minus Musikzeit) zusammen, ist die Stelle bekannt.
/// Wiederholt sich etwas im Kreis, gibt es mehrere gleich gute Versätze. Dann gilt die Stelle als unklar.
final class SongMemory {
    /// Alle 100 ms
    struct Moment { var energy: Float = 0, bass: Float = 0, voice: Float = 0, section = Section.stille }

    // Bandzeit in Schritten von 5 ms
    private static let unit = 0.005
    private static let hop = 240, size = 1024, rate = 12000.0
    private static let lowBin = 13, bins = 414          // 150 Hz bis 5 kHz, ohne Kick-Grundton
    private static let reachT = 8, reachF = 16           // Umkreis, in dem eine Spitze die höchste sein muss
    private static let buckets = 1 << 20
    /// Knapp über dem Wert für völlige Stille (Logarithmus von 1e-9). Dort sind alle Frequenzen gleich und jede sähe wie eine Spitze aus.
    private static let nothing: Float = -20.7
    /// Obergrenzen, für Tests kleiner einstellbar. `piece` und `longest` in Schritten von 5 ms.
    struct Limits {
        var entries = 9_000_000, hours = 60.0 // rund 26 Stunden dichte Musik, 80 MB auf der Platte, 125 MB im Speicher
        var piece: UInt32 = 540_000           // ab hier beginnt bei der nächsten Stille ein neues Stück Band
        var longest: UInt32 = 1_440_000       // zwei Stunden ohne jede Stille: dann auch mitten in der Musik
    }
    private let limits: Limits
    private static let sections: [Section] = [.stille, .ruhig, .groove, .aufbau, .drop]

    /// true, solange die laufende Stelle sicher wiedererkannt ist
    private(set) var knows = false

    // MARK: Band
    private var times: [UInt32] = [], hashes: [UInt32] = [], links: [Int32] = []
    private var heads = [Int32](repeating: -1, count: buckets)
    private var moments: [UInt32] = []
    private struct Drop { var tape: Double, trust: Int, seen = -100.0 }
    private var drops: [Drop] = []                        // nach Bandzeit sortiert
    private var starts: [UInt32] = []                     // Anfänge zusammenhängender Aufnahmen
    private struct Chunk { var url: URL?, base: UInt32, end: UInt32, dirty = false, bytes = 0 }
    private var chunks: [Chunk] = []                      // der letzte ist der laufende
    private let folder: URL?
    /// Schreiben und Löschen laufen hier, damit eine träge Platte nie das Licht anhält. Nicht privat, damit Tests sie bremsen können.
    let disk = DispatchQueue(label: "taktlicht.memory", qos: .utility)
    /// Was sich nicht schreiben ließ, kommt beim nächsten Mal wieder dran
    private final class Failures: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: Set<URL> = []
        func add(_ u: URL) { lock.withLock { _ = urls.insert(u) } }
        func take() -> Set<URL> { lock.withLock { defer { urls = [] }; return urls } }
    }
    private let failures = Failures()

    // MARK: Aufnahme
    private var recording: Double?                        // Bandzeit minus Musikzeit in Schritten
    private var songStart: UInt32 = 0                     // Band ab hier gehört zum laufenden Stück
    private var quiet = false

    // MARK: Suche
    private struct Candidate {
        var offset: Double, score = 0.0, own = false, since = 0.0, spot = 0
        var hits = [UInt8](repeating: 0, count: SongMemory.log)
    }
    private static let log = 2048
    private var asked = 0                                 // Zahl der Hashes bisher
    private var askedTime = [Double](repeating: -1e9, count: log), askedHash = [UInt32](repeating: 0, count: log)
    private var candidates: [Candidate] = []
    private var lock: (offset: Double, since: Double, own: Bool, filed: Bool)?
    private var ghost: Double?                            // zuletzt verlorener Versatz, darf schnell zurückkommen
    private var checked = 0.0, clear = false
    private static let table = 1 << 22             // je Fach 20 ms Versatz, reicht für 23 Stunden ohne Überlappung
    private var counts = [UInt16](repeating: 0, count: table)
    private var votes: [(slot: UInt32, time: Int32)] = [], voteHead = 0
    private var cool: [Int: Double] = [:]

    // MARK: Klang
    private let fft = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2))!
    private var window = [Float](repeating: 0, count: size)
    private var input: [Float] = [], inputStart = 0       // Eingang ab Sample inputStart
    private var fed = 0, sampleRate = 0.0, base = 0.0, lastChunk = 0
    private var made = 0, low: [Float] = []               // heruntergerechnet, die letzten Samples
    private var kernel: [Float] = []
    private static let taps = 48, phases = 64
    private var rows: [[Float]] = [], wide: [[Float]] = [], frame = 0
    private var peaks: [(frame: Int, bin: Int, time: Double)] = []
    private var loudest: Float = -20

    init(folder: URL?, limits: Limits = Limits()) {
        self.folder = folder; self.limits = limits
        vDSP_hann_window(&window, vDSP_Length(Self.size), Int32(vDSP_HANN_NORM))
        if folder != nil { load() }
        chunks.append(Chunk(url: nil, base: nextBase(), end: nextBase()))
        songStart = chunks.last!.base
    }

    deinit { save(); vDSP_destroy_fftsetup(fft) }

    /// Musikzeit (s) des neuesten Samples
    private var now: Double { base + (sampleRate > 0 ? Double(fed) / sampleRate : 0) }
    /// Zahl der gemerkten Fingerabdrücke, zum Prüfen
    var entries: Int { times.count }
    private var tapeEnd: UInt32 { chunks.last?.end ?? 0 }

    // MARK: Hören

    func feed(_ mono: UnsafeBufferPointer<Float>, sampleRate rate: Double) {
        guard mono.count > 0 else { return }
        if rate != sampleRate { base = now; sampleRate = rate; restartSound() }
        fed += mono.count; lastChunk = mono.count
        if quiet {
            var peak: Float = 0
            vDSP_maxmgv(mono.baseAddress!, 1, &peak, vDSP_Length(mono.count))
            guard peak > 0.0008 else { return }
            quiet = false
            restartSound()
            inputStart = fed - mono.count
            made = Int((Double(inputStart) / rate * Self.rate).rounded(.up)); frame = made / Self.hop
            made = frame * Self.hop
        }
        input.append(contentsOf: mono)
        resample()
        while low.count >= Self.size + Self.hop {
            low.removeFirst(Self.hop)
            analyse()
        }
    }

    private func restartSound() {
        input = [Float](repeating: 0, count: 0); inputStart = fed
        made = Int(Double(fed) / max(sampleRate, 1) * Self.rate) / Self.hop * Self.hop
        frame = made / Self.hop
        low = [Float](repeating: 0, count: Self.size)
        rows = []; wide = []; peaks = []; loudest = -20
        // Tiefpass bei 5,2 kHz, für 64 Zwischenlagen vorberechnet
        let cut = 2 * 5200 / max(sampleRate, 1), half = Double(Self.taps / 2)
        kernel = [Float](repeating: 0, count: Self.taps * (Self.phases + 1))
        for p in 0...Self.phases {
            for k in 0..<Self.taps {
                let x = Double(k) - half + 1 - Double(p) / Double(Self.phases)
                let sinc = abs(x) < 1e-9 ? 1 : sin(.pi * cut * x) / (.pi * cut * x)
                let w = abs(x) >= half ? 0 : 0.5 + 0.5 * cos(.pi * x / half)
                kernel[p * Self.taps + k] = Float(cut * sinc * w)
            }
        }
    }

    private func resample() {
        let step = sampleRate / Self.rate, half = Self.taps / 2
        input.withUnsafeBufferPointer { s in
            kernel.withUnsafeBufferPointer { k in
                while true {
                    let x = Double(made) * step, i = Int(x)
                    let from = i - half + 1 - inputStart
                    guard from + Self.taps <= s.count else { break }
                    var v: Float = 0
                    if from >= 0 {
                        let p = Int(((x - Double(i)) * Double(Self.phases)).rounded())
                        vDSP_dotpr(s.baseAddress! + from, 1, k.baseAddress! + p * Self.taps, 1, &v, vDSP_Length(Self.taps))
                    }
                    low.append(v)
                    made += 1
                }
            }
        }
        let done = Int(Double(made) * step) - half - inputStart
        if done > 4096 { input.removeFirst(done); inputStart += done }
    }

    private func analyse() {
        var x = [Float](repeating: 0, count: Self.size)
        vDSP_vmul(low, 1, window, 1, &x, 1, vDSP_Length(Self.size))
        var re = [Float](repeating: 0, count: Self.size / 2), im = re, power = re
        re.withUnsafeMutableBufferPointer { rp in im.withUnsafeMutableBufferPointer { ip in
            var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
            x.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(Self.size / 2)) }
            vDSP_fft_zrip(fft, &split, 1, 10, FFTDirection(FFT_FORWARD))
            vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(Self.size / 2))
        } }
        var row = [Float](repeating: 0, count: Self.bins), tiny: Float = 1e-9, count = Int32(Self.bins)
        power.withUnsafeBufferPointer { vDSP_vsadd($0.baseAddress! + Self.lowBin, 1, &tiny, &row, 1, vDSP_Length(Self.bins)) }
        vvlogf(&row, row, &count)
        // Höchster Nachbar in der Frequenz
        let pad = [Float](repeating: -100, count: Self.reachF)
        var spread = [Float](repeating: 0, count: Self.bins)
        vDSP_vswmax(pad + row + pad, 1, &spread, 1, vDSP_Length(Self.bins), vDSP_Length(2 * Self.reachF + 1))
        rows.append(row); wide.append(spread)
        frame += 1
        loudest = max(loudest - 0.02, vDSP.maximum(row))
        let span = 2 * Self.reachT + 1
        if rows.count > span { rows.removeFirst(); wide.removeFirst() }
        if rows.count == span { pickPeaks() }
        if frame % 5 == 0 { judge() }
    }

    private func pickPeaks() {
        var top = wide[0]
        for w in wide.dropFirst() { vDSP_vmax(top, 1, w, 1, &top, 1, vDSP_Length(Self.bins)) }
        let mid = rows[Self.reachT], before = rows[Self.reachT - 1], after = rows[Self.reachT + 1]
        let f = frame - 1 - Self.reachT, floor = max(loudest - 11, Self.nothing)
        for b in 0..<Self.bins where mid[b] == top[b] && mid[b] > floor {
            let bend = before[b] - 2 * mid[b] + after[b]
            let shift = bend < -1e-6 ? 0.5 * (before[b] - after[b]) / bend : 0
            let center = Double((f + 1) * Self.hop - Self.size / 2) / Self.rate + Double(shift) * Double(Self.hop) / Self.rate
            let p = (frame: f, bin: b, time: base + center)
            var pairs = 0
            for q in peaks.reversed() {
                let dt = p.frame - q.frame
                if dt > 50 || pairs == 4 { break }
                guard dt >= 2, abs(p.bin - q.bin) < 64 else { continue }
                pairs += 1
                ask(UInt32(q.bin) << 13 | UInt32(p.bin - q.bin + 64) << 6 | UInt32(dt), at: p.time)
            }
            peaks.append(p)
        }
        if peaks.count > 200 { peaks.removeFirst(100) }
    }

    // MARK: Suchen und aufnehmen

    private static func bucket(_ h: UInt32) -> Int { Int((h &* 2654435761) >> 12) }

    private func ask(_ hash: UInt32, at time: Double) {
        let q = time / Self.unit, slot = asked % Self.log
        askedTime[slot] = time; askedHash[slot] = hash
        for c in candidates.indices {
            if let r = find(hash, at: q + candidates[c].offset, near: &candidates[c].spot) {
                candidates[c].hits[slot] = 1; candidates[c].score += 1
                candidates[c].offset += 0.03 * r
            } else { candidates[c].hits[slot] = 0 }
        }
        asked += 1

        // Stimmen für Versätze sammeln. Die letzten 15 s der laufenden Aufnahme zählen nicht.
        let fresh = recording.map { UInt32(max(0, q + $0 - 3000)) } ?? UInt32.max
        var i = heads[Self.bucket(hash)], looked = 0
        let stamp = Int32(q)
        while i >= 0, looked < 320 { // sehr häufige Hashes sagen wenig und kosten viel
            looked += 1
            let e = Int(i)
            i = links[e]
            guard hashes[e] == hash, times[e] < fresh else { continue }
            let bin = Int((Double(times[e]) - q) / 4)
            let s = Self.slot(bin)
            counts[s] &+= 1
            votes.append((UInt32(s), stamp))
            let c = Int(counts[s]) + Int(counts[Self.slot(bin - 1)]) + Int(counts[Self.slot(bin + 1)])
            if c >= 6, c == 6 || c % 6 == 0 { propose(Double(bin) * 4 + 2, own: times[e] >= max(songStart, fresh > 120_000 && recording != nil ? fresh - 120_000 : 0), now: time) }
        }
        while voteHead < votes.count, stamp - votes[voteHead].time > 800 {
            counts[Int(votes[voteHead].slot)] &-= 1; voteHead += 1
        }
        if voteHead > 1 << 17 { votes.removeFirst(voteHead); voteHead = 0 }

        if let r = recording {
            let t = UInt32(max(0, q + r))
            let b = Self.bucket(hash)
            links.append(heads[b]); heads[b] = Int32(times.count)
            times.append(t); hashes.append(hash)
            chunks[chunks.count - 1].end = max(tapeEnd, t + 1); chunks[chunks.count - 1].dirty = true
        }
    }

    private static func slot(_ bin: Int) -> Int { bin & (table - 1) }

    /// Liegt dieser Hash auf dem Band an dieser Stelle (±20 ms)? Liefert die Abweichung.
    /// `spot` ist die letzte Fundstelle, von dort aus geht die Suche los.
    private func find(_ hash: UInt32, at tape: Double, near spot: inout Int) -> Double? {
        guard tape > 10 else { return nil }
        let want = UInt32(tape) - 9
        var lo = min(max(0, spot), times.count), hi = lo, step = 32
        while lo > 0, times[lo - 1] >= want { hi = lo; lo = max(0, lo - step); step *= 4 }
        step = 32
        while hi < times.count, times[hi] < want { lo = hi; hi = min(times.count, hi + step); step *= 4 }
        while lo < hi { let m = (lo + hi) / 2; if times[m] < want { lo = m + 1 } else { hi = m } }
        spot = lo
        var best: Double?
        while lo < times.count, times[lo] <= want + 18 {
            let d = Double(times[lo]) + 0.5 - tape
            if hashes[lo] == hash, abs(d) <= 4.5, abs(d) < abs(best ?? 99) { best = d }
            lo += 1
        }
        return best
    }

    private func propose(_ offset: Double, own: Bool, now t: Double) {
        guard !candidates.contains(where: { abs($0.offset - offset) < 8 }) else { return }
        let key = Int(offset / 8)
        if let c = cool[key], t - c < 0.6 { return }
        if cool.count > 500 { cool = [:] }
        cool[key] = t
        // Rückwirkend prüfen, wie gut dieser Versatz in den letzten Sekunden passte. Dabei den Versatz verfeinern.
        var c = Candidate(offset: offset, own: own, since: t)
        // Erst ein kurzer Blick: Zufallstreffer scheiden so schnell aus
        var few = 0, seen = 0
        for k in max(0, asked - 240)..<asked where t - askedTime[k % Self.log] < 4 {
            seen += 1
            if find(askedHash[k % Self.log], at: askedTime[k % Self.log] / Self.unit + offset, near: &c.spot) != nil { few += 1 }
            if seen == 60, few < 5 { return }
        }
        guard few >= max(5, seen / 16) else { return }
        for pass in 0..<2 {
            c.score = 0; c.since = t
            var drift = 0.0, n = 0.0
            for k in max(0, asked - Self.log + 1)..<asked {
                let s = k % Self.log
                guard let r = find(askedHash[s], at: askedTime[s] / Self.unit + c.offset, near: &c.spot) else { c.hits[s] = 0; continue }
                c.hits[s] = 1; c.score += exp((askedTime[s] - t) / 40); c.since = min(c.since, askedTime[s])
                if t - askedTime[s] < 5 { drift += r; n += 1 }
            }
            if n < 5 { return }
            if pass == 0 { c.offset += drift / n }
        }
        if candidates.count >= 48 {
            guard let weak = candidates.indices.min(by: { candidates[$0].score < candidates[$1].score }),
                  candidates[weak].score < c.score else { return }
            candidates[weak] = c
        } else { candidates.append(c) }
    }

    private func cover(_ c: Candidate, _ seconds: Double, now t: Double) -> (hits: Int, asked: Int) {
        var h = 0, n = 0, k = asked - 1
        while k >= max(0, asked - Self.log + 1), t - askedTime[k % Self.log] <= seconds { n += 1; h += Int(c.hits[k % Self.log]); k -= 1 }
        return (h, n)
    }

    /// Alle 100 ms: Wo sind wir?
    private func judge() {
        // Endloser Mix, Radio oder Dauerrauschen ohne jede Stille: auch dann sichern und das Band begrenzen
        if tapeEnd - chunks.last!.base > limits.longest { endPassage() }
        guard asked > 0 else { startRecordingIfNeeded(); return }
        // Spitzen stehen erst nach dem Umkreis fest, deshalb zählt die Zeit des Fingerabdrucks
        let t = base + Double((frame - Self.reachT) * Self.hop - Self.size / 2) / Self.rate
        for c in candidates.indices { candidates[c].score *= exp(-0.1 / 40) }
        let held = lock?.offset
        candidates.removeAll { c in
            if let held, abs(c.offset - held) < 8 { return false }
            let r = cover(c, 4, now: t)
            return r.asked >= 12 && r.hits < max(3, r.asked / 14)
        }
        if let l = lock {
            guard let c = candidates.first(where: { abs($0.offset - l.offset) < 8 }) else { lose(); return }
            lock!.offset = c.offset
            let quick = cover(c, 0.6, now: t), slow = cover(c, 1.2, now: t)
            if quick.asked >= 10 && Double(quick.hits) <= 0.05 * Double(quick.asked) || slow.asked >= 8 && slow.hits == 0 {
                ghost = c.offset
                candidates.removeAll { abs($0.offset - c.offset) < 8 }
                lose()
            }
        }
        if lock == nil, let best = candidates.max(by: { $0.score < $1.score }) {
            let r = cover(best, 4, now: t), share = Double(r.hits) / Double(max(1, r.asked))
            let long = cover(best, 12, now: t)
            let again = ghost.map { abs($0 - best.offset) < 6 } ?? false
            var ok = r.hits >= (again ? 10 : 16) && share >= 0.22 && t - best.since >= (again ? 0.8 : 2.5)
            // Refrains wiederholen sich im selben Stück. Erst eine lange Übereinstimmung ist ein Neustart des Liedes.
            if best.own { ok = ok && t - best.since > 40 && Double(long.hits) >= 0.5 * Double(long.asked) }
            if ok, unambiguous(best, at: t) {
                lock = (best.offset, t, best.own, false)
                checked = t / Self.unit + best.offset + 1600
                ghost = nil
            }
        }
        if let l = lock, let c = candidates.first(where: { abs($0.offset - l.offset) < 8 }) {
            clear = unambiguous(c, at: t)
            // Ein anderer Versatz passt inzwischen klar besser
            if !clear, let b = candidates.max(by: { $0.score < $1.score }), b.score > c.score * 1.15 + 8 { lose() }
            else if !l.filed, t - l.since > (l.own ? 30 : 20), clear { fileKnown(from: c.since, offset: c.offset) }
        } else { clear = false }
        knows = lock != nil && clear
        if knows { doubtMissingDrops(t) }
        startRecordingIfNeeded()
    }

    /// Kein anderer Versatz ist ähnlich gut, oder alle ähnlich guten sagen denselben nächsten Drop voraus.
    private func unambiguous(_ best: Candidate, at t: Double) -> Bool {
        let margin = 5 + 0.12 * best.score
        let mine = nextDrop(after: t, offset: best.offset)
        for c in candidates where c.offset != best.offset && c.score > best.score - margin {
            let other = nextDrop(after: t, offset: c.offset)
            switch (mine, other) {
            case (nil, nil): continue
            case let (a?, b?) where abs(a - b) < 0.04: continue
            // Eine Aufnahme, die vor dem Drop endet, sagt nichts über ihn
            case let (a?, nil) where !samePassage(t / Self.unit + c.offset, a / Self.unit + c.offset): continue
            default: return false
            }
        }
        return true
    }

    private func lose() { lock = nil; knows = false; clear = false }

    private func startRecordingIfNeeded() {
        guard recording == nil, !quiet, lock == nil || !lock!.filed else { return }
        let start = tapeEnd == chunks.last!.base && times.count == 0 && drops.isEmpty ? tapeEnd : tapeEnd + 400
        starts.append(start)
        if chunks.last!.base == chunks.last!.end { songStart = start }
        recording = Double(start) - now / Self.unit + 100
        chunks[chunks.count - 1].end = start
    }

    /// Die Stelle ist länger sicher bekannt: das doppelt Aufgenommene wieder vom Band nehmen
    private func fileKnown(from since: Double, offset: Double) {
        lock!.filed = true
        guard let r = recording else { return }
        recording = nil
        let cut = UInt32(max(Double(chunks.last!.base), since / Self.unit + r))
        // Ein eigener Treffer darf seine Vorlage nicht mit abschneiden
        if lock!.own, now / Self.unit + offset > Double(cut) { return }
        while let last = times.last, last >= cut {
            let b = Self.bucket(hashes.last!)
            heads[b] = links.last!
            times.removeLast(); hashes.removeLast(); links.removeLast()
        }
        if moments.count > Int(cut / 20) { moments.removeLast(moments.count - Int(cut / 20)) }
        let known = drops.filter { $0.tape >= Double(cut) }
        drops.removeAll { $0.tape >= Double(cut) }
        starts.removeAll { $0 >= cut }
        chunks[chunks.count - 1].end = max(chunks.last!.base, cut)
        for d in known { remember(d.tape - r + offset, extra: false) }
    }

    // MARK: Lichtverlauf

    /// Alle 100 ms, `time` ist die Musikzeit der Engine
    func note(_ m: Moment, time: Double) {
        // Während des Sync-Tests kommt kein Ton an. Danach stimmt die eigene Zeitrechnung nicht mehr.
        let slack = Double(lastChunk) / max(sampleRate, 1)
        if sampleRate > 0, time > now + 0.25 || time < now - slack - 1.5 {
            base += time + 0.018 - now
            endPassage()
            restartSound()
        }
        guard let r = recording, time / Self.unit + r >= Double(chunks.last!.base) else { return }
        let i = Int((time / Self.unit + r) / 20)
        if moments.count <= i { moments.append(contentsOf: repeatElement(0, count: i + 1 - moments.count)) }
        func byte(_ v: Float) -> UInt32 { UInt32(min(1, max(0, v)) * 255) }
        moments[i] = byte(m.energy) << 24 | byte(m.bass) << 16 | byte(m.voice) << 8 | UInt32((Self.sections.firstIndex(of: m.section) ?? 0) + 1)
        chunks[chunks.count - 1].end = max(tapeEnd, UInt32(i * 20 + 20)); chunks[chunks.count - 1].dirty = true
    }

    /// Genaue Zeit des Drops (Kick, der ihn eröffnet)
    func markDrop(at time: Double) {
        if let r = recording { remember(time / Self.unit + r, extra: true) }
        if let l = lock { remember(time / Self.unit + l.offset, extra: true) }
    }

    private func remember(_ tape: Double, extra: Bool) {
        if let i = drops.indices.min(by: { abs(drops[$0].tape - tape) < abs(drops[$1].tape - tape) }), abs(drops[i].tape - tape) < 600 {
            guard abs(drops[i].tape - tape) < 140 else { return } // zu nah für einen zweiten Drop
            drops[i].trust = min(4, max(0, drops[i].trust) + 1); drops[i].seen = now
            if abs(drops[i].tape - tape) < 16 { drops[i].tape += 0.3 * (tape - drops[i].tape) }
        } else {
            let at = drops.firstIndex { $0.tape > tape } ?? drops.count
            drops.insert(Drop(tape: tape, trust: 1, seen: now), at: at)
        }
        touch(tape)
    }

    /// Ein bekannter Drop, der diesmal nicht kam, war wohl keiner
    private func doubtMissingDrops(_ t: Double) {
        let x = t / Self.unit + lock!.offset - 400
        guard x > checked else { return }
        for i in drops.indices where drops[i].tape > checked && drops[i].tape <= x && drops[i].trust > 0 && now - drops[i].seen > 12 {
            drops[i].trust -= 1; touch(drops[i].tape)
        }
        checked = x
    }

    private func touch(_ tape: Double) {
        if let i = chunks.lastIndex(where: { Double($0.base) <= tape }) { chunks[i].dirty = true }
    }

    private func nextDrop(after time: Double, offset: Double) -> Double? {
        let x = time / Self.unit + offset
        var lo = 0, hi = drops.count
        while lo < hi { let m = (lo + hi) / 2; if drops[m].tape <= x { lo = m + 1 } else { hi = m } }
        while lo < drops.count, drops[lo].trust < 1 { lo += 1 }
        guard lo < drops.count, drops[lo].tape - x <= 6000 else { return nil }
        return samePassage(x, drops[lo].tape) ? (drops[lo].tape - offset) * Self.unit : nil
    }

    private func samePassage(_ a: Double, _ b: Double) -> Bool {
        var lo = 0, hi = starts.count
        while lo < hi { let m = (lo + hi) / 2; if Double(starts[m]) <= a { lo = m + 1 } else { hi = m } }
        return lo >= starts.count || Double(starts[lo]) > b
    }

    /// Nächster bekannter Drop nach `time`, höchstens 30 s voraus
    func nextDrop(after time: Double) -> Double? {
        guard knows, let l = lock else { return nil }
        return nextDrop(after: time, offset: l.offset)
    }

    /// Bekannter Verlauf an einer Stelle, auch in der Zukunft
    func moment(at time: Double) -> Moment? {
        guard knows, let l = lock else { return nil }
        let x = time / Self.unit + l.offset, i = Int(x / 20)
        guard x >= 0, i < moments.count, moments[i] != 0 else { return nil }
        let here = now / Self.unit + l.offset
        guard samePassage(min(x, here), max(x, here)) else { return nil }
        let v = moments[i]
        return Moment(energy: Float(v >> 24) / 255, bass: Float(v >> 16 & 255) / 255, voice: Float(v >> 8 & 255) / 255,
                      section: Self.sections[min(Self.sections.count - 1, max(0, Int(v & 255) - 1))])
    }

    // MARK: Platte

    private func endPassage() {
        recording = nil
        candidates = []; ghost = nil
        lose()
        for v in votes[voteHead...] { counts[Int(v.slot)] = 0 }
        votes = []; voteHead = 0; cool = [:]; asked = 0
        askedTime = [Double](repeating: -1e9, count: Self.log)
        // Nach einer Stunde ein neues Stück Band anfangen, damit Speichern immer schnell bleibt
        if let c = chunks.last, c.end - c.base > limits.piece {
            write()
            chunks.append(Chunk(url: nil, base: nextBase(), end: nextBase()))
            prune()
            trim()
        }
        songStart = tapeEnd + 1
    }

    /// Neues auf die Platte schreiben (bei Stille und beim Beenden). Schreibt nur geänderte Stücke, je höchstens wenige MB.
    /// `wait`: erst zurückkommen, wenn alles auf der Platte ist
    func save(wait: Bool = true) {
        endPassage()
        quiet = true
        write()
        if wait { disk.sync {} }
    }

    private func nextBase() -> UInt32 { ((chunks.last?.end ?? 0) + 419) / 20 * 20 }

    private static let magic: [UInt8] = Array("HMBAND01".utf8)

    private func write() {
        guard let folder else { return }
        let failed = failures.take()
        for i in chunks.indices {
            if let u = chunks[i].url, failed.contains(u) { chunks[i].dirty = true }
            guard chunks[i].dirty, chunks[i].end > chunks[i].base else { continue }
            if chunks[i].url == nil {
                let name = String(format: "band-%014.0f-%04x.hmb", Date().timeIntervalSince1970 * 1000, UInt32.random(in: 0...0xffff))
                chunks[i].url = folder.appendingPathComponent(name)
            }
            let data = pack(chunks[i]), url = chunks[i].url!
            chunks[i].dirty = false; chunks[i].bytes = data.count
            disk.async { [failures] in
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try data.write(to: url, options: .atomic)
                } catch { failures.add(url) }
            }
        }
    }

    private func pack(_ c: Chunk) -> Data {
        func edge(_ t: UInt32) -> Int {
            var lo = 0, hi = times.count
            while lo < hi { let m = (lo + hi) / 2; if times[m] < t { lo = m + 1 } else { hi = m } }
            return lo
        }
        let a = edge(c.base), b = max(a, edge(c.end))
        let m0 = min(moments.count, Int(c.base / 20)), m1 = max(m0, min(moments.count, Int((c.end + 19) / 20)))
        let mine = drops.filter { $0.tape >= Double(c.base) && $0.tape < Double(c.end) && $0.trust > 0 }
        let cuts = starts.filter { $0 >= c.base && $0 < c.end }
        var words: [UInt32] = [c.end - c.base, UInt32(b - a), UInt32(m1 - m0), UInt32(mine.count), UInt32(cuts.count)]
        words.reserveCapacity(5 + 2 * (b - a) + m1 - m0 + 2 * mine.count + cuts.count)
        for k in a..<b { words.append(times[k] < c.base ? 0 : times[k] - c.base) }
        words += hashes[a..<b]; words += moments[m0..<m1]
        for d in mine { words.append(UInt32((d.tape - Double(c.base)) * 50)); words.append(UInt32(d.trust)) }
        for s in cuts { words.append(s - c.base) }
        words.append(Self.checksum(words))
        var data = Data(Self.magic)
        words.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    private static func checksum(_ w: [UInt32]) -> UInt32 { w.reduce(2166136261) { ($0 ^ $1) &* 16777619 } }

    private func files() -> [URL] {
        guard let folder, let all = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return all.filter { $0.pathExtension == "hmb" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func load() {
        for url in files() {
            guard let data = try? Data(contentsOf: url), data.count > 32, data.count % 4 == 0, Array(data.prefix(8)) == Self.magic else { continue }
            var w = [UInt32](repeating: 0, count: (data.count - 8) / 4)
            _ = w.withUnsafeMutableBytes { data.copyBytes(to: $0, from: 8..<data.count) }
            let sum = w.removeLast()
            guard w.count >= 5, Self.checksum(w) == sum else { continue }
            let n = Int(w[1]), m = Int(w[2]), d = Int(w[3]), s = Int(w[4])
            guard w.count == 5 + 2 * n + m + 2 * d + s else { continue }
            // Zeiten müssen aufs Band passen, sonst läuft die Bandzeit über
            guard w[0] < 100_000_000, w[5..<(5 + n)].allSatisfy({ $0 < 100_000_000 }), w[(w.count - s)...].allSatisfy({ $0 <= w[0] }) else { continue }
            let base = nextBase()
            guard base < 2_000_000_000 else { break }
            chunks.append(Chunk(url: url, base: base, end: base + w[0], bytes: data.count))
            for k in 0..<n { times.append(base + w[5 + k]) }
            hashes += w[(5 + n)..<(5 + 2 * n)]
            let m0 = Int(base / 20)
            if moments.count < m0 { moments.append(contentsOf: repeatElement(0, count: m0 - moments.count)) }
            moments += w[(5 + 2 * n)..<(5 + 2 * n + m)]
            var p = 5 + 2 * n + m
            for _ in 0..<d { drops.append(Drop(tape: Double(base) + Double(w[p]) / 50, trust: Int(min(4, w[p + 1])))); p += 2 }
            starts.append(base)
            for _ in 0..<s { if w[p] > 0 { starts.append(base + w[p]) }; p += 1 }
        }
        linkUp()
        prune()
    }

    private func linkUp() {
        links = [Int32](repeating: -1, count: hashes.count)
        for i in hashes.indices { let b = Self.bucket(hashes[i]); links[i] = heads[b]; heads[b] = Int32(i) }
    }

    /// Dieselbe Obergrenze im Speicher: Bei Dauerbetrieb fallen die ältesten Stücke auch dort weg
    private func trim() {
        var first = 0, from = 0
        while first < chunks.count - 1,
              times.count - from > limits.entries || Double(tapeEnd - chunks[first].base) * Self.unit / 3600 > limits.hours {
            first += 1
            while from < times.count, times[from] < chunks[first].base { from += 1 }
        }
        guard first > 0 else { return }
        chunks.removeFirst(first)
        let base = chunks[0].base
        times.removeFirst(from); hashes.removeFirst(from)
        drops.removeAll { $0.tape < Double(base) }
        starts.removeAll { $0 < base }
        heads = [Int32](repeating: -1, count: Self.buckets)
        linkUp()
    }

    /// Obergrenze: Die ältesten Stücke verschwinden von der Platte und sind beim nächsten Start weg.
    /// Es zählen nur geprüfte Stücke. Der Kopf einer beschädigten Datei könnte sonst alle guten löschen.
    private func prune() {
        var bytes = 0, hours = 0.0
        for c in chunks.reversed() {
            guard let url = c.url else { continue }
            hours += Double(c.end - c.base) * Self.unit / 3600
            bytes += c.bytes
            if hours > limits.hours || bytes > limits.entries * 9 { disk.async { try? FileManager.default.removeItem(at: url) } }
        }
    }
}
