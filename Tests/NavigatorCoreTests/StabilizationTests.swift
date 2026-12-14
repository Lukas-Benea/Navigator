import Foundation
import XCTest

@testable import NavigatorApp
@testable import NavigatorCore

final class StabilizationTests: XCTestCase {
  private var root: URL!
  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appending(
      component: "Navigator-Prüfung-" + UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  }
  override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
  private func database() -> StateDatabase {
    StateDatabase(root.appendingPathComponent("Profil/db.sqlite"))
  }
  func testSidebarPlacesAreLexical() throws {
    let absent = root.appending(component: "Nicht vorhanden", directoryHint: .isDirectory)
    let urls = SidebarPlace.allCases.map { $0.url(in: absent) }
    XCTAssertEqual(
      urls.map(\.lastPathComponent),
      ["Desktop", "Documents", "Downloads", "Pictures", "Music", "Movies"])
    XCTAssertFalse(FileManager.default.fileExists(atPath: absent.path))
  }
  func testRestoreRepairsFocusAndRejectsInvalidArchives() throws {
    var w = WindowState(root)
    w.side = 1
    w.panes[0].active = UUID()
    let restored = try XCTUnwrap(WindowState.restored(from: JSONEncoder().encode(w)))
    XCTAssertEqual(restored.side, 0)
    XCTAssertEqual(restored.panes[0].active, w.panes[0].tab.id)
    w.panes[0].tabs = []
    XCTAssertNil(WindowState.restored(from: try JSONEncoder().encode(w)))
    XCTAssertNil(WindowState.restored(from: Data([1, 2, 3])))
  }
  func testManuallyPositionedObjectAfterRenameAndReplacement() throws {
    let db = database()
    let engine = FileEngine()
    let u = try engine.create(in: root, name: "A.md", data: Data())
    func key(_ name: String) throws -> String {
      try XCTUnwrap(DirectoryReader.read(root).first { $0.name == name }?.layoutKey)
    }
    let original = try key("A.md")
    try db.put(
      Slot(x: 160, y: 180, size: 88, tint: "Grün", icon: Data([1])), bucket: "layout.v1",
      key: original)
    _ = try engine.rename(u, to: "B.md")
    _ = try engine.create(in: root, name: "A.md", data: Data())
    XCTAssertEqual(try key("B.md"), original)
    XCTAssertNotEqual(try key("A.md"), original)
    let bytes = try XCTUnwrap(database().values("layout.v1")[original])
    let slot = try JSONDecoder().decode(Slot.self, from: bytes)
    XCTAssertEqual(slot.x, 160)
    XCTAssertEqual(slot.y, 180)
    XCTAssertEqual(slot.size, 88)
    XCTAssertEqual(slot.tint, "Grün")
    XCTAssertEqual(slot.icon, Data([1]))
  }
  @MainActor func testWindowCommandsAndSeparatePaneState() throws {
    let first = Session(database: database(), initial: root)
    let next = Session(database: database(), initial: root)
    let b = try FileEngine().create(in: root, name: "B", data: nil)
    first.toggleSplit()
    first.navigate(b, 1)
    first.newTab(root, 1)
    first.close(1)
    XCTAssertEqual(first.tab(1).history.current, b)
    first.reopen(1)
    XCTAssertEqual(first.tab(1).history.current, root)
    XCTAssertEqual(first.state.panes[1].tabs.count, 2)
    XCTAssertEqual(next.state.panes[1].tabs.count, 1)
    let old = first.tab(0).history.current
    first.navigate(root.appendingPathComponent("entfernt"), 0)
    XCTAssertNotNil(first.message)
    XCTAssertEqual(first.tab(0).history.current, old)
  }
  @MainActor func testBatchConflictKeepAndSkip() async throws {
    let s = Session(database: database(), initial: root)
    let d = try s.engine.create(in: root, name: "Ziel", data: nil)
    let u = try s.engine.create(in: root, name: "A.txt", data: Data([1]))
    let dst = try s.engine.create(in: d, name: "A.txt", data: Data([2]))
    for decision in [Session.ConflictChoice.keep, .skip] {
      XCTAssertTrue(s.execute([u], .copy, d))
      for _ in 0..<200 where s.conflict == nil { try await Task.sleep(for: .milliseconds(10)) }
      XCTAssertNotNil(s.conflict)
      XCTAssertFalse(s.execute([u], .move, d))
      s.resolve(decision)
      await s.worker?.value
    }
    XCTAssertEqual(try Data(contentsOf: dst), Data([2]))
    XCTAssertEqual(try Data(contentsOf: d.appendingPathComponent("A 2.txt")), Data([1]))
    XCTAssertEqual(try DirectoryReader.read(d).count, 2)
  }
  @MainActor func testRejectedDropsAndUndoState() async throws {
    let s = Session(database: database(), initial: root)
    XCTAssertFalse(s.execute([URL(string: "https://example.invalid/Datei")!], .copy, root))
    let u = try s.engine.create(in: root, name: "A", data: Data([3]))
    let d = try s.engine.create(in: root, name: "Ziel", data: nil)
    XCTAssertTrue(s.execute([u], .move, d))
    await s.worker?.value
    XCTAssertEqual(s.undo.count, 1)
    s.reverse(redoing: false)
    await s.worker?.value
    XCTAssertEqual(try Data(contentsOf: u), Data([3]))
    s.reverse(redoing: true)
    await s.worker?.value
    XCTAssertEqual(s.undo.count, 1)
    XCTAssertFalse(FileManager.default.fileExists(atPath: u.path))
  }
  @MainActor func testListingStopsAndIgnoresOldReloads() async throws {
    let l = Listing()
    let engine = FileEngine()
    let b = try engine.create(in: root, name: "B", data: nil)
    _ = try engine.create(in: b, name: "sichtbar", data: Data())
    l.load(root, hidden: false)
    l.stop()
    l.load(b, hidden: false)
    for _ in 0..<200 where l.loading { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertNil(l.error)
    XCTAssertEqual(l.entries.map(\.name), ["sichtbar"])
    l.stop()
  }
  func testAbsentTargetPreservesSourceAndRejectsInvalidAddress() throws {
    let engine = FileEngine()
    let u = try engine.create(in: root, name: "A", data: Data([5]))
    for op in [FileAction.copy, .move] {
      XCTAssertThrowsError(
        try engine.run(op, source: u, destination: root.appendingPathComponent("getrennt")))
    }
    XCTAssertEqual(try Data(contentsOf: u), Data([5]))
    XCTAssertThrowsError(try DirectoryReader.address("/x\u{0}y"))
  }
}
