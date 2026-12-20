import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let outDir = URL(fileURLWithPath: CommandLine.arguments[1])
let pngURL = outDir.appendingPathComponent("AppIcon_1024.png")

let size = 1024
let colorSpace = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
)!

ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)

// Flip to top-left origin for clean SVG-like math
ctx.translateBy(x: 0, y: CGFloat(size))
ctx.scaleBy(x: 1, y: -1)

let W = CGFloat(size)
let H = CGFloat(size)
let cx = W * 0.5
let cy = H * 0.5

// Apple macOS HIG Squircle: 824x824 centered (100px inset), continuous superellipse feel
let inset: CGFloat = 100
let sqRect = CGRect(x: inset, y: inset, width: W - 2 * inset, height: H - 2 * inset)
let cornerR: CGFloat = 185

func makeRoundedPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: colorSpace, components: [r/255.0, g/255.0, b/255.0, a])!
}

let sqPath = makeRoundedPath(sqRect, radius: cornerR)

// 1. Subtle macOS HIG drop shadow beneath squircle
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -22), blur: 36, color: rgba(0, 0, 0, 0.42))
ctx.addPath(sqPath)
ctx.setFillColor(rgba(10, 15, 28, 1.0))
ctx.fillPath()
ctx.restoreGState()

// 2. Clip inside squircle & paint rich deep obsidian-indigo vertical gradient
ctx.saveGState()
ctx.addPath(sqPath)
ctx.clip()

let bgGrad = CGGradient(
    colorsSpace: colorSpace,
    colors: [rgba(22, 34, 58), rgba(11, 18, 34), rgba(6, 11, 22)] as CFArray,
    locations: [0.0, 0.52, 1.0]
)!
ctx.drawLinearGradient(bgGrad, start: CGPoint(x: cx, y: sqRect.minY), end: CGPoint(x: cx, y: sqRect.maxY), options: [])

// Subtle emerald/teal ambient radial glow behind the gauge
let glowGrad = CGGradient(
    colorsSpace: colorSpace,
    colors: [rgba(16, 185, 129, 0.28), rgba(6, 182, 212, 0.12), rgba(6, 182, 212, 0.0)] as CFArray,
    locations: [0.0, 0.45, 1.0]
)!
ctx.drawRadialGradient(
    glowGrad,
    startCenter: CGPoint(x: cx, y: cy - 10),
    startRadius: 20,
    endCenter: CGPoint(x: cx, y: cy - 10),
    endRadius: 360,
    options: []
)

// Subtle top glass sheen highlight (macOS Sequoia glass rim)
let sheenGrad = CGGradient(
    colorsSpace: colorSpace,
    colors: [rgba(255, 255, 255, 0.14), rgba(255, 255, 255, 0.0)] as CFArray,
    locations: [0.0, 1.0]
)!
ctx.drawLinearGradient(sheenGrad, start: CGPoint(x: cx, y: sqRect.minY), end: CGPoint(x: cx, y: sqRect.minY + 220), options: [])

// 3. Outer precision tick ring (subtle dial marks)
let tickR: CGFloat = 315
for i in 0..<24 {
    let ang = -CGFloat.pi / 2 + CGFloat(i) * (2.0 * CGFloat.pi / 24.0)
    let major = (i % 6 == 0)
    let len: CGFloat = major ? 18 : 10
    ctx.setStrokeColor(major ? rgba(148, 163, 184, 0.40) : rgba(148, 163, 184, 0.18))
    ctx.setLineWidth(major ? 4.5 : 2.5)
    ctx.setLineCap(.round)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: cx + (tickR - len) * cos(ang), y: cy + (tickR - len) * sin(ang)))
    ctx.addLine(to: CGPoint(x: cx + tickR * cos(ang), y: cy + tickR * sin(ang)))
    ctx.strokePath()
}

// 4. Smart Charge Limit Gauge Track (full 360 dark glass track)
let gaugeR: CGFloat = 248
let gaugeW: CGFloat = 46

ctx.setStrokeColor(rgba(255, 255, 255, 0.09))
ctx.setLineWidth(gaugeW)
ctx.setLineCap(.round)
ctx.addArc(center: CGPoint(x: cx, y: cy), radius: gaugeR, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
ctx.strokePath()

// 5. Active Charge Arc (72% smart ceiling arc — luminous emerald -> cyan gradient!)
let startAng: CGFloat = -CGFloat.pi / 2
let endAng: CGFloat = startAng + 2.0 * CGFloat.pi * 0.72

// Soft outer glow under active arc
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 32, color: rgba(16, 185, 129, 0.65))
ctx.setStrokeColor(rgba(16, 185, 129, 0.75))
ctx.setLineWidth(gaugeW)
ctx.setLineCap(.round)
ctx.addArc(center: CGPoint(x: cx, y: cy), radius: gaugeR, startAngle: startAng, endAngle: endAng, clockwise: false)
ctx.strokePath()
ctx.restoreGState()

// Crisp gradient-stroked arc using path-to-stroke clip
ctx.saveGState()
let arcPath = CGMutablePath()
arcPath.addArc(center: CGPoint(x: cx, y: cy), radius: gaugeR, startAngle: startAng, endAngle: endAng, clockwise: false)
let strokedArc = arcPath.copy(strokingWithWidth: gaugeW, lineCap: .round, lineJoin: .round, miterLimit: 10)
ctx.addPath(strokedArc)
ctx.clip()

let arcGrad = CGGradient(
    colorsSpace: colorSpace,
    colors: [rgba(52, 211, 153), rgba(16, 185, 129), rgba(34, 211, 238)] as CFArray,
    locations: [0.0, 0.55, 1.0]
)!
ctx.drawLinearGradient(arcGrad, start: CGPoint(x: cx - gaugeR, y: cy - gaugeR), end: CGPoint(x: cx + gaugeR, y: cy + gaugeR), options: [])
ctx.restoreGState()

// 6. Precision Target Cap Marker (bright white-rimmed node at the end of the 72% arc!)
let capX = cx + gaugeR * cos(endAng)
let capY = cy + gaugeR * sin(endAng)
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 18, color: rgba(255, 255, 255, 0.75))
ctx.setFillColor(rgba(255, 255, 255, 0.98))
ctx.addArc(center: CGPoint(x: capX, y: capY), radius: 22, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
ctx.fillPath()
ctx.restoreGState()

ctx.setFillColor(rgba(16, 185, 129, 1.0))
ctx.addArc(center: CGPoint(x: capX, y: capY), radius: 11, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
ctx.fillPath()

// 7. Sleek Vector Lightning Bolt Centerpiece (crisp geometric SVG-style bolt)
let bolt = CGMutablePath()
bolt.move(to: CGPoint(x: cx + 22, y: cy - 142))
bolt.addLine(to: CGPoint(x: cx - 88, y: cy + 16))
bolt.addLine(to: CGPoint(x: cx - 6, y: cy + 16))
bolt.addLine(to: CGPoint(x: cx - 26, y: cy + 144))
bolt.addLine(to: CGPoint(x: cx + 90, y: cy - 18))
bolt.addLine(to: CGPoint(x: cx + 6, y: cy - 18))
bolt.closeSubpath()

// Bolt glow
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 28, color: rgba(52, 211, 153, 0.65))
ctx.addPath(bolt)
ctx.setFillColor(rgba(236, 253, 245, 0.96))
ctx.fillPath()
ctx.restoreGState()

// Bolt gradient fill (crisp white -> luminous mint)
ctx.saveGState()
ctx.addPath(bolt)
ctx.clip()
let boltGrad = CGGradient(
    colorsSpace: colorSpace,
    colors: [rgba(255, 255, 255), rgba(167, 243, 208), rgba(52, 211, 153)] as CFArray,
    locations: [0.0, 0.55, 1.0]
)!
ctx.drawLinearGradient(boltGrad, start: CGPoint(x: cx, y: cy - 142), end: CGPoint(x: cx, y: cy + 144), options: [])
ctx.restoreGState()

// 8. Crisp 2px inner specular border around squircle
ctx.restoreGState() // end squircle clip

ctx.saveGState()
let borderRect = sqRect.insetBy(dx: 1.5, dy: 1.5)
let borderPath = makeRoundedPath(borderRect, radius: cornerR - 1.5)
ctx.addPath(borderPath)
ctx.setStrokeColor(rgba(255, 255, 255, 0.16))
ctx.setLineWidth(3.0)
ctx.strokePath()
ctx.restoreGState()

let cgImg = ctx.makeImage()!
let dest = CGImageDestinationCreateWithURL(pngURL as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, cgImg, nil)
CGImageDestinationFinalize(dest)
print("Rendered \(pngURL.path)")
