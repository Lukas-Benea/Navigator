import AppKit

#if SWIFT_PACKAGE
  import NavigatorCore
#endif

@MainActor final class FileClipboard {
  static let shared = FileClipboard(board: .general)
  private let board: NSPasteboard
  private var cut: PendingCut?
  init(board: NSPasteboard) { self.board = board }

  @discardableResult func write(_ files: [URL], cut: Bool) -> Bool {
    guard !files.isEmpty, files.allSatisfy(\.isFileURL) else { return false }
    var originals: [String: ObjectIdentity] = [:]
    if cut {
      for file in files {
        guard let identity = try? ObjectIdentity.read(file) else { return false }
        originals[file.standardizedFileURL.path] = identity
      }
    }
    board.clearContents()
    let written = board.writeObjects(files as [NSURL])
    self.cut = written && cut ? PendingCut(generation: board.changeCount, sources: originals) : nil
    return written
  }

  func request(forceMove: Bool = false) -> (
    files: [URL], action: FileAction, expectedSources: [String: ObjectIdentity], generation: Int?
  ) {
    let generation = board.changeCount
    let files =
      board.readObjects(
        forClasses: [NSURL.self],
        options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    guard generation == board.changeCount else { return ([], .copy, [:], nil) }
    guard let cut, cut.generation == generation else {
      return (files, forceMove ? .move : .copy, [:], nil)
    }
    return (cut.unfinished(in: files), .move, cut.sources, generation)
  }

  func completedMove(_ files: [URL], generation: Int) {
    guard board.changeCount == generation, cut?.generation == generation else { return }
    cut?.finish(files)
  }
}

struct PendingCut {
  let generation: Int
  let sources: [String: ObjectIdentity]
  private var completed: Set<String> = []

  init(generation: Int, sources: [String: ObjectIdentity]) {
    self.generation = generation
    self.sources = sources
  }

  func unfinished(in urls: [URL]) -> [URL] {
    guard urls.allSatisfy({ sources[$0.standardizedFileURL.path] != nil }) else { return [] }
    return urls.filter { !completed.contains($0.standardizedFileURL.path) }
  }

  mutating func finish(_ urls: [URL]) {
    completed.formUnion(urls.map { $0.standardizedFileURL.path })
  }
}
