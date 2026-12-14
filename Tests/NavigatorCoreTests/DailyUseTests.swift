import CoreGraphics
import CoreText
import CoreTransferable
import Foundation
import UniformTypeIdentifiers
import XCTest
import os

@testable import NavigatorApp
@testable import NavigatorCore

final class DailyUseTests: XCTestCase {
  private var root: URL!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "Navigator-02-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  }
  override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

  private func make(_ name: String, _ data: Data) throws -> URL {
    let item = root.appendingPathComponent(name)
    try data.write(to: item)
    return item
  }

  func testLocalContentFindsTextPDFAndCountsSkippedFiles() throws {
    _ = try make("Notiz.txt", Data("Ein überraschender Jahresabschluss".utf8))
    _ = try make("Bericht.md", try XCTUnwrap("Der Jahresabschluss".data(using: .utf16)))
    _ = try make("Falsch.txt", Data("Andere Datei".utf8))
    _ = try make("Nicht unterstützt.docx", Data("Jahresabschluss".utf8))
    _ = try make("Zu groß.txt", Data(repeating: 65, count: 8 * 1024 * 1024 + 1))
    _ = try make("Protokoll.pdf", try textPDF("Jahresabschluss"))
    var criteria = SearchCriteria()
    criteria.content = "jahresabschluss"
    let partial = OSAllocatedUnfairLock(initialState: [Int]())
    let report = try FileSearch.directory(
      root, recursive: false, hidden: false, criteria: criteria,
      scanContent: true
    ) { update in
      partial.withLock { $0.append(update.entries.count) }
    }
    XCTAssertEqual(Set(report.entries.map(\.name)), ["Notiz.txt", "Bericht.md", "Protokoll.pdf"])
    XCTAssertEqual(report.contentSkipped, 2)
    XCTAssertEqual(report.examined, 6)
    XCTAssertEqual(partial.withLock { $0.first }, 1)
  }

  private func textPDF(_ text: String) throws -> Data {
    let data = NSMutableData()
    let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
    var page = CGRect(x: 0, y: 0, width: 320, height: 210)
    let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &page, nil))
    context.beginPDFPage(nil)
    let attr = NSAttributedString(
      string: text,
      attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(
          "Helvetica" as CFString, 18, nil)
      ])
    context.textPosition = CGPoint(x: 20, y: 100)
    CTLineDraw(CTLineCreateWithAttributedString(attr), context)
    context.endPDFPage()
    context.closePDF()
    return data as Data
  }

  func testPrecancelledSearchStopsEvenOnAnEmptyFolder() async throws {
    let folder = try XCTUnwrap(root)
    let task = Task.detached {
      withUnsafeCurrentTask { $0?.cancel() }
      return try FileSearch.directory(
        folder, recursive: true, hidden: false, criteria: SearchCriteria(),
        scanContent: true)
    }
    do {
      _ = try await task.value
      XCTFail("Ein abgebrochener Suchauftrag muss abbrechen.")
    } catch is CancellationError {}
  }

  func testPermissionFailureMissingFolderAndWriteHint() throws {
    let child = try XCTUnwrap(root).appendingPathComponent("Gesperrt")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: child.path)
    XCTAssertEqual(DirectoryReader.writable(child), false)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: child.path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: child.path)
    }
    XCTAssertThrowsError(
      try FileSearch.directory(
        child, recursive: false, hidden: false,
        criteria: SearchCriteria())
    ) { error in
      XCTAssertTrue(FileAccessMessage.describe(error, at: child).contains("Kein Lesezugriff"))
    }
    let absent = root.appendingPathComponent("Nicht vorhanden")
    XCTAssertThrowsError(try DirectoryReader.read(absent)) { error in
      XCTAssertTrue(FileAccessMessage.describe(error, at: absent).contains("Laufwerk"))
    }
    let report = try FileSearch.directory(
      root, recursive: true, hidden: false, criteria: SearchCriteria())
    XCTAssertGreaterThanOrEqual(report.accessDenied, 1)
  }

  func testSuggestionsArePrefixBasedAndDeduplicated() {
    XCTAssertEqual(
      FileSearch.suggestions(
        ["Prüfung 2", "prüfung 2", "Bericht Prüfung", "Prüfung 3"],
        typing: "pruf", limit: 2), ["Prüfung 2", "Prüfung 3"])
    XCTAssertTrue(FileSearch.suggestions(["Beliebig"], typing: " ").isEmpty)
  }

  func testRangeSelectionAndGroupAlignmentPreserveOffsets() {
    let ids = (1...5).map { root.appendingPathComponent(String($0)) }
    var cursor = SelectionCursor()
    var selection = cursor.select(ids[1], in: ids, current: [], spanning: false, toggling: false)
    selection = cursor.select(ids[3], in: ids, current: selection, spanning: true, toggling: false)
    XCTAssertEqual(selection, Set(ids[1...3]))
    selection = cursor.select(ids[2], in: ids, current: selection, spanning: false, toggling: true)
    XCTAssertEqual(selection, [ids[1], ids[3]])
    let points = [CGPoint(x: 50, y: 50), CGPoint(x: 150, y: 50), CGPoint(x: 50, y: 150)]
    XCTAssertEqual(IconGrid.neighbor(from: 0, points: points, direction: .right), 1)
    XCTAssertEqual(IconGrid.neighbor(from: 0, points: points, direction: .down), 2)
    let delta = IconGrid.groupOffset(
      from: Array(points.prefix(2)), lead: points[1],
      requested: CGSize(width: -220, height: 75), pitch: 100, snap: true)
    XCTAssertEqual(delta, CGSize(width: 0, height: 100))
  }

  func testListOrderingPersistsWithoutReorderingFoldersBelowFiles() throws {
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("Ordner"), withIntermediateDirectories: false)
    _ = try make("A.txt", Data([1]))
    _ = try make("B.txt", Data([1, 2, 3]))
    let items = try DirectoryReader.read(root)
    var order = ListOrder()
    order.toggle(.size)
    XCTAssertEqual(order.sorted(items).map(\.name), ["Ordner", "B.txt", "A.txt"])
    order.toggle(.size)
    XCTAssertEqual(order.sorted(items).map(\.name), ["Ordner", "A.txt", "B.txt"])
    var session = WindowState(root)
    session.panes[0].tab.listOrder = order
    let saved = try JSONEncoder().encode(session)
    XCTAssertEqual(WindowState.restored(from: saved)?.panes[0].tab.listOrder, order)
  }
}

extension DailyUseTests {
  func testSearchRejectsDisconnectedFolderAfterSendingPartialResults() throws {
    let folder = try XCTUnwrap(root).appendingPathComponent("Dateibestand")
    let moved = root.appendingPathComponent("Abgezogen")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try Data("Beleg".utf8).write(to: folder.appendingPathComponent("Treffer.txt"))
    let didMove = OSAllocatedUnfairLock(initialState: false)
    XCTAssertThrowsError(
      try FileSearch.directory(
        folder, recursive: false, hidden: false,
        criteria: SearchCriteria()
      ) { _ in
        do {
          try FileManager.default.moveItem(at: folder, to: moved)
          didMove.withLock { $0 = true }
        } catch {}
      })
    XCTAssertTrue(didMove.withLock { $0 })
    XCTAssertEqual(
      try Data(contentsOf: moved.appendingPathComponent("Treffer.txt")), Data("Beleg".utf8))
  }

  func testDragExportsOriginalFileURLWithoutMaterializingACopy() async throws {
    let url = try make("Prüfbeleg 01.txt", Data([8, 9]))
    let data = try await FileDragItem(url: url).exported(as: .fileURL)
    let exported = try XCTUnwrap(URL(dataRepresentation: data, relativeTo: nil))
    XCTAssertEqual(exported.path, url.path)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: root.path), [url.lastPathComponent])
  }
}
