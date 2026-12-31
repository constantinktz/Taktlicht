import Foundation

/// Was macOS selbst als laufendes Lied kennt, egal aus welcher App: YouTube Music, Spotify, Browser.
/// Apple gibt das nur eigenen Programmen, deshalb fragt ein kleines osascript und meldet jede Sekunde eine Zeile.
final class SystemPlayer {
    struct Song: Decodable, Equatable { var app = "", playing = false, title = "", artist = "", album = "" }
    /// Nur bei Änderungen, auf dem Main-Thread
    var onChange: ((Song) -> Void)?

    private let command: [String], retry: Double, silence: Double, stable: Double
    private var process: Process?, pending = Data(), last: Song?, failures = 0, active = false
    private var started = DispatchTime.now(), heard = DispatchTime.now()

    /// Sekunden: `retry` bis zum neuen Versuch, `silence` ohne Zeile gilt als hängend, `stable` Laufzeit löscht alte Fehlversuche
    init(command: [String] = ["/usr/bin/osascript", "-l", "JavaScript", "-e", SystemPlayer.script],
         retry: Double = 10, silence: Double = 30, stable: Double = 60) {
        self.command = command; self.retry = retry; self.silence = silence; self.stable = stable
    }

    deinit { if process?.isRunning == true { process?.terminate() } }

    func start() {
        guard !active else { return }
        active = true
        launch()
    }

    private func launch() {
        guard active, process == nil else { return }
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: command[0])
        p.arguments = Array(command.dropFirst())
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        // p nur schwach: Sonst hält sich der Prozess über Pipe und Handler selbst fest
        pipe.fileHandleForReading.readabilityHandler = { [weak self, weak p] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { if let self, let p, self.process === p { self.receive(d) } }
        }
        p.terminationHandler = { [weak self] p in
            DispatchQueue.main.async { if let self, self.process === p { self.ended() } }
        }
        process = p; pending = Data(); started = .now(); heard = started
        do { try p.run() } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            ended()
            return
        }
        guardSilence(p)
    }

    private func ended() {
        process = nil
        if DispatchTime.now() > started + stable { failures = 0 }
        failures += 1
        guard failures < 4 else {
            // Aufgegeben: Sonst bliebe das letzte Lied mit seinen Farben für immer stehen
            if last != nil { last = nil; onChange?(Song()) }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + retry) { [weak self] in self?.launch() }
    }

    /// Das Skript schreibt jede Sekunde. Bleibt es lange still, hängt es: beenden, `ended` startet es neu.
    private func guardSilence(_ p: Process) {
        DispatchQueue.main.asyncAfter(deadline: .now() + silence / 2) { [weak self, weak p] in
            guard let self, let p, self.process === p else { return }
            if DispatchTime.now() > self.heard + self.silence { if p.isRunning { p.terminate() } } else { self.guardSilence(p) }
        }
    }

    func stop() {
        let p = process
        active = false
        process = nil; pending = Data(); last = nil; failures = 0
        if p?.isRunning == true { p?.terminate() }
    }

    func receive(_ d: Data) {
        heard = .now()
        pending.append(d)
        while let end = pending.firstIndex(of: 10) {
            let line = Data(pending[pending.startIndex..<end])
            pending = Data(pending[pending.index(after: end)...])
            guard let song = try? JSONDecoder().decode(Song.self, from: line), song != last else { continue }
            last = song
            onChange?(song)
        }
    }

    /// Endet von selbst, wenn Taktlicht weg ist: dann schlägt das Schreiben fehl.
    private static let script = """
    ObjC.import('Foundation');
    $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/').load;
    const R = $.NSClassFromString('MRNowPlayingRequest'), out = $.NSFileHandle.fileHandleWithStandardOutput;
    const s = (f) => { try { return ObjC.unwrap(f()) || '' } catch (e) { return '' } };
    while (true) {
      const p = R.localNowPlayingPlayerPath, i = R.localNowPlayingItem;
      const g = (k) => String(s(() => i.nowPlayingInfo.valueForKey('kMRMediaRemoteNowPlayingInfo' + k)));
      const o = { app: s(() => p.client.parentApplicationBundleIdentifier) || s(() => p.client.bundleIdentifier),
                  playing: !!R.localIsPlaying, title: g('Title'), artist: g('Artist'), album: g('Album') };
      out.writeData($(JSON.stringify(o) + '\\n').dataUsingEncoding($.NSUTF8StringEncoding));
      delay(1);
    }
    """
}
