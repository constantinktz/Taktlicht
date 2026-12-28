import LightModel
import SwiftUI

/// Die letzten 30 Sekunden, fein genug, um der Melodie zu folgen
@MainActor final class History: ObservableObject {
    struct Point {
        var energy: Double, section: LightModel.Section
        /// Tonhöhe der Stimme 0...1, nil = keine Stimme
        var voice: Double?
        var voiceLevel = 0.0
    }
    static let perSecond = 10.0, count = 300
    static var seed: [Point] = []
    @Published private(set) var points: [Point] = History.seed
    private var timer: Timer?

    func run(_ feed: LiveFeed) {
        guard timer == nil, Self.seed.isEmpty else { return }
        points = []
        timer = Timer.scheduledTimer(withTimeInterval: 1 / Self.perSecond, repeats: true) { [weak self, weak feed] _ in
            MainActor.assumeIsolated {
                guard let self, let s = feed?.state else { return }
                self.points.append(Point(energy: s.section == .stille ? 0 : s.energy, section: s.section,
                                         voice: s.voice.presence > 0.3 ? s.voice.pitch : nil, voiceLevel: s.voice.level))
                if self.points.count > Self.count { self.points.removeFirst() }
            }
        }
    }
    func pause() { timer?.invalidate(); timer = nil }
}

struct HistoryStrip: View {
    @ObservedObject var history: History

    var body: some View {
        Canvas { ctx, size in
            let pts = history.points
            guard pts.count > 1 else {
                ctx.draw(Text("Verlauf der letzten 30 Sekunden").font(.system(size: 11)).foregroundStyle(Tone.soft.opacity(0.7)),
                         at: CGPoint(x: size.width / 2, y: size.height / 2))
                return
            }
            let step = size.width / Double(History.count - 1), x0 = size.width - Double(pts.count - 1) * step
            let top = 15.0, floor = size.height
            func at(_ i: Int) -> CGPoint { CGPoint(x: x0 + Double(i) * step, y: floor - (floor - top) * min(1, max(0.02, pts[i].energy))) }

            var i = 0
            while i < pts.count { // zusammenhängende Abschnitte
                var j = i
                while j + 1 < pts.count, pts[j + 1].section == pts[i].section { j += 1 }
                let end = min(pts.count - 1, j + 1)
                var area = Path()
                area.move(to: CGPoint(x: at(i).x, y: floor))
                for k in i...end { area.addLine(to: at(k)) }
                area.addLine(to: CGPoint(x: at(end).x, y: floor)); area.closeSubpath()
                let kind = pts[i].section
                ctx.fill(area, with: .color(tint(kind)))
                if kind != .stille {
                    ctx.fill(Path(CGRect(x: at(i).x, y: 0, width: 1, height: floor)), with: .color(Tone.bone.opacity(kind == .drop ? 0.8 : 0.18)))
                    if at(end).x - at(i).x > 46 {
                        ctx.draw(Text(kind.rawValue).font(.system(size: 10, weight: kind == .drop ? .semibold : .regular)).foregroundStyle(kind == .drop ? Tone.bone : Tone.soft),
                                 at: CGPoint(x: at(i).x + 6, y: 7), anchor: .leading)
                    }
                }
                i = j + 1
            }

            // Stimme als Linie: Höhe = Melodie, Dicke und Deckkraft = wie laut sie singt
            func voice(_ i: Int) -> CGPoint? {
                pts[i].voice.map { CGPoint(x: x0 + Double(i) * step, y: floor - 5 - (floor - top - 10) * min(1, max(0, $0))) }
            }
            var from = 0
            while from < pts.count {
                guard voice(from) != nil else { from += 1; continue }
                var to = from
                while to + 1 < pts.count, voice(to + 1) != nil { to += 1 }
                if to - from > 1 { ribbon(ctx, (from...to).map { (voice($0)!, min(1, max(0, pts[$0].voiceLevel))) }) }
                from = to + 1
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Verlauf der letzten 30 Sekunden")
        .accessibilityValue(history.points.last?.section.rawValue ?? "Noch leer")
    }

    /// Ein zusammenhängendes Band je Gesangsstück, dadurch keine sichtbaren Nähte
    private func ribbon(_ ctx: GraphicsContext, _ line: [(p: CGPoint, loud: Double)]) {
        let first = line[0].p, last = line[line.count - 1].p
        for (extra, color) in [(1.3, Tone.ink), (0.0, Tone.voice)] {
            var upper: [CGPoint] = [], lower: [CGPoint] = []
            for (i, e) in line.enumerated() {
                let a = line[max(0, i - 1)].p, b = line[min(line.count - 1, i + 1)].p
                let dx = b.x - a.x, dy = b.y - a.y, len = max(0.001, hypot(dx, dy)), half = 0.9 + 2.0 * e.loud + extra
                upper.append(CGPoint(x: e.p.x + dy / len * half, y: e.p.y - dx / len * half))
                lower.append(CGPoint(x: e.p.x - dy / len * half, y: e.p.y + dx / len * half))
            }
            let stops = line.map { Gradient.Stop(color: color.opacity(0.35 + 0.65 * $0.loud), location: (($0.p.x - first.x) / max(1, last.x - first.x))) }
            ctx.fill(Path { $0.addLines(upper + lower.reversed()); $0.closeSubpath() },
                     with: .linearGradient(Gradient(stops: stops), startPoint: first, endPoint: CGPoint(x: last.x, y: first.y)))
        }
    }

    private func tint(_ s: LightModel.Section) -> Color {
        switch s {
        case .drop: Tone.bone.opacity(0.85)
        case .aufbau: Tone.bone.opacity(0.52)
        case .groove: Tone.bone.opacity(0.30)
        case .ruhig, .stille: Tone.bone.opacity(0.15)
        }
    }
}
