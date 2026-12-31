import AVFoundation
import Foundation
import HueLink
import LightCore
import LightModel
import QuartzCore
import SystemAudio

/// Nur die schnellen Live-Werte, damit nicht die ganze Oberfläche 30 Mal pro Sekunde neu zeichnet.
@MainActor final class LiveFeed: ObservableObject {
    @Published var state = LiveState()
}

private final class LatestState: @unchecked Sendable {
    private let lock = NSLock()
    private var value: LiveState?
    /// true, wenn die Oberfläche geweckt werden muss
    func put(_ s: LiveState) -> Bool { lock.withLock { let wake = value == nil; value = s; return wake } }
    func take() -> LiveState? { lock.withLock { let v = value; value = nil; return v } }
}

/// Wartet auf Arbeit, aber nie länger als erlaubt. Eine TaskGroup ginge nicht: Sie wartet am Ende doch auf alle.
func wait(atMost seconds: Double, for work: [Task<Void, Never>]) async {
    final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var cont: CheckedContinuation<Void, Never>?
        init(_ c: CheckedContinuation<Void, Never>) { cont = c }
        func finish() { lock.withLock { let c = cont; cont = nil; return c }?.resume() }
    }
    await withCheckedContinuation { c in
        let once = Once(c)
        Task.detached { for w in work { await w.value }; once.finish() }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { once.finish() }
    }
}

/// Einzelne Kicks mit langer Pause für den Sync-Test
private final class Metronome {
    private let engine = AVAudioEngine(), player = AVAudioPlayerNode()
    private var ready = false, interval: Double?, observer: NSObjectProtocol?
    /// Nach einem Gerätewechsel ging es nicht weiter
    var onFail: (() -> Void)?

    init() {
        // Bei neuem Ausgabegerät hält macOS die Engine an, dann neu starten
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            if let self, let s = self.interval, !self.start(every: s) { self.onFail?() }
        }
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    func start(every seconds: Double) -> Bool {
        interval = seconds
        if player.isPlaying { player.stop() }
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        let frames = AVAudioFrameCount(48000 * seconds)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames), let d = buffer.floatChannelData?[0] else { return false }
        buffer.frameLength = frames
        for i in 0..<Int(frames) {
            let t = Double(i) / 48000
            let body = exp(-t / 0.09) * sin(2 * .pi * (50 * t + 4 * (1 - exp(-t / 0.03))))
            let click = exp(-t / 0.002) * sin(2 * .pi * 2500 * t)
            d[i] = Float(0.5 * body + 0.2 * click)
        }
        if !ready { engine.attach(player); engine.connect(player, to: engine.mainMixerNode, format: format); ready = true }
        do { try engine.start() } catch { interval = nil; return false }
        player.scheduleBuffer(buffer, at: nil, options: .loops)
        player.play()
        return true
    }
    func stop() { interval = nil; player.stop(); engine.stop() }
}

/// Hört zu und rechnet das Licht, alles auf einer eigenen Queue.
private final class ShowRunner {
    /// Übliche Strecke Mac -> Bridge -> Zigbee -> Lampe
    static let lampDelay = 0.08
    let queue = DispatchQueue(label: "de.kautz.taktlicht.show", qos: .userInteractive)
    var onState: ((LiveState) -> Void)?
    private var engine: Engine?
    private var timer: DispatchSourceTimer?
    private var settings = ShowSettings(), cover: [RGB] = [], channels: [LightChannel] = []
    private var stream: HueStream?
    /// Vorschau zeigt den Stand von vor ein paar Bildern: Der Bildschirm ist schneller als die Lampen
    private var screen: [LiveState] = []
    private static let screenLead = 3
    var onQuiet: ((Bool) -> Void)?
    private var quietSince = 0.0, quiet = false
    /// Gerade gehalten. Eine neue Engine nach Gerätewechsel muss das wissen.
    private var dark = false, strobing = false
    private var outputLatency = 0.0, clockOffset: Double?, lastAudio = 0.0, idleTime = 0.0, tick = 0, lastT = -1.0

    func update(settings: ShowSettings, cover: [RGB], channels: [LightChannel]) {
        queue.async { [self] in
            self.settings = settings; self.cover = cover; self.channels = channels
            engine?.settings = settings; engine?.coverColors = cover; engine?.director.channels = channels
        }
    }
    static let memoryFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("Taktlicht/Gedaechtnis", isDirectory: true)
    func saveMemory() { queue.sync { engine?.saveMemory() } }
    func setStream(_ s: HueStream?) { queue.async { self.stream = s } }
    func setLatency(_ s: Double) { queue.async { self.outputLatency = s; self.clockOffset = nil } }
    func drop() { queue.async { self.engine?.triggerDrop() } }
    func blackout(_ on: Bool) { queue.async { self.dark = on; self.engine?.blackout = on } }
    func manualBuild(_ on: Bool) { queue.async { self.engine?.setManualBuild(on) } }
    func cancelBuild() { queue.async { self.engine?.cancelManualBuild() } }
    func syncTest(_ on: Bool, every seconds: Double) {
        queue.async { [self] in
            testing = on; interval = seconds
            engine?.syncTest = on; engine?.syncInterval = seconds; engine?.resetSyncTest()
        }
    }
    private var interval = 2.0
    func strobe(_ on: Bool) { queue.async { self.strobing = on; self.engine?.strobe = on } }
    private var testing = false

    func audio(_ p: UnsafeBufferPointer<Float>, _ rate: Double, _ host: Double) {
        let copy = Array(p)
        queue.async { [self] in
            guard timer != nil else { return } // Nachzügler nach dem Stoppen
            if engine == nil || engine!.sampleRate != rate {
                engine?.saveMemory() // sonst kennt die neue das zuletzt Gehörte nicht
                let e = Engine(sampleRate: rate, memory: Self.memoryFolder)
                e.settings = settings; e.coverColors = cover; e.director.channels = channels
                e.syncTest = testing; e.syncInterval = interval
                e.blackout = dark; e.strobe = strobing
                engine = e; clockOffset = nil; lastT = -1
            }
            guard let e = engine else { return }
            copy.withUnsafeBufferPointer { e.process($0) }
            // Zusammenhang zwischen Mac-Uhr und Musikzeit, geglättet gegen Zittern
            let o = host + Double(copy.count) / rate - e.received
            if let c = clockOffset, abs(o - c) < 0.05 { clockOffset = c + 0.05 * (o - c) } else { clockOffset = o }
            lastAudio = CACurrentMediaTime()
            if copy.contains(where: { abs($0) > 1e-5 }) { quietSince = lastAudio }
        }
    }

    func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            quietSince = CACurrentMediaTime(); quiet = false; onQuiet?(false)
            let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(1))
            t.setEventHandler { [weak self] in self?.step() }
            t.resume(); timer = t
        }
    }
    func stop() {
        queue.async { [self] in
            timer?.cancel(); timer = nil; engine?.saveMemory(); engine = nil; clockOffset = nil; lastT = -1; screen = []
            dark = false; strobing = false
            onState?(LiveState())
        }
    }

    private func step() {
        let nowQuiet = CACurrentMediaTime() - quietSince > 5
        if nowQuiet != quiet { quiet = nowQuiet; onQuiet?(nowQuiet) }
        guard let e = engine, let off = clockOffset else { return }
        // Was der Mensch hört, liegt um die Ausgabeverzögerung zurück. Die Lampe braucht selbst auch Zeit.
        let vorlauf = Self.lampDelay - outputLatency - settings.offsetMs / 1000
        var t = CACurrentMediaTime() - off + vorlauf
        // Mehr als 0,4 s vorausschauen ergibt nichts Sinnvolles
        t = min(t, e.heard + 0.4)
        if t <= lastT { t = lastT + 0.001 }
        lastT = t
        let s = e.render(at: t)
        stream?.send(s.lamps)
        tick += 1
        screen.append(s)
        if screen.count > Self.screenLead + 1 { screen.removeFirst() }
        if tick % 2 == 0, let old = screen.first { onState?(old) }
    }
}

@MainActor final class AppModel: ObservableObject {
    enum Phase: Equatable { case off, starting, running, failed(String) }
    enum BridgeStatus: Equatable { case none, searching, choose([FoundBridge]), pressButton(secondsLeft: Int), connected(String), failed(String) }

    let feed = LiveFeed()
    @Published var phase = Phase.off {
        didSet {
            // Sonst drosselt macOS die App, sobald Spotify davorliegt, und das Licht hinkt hinterher
            if phase == .running, awake == nil {
                awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "Lichtshow läuft")
            } else if phase != .running, let a = awake { ProcessInfo.processInfo.endActivity(a); awake = nil }
        }
    }
    private var awake: NSObjectProtocol?
    @Published var settings = ShowSettings() { didSet { if settings != oldValue { if settings.offsetMs != oldValue.offsetMs, !loadingOffset { rememberOffset() }; push(); save() } } }
    @Published var track: Track? { didSet { push() } }
    @Published var outputName = ""
    @Published var outputLatencyMs = 0.0
    @Published var bridge = BridgeStatus.none
    @Published var areas: [EntertainmentArea] = []
    @Published private(set) var loadingAreas = false
    @Published var selectedAreaID: String?
    @Published var allowedLampIDs: Set<String> = []
    /// Wessen Lampen nie angehen dürfen. Unbeantwortet sperrt alles.
    @Published private(set) var lockedNames = LockedNames.unanswered
    /// true, wenn echte Lampen mitlaufen, sonst nur Vorschau
    @Published var lampsLive = false
    /// Strom ist abgerissen, gleich folgt der nächste Versuch
    @Published private(set) var reconnecting = false
    /// Stellung des Schalters: Auch während der Pause vor dem nächsten Versuch kann man ausschalten
    var lampsWanted: Bool { lampsLive || reconnecting }
    @Published var lampError: String?
    /// Läuft, hört aber seit Sekunden nur Stille (Pause oder fehlende Freigabe)
    @Published var hearsNothing = false
    /// Sync-Test: gleichmäßiger Kick, alle Lampen blitzen dazu. Offset verschieben, bis beides eins ist.
    @Published var syncTest = false
    /// Der Kick ließ sich nicht abspielen
    @Published private(set) var syncFailed = false
    /// Pause zwischen den Kicks im Sync-Test in Sekunden (1, 2 oder 3)
    @Published var syncPause = 2.0 { didSet { if syncTest, syncPause != oldValue { if playKick() { runner.syncTest(true, every: syncPause) } else { failSync() } } } }
    @Published var scenes: [ShowScene] = ShowScene.starters { didSet { store.set(try? JSONEncoder().encode(scenes), forKey: "scenes") } }
    /// Welche Szene an ist. Noch mal antippen schaltet sie aus.
    @Published var sceneSwitch = SceneSwitch() { didSet { store.set(try? JSONEncoder().encode(sceneSwitch), forKey: "sceneSwitch") } }
    /// Beim Öffnen der App gleich zuhören. Die Lampen gehen dabei nur mit an, wenn autoLamps an ist.
    @Published var autoStart = true { didSet { store.set(autoStart, forKey: "autoStart") } }
    @Published var autoLamps = false { didSet { store.set(autoLamps, forKey: "autoLamps") } }
    /// Offset wird je Ausgabegerät gemerkt. true, wenn das aktuelle Gerät schon eingestellt wurde.
    @Published var deviceTuned = false

    var selectedArea: EntertainmentArea? { areas.first { $0.id == selectedAreaID } }
    /// Kanäle für die Vorschau: vom gewählten Bereich, sonst sechs gedachte Lampen
    var channels: [LightChannel] { selectedArea?.channels ?? Self.demoChannels }

    static let demoChannels: [LightChannel] = [
        .init(id: 0, x: -0.75, y: 0.8, z: -0.6, lampIDs: []), .init(id: 1, x: 0.75, y: 0.8, z: -0.6, lampIDs: []),
        .init(id: 2, x: 0, y: 0.95, z: -0.2, lampIDs: []), .init(id: 3, x: -0.9, y: -0.3, z: 0.2, lampIDs: []),
        .init(id: 4, x: 0.9, y: -0.3, z: 0.2, lampIDs: []), .init(id: 5, x: 0, y: -0.75, z: 0.9, lampIDs: []),
    ]

    private let runner = ShowRunner()
    private let tap = SystemAudioTap()
    private let nowPlaying = NowPlaying()
    private var link: HueBridge?
    private var stream: HueStream?
    private var streamWish = 0, retries = 0, areaLoad = 0, quitting = false
    /// Start und Stopp laufen streng nacheinander, sonst überholt ein altes „stop“ das neue „start“.
    private var lampJob: Task<Void, Never>?
    private let store: UserDefaults, silent: Bool

    /// `silent`: Bild-Modus, der Sync-Test macht dann keinen Ton
    init(store: UserDefaults = .standard, silent: Bool = false) {
        self.store = store
        self.silent = silent
        if let d = store.data(forKey: "settings"), let s = try? JSONDecoder().decode(ShowSettings.self, from: d) { settings = s }
        allowedLampIDs = Set(store.stringArray(forKey: "allowedLamps") ?? [])
        lockedNames = LockedNames.load(from: store)
        selectedAreaID = store.string(forKey: "area")
        autoStart = store.object(forKey: "autoStart") as? Bool ?? true
        autoLamps = store.object(forKey: "autoLamps") as? Bool ?? false
        if let d = store.data(forKey: "scenes"), let s = try? JSONDecoder().decode([ShowScene].self, from: d) { scenes = s }
        if let d = store.data(forKey: "sceneSwitch"), let s = try? JSONDecoder().decode(SceneSwitch.self, from: d) { sceneSwitch = s }
        else if let same = scenes.first(where: { var s = $0.settings; s.offsetMs = settings.offsetMs; return s == settings }) {
            sceneSwitch = SceneSwitch(active: same.id) // aus der Zeit vor dem Abwählen
        }
        runner.onQuiet = { [weak self] q in Task { @MainActor in self?.hearsNothing = q } }
        // Nur den neuesten Stand zeigen. Kommt der Bildschirm nicht nach, fallen Bilder weg statt sich zu stauen.
        let box = LatestState()
        runner.onState = { [feed] s in
            if box.put(s) { DispatchQueue.main.async { MainActor.assumeIsolated { if let s = box.take() { feed.state = s } } } }
        }
        tap.onAudio = { [runner] p, rate, host in runner.audio(p, rate, host) }
        tap.onDeviceChange = { [weak self] name, latency in Task { @MainActor in self?.output(name, latency) } }
        nowPlaying.onTrack = { [weak self] t in Task { @MainActor in if self?.phase == .running { self?.track = t } } }
        metronome.onFail = { [weak self] in MainActor.assumeIsolated { self?.failSync() } }
        push()
    }

    /// Beim Öffnen des Fensters: gespeicherte Bridge wieder aufnehmen (nur lesen)
    func restore() {
        guard !restored else { return }
        restored = true
        if autoStart { start() }
        guard link == nil, let c = CredentialStore.load() else { return }
        link = HueBridge(c)
        bridge = .connected(c.name)
        reloadAreas(thenLamps: autoStart && autoLamps)
    }
    private var restored = false

    private func push() { runner.update(settings: settings, cover: track?.colors ?? [], channels: channels) }
    private func save() { store.set(try? JSONEncoder().encode(settings), forKey: "settings") }
    private func output(_ name: String, _ latency: Double) {
        let changed = name != outputName
        outputName = name; outputLatencyMs = latency * 1000; runner.setLatency(latency)
        guard changed else { return }
        let saved = (store.dictionary(forKey: "offsets") as? [String: Double])?[name].flatMap(Self.saneOffset)
        loadingOffset = true; settings.offsetMs = saved ?? 0; loadingOffset = false
        deviceTuned = saved != nil
    }
    private var loadingOffset = false
    /// Gespeichertes kann beschädigt sein: auf den Bereich des Reglers begrenzen, Unbrauchbares gilt als nicht gespeichert
    private static func saneOffset(_ ms: Double) -> Double? { ms.isFinite ? min(300, max(-300, ms)) : nil }
    /// AirPods und Lautsprecher brauchen verschiedene Werte, deshalb je Gerät merken
    private func rememberOffset() {
        guard !outputName.isEmpty else { return }
        var all = (store.dictionary(forKey: "offsets") as? [String: Double]) ?? [:]
        all[outputName] = settings.offsetMs
        store.set(all, forKey: "offsets")
        deviceTuned = true
    }

    // MARK: Hören

    func start() {
        guard phase != .running, phase != .starting, !quitting else { return }
        phase = .starting
        do {
            try tap.start()
            output(tap.outputName, tap.outputLatency)
            runner.start(); nowPlaying.start(); push()
            phase = .running
        } catch { phase = .failed(error.localizedDescription) }
    }
    func stop() {
        setSyncTest(false)
        setLampsLive(false)
        tap.stop(); nowPlaying.stop(); runner.stop()
        phase = .off; hearsNothing = false; track = nil
    }
    func toggle() { phase == .running ? stop() : start() }
    func triggerDrop() { runner.drop() }
    /// Solange gehalten: Strobe im Takt
    func setStrobe(_ on: Bool) { runner.strobe(on) }
    /// Aktuellen Look als neue Szene merken
    func saveScene(name: String) {
        let s = ShowScene(name: name, settings: settings)
        scenes.append(s); sceneSwitch.saved(s)
    }
    /// Einschalten, oder ausschalten, wenn sie schon an ist
    func toggleScene(_ s: ShowScene) { settings = sceneSwitch.press(s, now: settings) }
    /// Mit dem aktuellen Look überschreiben
    func updateScene(_ s: ShowScene) { if let i = scenes.firstIndex(where: { $0.id == s.id }) { scenes[i].settings = settings } }
    func deleteScene(_ s: ShowScene) { scenes.removeAll { $0.id == s.id }; if sceneSwitch.active == s.id { sceneSwitch.clear() } }
    /// Solange gehalten: alles dunkel
    func setBlackout(_ on: Bool) { runner.blackout(on) }
    /// Solange gehalten: Spannung steigt, Loslassen löst den Drop aus
    func setManualBuild(_ on: Bool) { runner.manualBuild(on) }
    /// Aufbau abbrechen, ohne dass ein Drop kommt
    func cancelManualBuild() { runner.cancelBuild() }
    func setSyncTest(_ on: Bool) {
        syncFailed = false
        guard on != syncTest else { return }
        if on {
            if phase != .running { start() }
            guard phase == .running else { return }
            guard playKick() else { syncFailed = true; return }
        } else { metronome.stop() }
        syncTest = on
        runner.syncTest(on, every: syncPause)
        // Wer den Test mit gutem Wert schließt, hat das Gerät eingestellt, auch wenn es bei 0 bleibt
        if !on { rememberOffset() }
    }
    private let metronome = Metronome()
    private func playKick() -> Bool { silent || metronome.start(every: syncPause) }
    /// Mitten im Test kein Ton mehr: beenden und sagen, aber den Wert nicht als eingestellt merken
    private func failSync() {
        guard syncTest else { return }
        metronome.stop()
        syncTest = false; syncFailed = true
        runner.syncTest(false, every: syncPause)
    }

    // MARK: Lampen

    /// Gesperrter Name oder nicht zuzuordnen: lässt sich nie freigeben
    func isLocked(_ lamp: Lamp) -> Bool { LampGuard.isLocked(lamp, locked: lockedNames) }
    /// nil = Bereich darf starten, sonst Grund in Klartext
    func blockReason(_ area: EntertainmentArea) -> String? { LampGuard.blockReason(area, allowed: allowedLampIDs, locked: lockedNames) }

    /// Neue Liste gilt sofort: Lampen aus, laufender Start abgebrochen, Bereiche mit neuer Zonenprüfung laden.
    func setLockedNames(_ new: LockedNames) {
        guard new != lockedNames else { return }
        setLampsLive(false)
        lockedNames = new
        new.save(to: store)
        reloadAreas()
    }

    func setAllowed(_ lamp: Lamp, _ on: Bool) {
        guard !isLocked(lamp) else { return }
        if on { allowedLampIDs.insert(lamp.id) } else { allowedLampIDs.remove(lamp.id) }
        store.set(Array(allowedLampIDs), forKey: "allowedLamps")
        lampError = nil // „Noch nicht freigegeben“ stimmt jetzt nicht mehr, der aktuelle Grund steht ohnehin da
        if !on, lampsLive, selectedArea?.lamps.contains(lamp) == true { setLampsLive(false) }
    }

    func selectArea(_ id: String?) {
        guard id != selectedAreaID else { return }
        setLampsLive(false)
        selectedAreaID = id
        store.set(id, forKey: "area")
        push()
    }

    func setLampsLive(_ on: Bool) {
        retries = 0
        switchLamps(on)
    }
    private func switchLamps(_ on: Bool) {
        if on, lampsLive || quitting { return }
        streamWish += 1
        reconnecting = false
        let wish = streamWish
        lampError = nil
        guard on else {
            lampsLive = false
            runner.setStream(nil)
            lampJob?.cancel() // ein Start, der noch läuft
            if let s = stream { stream = nil; enqueue { await s.stop() } }
            return
        }
        guard let link, let area = selectedArea else { lampError = "Erst Bridge verbinden und einen Bereich wählen."; return }
        if let reason = blockReason(area) { lampError = reason; return }
        if phase != .running { start() }
        // Ohne Ton kämen nie Lichtdaten, die Lampen hingen nur fest
        guard phase == .running else {
            if case .failed(let why) = phase { lampError = why }
            return
        }
        lampsLive = true
        enqueue { [self] in
            guard wish == streamWish else { return }
            do {
                let s = try await link.startStream(areaID: area.id, allowed: allowedLampIDs, locked: lockedNames)
                // Inzwischen wieder ausgeschaltet? Dann sofort sauber beenden.
                guard wish == streamWish, lampsLive else { await s.stop(); return }
                watch(s, wish)
                stream = s
                runner.setStream(s)
                streamSince = CACurrentMediaTime()
            } catch {
                guard wish == streamWish else { return }
                lampsLive = false; lampError = error.localizedDescription
                if retries > 0 { reconnect() }
            }
        }
    }
    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let before = lampJob
        lampJob = Task { await before?.value; await work() }
    }
    private func watch(_ s: HueStream, _ wish: Int) {
        s.onClosed = { [weak self] why in Task { @MainActor in self?.streamClosed(wish, why) } }
    }
    private func streamClosed(_ wish: Int, _ why: String) {
        guard wish == streamWish else { return }
        runner.setStream(nil); stream = nil; lampsLive = false; lampError = why
        // Erst wenn es eine Weile hielt, zählen die Versuche neu. Sonst ginge es bei Dauerstörung ewig weiter.
        if CACurrentMediaTime() - streamSince > 30 { retries = 0 }
        reconnect()
    }
    private var streamSince = 0.0
    /// Kurzer Aussetzer im WLAN: bis zu dreimal von selbst wieder verbinden, mit allen Prüfungen.
    /// Pausen 3, 6 und 12 s, denn die Bridge hält den abgerissenen Strom noch rund 10 s für aktiv.
    private func reconnect() {
        guard retries < 3, phase == .running else { return }
        retries += 1
        reconnecting = true
        let mine = streamWish, pause = 3 << (retries - 1)
        Task {
            try? await Task.sleep(for: .seconds(pause))
            guard mine == streamWish else { return }
            reconnecting = false
            if phase == .running { switchLamps(true) }
        }
    }

    /// Vor dem Beenden der App: Lampen sauber freigeben. Dauert höchstens `limit` Sekunden, auch wenn Bridge oder Ton hängen.
    /// Klappt die Freigabe nicht mehr, gibt die Bridge den Bereich nach rund 10 s ohne Daten selbst frei.
    func shutdown(limit: Double = 4) async {
        guard !quitting else { return }
        quitting = true
        cancelPairing()
        metronome.stop()
        setLampsLive(false)
        nowPlaying.stop()
        // Beide sichern sich über ihre eigene Queue ab
        nonisolated(unsafe) let runner = runner, tap = tap
        let rest = Task {
            await withCheckedContinuation { c in
                DispatchQueue.global().async { runner.saveMemory(); tap.stop(); c.resume() }
            }
        }
        // Auch ein gerade laufender Start oder Stopp soll erst zu Ende sein
        await wait(atMost: limit, for: [lampJob, rest].compactMap { $0 })
    }

    private var pairing: Task<Void, Never>?, pairRun = 0

    /// Eine Bridge im Netz: gleich koppeln. Mehrere: erst fragen, welche.
    func connectBridge() {
        guard pairing == nil, link == nil, !quitting else { return }
        bridge = .searching
        pairing = Task {
            let found = await HueBridge.discover(timeout: 6)
            guard !Task.isCancelled else { return }
            pairing = nil
            if found.isEmpty {
                bridge = .failed("Keine Bridge gefunden. Ist die Freigabe für das lokale Netzwerk an?")
            } else if found.count == 1 { pair(found[0]) } else { bridge = .choose(found) }
        }
    }
    func pair(_ b: FoundBridge) {
        guard pairing == nil, link == nil, !quitting else { return }
        bridge = .pressButton(secondsLeft: 30)
        pairRun += 1
        let mine = pairRun
        pairing = Task {
            do {
                let c = try await HueBridge.pair(b) { left in
                    Task { @MainActor in
                        if mine == self.pairRun, case .pressButton = self.bridge { self.bridge = .pressButton(secondsLeft: left) }
                    }
                }
                guard !Task.isCancelled else { return }
                pairing = nil
                try CredentialStore.save(c)
                link = HueBridge(c)
                bridge = .connected(c.name)
                reloadAreas()
            } catch {
                guard !Task.isCancelled else { return }
                pairing = nil
                bridge = .failed(error.localizedDescription)
            }
        }
    }
    /// Suche, Auswahl oder Koppeln abbrechen. Eine Antwort, die noch unterwegs ist, zählt danach nicht mehr.
    func cancelPairing() {
        pairing?.cancel()
        pairing = nil; pairRun += 1
        if link == nil { bridge = .none }
    }
    func forgetBridge() {
        setLampsLive(false)
        CredentialStore.delete()
        link = nil; areas = []; bridge = .none; areaLoad += 1; loadingAreas = false
        selectArea(nil)
    }
    func reloadAreas() { lampError = nil; reloadAreas(thenLamps: false) }
    private func reloadAreas(thenLamps: Bool) {
        guard let link else { return }
        areaLoad += 1
        loadingAreas = true
        let mine = areaLoad, wish = streamWish, locked = lockedNames
        Task {
            do {
                let fresh = try await link.areas(locked: locked)
                // Inzwischen getrennt, neu geladen oder andere Sperrliste? Dann ist dieser Stand veraltet.
                guard mine == areaLoad else { return }
                loadingAreas = false
                areas = fresh
                if selectedArea == nil { selectedAreaID = nil }
                revokeLocked()
                push()
                // Der Bereich wurde in der Hue-App geändert und ist so nicht mehr erlaubt
                if lampsLive {
                    let reason = selectedArea.map(blockReason) ?? "Den gewählten Bereich gibt es auf der Bridge nicht mehr."
                    if let reason { setLampsLive(false); lampError = reason }
                }
                // Nur wenn ausdrücklich gewünscht. Die Freigabe jeder Lampe wird dabei wie immer geprüft.
                if thenLamps, wish == streamWish, !lampsLive, let area = selectedArea, blockReason(area) == nil { setLampsLive(true) }
            } catch { if mine == areaLoad { loadingAreas = false; lampError = error.localizedDescription } }
        }
    }
    /// Gesperrte Lampen verlieren ihre Freigabe. Fällt der Name später weg, muss man sie neu erlauben.
    private func revokeLocked() {
        guard lockedNames.isAnswered else { return }
        let gone = allowedLampIDs.intersection(areas.flatMap(\.lamps).filter(isLocked).map(\.id))
        guard !gone.isEmpty else { return }
        allowedLampIDs.subtract(gone)
        store.set(Array(allowedLampIDs), forKey: "allowedLamps")
    }
}
