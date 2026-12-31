import AppKit
import Foundation
import LightModel

/// Meldet das laufende Lied samt Cover und Farben: aus Apple Music direkt, aus allen anderen Apps
/// (YouTube Music, Spotify, Browser) über macOS. Startet nie einen Player von selbst.
public final class NowPlaying {
    /// Kommt immer auf dem Main-Thread. Erst ohne Cover, kurz danach noch einmal mit Cover.
    public var onTrack: ((Track?) -> Void)?

    private static let musicID = "com.apple.Music"
    private let work = DispatchQueue(label: "de.kautz.taktlicht.nowplaying", qos: .utility)
    private var active = false
    private struct Song: Equatable { var title: String, artist: String, album = "", music = true }
    private var current: Song?
    private let system = SystemPlayer()
    private var generation = 0
    private var quitObserver: NSObjectProtocol?

    public init() {}

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
        if let quitObserver { NSWorkspace.shared.notificationCenter.removeObserver(quitObserver) }
    }

    /// Auf dem Main-Thread aufrufen
    public func start() {
        guard !active else { return }
        active = true
        system.onChange = { [weak self] in self?.systemChanged($0) }
        system.start()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(playerChanged(_:)),
            name: Notification.Name("com.apple.Music.playerInfo"), object: nil, suspensionBehavior: .deliverImmediately)
        quitObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == Self.musicID, self?.current?.music == true { self?.show(nil) }
        }
        guard Self.musicRuns else { return }
        work.async { [weak self] in
            guard let out = Self.runScript(Self.infoScript), let text = String(data: out, encoding: .utf8) else { return }
            let parts = text.trimmingCharacters(in: .newlines).components(separatedBy: "\u{1F}")
            guard parts.count == 2, !parts[0].isEmpty else { return }
            DispatchQueue.main.async { if self?.current == nil { self?.show(Song(title: parts[0], artist: parts[1])) } }
        }
    }

    public func stop() {
        guard active else { return }
        active = false
        system.stop()
        generation += 1
        current = nil
        DistributedNotificationCenter.default().removeObserver(self)
        if let quitObserver { NSWorkspace.shared.notificationCenter.removeObserver(quitObserver) }
        quitObserver = nil
    }

    @objc private func playerChanged(_ note: Notification) {
        let info = note.userInfo ?? [:]
        let state = info["Player State"] as? String
        let title = info["Name"] as? String ?? "", artist = info["Artist"] as? String ?? ""
        DispatchQueue.main.async { [weak self] in
            let elsewhere = self?.current?.music == false // Music steht still, das Lied kommt aus einer anderen App
            if state == "Stopped" { if !elsewhere { self?.show(nil) } }
            else if !title.isEmpty, state == "Playing" || !elsewhere { self?.show(Song(title: title, artist: artist)) }
        }
    }

    private func systemChanged(_ s: SystemPlayer.Song) {
        guard s.app != Self.musicID else { return }
        if s.title.isEmpty { if current?.music == false { show(nil) } }
        else if s.playing || current == nil { show(Song(title: s.title, artist: s.artist, album: s.album, music: false)) }
    }

    private func show(_ song: Song?) {
        guard active else { return }
        guard let song else {
            generation += 1
            if current != nil { current = nil; onTrack?(nil) }
            return
        }
        if let current, current == song { return } // Pause und Weiter melden dasselbe Lied
        current = song
        generation += 1
        let mine = generation
        onTrack?(Track(title: song.title, artist: song.artist, artwork: nil, colors: []))
        fetchCover(for: song, generation: mine, attempt: 0)
    }

    private func fetchCover(for song: Song, generation mine: Int, attempt: Int) {
        guard song.music else {
            Task { [weak self] in
                // Kurz warten: Beim Durchskippen soll nicht jedes Lied gesucht werden
                try? await Task.sleep(for: .seconds(attempt == 0 ? 0.6 : 4))
                guard await MainActor.run(body: { [weak self] in self?.active == true && self?.generation == mine }) else { return }
                let art = await CoverSearch.cover(title: song.title, artist: song.artist, album: song.album)
                let colors = art.map(CoverColors.colors(from:)) ?? []
                await MainActor.run { [weak self] in
                    guard let self, self.active, self.generation == mine else { return }
                    if let art, !colors.isEmpty { self.onTrack?(Track(title: song.title, artist: song.artist, artwork: art, colors: colors)) }
                    else if attempt < 1 { self.fetchCover(for: song, generation: mine, attempt: attempt + 1) }
                }
            }
            return
        }
        // Das Cover ist beim Liedwechsel manchmal erst etwas später da
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 0.25 : 1.5)) { [weak self] in
            // Schon übersprungen: Sonst arbeitet die Warteschlange für jedes alte Lied noch ein Skript ab
            guard let self, self.active, self.generation == mine else { return }
            self.work.async { [weak self] in
                guard Self.musicRuns else { return }
                let art = Self.runScript(Self.coverScript).flatMap(Self.decode)
                let colors = art.map(CoverColors.colors(from:)) ?? []
                DispatchQueue.main.async {
                    guard let self, self.active, self.generation == mine else { return }
                    if let art, !colors.isEmpty {
                        self.onTrack?(Track(title: song.title, artist: song.artist, artwork: art, colors: colors))
                    } else if attempt < 2 {
                        self.fetchCover(for: song, generation: mine, attempt: attempt + 1)
                    }
                }
            }
        }
    }

    // MARK: AppleScript

    private static var musicRuns: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: musicID).isEmpty }

    /// Doppelte Absicherung: das Skript fragt selbst noch einmal, ob Music läuft.
    private static let infoScript = """
    if application id "\(musicID)" is running then
        tell application id "\(musicID)"
            if player state is stopped then return ""
            return (name of current track) & (character id 31) & (artist of current track)
        end tell
    end if
    return ""
    """
    private static let coverScript = """
    if application id "\(musicID)" is running then
        tell application id "\(musicID)"
            if (count of artworks of current track) > 0 then return raw data of artwork 1 of current track
        end tell
    end if
    return ""
    """

    /// Eigener Prozess, damit die Oberfläche bei der ersten Freigabe-Abfrage nicht einfriert
    private static func runScript(_ source: String) -> Data? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let limit = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: limit)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        limit.cancel()
        return process.terminationStatus == 0 ? data : nil
    }

    /// osascript gibt Bilddaten als «data tdtaFFD8...» aus
    static func decode(_ output: Data) -> Data? {
        guard let text = String(data: output, encoding: .utf8), let start = text.range(of: "«data "),
              let end = text.range(of: "»", range: start.upperBound..<text.endIndex) else { return nil }
        let hex = Array(text[start.upperBound..<end.lowerBound].utf8.dropFirst(4)) // Typkürzel, 4 Zeichen
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 65...70: return c - 55
            case 97...102: return c - 87
            default: return nil
            }
        }
        guard hex.count >= 16, hex.count % 2 == 0 else { return nil }
        var out = Data(capacity: hex.count / 2)
        for i in stride(from: 0, to: hex.count, by: 2) {
            guard let hi = nibble(hex[i]), let lo = nibble(hex[i + 1]) else { return nil }
            out.append(hi << 4 | lo)
        }
        return out
    }
}
