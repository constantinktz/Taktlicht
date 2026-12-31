import AVFoundation
import LightCore
import LightModel

// taktlicht <datei> [--json]: spielt eine Audiodatei durch die Engine und zeigt, was sie versteht.
func complain(_ text: String) { FileHandle.standardError.write(Data("taktlicht: \(text)\n".utf8)) }
func fail(_ text: String) -> Never { complain(text); exit(1) }

let args = CommandLine.arguments.dropFirst(), usage = "Aufruf: taktlicht <audiodatei> [--json]"
if args.contains("--help") || args.contains("-h") { print(usage); exit(0) }
let paths = args.filter { $0 != "--json" }
if let odd = paths.first(where: { $0.hasPrefix("--") }) { complain("Unbekannte Option \(odd). \(usage)"); exit(2) }
guard paths.count == 1, let path = paths.first else { complain(paths.isEmpty ? usage : "Nur eine Datei auf einmal. \(usage)"); exit(2) }
let json = args.contains("--json")
let file: AVAudioFile
do { file = try AVAudioFile(forReading: URL(fileURLWithPath: path)) } catch { fail("\(path) lässt sich nicht als Audiodatei öffnen (\(error.localizedDescription))") }
let rate = file.processingFormat.sampleRate
guard rate.isFinite else { fail("\(path) nennt keine gültige Samplerate") }
guard rate >= 4000 else { fail("Samplerate \(Int(rate)) Hz ist zu niedrig, nötig sind mindestens 4000 Hz") }
let block = AVAudioFrameCount(rate / 50)
guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: block) else { fail("Dieses Tonformat wird nicht unterstützt") }
let engine = Engine(sampleRate: rate)
engine.director.channels = (0..<6).map { LightChannel(id: $0, x: Double($0 % 3) - 1, y: $0 < 3 ? 1 : -1, z: $0 < 3 ? -1 : 1, lampIDs: []) }

var hits: [HitKind: [Double]] = [:]
var beats: [Double] = [], downbeats: [Double] = [], jumps: [Double] = [], bpms: [Double] = [], conf: [Double] = []
var sections: [(Double, String)] = []
var lastBeat: Double?, lastJumps = engine.clock.jumps, lastBar = -1, lockedAt: Double?
engine.onHit = { hits[$0.kind, default: []].append($0.time) }

while file.framePosition < file.length {
    do { try file.read(into: buffer, frameCount: block) } catch {
        // Abgeschnittene Datei: mit dem weiterrechnen, was lesbar war
        complain("Datei bricht nach \(String(format: "%.1f", engine.heard)) s ab (\(error.localizedDescription))"); break
    }
    let n = Int(buffer.frameLength), ch = Int(file.processingFormat.channelCount)
    guard n > 0, let d = buffer.floatChannelData else { break }
    let mono = (0..<n).map { i in (0..<ch).reduce(Float(0)) { $0 + d[$1][i] } / Float(ch) }
    mono.withUnsafeBufferPointer { engine.process($0) }
    // Wie bei AirPods: Licht 0,1 s hinter dem Ton
    let t = engine.heard - 0.1
    guard t > 0 else { continue }
    let s = engine.render(at: t), clock = engine.clock
    if clock.jumps != lastJumps { lastJumps = clock.jumps; jumps.append(t); lastBeat = nil }
    if lockedAt == nil, clock.confidence > 0.35 { lockedAt = t }
    if clock.confidence > 0.25 {
        let b = clock.beat(at: t)
        if let last = lastBeat, b.rounded(.down) > last.rounded(.down) {
            let at = clock.time(ofBeat: b.rounded(.down))
            beats.append(at)
            if s.beatInBar == 0, lastBar != 0 { downbeats.append(at) }
            lastBar = s.beatInBar
        }
        lastBeat = max(b, lastBeat ?? b)
    } else { lastBeat = nil }
    bpms.append(clock.bpm); conf.append(Double(clock.confidence))
    if s.section.rawValue != sections.last?.1 { sections.append((t, s.section.rawValue)) }
}

guard !bpms.isEmpty else { fail(engine.received > 0 ? "Datei ist zu kurz zum Auswerten" : "Datei enthält keinen Ton") }

if json {
    func r(_ a: [Double]) -> [Double] { a.map { ($0 * 1000).rounded() / 1000 } }
    let out: [String: Any] = [
        "dauer": engine.heard, "beats": r(beats), "einsen": r(downbeats), "spruenge": r(jumps),
        "bpm": bpms.sorted()[bpms.count / 2], "sicher_ab": lockedAt ?? -1,
        "sicherheit": conf.reduce(0, +) / Double(max(1, conf.count)), "tonart": engine.keyName,
        "kick": r(hits[.kick] ?? []), "snare": r(hits[.snare] ?? []), "hat": r(hits[.hat] ?? []),
        "abschnitte": sections.map { [($0.0 * 10).rounded() / 10, $0.1] as [Any] },
    ]
    print(String(data: try JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]), encoding: .utf8)!)
} else {
    for s in sections { print(String(format: "%6.1f s  %@", s.0, s.1)) }
    print(String(format: "Tempo %.1f BPM, sicher ab %.1f s, %d Sprünge, Tonart %@", bpms.sorted()[bpms.count / 2], lockedAt ?? -1, jumps.count, engine.keyName))
    print("Schläge: Kick \(hits[.kick]?.count ?? 0), Snare \(hits[.snare]?.count ?? 0), Hat \(hits[.hat]?.count ?? 0)")
}
