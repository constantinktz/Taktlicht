import Accelerate
import LightModel
import SwiftUI

/// Blick vom Sofa auf die Fernsehwand, mit den Lampen des gewählten Bereichs.
///
/// Damit das Zeichnen billig bleibt, wird je Lichtpunkt einmal ausgerechnet, wohin sein Licht im Raum fällt.
/// Pro Bild werden diese kleinen Lichtkarten nur noch eingefärbt, addiert und über den fertigen Raum gelegt.
struct RoomView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var feed: LiveFeed

    var body: some View {
        let area = model.selectedArea
        let kinds = Dictionary((area?.lamps ?? []).map { ($0.id, $0.kind) }, uniquingKeysWith: { a, _ in a })
        RoomCanvas(channels: model.channels, kinds: kinds, lamps: feed.state.lamps)
            .accessibilityElement()
            .accessibilityLabel("Vorschau des Raums mit \(area?.lamps.count ?? model.channels.count) Lampen")
            .accessibilityValue(feed.state.section.rawValue)
    }
}

struct RoomCanvas: View {
    var channels: [LightChannel]
    var kinds: [String: LampKind]
    var lamps: [Int: LampColor]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDimFlashingLights) private var dimFlashes
    @Environment(\.displayScale) private var displayScale
    @State private var stage = RoomStage()

    var body: some View {
        Canvas(opaque: true, rendersAsynchronously: false) { ctx, size in
            stage.prepare(channels: channels, kinds: kinds, size: size, scale: displayScale)
            stage.draw(&ctx, size: size, lamps: lamps, calm: reduceMotion || dimFlashes)
        }
    }
}

// MARK: - Geometrie

private typealias V3 = SIMD3<Double>

private enum Room {
    static let halfW = 1.62, halfH = 0.92, farY = 1.12, camY = -2.75, camZ = 0.06
    static let tv = (left: -0.50, right: 0.50, top: 0.36, bottom: -0.20)
    static let board = (half: 0.86, top: -0.56, front: 0.98)
}

private struct Camera: Equatable {
    var w: Double, h: Double
    var focal: Double { min(max(w * 0.60, h * 0.86), h * 0.92) }
    func point(_ p: V3) -> CGPoint {
        let s = scale(p.y)
        return CGPoint(x: w / 2 + s * p.x, y: h * 0.45 - s * (p.z - Room.camZ))
    }
    func scale(_ y: Double) -> Double { focal / max(0.25, y - Room.camY) }
}

/// Ein Gerät im Raum. Ein Lightstrip hat viele Lichtpunkte, bleibt aber ein Gerät.
private struct Fixture {
    var kind: LampKind
    var channels: [Int]
    /// Ort je Lichtpunkt, passend zu `channels`. Bänder: Stützpunkte des Bandes.
    var points: [V3]
    /// Liegt flach (Play Bar) oder hängt an der Seitenwand (-1, 1), 0 = Rückwand oder frei
    var lying = false, side = 0.0
    var center: V3 { points.reduce(V3(0, 0, 0), +) / Double(max(1, points.count)) }
    var isBand: Bool { [.strip, .tvStrip, .tube, .lightChain].contains(kind) }
}

private enum Layout {
    static func place(_ c: LightChannel) -> V3 {
        // Tiefe leicht gestaucht, damit auch Lampen hinten im Raum vor dem Sofa zu sehen sind
        V3(min(1, max(-1, c.x)) * 1.32, -0.55 + (min(1, max(-1, c.y)) + 1) * 0.765, min(1, max(-1, c.z)) * 0.72)
    }

    /// Ohne Angaben von der Bridge: was dort üblicherweise steht
    static func guess(_ c: LightChannel) -> LampKind {
        if c.z > 0.6 { return .pendant }
        if c.y > 0.85, abs(c.x) < 0.38 { return .tvStrip }
        if c.y > 0.4, c.z < 0 { return .playBar }
        return abs(c.x) > 0.7 ? .wall : .bulb
    }

    static func fixtures(_ channels: [LightChannel], _ kinds: [String: LampKind]) -> [Fixture] {
        var order: [String] = [], groups: [String: [LightChannel]] = [:]
        for c in channels {
            let id = c.lampIDs.first ?? "kanal\(c.id)"
            if groups[id] == nil { order.append(id) }
            groups[id, default: []].append(c)
        }
        var out = order.map { id in fixture(kinds[id], groups[id]!) }
        separate(&out)
        return out.sorted { $0.center.y > $1.center.y }
    }

    private static func fixture(_ known: LampKind?, _ group: [LightChannel]) -> Fixture {
        let kind = known ?? guess(group[0])
        var cs = group, p = place(group[0])
        let mid = group.map(place).reduce(V3(0, 0, 0), +) / Double(group.count)
        switch kind {
        case .tvStrip:
            // Als Bogen um den Fernseher: links hoch, oben rüber, rechts runter
            cs.sort { angle($0) < angle($1) }
            let t = Room.tv, y = Room.farY - 0.05, o = 0.026
            let l = t.left - o, r = t.right + o, h = t.top + o, k = 0.05
            let path = [V3(l, y, t.bottom), V3(l, y, h - k), V3(l + k * 0.3, y, h - k * 0.3), V3(l + k, y, h),
                        V3(r - k, y, h), V3(r - k * 0.3, y, h - k * 0.3), V3(r, y, h - k), V3(r, y, t.bottom)]
            return Fixture(kind: kind, channels: cs.map(\.id), points: path)
        case .strip, .tube, .lightChain:
            var pts = cs.map(place)
            let dx = pts.map(\.x).max()! - pts.map(\.x).min()!, dy = pts.map(\.y).max()! - pts.map(\.y).min()!
            let dz = pts.map(\.z).max()! - pts.map(\.z).min()!
            let key: (V3) -> Double = dx >= max(dy, dz) ? { $0.x } : dy >= dz ? { $0.y } : { $0.z }
            let idx = pts.indices.sorted { key(pts[$0]) < key(pts[$1]) }
            cs = idx.map { cs[$0] }; pts = idx.map { pts[$0] }
            if max(dx, dy, dz) < 0.25 { // ein Punkt: Leiste an der nächsten Wand entlang
                let long = kind == .tube ? 0.30 : 0.46
                if abs(mid.x) > 1.05 {
                    let x = (mid.x < 0 ? -1.0 : 1) * (Room.halfW - 0.04)
                    return Fixture(kind: kind, channels: cs.map(\.id), points: [V3(x, mid.y - long, mid.z), V3(x, mid.y + long, mid.z)])
                }
                let y = mid.y > 0.8 ? Room.farY - 0.04 : mid.y
                // Mitten im Raum (hinter Bett oder Sofa) liegt die Leiste am Boden, sonst schwebt sie im Bild
                let z = mid.y < 0.8 && mid.z < 0.2 ? -Room.halfH + 0.03 : mid.z
                let x = min(Room.halfW - long - 0.1, max(-Room.halfW + long + 0.1, mid.x))
                return Fixture(kind: kind, channels: cs.map(\.id), points: [V3(x - long, y, z), V3(x + long, y, z)])
            }
            return Fixture(kind: kind, channels: cs.map(\.id), points: pts)
        case .floorLamp:
            p = mid
            if cs.count > 1 {
                cs.sort { $0.z < $1.z }
                return Fixture(kind: kind, channels: cs.map(\.id), points: cs.indices.map {
                    V3(p.x, p.y, -0.74 + 0.86 * Double($0) / Double(cs.count - 1))
                })
            }
            p.z = max(-0.15, min(0.25, p.z))
        case .playBar:
            p = mid
            let lying = p.z < -0.12
            if lying {
                let onBoard = p.y > 0.6 && abs(p.x) < Room.board.half
                p.z = onBoard ? Room.board.top + 0.05 : -Room.halfH + 0.06
                if onBoard { p.y = Room.board.front }
            }
            return Fixture(kind: kind, channels: cs.map(\.id), points: cs.map { _ in p }, lying: lying)
        case .pendant: p = mid; p.z = min(0.52, max(0.30, p.z))
        case .ceiling: p = mid; p.z = Room.halfH - 0.03
        case .spot: p = mid; if p.z > 0.1 { p.z = Room.halfH - 0.06 }
        case .wall:
            p = mid
            if abs(p.x) > 0.75 {
                let s = p.x < 0 ? -1.0 : 1
                p.x = s * (Room.halfW - 0.05); p.z = max(-0.3, p.z)
                return Fixture(kind: kind, channels: cs.map(\.id), points: cs.map { _ in p }, side: s)
            }
            p.y = Room.farY - 0.05
        case .tableLamp:
            p = mid
            if p.y > 0.6, abs(p.x) < Room.board.half { p.z = Room.board.top + 0.06; p.y = Room.board.front }
        case .bulb: p = mid
        }
        return Fixture(kind: kind, channels: cs.map(\.id), points: cs.map { _ in p })
    }

    /// Links unten = 0, im Uhrzeigersinn über oben nach rechts unten = 1
    private static func angle(_ c: LightChannel) -> Double { atan2(c.x, c.z + 0.35 * (1 - abs(c.x))) }

    /// Punkt bei Anteil `t` der Weglänge
    static func at(_ path: [V3], _ t: Double) -> V3 {
        let lengths = zip(path, path.dropFirst()).map { len($1 - $0) }
        var rest = t * lengths.reduce(0, +)
        for (i, l) in lengths.enumerated() {
            if rest <= l || i == lengths.count - 1 { return path[i] + (path[i + 1] - path[i]) * (l > 0 ? min(1, rest / l) : 0) }
            rest -= l
        }
        return path[0]
    }

    static func len(_ v: V3) -> Double { (v * v).sum().squareRoot() }

    /// Dicht stehende Lampen auseinanderrücken, bis jede einzeln zu erkennen ist
    private static func separate(_ f: inout [Fixture]) {
        let cam = Camera(w: 1, h: 0.8)
        for _ in 0..<12 {
            var moved = false
            for i in f.indices where !f[i].isBand {
                for j in f.indices where j > i && !f[j].isBand {
                    let a = cam.point(f[i].center), b = cam.point(f[j].center)
                    let need = 0.13 * (cam.scale(f[i].center.y) + cam.scale(f[j].center.y))
                    let gap = hypot(b.x - a.x, (b.y - a.y) * 0.7)
                    guard gap < need else { continue }
                    let dir = b.x == a.x ? (j % 2 == 0 ? 1.0 : -1) : (b.x > a.x ? 1.0 : -1)
                    let step = (need - gap) * 0.55 / cam.scale(f[i].center.y)
                    shift(&f[i], -dir * step); shift(&f[j], dir * step)
                    moved = true
                }
            }
            if !moved { return }
        }
    }
    private static func shift(_ f: inout Fixture, _ dx: Double) {
        guard f.side == 0 else { return }
        let x = min(1.46, max(-1.46, f.center.x + dx)) - f.center.x
        for k in f.points.indices { f.points[k].x += x }
    }
}

// MARK: - Bühne: rechnet einmal vor, zeichnet dann billig

private final class RoomStage {
    private struct Key: Equatable { var channels: [LightChannel], kinds: [String: LampKind], w: Double, h: Double }
    private var key: Key?
    private var cam = Camera(w: 1, h: 1)
    private var fixtures: [Fixture] = []
    private var walls: CGImage?, wallsFor: (CGSize, CGFloat) = (.zero, 0)

    private var mw = 0, mh = 0
    private var maps: [Int: [Float]] = [:]
    private var ambient: [[Float]] = []
    private static let curve: [UInt8] = (0..<4096).map { i in // Belichtung und Bildschirmkurve in einem
        UInt8((pow(1 - exp(-Double(i) / 4096 * 5), 1 / 2.2) * 255).rounded())
    }

    func prepare(channels: [LightChannel], kinds: [String: LampKind], size: CGSize, scale: CGFloat) {
        guard size.width > 20, size.height > 20 else { return }
        if wallsFor.0 != size || wallsFor.1 != scale {
            wallsFor = (size, scale)
            cam = Camera(w: size.width, h: size.height)
            walls = Backdrop.image(cam, scale: scale)
        }
        // Die Lichtkarten hängen nur vom Seitenverhältnis ab
        let k = Key(channels: channels, kinds: kinds, w: (size.width / size.height * 60).rounded(), h: 1)
        guard k != key else { return }
        key = k
        fixtures = Layout.fixtures(channels, kinds)
        buildMaps(aspect: size.width / size.height)
    }

    private func buildMaps(aspect: Double) {
        mh = 180; mw = max(40, Int((Double(mh) * aspect).rounded()))
        let c = Camera(w: aspect, h: 1), count = mw * mh
        typealias Hit = (p: V3, n: V3)
        func look(_ i: Double, _ j: Double) -> Hit {
            let px = i / Double(mh), py = j / Double(mh)
            let dx = (px - c.w / 2) / c.focal, dz = -(py - 0.45) / c.focal
            var t = Room.farY - Room.camY, n = V3(0, -1, 0)
            if dx != 0, Room.halfW / abs(dx) < t { t = Room.halfW / abs(dx); n = V3(dx > 0 ? -1 : 1, 0, 0) }
            let zt = dz > 0 ? (Room.halfH - Room.camZ) / dz : dz < 0 ? (-Room.halfH - Room.camZ) / dz : .infinity
            if zt < t { t = zt; n = V3(0, 0, dz > 0 ? -1 : 1) }
            return (V3(dx * t, Room.camY + t, Room.camZ + dz * t), n)
        }
        var hits = [V3](repeating: V3(0, 0, 0), count: count), normals = hits
        // Wo zwei Flächen aneinanderstoßen, mehrere Blicke je Punkt mitteln. Sonst entstehen beim Vergrößern Treppen.
        var edges: [Int: [Hit]] = [:]
        for j in 0..<mh {
            for i in 0..<mw {
                let x = Double(i) + 0.5, y = Double(j) + 0.5, h = look(x, y)
                hits[j * mw + i] = h.p; normals[j * mw + i] = h.n
                guard [(-0.9, -0.9), (0.9, -0.9), (-0.9, 0.9), (0.9, 0.9)].contains(where: { look(x + $0.0, y + $0.1).n != h.n }) else { continue }
                edges[j * mw + i] = (0..<16).map { look(x - 0.9 + 0.6 * Double($0 % 4), y - 0.9 + 0.6 * Double($0 / 4)) }
            }
        }
        maps = [:]
        for f in fixtures {
            for (n, id) in f.channels.enumerated() {
                let sources = Self.sources(f, n)
                var m = [Float](repeating: 0, count: count)
                for k in 0..<count {
                    func light(_ p: V3, _ n: V3) -> Double {
                        var e = 0.0
                        for s in sources {
                            let d = p - s, r2 = (d * d).sum() + 0.012, r = r2.squareRoot(), u = d / r
                            e += Self.lobe(f, u) * (0.10 + 0.90 * max(0, -(u * n).sum())) / r2
                        }
                        return e / Double(sources.count)
                    }
                    let e = edges[k].map { list in list.reduce(0) { $0 + light($1.p, $1.n) } / Double(list.count) } ?? light(hits[k], normals[k])
                    m[k] = Float(0.40 * e + 0.006)
                }
                maps[id] = m
            }
        }
        // Restlicht der Nacht und Mond durchs Fenster
        var night = [Float](repeating: 0, count: count)
        for k in 0..<count {
            night[k] = 0.0045
            let p = hits[k]
            if normals[k].z > 0.5 {
                let u = p.x - (0.55 - p.y) * 0.33
                if p.y < 0.55, p.y > -0.35, (u > -0.95 && u < -0.55) || (u > -0.49 && u < -0.09) { night[k] += 0.013 }
            }
        }
        ambient = [Float(0.72), 0.86, 1.15].map { vDSP.multiply($0, night) }
    }

    /// Lichtpunkte eines Kanals. Bänder leuchten auf ihrer ganzen Strecke.
    private static func sources(_ f: Fixture, _ n: Int) -> [V3] {
        if f.isBand {
            let c = Double(f.channels.count)
            return (0..<5).map { Layout.at(f.points, (Double(n) + (Double($0) + 0.5) / 5) / c) + V3(0, f.kind == .tvStrip ? -0.03 : -0.02, 0) }
        }
        let p = f.points[min(n, f.points.count - 1)]
        if f.kind == .playBar { return [-0.08, 0, 0.08].map { f.lying ? p + V3($0, 0, 0.03) : p + V3(0, 0, $0) } }
        return [p]
    }

    /// Wohin die Bauform ihr Licht schickt
    private static func lobe(_ f: Fixture, _ u: V3) -> Double {
        switch f.kind {
        case .spot: return 0.05 + 3.4 * pow(max(0, f.center.z > 0 ? -u.z : u.y), 5)
        case .ceiling: return u.z < 0 ? 0.35 + 1.1 * -u.z : 0.5
        case .pendant: return 0.35 + 1.3 * max(0, -u.z)
        case .wall: return 0.12 + 2.0 * u.z * u.z
        case .playBar: return f.center.y > 0.3 ? 0.25 + 1.6 * max(0, u.y) + 0.4 * max(0, u.z) : 0.8
        case .floorLamp: return f.channels.count > 1 ? 0.9 : 0.35 + 1.2 * abs(u.z)
        case .tableLamp: return 0.6 + 0.9 * max(0, u.z)
        default: return 1
        }
    }

    // MARK: Pro Bild

    func draw(_ ctx: inout GraphicsContext, size: CGSize, lamps: [Int: LampColor], calm: Bool) {
        let frame = CGRect(origin: .zero, size: size)
        guard mw > 0, let light = lightImage(lamps, calm), let walls else { return }
        ctx.draw(Image(decorative: light, scale: 1).interpolation(.high), in: frame)
        ctx.blendMode = .multiply
        ctx.draw(Image(decorative: walls, scale: 1), in: frame)
        ctx.blendMode = .normal
        for f in fixtures {
            let lit = f.channels.map { id -> (RGB, Double) in
                let l = lamps[id] ?? .off
                return (l.hue, Self.steady(l.brightness, calm))
            }
            FixturePainter(ctx: ctx, cam: cam).paint(f, lit)
        }
    }

    private static func steady(_ b: Double, _ calm: Bool) -> Double { calm && b > 0 ? 0.25 + 0.35 * b : b }

    private func lightImage(_ lamps: [Int: LampColor], _ calm: Bool) -> CGImage? {
        let count = mw * mh
        var sum = ambient
        for (id, map) in maps {
            guard let l = lamps[id], l.brightness > 0.004 else { continue }
            let hue = l.hue, power = pow(Self.steady(l.brightness, calm), 2.0) // Auge und Bildschirm sind nicht linear
            for (k, v) in [hue.r, hue.g, hue.b].enumerated() where v > 0.02 {
                var a = Float(pow(v, 2.2) * power)
                map.withUnsafeBufferPointer { m in
                    sum[k].withUnsafeMutableBufferPointer { s in
                        vDSP_vsma(m.baseAddress!, 1, &a, s.baseAddress!, 1, s.baseAddress!, 1, vDSP_Length(count))
                    }
                }
            }
        }
        var bytes = [UInt8](repeating: 255, count: count * 4)
        bytes.withUnsafeMutableBufferPointer { out in
            Self.curve.withUnsafeBufferPointer { curve in
                for k in 0..<3 {
                    sum[k].withUnsafeBufferPointer { s in
                        for i in 0..<count { out[i * 4 + k] = curve[min(4095, Int(s[i] * 819.2))] }
                    }
                }
            }
        }
        guard let data = CGDataProvider(data: Data(bytes) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: mw, height: mh, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: mw * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

// MARK: - Lampen

private struct FixturePainter {
    let ctx: GraphicsContext, cam: Camera
    private let shell = Color(red: 0.030, green: 0.029, blue: 0.031)

    /// Leuchtfläche: dunkles Glas, das mit der Helligkeit erst farbig, dann fast weiß wird
    private func glass(_ c: RGB, _ b: Double) -> Color {
        let k = min(1, b * 1.15), white = 0.62 * k * k
        func f(_ v: Double) -> Double { 0.085 * (1 - k) + (v + (1 - v) * white) * k }
        return Color(RGB(f(c.r), f(c.g), f(c.b)))
    }

    private func halo(_ p: CGPoint, _ r: Double, _ c: RGB, _ b: Double) {
        guard b > 0.03 else { return }
        var g = ctx
        g.blendMode = .plusLighter
        let a = pow(b, 1.4)
        g.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)),
               with: .radialGradient(Gradient(colors: [Color(c, opacity: 0.8 * a), Color(c, opacity: 0.22 * a), Color(c, opacity: 0)]),
                                     center: p, startRadius: 0, endRadius: r))
    }

    private func rect(_ p: CGPoint, _ w: Double, _ h: Double) -> CGRect { CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h) }
    private func line(_ a: CGPoint, _ b: CGPoint, _ w: Double) {
        ctx.stroke(Path { $0.move(to: a); $0.addLine(to: b) }, with: .color(shell), style: .init(lineWidth: w, lineCap: .round))
    }

    func paint(_ f: Fixture, _ lit: [(RGB, Double)]) {
        guard let first = lit.first else { return }
        if f.isBand { return band(f, lit) }
        // Mehrere Kanäle an einem Punkt: der hellste zählt
        let (c, b) = lit.max { $0.1 < $1.1 } ?? first
        let p = cam.point(f.center), s = cam.scale(f.center.y)
        let glow = glass(c, b)
        switch f.kind {
        case .playBar:
            halo(p, s * 0.24, c, b * 0.8)
            let long = s * 0.27, thin = s * 0.050
            let body = f.lying ? rect(p, long, thin) : rect(p, thin, long)
            ctx.fill(Path(roundedRect: body.insetBy(dx: -1.5, dy: -1.5), cornerRadius: thin * 0.5), with: .color(shell))
            ctx.fill(Path(roundedRect: body.insetBy(dx: thin * 0.16, dy: thin * 0.16), cornerRadius: thin * 0.34), with: .color(glow))
            if f.lying { // zwei kleine Füße
                for x in [-0.32, 0.32] { ctx.fill(Path(rect(CGPoint(x: p.x + x * long, y: p.y + thin * 0.72), long * 0.13, thin * 0.34)), with: .color(shell)) }
            }
        case .floorLamp:
            let foot = cam.point(V3(f.center.x, f.center.y, -Room.halfH))
            ctx.fill(Path(ellipseIn: rect(foot, s * 0.17, s * 0.036)), with: .color(shell))
            if f.points.count > 1 { // Signe: Lichtsäule mit Verlauf
                let low = cam.point(f.points.first!), top = cam.point(f.points.last!)
                line(foot, low, 3)
                halo(p, s * 0.36, c, b * 0.6)
                let column = CGRect(x: p.x - s * 0.017, y: top.y, width: s * 0.034, height: low.y - top.y)
                ctx.fill(Path(roundedRect: column.insetBy(dx: -1.5, dy: -1.5), cornerRadius: s * 0.02), with: .color(shell))
                ctx.fill(Path(roundedRect: column, cornerRadius: s * 0.017),
                         with: .linearGradient(Gradient(colors: lit.map { glass($0.0, $0.1) }), startPoint: low, endPoint: top))
            } else { // Stange mit Schirm
                line(foot, p, 2.5)
                halo(p, s * 0.26, c, b)
                shade(p, top: s * 0.10, bottom: s * 0.19, height: s * 0.15, glow)
            }
        case .pendant:
            line(cam.point(V3(f.center.x, f.center.y, Room.halfH)), p, 1.5)
            halo(CGPoint(x: p.x, y: p.y + s * 0.03), s * 0.25, c, b)
            shade(p, top: s * 0.05, bottom: s * 0.21, height: s * 0.10, shell)
            ctx.fill(Path(ellipseIn: rect(CGPoint(x: p.x, y: p.y + s * 0.052), s * 0.19, s * 0.040)), with: .color(glow))
        case .ceiling:
            halo(p, s * 0.32, c, b * 0.8)
            ctx.fill(Path(ellipseIn: rect(p, s * 0.40, s * 0.095)), with: .color(shell))
            ctx.fill(Path(ellipseIn: rect(CGPoint(x: p.x, y: p.y + s * 0.010), s * 0.36, s * 0.072)), with: .color(glow))
        case .spot:
            let down = f.center.z > 0
            halo(CGPoint(x: p.x, y: p.y + (down ? s * 0.05 : 0)), s * 0.16, c, b)
            if down { // Lichtkegel in der Luft
                var g = ctx
                g.blendMode = .plusLighter
                let end = p.y + s * 0.62, a = 0.20 * b * b
                g.fill(Path { q in
                    q.move(to: CGPoint(x: p.x - s * 0.03, y: p.y + s * 0.05)); q.addLine(to: CGPoint(x: p.x + s * 0.03, y: p.y + s * 0.05))
                    q.addLine(to: CGPoint(x: p.x + s * 0.17, y: end)); q.addLine(to: CGPoint(x: p.x - s * 0.17, y: end)); q.closeSubpath()
                }, with: .linearGradient(Gradient(colors: [Color(c, opacity: a), Color(c, opacity: 0)]), startPoint: p, endPoint: CGPoint(x: p.x, y: end)))
            }
            ctx.fill(Path(roundedRect: rect(p, s * 0.085, s * 0.105), cornerRadius: 2), with: .color(shell))
            ctx.fill(Path(ellipseIn: rect(CGPoint(x: p.x, y: p.y + s * 0.050), s * 0.078, s * 0.030)), with: .color(glow))
        case .wall:
            halo(CGPoint(x: p.x, y: p.y - s * 0.09), s * 0.17, c, b)
            halo(CGPoint(x: p.x, y: p.y + s * 0.09), s * 0.17, c, b)
            let w = s * (f.side == 0 ? 0.085 : 0.055)
            ctx.fill(Path(roundedRect: rect(p, w, s * 0.17), cornerRadius: 3), with: .color(shell))
            for y in [-0.085, 0.085] { ctx.fill(Path(ellipseIn: rect(CGPoint(x: p.x, y: p.y + y * s), w, s * 0.024)), with: .color(glow)) }
        case .tableLamp: // Schale wie Hue Go oder Bloom
            halo(p, s * 0.21, c, b)
            let r = s * 0.075
            ctx.fill(Path { q in
                q.addArc(center: CGPoint(x: p.x, y: p.y - r * 0.25), radius: r, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
                q.closeSubpath()
            }, with: .color(glow))
            ctx.fill(Path(ellipseIn: rect(CGPoint(x: p.x, y: p.y - r * 0.25), r * 2, r * 0.5)), with: .color(glass(c, min(1, b * 1.3))))
            ctx.fill(Path(ellipseIn: rect(CGPoint(x: p.x, y: p.y + r * 0.86), r * 1.1, r * 0.22)), with: .color(shell))
        default: // Birne mit Fassung, oben hängend, sonst stehend
            let up = f.center.z > 0.1, r = s * 0.058, d = up ? -1.0 : 1
            halo(p, s * 0.22, c, b)
            ctx.fill(Path(roundedRect: rect(CGPoint(x: p.x, y: p.y + d * r * 1.35), r * 0.85, r * 0.95), cornerRadius: 2), with: .color(shell))
            ctx.fill(Path(ellipseIn: rect(p, r * 2, r * 2)), with: .color(glow))
        }
    }

    private func shade(_ p: CGPoint, top: Double, bottom: Double, height: Double, _ color: Color) {
        let path = Path { q in
            q.move(to: CGPoint(x: p.x - top / 2, y: p.y - height / 2)); q.addLine(to: CGPoint(x: p.x + top / 2, y: p.y - height / 2))
            q.addLine(to: CGPoint(x: p.x + bottom / 2, y: p.y + height / 2)); q.addLine(to: CGPoint(x: p.x - bottom / 2, y: p.y + height / 2))
            q.closeSubpath()
        }
        ctx.stroke(path, with: .color(shell), lineWidth: 2)
        ctx.fill(path, with: .color(color))
    }

    /// Durchgehendes Band. Farben laufen zwischen den Lichtpunkten weich ineinander.
    private func band(_ f: Fixture, _ lit: [(RGB, Double)]) {
        func mix(_ t: Double) -> (RGB, Double) {
            guard lit.count > 1 else { return lit[0] }
            let x = min(Double(lit.count) - 1, max(0, t * Double(lit.count) - 0.5)), i = min(lit.count - 2, Int(x)), k = x - Double(i)
            let a = lit[i], b = lit[i + 1]
            func m(_ u: Double, _ v: Double) -> Double { u + (v - u) * k }
            return (RGB(m(a.0.r, b.0.r), m(a.0.g, b.0.g), m(a.0.b, b.0.b)), m(a.1, b.1))
        }
        let s = cam.scale(f.center.y)
        if f.kind == .lightChain { return chain(f, s, mix) }

        let steps = lit.count == 1 ? 1 : lit.count * 2
        let ts = (0...steps).map { Double($0) / Double(steps) }
        let pts = f.points.map(cam.point), line = Path { $0.addLines(pts) }
        /// Ein Farbverlauf für den ganzen Strich, dadurch keine Nahtstellen
        func shading(_ color: (RGB, Double) -> Color) -> GraphicsContext.Shading {
            let colors = ts.map { t -> Color in let m = mix(t); return color(m.0, m.1) }
            guard f.kind == .tvStrip else {
                return .linearGradient(Gradient(stops: zip(colors, ts).map { .init(color: $0, location: $1) }), startPoint: pts.first!, endPoint: pts.last!)
            }
            // Rund um den Fernseher: Farbe nach Winkel, beginnend unten in der Mitte
            let t = Room.tv, mid = cam.point(V3((t.left + t.right) / 2, f.points[0].y, (t.top + t.bottom) / 2))
            var stops = zip(colors, ts).map { c, u -> Gradient.Stop in
                let q = cam.point(Layout.at(f.points, u))
                let turn = (atan2(q.y - mid.y, q.x - mid.x) - .pi / 2) / (2 * .pi)
                return .init(color: c, location: turn < 0 ? turn + 1 : turn)
            }
            stops.sort { $0.location < $1.location }
            return .conicGradient(Gradient(stops: stops), center: mid, angle: .degrees(90))
        }
        let core = f.kind == .tube ? max(5, s * 0.040) : max(2.5, s * 0.014)
        if f.kind == .tube { ctx.stroke(line, with: .color(shell), style: .init(lineWidth: core + 4, lineCap: .round)) }
        // Schein in der Luft. Am Fernseher reicht das Licht auf der Wand, sonst liefe er über den Bildschirm.
        if f.kind != .tvStrip, lit.contains(where: { $0.1 > 0.05 }) {
            var g = ctx
            g.blendMode = .plusLighter
            g.addFilter(.blur(radius: s * 0.030))
            g.stroke(line, with: shading { Color($0, opacity: 0.75 * pow($1, 1.4)) }, style: .init(lineWidth: core + s * 0.045, lineCap: .round))
        }
        // Das Band selbst ist immer heller als die Wand, die es anstrahlt
        ctx.stroke(line, with: shading { glass($0, pow($1, 0.45)) }, style: .init(lineWidth: core, lineCap: .round, lineJoin: .round))
    }

    /// Lichterkette: dünnes Kabel mit einzelnen Birnchen
    private func chain(_ f: Fixture, _ s: Double, _ mix: (Double) -> (RGB, Double)) {
        let n = 15
        let pts = (0...n).map { i -> CGPoint in
            let t = Double(i) / Double(n)
            var v = Layout.at(f.points, t)
            v.z -= 0.06 * abs(sin(t * .pi * 3))
            return cam.point(v)
        }
        ctx.stroke(Path { $0.addLines(pts) }, with: .color(shell), lineWidth: 1)
        for (i, p) in pts.enumerated() {
            let (c, b) = mix(Double(i) / Double(n))
            halo(p, s * 0.05, c, b)
            ctx.fill(Path(ellipseIn: rect(p, s * 0.024, s * 0.024)), with: .color(glass(c, b)))
        }
    }
}

// MARK: - Der leere Raum, einmal je Fenstergröße

private enum Backdrop {
    static func image(_ cam: Camera, scale: CGFloat) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let g = CGContext(data: nil, width: Int(cam.w * scale), height: Int(cam.h * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        g.translateBy(x: 0, y: cam.h * scale); g.scaleBy(x: scale, y: -scale)
        func color(_ r: Double, _ gr: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(srgbRed: r, green: gr, blue: b, alpha: a) }
        func poly(_ pts: [V3]) -> CGPath { let p = CGMutablePath(); p.addLines(between: pts.map(cam.point)); p.closeSubpath(); return p }
        func fill(_ p: CGPath, _ c: CGColor) { g.addPath(p); g.setFillColor(c); g.fillPath() }
        let W = Room.halfW, H = Room.halfH, F = Room.farY, N = -2.35

        fill(CGPath(rect: CGRect(x: 0, y: 0, width: cam.w, height: cam.h), transform: nil), color(0.3, 0.3, 0.3))
        fill(poly([V3(-W, F, H), V3(W, F, H), V3(W, N, H), V3(-W, N, H)]), color(0.70, 0.69, 0.68))
        for s in [-1.0, 1] { fill(poly([V3(s * W, F, -H), V3(s * W, F, H), V3(s * W, N, H), V3(s * W, N, -H)]), color(0.72, 0.70, 0.69)) }
        fill(poly([V3(-W, F, -H), V3(W, F, -H), V3(W, F, H), V3(-W, F, H)]), color(0.84, 0.82, 0.80))

        // Dielen, jede etwas anders
        let boards = 18
        for i in 0..<boards {
            let a = -W + 2 * W * Double(i) / Double(boards), b = a + 2 * W / Double(boards)
            let v = 0.055 * sin(Double(i) * 12.9898).truncatingRemainder(dividingBy: 1)
            fill(poly([V3(a, F, -H), V3(b, F, -H), V3(b, N, -H), V3(a, N, -H)]), color(0.52 + v, 0.44 + v, 0.37 + v))
            g.addPath(poly([V3(a, F, -H), V3(a, N, -H)])); g.setStrokeColor(color(0, 0, 0, 0.30)); g.setLineWidth(1); g.strokePath()
        }
        let rug = poly([V3(-0.88, 0.62, -H), V3(0.88, 0.62, -H), V3(0.88, -0.5, -H), V3(-0.88, -0.5, -H)])
        fill(rug, color(0.38, 0.37, 0.38))
        g.addPath(rug); g.setStrokeColor(color(0, 0, 0, 0.35)); g.setLineWidth(1); g.strokePath()

        // Kanten und Sockelleiste
        g.setStrokeColor(color(0, 0, 0, 0.32)); g.setLineWidth(1.5)
        for (x, z) in [(-W, -H), (W, -H), (-W, H), (W, H)] { g.move(to: cam.point(V3(x, F, z))); g.addLine(to: cam.point(V3(x, N, z))) }
        g.addPath(poly([V3(-W, F, -H), V3(W, F, -H), V3(W, F, H), V3(-W, F, H)]))
        g.strokePath()
        fill(poly([V3(-W, F, -H), V3(W, F, -H), V3(W, F, -H + 0.06), V3(-W, F, -H + 0.06)]), color(0.62, 0.60, 0.58))

        // Sideboard und Fernseher
        let B = Room.board, y = B.front
        fill(poly([V3(-B.half, y, -H + 0.04), V3(B.half, y, -H + 0.04), V3(B.half, y, B.top), V3(-B.half, y, B.top)]), color(0.23, 0.19, 0.16))
        fill(poly([V3(-B.half, y, B.top), V3(B.half, y, B.top), V3(B.half, F, B.top), V3(-B.half, F, B.top)]), color(0.36, 0.30, 0.25))
        g.setStrokeColor(color(0, 0, 0, 0.45)); g.setLineWidth(1)
        for x in [-B.half / 3, B.half / 3] { g.move(to: cam.point(V3(x, y, -H + 0.04))); g.addLine(to: cam.point(V3(x, y, B.top))) }
        g.strokePath()
        let t = Room.tv
        let a = cam.point(V3(t.left, F - 0.06, t.top)), e = cam.point(V3(t.right, F - 0.06, t.bottom))
        let screen = CGPath(roundedRect: CGRect(x: a.x, y: a.y, width: e.x - a.x, height: e.y - a.y), cornerWidth: 3, cornerHeight: 3, transform: nil)
        fill(screen, color(0.055, 0.055, 0.06))
        g.addPath(screen); g.setStrokeColor(color(0.20, 0.20, 0.21)); g.setLineWidth(1); g.strokePath()

        // Sofalehne im Vordergrund
        let w = cam.w, h = cam.h, dark = color(0.045, 0.042, 0.041)
        for r in [CGRect(x: w * 0.27, y: h * 0.90, width: w * 0.46, height: h * 0.3), CGRect(x: w * 0.235, y: h * 0.935, width: w * 0.065, height: h * 0.3),
                  CGRect(x: w * 0.70, y: h * 0.935, width: w * 0.065, height: h * 0.3)] {
            fill(CGPath(roundedRect: r, cornerWidth: 14, cornerHeight: 14, transform: nil), dark)
        }
        return g.makeImage()
    }
}
