import Darwin
import Foundation
import os

public struct RecoveryEntry: Identifiable, Sendable {
  public let id: String
  public let intent: FileEngine.Intent
  private let bytes: Data
  public var started: Date? { intent.created }
  public var affectedCount: Int? { intent.batchSize }

  init(id: String, intent: FileEngine.Intent, bytes: Data) {
    self.id = id
    self.intent = intent
    self.bytes = bytes
  }

  func matches(_ bytes: Data?) -> Bool { self.bytes == bytes }
}

public struct RecoveryPoint: Identifiable, Sendable {
  public enum Status: String, Sendable {
    case confirmed = "Identität bestätigt"
    case unverified = "Vorhanden · Identität unbekannt"
    case missing = "Am geprüften Ort nicht vorhanden"
    case changed = "Objekt oder übergeordneter Ordner wurde ersetzt"
    case unavailable = "Ort nicht erreichbar oder Zugriff verweigert"
  }

  public let title: String
  public let url: URL
  public let status: Status
  public var id: String { title }
  public var canReveal: Bool { status == .confirmed || status == .unverified }
}

public struct RecoveryReview: Sendable {
  public let points: [RecoveryPoint]
  public let affectedPaths: [URL]
  public let canRemoveEmptyStage: Bool
  public let canRestoreOriginal: Bool
}

public struct BatchJournal: Sendable {
  fileprivate let id: String
  fileprivate var intent: FileEngine.Intent
}

extension FileEngine {
  private static let live = OSAllocatedUnfairLock(initialState: Set<String>())
  private static let pending = "pending.v1"
  private static let plans = "pending-plans.v1"

  public func beginBatch(_ title: String, paths: [URL], folder: URL) throws -> BatchJournal? {
    guard paths.count > 1, let database else { return nil }
    let id = UUID().uuidString
    var intent = Intent(action: title, source: nil, target: folder)
    intent.phase = "0 von \(paths.count) Schritten bestätigt"
    intent.batchSize = paths.count
    // The intent references an immutable plan so checkpoints write only a small record.
    try database.put(paths, bucket: Self.plans, key: id)
    do { try beginJournal(&intent, id) } catch {
      try? database.remove(bucket: Self.plans, key: id)
      throw error
    }
    return BatchJournal(id: id, intent: intent)
  }

  public func checkpointBatch(_ journal: BatchJournal?, completed: Int) throws {
    guard let journal, let count = journal.intent.batchSize else { return }
    var intent = journal.intent
    intent.phase = "\(completed) von \(count) Schritten bestätigt"
    try writeJournal(intent, journal.id)
  }

  public func finishBatch(_ journal: BatchJournal?, leaveForRecovery: Bool = false) {
    guard let journal else { return }
    defer { endJournal(journal.id) }
    if !leaveForRecovery {
      do {
        try database?.remove(bucket: Self.pending, key: journal.id)
        try database?.remove(bucket: Self.plans, key: journal.id)
      } catch {
        // A surviving journal still refers to the original plan.
      }
    }
  }

  func beginJournal(_ intent: inout Intent, _ id: String) throws {
    guard database != nil else { return }
    intent.created = Date()
    intent.process = getpid()
    _ = Self.live.withLock { $0.insert(id) }
    do { try writeJournal(intent, id) } catch {
      endJournal(id)
      throw error
    }
  }

  func writeJournal(_ intent: Intent, _ id: String) throws {
    try database?.put(intent, bucket: Self.pending, key: id)
  }

  func endJournal(_ id: String) { _ = Self.live.withLock { $0.remove(id) } }

  func forgetJournal(_ id: String) { try? database?.remove(bucket: Self.pending, key: id) }

  private static func active(_ intent: Intent, _ id: String) -> Bool {
    if live.withLock({ $0.contains(id) }) { return true }
    guard let pid = intent.process, pid > 0 else { return false }
    if pid == getpid() { return false }
    return kill(pid, 0) == 0 || errno != ESRCH
  }

  public func recoveryEntries() throws -> (entries: [RecoveryEntry], unreadable: Int) {
    var entries: [RecoveryEntry] = []
    var unreadable = 0
    for (id, data) in try database?.values(Self.pending) ?? [:] {
      guard let intent = try? JSONDecoder().decode(Intent.self, from: data) else {
        unreadable += 1
        continue
      }
      if !Self.active(intent, id) {
        entries.append(RecoveryEntry(id: id, intent: intent, bytes: data))
      }
    }
    return (
      entries.sorted {
        let left = $0.started ?? .distantPast
        let right = $1.started ?? .distantPast
        return left == right ? $0.id < $1.id : left > right
      }, unreadable
    )
  }

  private func requireCurrent(_ entry: RecoveryEntry) throws {
    guard !Self.active(entry.intent, entry.id),
      entry.matches(try database?.values(Self.pending)[entry.id])
    else { throw BrowserError.changed }
  }

  public func inspectRecovery(_ entry: RecoveryEntry) throws -> RecoveryReview {
    try requireCurrent(entry)
    let intent = entry.intent
    var points: [RecoveryPoint] = []
    func add(_ title: String, _ url: URL?, _ identity: ObjectIdentity?, _ parent: ObjectIdentity?) {
      if let url {
        points.append(
          RecoveryPoint(
            title: title, url: url, status: Self.recoveryStatus(url, identity, parent)))
      }
    }
    add("Quelle", intent.source, intent.sourceIdentity, intent.sourceParent)
    if intent.source != intent.target {
      add(
        intent.batchSize == nil ? "Ziel" : "Auftragsordner", intent.target, intent.targetIdentity,
        intent.targetParent)
    }
    add("Zwischenordner", intent.stage, intent.stageIdentity, intent.targetParent)
    add(
      "Gemeldeter Wiederherstellungsort", intent.recovery, intent.recoveryIdentity,
      intent.originalInTrash?.fromParent)
    let stageIsEmpty = safeEmptyStage(entry) != nil
    let affected: [URL]
    if intent.batchSize != nil, let bytes = try? database?.values(Self.plans)[entry.id] {
      affected = (try? JSONDecoder().decode([URL].self, from: bytes)) ?? []
    } else {
      affected = []
    }
    return RecoveryReview(
      points: points, affectedPaths: affected, canRemoveEmptyStage: stageIsEmpty,
      canRestoreOriginal: restorableReceipt(intent) != nil)
  }

  public func acknowledgeRecovery(_ entry: RecoveryEntry) throws {
    try requireCurrent(entry)
    try database?.remove(bucket: Self.pending, key: entry.id)
    if entry.intent.batchSize != nil {
      try? database?.remove(bucket: Self.plans, key: entry.id)
    }
  }

  public func removeEmptyRecoveryStage(_ entry: RecoveryEntry) throws {
    try requireCurrent(entry)
    guard let stage = safeEmptyStage(entry), let parent = entry.intent.targetParent,
      let expected = entry.intent.stageIdentity
    else { throw BrowserError.changed }
    try withDirectory(Self.parent(of: stage), expected: parent) { fd in
      var info = stat()
      guard fstatat(fd, stage.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
        throw posix(stage)
      }
      guard ObjectIdentity.captured(info).sameObject(as: expected) else {
        throw BrowserError.changed
      }
      // AT_REMOVEDIR refuses any payload, including one created since the check.
      guard unlinkat(fd, stage.lastPathComponent, AT_REMOVEDIR) == 0 else { throw posix(stage) }
    }
  }

  public func restoreRecoveryOriginal(_ entry: RecoveryEntry) throws {
    try requireCurrent(entry)
    guard let record = restorableReceipt(entry.intent) else { throw BrowserError.changed }
    guard Self.live.withLock({ $0.insert(entry.id).inserted }) else { throw BrowserError.busy }
    defer { endJournal(entry.id) }
    guard entry.matches(try database?.values(Self.pending)[entry.id]) else {
      throw BrowserError.changed
    }
    _ = try reverse(record)
    var updated = entry.intent
    updated.phase = "Original an den Ausgangsort zurückgelegt"
    updated.originalInTrash = nil
    try writeJournal(updated, entry.id)
  }

  private func restorableReceipt(_ intent: Intent) -> Reversal? {
    guard let record = intent.originalInTrash, record.trashUndo == true,
      record.revision != nil, let parent = record.destinationIdentity,
      let trashParent = record.fromParent,
      record.from == intent.recovery, record.to == intent.source,
      Self.recoveryStatus(record.to, nil, parent) == .missing,
      Self.recoveryStatus(record.from, record.identity, trashParent) == .confirmed
    else { return nil }
    return record
  }

  private func safeEmptyStage(_ entry: RecoveryEntry) -> URL? {
    let intent = entry.intent
    guard let stage = intent.stage, let stageIdentity = intent.stageIdentity,
      let parentIdentity = intent.targetParent,
      UUID(uuidString: entry.id) != nil, stage.lastPathComponent == ".navigator-" + entry.id,
      Self.parent(of: stage).path == Self.parent(of: intent.target).path,
      Self.recoveryStatus(stage, stageIdentity, parentIdentity) == .confirmed,
      (try? FileManager.default.contentsOfDirectory(atPath: stage.path).isEmpty) == true,
      Self.recoveryStatus(stage, stageIdentity, parentIdentity) == .confirmed
    else { return nil }
    return stage
  }

  private static func recoveryStatus(
    _ url: URL, _ expected: ObjectIdentity?, _ expectedParent: ObjectIdentity?
  ) -> RecoveryPoint.Status {
    do {
      guard url.isFileURL, url.path.hasPrefix("/"), !url.path.utf8.contains(0) else {
        return .unavailable
      }
      let parent = try DirectoryReader.verifyReadAccess(parent(of: url))
      if let expectedParent, !parent.sameObject(as: expectedParent) { return .changed }
    } catch { return .unavailable }
    do {
      let current = try ObjectIdentity.read(url)
      guard let expected else { return .unverified }
      return current.sameObject(as: expected) ? .confirmed : .changed
    } catch {
      let failure = error as NSError
      return failure.domain == NSPOSIXErrorDomain && failure.code == Int(ENOENT)
        ? .missing : .unavailable
    }
  }

  func discardCleanStage(_ scratch: URL, parent: ObjectIdentity, id: String) {
    if (try? ObjectIdentity.read(Self.parent(of: scratch)).sameObject(as: parent)) == true,
      (try? requireVacant(scratch)) != nil
    {
      forgetJournal(id)
    }
  }
}
