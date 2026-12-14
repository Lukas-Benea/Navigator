import Darwin
import Foundation
import PDFKit

enum LocalContentScan {
  static let maxBytes = 8 * 1024 * 1024
  static let textExtensions: Set<String> = [
    "txt", "md", "markdown", "csv", "tsv", "json", "xml", "html", "htm",
    "yaml", "yml", "log", "swift", "py", "js", "css", "ini", "toml", "tex",
  ]

  enum Match { case found, absent, skipped }

  static func read(_ url: URL, term: String) throws -> Match {
    let suffix = url.pathExtension.lowercased()
    guard suffix == "pdf" || suffix.isEmpty || textExtensions.contains(suffix) else {
      return .skipped
    }
    try Task.checkCancellation()
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { throw posix(url) }
    let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer { try? file.close() }
    var metadata = stat()
    guard fstat(descriptor, &metadata) == 0 else { throw posix(url) }
    guard metadata.st_mode & S_IFMT == S_IFREG, metadata.st_size <= maxBytes else {
      return .skipped
    }
    let bytes = try file.read(upToCount: maxBytes + 1) ?? Data()
    guard bytes.count <= maxBytes else { return .skipped }
    try Task.checkCancellation()
    if suffix == "pdf" {
      guard let pdf = PDFDocument(data: bytes), !pdf.isLocked else { return .skipped }
      var extractedText = false
      for pageIndex in 0..<pdf.pageCount {
        try Task.checkCancellation()
        if let page = pdf.page(at: pageIndex)?.string, !page.isEmpty {
          extractedText = true
          if page.localizedStandardContains(term) { return .found }
        }
      }
      return extractedText ? .absent : .skipped
    }
    let prefix = Array(bytes.prefix(2))
    let utf16 = prefix == [0xFF, 0xFE] || prefix == [0xFE, 0xFF]
    guard utf16 || !bytes.contains(0),
      let text = String(data: bytes, encoding: utf16 ? .utf16 : .utf8)
    else { return .skipped }
    return text.localizedStandardContains(term) ? .found : .absent
  }
}
