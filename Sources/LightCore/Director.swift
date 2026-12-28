import Foundation
import LightModel

/// Lichtregie: macht aus Takt, Schlägen und Stimmung die Farbe jeder Lampe.
/// Die Zigbee-Strecke schafft rund 25 Bilder pro Sekunde, schnelleres Flackern käme nicht an.
public final class Director {
    struct Input {
        var time = 0.0, dt = 0.02
        var features = FrameFeatures()
        var energy = 0.0, build = 0.0, section = Section.stille
        var bar = 0.0, beat = 0.0, period = 0.5, confidence = 0.0
        var palette = Palette.all[0]
        /// Farben kommen aus dem Gefühl der Musik und dürfen auf Reisen gehen
        var freeHue = false
        var voice = VoiceReading(), feeling = Feeling()
        var settings = ShowSettings()
    }

    public var channels: [LightChannel] = [] { didSet { if channels != oldValue { assignRoles() } } }
    /// So lange bleibt die Spitze eines Schlags stehen (s), etwas länger als ein Funkbild
    static let hold = 0.05
    private var low: [Int] = [], up: [Int] = []       // Kick-Lampen, Snare-Lampen (Index in channels)
    private var swapped = false
    private(set) var kick = 0.0, snare = 0.0, hat = 0.0
    private var hatLamp = 0, dropAge = 100.0, lastKick = -10.0, kickAge = 1.0, snareAge = 1.0, colorStep = 0.0, colorPos = 0.0
    private var shown: [LampColor] = [], wheel: [(x: Double, y: Double)] = []
    /// Lampen ohne Zonen, und die Leisten mit vielen Zonen (Fernseher)
    private var solo: [Int] = []
    private(set) var strips: [ZoneShow] = []
    private var tint: [Double] = [], snareCount = 0, leg: Int?, legs = 0
    private var glow = 0.0, awake = 0.0, kickCount = 0, phraseStart: Double?, phrase = 0.0, kickless = 0.0

    private func assignRoles() {
        // Tiefe Lampen gehören dem Bass, hohe der Snare
        let byLamp = Dictionary(grouping: channels.indices.filter { channels[$0].lampIDs.count == 1 }) { channels[$0].lampIDs[0] }
        strips = byLamp.values.filter { $0.count >= 3 }.sorted { $0[0] < $1[0] }.map { ZoneShow(zones: along($0)) }
        let zoned = Set(strips.flatMap(\.zones))
        solo = channels.indices.filter { !zoned.contains($0) }
        tint = [Double](repeating: 0, count: channels.count)
        let order = solo.sorted { (channels[$0].z, abs(channels[$0].x), channels[$0].id) < (channels[$1].z, abs(channels[$1].x), channels[$1].id) }
        let half = (order.count + 1) / 2
        low = Array(order.prefix(half))
        up = order.count > 1 ? Array(order.suffix(order.count - half)) : order
        shown = channels.map { _ in .off }
        // Gleich hohe Lampen: außen kommt vor innen, die Mitte ist oben auf der Leiter
        let climb = solo.sorted { a, b in
            let p = channels[a], q = channels[b]
            return abs(p.z - q.z) > 0.12 ? p.z < q.z : (-abs(p.x), p.id) < (-abs(q.x), q.id)
        }
        ladder = [Double](repeating: 1, count: channels.count)
        if solo.count > 1 { for (k, n) in climb.enumerated() { ladder[n] = Double(k) / Double(solo.count - 1) } }
    }

    /// Zonen der Reihe nach: links unten, oben herum, rechts unten
    private func along(_ zones: [Int]) -> [Int] {
        let x = zones.map { channels[$0].x }, z = zones.map { channels[$0].z }
        let mid = (x.min()! + x.max()!) / 2, floor = z.min()! - 0.3
        guard x.max()! - x.min()! > 0.02 else { return zones.sorted { channels[$0].id < channels[$1].id } }
        func angle(_ n: Int) -> Double { atan2(channels[n].x - mid, channels[n].z - floor) }
        return zones.sorted { (angle($0), channels[$0].id) < (angle($1), channels[$1].id) }
    }

    /// Farbsprung von Kick zu Kick, in Schritten durch die Palette
    private static let hops = [0, 1.0, 0.45, 1.5, 0.2, 1.25, 0.7, 1.75]
    private func hop(_ n: Int, _ play: Double) -> Double { Self.hops[n % Self.hops.count] * min(1, play * 1.2) }

    /// Alle acht Takte wandert der Farbton ein Stück, im Drop kommen Gegenfarben dazu. Feste Paletten bleiben, wie sie sind.
    private func updateColors(_ i: Input, tau: Double) {
        let play = i.settings.colorPlay, steps = [0.0, 34, -30, 58, -52, 16]
        let now = Int((i.bar / 8).rounded(.down))
        if now != leg { if leg != nil { legs += 1 }; leg = now }
        let turn = i.freeHue ? steps[legs % steps.count] * play : 0
        // Nachbarfarben spreizen, sonst sehen drei Blautöne im Zimmer gleich aus. Im Drop bis zur Gegenfarbe.
        let wide = dropAge < 32 * i.period ? [0, 150.0, 90, 0] : [0, 65.0, -55, 0]
        let colors = i.palette.colors.enumerated().map { k, c in
i.freeHue ? c.turned(turn + play * (k < wide.count ? wide[k] : 0)) : c
        }
        // Farbkreis der Show: 0 bis 3 läuft einmal durch die drei Grundfarben, der letzte Eintrag ist der Akzent
        let base = min(3, colors.count)
        var target: [(x: Double, y: Double)] = (0..<Self.wheelSize).map { n in
            let at = Double(n) / Double(Self.wheelSize) * Double(base), k = Int(at), f = at - Double(k)
            let l = LampColor(colors[k].blended(to: colors[(k + 1) % base], f * f * (3 - 2 * f)), brightness: 1)
            return (l.x, l.y)
        }
        let l = LampColor(colors.count > 3 ? colors[3] : colors[0], brightness: 1)
        target.append((l.x, l.y))
        // Im Drop schlägt die Farbe um, sonst gleitet sie
        if wheel.count != target.count || dropAge < 0.03 { wheel = target }
        let k = 1 - exp(-i.dt / tau)
        for n in wheel.indices { wheel[n].x += k * (target[n].x - wheel[n].x); wheel[n].y += k * (target[n].y - wheel[n].y) }
    }
    private static let wheelSize = 48
    private var accent: (x: Double, y: Double) { wheel[Self.wheelSize] }

    /// Leisten mit vielen Zonen bekommen ihre eigene Regie
    private func renderStrips(_ i: Input, calm: Double, tail: Double, power: Double, into out: inout [Int: LampColor]) {
        guard !strips.isEmpty else { return }
        var s = ZoneShow.Scene()
        s.dt = i.dt; s.time = i.time; s.bar = i.bar; s.beat = i.beat; s.period = i.period; s.sure = i.confidence > 0.3
        s.energy = i.energy; s.glow = glow; s.build = i.build; s.dropAge = dropAge; s.power = power; s.calm = calm; s.tail = tail
        s.snare = snare; s.hat = hat; s.hats = hatLamp; s.snares = snareCount; s.showHats = i.settings.showHats
        s.voice = stage * i.settings.voice; s.voiceLevel = i.voice.level; s.height = height
        s.color = colorPos; s.play = i.settings.colorPlay
        for k in strips.indices {
            if kickAge == 0 { strips[k].kick(kick, color: colorPos + hop(kickCount, s.play), number: kickCount) }
            for (n, z) in zip(strips[k].zones, strips[k].render(s)) {
                var c = color(at: z.color)
                let v = color(at: z.rung * 2.4 + colorPos), white = min(1, z.white)
                c = (c.x + z.sung * (v.x - c.x), c.y + z.sung * (v.y - c.y))
                c = (c.x + white * (accent.x - c.x), c.y + white * (accent.y - c.y))
                let goal = min(1, max(0, awake * z.level + (1 - awake) * 0.05)) * i.settings.maxBrightness
                var l = shown[n]
                l.brightness = goal > l.brightness ? goal : l.brightness + (1 - exp(-i.dt / 0.03)) * (goal - l.brightness)
                l.x = c.x; l.y = c.y
                shown[n] = l
                out[channels[n].id] = l
            }
        }
    }

    /// Übernimmt den kompletten Zustand, damit ein alter Stil sanft ausblenden kann
    func adopt(_ d: Director) {
        if channels != d.channels { channels = d.channels }
        low = d.low; up = d.up; swapped = d.swapped; kick = d.kick; snare = d.snare; hat = d.hat; hatLamp = d.hatLamp
        dropAge = d.dropAge; lastKick = d.lastKick; kickAge = d.kickAge; snareAge = d.snareAge
        colorStep = d.colorStep; colorPos = d.colorPos; shown = d.shown; wheel = d.wheel; glow = d.glow; awake = d.awake
        kickCount = d.kickCount; phraseStart = d.phraseStart; phrase = d.phrase; kickless = d.kickless
        stage = d.stage; sungLog = d.sungLog; sungAt = d.sungAt; height = d.height
        strips = d.strips; tint = d.tint; snareCount = d.snareCount; leg = d.leg; legs = d.legs
    }

    func drop() {
        for k in strips.indices { strips[k].drop() }
        dropAge = 0; swapped.toggle(); colorStep += 1; restartPhrase()
    }

    /// Farbphase beginnt neu, ohne dass die Farbe zurückspringt
    func restartPhrase() { colorStep += phrase; phrase = 0; phraseStart = nil }

    func hit(_ h: Hit, style: ShowStyle) {
        // Techno lebt vom gleichmäßigen Kick, kleine Pegelunterschiede sollen nicht schwächeln
        let s = style == .techno || style == .club ? Double(h.strength).squareRoot() : Double(h.strength)
        switch h.kind {
        case .kick:
            // Sehr schnelle Folgen dämpfen, sonst flackert der ganze Raum
            let gap = h.time - lastKick
            kick = max(kick, s * min(1, max(0.35, gap / (style == .techno || style == .club ? 0.18 : 0.28))))
            kickAge = 0
            lastKick = h.time
            kickCount += 1
            if style == .club { colorStep += 0.5 }
        case .snare: snare = max(snare, s); snareAge = 0; snareCount += 1
        case .hat: hat = max(hat, s); hatLamp += 1
        }
    }

    func render(_ i: Input) -> [Int: LampColor] {
        guard !channels.isEmpty else { return [:] }
        listen(i)
        if i.settings.style == .techno { return renderTechno(i) }
        let s = i.settings, dt = i.dt, e = i.energy
        func smooth(_ v: inout Double, _ to: Double, _ tau: Double) { v += (1 - exp(-dt / tau)) * (to - v) }

        let decay: Double
        switch s.style { case .techno: decay = 0.24; case .puls: decay = 0.3; case .fluss: decay = 0.55; case .club: decay = 0.22 }
        // Weiche Musik klingt länger nach, harte schlägt kurz zu
        let soft = 1.35 - 0.6 * i.feeling.hardness
        defer { // erst nach dem Bild abklingen, sonst verliert jeder Schlag seine Spitze
            kickAge += dt; snareAge += dt // Spitze stehen lassen, siehe renderTechno
            if kickAge > Self.hold { kick *= exp(-dt / min(0.4, max(0.06, soft * decay * i.period))) }
            if snareAge > Self.hold { snare *= exp(-dt / min(0.28, max(0.06, decay * 0.9 * i.period))) }
            hat *= exp(-dt / 0.07)
        }
        dropAge += dt
        smooth(&awake, i.section == .stille ? 0 : 1, i.section == .stille ? 0.9 : 0.25)
        smooth(&glow, Double(i.features.mid), 0.12)

        updateColors(i, tau: 0.8)

        // Farben wandern im Takt: pro Takt einmal weiter, im Club zusätzlich mit jedem Schlag
        let sure = i.confidence > 0.3
        let glide = sure ? i.bar.rounded(.down) + pow(i.bar - i.bar.rounded(.down), 3) : i.time / 4
        smooth(&colorPos, glide * (s.style == .fluss ? 0.35 : 0.5) + colorStep, s.style == .fluss ? 0.5 : 0.09)

        let punch: Double, floorLevel: Double
        switch s.style {
        case .techno: punch = 1.0; floorLevel = 0.10
        case .puls: punch = 0.95; floorLevel = 0.26
        case .fluss: punch = 0.28; floorLevel = 0.50
        case .club: punch = 0.98; floorLevel = 0.12
        }
        let power = 0.25 + 0.75 * s.intensity
        // Leise Stellen bleiben klein, damit laute wirklich groß wirken
        let reach: Double
        switch s.style {
        case .club: reach = 0.62 + 0.38 * e
        case .puls: reach = 0.25 + 0.75 * e
        default: reach = pow(max(0.12, e), 0.8)
        }
        let base = floorLevel * (0.28 + 0.72 * e) * (0.72 + 0.28 * glow) * (1 - 0.35 * s.intensity * (s.style == .club ? 1 : 0.4))
        let beatPhase = i.beat - i.beat.rounded(.down)

        let bassLamps = swapped && up.count == low.count ? up : low
        let snareLamps = swapped && up.count == low.count ? low : up
        var out: [Int: LampColor] = [:]
        for n in solo {
            let ch = channels[n]
            var b = base
            var white = 0.0
            if s.style == .fluss {
                b *= 0.7 + 0.45 * sin(2 * .pi * (i.bar * 0.5 + ch.x * 0.22 + ch.y * 0.13)) * (0.4 + 0.6 * e)
            }
            if bassLamps.contains(n) { b += punch * power * reach * kick }
            if snareLamps.contains(n) {
                b += 0.85 * punch * power * reach * snare
                white = max(white, 0.55 * snare * power * (1 - 0.6 * s.colorPlay))
                if !snareLamps.isEmpty, snareLamps[hatLamp % snareLamps.count] == n, e > 0.4, s.style != .fluss {
                    b += 0.16 * hat * power
                }
            }
            // Farbe: Platz im Raum plus Wanderung durch die drei Grundfarben
            let play = s.style == .fluss ? 0.3 * s.colorPlay : s.colorPlay
            if kickAge == 0, bassLamps.contains(n) { tint[n] = 0.7 * hop(kickCount, play) }
            if snareAge == 0, snareLamps.contains(n) { tint[n] = 0.7 * hop(snareCount + 3, play) }
            var c = color(at: colorPos + tint[n] + ch.x * (0.25 + 0.45 * s.colorPlay) + ch.y * (0.15 + 0.2 * s.colorPlay) + (snareLamps.contains(n) ? 1 : 0))
            let v = voiced(n, ch, i, level: b, open: s.style == .fluss ? 0.8 : 0.3)
            b = v.level
            let vc = voiceColor(i.voice, base: c)
            c = (c.x + v.mix * (vc.x - c.x), c.y + v.mix * (vc.y - c.y))

            if i.build > 0.02 {
                // Aufbau: alle Lampen ziehen zusammen, pulsieren erst auf Viertel, dann auf Achtel
                let fast = i.build > 0.6 ? (beatPhase * 2).truncatingRemainder(dividingBy: 1) : beatPhase
                let pulse = sure ? pow(1 - fast, 2) : 0.5
                let level = 0.14 + 0.5 * i.build * (0.45 + 0.55 * pulse)
                b += i.build * (level - b)
                white = max(white, 0.6 * i.build)
            }
            if dropAge < 1.6 {
                // Drop: heller Schlag, der von vorn durch den Raum läuft
                let delay = (1 - ch.y) * 0.09
                let env = dropAge < delay ? 0 : exp(-(dropAge - delay) / 0.45)
                b = max(b, env * (0.55 + 0.45 * power))
                white = max(white, env * 0.75)
            }
            c = (c.x + white * (accent.x - c.x), c.y + white * (accent.y - c.y))
            // Stille: sanft auf warmes Restlicht
            b = awake * b + (1 - awake) * 0.06
            if !i.palette.isSingleColor { c = (c.x * awake + 0.50 * (1 - awake), c.y * awake + 0.41 * (1 - awake)) }

            // Hoch sofort, runter weich. Das wirkt wie ein Anschlag und verhindert Zittern.
            let goal = min(1, max(0, b)) * s.maxBrightness
            var l = shown[n]
            l.brightness = goal > l.brightness ? goal : l.brightness + (1 - exp(-dt / 0.045)) * (goal - l.brightness)
            l.x = c.x; l.y = c.y
            shown[n] = l
            out[ch.id] = l
        }
        let quiet = s.style == .fluss ? 0.85 : 0
        renderStrips(i, calm: quiet, tail: s.style == .club ? 0.09 : min(0.2, 0.3 * i.period), power: power * reach, into: &out)
        return out
    }

    /// Sync-Test: alle Lampen zusammen, kurz und weiß
    func renderSyncTest(_ i: Input) -> [Int: LampColor] {
        // 60 ms voll, dann schnell aus: ein klarer Punkt zum Vergleichen
        defer { kickAge += i.dt; if kickAge > 0.06 { kick *= exp(-i.dt / 0.03) } }
        let l = LampColor(x: 0.3127, y: 0.329, brightness: (0.02 + 0.98 * kick) * i.settings.maxBrightness)
        shown = channels.map { _ in l }
        return Dictionary(channels.map { ($0.id, l) }) { a, _ in a }
    }

    /// Techno: Der Raum ist fast schwarz und einfarbig. Jeder Kick trifft ein anderes Lampenpaar,
    /// die Offbeat-Hats antworten gegenüber, Claps blitzen kaltweiß. Farbwechsel nur alle 8 Takte.
    private func renderTechno(_ i: Input) -> [Int: LampColor] {
        let s = i.settings, dt = i.dt, e = i.energy
        func smooth(_ v: inout Double, _ to: Double, _ tau: Double) { v += (1 - exp(-dt / tau)) * (to - v) }
        defer {
            // Die Bridge funkt nur alle 40 ms. Die Spitze bleibt so lange stehen, damit kein Kick
            // zwischen zwei Funkbilder fällt. Danach schnell zu, bei hohem Tempo noch schneller.
            kickAge += dt; snareAge += dt
            if kickAge > Self.hold { kick *= exp(-dt / min(0.13, max(0.045, 0.19 * i.period))) }
            if snareAge > Self.hold { snare *= exp(-dt / min(0.09, max(0.045, 0.2 * i.period))) }
            hat *= exp(-dt / 0.06)
        }
        dropAge += dt
        smooth(&awake, i.section == .stille ? 0 : 1, i.section == .stille ? 0.9 : 0.2)
        smooth(&glow, Double(i.features.mid), 0.08)
        // Kein Kick seit mehr als zwei Schlägen heißt Break
        smooth(&kickless, i.time - lastKick > 2.2 * i.period ? 1 : 0, i.time - lastKick > 2.2 * i.period ? 0.6 : 0.03)

        updateColors(i, tau: 0.5)

        if let p = phraseStart, i.bar < p - 0.5 || i.bar > p + Double(max(1, s.phraseBars)) * (phrase + 2) { restartPhrase() }
        if phraseStart == nil { phraseStart = i.bar.rounded() }
        phrase = max(0, ((i.bar - phraseStart!) / Double(max(1, s.phraseBars))).rounded(.down))
        smooth(&colorPos, phrase + colorStep, 0.12)

        let power = (0.5 + 0.5 * s.intensity) * (0.9 + 0.15 * i.feeling.hardness)
        let sure = i.confidence > 0.3
        let beatPhase = i.beat - i.beat.rounded(.down)
        // Lampen im Kreis sortiert, damit der Kick wirklich durch den Raum wandert
        let ring = solo.sorted { atan2(channels[$0].x, channels[$0].y) < atan2(channels[$1].x, channels[$1].y) }
        let groups = max(1, min(4, ring.count / 2))
        let active: Int
        switch s.motion {
        case .kreis, .alle: active = kickCount % groups
        case .pingpong:
            let span = max(1, 2 * (groups - 1)), p = kickCount % span
            active = p < groups ? p : span - p
        case .zufall: // fest aus der Kick-Nummer gewürfelt, nie zweimal dieselbe Gruppe hintereinander
            active = groups < 2 ? 0 : (kickCount + (kickCount &* 2654435761 >> 7) % (groups - 1) * (kickCount % 2)) % groups
        }
        var out: [Int: LampColor] = [:]
        for n in solo {
            let ch = channels[n]
            let place = ring.firstIndex(of: n)!
            let mine: Bool, opposite: Bool
            switch s.motion {
            case .alle: mine = true; opposite = place % 2 == 1
            default: mine = place % groups == active; opposite = place % groups == (active + max(1, groups / 2)) % groups
            }
            // Grundglimmen folgt Synths und Filterfahrten
            var b = (0.05 + 0.13 * glow * e) * (1 - 0.6 * kick)
            var white = 0.0
            b += kick * power * (mine ? 1.0 : 0.34) * (0.65 + 0.35 * e)
            b += snare * power * (mine ? 0.25 : 0.6) * (0.4 + 0.6 * e)
            white = max(white, 0.8 * snare * power * (1 - 0.65 * s.colorPlay))
            if s.showHats, opposite || groups == 1 { b += 0.26 * hat * power * (1 - kickless) }

            // Break: langsames Atmen über zwei Takte, Welle quer durch den Raum
            if kickless > 0.01 {
                let wave = 0.5 + 0.5 * sin(2 * .pi * (i.bar * 0.5 + Double(place) / Double(ring.count)))
                let calm = 0.06 + 0.30 * wave * (0.35 + 0.65 * glow)
                b = b * (1 - kickless) + max(calm, 0.5 * snare * power) * kickless
            }
            // Vocals: eigene Lampen im Groove, im Break tragen sie den ganzen Raum
            let v = voiced(n, ch, i, level: b, open: kickless)
            b = v.level
            // Aufbau: zwei Raumhälften wechseln sich ab, erst Viertel, dann Achtel, Farbe wird weiß
            if i.build > 0.02 {
                let fast = i.build > 0.55 ? beatPhase * 2 : beatPhase
                let step = Int(fast) + (i.build > 0.55 ? 0 : Int(i.beat.rounded(.down)))
                let on = !sure || ((step % 2 + 2) % 2 == place % 2)
                let pulse = on ? pow(1 - fast.truncatingRemainder(dividingBy: 1), 1.6) : 0
                let level = 0.05 + (0.15 + 0.7 * i.build) * pulse * power
                b += i.build * (level - b)
                white = max(white, i.build * i.build)
            }
            // Drop: der ganze Raum schlägt einmal voll auf, danach wieder schwarz
            if dropAge < 1.2 {
                let env = exp(-dropAge / 0.32)
                b = max(b, env * (0.7 + 0.3 * power)); white = max(white, env)
            }
            // Der kleine Versatz im Raum gibt der einen Farbe Tiefe
            // Wer den Kick bekommt, bekommt auch eine neue Farbe und behält sie, bis er wieder dran ist
            if kickAge == 0, mine { tint[n] = hop(kickCount, s.colorPlay) + (s.motion == .alle && place % 2 == 1 ? 1.1 * s.colorPlay : 0) }
            var c = color(at: colorPos + tint[n] + 0.22 * Double(place) / Double(max(1, ring.count)) * (0.4 + i.feeling.valence))
            let vc = voiceColor(i.voice, base: c)
            c = (c.x + v.mix * (vc.x - c.x), c.y + v.mix * (vc.y - c.y))
            c = (c.x + white * (accent.x - c.x), c.y + white * (accent.y - c.y))
            b = awake * b + (1 - awake) * 0.04
            let goal = min(1, max(0, b)) * s.maxBrightness
            var l = shown[n]
            l.brightness = goal > l.brightness ? goal : l.brightness + (1 - exp(-dt / 0.03)) * (goal - l.brightness)
            l.x = c.x; l.y = c.y
            shown[n] = l
            out[ch.id] = l
        }
        renderStrips(i, calm: kickless, tail: min(0.1, max(0.04, 0.17 * i.period)), power: power * (0.7 + 0.3 * e), into: &out)
        return out
    }

    // MARK: Stimme

    /// Leiter von der tiefsten zur höchsten Lampe, 0...1. Auf ihr klettert die Melodie.
    private var ladder: [Double] = []
    private var stage = 0.0, sungLog = [Double](repeating: 0, count: 32), sungAt = 0, height = 0.5

    private func listen(_ i: Input) {
        // Auf der Bühne erscheinen geht schnell, abtreten langsam: Atempausen gehören zur Zeile
        let there = i.voice.presence > 0.3 ? min(1, i.voice.presence * 1.3) : 0
        stage += (1 - exp(-i.dt / (there > stage ? 0.10 : 0.8))) * (there - stage)
        sungAt = (sungAt + 1) % sungLog.count
        sungLog[sungAt] = i.voice.level
        guard i.voice.level > 0.08 else { return }
        height += (1 - exp(-i.dt / 0.05)) * (i.voice.pitch - height)
    }

    /// Verrechnet die Stimme mit dem, was die Lampe sonst täte. `open`: wie viel Platz die Musik lässt (Break = 1).
    private func voiced(_ n: Int, _ ch: LightChannel, _ i: Input, level b: Double, open: Double) -> (level: Double, mix: Double) {
        let own = stage * i.settings.voice, v = i.voice
        guard own > 0.01 else { return (b, 0) }
        // Im Groove gehört der Stimme die obere Hälfte der Leiter, unten arbeitet der Kick. Im Break gehört ihr alles.
        let rung = ladder[n], bottom = 0.45 * (1 - min(1, open * 1.3))
        let spot = bottom + (1 - bottom) * height
        let near = exp(-pow((rung - spot) / 0.22, 2))
        // Je höher der Ton, desto heller. Ganz oben geht der ganze Raum auf.
        let sung = pow(v.level, 0.8) * (0.62 + 0.5 * height)
        let flight = max(0, (height - 0.7) / 0.3) * v.level * own
        let bloom = 0.42 * flight + 0.30 * own * v.sustain * v.level + 0.12 * own * v.phrase
        if rung >= bottom - 0.01 {
            let solo = 0.05 + 0.95 * sung * (0.12 + 0.88 * near)
            return (b * (1 - 0.85 * own) + own * solo + bloom, min(1, own * (0.5 + 0.7 * near)))
        }
        // Der Rest antwortet als Echo, je weiter weg, desto später
        let away = min(1, hypot(ch.x, ch.y - 0.3) / 1.4)
        let echo = sungLog[(sungAt - Int(4 + 8 * away) + 2 * sungLog.count) % sungLog.count]
        return (b * (1 - 0.25 * own) + 0.16 * own * echo + bloom, min(1, 0.35 * own * echo + flight))
    }

    /// Die Melodie läuft durch die Farben: tief = Grundfarbe, ganz hoch = heller Akzent
    private func voiceColor(_ v: VoiceReading, base: (x: Double, y: Double)) -> (x: Double, y: Double) {
        let c = color(at: min(2, height * 2.6)), f = min(1, max(0, (height - 0.77) / 0.23)) * 0.8
        return (c.x + (accent.x - c.x) * f, c.y + (accent.y - c.y) * f)
    }

    private func color(at pos: Double) -> (x: Double, y: Double) {
        let turns = pos / 3, p = (turns - turns.rounded(.down)) * Double(Self.wheelSize)
        let i = Int(p) % Self.wheelSize, f = p - p.rounded(.down), a = wheel[i], b = wheel[(i + 1) % Self.wheelSize]
        return (a.x + (b.x - a.x) * f, a.y + (b.y - a.y) * f)
    }
}
