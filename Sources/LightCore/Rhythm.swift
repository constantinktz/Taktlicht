import Accelerate
import Foundation

/// Innere Uhr, die im Takt der Musik mitläuft und in die Zukunft schauen kann.
public final class BeatClock {
    private let fps = AudioAnalyzer.framesPerSecond
    private let size = 1000
    private var env: [Float]
    private var frames = 0
    /// Dauer eines Schlags in Sekunden
    public private(set) var period = 0.5
    private var refTime = 0.0, refBeat = 0.0
    /// 0...1, wie sicher der Takt sitzt
    public private(set) var confidence: Float = 0
    /// Zählt hoch, sobald die Uhr springen musste (dann ist Gelerntes ungültig)
    public private(set) var jumps = 0
    /// Um dieses Tempo herum wird bei Zweifel (halb oder doppelt) entschieden
    var tempoCenter = 138.0
    private var tempoVotes = 0, candidate = 1.0, phaseVotes = 0, locked = false
    /// 0...1, wächst über rund 12 s sauberen Takt. Je fester, desto mehr Beweise braucht ein Sprung.
    private var stability = 0.0
    /// Übliche Dichte an Anschlägen, damit ein Break auffällt
    private var usual: Float = 0
    private var breakFrames = 0, denseFrames = 0
    /// Stand der Uhr in den letzten 3 s. Bis ein Break auffällt, hat er sie schon leicht verzogen.
    private var past: [(time: Double, beat: Double, period: Double, jumps: Int)] = []
    /// Kaum Anschläge, der Takt lief vorher sicher: einfach weiterzählen
    private(set) var coasting = false

    public init() { env = [Float](repeating: 0, count: size) }

    public var bpm: Double { 60 / period }
    public func beat(at t: Double) -> Double { refBeat + (t - refTime) / period }
    public func time(ofBeat b: Double) -> Double { refTime + (b - refBeat) * period }

    func reset() {
        env = [Float](repeating: 0, count: size)
        frames = 0; confidence = 0; locked = false; tempoVotes = 0; phaseVotes = 0; jumps += 1
        stability = 0; usual = 0; breakFrames = 0; denseFrames = 0; coasting = false
    }

    /// `time` ist die Zeit des Anstiegs (Messverzug schon abgezogen).
    func push(_ flux: Float, time: Double) {
        env.removeFirst(); env.append(flux)
        frames += 1
        guard frames >= 200 else { return }
        if frames % 10 == 0 { watchBreak() }
        if coasting { return }
        if frames % 25 == 0 { updateTempo(now: time) }
        if frames % 10 == 0 { updatePhase(now: time) }
    }

    private func watchBreak() {
        let now = vDSP.mean(env[(size - 200)...])
        if usual == 0 { usual = now }
        let thin = now < 0.5 * usual
        denseFrames = thin ? 0 : denseFrames + 10
        // Ein einzelner Akkord beendet den Break nicht, erst 2,5 s dichter Schlag
        if coasting {
            breakFrames += 10
            if denseFrames >= 250 || breakFrames > 6000 { coasting = false; phaseVotes = 0; tempoVotes = 0 }
        } else if locked, stability > 0.5, thin { coasting = true; breakFrames = 0
            if let p = past.first, p.jumps == jumps { refTime = p.time; refBeat = p.beat; period = p.period }
        }
        past.append((refTime, refBeat, period, jumps))
        if past.count > 30 { past.removeFirst() }
        if !thin, !coasting { usual += 0.01 * (now - usual) }
        // Im Break bleibt die Uhr glaubwürdig, wird aber langsam vorsichtiger
        if coasting { confidence = max(0.45, confidence * 0.998) }
    }

    /// Wie stark es zu diesem Zeitpunkt über alle Bereiche einsetzt
    func accent(at t: Double, now: Double) -> Float {
        let i = size - 1 - Int(((now - t) * fps).rounded())
        guard i >= 4, i < size else { return 0 }
        return env[(i - 4)...min(size - 1, i + 4)].max() ?? 0
    }

    private func updateTempo(now: Double) {
        let len = min(frames, size)
        var x = Array(env[(size - len)...])
        x = vDSP.add(-vDSP.mean(x), x)
        let maxLag = min(480, len - 60)
        var acf = [Float](repeating: 0, count: maxLag + 2)
        x.withUnsafeBufferPointer { p in
            for lag in 0...maxLag {
                var s: Float = 0
                vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + lag, 1, &s, vDSP_Length(len - lag))
                acf[lag] = s / Float(len - lag)
            }
        }
        guard acf[0] > 1e-7 else { confidence *= 0.8; return }
        func score(_ p: Double) -> Float { // p in Schritten
            let weights: [Float] = [1, 0.9, 0.6, 0.9]
            var s: Float = 0, w: Float = 0
            for m in 1...4 where p * Double(m) < Double(maxLag) {
                let lag = p * Double(m), i = Int(lag), fr = Float(lag - Double(i))
                s += weights[m - 1] * (acf[i] * (1 - fr) + acf[i + 1] * fr) / acf[0]
                w += weights[m - 1]
            }
            let oct = log2(60 * fps / p / tempoCenter)
            return w > 0 ? s / w * Float(exp(-0.5 * oct * oct / 0.38)) : 0
        }
        var best = 0.0, bestScore: Float = -1, p = 60 * fps / 185
        while p <= 60 * fps / 62 {
            let s = score(p)
            if s > bestScore { bestScore = s; best = p }
            p *= 1.003
        }
        guard bestScore > 0.04 else { confidence *= 0.9; return }
        let current = period * fps
        if locked, abs(best / current - 1) < 0.03 {
            // Unter 0,6 % ist die Phase genauer als die Tempomessung, die führt dann in updatePhase
            if abs(best / current - 1) > 0.006 { rebase(at: now); period += 0.2 * (best / fps - period) }
            tempoVotes = 0
            return
        }
        let better = bestScore > (locked ? score(current) * Float(1.12 + 0.13 * stability) : 0)
        tempoVotes = better && abs(best / candidate - 1) < 0.03 ? tempoVotes + 1 : 1
        candidate = best
        if better, tempoVotes >= (locked ? 8 + Int(16 * stability) : 2) {
            rebase(at: now)
            period = best / fps
            locked = true; tempoVotes = 0; jumps += 1; stability = 0
            snapPhase(now: now)
        }
    }

    private func rebase(at t: Double) { refBeat = beat(at: t); refTime = t }

    /// Wie lange der letzte Schlag her ist, dazu die Deutlichkeit
    private func measurePhase() -> (offset: Double, clarity: Float) {
        let p = period * fps
        let steps = max(8, Int(p.rounded()))
        let beats = min(12, Int(Double(min(frames, size) - 4) / p) - 1)
        guard beats >= 3 else { return (0, 0) }
        var scores = [Float](repeating: 0, count: steps)
        for s in 0..<steps {
            let off = Double(s) * p / Double(steps)
            var sum: Float = 0, w: Float = 1, total: Float = 0
            for k in 0..<beats {
                let i = Double(size - 1) - off - Double(k) * p
                let j = Int(i), fr = Float(i - Double(j))
                guard j >= 1 else { continue }
                let next = j + 1 < size ? env[j + 1] : env[j]
                sum += w * (env[j] * (1 - fr) + next * fr + 0.4 * (env[j - 1] + next))
                total += w
                w *= 0.93
            }
            scores[s] = sum / max(total, 1)
        }
        guard let top = scores.max(), top > 0, let i = scores.firstIndex(of: top) else { return (0, 0) }
        let mean = vDSP.mean(scores)
        let l = scores[(i + steps - 1) % steps], r = scores[(i + 1) % steps]
        let denom = l - 2 * top + r
        let delta = abs(denom) > 1e-9 ? 0.5 * (l - r) / denom : 0
        return ((Double(i) + Double(delta)) * period / Double(steps),
                min(1, max(0, (top / max(mean, 1e-6) - 1.3) / 2.2)))
    }

    private func snapPhase(now: Double) {
        let m = measurePhase()
        guard m.clarity > 0 else { return }
        refBeat = beat(at: now).rounded(.down)
        refTime = now - m.offset
        phaseVotes = 0
    }

    private func updatePhase(now: Double) {
        guard locked else { return }
        let m = measurePhase()
        confidence += 0.12 * (m.clarity - confidence)
        guard m.clarity > Float(0.12 + 0.13 * stability) else { return }
        let measured = beat(at: now - m.offset)
        let error = measured - measured.rounded() // in Schlägen
        if abs(error) < 0.18 {
            rebase(at: now)
            refTime += 0.18 * error * period
            period *= 1 + 0.02 * error
            phaseVotes = 0
            stability = min(1, stability + 0.1 / 12)
        } else {
            phaseVotes += 1
            // 1,5 bis 4 s eindeutig daneben
            if phaseVotes >= 15 + Int(25 * stability) { jumps += 1; stability = 0; snapPhase(now: now) }
        }
    }
}

/// Trennt Kicks von Bassnoten. Lernt den Klang der Kicks auf den Vierteln und lässt bei geradem Beat
/// abseits davon nur durch, was genauso klingt (Fills, Zusatz-Kicks).
struct KickFilter {
    private var picker = OnsetPicker(minGap: 11, sensitivity: 1.6, floor: 0.10, share: 0.3)
    private var lastPrint = SIMD8<Float>(repeating: 0)
    private var prints: [SIMD8<Float>] = []
    private var middle = SIMD8<Float>(repeating: 0), spread = SIMD8<Float>(repeating: 1)
    private var beatsHit: [Int] = [], firstBeat: Int?, seenJumps = -1
    /// Wie gerade das Stück ist. Verblasst langsam, damit es auch im Break ohne Kick noch gilt.
    private var straight = 0.0, straightBeat = 0

    /// `at` ist die Zeit des möglichen Anschlags. Liefert die Stärke, wenn es ein Kick war.
    mutating func push(_ f: FrameFeatures, at: Double, clock: BeatClock) -> Float? {
        defer { lastPrint = f.onsetPrint }
        if f.silent { prints = []; straight = 0 } // neues Lied, neuer Kick
        if clock.jumps != seenJumps { seenJumps = clock.jumps; beatsHit = []; firstBeat = nil; straightBeat = Int.min }
        guard let strength = picker.push(f.kickFlux) else { return nil }
        guard clock.confidence > 0.35 else { return strength }
        let print = pointwiseMax(lastPrint, f.onsetPrint)
        let pos = clock.beat(at: at), beat = Int(pos.rounded())
        if firstBeat == nil { firstBeat = beat }
        beatsHit.removeAll { $0 <= beat - 16 }
        if abs(pos - Double(beat)) < 0.1 {
            if beatsHit.last != beat { beatsHit.append(beat) }
            learn(print)
            return strength
        }
        // Gerader Beat: auf fast jedem Viertel saß zuletzt ein Kick
        let window = min(16, beat - firstBeat! + 1)
        let share = window >= 6 ? Double(beatsHit.count) / Double(window) : 0
        if straightBeat != Int.min { straight -= 0.004 * Double(max(0, beat - straightBeat)) }
        straightBeat = beat
        straight = max(share, straight)
        guard prints.count >= 8 else { return strength }
        if missing(print) > (straight >= 0.7 ? 1.0 : straight >= 0.45 ? 1.3 : 2.4) { picker.forgive(); return nil }
        return strength
    }

    private mutating func learn(_ p: SIMD8<Float>) {
        prints.append(p)
        if prints.count > 24 { prints.removeFirst() }
        for k in 0..<8 {
            let m = prints.map { $0[k] }.sorted()[prints.count / 2]
            middle[k] = m
            spread[k] = max(1.5, 1.48 * prints.map { abs($0[k] - m) }.sorted()[prints.count / 2])
        }
    }

    /// Was zum gelernten Kick fehlt, 0 = klingt gleich. Zusätzliches zählt wenig, da spielt nur etwas anderes mit.
    private func missing(_ p: SIMD8<Float>) -> Float {
        var sum: Float = 0
        for k in 0..<8 {
            let d = (p[k] - middle[k]) / spread[k]
            sum += d < 0 ? min(4, -d) : 0.35 * min(4, d)
        }
        return sum / 8
    }
}

/// Merkt sich das Schlagmuster (16 Felder) und sagt den nächsten Schlag voraus.
public final class GrooveMemory {
    private struct Lane {
        var level = [Float](repeating: 0, count: 16)
        var shift = [Double](repeating: 0, count: 16)
        var marks: [Int: Float] = [:]
        var fired: Set<Int> = []
        var trust: Float = 0.5
    }
    private var lanes: [HitKind: Lane] = [.kick: Lane(), .snare: Lane()]
    private var closedSlot: Int?
    private var seenJumps = -1

    private func index(_ slot: Int) -> Int { ((slot % 16) + 16) % 16 }

    /// Echter Schlag gehört. false = wurde schon vorhergesagt und gezeigt.
    func observe(_ hit: Hit, clock: BeatClock) -> Bool {
        guard var lane = lanes[hit.kind] else { return true }
        let pos = clock.beat(at: hit.time) * 4
        let slot = Int(pos.rounded())
        lane.marks[slot] = max(lane.marks[slot] ?? 0, hit.strength)
        lane.shift[index(slot)] += 0.3 * (pos - Double(slot) - lane.shift[index(slot)])
        let shown = !lane.fired.isDisjoint(with: [slot - 1, slot, slot + 1])
        if !shown { lane.fired.insert(slot) }
        lanes[hit.kind] = lane
        return !shown
    }

    /// Abgelaufene Felder ins Gedächtnis übernehmen.
    func advance(now: Double, clock: BeatClock) {
        if clock.jumps != seenJumps {
            seenJumps = clock.jumps
            lanes = [.kick: Lane(), .snare: Lane()]
            closedSlot = nil
        }
        let latest = Int((clock.beat(at: now - 0.07) * 4 - 0.5).rounded(.down))
        guard let from = closedSlot else { closedSlot = latest; return }
        guard latest > from else { return }
        for kind in [HitKind.kick, .snare] {
            var lane = lanes[kind]!
            for slot in max(from + 1, latest - 16)...latest {
                let i = index(slot)
                let seen = lane.marks.removeValue(forKey: slot) ?? 0
                if seen > 0 { lane.trust = min(1, lane.trust + 0.15) }
                else if lane.level[i] > 0.4 { lane.trust *= 0.55 }
                lane.level[i] += 0.42 * (seen - lane.level[i])
            }
            lane.fired = lane.fired.filter { $0 > latest - 6 }
            lanes[kind] = lane
        }
        closedSlot = latest
    }

    /// Schläge, die laut Muster bis `horizon` fallen und noch nicht gehört wurden.
    func predict(from now: Double, until horizon: Double, clock: BeatClock) -> [Hit] {
        guard horizon > now, horizon - now < 1, clock.confidence > 0.35 else { return [] }
        var out: [Hit] = []
        let first = Int((clock.beat(at: now - 0.03) * 4).rounded(.down))
        let last = Int((clock.beat(at: horizon) * 4 + 0.5).rounded(.up))
        guard last >= first else { return [] }
        for kind in [HitKind.kick, .snare] {
            var lane = lanes[kind]!
            guard lane.trust > 0.45 else { continue }
            for slot in first...last where lane.level[index(slot)] > 0.38 && !lane.fired.contains(slot) {
                let t = clock.time(ofBeat: (Double(slot) + lane.shift[index(slot)]) / 4)
                guard t <= horizon, t > now - 0.04 else { continue }
                lane.fired.insert(slot)
                out.append(Hit(kind: kind, time: t, strength: min(1, lane.level[index(slot)] * 1.1), predicted: true))
            }
            lanes[kind] = lane
        }
        return out
    }
}

/// Findet die Eins im Takt: Kick auf 1, Snare auf 2 und 4 (oder auf 3 bei halbem Tempo).
public final class BarTracker {
    private var score = [Float](repeating: 0, count: 4)
    private var lastBeat = Int.min
    private var kick: Float = 0, snare: Float = 0, usualAccent: Float = 0
    private var seenJumps = -1
    public private(set) var offset = 0

    func note(_ hit: Hit, clock: BeatClock) {
        let pos = clock.beat(at: hit.time)
        guard abs(pos - pos.rounded()) < 0.16 else { return }
        if hit.kind == .kick { kick = max(kick, hit.strength) }
        if hit.kind == .snare { snare = max(snare, hit.strength) }
    }

    func advance(now: Double, clock: BeatClock) {
        if clock.jumps != seenJumps { seenJumps = clock.jumps; score = [0, 0, 0, 0]; lastBeat = Int.min }
        let b = Int((clock.beat(at: now) - 0.3).rounded(.down))
        guard b != lastBeat else { return }
        lastBeat = b
        let i = ((b % 4) + 4) % 4
        for k in 0..<4 { score[k] *= 0.965 }
        score[i] += kick - 0.7 * snare
        // Auf der Eins setzt am meisten gleichzeitig ein (Akkord, Bass, Crash)
        let accent = clock.accent(at: clock.time(ofBeat: Double(b)), now: now)
        if usualAccent > 0 { score[i] += min(1, max(-0.5, accent / usualAccent - 1)) }
        usualAccent += (usualAccent == 0 ? 1 : 0.06) * (accent - usualAccent)
        score[(i + 3) % 4] += 0.4 * snare
        score[(i + 2) % 4] += 0.35 * snare
        kick = 0; snare = 0
        let best = score.indices.max { score[$0] < score[$1] }!
        if score[best] > score[offset] + 0.6 { offset = best }
    }

    /// Position in Takten, ganze Zahl = Eins
    public func bar(at t: Double, clock: BeatClock) -> Double { (clock.beat(at: t) - Double(offset)) / 4 }
}
