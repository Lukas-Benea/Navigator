import Foundation

public enum DocumentTemplates: String, CaseIterable {
  case text = "Textdatei"
  case markdown = "Markdown"
  case json = "JSON"
  case html = "HTML"
  case swift = "Swift"
  case pdf = "PDF-Dokument"
  case word = "Word-Dokument"
  case excel = "Excel-Tabelle"
  case powerpoint = "PowerPoint-Präsentation"
  public var ext: String {
    switch self {
    case .text: "txt"
    case .markdown: "md"
    case .json: "json"
    case .html: "html"
    case .swift: "swift"
    case .pdf: "pdf"
    case .word: "docx"
    case .excel: "xlsx"
    case .powerpoint: "pptx"
    }
  }
  public var filename: String { "Unbenannt." + ext }
  public func outputName(for input: String) throws -> String {
    guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      ![".", ".."].contains(input), !input.contains("/"), !input.utf8.contains(0)
    else {
      throw BrowserError.invalidName
    }
    if (input as NSString).pathExtension.caseInsensitiveCompare(ext) == .orderedSame {
      return input
    }
    return input + (input.hasSuffix(".") ? "" : ".") + ext
  }
  public func data() throws -> Data {
    switch self {
    case .text: return Data()
    case .markdown: return Data("# Unbenannt\n".utf8)
    case .json: return Data("{}\n".utf8)
    case .html:
      return Data(
        "<!doctype html>\n<html lang=\"de\"><meta charset=\"utf-8\"><title>Unbenannt</title><body></body></html>\n"
          .utf8)
    case .swift: return Data("import Foundation\n".utf8)
    default:
      #if SWIFT_PACKAGE
        let bundle = Bundle.module
      #else
        let bundle = Bundle.main
      #endif
      guard let u = bundle.url(forResource: "Vorlage", withExtension: ext) else {
        throw CocoaError(.fileNoSuchFile)
      }
      return try Data(contentsOf: u)
    }
  }
}
