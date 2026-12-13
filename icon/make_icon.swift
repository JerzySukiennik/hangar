// Draws the Hangar app icon (black tile, one-line hangar arch over an amber dawn) at 1024 px and writes it as PNG.
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

func color(_ hex: Int, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
}

let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: tile, xRadius: 186, yRadius: 186)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.45).cgColor)
color(0x0b0b0c).setFill()
shape.fill()
ctx.restoreGState()
NSGradient(colors: [color(0x1c1c1f), color(0x0b0b0c), color(0x050505)])!.draw(in: shape, angle: -90)

ctx.saveGState()
shape.addClip()
let groundY: CGFloat = 318
let glow = NSGradient(colors: [color(0xffb547, 0.55), color(0xff8a2a, 0.16), color(0xff8a2a, 0)])!
glow.draw(fromCenter: NSPoint(x: 512, y: groundY), radius: 0, toCenter: NSPoint(x: 512, y: groundY), radius: 300, options: [])
let sun = NSBezierPath()
sun.appendArc(withCenter: NSPoint(x: 512, y: groundY), radius: 74, startAngle: 0, endAngle: 180)
sun.close()
color(0xffb547).setFill()
sun.fill()
ctx.restoreGState()

let line = color(0xf5f5f7)
line.setStroke()
let arch = NSBezierPath()
arch.lineWidth = 46
arch.lineCapStyle = .round
arch.lineJoinStyle = .round
arch.move(to: NSPoint(x: 248, y: groundY))
arch.line(to: NSPoint(x: 248, y: 470))
arch.appendArc(withCenter: NSPoint(x: 512, y: 470), radius: 264, startAngle: 180, endAngle: 0, clockwise: true)
arch.line(to: NSPoint(x: 776, y: groundY))
arch.stroke()
let ground = NSBezierPath()
ground.lineWidth = 46
ground.lineCapStyle = .round
ground.move(to: NSPoint(x: 196, y: groundY))
ground.line(to: NSPoint(x: 828, y: groundY))
ground.stroke()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
