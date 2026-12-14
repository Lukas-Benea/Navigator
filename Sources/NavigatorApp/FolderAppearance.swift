import AppKit
import ImageIO
import SwiftUI

enum FolderTone: String, CaseIterable, Identifiable {
  case system = "Standard"
  case blue = "Blau"
  case teal = "Türkis"
  case green = "Grün"
  case yellow = "Gelb"
  case orange = "Orange"
  case red = "Rot"
  case pink = "Rosa"
  case violet = "Violett"
  case gray = "Grau"
  var id: Self { self }

  var color: Color? {
    switch self {
    case .system: nil
    case .blue: Contour.adaptive(0x285BC0, 0x6D9BF5)
    case .teal: Contour.adaptive(0x13877F, 0x61D0C8)
    case .green: Contour.adaptive(0x397E40, 0x83CE89)
    case .yellow: Contour.adaptive(0xA37308, 0xE9C35A)
    case .orange: Contour.adaptive(0xB55819, 0xEDAA71)
    case .red: Contour.adaptive(0xB33E4C, 0xF18E98)
    case .pink: Contour.adaptive(0xAA4C7F, 0xE7A0C7)
    case .violet: Contour.adaptive(0x6D54B5, 0xB5A0F0)
    case .gray: Contour.adaptive(0x626C7B, 0x9DAAB8)
    }
  }

  @MainActor var swatch: NSImage {
    let tone = color.map(NSColor.init) ?? NSColor.secondaryLabelColor
    return NSImage(size: NSSize(width: 14, height: 14), flipped: false) { bounds in
      tone.setFill()
      NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2)).fill()
      return true
    }
  }
}

enum FolderArtwork {
  static func imported(from url: URL) throws -> Data {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    let thumbnailOptions: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 256,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary),
      let bytes = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { throw CocoaError(.fileReadCorruptFile) }
    return bytes
  }

  @MainActor static func finderIcon(for url: URL) throws -> Data {
    let image = NSWorkspace.shared.icon(forFile: url.path)
    guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
      let data = NSBitmapImageRep(cgImage: source).representation(using: .png, properties: [:])
    else { throw CocoaError(.fileReadCorruptFile) }
    return data
  }
}
