// Draws assets/AppIcon.png (1024×1024): black macOS tile, faint dot grid,
// white trackpad glyph with a bitten corner and a red dot in the nook.
// Run: swift assets/make-icon.swift assets/AppIcon.png
import Cocoa

let S: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext

// Tile: 824×824 centred (Apple's grid), continuous-ish corners, soft drop shadow.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: NSColor(white: 0, alpha: 0.35).cgColor)
ctx.addPath(tilePath); ctx.setFillColor(NSColor(red: 0.045, green: 0.045, blue: 0.05, alpha: 1).cgColor); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(tilePath); ctx.clip()
// Gentle top light so it doesn't read as a flat hole in the Dock.
let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                      colors: [NSColor(white: 1, alpha: 0.07).cgColor, NSColor(white: 1, alpha: 0).cgColor] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 400), options: [])
// Dot grid.
ctx.setFillColor(NSColor(white: 1, alpha: 0.07).cgColor)
let pitch: CGFloat = 41.2
var y = tile.minY + pitch / 2
while y < tile.maxY { var x = tile.minX + pitch / 2
    while x < tile.maxX { ctx.fillEllipse(in: CGRect(x: x - 3, y: y - 3, width: 6, height: 6)); x += pitch }
    y += pitch }
// Inner hairline.
ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 2, dy: 2), cornerWidth: 184, cornerHeight: 184, transform: nil))
ctx.setStrokeColor(NSColor(white: 1, alpha: 0.10).cgColor); ctx.setLineWidth(4); ctx.strokePath()
ctx.restoreGState()

// Glyph: same geometry as the menu bar mark (16×12 tile, bite 6.4, dot 2.5), scaled up.
let u: CGFloat = 30
let g = CGRect(x: 512 - 8 * u - 22, y: 512 - 6 * u - 22, width: 16 * u, height: 12 * u) // glyph + dot centred as one shape
let k = CGPoint(x: g.maxX, y: g.maxY) // nook: top-right
let body = CGPath(roundedRect: g, cornerWidth: 3 * u, cornerHeight: 3 * u, transform: nil)
let cut = CGMutablePath(); cut.addPath(body)
cut.addEllipse(in: CGRect(x: k.x - 6.4 * u, y: k.y - 6.4 * u, width: 12.8 * u, height: 12.8 * u))
ctx.saveGState(); ctx.addPath(cut); ctx.clip(using: .evenOdd)
ctx.addPath(body); ctx.setFillColor(NSColor.white.cgColor); ctx.fillPath()
ctx.restoreGState()
let c = CGPoint(x: k.x - u, y: k.y - u), r = 2.5 * u
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 40, color: NSColor(red: 0.95, green: 0.15, blue: 0.15, alpha: 0.55).cgColor)
ctx.setFillColor(NSColor(red: 0.87, green: 0.11, blue: 0.13, alpha: 1).cgColor)
ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
ctx.restoreGState()

try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
