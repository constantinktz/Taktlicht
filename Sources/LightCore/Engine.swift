import Foundation
import LightModel

/// Verbindet Hören und Leuchten. Nicht threadsicher: immer von derselben Queue benutzen.
public final class Engine {
    /// So viel später als der echte Anschlag meldet sich der Anstieg in der Analyse.
    static let onsetLag = 0.018

    public let sampleRate: Double
    public var settings = ShowSettings() { didSet { aimTempo() } }
    /// Farben aus dem Cover, falls vorhanden
    public var coverColors: [RGB] = []
    public let director = Director()
    public let clock = BeatClock()

    private let analyzer: AudioAnalyzer
    private let key: KeyTracker
    private let voice: VoiceTracker
    private let feel = FeelTracker()
    private let groove = GrooveMemory()
    private let bars = BarTracker()
    private let sections = SectionTracker()
    private var kicks = KickFilter()
    private var snarePicker = OnsetPicker(minGap: 13, sensitivity: 1.9, floor: 0.09, share: 0.62)
    private var hatPicker = OnsetPicker(minGap: 7, sensitivity: 1.3, floor: 0.08)
    private var history: [(f: FrameFeatures, energy: Double, build: Double, section: Section, voice: VoiceReading)] = []
    private var queue: [Hit] = []
    private var pendingDrops: [Double] = []
    private var lastDropSeen = -100.0, lastRender: Double?, wasSilent = true
    /// 4 s, denn AirPlay spielt rund 2 s später. Das Licht braucht dann die Werte von damals.
    private static let historyLength = 400
    /// Alle erkannten Schläge, zum Prüfen
    public var onHit: ((Hit) -> Void)?

    /// `memory`: Ordner für das Lied-Gedächtnis, nil = nur bis zum Beenden merken
    public init(sampleRate: Double, memory folder: URL? = nil) {
        self.sampleRate = sampleRate
        thin = sampleRate > 102_400 ? Int((sampleRate / 48000).rounded()) : 1
        let sampleRate = sampleRate / Double(thin)
        innerRate = sampleRate
        memory = SongMemory(folder: folder)
        analyzer = AudioAnalyzer(sampleRate: sampleRate)
        key = KeyTracker(sampleRate: sampleRate)
        voice = VoiceTracker(sampleRate: sampleRate)
    }

    /// Wie weit die Musik schon gehört wurde (s seit Start)
    public var heard: Double { analyzer.time }
    public var received: Double { analyzer.received + Double(spare.count) / sampleRate }
    /// Solange true: alles dunkel
    public var blackout = false
    /// Sync-Test: nur weiße Blitze auf den Kick
    public var syncTest = false
    public var syncInterval = 2.0
    /// Solange true: Strobe im Takt
    public var strobe = false { didSet { if !strobe { strobeStart = nil } } }
    private var strobeStart: Double?, strobeStep: Double?, strobeHalves = false, strobeFlash = [-1.0, -1]
    private var manualBuild: Double?
    private var nextFlash: Double?, lastSyncHit = -10.0
    private let pilot = Autopilot()
    private let memory: SongMemory
    private var firedDrop = -100.0, wantedDrop: Double?, settling: Double?, bassLog: [(t: Double, bass: Double)] = []
    private let leaving = Director()          // blendet den vorigen Stil aus
    private var shownStyle: ShowStyle?, oldStyle = ShowStyle.techno, fade = 1.0
    private var realKick = -10.0, shownDrop = -100.0, recentKicks: [Double] = []
    public var keyName: String { key.name }
    public var section: Section { sections.section }

    /// Sehr hohe Sampleraten (176,4 kHz und mehr) werden vor der Analyse auf rund 48 kHz gemittelt, je `thin` Samples zu einem
    private let thin: Int, innerRate: Double
    private var spare: [Float] = []

    public func process(_ mono: UnsafeBufferPointer<Float>) {
        // NaN, unendlich oder völlig überzogene Werte würden sich in allen Mittelwerten festsetzen. Sie zählen als Stille.
        func sane(_ v: Float) -> Bool { abs(v) < 1000 }
        if thin == 1, mono.allSatisfy(sane) { hear(mono); return }
        spare.append(contentsOf: mono.lazy.map { sane($0) ? $0 : 0 })
        let count = spare.count / thin
        let clean = (0..<count).map { k in spare[(k * thin)..<((k + 1) * thin)].reduce(0, +) / Float(thin) }
        spare.removeFirst(count * thin)
        clean.withUnsafeBufferPointer(hear)
    }

    private func hear(_ mono: UnsafeBufferPointer<Float>) {
        key.feed(mono)
        voice.feed(mono)
        if !syncTest { memory.feed(mono, sampleRate: innerRate) } else {
            // Test-Kicks gehören nicht ins Gedächtnis, seine Uhr muss aber weiterlaufen
            [Float](repeating: 0, count: mono.count).withUnsafeBufferPointer { memory.feed($0, sampleRate: innerRate) }
        }
        feel.feed(mono, sampleRate: innerRate)
        analyzer.process(mono) { f in
            let t = f.time - Self.onsetLag
            if f.silent, !wasSilent { memory.save(wait: false); key.reset(); clock.reset(); voice.reset(); feel.reset() }
            wasSilent = f.silent
            clock.push(f.flux, time: t)
            sections.push(f)
            if analyzer.frameIndex % 10 == 0, !f.silent {
                key.update()
                feel.update(.init(features: f, bpm: clock.bpm, beatConfidence: Double(clock.confidence),
                                  energy: Double(sections.energy), section: sections.section,
                                  tonic: key.tonic, minor: key.minor, keyKnown: key.known, voice: voice.current))
            }

            // Der Anschlag war einen Schritt früher (OnsetPicker bestätigt die Spitze)
            let at = t - 0.01
            let k = kicks.push(f, at: at, clock: clock), s = snarePicker.push(f.snareFlux), h = hatPicker.push(f.hatFlux)
            if let k { found(Hit(kind: .kick, time: at, strength: k)) }
            if let s { found(Hit(kind: .snare, time: at, strength: s)) }
            if let h { found(Hit(kind: .hat, time: at, strength: h)) }
            groove.advance(now: t, clock: clock)
            bars.advance(now: t, clock: clock)
            if analyzer.frameIndex % 2 == 0 { bassLog.append((f.time, Double(f.bass))); if bassLog.count > 500 { bassLog.removeFirst(100) } }
            if analyzer.frameIndex % 10 == 0, !f.silent, !syncTest {
                memory.note(.init(energy: sections.energy, bass: f.bass, voice: Float(voice.current.presence), section: sections.section), time: t)
            }
            if sections.lastDrop > lastDropSeen {
                lastDropSeen = sections.lastDrop
                // Lief der Bass vorher durch, war es nur eine laute Stelle und kein Drop
                let real = bass(f.time - 1.6, f.time - 0.35) < 0.7 * bass(f.time - 0.15, f.time + 0.01)
                if real, abs(f.time - 0.2 - firedDrop) > 3 { pendingDrops.append(f.time - 0.2) }
                settling = f.time
            }
            // Ins Gedächtnis kommt ein Drop erst, wenn er sich bestätigt hat
            if let d = settling, f.time > d + 2.2 {
                settling = nil
                if let k = openingKick(near: d) { memory.markDrop(at: k) }
            }
            history.append((f, Double(sections.energy), Double(sections.build), sections.section, voice.current))
            if history.count > Self.historyLength { history.removeFirst() }
        }
    }

    /// Stilwechsel nie als harter Schnitt, außer im Drop
    private func blended(_ i: Director.Input, sinceDrop: Double) -> [Int: LampColor] {
        if let old = shownStyle, old != i.settings.style { leaving.adopt(director); oldStyle = old; fade = 0 }
        shownStyle = i.settings.style
        let new = director.render(i)
        guard fade < 1 else { return new }
        fade = min(1, fade + i.dt / (sinceDrop < 0.6 ? 0.1 : 1.2))
        var o = i
        o.settings.style = oldStyle
        let old = leaving.render(o), k = fade * fade * (3 - 2 * fade)
        return new.reduce(into: [:]) { out, e in
            let a = old[e.key] ?? e.value, b = e.value
            out[e.key] = LampColor(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k, brightness: a.brightness + (b.brightness - a.brightness) * k)
        }
    }

    /// Strobe, der durch den Funk passt: Die Bridge schickt nur alle 40 ms ein Bild, und eine Lampe braucht Zeit zum
    /// Dunkelwerden. Deshalb ist jeder Blitz kurz und danach mindestens zwei Funkbilder Ruhe.
    /// Erst schlägt der ganze Raum zusammen, ab dem fünften Schlag wechseln sich zwei Hälften doppelt so schnell ab.
    private func applyStrobe(_ s: inout LiveState, _ i: Director.Input) {
        let sure = i.confidence > 0.3, beat = sure ? i.period : 0.5, pos = sure ? i.beat : i.time / 0.5
        if strobeStart == nil { strobeStart = pos; strobeStep = nil; strobeFlash = [-1, -1] }
        // Schnellstes gerades Raster, bei dem eine einzelne Lampe mindestens 155 ms zwischen zwei Blitzen hat
        let whole = beat / 4 >= 0.155 ? 4.0 : beat / 2 >= 0.155 ? 2.0 : 1.0
        let halves = pos - strobeStart! >= 4 && director.channels.count > 1
        let rate = halves ? whole * 2 : whole, step = (pos * rate + 0.02).rounded(.down)
        if step != strobeStep || halves != strobeHalves {
            let side = Int(step.truncatingRemainder(dividingBy: 2)) == 0 ? 0 : 1
            // Beim Drücken blitzt es sofort, danach auf dem Raster. Zu dicht aufeinander wird ausgelassen.
            for k in halves ? [side] : [0, 1] where i.time - strobeFlash[k] > 0.14 || strobeFlash[k] < 0 { strobeFlash[k] = i.time }
            strobeStep = step; strobeHalves = halves
        }
        for (n, ch) in director.channels.enumerated() {
            let on = i.time - strobeFlash[n % 2] < Self.strobeFlashTime
            // Neutralweiß: da sind Hue-Lampen am hellsten
            s.lamps[ch.id] = LampColor(x: 0.3457, y: 0.3585, brightness: on ? settings.maxBrightness : 0)
        }
    }
    /// Etwas länger als ein Funkbild, damit kein Blitz verloren geht
    private static let strobeFlashTime = 0.05

    private func found(_ hit: Hit) {
        onHit?(hit)
        if hit.kind == .kick {
            realKick = hit.time
            recentKicks.append(hit.time); recentKicks.removeAll { $0 < hit.time - 5 }
            aimTempo()
            if syncTest { heardSyncKick(hit) }
        }
        bars.note(hit, clock: clock)
        if groove.observe(hit, clock: clock) { queue.append(hit) }
    }

    /// Der Kick, der einen echten Drop eröffnet: davor fehlte der Bass sekundenlang, danach bleibt er.
    /// Ohne diese Prüfung käme beim nächsten Hören mitten im Groove ein Blackout.
    private func openingKick(near d: Double) -> Double? {
        let after = bass(d + 0.1, d + 2.2)
        guard after > 0.2, bass(d - 4.5, d - 0.8) < 0.6 * after else { return nil }
        return recentKicks.first { $0 > d - 0.8 && $0 < d + 0.15 && bass($0 - 0.02, $0 + 0.3) > 0.75 * after }
    }
    private func bass(_ from: Double, _ to: Double) -> Double {
        let part = bassLog.filter { $0.t >= from && $0.t < to }
        return part.isEmpty ? 0 : part.map(\.bass).reduce(0, +) / Double(part.count)
    }

    /// Halbes oder doppeltes Tempo? Wer ständig Kicks hört, ist eher im schnellen Techno als im halben Tempo.
    private func aimTempo() {
        guard settings.autopilot else { clock.tempoCenter = settings.style == .techno ? 138 : 118; return }
        guard recentKicks.count > 3, let a = recentKicks.first, let z = recentKicks.last, z - a > 1 else { return }
        let perSecond = Double(recentKicks.count - 1) / (z - a)
        clock.tempoCenter = 118 + 34 * min(1, max(0, (perSecond - 1.6) / 0.8))
    }

    /// Im Sync-Test ist der Abstand bekannt. So blitzt es auch dann genau, wenn das Licht vorauseilen muss.
    private func heardSyncKick(_ hit: Hit) {
        guard hit.strength > 0.5, hit.time - lastSyncHit > syncInterval / 2 else { return }
        lastSyncHit = hit.time
        if let n = nextFlash { nextFlash = abs(hit.time - n) < syncInterval / 2 ? hit.time : hit.time + syncInterval }
        else { nextFlash = hit.time > (lastRender ?? 0) ? hit.time : hit.time + syncInterval }
    }
    /// Vor dem Beenden
    public func saveMemory() { memory.save() }
    public func resetSyncTest() { nextFlash = nil; lastSyncHit = -10 }

    /// Von Hand Spannung aufbauen, Loslassen löst den Drop aus
    public func setManualBuild(_ on: Bool) {
        if on { if manualBuild == nil { manualBuild = heard } } else if manualBuild != nil { manualBuild = nil; triggerDrop() }
    }

    /// Aufbau ohne Drop beenden, etwa wenn das Fenster den Fokus verliert
    public func cancelManualBuild() { manualBuild = nil }

    public func triggerDrop() { sections.forceDrop(now: heard); lastDropSeen = heard; dropNow(lastRender ?? heard) }
    private func dropNow(_ t: Double) { director.drop(); if fade < 1 { leaving.drop() }; shownDrop = t }

    /// Licht für den Moment `t` der Musik. t < heard: Musik ist noch nicht im Ohr (AirPods).
    /// t > heard: Licht muss vorausschauen (Lautsprecher), dann hilft das gemerkte Muster.
    public func render(at wanted: Double) -> LiveState {
        // Ein unsinniger Zeitpunkt (kaputter Versatz) würde beim Umrechnen in Schritte abstürzen
        let t = wanted.isFinite ? min(heard + 60, max(heard - 60, wanted)) : heard
        let dt = min(0.1, max(0.001, t - (lastRender ?? t - 0.02)))
        lastRender = t
        if t > heard { queue += groove.predict(from: heard, until: t, clock: clock) }
        // Halber Bildabstand voraus, sonst käme jeder Schlag im Mittel ein halbes Bild zu spät
        let due = t + min(dt, 0.02) / 2 + 0.004
        for hit in queue where hit.time <= due && hit.time > t - 0.25 && !syncTest {
            director.hit(hit, style: shownStyle ?? settings.style)
            if fade < 1 { leaving.hit(hit, style: oldStyle) }
        }
        if syncTest, let n = nextFlash, due >= n {
            director.hit(Hit(kind: .kick, time: n, strength: 1), style: .techno)
            nextFlash = n + syncInterval
        }
        queue.removeAll { $0.time <= due }
        // Bekannter Drop: auf den Punkt, nicht erst nach dem Erkennen
        if let d = memory.nextDrop(after: t - 0.3), d > firedDrop + 3 { wantedDrop = d }
        else if let d = wantedDrop, d > t + 0.5 { wantedDrop = nil }
        if let d = wantedDrop, t >= d { firedDrop = d; wantedDrop = nil; dropNow(t) }
        if pendingDrops.contains(where: { $0 <= t }) { dropNow(t); pendingDrops.removeAll { $0 <= t } }

        var s = LiveState()
        s.knownSong = memory.knows
        var i = Director.Input()
        i.time = t; i.dt = dt; i.settings = settings
        if let last = history.last {
            let back = Int(((last.f.time - t) * AudioAnalyzer.framesPerSecond).rounded())
            let h = history[max(0, history.count - 1 - max(0, back))]
            i.features = h.f; i.energy = h.energy; i.build = h.build; i.section = h.section; i.voice = h.voice
        }
        if let from = manualBuild {
            // In rund 6 s auf volle Spannung
            i.build = min(1, max(0, 0.15 + (t - from) / 6)); i.section = .aufbau; i.energy = max(i.energy, 0.5)
        }
        if let d = wantedDrop, d > t {
            s.dropIn = d - t
            // Die letzten zwei Takte ziehen an, auch wenn das Lied selbst kaum aufbaut
            let bars = (d - t) / (clock.period * 4)
            if bars < 2 { i.build = max(i.build, 0.9 * (1 - bars / 2)); i.section = .aufbau }
        }
        i.beat = clock.beat(at: t); i.period = clock.period
        i.bar = bars.bar(at: t, clock: clock)
        i.confidence = Double(clock.confidence)
        switch settings.palette {
        case .auto: i.palette = feel.palette; i.freeHue = true
        case .cover: i.palette = coverColors.count >= 4 ? Palette(name: "Cover", colors: Array(coverColors.prefix(4))) : feel.palette
        case .fixed(let name): i.palette = Palette.all.first { $0.name == name } ?? feel.palette
        }
        i.feeling = feel.current
        if settings.autopilot {
            let d = pilot.update(.init(time: t, bar: i.bar, bpm: clock.bpm, confidence: i.confidence, energy: i.energy,
                                       build: i.build, section: i.section, sinceKick: max(0, t - realKick), sinceDrop: t - shownDrop,
                                       voice: i.voice, feeling: i.feeling))
            i.settings.style = d.style; i.settings.motion = d.motion; i.settings.phraseBars = d.phraseBars
            i.settings.intensity = min(1, max(0, settings.intensity * d.punch))
            i.settings.colorPlay = min(1, settings.colorPlay * d.punch)
            s.autoReason = d.reason
        }
        s.style = i.settings.style
        s.lamps = syncTest ? director.renderSyncTest(i) : blended(i, sinceDrop: t - shownDrop)
        // Club-Trick: einen Schlag vor dem Drop alles dunkel, dann knallt er doppelt. Im Popsong wäre das ein Aussetzer.
        if !syncTest, s.style == .techno || s.style == .club, let d = s.dropIn, d < clock.period * 1.02 {
            let fade = min(1, max(0, (d - clock.period * 0.85) / (clock.period * 0.17)))
            s.lamps = s.lamps.mapValues { LampColor(x: $0.x, y: $0.y, brightness: $0.brightness * fade) }
        }
        if strobe { applyStrobe(&s, i) }
        if blackout { s.lamps = s.lamps.mapValues { LampColor(x: $0.x, y: $0.y, brightness: 0) } }
        s.bpm = i.confidence > 0.25 ? clock.bpm : 0
        s.beatConfidence = i.confidence
        s.beatPhase = i.beat - i.beat.rounded(.down)
        let inBar = i.bar - i.bar.rounded(.down)
        s.beatInBar = min(3, Int(inBar * 4))
        s.section = i.section; s.energy = i.energy; s.build = i.build
        s.bass = Double(i.features.bass); s.mid = Double(i.features.mid); s.high = Double(i.features.high)
        s.kick = director.kick; s.snare = director.snare; s.hat = director.hat
        s.voice = i.voice; s.feeling = i.feeling
        s.keyName = key.name; s.paletteName = i.palette.name; s.paletteColors = i.palette.colors
        return s
    }
}
