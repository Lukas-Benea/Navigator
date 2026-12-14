import AppKit
import Foundation
import PDFKit
import XCTest

@testable import NavigatorApp
@testable import NavigatorCore

final class FeatureTests: XCTestCase {
  private var root: URL!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
      "Navigator-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: root)
  }

  @discardableResult private func file(_ name: String, size: Int = 3, in folder: URL? = nil) throws
    -> URL
  {
    let url = (folder ?? root).appendingPathComponent(name)
    try Data(repeating: 4, count: size).write(to: url)
    return url
  }

  private func directory(_ name: String) throws -> URL {
    let url = root.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
  }

  func testCombinedSearchMatchesNameTypeSizeAndDate() throws {
    let old = Date(timeIntervalSince1970: 1_750_000_000)
    let recent = old.addingTimeInterval(3600)
    let expected = try file("Jahresprüfung 2025.PDF", size: 14)
    let wrongDate = try file("Jahresprufung 2025 alt.pdf", size: 14)
    let wrongSize = try file("Jahresprüfung 2025 klein.pdf", size: 2)
    let wrongType = try file("Jahresprüfung 2025.png", size: 14)
    let wrongName = try file("Zusammenfassung 2025.pdf", size: 14)
    for item in [expected, wrongSize, wrongType, wrongName] {
      try FileManager.default.setAttributes([.modificationDate: recent], ofItemAtPath: item.path)
    }
    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: wrongDate.path)
    var criteria = SearchCriteria()
    criteria.name = "jahresPRUFUNG 2025"
    criteria.kind = .document
    criteria.suffixes = ".PDF, DOCX"
    criteria.minimumBytes = 4
    criteria.maximumBytes = 14
    criteria.dateFrom = recent.addingTimeInterval(-1)
    criteria.dateBefore = recent.addingTimeInterval(1)
    let result = try FileSearch.directory(root, recursive: false, hidden: false, criteria: criteria)
    XCTAssertEqual(result.entries.map(\.name), [expected.lastPathComponent])
    XCTAssertEqual(result.unreadable, 0)
  }

  func testScopeHiddenAndSymlinkHandling() throws {
    let child = try directory("Unterordner")
    let hiddenFolder = try directory(".ausgeblendet")
    let extra = try directory("Separat")
    let exposed = try file("Direkt.txt")
    let nested = try file("Tief.txt", in: child)
    let hidden = try file("Verborgen.txt", in: hiddenFolder)
    _ = try file("Nicht über Link.txt", in: extra)
    try FileManager.default.createSymbolicLink(
      at: child.appendingPathComponent("Verweis"), withDestinationURL: extra)
    var criteria = SearchCriteria()
    criteria.suffixes = "txt"
    let flat = try FileSearch.directory(root, recursive: false, hidden: false, criteria: criteria)
    XCTAssertEqual(flat.entries.map(\.name), [exposed.lastPathComponent])
    let tree = try FileSearch.directory(child, recursive: true, hidden: false, criteria: criteria)
    XCTAssertEqual(tree.entries.map(\.name), [nested.lastPathComponent])
    let invisible = try FileSearch.directory(
      root, recursive: true, hidden: true, criteria: criteria)
    XCTAssertTrue(invisible.entries.contains { $0.name == hidden.lastPathComponent })
  }

  func testIndexCandidatesAreRecheckedAndDeduplicated() throws {
    let nested = try directory("Katalog")
    let visible = try file("Formular.pdf", in: nested)
    let stale = nested.appendingPathComponent("Entfernt.pdf")
    let other = try file("Außerhalb.pdf")
    let hidden = try directory(".intern")
    let privateFile = try file("Privat.pdf", in: hidden)
    var criteria = SearchCriteria()
    criteria.suffixes = "pdf"
    let all = try FileSearch.indexed(
      [visible, visible, stale, other, privateFile], root: root,
      immediate: false, hidden: false, criteria: criteria, indexLimited: true)
    XCTAssertEqual(Set(all.entries.map(\.url.path)), Set([visible.path, other.path]))
    XCTAssertTrue(all.limited)
    let flat = try FileSearch.indexed(
      [visible, other], root: root, immediate: true,
      hidden: false, criteria: criteria)
    XCTAssertEqual(flat.entries.map(\.url.path), [other.path])
    let narrowed = try FileSearch.indexed(
      [visible, other], root: nested, immediate: true,
      hidden: false, criteria: criteria)
    XCTAssertEqual(narrowed.entries.map(\.url.path), [visible.path])
  }

  func testSearchLimitsAndInvalidBounds() throws {
    _ = try file("Vorgang 1.txt")
    _ = try file("Vorgang 2.txt")
    var criteria = SearchCriteria()
    criteria.name = "vorgang"
    XCTAssertTrue(
      try FileSearch.directory(root, recursive: true, hidden: false, criteria: criteria, limit: 1)
        .limited)
    criteria.maximumBytes = 2
    criteria.minimumBytes = 3
    XCTAssertThrowsError(
      try FileSearch.directory(root, recursive: true, hidden: false, criteria: criteria))
    criteria.minimumBytes = nil
    criteria.content = "Beispiel"
    XCTAssertThrowsError(
      try FileSearch.directory(root, recursive: false, hidden: false, criteria: criteria)
    ) {
      XCTAssertEqual(
        ($0 as? SearchIssue)?.errorDescription, SearchIssue.indexRequired.errorDescription)
    }
  }

  @MainActor func testSpotlightPredicateIncludesSafeBoundValues() {
    var criteria = SearchCriteria()
    criteria.name = "Projekt*"
    criteria.content = "Text \"mit\" Prozent %"
    criteria.minimumBytes = 55
    criteria.dateFrom = Date(timeIntervalSince1970: 1_750_000_000)
    let format = SpotlightSearch.predicate(for: criteria).predicateFormat
    XCTAssertTrue(format.contains(NSMetadataItemFSNameKey))
    XCTAssertTrue(format.contains(NSMetadataItemTextContentKey))
    XCTAssertTrue(format.contains(NSMetadataItemFSSizeKey))
    XCTAssertTrue(format.contains(NSMetadataItemFSContentChangeDateKey))
    XCTAssertTrue(format.contains("55"))
  }

  func testFinderTagRoundTripAndTagSearch() throws {
    let url = try file("Text.txt")
    let engine = FileEngine()
    try engine.changeTag("  Testbeleg  ", on: url, adding: true)
    try engine.changeTag("testbeleg", on: url, adding: true)
    try engine.changeTag("Behalten", on: url, adding: true)
    XCTAssertEqual(Set(try FinderTags.names(for: url)), Set(["Testbeleg", "Behalten"]))
    var criteria = SearchCriteria()
    criteria.tags = "testbeleg, Behalten"
    XCTAssertEqual(
      try FileSearch.directory(root, recursive: false, hidden: false, criteria: criteria).entries
        .count, 1)
    try engine.changeTag("Testbeleg", on: url, adding: false)
    XCTAssertEqual(try FinderTags.names(for: url), ["Behalten"])
    XCTAssertTrue(
      try FileSearch.directory(root, recursive: true, hidden: false, criteria: criteria).entries
        .isEmpty)
  }

  func testTaggingASymlinkDoesNotChangeItsTarget() throws {
    let original = try file("Test.txt")
    let link = root.appendingPathComponent("Symbolischer Verweis")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
    XCTAssertThrowsError(try FileEngine().changeTag("Prüfung", on: link, adding: true))
    XCTAssertTrue(try FinderTags.names(for: original).isEmpty)
  }

  func testOfficeAndPDFDocumentCreationWithExtensions() throws {
    let engine = FileEngine()
    let word = try engine.createDocument(in: root, name: "Bericht", template: .word)
    let excel = try engine.createDocument(in: root, name: "Tabelle.XLSX", template: .excel)
    let slides = try engine.createDocument(in: root, name: "Vortrag", template: .powerpoint)
    let pdf = try engine.createDocument(in: root, name: "Beleg.", template: .pdf)
    XCTAssertEqual(
      [word, excel, slides, pdf].map(\.lastPathComponent),
      ["Bericht.docx", "Tabelle.XLSX", "Vortrag.pptx", "Beleg.pdf"])
    XCTAssertEqual(try xmlRoot(word, entry: "word/document.xml"), "document")
    XCTAssertEqual(try xmlRoot(excel, entry: "xl/workbook.xml"), "workbook")
    XCTAssertEqual(try xmlRoot(slides, entry: "ppt/presentation.xml"), "presentation")
    XCTAssertEqual(PDFDocument(url: pdf)?.pageCount, 1)
    let before = try Data(contentsOf: word)
    XCTAssertThrowsError(try engine.createDocument(in: root, name: "Bericht.docx", template: .word))
    XCTAssertEqual(try Data(contentsOf: word), before)
    XCTAssertThrowsError(try engine.createDocument(in: root, name: "../Datei", template: .pdf))
  }

  private func xmlRoot(_ file: URL, entry: String) throws -> String? {
    let unzip = Process()
    let pipe = Pipe()
    unzip.executableURL = URL(filePath: "/usr/bin/unzip")
    unzip.arguments = ["-p", file.path, entry]
    unzip.standardOutput = pipe
    try unzip.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    unzip.waitUntilExit()
    XCTAssertEqual(unzip.terminationStatus, 0)
    return try XMLDocument(data: data).rootElement()?.localName
  }

  func testIconOptionsRestoreAndGridProtectsManualPositions() throws {
    var window = WindowState(root)
    let old = try JSONEncoder().encode(window)
    XCTAssertNil(WindowState.restored(from: old)?.panes[0].tab.iconOptions)
    var options = IconOptions()
    options.arrangement = .grid
    options.order = .size
    options.snap = true
    options.thumbnails = true
    window.panes[0].tab.iconOptions = options
    XCTAssertEqual(
      WindowState.restored(from: try JSONEncoder().encode(window))?.panes[0].tab.iconOptions,
      options)
    let first = CGPoint(x: 50, y: 50)
    XCTAssertEqual(
      IconGrid.positions(manual: [first, nil, nil], columns: 2, pitch: 100),
      [first, CGPoint(x: 150, y: 50), CGPoint(x: 50, y: 150)])
    XCTAssertEqual(
      IconGrid.aligned(CGPoint(x: 113, y: 15), pitch: 100, snap: true),
      CGPoint(x: 150, y: 50))
  }

  func testFolderArtworkIsBoundedAndInvalidImagesFail() throws {
    let frame = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 768, pixelsHigh: 384,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    let original = root.appendingPathComponent("Original.png")
    try XCTUnwrap(frame.representation(using: .png, properties: [:])).write(to: original)
    let data = try FolderArtwork.imported(from: original)
    let preview = try XCTUnwrap(NSBitmapImageRep(data: data))
    XCTAssertEqual(preview.pixelsWide, 256)
    XCTAssertEqual(preview.pixelsHigh, 128)
    XCTAssertThrowsError(try FolderArtwork.imported(from: file("Kein Bild.png")))
  }
}

extension FeatureTests {
  @MainActor func testCutIsLimitedToOurPasteboardGeneration() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let clipboard = FileClipboard(board: board)
    let first = try file("Ausschneiden.txt")
    let second = try file("Andere Datei.txt")
    guard clipboard.write([first], cut: true) else {
      throw XCTSkip("Die isolierte macOS-Zwischenablage steht im Testprozess nicht zur Verfügung.")
    }
    XCTAssertEqual(clipboard.request().files.map(\.path), [first.path])
    XCTAssertEqual(clipboard.request().action, .move)
    let generation = try XCTUnwrap(clipboard.request().generation)
    clipboard.completedMove([first], generation: generation)
    XCTAssertTrue(clipboard.request().files.isEmpty)
    XCTAssertTrue(clipboard.write([first], cut: true))
    board.clearContents()
    XCTAssertTrue(board.writeObjects([second as NSURL]))
    XCTAssertEqual(clipboard.request().files.map(\.path), [second.path])
    XCTAssertEqual(clipboard.request().action, .copy)
    XCTAssertEqual(clipboard.request(forceMove: true).action, .move)
  }
}
