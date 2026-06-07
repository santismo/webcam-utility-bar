import AppKit
import Foundation

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let resources = root.appendingPathComponent("Resources", isDirectory: true)
let iconset = resources.appendingPathComponent("AppIcon.iconset", isDirectory: true)
let icns = resources.appendingPathComponent("AppIcon.icns")

try? FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func drawIcon(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()

    NSColor(red: 0.07, green: 0.075, blue: 0.085, alpha: 1).setFill()
    NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: size, height: size), xRadius: size * 0.22, yRadius: size * 0.22).fill()

    let center = CGPoint(x: size / 2, y: size / 2)
    let outerRadius = size * 0.34
    let innerRadius = size * 0.16
    let bladeColor = NSColor(red: 0.93, green: 0.95, blue: 0.98, alpha: 1)

    bladeColor.setFill()
    for index in 0..<6 {
        let angle = CGFloat(index) * .pi / 3 - .pi / 2
        let nextAngle = angle + .pi / 3
        let path = NSBezierPath()
        path.move(to: CGPoint(
            x: center.x + cos(angle) * innerRadius,
            y: center.y + sin(angle) * innerRadius
        ))
        path.line(to: CGPoint(
            x: center.x + cos(angle + 0.18) * outerRadius,
            y: center.y + sin(angle + 0.18) * outerRadius
        ))
        path.line(to: CGPoint(
            x: center.x + cos(nextAngle) * outerRadius,
            y: center.y + sin(nextAngle) * outerRadius
        ))
        path.close()
        path.fill()
    }

    NSColor(red: 0.07, green: 0.075, blue: 0.085, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(
        x: center.x - innerRadius * 0.72,
        y: center.y - innerRadius * 0.72,
        width: innerRadius * 1.44,
        height: innerRadius * 1.44
    )).fill()

    NSColor(red: 0.24, green: 0.67, blue: 0.96, alpha: 1).setStroke()
    let ring = NSBezierPath(ovalIn: NSRect(
        x: center.x - outerRadius,
        y: center.y - outerRadius,
        width: outerRadius * 2,
        height: outerRadius * 2
    ))
    ring.lineWidth = max(3, size * 0.025)
    ring.stroke()

    image.unlockFocus()
    return image
}

func writePNG(size: Int, scale: Int, name: String) {
    let pixelSize = size * scale
    let image = drawIcon(size: CGFloat(pixelSize))
    guard
        let tiff = image.tiffRepresentation,
        let bitmap = NSBitmapImageRep(data: tiff),
        let png = bitmap.representation(using: .png, properties: [:])
    else { return }
    try? png.write(to: iconset.appendingPathComponent(name))
}

let specs = [
    (16, 1, "icon_16x16.png"),
    (16, 2, "icon_16x16@2x.png"),
    (32, 1, "icon_32x32.png"),
    (32, 2, "icon_32x32@2x.png"),
    (128, 1, "icon_128x128.png"),
    (128, 2, "icon_128x128@2x.png"),
    (256, 1, "icon_256x256.png"),
    (256, 2, "icon_256x256@2x.png"),
    (512, 1, "icon_512x512.png"),
    (512, 2, "icon_512x512@2x.png")
]

for spec in specs {
    writePNG(size: spec.0, scale: spec.1, name: spec.2)
}

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
try process.run()
process.waitUntilExit()
