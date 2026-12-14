import Darwin
import Foundation
import XCTest

@testable import NavigatorApp
@testable import NavigatorCore

final class VolumeTransferTests: XCTestCase {
  private var root: URL!
  private var source: URL!
  private var target: URL!
  private var retained: URL!
  private var database: StateDatabase!
  private var engine: FileEngine!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    database = StateDatabase(root.appendingPathComponent("State.sqlite"))
    engine = FileEngine(database: database)
    source = root.appendingPathComponent("Quelle")
    target = root.appendingPathComponent("Ziel")
    retained = root.appendingPathComponent("Wiederherstellung")
    try FileManager.default.createDirectory(at: retained, withIntermediateDirectories: false)
  }

  override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

  func testRegularFileMovesAfterVerification() throws {
    let bytes = Data("Prüfinhalt".utf8)
    try bytes.write(to: source)
    try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: source.path)
    let attr = "org.navigator.fixture"
    XCTAssertEqual(
      bytes.withUnsafeBytes { setxattr(source.path, attr, $0.baseAddress, $0.count, 0, 0) }, 0)
    let recovery = retained.appendingPathComponent("Original")
    let result = try XCTUnwrap(
      engine.transferAcrossVolumes(.move, source: source, target: target, progress: nil) {
        url in
        XCTAssertEqual(try Data(contentsOf: self.target), bytes)
        try FileManager.default.moveItem(at: url, to: recovery)
        return recovery
      })
    XCTAssertEqual(result.from.path, target.path)
    XCTAssertEqual(result.crossVolume, true)
    XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
    XCTAssertEqual(try Data(contentsOf: recovery), bytes)
    XCTAssertEqual(try Data(contentsOf: target), bytes)
    XCTAssertEqual(try database.values("pending.v1").count, 0)
    XCTAssertEqual(try database.values("trash.v1").count, 1)
  }

  func testCopyDirectoryPreservesLinkAndFiles() throws {
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
    let payload = source.appendingPathComponent("Datei")
    try Data([1, 2, 3]).write(to: payload)
    try FileManager.default.createSymbolicLink(
      atPath: source.appendingPathComponent("Link").path, withDestinationPath: "Datei")
    _ = try engine.transferAcrossVolumes(.copy, source: source, target: target, progress: nil) {
      _ in
      XCTFail("Kopieren darf die Quelle nicht verschieben")
      throw BrowserError.unsupported
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: payload.path))
    XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("Datei")), Data([1, 2, 3]))
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(
        atPath: target.appendingPathComponent("Link").path),
      "Datei")
  }

  func testTrashFailureReportsPartialMoveAndKeepsBothFiles() throws {
    try Data([8]).write(to: source)
    XCTAssertThrowsError(
      try engine.transferAcrossVolumes(.move, source: source, target: target, progress: nil) {
        _ in throw BrowserError.unsupported
      }
    ) { XCTAssertTrue($0 is TransferIncomplete) }
    XCTAssertEqual(try Data(contentsOf: source), Data([8]))
    XCTAssertEqual(try Data(contentsOf: target), Data([8]))
    let entry = try XCTUnwrap(database.values("pending.v1").values.first)
    let journal = try JSONDecoder().decode(FileEngine.Intent.self, from: entry)
    XCTAssertEqual(journal.target.path, target.path)
    XCTAssertTrue(journal.phase?.hasPrefix("Ziel veröffentlicht") == true)
  }

  func testCollisionPreservesBothPaths() throws {
    try Data([4]).write(to: source)
    try Data([7]).write(to: target)
    XCTAssertThrowsError(
      try engine.transferAcrossVolumes(.move, source: source, target: target, progress: nil)
    ) {
      XCTAssertEqual(($0 as NSError).code, Int(EEXIST))
    }
    XCTAssertEqual(try Data(contentsOf: source), Data([4]))
    XCTAssertEqual(try Data(contentsOf: target), Data([7]))
    XCTAssertTrue(try database.values("pending.v1").isEmpty)
  }

  func testChangeDuringCopyNeverPublishesDestination() throws {
    let bytes = Data(repeating: 8, count: 8 << 20)
    try bytes.write(to: source)
    let original = try TransferManifest.read(source)
    let source = try XCTUnwrap(source)
    XCTAssertThrowsError(
      try engine.transferAcrossVolumes(
        .move, source: source, target: target,
        progress: { _ in
          try? Data([12]).write(to: source)
        }
      ) { _ in
        XCTFail("Eine während der Kopie geänderte Quelle darf nicht verschoben werden.")
        throw BrowserError.changed
      })
    XCTAssertThrowsError(try original.revalidate(source))
    XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    XCTAssertFalse(
      try FileManager.default.contentsOfDirectory(atPath: root.path).contains {
        $0.hasPrefix(".navigator-")
      })
  }

  func testCancelledCrossVolumeCopyNeverPublishesDestination() async throws {
    try Data(repeating: 2, count: 16 << 20).write(to: source)
    let source = try XCTUnwrap(source)
    let target = try XCTUnwrap(target)
    let engine = try XCTUnwrap(engine)
    let task = Task.detached {
      try engine.transferAcrossVolumes(
        .move, source: source, target: target,
        progress: { _ in
          withUnsafeCurrentTask { $0?.cancel() }
        }
      ) { _ in throw BrowserError.unsupported }
    }
    do {
      _ = try await task.value
      XCTFail("Eine abgebrochene Kopie muss einen Fehler melden.")
    } catch is CancellationError {}
    XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    XCTAssertTrue(try database.values("pending.v1").isEmpty)
  }

  func testFileDropPayloadIgnoresSameFolderAndRejectsMixedURLs() throws {
    let dir = root.appendingPathComponent("AndererOrdner")
    let valid = source.appendingPathComponent("Datei")
    let sameFolder = dir.appendingPathComponent("ImZiel")
    XCTAssertEqual(
      try DropFiles.validated([valid, valid, sameFolder], target: dir).map(\.path),
      [valid.path])
    XCTAssertThrowsError(
      try DropFiles.validated([valid, URL(string: "https://example.org")], target: dir))
    XCTAssertThrowsError(try DropFiles.validated([valid, nil], target: dir))
  }

  func testWithTwoMountedTestVolumes() throws {
    let environment = ProcessInfo.processInfo.environment
    guard let a = environment["NAVIGATOR_TEST_VOLUME_A"],
      let b = environment["NAVIGATOR_TEST_VOLUME_B"]
    else {
      throw XCTSkip("Zwei eingebundene Testvolumes sind erforderlich.")
    }
    let volumeA = URL(filePath: a, directoryHint: .isDirectory)
    let volumeB = URL(filePath: b, directoryHint: .isDirectory)
    guard try ObjectIdentity.read(volumeA).device != ObjectIdentity.read(volumeB).device else {
      return XCTFail("Beide Testpfade liegen auf demselben Volume.")
    }
    let name = "NavigatorTest-" + UUID().uuidString
    let from = try engine.create(in: volumeA, name: name, data: nil)
    defer { try? FileManager.default.removeItem(at: from) }
    let to = try engine.create(in: volumeB, name: name, data: nil)
    defer { try? FileManager.default.removeItem(at: to) }
    let content = Data("Volume-Prüfung".utf8)
    let document = try engine.create(in: from, name: "Prüfung.txt", data: content)
    _ = try engine.run(.copy, source: document, destination: to)
    XCTAssertEqual(try Data(contentsOf: to.appendingPathComponent("Prüfung.txt")), content)
    let moved = try XCTUnwrap(
      engine.run(.move, source: document, destination: to, newName: "Verschoben.txt"))
    XCTAssertFalse(FileManager.default.fileExists(atPath: document.path))
    XCTAssertEqual(try Data(contentsOf: moved.from), content)
    let reversed = try engine.reverse(moved)
    XCTAssertEqual(try Data(contentsOf: reversed.from), content)
  }
}

extension VolumeTransferTests {
  func testNativeFileURLProviderRoundTrip() async throws {
    let fixture = try XCTUnwrap(source)
    try Data([6]).write(to: fixture)
    let provider = NSItemProvider(object: fixture as NSURL)
    let decoded = try await withCheckedThrowingContinuation {
      (waiter: CheckedContinuation<URL, Error>) in
      _ = provider.loadDataRepresentation(forTypeIdentifier: "public.file-url") { data, error in
        if let data, let url = URL(dataRepresentation: data, relativeTo: nil) {
          waiter.resume(returning: url)
        } else {
          waiter.resume(throwing: error ?? BrowserError.invalidAddress)
        }
      }
    }
    XCTAssertTrue(decoded.isFileURL)
    XCTAssertEqual(decoded.path, fixture.path)
  }

  func testMetadataMismatchAndSpecialFileAreDetected() throws {
    try Data([1]).write(to: source)
    try FileManager.default.copyItem(at: source, to: target)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: source.path)
    let sourceManifest = try TransferManifest.read(source)
    let targetManifest = try TransferManifest.read(target)
    XCTAssertFalse(sourceManifest.equivalent(to: targetManifest))
    let fifo = root.appendingPathComponent("Pipe")
    XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
    XCTAssertThrowsError(try TransferManifest.read(fifo))
  }
}
