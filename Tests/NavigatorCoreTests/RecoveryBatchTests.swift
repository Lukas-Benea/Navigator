import Foundation
import XCTest
import os

@testable import NavigatorApp
@testable import NavigatorCore

final class RecoveryBatchTests: XCTestCase {
  private var root: URL!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
      "Navigator-022-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  }

  override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

  private func directory(_ name: String) throws -> URL {
    try FileEngine().create(in: root, name: name, data: nil)
  }

  private var database: StateDatabase { StateDatabase(root.appendingPathComponent("Test.sqlite")) }

  private func engineWithIsolatedTrash() throws -> FileEngine {
    let trash = try directory("Testpapierkorb")
    return FileEngine(database: database) { file in
      let target = trash.appendingPathComponent(UUID().uuidString)
      try FileManager.default.moveItem(at: file, to: target)
      return target
    }
  }

  private func write(_ name: String, _ directory: URL, byte: UInt8) throws -> URL {
    try FileEngine().create(in: directory, name: name, data: Data([byte]))
  }

  @MainActor
  func testOneCommandUndoesAndRedoesAllCopies() async throws {
    let engine = try engineWithIsolatedTrash()
    let session = Session(engine: engine, initial: root)
    let target = try directory("Ziel")
    let first = try write("A.txt", root, byte: 1)
    let second = try write("B.txt", root, byte: 2)
    XCTAssertTrue(session.execute([first, second], .copy, target))
    await session.worker?.value
    XCTAssertEqual(session.undo.count, 1)
    XCTAssertEqual(session.undo.last?.steps.count, 2)

    session.reverse(redoing: false)
    await session.worker?.value
    XCTAssertTrue(try DirectoryReader.read(target).isEmpty)
    XCTAssertTrue(session.undo.isEmpty)
    XCTAssertEqual(session.redo.last?.steps.count, 2)
    XCTAssertEqual(try Data(contentsOf: first), Data([1]))
    XCTAssertEqual(try Data(contentsOf: second), Data([2]))

    session.reverse(redoing: true)
    await session.worker?.value
    XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("A.txt")), Data([1]))
    XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("B.txt")), Data([2]))
    XCTAssertEqual(session.undo.last?.steps.count, 2)
    XCTAssertTrue(session.redo.isEmpty)
  }

  @MainActor
  func testModifiedNestedCopySurvivesPartialUndoAndOtherStepCanRedo() async throws {
    let engine = try engineWithIsolatedTrash()
    let session = Session(engine: engine, initial: root)
    let target = try directory("Ziel")
    let folder = try directory("Ordner")
    let original = try write("Innen", folder, byte: 1)
    let item = try write("Datei", root, byte: 2)
    XCTAssertTrue(session.execute([folder, item], .copy, target))
    await session.worker?.value
    XCTAssertEqual(session.undo.last?.steps.count, 2)
    let copy = target.appendingPathComponent("Ordner/Innen")
    let time = try XCTUnwrap(
      copy.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
    try Data([3]).write(to: copy)
    try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: copy.path)

    session.reverse(redoing: false)
    await session.worker?.value
    XCTAssertEqual(try Data(contentsOf: copy), Data([3]))
    XCTAssertEqual(try Data(contentsOf: original), Data([1]))
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: target.appendingPathComponent("Datei").path))
    XCTAssertEqual(session.undo.last?.steps.count, 1)
    XCTAssertEqual(session.undo.last?.blocked, true)
    XCTAssertEqual(session.redo.last?.steps.count, 1)
    XCTAssertTrue(session.message?.contains("1 von 2") == true)

    session.reverse(redoing: true)
    await session.worker?.value
    XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("Datei")), Data([2]))
    XCTAssertEqual(session.undo.last?.steps.count, 2)
    XCTAssertEqual(try Data(contentsOf: copy), Data([3]))
  }

  @MainActor
  func testGroupedMoveLeavesConflictingPathAndCanRetryRemainingStep() async throws {
    let session = Session(database: database, initial: root)
    let target = try directory("Ziel")
    let first = try write("A", root, byte: 1)
    let second = try write("B", root, byte: 2)
    XCTAssertTrue(session.execute([first, second], .move, target))
    await session.worker?.value
    _ = try write("A", root, byte: 3)
    session.reverse(redoing: false)
    await session.worker?.value
    XCTAssertEqual(try Data(contentsOf: first), Data([3]))
    XCTAssertEqual(try Data(contentsOf: second), Data([2]))
    XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("A")), Data([1]))
    XCTAssertEqual(session.undo.last?.steps.count, 1)
    XCTAssertEqual(session.redo.last?.steps.count, 1)
    try FileManager.default.removeItem(at: first)
    session.reverse(redoing: false)
    await session.worker?.value
    XCTAssertTrue(session.undo.isEmpty)
    XCTAssertEqual(session.redo.last?.steps.count, 2)
    XCTAssertEqual(try Data(contentsOf: first), Data([1]))
    session.reverse(redoing: true)
    await session.worker?.value
    XCTAssertEqual(try DirectoryReader.read(target).map(\.name), ["A", "B"])
  }

  @MainActor
  func testGroupedRenameUndoRestoresOriginalNamesAndOrder() async throws {
    let session = Session(database: database, initial: root)
    let source = try directory("Auswahl")
    let a = try write("A.txt", source, byte: 1)
    let b = try write("B.md", source, byte: 2)
    let parent = try ObjectIdentity.read(source)
    let requests = try [(a, "Beleg 01.txt"), (b, "Beleg 02.md")].map { file, name in
      Session.RenameRequest(
        source: file, name: name, sourceIdentity: try ObjectIdentity.read(file),
        parentIdentity: parent)
    }
    XCTAssertTrue(session.executeRenames(requests))
    await session.worker?.value
    XCTAssertEqual(try DirectoryReader.read(source).map(\.name), ["Beleg 01.txt", "Beleg 02.md"])
    XCTAssertEqual(session.undo.last?.steps.count, 2)
    session.reverse(redoing: false)
    await session.worker?.value
    XCTAssertEqual(try Data(contentsOf: a), Data([1]))
    XCTAssertEqual(try Data(contentsOf: b), Data([2]))
    session.reverse(redoing: true)
    await session.worker?.value
    XCTAssertEqual(try DirectoryReader.read(source).map(\.name), ["Beleg 01.txt", "Beleg 02.md"])
  }

  @MainActor
  func testBatchUndoIncludesOnlyCompletedStepsAfterMissingSource() async throws {
    let session = Session(database: database, initial: root)
    let target = try directory("Ziel")
    let a = try write("A", root, byte: 1)
    let b = root.appendingPathComponent("B")
    let c = try write("C", root, byte: 3)
    XCTAssertTrue(session.execute([a, b, c], .move, target))
    await session.worker?.value
    XCTAssertEqual(session.undo.count, 1)
    XCTAssertEqual(session.undo.last?.steps.map(\.index), [0, 2])
    XCTAssertTrue(session.message?.contains("2 von 3") == true)
    session.reverse(redoing: false)
    await session.worker?.value
    XCTAssertEqual(try Data(contentsOf: a), Data([1]))
    XCTAssertEqual(try Data(contentsOf: c), Data([3]))
    XCTAssertFalse(FileManager.default.fileExists(atPath: b.path))
  }

  func testRecoveryHidesLiveWorkAndKeepsLegacyAndUnreadableRowsSeparate() throws {
    let first = FileEngine(database: database)
    let other = FileEngine(database: StateDatabase(database.url))
    let source = try write("Quelle", root, byte: 4)
    let target = root.appendingPathComponent("Ausstehend")
    let id = UUID().uuidString
    var intent = FileEngine.Intent(
      action: "Kopie", source: source, target: target, phase: "Vorbereiten")
    try first.beginJournal(&intent, id)
    defer { first.endJournal(id) }
    XCTAssertTrue(try other.recoveryEntries().entries.isEmpty)
    try database.put(
      FileEngine.Intent(action: "Alt", source: source, target: target), bucket: "pending.v1",
      key: "alt")
    try database.put("defekt", bucket: "pending.v1", key: "defekt")
    first.endJournal(id)
    let rows = try other.recoveryEntries()
    XCTAssertEqual(rows.entries.map(\.id), [id, "alt"])
    XCTAssertEqual(rows.unreadable, 1)
    XCTAssertEqual(try other.inspectRecovery(rows.entries[1]).points.first?.status, .unverified)
    try other.acknowledgeRecovery(rows.entries[1])
    XCTAssertEqual(try Data(contentsOf: source), Data([4]))
    XCTAssertEqual(try other.recoveryEntries().unreadable, 1)
  }

  func testReopenedDatabaseReportsLastBatchCheckpointAndAllPlannedPaths() throws {
    let engine = FileEngine(database: database)
    let first = try write("A", root, byte: 1)
    let second = try write("B", root, byte: 2)
    let folder = try directory("Ziel")
    let batch = try XCTUnwrap(
      engine.beginBatch("Kopieren", paths: [first, second], folder: folder))
    try engine.checkpointBatch(batch, completed: 1)
    XCTAssertTrue(try engine.recoveryEntries().entries.isEmpty)
    engine.finishBatch(batch, leaveForRecovery: true)

    let reopened = FileEngine(database: StateDatabase(database.url))
    let entry = try XCTUnwrap(reopened.recoveryEntries().entries.first)
    XCTAssertEqual(entry.intent.phase, "1 von 2 Schritten bestätigt")
    XCTAssertEqual(try reopened.inspectRecovery(entry).affectedPaths, [first, second])
    try reopened.acknowledgeRecovery(entry)
    XCTAssertTrue(try reopened.recoveryEntries().entries.isEmpty)
    XCTAssertTrue(try database.values("pending-plans.v1").isEmpty)
    XCTAssertEqual(try Data(contentsOf: first), Data([1]))
  }

  func testCleanupExclusivelyRemovesEmptyIdentifiedStage() throws {
    let engine = FileEngine(database: database)
    let id = UUID().uuidString
    let stage = try directory(".navigator-" + id)
    let target = root.appendingPathComponent("Ziel")
    var intent = FileEngine.Intent(action: "Kopie", source: nil, target: target, stage: stage)
    intent.stageIdentity = try ObjectIdentity.read(stage)
    intent.targetParent = try ObjectIdentity.read(root)
    try engine.writeJournal(intent, id)
    let entry = try XCTUnwrap(engine.recoveryEntries().entries.first)
    XCTAssertTrue(try engine.inspectRecovery(entry).canRemoveEmptyStage)
    let data = try write("Inhalt", stage, byte: 11)
    XCTAssertFalse(try engine.inspectRecovery(entry).canRemoveEmptyStage)
    XCTAssertThrowsError(try engine.removeEmptyRecoveryStage(entry))
    XCTAssertEqual(try Data(contentsOf: data), Data([11]))
    try FileManager.default.removeItem(at: data)
    try engine.removeEmptyRecoveryStage(entry)
    XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
    XCTAssertEqual(try engine.recoveryEntries().entries.first?.id, id)
    try engine.acknowledgeRecovery(entry)
    XCTAssertTrue(try engine.recoveryEntries().entries.isEmpty)
  }

  func testReplacedParentPreventsCleanupAndStaleAcknowledgementFails() throws {
    let engine = FileEngine(database: database)
    let targetFolder = try directory("Zielordner")
    let id = UUID().uuidString
    let stageName = ".navigator-" + id
    let stage = try engine.create(in: targetFolder, name: stageName, data: nil)
    var intent = FileEngine.Intent(
      action: "Kopie", source: nil, target: targetFolder.appendingPathComponent("Ziel"),
      stage: stage)
    intent.stageIdentity = try ObjectIdentity.read(stage)
    intent.targetParent = try ObjectIdentity.read(targetFolder)
    try engine.writeJournal(intent, id)
    let stale = try XCTUnwrap(engine.recoveryEntries().entries.first)
    _ = try engine.rename(targetFolder, to: "Ursprüngliches Ziel")
    _ = try directory("Zielordner")
    _ = try engine.create(in: targetFolder, name: stageName, data: nil)
    XCTAssertEqual(try engine.inspectRecovery(stale).points.first?.status, .changed)
    XCTAssertThrowsError(try engine.removeEmptyRecoveryStage(stale))
    XCTAssertTrue(FileManager.default.fileExists(atPath: stage.path))
    intent.phase = "Neuer Schritt"
    try engine.writeJournal(intent, id)
    XCTAssertThrowsError(try engine.acknowledgeRecovery(stale))
    XCTAssertEqual(try engine.recoveryEntries().entries.first?.intent.phase, "Neuer Schritt")
  }

  func testRecoveryRestoresVerifiedOriginalAndKeepsPublishedCopy() throws {
    let engine = try engineWithIsolatedTrash()
    let source = try write("Original", root, byte: 6)
    let target = try write("Publizierte Kopie", root, byte: 6)
    let record = try XCTUnwrap(engine.run(.trash, source: source, destination: root))
    let id = UUID().uuidString
    var intent = FileEngine.Intent(
      action: "Verschieben", source: source, target: target,
      phase: "Original im Papierkorb", recovery: record.from)
    intent.sourceIdentity = record.identity
    intent.sourceParent = record.destinationIdentity
    intent.targetParent = try ObjectIdentity.read(root)
    intent.targetIdentity = try ObjectIdentity.read(target)
    intent.recoveryIdentity = record.identity
    intent.originalInTrash = record
    try engine.writeJournal(intent, id)
    let entry = try XCTUnwrap(engine.recoveryEntries().entries.first)
    XCTAssertTrue(try engine.inspectRecovery(entry).canRestoreOriginal)
    _ = try write("Original", root, byte: 7)
    XCTAssertThrowsError(try engine.restoreRecoveryOriginal(entry))
    XCTAssertEqual(try Data(contentsOf: source), Data([7]))
    try FileManager.default.removeItem(at: source)

    try engine.restoreRecoveryOriginal(entry)
    XCTAssertEqual(try Data(contentsOf: source), Data([6]))
    XCTAssertEqual(try Data(contentsOf: target), Data([6]))
    let updated = try XCTUnwrap(engine.recoveryEntries().entries.first)
    XCTAssertEqual(updated.intent.phase, "Original an den Ausgangsort zurückgelegt")
    XCTAssertFalse(try engine.inspectRecovery(updated).canRestoreOriginal)
  }

  func testJournalKeepsOrdinaryCopyWhenDestinationDisappearsDuringCopy() throws {
    let target = try directory("Ziel")
    let moved = root.appendingPathComponent("Ziel-alt")
    let source = root.appendingPathComponent("Quelle")
    try Data(repeating: 3, count: 16 << 20).write(to: source)
    let engine = FileEngine(database: database)
    let ran = OSAllocatedUnfairLock(initialState: false)
    let wasHidden = OSAllocatedUnfairLock(initialState: false)
    XCTAssertThrowsError(
      try engine.run(.copy, source: source, destination: target) { _ in
        guard
          ran.withLock({ state in
            if state { return false }
            state = true
            return true
          })
        else { return }
        wasHidden.withLock { $0 = (try? engine.recoveryEntries().entries.isEmpty) == true }
        do {
          try FileManager.default.moveItem(at: target, to: moved)
          try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        } catch {}
      })
    XCTAssertTrue(ran.withLock { $0 })
    XCTAssertTrue(wasHidden.withLock { $0 })
    let entry = try XCTUnwrap(engine.recoveryEntries().entries.first)
    let review = try engine.inspectRecovery(entry)
    XCTAssertEqual(review.points.first { $0.title == "Ziel" }?.status, .changed)
    XCTAssertFalse(review.canRemoveEmptyStage)
    XCTAssertEqual(try Data(contentsOf: source).count, 16 << 20)
    XCTAssertTrue(try DirectoryReader.read(target).isEmpty)
    XCTAssertTrue(
      try FileManager.default.contentsOfDirectory(atPath: moved.path).contains {
        $0.hasPrefix(".navigator-")
      })
  }

  @MainActor
  func testRetryRejectsReplacedSourceParentEvenWithSameFileIdentity() async throws {
    let from = try directory("Quelle")
    let to = try directory("Ziel")
    let a = try write("A.txt", from, byte: 1)
    let existing = try write("A.txt", to, byte: 2)
    let fileIdentity = try ObjectIdentity.read(a)
    let session = Session(database: database, initial: root)
    defer { session.cancel() }
    XCTAssertTrue(session.execute([a], .move, to))
    for _ in 0..<200 {
      if session.conflict != nil { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    _ = try XCTUnwrap(session.conflict)

    let old = try FileEngine().rename(from, to: "Quelle vorher").from
    _ = try directory("Quelle")
    try FileManager.default.linkItem(at: old.appendingPathComponent("A.txt"), to: a)
    XCTAssertTrue(try ObjectIdentity.read(a).sameObject(as: fileIdentity))
    session.resolve(.keep)
    await session.worker?.value
    XCTAssertTrue(session.undo.isEmpty)
    XCTAssertEqual(try Data(contentsOf: a), Data([1]))
    XCTAssertEqual(try Data(contentsOf: existing), Data([2]))
    XCTAssertEqual(try DirectoryReader.read(to).map(\.name), ["A.txt"])
  }
}
