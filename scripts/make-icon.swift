// Draws the app icon: a blue–violet rounded square with a white app tile
// made of blocks that dissolves toward the top-right corner.
// Usage: swift scripts/make-icon.swift <output.png> [size]
import AppKit

let args = CommandLine.arguments
let outPath = args.count > 1 ? args[1] : "icon-1024.png"
let size = args.count > 2 ? Int(args[2]) ?? 1024 : 1024
let s = CGFloat(size) / 1024 // everything is designed on a 1024 grid

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
)!
ctx.scaleBy(x: s, y: s)
ctx.interpolationQuality = .high

// MARK: Background body (macOS icon grid: 824×824 body inside 1024 canvas)

let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: color(0x000000, 0.32))
ctx.addPath(bodyPath)
ctx.setFillColor(color(0x4F6BFF))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(bodyPath)
ctx.clip()
let bg = CGGradient(
    colorsSpace: space,
    colors: [color(0x3FA2FF), color(0x5B5CF6), color(0x8A3FE8)] as CFArray,
    locations: [0, 0.55, 1]
)!
ctx.drawLinearGradient(bg, start: CGPoint(x: 160, y: 924), end: CGPoint(x: 864, y: 100), options: [])
// Soft light from the top.
let glow = CGGradient(
    colorsSpace: space,
    colors: [color(0xFFFFFF, 0.28), color(0xFFFFFF, 0)] as CFArray,
    locations: [0, 1]
)!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 980), startRadius: 0,
                       endCenter: CGPoint(x: 512, y: 980), endRadius: 620, options: [])
ctx.restoreGState()

// Thin inner edge highlight.
ctx.saveGState()
ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 2, dy: 2), cornerWidth: 183, cornerHeight: 183, transform: nil))
ctx.setStrokeColor(color(0xFFFFFF, 0.18))
ctx.setLineWidth(3)
ctx.strokePath()
ctx.restoreGState()

// MARK: Dissolving app tile (4×4 blocks)

let grid = 4
let cell: CGFloat = 104
let gap: CGFloat = 10
let tileSize = CGFloat(grid) * cell + CGFloat(grid - 1) * gap
let origin = CGPoint(x: 512 - tileSize / 2 - 46, y: 512 - tileSize / 2 - 46)

let pieceGradient = CGGradient(
    colorsSpace: space,
    colors: [color(0xFFFFFF), color(0xE6E9FF)] as CFArray,
    locations: [0, 1]
)!

func drawPiece(center: CGPoint, side: CGFloat, angle: CGFloat, alpha: CGFloat) {
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: angle * .pi / 180)
    let rect = CGRect(x: -side / 2, y: -side / 2, width: side, height: side)
    let path = CGPath(roundedRect: rect, cornerWidth: side * 0.24, cornerHeight: side * 0.24, transform: nil)
    ctx.setAlpha(alpha)
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: color(0x1B1060, 0.28))
    ctx.addPath(path)
    ctx.setFillColor(color(0xFFFFFF))
    ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    ctx.addPath(path)
    ctx.clip()
    ctx.drawLinearGradient(pieceGradient, start: CGPoint(x: 0, y: side / 2), end: CGPoint(x: 0, y: -side / 2), options: [])
    ctx.restoreGState()
}

// Blocks further toward the top-right have "dissolved" more: they drift
// outward, shrink, tilt and fade.
let drift = CGVector(dx: 1, dy: 1)
var pieces: [(CGPoint, CGFloat, CGFloat, CGFloat)] = []
for row in 0..<grid {
    for col in 0..<grid {
        let base = CGPoint(
            x: origin.x + CGFloat(col) * (cell + gap) + cell / 2,
            y: origin.y + CGFloat(row) * (cell + gap) + cell / 2
        )
        let step = col + row - (grid - 1) // ≤ 0 → intact
        let d = max(0, CGFloat(step)) / CGFloat(grid - 1)
        let jitter: CGFloat = (col % 2 == 0 ? -1 : 1) * 14 * d
        let push = 150 * pow(d, 1.15)
        let center = CGPoint(x: base.x + drift.dx * push + jitter, y: base.y + drift.dy * push - jitter)
        let side = cell * (1 - 0.42 * d)
        let angle = (row % 2 == 0 ? 1 : -1) * 22 * d
        let alpha = 1 - 0.5 * d
        pieces.append((center, side, angle, alpha))
    }
}

// A few tiny particles trailing off the corner.
let corner = CGPoint(x: origin.x + tileSize, y: origin.y + tileSize)
let particles: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
    // (dx, dy, side, alpha)
    // Kept away from the corner: macOS applies its own rounded mask.
    (11, 171, 26, 0.40),
    (179, 11, 22, 0.34),
    (-77, 183, 16, 0.26),
]
for p in particles {
    pieces.append((CGPoint(x: corner.x + p.0, y: corner.y + p.1), p.2, 30, p.3))
}

// Draw the most dissolved pieces last so they sit on top.
for piece in pieces.sorted(by: { $0.3 > $1.3 }) {
    drawPiece(center: piece.0, side: piece.1, angle: piece.2, alpha: piece.3)
}

// MARK: Save

let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
let png = rep.representation(using: .png, properties: [:])!
try! png.write(to: URL(fileURLWithPath: outPath))
print("Wrote \(outPath) (\(size)×\(size))")
