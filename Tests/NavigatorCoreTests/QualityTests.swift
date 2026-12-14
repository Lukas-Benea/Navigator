import Darwin
import Foundation
import XCTest

@testable import NavigatorApp
@testable import NavigatorCore

final class QualityTests: XCTestCase {
  private var root: URL!
  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "Navigator-QA-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  }
  override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

  private func database() -> StateDatabase {
    StateDatabase(root.appendingPathComponent("Profil/State.sqlite"))
  }

  @MainActor
  private func waitForConflict(_ session: Session) async throws {
    for _ in 0..<200 {
      if session.conflict != nil { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    session.cancel()
    throw ConflictDidNotAppear()
  }

  private struct ConflictDidNotAppear: Error {}

  @MainActor
  func testConflictRetryRejectsReplacedSourceAndLaterQueuedItem() async throws {
    let s = Session(database: database(), initial: root)
    defer { s.cancel() }
    let target = try s.engine.create(in: root, name: "Ziel", data: nil)
    let first = try s.engine.create(in: root, name: "A.txt", data: Data([1]))
    let second = try s.engine.create(in: root, name: "B.txt", data: Data([2]))
    let existing = try s.engine.create(in: target, name: "A.txt", data: Data([3]))
    XCTAssertTrue(s.execute([first, second], .move, target))
    try await waitForConflict(s)
    _ = try s.engine.rename(first, to: "Original A.txt")
    _ = try s.engine.rename(second, to: "Original B.txt")
    try Data([4]).write(to: first)
    try Data([5]).write(to: second)
    s.resolve(.keep)
    await s.worker?.value

    XCTAssertEqual(try Data(contentsOf: first), Data([4]))
    XCTAssertEqual(try Data(contentsOf: second), Data([5]))
    XCTAssertEqual(try Data(contentsOf: existing), Data([3]))
    XCTAssertEqual(try DirectoryReader.read(target).map(\.name), ["A.txt"])
    XCTAssertTrue(s.undo.isEmpty)
    XCTAssertTrue(s.message?.contains("0 von 2") == true)
  }

  @MainActor
  func testConflictRetryRejectsDirectoryReusedAtSamePath() async throws {
    let s = Session(database: database(), initial: root)
    defer { s.cancel() }
    let target = try s.engine.create(in: root, name: "Ziel", data: nil)
    let file = try s.engine.create(in: root, name: "A.txt", data: Data([1]))
    _ = try s.engine.create(in: target, name: "A.txt", data: Data([2]))
    XCTAssertTrue(s.execute([file], .copy, target))
    try await waitForConflict(s)
    let renamed = try s.engine.rename(target, to: "Altes Ziel").from
    _ = try s.engine.create(in: root, name: "Ziel", data: nil)
    s.resolve(.keep)
    await s.worker?.value

    XCTAssertTrue(try DirectoryReader.read(target).isEmpty)
    XCTAssertEqual(try DirectoryReader.read(renamed).map(\.name), ["A.txt"])
    XCTAssertEqual(try Data(contentsOf: file), Data([1]))
    XCTAssertTrue(s.message?.contains("ersetzt") == true)
  }

  @MainActor
  func testCancellingAtSecondConflictPreservesCompletedAndUnprocessedFiles() async throws {
    let s = Session(database: database(), initial: root)
    defer { s.cancel() }
    let target = try s.engine.create(in: root, name: "Ziel", data: nil)
    let first = try s.engine.create(in: root, name: "A.txt", data: Data([1]))
    let second = try s.engine.create(in: root, name: "B.txt", data: Data([2]))
    let third = try s.engine.create(in: root, name: "C.txt", data: Data([3]))
    let existing = try s.engine.create(in: target, name: "B.txt", data: Data([4]))
    XCTAssertTrue(s.execute([first, second, third], .move, target))
    try await waitForConflict(s)
    s.cancel()
    await s.worker?.value

    XCTAssertEqual(try DirectoryReader.read(target).map(\.name), ["A.txt", "B.txt"])
    XCTAssertEqual(try Data(contentsOf: existing), Data([4]))
    XCTAssertEqual(try Data(contentsOf: second), Data([2]))
    XCTAssertEqual(try Data(contentsOf: third), Data([3]))
    XCTAssertEqual(s.undo.count, 1)
    XCTAssertTrue(s.message?.contains("1 von 3 erledigt. Vorgang abgebrochen.") == true)
    s.reverse(redoing: false)
    await s.worker?.value
    XCTAssertEqual(try Data(contentsOf: first), Data([1]))
  }

  func testUndoRefusesReplacementParentAndAllowsRestoredOriginalParent() throws {
    let engine = FileEngine()
    let source = try engine.create(in: root, name: "Quelle", data: nil)
    let target = try engine.create(in: root, name: "Ziel", data: nil)
    let file = try engine.create(in: source, name: "A.txt", data: Data([7]))
    let record = try XCTUnwrap(engine.run(.move, source: file, destination: target))

    let renamed = try engine.rename(source, to: "Quelle-alt").from
    _ = try engine.create(in: root, name: "Quelle", data: nil)
    XCTAssertThrowsError(try engine.reverse(record))
    XCTAssertTrue(try DirectoryReader.read(source).isEmpty)
    XCTAssertEqual(try Data(contentsOf: record.from), Data([7]))

    try FileManager.default.removeItem(at: source)
    _ = try engine.rename(renamed, to: "Quelle")
    let redo = try engine.reverse(record)
    XCTAssertEqual(try Data(contentsOf: file), Data([7]))
    _ = try engine.reverse(redo)
    XCTAssertEqual(try Data(contentsOf: record.from), Data([7]))
  }

  func testStagingNeverPublishesFromReplacedScratchDirectory() throws {
    let engine = FileEngine()
    let scratch = root.appendingPathComponent("Zwischenstand", isDirectory: true)
    let movedScratch = root.appendingPathComponent("Früherer Zwischenstand", isDirectory: true)
    let target = root.appendingPathComponent("Ziel")
    let replacement = scratch.appendingPathComponent("Inhalt")

    XCTAssertThrowsError(
      try engine.stage(in: root, target: target, scratch: scratch) { payload in
        try Data([1]).write(to: payload)
        try FileManager.default.moveItem(at: scratch, to: movedScratch)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        try Data([2]).write(to: replacement)
      })

    XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    XCTAssertEqual(try Data(contentsOf: replacement), Data([2]))
    XCTAssertEqual(
      try Data(contentsOf: movedScratch.appendingPathComponent("Inhalt")), Data([1]))
  }

  func testUnconfirmedTrashKeepsJournalWithoutFalseUndo() throws {
    let db = database()
    let kept = root.appendingPathComponent("Unbestätigter Papierkorb")
    let engine = FileEngine(database: db) { original in
      try FileManager.default.moveItem(at: original, to: kept)
      return nil
    }
    let source = try engine.create(in: root, name: "A", data: Data([7]))
    XCTAssertThrowsError(try engine.run(.trash, source: source, destination: root)) {
      XCTAssertTrue($0 is OperationUnconfirmed)
    }
    XCTAssertTrue(try db.values("trash.v1").isEmpty)
    XCTAssertEqual(try db.values("pending.v1").count, 1)
    XCTAssertEqual(try Data(contentsOf: kept), Data([7]))
  }

  func testConfirmedTrashCanUndoAndRedoInsideIsolatedDirectory() throws {
    let db = database()
    let kept = root.appendingPathComponent("Isolierter Papierkorb")
    let engine = FileEngine(database: db) { original in
      try FileManager.default.moveItem(at: original, to: kept)
      return kept
    }
    let source = try engine.create(in: root, name: "A", data: Data([8]))
    let record = try XCTUnwrap(engine.run(.trash, source: source, destination: root))
    XCTAssertEqual(record.from, kept)
    XCTAssertTrue(try db.values("pending.v1").isEmpty)
    let redo = try engine.reverse(record)
    XCTAssertEqual(try Data(contentsOf: source), Data([8]))
    _ = try engine.reverse(redo)
    XCTAssertEqual(try Data(contentsOf: kept), Data([8]))
    XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
  }

  func testNameDialogIdentitiesRejectReplacedObjects() throws {
    let engine = FileEngine()
    let folder = try engine.create(in: root, name: "Ordner", data: nil)
    let item = try engine.create(in: folder, name: "A", data: Data([1]))
    let folderIdentity = try ObjectIdentity.read(folder)
    let itemIdentity = try ObjectIdentity.read(item)

    _ = try engine.rename(item, to: "Original A")
    try Data([2]).write(to: item)
    XCTAssertThrowsError(try engine.rename(item, to: "B", expectedSource: itemIdentity))
    XCTAssertEqual(try Data(contentsOf: item), Data([2]))

    _ = try engine.rename(folder, to: "Ursprünglicher Ordner")
    _ = try engine.create(in: root, name: "Ordner", data: nil)
    XCTAssertThrowsError(
      try engine.create(in: folder, name: "B", data: nil, expectedDestination: folderIdentity))
    XCTAssertTrue(try DirectoryReader.read(folder).isEmpty)
  }

  @MainActor
  func testCutIdentityAndDropTargetAreCheckedBeforeAnOperationStarts() async throws {
    let s = Session(database: database(), initial: root)
    let target = try s.engine.create(in: root, name: "Ziel", data: nil)
    let file = try s.engine.create(in: root, name: "A", data: Data([1]))
    let cut = try ObjectIdentity.read(file)
    let drop = try ObjectIdentity.read(target)
    let original = try s.engine.rename(file, to: "Original").from
    try Data([2]).write(to: file)
    XCTAssertTrue(s.execute([file], .move, target, expectedSources: [file.path: cut]))
    await s.worker?.value
    XCTAssertEqual(try Data(contentsOf: file), Data([2]))
    XCTAssertTrue(try DirectoryReader.read(target).isEmpty)

    _ = try s.engine.rename(target, to: "Altes Ziel")
    _ = try s.engine.create(in: root, name: "Ziel", data: nil)
    XCTAssertTrue(s.execute([original], .copy, target, expectedTarget: drop))
    await s.worker?.value
    XCTAssertTrue(try DirectoryReader.read(target).isEmpty)
    XCTAssertEqual(try Data(contentsOf: original), Data([1]))
  }

  func testTagsRetainOriginalIdentityWhileEditorIsOpen() throws {
    let engine = FileEngine()
    let file = try engine.create(in: root, name: "A", data: Data())
    let identity = try ObjectIdentity.read(file)
    _ = try engine.rename(file, to: "Original")
    _ = try engine.create(in: root, name: "A", data: Data())
    XCTAssertThrowsError(
      try engine.changeTag("Abnahme", on: file, adding: true, expectedSource: identity))
    XCTAssertTrue(try FinderTags.names(for: file).isEmpty)
  }

  func testSessionRestoreIgnoresDuplicateClosedTabsAndClampsZoom() throws {
    var w = WindowState(root)
    w.panes[0].tabs[0].zoom = 1e100
    var valid = TabState(root)
    valid.zoom = -200
    w.panes[0].closed = [w.panes[0].tabs[0], valid, valid]
    let restored = try XCTUnwrap(WindowState.restored(from: JSONEncoder().encode(w)))
    XCTAssertEqual(restored.panes[0].tab.zoom, 120)
    XCTAssertEqual(restored.panes[0].closed.map(\.id), [valid.id])
    XCTAssertEqual(restored.panes[0].closed.first?.zoom, 32)
  }

  @MainActor
  func testHistoryDoesNotLoseSelectionOrHistoryWhenFolderDisappears() throws {
    let s = Session(database: database(), initial: root)
    let a = try s.engine.create(in: root, name: "A", data: nil)
    let b = try s.engine.create(in: root, name: "B", data: nil)
    let item = try s.engine.create(in: b, name: "Datei", data: Data())
    XCTAssertTrue(s.navigate(a, 0))
    XCTAssertTrue(s.navigate(b, 0))
    s.state.panes[0].tab.selection = [item]
    _ = try s.engine.rename(a, to: "A-getrennt")
    s.followHistory(0, back: true)
    XCTAssertEqual(s.tab(0).history.current, b)
    XCTAssertEqual(s.tab(0).history.back.last, a)
    XCTAssertEqual(s.tab(0).selection, [item])
    XCTAssertTrue(s.message?.contains("nicht verfügbar") == true)
  }
}
