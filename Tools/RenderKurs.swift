import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

private func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
  CGColor(
    srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
    blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

private func bitmap(_ width: Int, _ height: Int) -> CGContext {
  CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
    space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

private func polygon(_ points: [(CGFloat, CGFloat)]) -> CGPath {
  let path = CGMutablePath()
  for (index, point) in points.enumerated() {
    let p = CGPoint(x: point.0, y: point.1)
    if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
  }
  path.closeSubpath()
  return path
}

private func fill(_ path: CGPath, _ color: CGColor, _ context: CGContext) {
  context.addPath(path)
  context.setFillColor(color)
  context.fillPath()
}

private func icon(_ size: Int) -> CGImage {
  let context = bitmap(size, size)
  context.translateBy(x: 0, y: CGFloat(size))
  context.scaleBy(x: CGFloat(size) / 100, y: -CGFloat(size) / 100)
  let rect = CGRect(x: 5, y: 4, width: 90, height: 90)
  let tile = CGPath(roundedRect: rect, cornerWidth: 22, cornerHeight: 22, transform: nil)
  context.saveGState()
  context.setShadow(offset: CGSize(width: 0, height: -1.5), blur: 3.3, color: color(0x0B1732, 0.40))
  fill(tile, color(0x20324D), context)
  context.restoreGState()

  context.saveGState()
  context.addPath(tile)
  context.clip()
  let sheen = CGGradient(
    colorsSpace: rgb, colors: [color(0x3B4D70), color(0x1E2C48), color(0x122034)] as CFArray,
    locations: [0, 0.55, 1])!
  context.drawLinearGradient(
    sheen, start: CGPoint(x: 13, y: 2), end: CGPoint(x: 74, y: 96),
    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
  context.restoreGState()
  context.addPath(
    CGPath(
      roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 21.5,
      cornerHeight: 21.5, transform: nil))
  context.setStrokeColor(color(0xC3D2FD, 0.22))
  context.setLineWidth(0.8)
  context.strokePath()

  // A single directional silhouette with a clearly separated origin.
  let needle = polygon([(24, 49), (76, 25), (58, 76), (49, 56), (39, 64), (39, 54)])
  fill(needle, color(0xEAF0FF), context)
  fill(polygon([(49, 56), (76, 25), (58, 76)]), color(0x829DF0), context)
  context.setFillColor(color(0xA2B8FF))
  context.fillEllipse(in: CGRect(x: 29, y: 68, width: 8.5, height: 8.5))
  return context.makeImage()!
}

private func png(_ image: CGImage, at url: URL) throws {
  guard
    let writer = CGImageDestinationCreateWithURL(
      url as CFURL, UTType.png.identifier as CFString, 1, nil)
  else { throw CocoaError(.fileWriteUnknown) }
  CGImageDestinationAddImage(writer, image, nil)
  guard CGImageDestinationFinalize(writer) else { throw CocoaError(.fileWriteUnknown) }
}

private func caption(_ value: String, size: CGFloat, shade: UInt32, point: CGPoint, in c: CGContext)
{
  let font = CTFontCreateWithName("HelveticaNeue" as CFString, size, nil)
  let attributes =
    [
      NSAttributedString.Key(kCTFontAttributeName as String): font,
      NSAttributedString.Key(kCTForegroundColorAttributeName as String): color(shade),
    ] as [NSAttributedString.Key: Any]
  let line = CTLineCreateWithAttributedString(
    NSAttributedString(string: value, attributes: attributes))
  c.textPosition = point
  CTLineDraw(line, c)
}

private func study() -> CGImage {
  let c = bitmap(920, 472)
  c.setFillColor(color(0xEEF1F8))
  c.fill(CGRect(x: 0, y: 0, width: 920, height: 472))
  caption("Navigator · Kurs", size: 26, shade: 0x222C44, point: CGPoint(x: 26, y: 432), in: c)
  caption(
    "Größenvergleich auf hellen und dunklen Dock-Flächen", size: 14, shade: 0x485570,
    point: CGPoint(x: 27, y: 406), in: c)
  for (row, palette) in [(0, (0xD5DCEB as UInt32, 0x27324A as UInt32)), (1, (0x2A3142, 0xE6EBF8))] {
    let y = CGFloat(222 - row * 192)
    fill(
      CGPath(
        roundedRect: CGRect(x: 24, y: y, width: 872, height: 166),
        cornerWidth: 19, cornerHeight: 19, transform: nil), color(palette.0), c)
    for (index, size) in [128, 64, 32, 16].enumerated() {
      let center: CGFloat = [167, 390, 602, 790][index]
      let extent = CGFloat(size)
      c.draw(
        icon(size),
        in: CGRect(
          x: center - extent / 2, y: y + 83 - extent / 2 + 7,
          width: extent, height: extent))
      caption(
        "\(size) px", size: 13, shade: palette.1,
        point: CGPoint(x: center - 17, y: y + 14), in: c)
    }
  }
  return c.makeImage()!
}

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let assets = [
  ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32),
  ("icon_32x32@2x", 64), ("icon_128x128", 128), ("icon_128x128@2x", 256),
  ("icon_256x256", 256), ("icon_256x256@2x", 512), ("icon_512x512", 512),
  ("icon_512x512@2x", 1024),
]
for (name, size) in assets {
  try png(icon(size), at: output.appendingPathComponent(name + ".png"))
}
try png(study(), at: URL(fileURLWithPath: CommandLine.arguments[2]))
