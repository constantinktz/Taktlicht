// Zeichnet das App-Icon: dunkle Kachel, fünf leuchtende Balken wie ein Pegel aus Lampen.
// Aufruf: swift scripts/make-icon.swift <Zielordner.iconset>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count == 2 else { print("Aufruf: make-icon.swift <Ordner.iconset>"); exit(2) }
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat(hex >> 16 & 255) / 255, CGFloat(hex >> 8 & 255) / 255,
                                            CGFloat(hex & 255) / 255, alpha])!
}

func draw(_ size: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(size) / 1024
    ctx.scaleBy(x: s, y: s)
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    ctx.addPath(tile); ctx.clip()
    let back = CGGradient(colorsSpace: space, colors: [color(0x1B1A22), color(0x08080B)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(back, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    let bars: [(UInt32, CGFloat)] = [(0xFF3B0A, 250), (0xFFB000, 430), (0xFF1AA8, 560), (0x5A3BFF, 380), (0x00B4FF, 210)]
    for (i, bar) in bars.enumerated() {
        let x = 512 + CGFloat(i - 2) * 124
        let rect = CGRect(x: x - 36, y: 512 - bar.1 / 2, width: 72, height: bar.1)
        let glow = CGGradient(colorsSpace: space, colors: [color(bar.0, 0.42), color(bar.0, 0)] as CFArray, locations: [0, 1])!
        ctx.saveGState()
        ctx.translateBy(x: x, y: 512); ctx.scaleBy(x: 1, y: bar.1 / 260)
        ctx.drawRadialGradient(glow, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 190, options: [])
        ctx.restoreGState()
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 36, cornerHeight: 36, transform: nil))
        ctx.setFillColor(color(bar.0)); ctx.fillPath()
    }
    return ctx.makeImage()!
}

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"
        let target = CGImageDestinationCreateWithURL(folder.appendingPathComponent(name) as CFURL,
                                                     UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(target, draw(base * scale), nil)
        guard CGImageDestinationFinalize(target) else { print("Konnte \(name) nicht schreiben"); exit(1) }
    }
}
