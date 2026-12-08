// Draws the app icon (1024x1024 PNG) to the path given as the first argument.
// A near-white tile with a red rounded screen holding a white download arrow, and a red line under it.
import AppKit

let size: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

/// A triangle with rounded corners.
func roundedTriangle(_ p: [CGPoint], radius: CGFloat) -> NSBezierPath {
    func toward(_ from: CGPoint, _ to: CGPoint, _ d: CGFloat) -> CGPoint {
        let dx = to.x - from.x, dy = to.y - from.y, l = sqrt(dx * dx + dy * dy)
        return CGPoint(x: from.x + dx / l * d, y: from.y + dy / l * d)
    }
    let path = NSBezierPath()
    for i in 0..<3 {
        let a = p[(i + 2) % 3], b = p[i], c = p[(i + 1) % 3]
        let p1 = toward(b, a, radius), p2 = toward(b, c, radius)
        if i == 0 { path.move(to: p1) } else { path.line(to: p1) }
        path.curve(to: p2, controlPoint1: b, controlPoint2: b)
    }
    path.close()
    return path
}

// the tile: near-white, with a faint edge so it doesn't vanish on light backgrounds
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let red1 = NSColor(red: 1.0, green: 0.20, blue: 0.20, alpha: 1)
let red2 = NSColor(red: 0.80, green: 0.0, blue: 0.05, alpha: 1)
NSColor(white: 0.98, alpha: 1).setFill()
NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185).fill()

// a red rounded "screen" with a white download arrow, and a red line (the tray) under it;
// screen + gap + tray are centered in the tile, the arrow is centered in the screen
let screen = NSRect(x: 190, y: 330, width: 644, height: 450)
NSGradient(colors: [red1, red2])!.draw(in: NSBezierPath(roundedRect: screen, xRadius: 130, yRadius: 130), angle: -90)
let arrowTop = screen.midY + 137.5, arrowBottom = screen.midY - 137.5      // arrow is 275 tall
NSColor.white.setFill()
roundedTriangle([CGPoint(x: 400, y: arrowBottom + 150), CGPoint(x: 624, y: arrowBottom + 150),
                 CGPoint(x: 512, y: arrowBottom)], radius: 26).fill()
NSBezierPath(roundedRect: NSRect(x: 486, y: arrowBottom + 135, width: 52, height: arrowTop - (arrowBottom + 135)),
             xRadius: 20, yRadius: 20).fill()
red2.setFill()
NSBezierPath(roundedRect: NSRect(x: 330, y: 245, width: 364, height: 44), xRadius: 22, yRadius: 22).fill()

let edge = NSBezierPath(roundedRect: body.insetBy(dx: 1, dy: 1), xRadius: 184, yRadius: 184)
edge.lineWidth = 2
NSColor(white: 0, alpha: 0.08).setStroke()
edge.stroke()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
