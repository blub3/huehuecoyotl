import AppKit

// The coordinates in this source match the Finder locations in settings.py.
let width: CGFloat = 860
let height: CGFloat = 366
let arguments = CommandLine.arguments
guard arguments.count == 3, let carving = NSImage(contentsOfFile: arguments[1]) else {
    FileHandle.standardError.write(Data("Usage: carved-stone.swift ORIGINAL.png OUTPUT_DIR\n".utf8))
    exit(2)
}
let output = URL(fileURLWithPath: arguments[2], isDirectory: true)
let iconset = output.appendingPathComponent("CarvedStone.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ opacity: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: opacity)
}

func png(_ name: URL, size: CGSize, scale: Int, draw: (CGContext) -> Void) throws {
    let bitmap = CGContext(data: nil, width: Int(size.width) * scale, height: Int(size.height) * scale,
                           bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    bitmap.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    bitmap.interpolationQuality = .high
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
    draw(bitmap)
    NSGraphicsContext.restoreGraphicsState()
    let image = NSBitmapImageRep(cgImage: bitmap.makeImage()!)
    try image.representation(using: .png, properties: [:])!.write(to: name)
}

func disc(_ rect: CGRect, opacity: CGFloat = 1) {
    // The supplied square PNG already carries the transparent silhouette.
    carving.draw(in: rect, from: .zero, operation: .sourceOver, fraction: opacity)
}

func gradient(_ context: CGContext, _ colors: [NSColor], from: CGPoint, to: CGPoint) {
    let gradient = CGGradient(colorsSpace: rgb, colors: colors.map(\.cgColor) as CFArray, locations: nil)!
    context.drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func glow(_ context: CGContext, color tint: NSColor, at point: CGPoint, radius: CGFloat) {
    let gradient = CGGradient(colorsSpace: rgb, colors: [tint.cgColor, tint.withAlphaComponent(0).cgColor] as CFArray,
                              locations: [0, 1])!
    context.drawRadialGradient(gradient, startCenter: point, startRadius: 0, endCenter: point, endRadius: radius, options: [])
}

for scale in [1, 2] {
    let filename = scale == 1 ? "background.png" : "background@2x.png"
    try png(output.appendingPathComponent(filename), size: CGSize(width: width, height: height),
            scale: scale) { context in
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        gradient(context, [color(0x293734), color(0x181b1c)], from: CGPoint(x: 0, y: height),
                 to: CGPoint(x: width, y: 0))
        glow(context, color: color(0x48786a, 0.28), at: CGPoint(x: 55, y: 220), radius: 645)
        glow(context, color: color(0xb87543, 0.23), at: CGPoint(x: 540, y: 0), radius: 460)
        disc(CGRect(x: 321, y: -102, width: 590, height: 590), opacity: 0.22)
        context.setStrokeColor(color(0xffffff, 0.028).cgColor)
        context.setLineWidth(0.65)
        for x in stride(from: -360.0, through: Double(width), by: 5.0) {
            context.move(to: CGPoint(x: x, y: 0))
            context.addLine(to: CGPoint(x: x + 299, y: height))
        }
        context.strokePath()
        context.setStrokeColor(color(0xd5ab73, 0.45).cgColor)
        context.setLineWidth(0.8)
        context.stroke(canvas.insetBy(dx: 14.5, dy: 14.5))
        context.setStrokeColor(color(0xd5ab73, 0.20).cgColor)
        context.stroke(canvas.insetBy(dx: 10.5, dy: 10.5))

        let label = NSAttributedString(string: "Drag Huehuecoyotl into Applications.", attributes: [
            .font: NSFont.systemFont(ofSize: 32, weight: .semibold),
            .foregroundColor: color(0xfff5e3), .kern: -0.85
        ])
        label.draw(at: CGPoint(x: (width - label.size().width) / 2, y: 251))

        let y = height - 207
        context.saveGState()
        context.clip(to: CGRect(x: 351, y: y - 0.75, width: 154, height: 1.5))
        gradient(context, [color(0xeedcc1, 0), color(0xeedcc1, 0.94)],
                 from: CGPoint(x: 351, y: y), to: CGPoint(x: 505, y: y))
        context.restoreGState()
        context.setStrokeColor(color(0xeedcc1, 0.94).cgColor)
        context.setLineWidth(1.5)
        context.setLineCap(.round)
        context.move(to: CGPoint(x: 498, y: y + 7))
        context.addLine(to: CGPoint(x: 505, y: y))
        context.addLine(to: CGPoint(x: 498, y: y - 7))
        context.strokePath()
    }
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        let image = iconset.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        try png(image, size: CGSize(width: size, height: size), scale: scale) { context in
            context.scaleBy(x: CGFloat(size) / 128, y: CGFloat(size) / 128)
            let base = CGRect(x: 5, y: 7, width: 118, height: 91)
            let face = CGRect(x: 6, y: 29, width: 116, height: 88)
            color(0x51483c).setFill()
            NSBezierPath(roundedRect: base, xRadius: 20, yRadius: 17).fill()
            let facePath = NSBezierPath(roundedRect: face, xRadius: 21, yRadius: 20)
            context.saveGState()
            facePath.addClip()
            gradient(context, [color(0x656055), color(0x302d28), color(0x675541)],
                     from: CGPoint(x: 12, y: 118), to: CGPoint(x: 113, y: 28))
            context.restoreGState()
            color(0xdab073).setStroke()
            facePath.lineWidth = size <= 32 ? 3 : 1.2
            facePath.stroke()
            if size > 32 {
                color(0xffe6ba, 0.24).setStroke()
                NSBezierPath(ovalIn: CGRect(x: 23, y: 34, width: 82, height: 78)).stroke()
            }
            let edge: CGFloat = size <= 32 ? 82 : 77
            disc(CGRect(x: (128 - edge) / 2, y: 72 - edge / 2, width: edge, height: edge))
            color(0xffcf90).setFill()
            NSBezierPath(roundedRect: CGRect(x: 101, y: 14, width: 10, height: 4), xRadius: 2, yRadius: 2).fill()
        }
    }
}
