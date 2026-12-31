import CoreGraphics
import Foundation
import ImageIO
import LightModel

/// Zieht aus einem Albumcover Farben, die auf Lampen gut aussehen.
public enum CoverColors {
    /// Für schwarz-weiße Cover: Bernstein, Warmweiß, Eisblau, Weiß
    static let neutral = [RGB(hex: 0xFFA64D), RGB(hex: 0xFFD9B0), RGB(hex: 0x9CC4FF), RGB(hex: 0xFFFFFF)]

    private static let maxSide = 8192

    /// 3 Grundfarben + 1 heller Akzent, leer wenn das Bild unlesbar oder riesig ist
    public static func colors(from data: Data) -> [RGB] {
        // Erst die Maße lesen: Ein kleines, stark gepacktes Bild kann ausgepackt viele Gigabyte brauchen
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int,
              (1...maxSide).contains(width), (1...maxSide).contains(height),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 96,
              ] as CFDictionary) else { return [] }
        return colors(from: image)
    }

    public static func colors(from image: CGImage) -> [RGB] {
        let side = 64
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        // Der Speicher muss gültig bleiben, solange der Kontext lebt. `&pixels` gilt nur für einen Aufruf.
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return [] }

        // Farbtöne zählen, kräftige Punkte zählen mehr
        let bins = 72
        var weight = [Double](repeating: 0, count: bins)
        var satSum = weight
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let (h, s, v) = hsv(Double(pixels[i]) / 255, Double(pixels[i + 1]) / 255, Double(pixels[i + 2]) / 255)
            guard s > 0.18, v > 0.12 else { continue }
            let w = pow(s, 1.5) * pow(v, 0.8)
            let b = min(bins - 1, Int(h * Double(bins)))
            weight[b] += w; satSum[b] += w * s
        }
        let share = weight.reduce(0, +) / Double(side * side)
        guard share > 0.008 else { return neutral }

        func at(_ a: [Double], _ i: Int) -> Double { a[(i + bins) % bins] }
        let smooth = (0..<bins).map { i in
            0.4 * weight[i] + 0.2 * (at(weight, i - 1) + at(weight, i + 1)) + 0.1 * (at(weight, i - 2) + at(weight, i + 2))
        }
        let peaks = (0..<bins).filter { smooth[$0] > 0 && smooth[$0] >= at(smooth, $0 - 1) && smooth[$0] > at(smooth, $0 + 1) }
            .sorted { smooth[$0] > smooth[$1] }
        guard let strongest = peaks.first else { return neutral }

        func distance(_ a: Double, _ b: Double) -> Double { let d = abs(a - b).truncatingRemainder(dividingBy: 1); return min(d, 1 - d) }
        var hues: [Double] = [], sats: [Double] = []
        for p in peaks where smooth[p] > 0.06 * smooth[strongest] && hues.count < 3 {
            // Schwerpunkt um die Spitze, genauer als die Bandmitte
            var sum = 0.0, shift = 0.0, sat = 0.0
            for d in -2...2 { let w = at(weight, p + d); sum += w; shift += w * Double(d); sat += at(satSum, p + d) }
            guard sum > 0 else { continue }
            let h = ((Double(p) + 0.5 + shift / sum) / Double(bins) + 1).truncatingRemainder(dividingBy: 1)
            guard hues.allSatisfy({ distance($0, h) > 0.075 }) else { continue }
            hues.append(h); sats.append(sat / sum)
        }
        // Einfarbiges Cover: Nachbartöne ergänzen, damit die Lampen nicht alle gleich leuchten
        for shift in [0.09, -0.09, 0.18, -0.18] where hues.count < 3 {
            let h = (hues[0] + shift + 1).truncatingRemainder(dividingBy: 1)
            if hues.allSatisfy({ distance($0, h) > 0.06 }) { hues.append(h); sats.append(sats[0]) }
        }
        let base = zip(hues, sats).map { rgb($0, min(1, 0.72 + 0.35 * $1), 1) }
        return base + [rgb(hues[0], 0.22, 1)]
    }

    private static func hsv(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let top = max(r, g, b), d = top - min(r, g, b)
        guard d > 1e-9 else { return (0, 0, top) }
        var h = top == r ? (g - b) / d : top == g ? (b - r) / d + 2 : (r - g) / d + 4
        h /= 6
        return (h < 0 ? h + 1 : h, d / top, top)
    }

    private static func rgb(_ h: Double, _ s: Double, _ v: Double) -> RGB {
        func channel(_ n: Double) -> Double {
            let k = (n + h * 6).truncatingRemainder(dividingBy: 6)
            return v - v * s * max(0, min(k, 4 - k, 1))
        }
        return RGB(channel(5), channel(3), channel(1))
    }
}
