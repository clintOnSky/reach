// Draws Reach's icon: a pointer sending out signal waves from its tip, on a deep blue-to-teal tile.
// Usage: swift Icon/render-icon.swift <out.png> <size> [--flat]   (--flat: full-bleed square for web/maskable)
import AppKit

let args = CommandLine.arguments
let out = args[1]
let size = CGFloat(Double(args[2]) ?? 1024)
let flat = args.contains("--flat")

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let s = size / 1024
ctx.scaleBy(x: s, y: s)
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

// macOS icons sit inside an 824-point rounded square with margin; web icons fill the square
// (and keep the artwork inside the maskable safe zone by drawing it a little smaller).
let rect = flat ? CGRect(x: 0, y: 0, width: 1024, height: 1024) : CGRect(x: 100, y: 100, width: 824, height: 824)
let radius: CGFloat = flat ? 0 : 185
let shape = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

if !flat {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: rgb(0.02, 0.04, 0.15, 0.45))
    ctx.addPath(shape); ctx.setFillColor(rgb(0, 0, 0)); ctx.fillPath()
    ctx.restoreGState()
}

ctx.saveGState()
ctx.addPath(shape); ctx.clip()

// Tile: deep indigo in the lower left, through electric blue, to teal in the upper right.
let bg = CGGradient(colorsSpace: cs, colors: [
    rgb(0.07, 0.08, 0.30), rgb(0.16, 0.32, 0.92), rgb(0.22, 0.56, 1.00), rgb(0.20, 0.84, 0.86),
] as CFArray, locations: [0, 0.45, 0.72, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: rect.minX, y: rect.minY), end: CGPoint(x: rect.maxX, y: rect.maxY), options: [])

// Artwork placement: the pointer's tip, and the direction the pointer faces (up and to the left).
let art: CGFloat = flat ? 0.86 : 1
let tip = CGPoint(x: 512 - 58 * art, y: 512 + 40 * art)
let facing = CGFloat.pi * 0.81   // ≈146°, the way the tip points

// A soft light behind the tip, as if the signal glows.
let glow = CGGradient(colorsSpace: cs, colors: [rgb(0.70, 0.97, 1, 0.34), rgb(0.5, 0.85, 1, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: tip, startRadius: 0, endCenter: tip, endRadius: 320 * art, options: [])

// Gentle sheen across the top half, like light on glass.
let sheen = CGGradient(colorsSpace: cs, colors: [rgb(1, 1, 1, 0.16), rgb(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: rect.maxY), end: CGPoint(x: 512, y: rect.midY), options: [])

// Signal waves centred on the tip, opening the way the pointer faces.
ctx.setLineCap(.round)
for (i, r) in [CGFloat(125), 200, 275].enumerated() {
    ctx.setLineWidth(38 * art)
    ctx.setStrokeColor(rgb(1, 1, 1, [1.0, 0.72, 0.44][i]))
    let half = CGFloat.pi * 0.22
    ctx.addArc(center: tip, radius: r * art, startAngle: facing - half, endAngle: facing + half, clockwise: false)
    ctx.strokePath()
}

// Pointer arrow, tip at the origin, body running down and to the right.
let arrow = CGMutablePath()
let pts: [CGPoint] = [(0, 0), (0, -340), (82, -262), (142, -388), (206, -358), (148, -234), (258, -234)]
    .map { CGPoint(x: $0.0, y: $0.1) }
arrow.addLines(between: pts); arrow.closeSubpath()
var t = CGAffineTransform(translationX: tip.x + 16 * art, y: tip.y - 16 * art)
    .rotated(by: .pi * 0.17).scaledBy(x: 1.04 * art, y: 1.04 * art)
let placed = arrow.copy(using: &t)!
let edge = placed.copy(strokingWithWidth: 16 * art, lineCap: .round, lineJoin: .round, miterLimit: 10)

// Drop shadow, tinted toward the tile's indigo so it reads as depth, not dirt.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 6, height: -20), blur: 34, color: rgb(0.03, 0.05, 0.25, 0.55))
ctx.addPath(placed); ctx.addPath(edge); ctx.setFillColor(rgb(0.08, 0.12, 0.36)); ctx.fillPath()
ctx.restoreGState()

// Thin dark rim, then the white body with a faint top-to-bottom shade.
ctx.addPath(edge); ctx.setFillColor(rgb(0.08, 0.12, 0.36)); ctx.fillPath()
ctx.saveGState()
ctx.addPath(placed); ctx.clip()
let body = placed.boundingBox
let shade = CGGradient(colorsSpace: cs, colors: [rgb(1, 1, 1), rgb(0.86, 0.91, 1)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(shade, start: CGPoint(x: body.minX, y: body.maxY), end: CGPoint(x: body.maxX, y: body.minY), options: [])
ctx.restoreGState()

// Fine light edge around the tile, as on macOS app icons.
if !flat {
    ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: 2, dy: 2), cornerWidth: radius - 2, cornerHeight: radius - 2, transform: nil))
    ctx.setStrokeColor(rgb(1, 1, 1, 0.18)); ctx.setLineWidth(4); ctx.strokePath()
}
ctx.restoreGState()

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
