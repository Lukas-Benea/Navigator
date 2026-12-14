import Darwin
import Foundation

/// A published copy stays visible when the move cannot be completed.
public struct TransferIncomplete: LocalizedError, Sendable {
  public let source: URL
  public let target: URL
  private let reason: String

  init(source: URL, target: URL, cause: Error) {
    self.source = source
    self.target = target
    reason =
      cause is CancellationError ? "Der Auftrag wurde abgebrochen." : cause.localizedDescription
  }

  public var errorDescription: String? {
    "Kopie wurde veröffentlicht: \(target.path). Abschluss konnte nicht bestätigt werden. Ziel, Quelle und gegebenenfalls Papierkorb prüfen: \(source.path). \(reason)"
  }
}

extension FileEngine {
  /// The injected retention operation permits isolated tests without using the user's Trash.
  func transferAcrossVolumes(
    _ action: FileAction, source: URL, target: URL,
    progress: (@Sendable (Int64) -> Void)?,
    expectedSource: ObjectIdentity? = nil, expectedDestination: ObjectIdentity? = nil,
    expectedSourceParent: ObjectIdentity? = nil,
    expectedRevision: FileRevision? = nil,
    retainOriginal: ((URL) throws -> URL)? = nil
  ) throws -> Reversal? {
    let folder = target.deletingLastPathComponent()
    let sourceFolder = source.deletingLastPathComponent().resolvingSymlinksInPath()
    let sourceParent = try checkedIdentity(sourceFolder, expected: expectedSourceParent)
    let targetParent = try checkedIdentity(folder, expected: expectedDestination)
    let sourceIdentity = try checkedIdentity(source, expected: expectedSource)
    try requireVacant(target)

    let id = UUID().uuidString
    let scratch = folder.appendingPathComponent(".navigator-" + id, isDirectory: true)
    var intent = Intent(
      action: action == .move ? "Volumeübergreifend verschieben" : "Volumeübergreifend kopieren",
      source: source, target: target, stage: scratch, phase: "Kopie vorbereiten")
    intent.sourceParent = sourceParent
    intent.sourceIdentity = sourceIdentity
    intent.targetParent = targetParent
    defer { endJournal(id) }
    try beginJournal(&intent, id)
    var copyIdentity: ObjectIdentity?
    var preparedRevision: FileRevision?
    var published = false
    defer {
      if !published { discardCleanStage(scratch, parent: targetParent, id: id) }
    }

    let original = try TransferManifest.read(source)
    if let expectedRevision, try TransferManifest.revision(source) != expectedRevision {
      throw BrowserError.changed
    }
    try stage(
      in: folder, target: target, scratch: scratch, expectedParent: targetParent,
      owned: { identity in
        intent.stageIdentity = identity
        intent.phase = "Daten werden in den Zwischenordner geschrieben"
        try writeJournal(intent, id)
      }
    ) { payload in
      try checkedIdentity(sourceFolder, expected: sourceParent)
      try checkedIdentity(source, expected: sourceIdentity)
      try copyPayload(source, to: payload, progress: progress)
      let copy = try TransferManifest.read(payload)
      guard original.equivalent(to: copy) else { throw BrowserError.metadataMismatch }
      try original.revalidate(source)
      try checkedIdentity(sourceFolder, expected: sourceParent)
      try checkedIdentity(folder, expected: targetParent)
      copyIdentity = try ObjectIdentity.read(payload)
      preparedRevision = try? TransferManifest.revision(payload)
      try checkedIdentity(payload, expected: copyIdentity)
      try copy.revalidate(payload)
      intent.targetIdentity = copyIdentity
      intent.phase = "Kopie geprüft, Veröffentlichung ausstehend"
      try writeJournal(intent, id)
    }
    published = true
    do {
      guard let copyIdentity, try ObjectIdentity.read(target).sameObject(as: copyIdentity) else {
        throw BrowserError.changed
      }
      if action == .move {
        intent.phase = "Ziel veröffentlicht, Original noch am Ausgangsort oder im Papierkorb"
        try writeJournal(intent, id)
        let publishedCopy = try TransferManifest.read(target)
        guard original.equivalent(to: publishedCopy) else { throw BrowserError.metadataMismatch }
        try original.revalidate(source)
        try publishedCopy.revalidate(target)
        guard try ObjectIdentity.read(sourceFolder).sameObject(as: sourceParent),
          try ObjectIdentity.read(folder).sameObject(as: targetParent)
        else {
          throw BrowserError.changed
        }
        // The system Trash retains the original. A failed Trash operation never
        // falls back to permanent removal.
        try Task.checkCancellation()
        let originalRevision = try? TransferManifest.revision(source)
        try original.revalidate(source)
        try Task.checkCancellation()
        let trashed = try retainOriginal?(source) ?? trashOriginal(source, expected: sourceIdentity)
        let identity = try checkedIdentity(trashed, expected: sourceIdentity)
        intent.recovery = trashed
        intent.recoveryIdentity = identity
        intent.phase = "Original im Papierkorb"
        if let database {
          let record = receipt(
            from: trashed, to: source, identity: identity,
            sourceParent: try? ObjectIdentity.read(Self.parent(of: trashed)),
            destinationParent: sourceParent, before: originalRevision, trashUndo: true)
          intent.originalInTrash = record
          try writeJournal(intent, id)
          try database.put(record, bucket: "trash.v1", key: id)
        }
        discardCleanStage(scratch, parent: targetParent, id: id)
        return receipt(
          from: target, to: source, identity: copyIdentity, sourceParent: targetParent,
          destinationParent: sourceParent, before: preparedRevision, crossVolume: true)
      }
      intent.phase = "Ziel veröffentlicht"
      try? writeJournal(intent, id)
      discardCleanStage(scratch, parent: targetParent, id: id)
      return receipt(
        from: target, to: target, identity: copyIdentity, sourceParent: targetParent,
        destinationParent: targetParent, before: preparedRevision, trashRedo: true)
    } catch {
      if let unconfirmed = error as? OperationUnconfirmed, unconfirmed.target != source {
        intent.recovery = unconfirmed.target
        try? writeJournal(intent, id)
      }
      throw TransferIncomplete(source: source, target: target, cause: error)
    }
  }

  static func systemTrash(_ source: URL) throws -> URL? {
    var result: NSURL?
    try FileManager.default.trashItem(at: source, resultingItemURL: &result)
    return result as URL?
  }

  func trashOriginal(_ source: URL, expected: ObjectIdentity) throws -> URL {
    guard try ObjectIdentity.read(source).sameObject(as: expected) else {
      throw BrowserError.changed
    }
    try Task.checkCancellation()
    let result = try trash(source)
    guard let location = result,
      (try? ObjectIdentity.read(location).sameObject(as: expected)) == true,
      (try? ObjectIdentity.read(source).sameObject(as: expected)) != true
    else {
      throw OperationUnconfirmed(target: result ?? source)
    }
    return location
  }
}
