import CoreGraphics
import Foundation
import ImageIO

// Draw the clock and lightning mark at each native icon resolution.
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a])!
}

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let size = base * scale
        let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
        let shape = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                           cornerWidth: 190, cornerHeight: 190, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -13), blur: 25, color: color(0, 0.04, 0.12, 0.26))
        context.addPath(shape)
        context.setFillColor(color(0.06, 0.19, 0.38))
        context.fillPath()
        context.restoreGState()
        context.addPath(shape)
        context.clip()
        let background = CGGradient(colorsSpace: space, colors: [
            color(0.09, 0.41, 0.69), color(0.035, 0.13, 0.33)
        ] as CFArray, locations: [0, 1])!
        context.drawLinearGradient(background, start: CGPoint(x: 400, y: 930),
                                   end: CGPoint(x: 640, y: 100), options: [.drawsBeforeStartLocation,.drawsAfterEndLocation])
        context.setLineCap(.round)
        context.setStrokeColor(color(0.95, 0.99, 1))
        context.setLineWidth(size <= 32 ? 68 : 52)
        context.addArc(center: CGPoint(x: 512, y: 512), radius: 281, startAngle: .pi * 0.47,
                       endAngle: .pi * 2.255, clockwise: false)
        context.strokePath()
        context.setFillColor(color(0.37, 0.97, 0.85))
        let points = [CGPoint(x: 557, y: 731), CGPoint(x: 364, y: 467), CGPoint(x: 491, y: 467),
                      CGPoint(x: 463, y: 293), CGPoint(x: 660, y: 562), CGPoint(x: 534, y: 562)]
        context.addLines(between: points)
        context.closePath()
        context.fillPath()
        context.fillEllipse(in: CGRect(x: 598, y: 735, width: 68, height: 68))
        let suffix = scale == 2 ? "@2x" : ""
        let file = folder.appending(path: "icon_\(base)x\(base)\(suffix).png")
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}
