import AppKit
import Foundation

let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let size = NSSize(width: 1024, height: 1024)

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: 1024,
    pixelsHigh: 1024,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// Clear background
ctx.clear(CGRect(origin: .zero, size: size))

// macOS squircle-like rounded card with subtle outer inset (100px padding)
let cardRect = CGRect(x: 96, y: 96, width: 832, height: 832)
let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 185, cornerHeight: 185, transform: nil)

// Subtle drop shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 36, color: NSColor(white: 0, alpha: 0.16).cgColor)
ctx.setFillColor(NSColor(red: 0.980, green: 0.973, blue: 0.957, alpha: 1.0).cgColor) // #FAF8F4
ctx.addPath(cardPath)
ctx.fillPath()
ctx.restoreGState()

// Crisp 4px border (#DED9CF)
ctx.setStrokeColor(NSColor(red: 0.871, green: 0.851, blue: 0.812, alpha: 1.0).cgColor)
ctx.setLineWidth(4)
ctx.addPath(cardPath)
ctx.strokePath()

// Subtle inner top-to-bottom warm paper highlight
ctx.saveGState()
ctx.addPath(cardPath)
ctx.clip()
let colors = [
    NSColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.35).cgColor,
    NSColor(red: 0.953, green: 0.937, blue: 0.902, alpha: 0.25).cgColor
] as CFArray
if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 928), end: CGPoint(x: 512, y: 96), options: [])
}
ctx.restoreGState()

// Left deep navy bookmark pill (#1E3A5F)
let navy = NSColor(red: 0.118, green: 0.227, blue: 0.373, alpha: 1.0).cgColor
let slate = NSColor(red: 0.392, green: 0.455, blue: 0.545, alpha: 0.68).cgColor
let softSlate = NSColor(red: 0.392, green: 0.455, blue: 0.545, alpha: 0.42).cgColor

let barRect = CGRect(x: 204, y: 236, width: 42, height: 552)
let barPath = CGPath(roundedRect: barRect, cornerWidth: 21, cornerHeight: 21, transform: nil)
ctx.setFillColor(navy)
ctx.addPath(barPath)
ctx.fillPath()

// Right side: 3 clean checklist rows (top row checked, 2 below)
// Row 1 (y center ~ 670): solid navy circle + checkmark + dark navy bar
let circle1 = CGRect(x: 312, y: 634, width: 72, height: 72)
ctx.setFillColor(navy)
ctx.fillEllipse(in: circle1)

// White checkmark inside circle 1
ctx.setStrokeColor(NSColor.white.cgColor)
ctx.setLineWidth(11)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.beginPath()
ctx.move(to: CGPoint(x: 332, y: 670))
ctx.addLine(to: CGPoint(x: 344, y: 656))
ctx.addLine(to: CGPoint(x: 368, y: 686))
ctx.strokePath()

let line1 = CGPath(roundedRect: CGRect(x: 424, y: 650, width: 380, height: 40), cornerWidth: 20, cornerHeight: 20, transform: nil)
ctx.setFillColor(navy)
ctx.addPath(line1)
ctx.fillPath()

// Row 2 (y center ~ 512): hollow navy ring + slate bar
let circle2 = CGRect(x: 316, y: 478, width: 64, height: 64)
ctx.setStrokeColor(navy)
ctx.setLineWidth(10)
ctx.strokeEllipse(in: circle2)

let line2 = CGPath(roundedRect: CGRect(x: 424, y: 492, width: 320, height: 36), cornerWidth: 18, cornerHeight: 18, transform: nil)
ctx.setFillColor(slate)
ctx.addPath(line2)
ctx.fillPath()

// Row 3 (y center ~ 354): hollow softer ring + shorter slate bar
let circle3 = CGRect(x: 316, y: 320, width: 64, height: 64)
ctx.setStrokeColor(softSlate)
ctx.setLineWidth(10)
ctx.strokeEllipse(in: circle3)

let line3 = CGPath(roundedRect: CGRect(x: 424, y: 334, width: 245, height: 36), cornerWidth: 18, cornerHeight: 18, transform: nil)
ctx.setFillColor(softSlate)
ctx.addPath(line3)
ctx.fillPath()

NSGraphicsContext.restoreGraphicsState()

let pngData = rep.representation(using: .png, properties: [:])!
try pngData.write(to: URL(fileURLWithPath: outPath))
print("ICON_PNG_WRITTEN:", outPath)
