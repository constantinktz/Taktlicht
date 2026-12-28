import Foundation

/// Kleiner Drumcomputer: baut Testlieder, bei denen jeder Schlag bekannt ist.
struct Synth {
    let sr = 48000.0
    var audio: [Float]
    var kicks: [Double] = [], snares: [Double] = []
    private var seed: UInt64 = 42

    init(seconds: Double) { audio = [Float](repeating: 0, count: Int(seconds * 48000)) }

    private mutating func noise() -> Float {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Float(Int64(bitPattern: seed) >> 40) / Float(1 << 23)
    }
    private mutating func add(_ t: Double, _ len: Double, _ f: (Double) -> Float) {
        let start = Int(t * sr)
        for i in 0..<Int(len * sr) where start + i < audio.count && start + i >= 0 { audio[start + i] += f(Double(i) / sr) }
    }
    mutating func kick(_ t: Double, _ g: Float = 0.7) {
        kicks.append(t)
        add(t, 0.35) { x in g * Float(exp(-x / 0.12) * sin(2 * .pi * (48 * x + 100 * 0.03 * (1 - exp(-x / 0.03))))) }
    }
    mutating func snare(_ t: Double, _ g: Float = 0.4) {
        snares.append(t)
        let n = (0..<9600).map { _ in noise() }
        add(t, 0.2) { x in g * (n[min(9599, Int(x * 48000))] * Float(exp(-x / 0.06)) + Float(0.6 * exp(-x / 0.05) * sin(2 * .pi * 190 * x))) }
    }
    mutating func hat(_ t: Double, _ g: Float = 0.12) {
        let n = (0..<2401).map { _ in noise() }
        add(t, 0.05) { x in let i = min(2399, Int(x * 48000)); return g * (n[i + 1] - n[i]) * Float(exp(-x / 0.015)) }
    }
    mutating func tone(_ hz: Double, _ t: Double, _ len: Double, _ g: Float) {
        add(t, len) { x in
            let env = min(1, x / 0.03) * min(1, (len - x) / 0.05)
            return g * Float(env * (sin(2 * .pi * hz * x) + 0.4 * sin(4 * .pi * hz * x) + 0.2 * sin(6 * .pi * hz * x)))
        }
    }
    mutating func chord(_ midi: [Int], _ t: Double, _ len: Double, _ g: Float = 0.05) {
        for m in midi { tone(440 * pow(2, Double(m - 69) / 12), t, len, g) }
    }
}
