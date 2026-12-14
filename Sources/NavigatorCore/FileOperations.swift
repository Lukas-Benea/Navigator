import Darwin
import Foundation

public struct ObjectIdentity: Codable, Equatable, Sendable {
  public let device: Int32
  public let inode: UInt64
  public let born: Int, nanos: Int
  public let multipleLinks: Bool
  public var token: String { "\(inode)-\(born)-\(nanos)" }
  public func sameObject(as other: Self) -> Bool {
    device == other.device && inode == other.inode && born == other.born && nanos == other.nanos
  }
  public static func read(_ url: URL) throws -> Self {
    guard url.isFileURL, url.path.hasPrefix("/"), !url.path.utf8.contains(0) else {
      throw BrowserError.invalidAddress
    }
    var s = stat()
    guard lstat(url.path, &s) == 0 else { throw posix(url) }
    return captured(s)
  }
  static func captured(_ s: stat) -> Self {
    Self(
      device: s.st_dev, inode: s.st_ino, born: s.st_birthtimespec.tv_sec,
      nanos: s.st_birthtimespec.tv_nsec, multipleLinks: s.st_nlink > 1)
  }
}
func posix(_ url: URL) -> NSError {
  let code = errno
  return NSError(
    domain: NSPOSIXErrorDomain, code: Int(code),
    userInfo: [
      NSFilePathErrorKey: url.path,
      NSLocalizedDescriptionKey: "\(url.lastPathComponent): \(String(cString: strerror(code)))",
    ])
}
public enum FileAction: Sendable {
  case copy, move, duplicate, trash, rename

  public var title: String {
    switch self {
    case .copy: "Kopieren"
    case .move: "Verschieben"
    case .duplicate: "Duplizieren"
    case .trash: "Papierkorb"
    case .rename: "Umbenennen"
    }
  }
}
public struct FileRevision: Codable, Equatable, Sendable {
  let identity: ObjectIdentity
  let digest: Data
  let changed: Int
  let changedNanos: Int
}
public struct Reversal: Codable, Sendable {
  public let from: URL, to: URL
  public let identity: ObjectIdentity
  public var trashUndo: Bool? = nil
  public var trashRedo: Bool? = nil
  public var crossVolume: Bool? = nil
  public var destinationIdentity: ObjectIdentity? = nil
  var fromParent: ObjectIdentity? = nil
  var requiresUnchanged: Bool? = nil
  var revision: FileRevision? = nil
  public var canAttempt: Bool { requiresUnchanged != true || revision != nil }
}
public struct OperationUnconfirmed: LocalizedError, Sendable {
  let target: URL

  public var errorDescription: String? {
    "Dateivorgang ausgeführt, Ergebnis konnte nicht bestätigt werden. Bitte Pfad prüfen: \(target.path)"
  }
}
private final class CopyObserver {
  let update: @Sendable (Int64) -> Void
  var last = ContinuousClock.Instant.now - .seconds(1)
  init(_ update: @escaping @Sendable (Int64) -> Void) { self.update = update }
  func notify(_ state: copyfile_state_t?) {
    let clock = ContinuousClock()
    guard let state, last.duration(to: clock.now) >= .milliseconds(120) else { return }
    var bytes: Int64 = 0
    if copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &bytes) == 0, bytes > 0 {
      last = clock.now
      update(bytes)
    }
  }
}
public struct FileEngine: Sendable {
  public let database: StateDatabase?
  let trash: @Sendable (URL) throws -> URL?
  public init(database: StateDatabase? = nil) {
    self.init(database: database, trash: Self.systemTrash)
  }
  init(database: StateDatabase?, trash: @escaping @Sendable (URL) throws -> URL?) {
    self.database = database
    self.trash = trash
  }
  public struct Intent: Codable, Sendable {
    public let action: String, source: URL?, target: URL
    public var stage: URL? = nil
    public var phase: String? = nil
    public var recovery: URL? = nil
    var created: Date? = nil
    var process: Int32? = nil
    var sourceIdentity: ObjectIdentity? = nil
    var sourceParent: ObjectIdentity? = nil
    var targetIdentity: ObjectIdentity? = nil
    var targetParent: ObjectIdentity? = nil
    var stageIdentity: ObjectIdentity? = nil
    var recoveryIdentity: ObjectIdentity? = nil
    var originalInTrash: Reversal? = nil
    var batchSize: Int? = nil
  }
  private func recorded<T>(
    _ action: String, _ source: URL?, _ target: URL,
    expectedSource: ObjectIdentity? = nil, expectedSourceParent: ObjectIdentity? = nil,
    expectedParent: ObjectIdentity? = nil,
    _ perform: (_ checkpointTrash: (Reversal) throws -> Void) throws -> T
  ) throws -> T {
    let key = UUID().uuidString
    var intent = Intent(action: action, source: source, target: target)
    intent.sourceIdentity = expectedSource ?? source.flatMap { try? ObjectIdentity.read($0) }
    intent.sourceParent =
      expectedSourceParent
      ?? source.flatMap { try? ObjectIdentity.read(Self.parent(of: $0)) }
    intent.targetParent = expectedParent ?? (try? ObjectIdentity.read(Self.parent(of: target)))
    if expectedSource != nil && source != target { intent.targetIdentity = expectedSource }
    intent.phase = "Auftrag begonnen"
    defer { endJournal(key) }
    try beginJournal(&intent, key)
    do {
      let result = try perform { receipt in
        intent.recovery = receipt.from
        intent.recoveryIdentity = receipt.identity
        intent.originalInTrash = receipt
        intent.phase = "Original im Papierkorb bestätigt"
        try writeJournal(intent, key)
      }
      // If journal cleanup fails the filesystem result still stands. Reconciliation is read-only.
      forgetJournal(key)
      return result
    } catch {
      if let unconfirmed = error as? OperationUnconfirmed {
        intent.phase = unconfirmed.localizedDescription
        if unconfirmed.target != target { intent.recovery = unconfirmed.target }
        try? writeJournal(intent, key)
      } else {
        forgetJournal(key)
      }
      throw error
    }
  }
  public static func child(_ name: String, of dir: URL) throws -> URL {
    guard dir.isFileURL, !name.isEmpty, ![".", ".."].contains(name), !name.contains("/"),
      !name.utf8.contains(0)
    else { throw BrowserError.invalidName }
    return dir.appendingPathComponent(name)
  }
  func withDirectory<T>(
    _ folder: URL, expected: ObjectIdentity, _ work: (Int32) throws -> T
  ) throws -> T {
    let fd = open(folder.path, O_SEARCH | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw posix(folder) }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0 else { throw posix(folder) }
    guard ObjectIdentity.captured(info).sameObject(as: expected) else { throw BrowserError.changed }
    return try work(fd)
  }
  private func moveExclusive(
    _ src: URL, _ dst: URL, sourceParent: ObjectIdentity, targetParent: ObjectIdentity,
    sourceIdentity: ObjectIdentity
  ) throws {
    try withDirectory(Self.parent(of: src), expected: sourceParent) { from in
      try withDirectory(Self.parent(of: dst), expected: targetParent) { to in
        var info = stat()
        guard fstatat(from, src.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
          throw posix(src)
        }
        guard ObjectIdentity.captured(info).sameObject(as: sourceIdentity) else {
          throw BrowserError.changed
        }
        guard
          renameatx_np(
            from, src.lastPathComponent, to, dst.lastPathComponent, UInt32(RENAME_EXCL)
          ) == 0
        else {
          if errno == EXDEV { throw BrowserError.otherVolume }
          throw posix(dst)
        }
      }
    }
  }
  private func checkDestination(_ src: URL, _ dir: URL) throws {
    // Compare ancestors by identity so paths through symlinks and alternate casing are covered.
    guard src.isFileURL, dir.isFileURL else { throw BrowserError.invalidAddress }
    let identity = try ObjectIdentity.read(src)
    var parent = dir.resolvingSymlinksInPath().standardizedFileURL
    while true {
      if try ObjectIdentity.read(parent).sameObject(as: identity) {
        throw BrowserError.recursiveDestination
      }
      if parent.path == "/" { break }
      parent.deleteLastPathComponent()
    }
  }
  public func create(
    in dir: URL, name: String, data: Data?, expectedDestination: ObjectIdentity? = nil
  ) throws -> URL {
    let url = try Self.child(name, of: dir)
    let folder = dir.resolvingSymlinksInPath().standardizedFileURL
    let parent = try checkedIdentity(folder, expected: expectedDestination)
    let target = try Self.child(name, of: folder)
    if let data {
      _ = try stagedCopy("Erstellen", source: nil, target: target, parent: parent) { payload in
        try data.write(to: payload, options: .withoutOverwriting)
      }
      return url
    }
    return try recorded("Ordner erstellen", nil, target, expectedParent: parent) { _ in
      try withDirectory(folder, expected: parent) { fd in
        if mkdirat(fd, name, 0o777) != 0 { throw posix(target) }
      }
      return url
    }
  }
  func stage(
    in dir: URL, target: URL, scratch: URL? = nil, expectedParent: ObjectIdentity? = nil,
    owned: (ObjectIdentity) throws -> Void = { _ in },
    fill: (URL) throws -> Void
  ) throws {
    let scratch =
      scratch ?? dir.appendingPathComponent(".navigator-" + UUID().uuidString, isDirectory: true)
    let parent = try checkedIdentity(dir, expected: expectedParent)
    guard Self.parent(of: scratch).path == dir.resolvingSymlinksInPath().standardizedFileURL.path
    else { throw BrowserError.invalidAddress }
    let owner = try withDirectory(dir.resolvingSymlinksInPath(), expected: parent) { fd in
      guard mkdirat(fd, scratch.lastPathComponent, 0o700) == 0 else { throw posix(scratch) }
      var info = stat()
      guard fstatat(fd, scratch.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
        throw posix(scratch)
      }
      return ObjectIdentity.captured(info)
    }
    let temp = scratch.appendingPathComponent("Inhalt")
    var published = false
    defer {
      // Only remove our staged payload. Unrelated entries are never recursively removed.
      if (try? ObjectIdentity.read(scratch).sameObject(as: owner)) == true {
        if !published { try? FileManager.default.removeItem(at: temp) }
        _ = rmdir(scratch.path)
      }
    }
    try owned(owner)
    try checkedIdentity(dir, expected: parent)
    try checkedIdentity(scratch, expected: owner)
    try fill(temp)
    try Task.checkCancellation()
    _ = try checkedIdentity(dir, expected: parent)
    _ = try checkedIdentity(scratch, expected: owner)
    let payload = try ObjectIdentity.read(temp)
    try moveExclusive(
      temp, target, sourceParent: owner, targetParent: parent, sourceIdentity: payload)
    published = true
  }
  private func stagedCopy(
    _ action: String, source: URL?, target: URL, parent: ObjectIdentity,
    sourceIdentity: ObjectIdentity? = nil, sourceParent: ObjectIdentity? = nil,
    fill: (URL) throws -> Void
  ) throws -> Reversal {
    let folder = Self.parent(of: target)
    try requireVacant(target)
    let id = UUID().uuidString
    let scratch = folder.appendingPathComponent(".navigator-" + id, isDirectory: true)
    var intent = Intent(action: action, source: source, target: target, stage: scratch)
    intent.sourceIdentity = sourceIdentity
    intent.sourceParent = sourceParent
    intent.targetParent = parent
    intent.phase = "Zwischenordner wird vorbereitet"
    defer { endJournal(id) }
    try beginJournal(&intent, id)
    var before: FileRevision?
    var payloadIdentity: ObjectIdentity?
    do {
      try stage(
        in: folder, target: target, scratch: scratch, expectedParent: parent,
        owned: { identity in
          intent.stageIdentity = identity
          intent.phase = "Daten werden in den Zwischenordner geschrieben"
          try writeJournal(intent, id)
        }
      ) { payload in
        try fill(payload)
        let identity = try ObjectIdentity.read(payload)
        payloadIdentity = identity
        before = try? TransferManifest.revision(payload)
        try checkedIdentity(payload, expected: identity)
        intent.targetIdentity = identity
        intent.phase = "Zwischenstand fertig · Veröffentlichung ausstehend"
        try writeJournal(intent, id)
      }
    } catch {
      discardCleanStage(scratch, parent: parent, id: id)
      throw error
    }
    guard let payloadIdentity, (try? checkedIdentity(target, expected: payloadIdentity)) != nil
    else {
      throw OperationUnconfirmed(target: target)
    }
    let reversal = receipt(
      from: target, to: target, identity: payloadIdentity, sourceParent: parent,
      destinationParent: parent, before: before, trashRedo: true)
    intent.phase = "Ziel veröffentlicht"
    try? writeJournal(intent, id)
    discardCleanStage(scratch, parent: parent, id: id)
    return reversal
  }
  public func changeTag(
    _ name: String, on source: URL, adding: Bool, expectedSource: ObjectIdentity? = nil
  ) throws {
    try recorded("Tags bearbeiten", source, source) { _ in
      let identity = try checkedIdentity(source, expected: expectedSource)
      let original = try FinderTags.names(for: source)
      let tags = try FinderTags.edited(original, tag: name, adding: adding)
      guard tags != original else { return }
      var changes = URLResourceValues()
      changes.tagNames = tags
      var url = source
      try checkedIdentity(source, expected: identity)
      try url.setResourceValues(changes)
      guard let saved = try? FinderTags.names(for: source), Set(saved) == Set(tags),
        (try? ObjectIdentity.read(source).sameObject(as: identity)) == true
      else { throw OperationUnconfirmed(target: source) }
    }
  }

  public func createDocument(
    in folder: URL, name: String, template: DocumentTemplates,
    expectedDestination: ObjectIdentity? = nil
  ) throws -> URL {
    try create(
      in: folder, name: template.outputName(for: name), data: template.data(),
      expectedDestination: expectedDestination)
  }

  public func rename(
    _ src: URL, to name: String, expectedSource: ObjectIdentity? = nil,
    expectedDestination: ObjectIdentity? = nil
  ) throws -> Reversal {
    let dst = try Self.child(name, of: src.deletingLastPathComponent())
    let identity = try checkedIdentity(src, expected: expectedSource)
    return try recorded(
      "Umbenennen", src, dst, expectedSource: identity, expectedParent: expectedDestination
    ) { _ in
      try relocate(
        src, dst, expectedSource: identity, expectedDestination: expectedDestination)
    }
  }
  @discardableResult
  func checkedIdentity(_ url: URL, expected: ObjectIdentity?) throws -> ObjectIdentity {
    let current = try ObjectIdentity.read(url)
    if let expected, !current.sameObject(as: expected) { throw BrowserError.changed }
    return current
  }
  static func parent(of url: URL) -> URL {
    url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
  }
  func receipt(
    from: URL, to: URL, identity: ObjectIdentity, sourceParent: ObjectIdentity?,
    destinationParent: ObjectIdentity?, before: FileRevision?, trashUndo: Bool? = nil,
    trashRedo: Bool? = nil, crossVolume: Bool? = nil
  ) -> Reversal {
    var confirmed: FileRevision?
    if let before, let current = try? TransferManifest.revision(from),
      current.identity.sameObject(as: identity), before.digest == current.digest
    {
      confirmed = current
    }
    return Reversal(
      from: from, to: to, identity: identity, trashUndo: trashUndo, trashRedo: trashRedo,
      crossVolume: crossVolume, destinationIdentity: destinationParent, fromParent: sourceParent,
      requiresUnchanged: true, revision: confirmed)
  }

  private func relocate(
    _ src: URL, _ dst: URL, expectedSource: ObjectIdentity? = nil,
    expectedDestination: ObjectIdentity? = nil, expectedSourceParent: ObjectIdentity? = nil,
    expectedRevision: FileRevision? = nil
  ) throws -> Reversal {
    let originalParent = try checkedIdentity(Self.parent(of: src), expected: expectedSourceParent)
    let identity = try checkedIdentity(src, expected: expectedSource)
    let before = try revisionBeforeMutation(src, expected: expectedRevision)
    let targetParent = try checkedIdentity(Self.parent(of: dst), expected: expectedDestination)
    try checkedIdentity(Self.parent(of: src), expected: originalParent)
    try checkedIdentity(src, expected: identity)
    try Task.checkCancellation()
    try moveExclusive(
      src, dst, sourceParent: originalParent, targetParent: targetParent, sourceIdentity: identity)
    guard (try? ObjectIdentity.read(dst).sameObject(as: identity)) == true else {
      throw OperationUnconfirmed(target: dst)
    }
    return receipt(
      from: dst, to: src, identity: identity, sourceParent: targetParent,
      destinationParent: originalParent, before: before)
  }
  private func revisionBeforeMutation(_ url: URL, expected: FileRevision?) throws -> FileRevision? {
    if let expected {
      let current = try TransferManifest.revision(url)
      guard current == expected else { throw BrowserError.changed }
      return current
    }
    return try? TransferManifest.revision(url)
  }
  public func reverse(_ record: Reversal) throws -> Reversal {
    guard record.canAttempt else { throw BrowserError.unverifiable }
    _ = try checkedIdentity(record.from, expected: record.identity)
    if let parent = record.fromParent {
      try checkedIdentity(Self.parent(of: record.from), expected: parent)
    }
    let parent = record.to.deletingLastPathComponent()
    if let expected = record.destinationIdentity {
      _ = try checkedIdentity(parent.resolvingSymlinksInPath(), expected: expected)
    }
    if record.crossVolume == true {
      guard
        let result = try run(
          .move, source: record.from,
          destination: parent, newName: record.to.lastPathComponent,
          expectedSource: record.identity, expectedDestination: record.destinationIdentity,
          expectedSourceParent: record.fromParent, expectedRevision: record.revision)
      else { throw BrowserError.missing }
      return result
    }
    if record.trashRedo == true {
      guard
        let result = try run(
          .trash, source: record.from, destination: record.from.deletingLastPathComponent(),
          expectedSource: record.identity, expectedDestination: record.fromParent,
          expectedRevision: record.revision)
      else { throw BrowserError.missing }
      return result
    }
    try checkDestination(record.from, parent)
    return try recorded(
      "Rückgängig/Wiederholen", record.from, record.to, expectedSource: record.identity,
      expectedSourceParent: record.fromParent, expectedParent: record.destinationIdentity
    ) { _ in
      var next = try relocate(
        record.from, record.to, expectedSource: record.identity,
        expectedDestination: record.destinationIdentity, expectedSourceParent: record.fromParent,
        expectedRevision: record.revision)
      next.trashRedo = record.trashUndo
      return next
    }
  }
  public func run(
    _ op: FileAction, source src: URL, destination dir: URL, newName: String? = nil,
    expectedSource: ObjectIdentity? = nil, expectedDestination: ObjectIdentity? = nil,
    expectedSourceParent: ObjectIdentity? = nil, expectedRevision: FileRevision? = nil,
    progress: (@Sendable (Int64) -> Void)? = nil
  ) throws -> Reversal? {
    try Task.checkCancellation()
    guard src.isFileURL, dir.isFileURL else { throw BrowserError.invalidAddress }
    if op == .rename {
      guard let newName else { throw BrowserError.invalidName }
      return try rename(
        src, to: newName, expectedSource: expectedSource,
        expectedDestination: expectedDestination ?? expectedSourceParent)
    }
    if op == .trash {
      return try recorded(
        "Papierkorb", src, src, expectedSource: expectedSource,
        expectedSourceParent: expectedSourceParent ?? expectedDestination
      ) { checkpoint in
        let parent = try checkedIdentity(
          Self.parent(of: src), expected: expectedSourceParent ?? expectedDestination)
        let identity = try checkedIdentity(src, expected: expectedSource)
        let before = try revisionBeforeMutation(src, expected: expectedRevision)
        try checkedIdentity(Self.parent(of: src), expected: parent)
        let location = try trashOriginal(src, expected: identity)
        let reversal = receipt(
          from: location, to: src, identity: identity,
          sourceParent: try? ObjectIdentity.read(Self.parent(of: location)),
          destinationParent: parent, before: before, trashUndo: true)
        do {
          try checkpoint(reversal)
          try database?.put(reversal, bucket: "trash.v1", key: UUID().uuidString)
        } catch {
          throw OperationUnconfirmed(target: location)
        }
        return reversal
      }
    }
    let folder = (op == .duplicate ? src.deletingLastPathComponent() : dir)
      .resolvingSymlinksInPath().standardizedFileURL
    let source = try checkedIdentity(src, expected: expectedSource)
    let sourceParent = try checkedIdentity(Self.parent(of: src), expected: expectedSourceParent)
    let destination = try checkedIdentity(folder, expected: expectedDestination)
    try checkDestination(src, folder)
    let dst = try Self.child(
      newName ?? (op == .duplicate ? Self.duplicateName(src) : src.lastPathComponent), of: folder)
    if source.device != destination.device {
      return try transferAcrossVolumes(
        op, source: src, target: dst, progress: progress, expectedSource: source,
        expectedDestination: destination, expectedSourceParent: sourceParent,
        expectedRevision: expectedRevision)
    }
    if op == .move {
      return try recorded(
        "Verschieben", src, dst, expectedSource: source, expectedSourceParent: sourceParent,
        expectedParent: destination
      ) { _ in
        try relocate(
          src, dst, expectedSource: source, expectedDestination: destination,
          expectedSourceParent: sourceParent, expectedRevision: expectedRevision)
      }
    }
    return try stagedCopy(
      op == .duplicate ? "Duplizieren" : "Kopieren", source: src, target: dst, parent: destination,
      sourceIdentity: source, sourceParent: sourceParent
    ) { temp in
      try checkedIdentity(Self.parent(of: src), expected: sourceParent)
      _ = try checkedIdentity(src, expected: source)
      try copyPayload(src, to: temp, progress: progress)
      try checkedIdentity(Self.parent(of: src), expected: sourceParent)
      _ = try checkedIdentity(src, expected: source)
    }
  }

  func requireVacant(_ target: URL) throws {
    var info = stat()
    if lstat(target.path, &info) == 0 {
      throw NSError(
        domain: NSPOSIXErrorDomain, code: Int(EEXIST), userInfo: [NSFilePathErrorKey: target.path])
    }
    if errno != ENOENT { throw posix(target) }
  }

  func copyPayload(_ src: URL, to temp: URL, progress: (@Sendable (Int64) -> Void)?) throws {
    guard let state = copyfile_state_alloc() else { throw posix(temp) }
    defer { copyfile_state_free(state) }
    let observer = progress.map(CopyObserver.init)
    let context = observer.map { Unmanaged.passRetained($0) }
    defer { context?.release() }
    if let context {
      guard
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), context.toOpaque()) == 0
      else { throw posix(temp) }
    }
    let callback: copyfile_callback_t = { what, stage, state, _, _, context in
      if what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS, let context {
        Unmanaged<CopyObserver>.fromOpaque(context).takeUnretainedValue().notify(state)
      }
      if stage == COPYFILE_ERR || what == COPYFILE_RECURSE_ERROR || Task.isCancelled {
        return COPYFILE_QUIT
      }
      return COPYFILE_CONTINUE
    }
    guard
      copyfile_state_set(
        state, UInt32(COPYFILE_STATE_STATUS_CB),
        unsafeBitCast(callback, to: UnsafeRawPointer.self)) == 0
    else { throw posix(temp) }
    let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW)
    guard copyfile(src.path, temp.path, state, flags) == 0 else {
      let failure = posix(src)
      try Task.checkCancellation()
      throw failure
    }
  }

  public static func duplicateName(_ src: URL) -> String {
    let ext = src.pathExtension
    return src.deletingPathExtension().lastPathComponent + " Kopie" + (ext.isEmpty ? "" : "." + ext)
  }
}
