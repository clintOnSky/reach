// Draws Reach's icon: a MacBook with a phone standing at its corner. A touch on the phone sends ripples
// across the Mac's screen, with no wire between them. White lines and one accent on a dark tile.
// Usage: swift Icon/render-icon.swift <out.png> <size> [--flat]   (--flat: full-bleed square for web/maskable)
import AppKit

let args = CommandLine.arguments
let out = args[1]
let size = CGFloat(Double(args[2]) ?? 1024)
let flat = args.contains("--flat")

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.scaleBy(x: size / 1024, y: size / 1024)
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil) }

// macOS icons sit inside an 824-point rounded square with margin; web icons fill the square
// (and keep the artwork inside the maskable safe zone by drawing it a little smaller).
let tile = flat ? CGRect(x: 0, y: 0, width: 1024, height: 1024) : CGRect(x: 100, y: 100, width: 824, height: 824)
let tileRadius: CGFloat = flat ? 0 : 185
let tileShape = rounded(tile, tileRadius)

if !flat {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: rgb(0, 0, 0.08, 0.45))
    ctx.addPath(tileShape); ctx.setFillColor(rgb(0, 0, 0)); ctx.fillPath()
    ctx.restoreGState()
}
ctx.saveGState()
ctx.addPath(tileShape); ctx.clip()

// Tile: near-black ink with a little blue, lighter toward the top.
let bg = CGGradient(colorsSpace: cs, colors: [rgb(0.035, 0.045, 0.10), rgb(0.08, 0.10, 0.20)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: tile.minY), end: CGPoint(x: 512, y: tile.maxY), options: [])

// Everything below is drawn about the tile's centre, and smaller for the web's maskable safe zone.
let art: CGFloat = flat ? 0.84 : 1
ctx.translateBy(x: 512, y: 512); ctx.scaleBy(x: art, y: art); ctx.translateBy(x: -512, y: -512)

let white = rgb(0.96, 0.97, 1)
let line: CGFloat = 30

// The MacBook: a screen outline and a base, set up and to the left.
let screen = CGRect(x: 214, y: 420, width: 530, height: 344)
let screenPath = rounded(screen, 40)
let base = CGRect(x: 170, y: 352, width: 618, height: 32)
let basePath = rounded(base, 17)

// The phone, standing in front of the Mac's lower right corner.
let phone = CGRect(x: 656, y: 246, width: 186, height: 376)
let phoneRadius: CGFloat = 50
let phoneLine: CGFloat = 24
let touch = CGPoint(x: phone.midX, y: phone.midY + 30)

// Ripples from the touch, seen only on the Mac's screen: the phone's touch lands there.
let accent = CGGradient(colorsSpace: cs, colors: [rgb(0.30, 0.95, 0.90), rgb(0.33, 0.62, 1.0), rgb(0.55, 0.45, 1.0)] as CFArray,
                        locations: [0, 0.55, 1])!
ctx.beginTransparencyLayer(auxiliaryInfo: nil)
ctx.saveGState()
ctx.addPath(rounded(screen.insetBy(dx: line / 2, dy: line / 2), 40 - line / 2)); ctx.clip()
for (i, r) in [CGFloat(150), 245, 340, 435].enumerated() {
    let ring = CGPath(ellipseIn: CGRect(x: touch.x - r, y: touch.y - r, width: r * 2, height: r * 2), transform: nil)
        .copy(strokingWithWidth: [26, 22, 18, 14][i], lineCap: .round, lineJoin: .round, miterLimit: 10)
    ctx.saveGState()
    ctx.addPath(ring); ctx.clip()
    ctx.setAlpha([1, 0.7, 0.45, 0.24][i])
    ctx.drawLinearGradient(accent, start: CGPoint(x: screen.maxX, y: screen.minY), end: CGPoint(x: screen.minX, y: screen.maxY), options: [])
    ctx.restoreGState()
}
ctx.restoreGState()

// Mac outline and base.
ctx.setStrokeColor(white); ctx.setLineWidth(line)
ctx.addPath(screenPath); ctx.strokePath()
ctx.setFillColor(white); ctx.addPath(basePath); ctx.fillPath()

// Cut a clear gap around the phone out of the Mac, so the phone stands in front.
ctx.setBlendMode(.clear)
ctx.addPath(rounded(phone.insetBy(dx: -26, dy: -26), phoneRadius + 26)); ctx.fillPath()
ctx.setBlendMode(.normal)
ctx.endTransparencyLayer()
// The phone: an outline like the Mac's with the pill at the top of its screen, and the touch on its screen,
// a glowing accent dot.
ctx.setStrokeColor(white); ctx.setLineWidth(phoneLine)
ctx.addPath(rounded(phone.insetBy(dx: phoneLine / 2, dy: phoneLine / 2), phoneRadius - phoneLine / 2)); ctx.strokePath()
ctx.setFillColor(white)
ctx.addPath(rounded(CGRect(x: phone.midX - 24, y: phone.maxY - phoneLine - 30, width: 48, height: 14), 7)); ctx.fillPath()
let halo = CGGradient(colorsSpace: cs, colors: [rgb(0.33, 0.70, 1.0, 0.45), rgb(0.33, 0.62, 1.0, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(halo, startCenter: touch, startRadius: 20, endCenter: touch, endRadius: 74, options: [])
ctx.saveGState()
ctx.addEllipse(in: CGRect(x: touch.x - 30, y: touch.y - 30, width: 60, height: 60))
ctx.clip()
ctx.drawLinearGradient(accent, start: CGPoint(x: touch.x + 30, y: touch.y - 30), end: CGPoint(x: touch.x - 30, y: touch.y + 30), options: [])
ctx.restoreGState()

ctx.restoreGState()
// Fine light edge around the tile, as on macOS app icons.
if !flat {
    ctx.addPath(rounded(tile.insetBy(dx: 2, dy: 2), tileRadius - 2))
    ctx.setStrokeColor(rgb(1, 1, 1, 0.14)); ctx.setLineWidth(4); ctx.strokePath()
}

let img = ctx.makeImage()!
try! NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
