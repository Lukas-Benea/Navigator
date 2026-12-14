import Foundation
import XCTest

@testable import NavigatorCore

final class CoreTests: XCTestCase {
  private var root: URL!
  private let engine = FileEngine()
  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "NavigatorTests-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  }
  override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
  func dir(_ name: String) throws -> URL { try engine.create(in: root, name: name, data: nil) }
  func file(_ name: String, _ text: String = "Test") throws -> URL {
    try engine.create(in: root, name: name, data: Data(text.utf8))
  }
  func testCopyAndDuplicate() throws {
    let u = try file("A.md")
    let d = try dir("Ziel")
    _ = try engine.run(.copy, source: u, destination: d)
    _ = try engine.run(.duplicate, source: u, destination: d)
    for f in [u, d.appendingPathComponent("A.md"), root.appendingPathComponent("A Kopie.md")] {
      XCTAssertEqual(try Data(contentsOf: f), Data("Test".utf8))
    }
  }
  func testCollisionNeverReplaces() throws {
    let u = try file("A")
    let d = try dir("Ziel")
    let existing = try engine.create(in: d, name: "A", data: Data("fremd".utf8))
    for op in [FileAction.copy, .move] {
      XCTAssertThrowsError(try engine.run(op, source: u, destination: d))
    }
    XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "fremd")
    XCTAssertEqual(try DirectoryReader.read(d, hidden: true).count, 1)
  }
  func testMoveUndoRedoAndRename() throws {
    let u = try file("A")
    let d = try dir("Ziel")
    let undo = try XCTUnwrap(engine.run(.move, source: u, destination: d))
    let redo = try engine.reverse(undo)
    _ = try engine.reverse(redo)
    let rename = try engine.rename(undo.from, to: "B")
    XCTAssertEqual(try String(contentsOf: rename.from, encoding: .utf8), "Test")
    XCTAssertFalse(FileManager.default.fileExists(atPath: u.path))
  }
  func testUndoRejectsReplacement() throws {
    let f = try file("A")
    let r = try engine.rename(f, to: "B")
    _ = try engine.rename(r.from, to: "original")
    _ = try file("B", "Ersatz")
    XCTAssertThrowsError(try engine.reverse(r))
  }
  func testSymlinkAndRecursiveCopy() throws {
    let d = try dir("Ziel")
    let source = try file("A")
    let link = root.appendingPathComponent("Link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
    _ = try engine.run(.copy, source: link, destination: d)
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(
        atPath: d.appendingPathComponent("Link").path), source.path)
    XCTAssertThrowsError(try engine.run(.copy, source: root, destination: d))
  }
  func testPackageAndHiddenEntries() throws {
    _ = try dir("Demo.app")
    _ = try file(".versteckt")
    let entries = try DirectoryReader.read(root)
    XCTAssertEqual(entries.count, 1)
    XCTAssertFalse(entries[0].directory)
    XCTAssertEqual(try DirectoryReader.read(root, hidden: true).count, 2)
  }
  func testInvalidNamesAndAddresses() throws {
    for n in ["", ".", "..", "a/b", "a\u{0}b"] {
      XCTAssertThrowsError(try engine.create(in: root, name: n, data: nil))
    }
    XCTAssertThrowsError(try DirectoryReader.address("relativ"))
    XCTAssertEqual(
      try DirectoryReader.address("~").path, FileManager.default.homeDirectoryForCurrentUser.path)
    XCTAssertThrowsError(try DirectoryReader.read(root.appendingPathComponent("fehlt")))
  }
  func testDeniedWriteIsReported() throws {
    let d = try dir("Gesperrt")
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: d.path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: d.path)
    }
    XCTAssertThrowsError(try engine.create(in: d, name: "A", data: nil))
  }
  func testCancellation() async throws {
    let u = try file("A")
    let d = try dir("Ziel")
    let job = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try FileEngine().run(.copy, source: u, destination: d)
    }
    do {
      _ = try await job.value
      XCTFail("Abbruch erwartet")
    } catch is CancellationError {}
    XCTAssertTrue(try DirectoryReader.read(d, hidden: true).isEmpty)
  }
  func testHistoryRestoration() throws {
    let d = try dir("B")
    let e = try dir("C")
    var h = History(root)
    h.visit(d)
    h.visit(e)
    h.previous()
    var copy = try JSONDecoder().decode(History.self, from: JSONEncoder().encode(h))
    XCTAssertEqual(copy.current, d)
    copy.next()
    XCTAssertEqual(copy.current, e)
    copy.previous()
    copy.visit(root)
    XCTAssertTrue(copy.forward.isEmpty)
  }
  func testExternalChangeNotifies() throws {
    let event = expectation(description: "Extern erstellter Eintrag erkannt")
    event.assertForOverFulfill = false
    let watcher = try XCTUnwrap(DirectoryWatch(root) { event.fulfill() })
    try withExtendedLifetime(watcher) {
      _ = try file("extern")
      wait(for: [event], timeout: 4)
    }
  }
}

extension CoreTests {
  func testSessionRoundTripWithTwentyTabs() throws {
    var window = WindowState(root)
    window.split = true
    window.side = 1
    for i in 0..<20 {
      let d = try dir("Tab-\(i)")
      var t = TabState(d)
      t.mode = i.isMultiple(of: 2) ? .icons : .columns
      t.zoom = Double(42 + i)
      t.selection = [d]
      t.anchor = d
      window.panes[i % 2].tabs.append(t)
      window.panes[i % 2].active = t.id
    }
    let restore = try JSONDecoder().decode(WindowState.self, from: JSONEncoder().encode(window))
    XCTAssertTrue(restore.split)
    XCTAssertEqual(restore.side, 1)
    for p in [0, 1] {
      XCTAssertEqual(restore.panes[p].tabs.count, 11)
      let t = restore.panes[p].tab
      XCTAssertEqual(t.history.current, window.panes[p].tab.history.current)
      XCTAssertEqual(t.zoom, window.panes[p].tab.zoom)
      XCTAssertEqual(t.anchor, t.selection.first)
    }
  }
  func testJournalAndLayoutReopen() throws {
    let url = root.appendingPathComponent("Daten/db.sqlite")
    let db = StateDatabase(url)
    try db.put(["x": 324, "y": 142, "size": 88], bucket: "layout.v1", key: "Objekt")
    let again = StateDatabase(url)
    let blob = try XCTUnwrap(again.values("layout.v1")["Objekt"])
    XCTAssertEqual(try JSONDecoder().decode([String: Int].self, from: blob)["size"], 88)
    let service = FileEngine(database: again)
    _ = try service.create(in: root, name: "Test.md", data: Data())
    XCTAssertTrue(try again.values("pending.v1").isEmpty)
    try again.put("unvollständig", bucket: "pending.v1", key: "Test")
    XCTAssertNotNil(try StateDatabase(url).values("pending.v1")["Test"])
  }
  func testConcurrentDestination() async throws {
    let d = try dir("Ziel")
    let a = try dir("A")
    let b = try dir("B")
    let aFile = try engine.create(in: a, name: "gleich.txt", data: Data("A".utf8))
    let bFile = try engine.create(in: b, name: "gleich.txt", data: Data("B".utf8))
    let winners = await withTaskGroup(of: Bool.self) { group in
      for u in [aFile, bFile] {
        group.addTask {
          do {
            _ = try FileEngine().run(.copy, source: u, destination: d)
            return true
          } catch { return false }
        }
      }
      var n = 0
      for await success in group where success { n += 1 }
      return n
    }
    XCTAssertEqual(winners, 1)
    XCTAssertEqual(try DirectoryReader.read(d, hidden: true).count, 1)
  }
  func testLargeDirectory() throws {
    guard ProcessInfo.processInfo.environment["NAVIGATOR_LARGE_TEST"] == "1" else {
      throw XCTSkip("Lastlauf mit NAVIGATOR_LARGE_TEST=1")
    }
    for i in 0..<50_000 {
      let fd = open(
        root.appendingPathComponent("Beleg-\(i).txt").path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
      guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
      close(fd)
    }
    let clock = ContinuousClock()
    let start = clock.now
    let entries = try DirectoryReader.read(root) { batch in
      print("Erste Teillieferung: \(batch.count) Einträge nach \(start.duration(to:clock.now))")
    }
    print("50.000 Einträge lesen und sortieren: \(start.duration(to:clock.now))")
    XCTAssertEqual(entries.count, 50_000)
  }
}
extension CoreTests {
  func testMidCopyCancellationCleansStaging() async throws {
    let d = try dir("Ziel")
    let u = try engine.create(
      in: root, name: "Bytes", data: Data(repeating: 0x5a, count: 16 * 1024 * 1024))
    let job = Task.detached {
      try FileEngine().run(.copy, source: u, destination: d) { _ in
        withUnsafeCurrentTask { $0?.cancel() }
      }
    }
    do {
      _ = try await job.value
      XCTFail("Kopie hätte abbrechen müssen")
    } catch is CancellationError {}
    XCTAssertEqual(try DirectoryReader.read(d, hidden: true).count, 0)
    XCTAssertEqual(try Data(contentsOf: u).count, 16 * 1024 * 1024)
  }
  func testPackageCopyAndMetadata() throws {
    let d = try dir("Ziel")
    let pkg = try dir("Beispiel.app")
    _ = try engine.create(in: pkg, name: "Inhalt", data: Data("Paket".utf8))
    let key = "de.navigator.fixture"
    let data = Data("Wert".utf8)
    XCTAssertEqual(
      data.withUnsafeBytes { setxattr(pkg.path, key, $0.baseAddress, $0.count, 0, 0) }, 0)
    _ = try engine.run(.copy, source: pkg, destination: d)
    let result = d.appendingPathComponent("Beispiel.app")
    XCTAssertEqual(
      try Data(contentsOf: result.appendingPathComponent("Inhalt")), Data("Paket".utf8))
    var stored = [UInt8](repeating: 0, count: data.count)
    XCTAssertEqual(getxattr(result.path, key, &stored, stored.count, 0, 0), data.count)
    XCTAssertEqual(Data(stored), data)
  }
}
extension CoreTests {
  func testCreateAllDocumentTypes() throws {
    for format in DocumentTemplates.allCases {
      let bytes = try format.data()
      let result = try engine.create(in: root, name: format.filename, data: bytes)
      let read = try Data(contentsOf: result)
      XCTAssertEqual(read, bytes)
      switch format {
      case .excel, .word, .powerpoint: XCTAssertTrue(read.starts(with: [0x50, 0x4b, 3, 4]))
      case .pdf: XCTAssertTrue(read.starts(with: Data("%PDF-".utf8)))
      case .json: XCTAssertNotNil(try JSONSerialization.jsonObject(with: read))
      default: XCTAssertNotNil(String(data: read, encoding: .utf8))
      }
    }
  }
}
