import AppKit

// Usage: swift make_icon.swift <out.png>  — draws the 1024px YT Down app icon.
let S: CGFloat = 1024
let img = NSImage(size: NSSize(width: S, height: S))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let path = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)

// soft shadow + gradient body
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
NSColor.black.setFill(); path.fill()
ctx.restoreGState()
path.addClip()
NSGradient(colors: [NSColor(red: 1.0, green: 0.36, blue: 0.30, alpha: 1), NSColor(red: 0.74, green: 0.07, blue: 0.22, alpha: 1)])!
    .draw(in: body, angle: -90)
// top gloss
NSGradient(colors: [NSColor.white.withAlphaComponent(0.22), NSColor.white.withAlphaComponent(0)])!
    .draw(in: NSRect(x: 100, y: 520, width: 824, height: 404), angle: -90)

// white play triangle
NSColor.white.setFill()
let tri = NSBezierPath()
tri.move(to: NSPoint(x: 400, y: 770)); tri.line(to: NSPoint(x: 400, y: 462)); tri.line(to: NSPoint(x: 668, y: 616)); tri.close()
NSColor.white.setStroke(); tri.lineJoinStyle = .round; tri.lineWidth = 40; tri.fill(); tri.stroke()

// download arrow tray under the triangle
let tray = NSBezierPath()
tray.lineWidth = 44; tray.lineCapStyle = .round; tray.lineJoinStyle = .round
tray.move(to: NSPoint(x: 340, y: 300)); tray.line(to: NSPoint(x: 340, y: 235)); tray.line(to: NSPoint(x: 684, y: 235)); tray.line(to: NSPoint(x: 684, y: 300))
NSColor.white.setStroke(); tray.stroke()
let arrow = NSBezierPath()
arrow.lineWidth = 44; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
arrow.move(to: NSPoint(x: 512, y: 400)); arrow.line(to: NSPoint(x: 512, y: 290))
arrow.move(to: NSPoint(x: 450, y: 352)); arrow.line(to: NSPoint(x: 512, y: 290)); arrow.line(to: NSPoint(x: 574, y: 352))
arrow.stroke()
img.unlockFocus()

let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
