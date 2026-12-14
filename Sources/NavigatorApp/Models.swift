import OSLog
import SwiftUI

#if SWIFT_PACKAGE
  import NavigatorCore
#endif

struct Slot: Codable, Equatable {
  var x: Double?, y: Double?, size: Double?, tint: String?, icon: Data?
}
enum AccessDiagnostics {
  private static let log = Logger(subsystem: "local.navigator.dateimanager", category: "Dateizugriff")

  static func denied(_ issue: Error, during phase: String) {
    guard FileAccessMessage.denied(issue) else { return }
    let error = issue as NSError
    log.notice("Zugriff verweigert: Phase \(phase, privacy: .public), Fehlerdomäne \(error.domain, privacy: .public), Code \(error.code, privacy: .public)")
  }
}

enum Storage {
  static let profileOverride = ProcessInfo.processInfo.environment["NAVIGATOR_DATA_DIRECTORY"].map {
    URL(fileURLWithPath: $0, isDirectory: true)
  }
  static let database = StateDatabase(
    (profileOverride
      ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Navigator-Dateimanager")).appendingPathComponent(
        "Zustand-v1.sqlite3"))
}
@MainActor final class Settings: ObservableObject {
  static let shared = Settings()
  private let database: StateDatabase
  private var loadingProfile = true
  var initialWindowClaimed = false
  @Published var slots: [String: Slot] = [:] {
    didSet {
      guard !loadingProfile else { return }
      do {
        for (k, v) in slots where oldValue[k] != v {
          try database.put(v, bucket: "layout.v1", key: k)
        }
      } catch { persistenceError = error.localizedDescription }
    }
  }
  @Published var appearance = AppearancePreferences() {
    didSet {
      if !loadingProfile, appearance != oldValue { save(appearance, bucket: "settings.v1", key: "appearance") }
    }
  }
  @Published private(set) var boards: [String: FolderBoard] = [:]
  @Published var searchHistory = SearchLibrary() {
    didSet {
      if !loadingProfile, searchHistory != oldValue { save(searchHistory, bucket: "settings.v1", key: "search") }
    }
  }
  @Published private(set) var favoriteIcons: [String: String] = [:]
  @Published var persistenceError: String?
  @Published var favorites: [URL] = [] {
    didSet { if !loadingProfile, favorites != oldValue { schedule() } }
  }
  private let location: URL
  private var pending: Task<Void, Never>?
  private var favoritesDirty = false
  init(database: StateDatabase = Storage.database) {
    self.database = database
    defer { loadingProfile = false }
    location = database.url.deletingLastPathComponent().appendingPathComponent(
      "Favoriten-v1.json")
    do {
      let preferences = try database.values("settings.v1")
      if let data = preferences["appearance"] {
        do { appearance = try JSONDecoder().decode(AppearancePreferences.self, from: data) }
        catch { persistenceError = "Die gespeicherten Darstellungswerte konnten nicht vollständig gelesen werden." }
      }
      if let data = preferences["search"],
        let value = try? JSONDecoder().decode(SearchLibrary.self, from: data) { searchHistory = value }
      if let data = preferences["favoriteIcons"],
        let value = try? JSONDecoder().decode([String: String].self, from: data) { favoriteIcons = value }
      let savedBoards = try database.values("boards.v1")
      boards = savedBoards.compactMapValues {
        guard var board = try? JSONDecoder().decode(FolderBoard.self, from: $0) else { return nil }
        board.importPreviousLayout()
        return board
      }
      let saved = try database.values("layout.v1")
      slots = saved.compactMapValues {
        try? JSONDecoder().decode(Slot.self, from: $0)
      }
      if saved.count != slots.count || savedBoards.count != boards.count {
        persistenceError = "Einige gespeicherte Symboleinstellungen konnten nicht gelesen werden."
      }
    } catch { persistenceError = error.localizedDescription }
    if FileManager.default.fileExists(atPath: location.path) {
      do { favorites = try JSONDecoder().decode([URL].self, from: Data(contentsOf: location)) }
      catch { persistenceError = "Die Favoritendatei konnte nicht gelesen werden." }
    }
  }
  func legacyBoardPositions(folderKey: String) -> [String: BoardPoint] {
    var positions: [String: BoardPoint] = [:]
    for (key, slot) in slots where key.hasPrefix(folderKey) {
      guard let x = slot.x, let y = slot.y else { continue }
      let point = BoardPoint(CGPoint(x: x, y: y))
      if point.position != nil { positions[key] = point }
    }
    return positions
  }

  @discardableResult func saveBoard(_ board: FolderBoard, key: String) -> Bool {
    guard boards[key] != board else { return true }
    guard save(board, bucket: "boards.v1", key: key) else { return false }
    boards[key] = board
    return true
  }

  @discardableResult private func save<T: Encodable>(_ value: T, bucket: String, key: String) -> Bool {
    do {
      try database.put(value, bucket: bucket, key: key)
      return true
    } catch {
      persistenceError = error.localizedDescription
      return false
    }
  }

  func isFavorite(_ url: URL) -> Bool {
    favorites.contains { $0.standardizedFileURL.path == url.standardizedFileURL.path }
  }

  func toggleFavorite(_ url: URL, layoutKey: String? = nil) {
    let path = url.standardizedFileURL.path
    if isFavorite(url) {
      favorites.removeAll { $0.standardizedFileURL.path == path }
    } else {
      favorites.append(url.standardizedFileURL)
      if let layoutKey { rememberFavoriteIcon(url, key: layoutKey) }
    }
  }

  func rememberFavoriteIcon(_ url: URL, key: String) {
    guard isFavorite(url), favoriteIcons[url.standardizedFileURL.path] != key else { return }
    var icons = favoriteIcons
    icons[url.standardizedFileURL.path] = key
    if save(icons, bucket: "settings.v1", key: "favoriteIcons") { favoriteIcons = icons }
  }

  func moveFavorite(_ url: URL, by offset: Int) {
    guard let index = favorites.firstIndex(of: url), favorites.indices.contains(index + offset)
    else { return }
    favorites.swapAt(index, index + offset)
  }

  private func schedule() {
    favoritesDirty = true
    pending?.cancel()
    pending = Task {
      try? await Task.sleep(for: .milliseconds(250))
      if !Task.isCancelled { flush() }
    }
  }
  func flush() {
    guard favoritesDirty else { return }
    do {
      try FileManager.default.createDirectory(
        at: location.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(favorites).write(to: location, options: .atomic)
      favoritesDirty = false
    } catch { persistenceError = error.localizedDescription }
  }
}
@MainActor final class Listing: ObservableObject {
  @Published var entries: [Entry] = []
  @Published var error: String?
  @Published var loading = false
  @Published private(set) var revision = 0
  @Published private(set) var writable: Bool?
  @Published private(set) var boardKey: String?
  private var watcher: DirectoryWatch?, refresh: Task<Void, Never>?, pending: Task<Void, Never>?
  private var generation = UUID()
  var folder: URL?, hidden = false
  func load(_ url: URL, hidden: Bool, reset: Bool = true, phase: String = "Ordnerinhalt laden") {
    if reset || folder?.path != url.path || self.hidden != hidden {
      entries = []
      writable = nil
      self.folder = url
      self.hidden = hidden
      watcher = nil
      boardKey = nil
    }
    refresh?.cancel()
    let id = UUID()
    generation = id
    loading = true
    error = nil
    let worker = Task.detached(priority: .userInitiated) { [weak self] in
      let items = try DirectoryReader.read(url, hidden: hidden) { [weak self] batch in
        Task { @MainActor in
          if let self, self.generation == id, self.loading, self.entries.isEmpty {
            self.entries = batch
          }
        }
      }
      return (items, DirectoryReader.writable(url), try DirectoryReader.folderKey(url))
    }
    refresh = Task { [weak self] in
      let r = await withTaskCancellationHandler(
        operation: { await worker.result }, onCancel: { worker.cancel() })
      guard let self, id == generation, !Task.isCancelled else { return }
      loading = false
      switch r {
      case .success(let (all, canWrite, key)):
        if watcher == nil {
          watcher = DirectoryWatch(url) { [weak self] in Task { @MainActor in self?.changed(url) } }
        }
        boardKey = key
        entries = all
        writable = canWrite
        revision += 1
      case .failure(let e):
        AccessDiagnostics.denied(e, during: phase)
        entries = []
        writable = false
        boardKey = nil
        error = FileAccessMessage.describe(e, at: url)
      }
    }
  }
  func stop() {
    generation = UUID()
    refresh?.cancel()
    pending?.cancel()
    watcher = nil
    folder = nil
  }
  func changed(_ url: URL) {
    guard folder == url else { return }
    pending?.cancel()
    pending = Task {
      try? await Task.sleep(for: .milliseconds(150))
      if !Task.isCancelled, folder == url { load(url, hidden: hidden, reset: false) }
    }
  }
}
@MainActor final class Session: ObservableObject {
  struct RenameRequest: Sendable {
    let source: URL
    let name: String
    let sourceIdentity: ObjectIdentity
    let parentIdentity: ObjectIdentity
  }
  struct Batch {
    struct Step {
      let index: Int
      let reversal: Reversal
    }
    let id: UUID
    let title: String
    var steps: [Step]
    var blocked = false
    var menuTitle: String { "\(title) · \(steps.count) Objekte" }
  }
  struct HistoryDiscard {
    let redoing: Bool
    let id: UUID
    let count: Int
  }
  @Published var state: WindowState
  @Published var message: String?
  @Published var operation: String?
  @Published private(set) var undo: [Batch] = []
  @Published private(set) var redo: [Batch] = []
  @Published private(set) var needsRecovery = false
  @Published var showRecovery = false
  @Published var discardPrompt: HistoryDiscard?
  var worker: Task<Void, Never>?
  let engine: FileEngine
  var newTabAppearance = AppearancePreferences()
  init(database: StateDatabase = Storage.database, initial: URL? = nil) {
    self.engine = FileEngine(database: database)
    state = Self.initialState(initial)
  }
  init(engine: FileEngine, initial: URL) {
    self.engine = engine
    state = Self.initialState(initial)
  }
  private static func initialState(_ initial: URL?) -> WindowState {
    let args = CommandLine.arguments
    let requested = args.firstIndex(of: "--folder").flatMap {
      args.indices.contains($0 + 1) ? try? DirectoryReader.address(args[$0 + 1]) : nil
    }
    return WindowState(initial ?? requested ?? FileManager.default.homeDirectoryForCurrentUser)
  }
  func refreshRecovery() async {
    let engine = engine
    let pending = await Task.detached { try? engine.recoveryEntries() }.value
    needsRecovery = pending.map { !$0.entries.isEmpty || $0.unreadable > 0 } ?? true
  }
  func tab(_ p: Int) -> TabState { state.panes[p].tab }
  @discardableResult func navigate(_ url: URL, _ p: Int) -> Bool {
    if state.split { state.side = p }
    if url.path == tab(p).history.current.path { return true }
    var history = tab(p).history
    history.visit(url)
    return applyHistory(history, p)
  }
  func followHistory(_ p: Int, back: Bool) {
    if state.split { state.side = p }
    var history = tab(p).history
    if back { history.previous() } else { history.next() }
    if history.current.path != tab(p).history.current.path {
      applyHistory(history, p)
    }
  }
  @discardableResult private func applyHistory(_ history: History, _ p: Int) -> Bool {
    let url = history.current
    do {
      try DirectoryReader.verifyReadAccess(url)
      state.panes[p].tab.history = history
      state.panes[p].tab.selection = []
      state.panes[p].tab.anchor = nil
      return true
    } catch {
      AccessDiagnostics.denied(error, during: "Navigation")
      message = FileAccessMessage.describe(error, at: url)
      return false
    }
  }
  func newTab(_ url: URL, _ p: Int) {
    if state.split { state.side = p }
    var t = TabState(url)
    t.mode = newTabAppearance.initialMode
    t.zoom = newTabAppearance.iconSize
    state.panes[p].tabs.append(t)
    state.panes[p].active = t.id
  }
  func close(_ p: Int) {
    guard state.panes[p].tabs.count > 1 else { return }
    if state.split { state.side = p }
    let i = state.panes[p].index
    let t = state.panes[p].tabs.remove(at: i)
    state.panes[p].closed.append(t)
    state.panes[p].active = state.panes[p].tabs[min(i, state.panes[p].tabs.count - 1)].id
  }
  func reopen(_ p: Int) {
    if let t = state.panes[p].closed.popLast() {
      if state.split { state.side = p }
      state.panes[p].tabs.append(t)
      state.panes[p].active = t.id
    }
  }
  func toggleSplit() {
    state.split.toggle()
    if !state.split { state.side = 0 }
  }
  struct Conflict: Identifiable {
    let id = UUID()
    let source: URL
    let target: URL
    init(source: URL, target: URL) {
      self.source = source
      self.target = target
    }
  }
  enum ConflictChoice { case keep, skip, stop }
  @Published var conflict: Conflict?
  private var decision: CheckedContinuation<ConflictChoice, Never>?
  private var currentStep: UUID?
  func resolve(_ choice: ConflictChoice) {
    let pending = decision
    decision = nil
    conflict = nil
    pending?.resume(returning: choice)
  }
  func cancel() {
    worker?.cancel()
    if decision != nil { resolve(.stop) }
  }
  private func collision(_ e: Error) -> Bool {
    let n = e as NSError
    return (n.domain == NSPOSIXErrorDomain && n.code == Int(EEXIST))
      || (n.domain == NSCocoaErrorDomain && n.code == CocoaError.fileWriteFileExists.rawValue)
  }
  private typealias Identities = (
    source: ObjectIdentity, sourceParent: ObjectIdentity, destination: ObjectIdentity?
  )
  private struct QueuedItem: Sendable {
    let source: URL
    let destination: URL
    let name: String
    let identities: Result<Identities, Error>
  }
  @discardableResult func executeRenames(
    _ requests: [RenameRequest], completed: @escaping ([URL]) -> Void = { _ in }
  ) -> Bool {
    guard let first = requests.first else { return false }
    return execute(
      requests.map(\.source), .rename, first.source.deletingLastPathComponent(),
      renames: Dictionary(
        requests.map { ($0.source.path, $0) }, uniquingKeysWith: { first, _ in first }),
      didRename: completed)
  }
  @discardableResult func execute(
    _ urls: [URL], _ op: FileAction, _ target: URL, expectedTarget: ObjectIdentity? = nil,
    expectedSources: [String: ObjectIdentity] = [:], renames: [String: RenameRequest] = [:],
    didRename: @escaping ([URL]) -> Void = { _ in },
    didComplete: @escaping ([URL]) -> Void = { _ in }
  ) -> Bool {
    guard worker == nil, operation == nil else {
      message = "Ein Dateiauftrag läuft bereits."
      return false
    }
    guard !urls.isEmpty, urls.allSatisfy(\.isFileURL), target.isFileURL else { return false }
    var paths: Set<String> = []
    let urls = urls.filter { paths.insert($0.standardizedFileURL.path).inserted }
    let engine = self.engine
    worker = Task { [self] in
      operation = "Dateiauftrag wird vorbereitet …"
      let preparation = Task.detached {
        let commonTarget = Result {
          let identity = try ObjectIdentity.read(
            target.resolvingSymlinksInPath().standardizedFileURL)
          if let expectedTarget, !identity.sameObject(as: expectedTarget) {
            throw BrowserError.changed
          }
          return identity
        }
        var items: [QueuedItem] = []
        for url in urls {
          try Task.checkCancellation()
          let dir = op == .duplicate || op == .rename ? url.deletingLastPathComponent() : target
          let rename = renames[url.path]
          let ids = Result {
            let source = try ObjectIdentity.read(url)
            let sourceParent = try ObjectIdentity.read(
              url.deletingLastPathComponent().resolvingSymlinksInPath())
            if let expected = expectedSources[url.standardizedFileURL.path],
              !source.sameObject(as: expected)
            {
              throw BrowserError.changed
            }
            let destination: ObjectIdentity?
            switch op {
            case .trash: destination = nil
            case .duplicate, .rename:
              destination = sourceParent
              if op == .rename {
                guard let rename, source.sameObject(as: rename.sourceIdentity),
                  destination?.sameObject(as: rename.parentIdentity) == true
                else { throw BrowserError.changed }
              }
            case .copy, .move: destination = try commonTarget.get()
            }
            return (source: source, sourceParent: sourceParent, destination: destination)
          }
          let name =
            rename?.name
            ?? (op == .duplicate ? FileEngine.duplicateName(url) : url.lastPathComponent)
          items.append(QueuedItem(source: url, destination: dir, name: name, identities: ids))
        }
        return items
      }
      let items = await withTaskCancellationHandler(
        operation: { try? await preparation.value }, onCancel: { preparation.cancel() })
      var failures: [String] = []
      var count = 0
      var skipped = 0
      var stopped = false
      var reversals: [Batch.Step] = []
      var renamed: [URL] = []
      var successfulURLs: [URL] = []
      var journal: BatchJournal?
      var journalFailed = false
      do {
        journal = try await Task.detached {
          try engine.beginBatch(op.title + " · Mehrfachauftrag", paths: urls, folder: target)
        }.value
      } catch {
        failures.append("Auftrag konnte nicht protokolliert werden · " + error.localizedDescription)
        stopped = true
      }
      for (index, item) in (items ?? []).enumerated() {
        if Task.isCancelled || stopped { break }
        let u = item.source
        let dir = item.destination
        let ids: Identities
        do { ids = try item.identities.get() } catch {
          failures.append(u.lastPathComponent + " · " + error.localizedDescription)
          continue
        }
        let original = item.name
        if op == .rename && original == u.lastPathComponent {
          skipped += 1
          continue
        }
        var candidate = original
        var suffix = 2
        var keep = false
        while !Task.isCancelled {
          operation = "\(count) von \(urls.count) erledigt · \(u.lastPathComponent)"
          let nextName = candidate
          let completed = count
          let step = UUID()
          currentStep = step
          let job = Task.detached { [weak self] in
            try engine.run(
              op, source: u, destination: dir, newName: nextName,
              expectedSource: ids.source, expectedDestination: ids.destination,
              expectedSourceParent: ids.sourceParent
            ) {
              [weak self] bytes in
              Task { @MainActor in
                if self?.currentStep == step {
                  self?.operation =
                    "\(completed) von \(urls.count) erledigt · \(u.lastPathComponent) · \(ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)) im aktuellen Kopierschritt"
                }
              }
            }
          }
          let result = await withTaskCancellationHandler(
            operation: { await job.result }, onCancel: { job.cancel() })
          currentStep = nil
          switch result {
          case .success(let rec):
            count += 1
            successfulURLs.append(u)
            if let rec, rec.canAttempt { reversals.append(Batch.Step(index: index, reversal: rec)) }
            if op == .rename, let rec { renamed.append(rec.from) }
            do {
              try await checkpoint(journal, completed: count)
            } catch {
              failures.append(
                "Fortschritt konnte nicht protokolliert werden · " + error.localizedDescription)
              journalFailed = true
              stopped = true
            }
          case .failure(let e):
            if e is TransferIncomplete || e is OperationUnconfirmed {
              failures.append(e.localizedDescription)
              if Task.isCancelled { stopped = true }
              break
            }
            if Task.isCancelled {
              stopped = true
              break
            }
            if collision(e) && op != .trash {
              if !keep {
                let choice = await withCheckedContinuation {
                  decision = $0
                  conflict = Conflict(source: u, target: dir.appendingPathComponent(candidate))
                }
                switch choice {
                case .keep: keep = true
                case .skip: skipped += 1
                case .stop: stopped = true
                }
              }
              if keep {
                let ext = (original as NSString).pathExtension
                candidate =
                  (original as NSString).deletingPathExtension + " " + String(suffix)
                  + (ext.isEmpty ? "" : "." + ext)
                suffix += 1
                continue
              }
            } else if !(e is CancellationError) {
              failures.append(u.lastPathComponent + " · " + e.localizedDescription)
            }
          }
          break
        }
      }
      stopped = stopped || Task.isCancelled
      await finish(journal, leaveForRecovery: journalFailed)
      if count > 0 { redo = [] }
      if !reversals.isEmpty { undo.append(Batch(id: UUID(), title: op.title, steps: reversals)) }
      operation = nil
      worker = nil
      if op == .rename && !renamed.isEmpty { didRename(renamed) }
      didComplete(successfulURLs)
      message =
        "\(count) von \(urls.count) erledigt." + (skipped > 0 ? " \(skipped) übersprungen." : "")
        + (stopped ? " Vorgang abgebrochen." : "")
        + (count > reversals.count
          ? " Rückgängig für \(reversals.count) von \(count) abgeschlossenen Schritten verfügbar."
          : "")
        + Self.failureSummary(failures)
      await refreshRecovery()
    }
    return true
  }
  static func failureSummary(_ failures: [String]) -> String {
    guard !failures.isEmpty else { return "" }
    let sample = failures.prefix(8).joined(separator: "\n")
    let extra = failures.count > 8 ? "\nWeitere betroffene Objekte: \(failures.count - 8)." : ""
    return "\n" + sample + extra
  }

  private func checkpoint(_ journal: BatchJournal?, completed: Int) async throws {
    guard let journal else { return }
    let engine = engine
    try await Task.detached { try engine.checkpointBatch(journal, completed: completed) }.value
  }

  private func finish(_ journal: BatchJournal?, leaveForRecovery: Bool) async {
    guard let journal else { return }
    let engine = engine
    await Task.detached { engine.finishBatch(journal, leaveForRecovery: leaveForRecovery) }.value
  }

  func invalidateRedo() { redo = [] }

  func restoreTrashed(_ record: Reversal) async throws {
    guard worker == nil, operation == nil else { throw BrowserError.busy }
    operation = "Objekt wird aus dem Papierkorb zurückgelegt …"
    defer { operation = nil }
    let engine = engine
    _ = try await Task.detached { try engine.reverse(record) }.value
    for index in undo.indices {
      undo[index].steps.removeAll {
        $0.reversal.from == record.from && $0.reversal.identity.sameObject(as: record.identity)
      }
    }
    undo.removeAll(where: { $0.steps.isEmpty })
    redo = []
  }

  func reverse(redoing: Bool) {
    guard worker == nil, operation == nil, let batch = redoing ? redo.last : undo.last else {
      return
    }
    let engine = engine
    let title = redoing ? "Wiederholen" : "Rückgängig"
    operation = title + " · " + batch.title
    worker = Task {
      let steps = batch.steps.sorted { redoing ? $0.index < $1.index : $0.index > $1.index }
      var completed = Set<Int>()
      var inverses: [Batch.Step] = []
      var failures: [String] = []
      var journal: BatchJournal?
      var journalFailed = false
      var stop = false
      if let first = steps.first {
        do {
          journal = try await Task.detached {
            try engine.beginBatch(
              title + " · " + batch.title,
              paths: steps.map { $0.reversal.from },
              folder: first.reversal.to.deletingLastPathComponent())
          }.value
        } catch {
          failures.append(
            "Auftrag konnte nicht protokolliert werden · " + error.localizedDescription)
          stop = true
        }
      }
      for step in steps {
        if Task.isCancelled || stop { break }
        let record = step.reversal
        operation =
          "\(title) · \(completed.count) von \(steps.count) · \(record.from.lastPathComponent)"
        let job = Task.detached { try engine.reverse(record) }
        let result = await withTaskCancellationHandler(
          operation: { await job.result }, onCancel: { job.cancel() })
        switch result {
        case .success(let next):
          completed.insert(step.index)
          if next.canAttempt { inverses.append(Batch.Step(index: step.index, reversal: next)) }
          do {
            try await checkpoint(journal, completed: completed.count)
          } catch {
            failures.append(
              "Fortschritt konnte nicht protokolliert werden · " + error.localizedDescription)
            journalFailed = true
            stop = true
          }
        case .failure(let error):
          if !(error is CancellationError) {
            failures.append(record.from.path + " · " + error.localizedDescription)
          }
        }
      }
      await finish(journal, leaveForRecovery: journalFailed)
      let remaining = batch.steps.filter { !completed.contains($0.index) }
      var sourceStack = redoing ? redo : undo
      var oppositeStack = redoing ? undo : redo
      sourceStack.removeLast()
      if !remaining.isEmpty {
        sourceStack.append(Batch(id: batch.id, title: batch.title, steps: remaining, blocked: true))
      }
      if !inverses.isEmpty {
        if let index = oppositeStack.indices.last, oppositeStack[index].id == batch.id {
          oppositeStack[index].steps.append(contentsOf: inverses)
        } else {
          oppositeStack.append(Batch(id: batch.id, title: batch.title, steps: inverses))
        }
      }
      if redoing {
        redo = sourceStack
        undo = oppositeStack
      } else {
        undo = sourceStack
        redo = oppositeStack
      }
      operation = nil
      worker = nil
      message =
        "\(title) · \(completed.count) von \(steps.count) Schritten ausgeführt."
        + (Task.isCancelled ? " Vorgang abgebrochen." : "")
        + (remaining.isEmpty ? "" : " Offene Schritte bleiben im Verlauf.")
        + (inverses.count < completed.count
          ? " Für einige Schritte ließ sich die Gegenaktion nicht sichern." : "")
        + Self.failureSummary(failures)
      await refreshRecovery()
    }
  }

  func discardBlockedBatch(redoing: Bool, id: UUID) {
    guard worker == nil, operation == nil else { return }
    if redoing {
      if redo.last?.id == id && redo.last?.blocked == true { redo.removeLast() }
    } else {
      if undo.last?.id == id && undo.last?.blocked == true { undo.removeLast() }
    }
  }
}
