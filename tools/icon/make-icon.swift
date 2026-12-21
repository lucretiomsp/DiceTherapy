// Draws the placeholder app icon: the app's die (face 5, square pips cut out, as DieShape in
// ios/UI/DieButton.swift) in Theme.print on Theme.deep. 1024 × 1024, no alpha (the App Store refuses it).
//
//   swift tools/icon/make-icon.swift ios/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"
let size = 1024

func rgb(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!
guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { fatalError("no context") }

// Ground: Theme.deep, a little lighter towards the top.
let gradient = CGGradient(colorsSpace: space, colors: [rgb(0x5A2E94), rgb(0x48237A), rgb(0x2E1452)] as CFArray,
                          locations: [0, 0.55, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: size), end: CGPoint(x: 0, y: 0), options: [])

// The die on a 100 × 100 grid, 60% of the icon, centred (the system's mask rounds the corners).
let s = CGFloat(size) * 0.6 / 100
let o = CGPoint(x: (CGFloat(size) - 100 * s) / 2, y: (CGFloat(size) - 100 * s) / 2)
let path = CGMutablePath()
path.addRect(CGRect(x: o.x + 2 * s, y: o.y + 2 * s, width: 96 * s, height: 96 * s))
let pips: [CGPoint] = [CGPoint(x: 28, y: 28), CGPoint(x: 72, y: 28), CGPoint(x: 50, y: 50),
                       CGPoint(x: 28, y: 72), CGPoint(x: 72, y: 72)]
let h: CGFloat = 8.5
for c in pips { path.addRect(CGRect(x: o.x + (c.x - h) * s, y: o.y + (c.y - h) * s, width: 2 * h * s, height: 2 * h * s)) }

// A hard shadow, offset like a key pressed into the page, then the face.
ctx.saveGState()
ctx.translateBy(x: 0.035 * CGFloat(size), y: -0.035 * CGFloat(size))
ctx.addPath(path)
ctx.setFillColor(rgb(0x1F0A3A))
ctx.fillPath(using: .evenOdd)
ctx.restoreGState()
ctx.addPath(path)
ctx.setFillColor(rgb(0xF7F2FF))
ctx.fillPath(using: .evenOdd)

// The centre pip lit in Theme.go: the one that is "playing".
let c = pips[2]
ctx.setFillColor(rgb(0x4FE58C))
ctx.fill(CGRect(x: o.x + (c.x - h) * s, y: o.y + (c.y - h) * s, width: 2 * h * s, height: 2 * h * s))

guard let image = ctx.makeImage(),
      let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, UTType.png.identifier as CFString, 1, nil)
else { fatalError("cannot write \(out)") }
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("cannot write \(out)") }
print("wrote \(out)")
