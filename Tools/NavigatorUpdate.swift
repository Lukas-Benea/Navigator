import AppKit
import CryptoKit
import Darwin
import Foundation

struct ReleaseManifest: Codable, Equatable, Sendable {
  let version: String
  let build: Int
  let archive: String
  let sha256: String
  let cdHash: String

  func archiveURL(beside directory: URL) throws -> URL {
    guard !archive.isEmpty, !archive.contains("/"), archive.hasSuffix(".zip")
    else { throw UpdateFailure("Ungültiger Archivname im Manifest.") }
    return directory.appending(path: archive)
  }
}

struct BundleFingerprint: Equatable, Sendable {
  let version: String
  let build: Int
  let hash: String
  let team: String?
}

enum UpdateEligibility {
  static func check(_ candidate: BundleFingerprint, installed: BundleFingerprint?) throws {
    guard let installed else { return }
    guard installed.hash != candidate.hash else {
      throw UpdateFailure("Dieser Build ist bereits unter /Applications/Navigator.app vorhanden.")
    }
    guard candidate.build > installed.build else {
      throw UpdateFailure(
        "Der Kandidat ist kein neuerer Build. Für eine Vorversion verwende den Rückweg.")
    }
    if let signer = installed.team, candidate.team != signer {
      throw UpdateFailure(
        "Das Entwicklerteam des Updates stimmt nicht mit der installierten App überein.")
    }
  }
}

struct UpdateReceipt: Codable {
  let installedHash: String
  let backup: String
  let previous: ReleaseManifest?
}

private struct PendingSwap: Codable {
  let receipt: UpdateReceipt
  let staging: String
}

struct UpdateFailure: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

struct NavigatorUpdater {
  static let identifier = "local.navigator.dateimanager"
  static let appName = "Navigator.app"

  let applications: URL
  let home: URL
  let temporary: URL
  let checkProcesses: () throws -> Void
  let afterSwapCheck: () throws -> Void

  var target: URL { applications.appending(path: Self.appName, directoryHint: .isDirectory) }
  var backups: URL {
    home.appending(
      path: "Library/Application Support/Navigator-Updates", directoryHint: .isDirectory)
  }
  var rollbackReceipt: URL { backups.appending(path: "Letzter-Wechsel.json") }
  private var pendingReceipt: URL { backups.appending(path: "Offener-Wechsel.json") }
  private var fm: FileManager { .default }

  static func production() -> Self {
    let fm = FileManager.default
    return Self(
      applications: URL(fileURLWithPath: "/Applications", isDirectory: true),
      home: fm.homeDirectoryForCurrentUser, temporary: fm.temporaryDirectory,
      checkProcesses: {
        if Thread.isMainThread {
          try MainActor.assumeIsolated { try Self.requireClosed() }
        } else {
          try DispatchQueue.main.sync { try Self.requireClosed() }
        }
      },
      afterSwapCheck: {})
  }

  func installedBuild() throws -> BundleFingerprint? {
    try exists(target) ? Self.inspect(target) : nil
  }

  func offersRollback() -> Bool {
    if (try? exists(pendingReceipt)) == true { return true }
    guard let contents = try? Data(contentsOf: rollbackReceipt),
      let receipt = try? JSONDecoder().decode(UpdateReceipt.self, from: contents),
      UUID(uuidString: receipt.backup) != nil, let previous = receipt.previous,
      let file = try? previous.archiveURL(beside: backups.appending(path: receipt.backup))
    else { return false }
    return (try? exists(file)) == true
  }

  func check(_ manifest: ReleaseManifest, archive: URL) throws -> BundleFingerprint {
    let scratch = try privateDirectory(in: temporary)
    defer { try? fm.removeItem(at: scratch) }
    return try unpack(manifest, archive: archive, into: scratch)
  }

  @discardableResult
  func install(_ manifest: ReleaseManifest, archive: URL) throws -> URL {
    try withLock {
      try checkProcesses()
      try reconcile()
      return try change(manifest, archive: archive, rollback: nil)
    }
  }

  @discardableResult
  func rollback() throws -> URL {
    try withLock {
      try checkProcesses()
      try reconcile()
      guard try exists(rollbackReceipt) else {
        throw UpdateFailure("Für diese Installation gibt es keinen gespeicherten Rückweg.")
      }
      let receipt = try JSONDecoder().decode(
        UpdateReceipt.self, from: Data(contentsOf: rollbackReceipt))
      guard UUID(uuidString: receipt.backup) != nil, let previous = receipt.previous
      else { throw UpdateFailure("Der letzte Wechsel besitzt kein Vorversionsarchiv.") }
      let archive = try previous.archiveURL(beside: backups.appending(path: receipt.backup))
      return try change(previous, archive: archive, rollback: receipt)
    }
  }

  private func change(
    _ manifest: ReleaseManifest, archive: URL, rollback: UpdateReceipt?
  ) throws -> URL {
    try checkProcesses()
    let installed = try installedBuild()
    if let rollback {
      guard installed?.hash == rollback.installedHash else {
        throw UpdateFailure(
          "Die aktuelle App entspricht nicht dem zuletzt installierten Build. Der Rückweg wurde angehalten."
        )
      }
    }
    let verification = try check(manifest, archive: archive)
    if rollback == nil {
      try UpdateEligibility.check(verification, installed: installed)
    } else if installed?.hash == verification.hash {
      throw UpdateFailure("Dieser Build ist bereits unter \(target.path) vorhanden.")
    }
    let stage = try privateDirectory(in: applications)
    var ownsStage = true
    defer { if ownsStage { try? fm.removeItem(at: stage) } }
    let staged = stage.appending(path: Self.appName, directoryHint: .isDirectory)
    let prepared = try unpack(manifest, archive: archive, into: stage)
    guard prepared == verification else {
      throw UpdateFailure("Der vorbereitete Build hat sich geändert.")
    }

    try checkProcesses()
    let backupID = UUID().uuidString
    let backup = backups.appending(path: backupID, directoryHint: .isDirectory)
    try fm.createDirectory(
      at: backup, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    try backupProfile(to: backup)
    let previous = try installed.map { try archivePrevious($0, in: backup) }
    let receipt = UpdateReceipt(installedHash: prepared.hash, backup: backupID, previous: previous)

    try checkProcesses()
    let current = try exists(target) ? Self.inspect(target) : nil
    guard current == installed else {
      throw UpdateFailure("Die vorhandene App hat sich während der Vorbereitung geändert.")
    }
    let pending = PendingSwap(receipt: receipt, staging: stage.lastPathComponent)
    try JSONEncoder().encode(pending).write(to: pendingReceipt, options: .atomic)
    do {
      try move(staged, target, flags: installed == nil ? UInt32(RENAME_EXCL) : UInt32(RENAME_SWAP))
    } catch {
      try? fm.removeItem(at: pendingReceipt)
      throw error
    }
    do {
      try afterSwapCheck()
      guard try Self.inspect(target) == prepared else {
        throw UpdateFailure("Der installierte Build konnte nicht bestätigt werden.")
      }
      try JSONEncoder().encode(receipt).write(to: rollbackReceipt, options: .atomic)
    } catch {
      // Keep both objects when their identities or the atomic reversal cannot be confirmed.
      ownsStage = false
      let failure = error
      do {
        guard try Self.inspect(target) == prepared else { throw failure }
        if let installed {
          guard try Self.inspect(staged) == installed else { throw failure }
          try move(staged, target, flags: UInt32(RENAME_SWAP))
        } else {
          try move(target, staged, flags: UInt32(RENAME_EXCL))
        }
        if (try? fm.removeItem(at: stage)) != nil { try? fm.removeItem(at: pendingReceipt) }
      } catch {
        throw UpdateFailure(
          "Wechsel konnte nicht automatisch zurückgenommen werden. Prüfstand: \(stage.path). Sicherung: \(backup.path). \(failure.localizedDescription)"
        )
      }
      throw UpdateFailure(
        "Wechsel wurde zurückgenommen. Sicherung: \(backup.path). \(failure.localizedDescription)")
    }
    ownsStage = false
    if (try? fm.removeItem(at: stage)) != nil { try? fm.removeItem(at: pendingReceipt) }
    return backup
  }

  private func reconcile() throws {
    guard try exists(pendingReceipt) else { return }
    let pending = try JSONDecoder().decode(PendingSwap.self, from: Data(contentsOf: pendingReceipt))
    let receipt = pending.receipt
    guard UUID(uuidString: receipt.backup) != nil, pending.staging.hasPrefix(".Navigator-"),
      UUID(uuidString: String(pending.staging.dropFirst(".Navigator-".count))) != nil
    else { throw UpdateFailure("Die Aufzeichnung des offenen Wechsels ist beschädigt.") }
    let stage = applications.appending(path: pending.staging)
    let staged = stage.appending(path: Self.appName)
    let current = try exists(target) ? Self.inspect(target).hash : nil
    let expectedStage: String?
    if current == receipt.installedHash {
      if let previous = receipt.previous {
        let archive = try previous.archiveURL(beside: backups.appending(path: receipt.backup))
        _ = try check(previous, archive: archive)
      }
      expectedStage = receipt.previous?.cdHash
      try JSONEncoder().encode(receipt).write(to: rollbackReceipt, options: .atomic)
    } else if current == receipt.previous?.cdHash {
      expectedStage = receipt.installedHash
    } else {
      throw UpdateFailure("Offener Wechsel mit unbekanntem App-Stand. Bitte prüfen: \(stage.path)")
    }
    if try exists(stage) {
      var status = stat()
      guard lstat(stage.path, &status) == 0, status.st_mode & S_IFMT == S_IFDIR else {
        throw UpdateFailure("Der Zwischenordner wurde ersetzt: \(stage.path)")
      }
      let present = try exists(staged) ? Self.inspect(staged).hash : nil
      let entries = try fm.contentsOfDirectory(atPath: stage.path)
      guard present == expectedStage,
        Set(entries).isSubset(of: ["Release.zip", Self.appName])
      else { throw UpdateFailure("Der Zwischenstand wurde verändert: \(stage.path)") }
      try fm.removeItem(at: stage)
    }
    try fm.removeItem(at: pendingReceipt)
  }

  private func backupProfile(to directory: URL) throws {
    let paths = [
      ("Library/Application Support/Navigator-Dateimanager", "Navigator-Dateimanager"),
      (
        "Library/Preferences/local.navigator.dateimanager.plist",
        "local.navigator.dateimanager.plist"
      ),
      (
        "Library/Saved Application State/local.navigator.dateimanager.savedState",
        "Navigator.savedState"
      ),
    ]
    // Quit checks happen before and after the copy. No settings are written back.
    for (relative, name) in paths {
      let source = home.appending(path: relative)
      if try exists(source) {
        try Self.command("/usr/bin/ditto", [source.path, directory.appending(path: name).path])
      }
    }
  }

  private func archivePrevious(_ previous: BundleFingerprint, in directory: URL) throws
    -> ReleaseManifest
  {
    let archive = directory.appending(path: "Vorversion.zip")
    try Self.command(
      "/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", target.path, archive.path])
    let manifest = ReleaseManifest(
      version: previous.version, build: previous.build, archive: archive.lastPathComponent,
      sha256: try Self.sha256(archive), cdHash: previous.hash)
    guard try check(manifest, archive: archive) == previous else {
      throw UpdateFailure("Die Vorversion im Rückweg-Archiv ließ sich nicht bestätigen.")
    }
    try JSONEncoder().encode(manifest).write(
      to: directory.appending(path: "Vorversion.json"), options: .atomic)
    return manifest
  }

  private func unpack(_ manifest: ReleaseManifest, archive: URL, into directory: URL) throws
    -> BundleFingerprint
  {
    let stagedArchive = directory.appending(path: "Release.zip")
    try fm.copyItem(at: archive, to: stagedArchive)
    guard try Self.sha256(stagedArchive) == manifest.sha256 else {
      throw UpdateFailure(
        "Die Prüfsumme des Release-Archivs stimmt nicht mit dem Manifest überein.")
    }
    let names = try Self.command("/usr/bin/unzip", ["-Z1", stagedArchive.path]).split(
      separator: "\n")
    guard !names.isEmpty,
      names.allSatisfy({ name in
        let entries = name.split(separator: "/")
        return
          (name == "Navigator.app/" || name.hasPrefix("Navigator.app/")
          || name == "__MACOSX/" || name.hasPrefix("__MACOSX/Navigator.app/")
          || name == "__MACOSX/._Navigator.app")
          && !entries.contains("..") && !entries.contains(".") && !name.contains("\\")
      })
    else { throw UpdateFailure("Das Archiv enthält unerwartete Pfade.") }
    let attributes = try Self.command("/usr/bin/unzip", ["-Z", "-l", stagedArchive.path])
    guard
      !attributes.split(separator: "\n").contains(where: { line in
        let field = line.split(separator: " ").first ?? ""
        return field.count == 10 && field.hasPrefix("l")
      })
    else { throw UpdateFailure("Dieses Release-Format unterstützt keine symbolischen Links.") }
    try Self.command("/usr/bin/ditto", ["-x", "-k", stagedArchive.path, directory.path])
    let result = try Self.inspect(directory.appending(path: Self.appName))
    guard result.version == manifest.version, result.build == manifest.build,
      result.hash == manifest.cdHash
    else {
      throw UpdateFailure("Version oder Code-Identität stimmen nicht mit dem Manifest überein.")
    }
    return result
  }

  static func inspect(_ app: URL) throws -> BundleFingerprint {
    var info = stat()
    guard lstat(app.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
      throw UpdateFailure("Der erwartete App-Pfad enthält kein reguläres Bundle: \(app.path)")
    }
    let plist = try Data(contentsOf: app.appending(path: "Contents/Info.plist"))
    guard
      let values = try PropertyListSerialization.propertyList(from: plist, format: nil)
        as? [String: Any],
      values["CFBundleIdentifier"] as? String == identifier,
      values["CFBundlePackageType"] as? String == "APPL",
      values["CFBundleExecutable"] as? String == "Navigator",
      let version = values["CFBundleShortVersionString"] as? String,
      let buildString = values["CFBundleVersion"] as? String, let build = Int(buildString)
    else {
      throw UpdateFailure("Das Bundle entspricht nicht der regulären Navigator-App: \(app.path)")
    }
    try command("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
    let signature = try command("/usr/bin/codesign", ["-dv", "--verbose=4", app.path])
    func field(_ prefix: String) -> String? {
      signature.split(separator: "\n").first(where: { $0.hasPrefix(prefix) }).map {
        String($0.dropFirst(prefix.count))
      }
    }
    guard field("Identifier=") == identifier, let hash = field("CDHash=") else {
      throw UpdateFailure("Code-Identität von Navigator fehlt.")
    }
    let team = field("TeamIdentifier=").flatMap { $0 == "not set" ? nil : $0 }
    return BundleFingerprint(version: version, build: build, hash: hash, team: team)
  }

  @MainActor
  static func requireClosed() throws {
    if !NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty {
      throw UpdateFailure("Navigator läuft. Beende alle Navigator-Fenster mit ⌘Q.")
    }
    let processes = try command("/bin/ps", ["-ax", "-o", "comm="])
    if processes.split(separator: "\n").contains(where: {
      ($0.trimmingCharacters(in: .whitespaces) as NSString).lastPathComponent == "Navigator"
    }) {
      throw UpdateFailure("Ein Navigator-Prozess läuft. Beende auch gestartete Prüfkopien.")
    }
  }

  static func sha256(_ url: URL) throws -> String {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var digest = SHA256()
    while let bytes = try file.read(upToCount: 1 << 20), !bytes.isEmpty {
      digest.update(data: bytes)
    }
    return digest.finalize().map { String(format: "%02x", $0) }.joined()
  }

  @discardableResult
  static func command(_ path: String, _ arguments: [String]) throws -> String {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let text = String(decoding: data, as: UTF8.self)
    guard process.terminationStatus == 0 else {
      throw UpdateFailure(
        "\(URL(fileURLWithPath: path).lastPathComponent): \(text.trimmingCharacters(in: .whitespacesAndNewlines))"
      )
    }
    return text
  }

  private func exists(_ url: URL) throws -> Bool {
    var item = stat()
    if lstat(url.path, &item) == 0 { return true }
    if errno == ENOENT { return false }
    throw UpdateFailure("\(url.path): \(String(cString: strerror(errno)))")
  }

  private func privateDirectory(in parent: URL) throws -> URL {
    var existing = stat()
    guard lstat(parent.path, &existing) == 0, existing.st_mode & S_IFMT == S_IFDIR else {
      throw UpdateFailure("Kein regulärer Ordner für die Vorbereitung: \(parent.path)")
    }
    let url = parent.appending(path: ".Navigator-" + UUID().uuidString, directoryHint: .isDirectory)
    try fm.createDirectory(
      at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return url
  }

  private func withLock<T>(_ action: () throws -> T) throws -> T {
    try fm.createDirectory(
      at: backups, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let lock = backups.appending(path: "Update.lock")
    let fd = open(lock.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw UpdateFailure("Updatesperre nicht verfügbar: \(lock.path)") }
    defer { close(fd) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      throw UpdateFailure("Ein Navigator-Wechsel läuft bereits.")
    }
    return try action()
  }

  private func move(_ source: URL, _ destination: URL, flags: UInt32) throws {
    guard renameatx_np(AT_FDCWD, source.path, AT_FDCWD, destination.path, flags) == 0 else {
      throw UpdateFailure("App-Wechsel fehlgeschlagen: \(String(cString: strerror(errno)))")
    }
  }
}

#if !UPDATE_TESTING && !UPDATE_GUI
  @main struct UpdateCommand {
    @MainActor static func main() {
      do {
        let updater = NavigatorUpdater.production()
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--help"] {
          print("Navigator-Update --check | --install | --rollback")
          return
        }
        let operation = args.first ?? "--check"
        guard args.count <= 1, ["--check", "--install", "--rollback"].contains(operation)
        else { throw UpdateFailure("Erwartet wird --check, --install oder --rollback.") }
        if operation != "--check" {
          guard geteuid() != 0 else {
            throw UpdateFailure("Bitte im eigenen macOS-Benutzerkonto ausführen.")
          }
          guard isatty(STDIN_FILENO) == 1 else {
            throw UpdateFailure("Für die Freigabe ist ein Terminal erforderlich.")
          }
          let word = operation == "--install" ? "INSTALLIEREN" : "ZURÜCKSETZEN"
          print("\(updater.target.path) · Für die Freigabe „\(word)“ eingeben.")
          guard readLine() == word else { throw UpdateFailure("Keine Freigabe erteilt.") }
        }
        if operation == "--rollback" {
          let backup = try updater.rollback()
          print("Vorversion bereitgestellt. Sicherung: \(backup.path)")
          return
        }
        let folder = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
          .deletingLastPathComponent()
        let manifest = try JSONDecoder().decode(
          ReleaseManifest.self, from: Data(contentsOf: folder.appending(path: "Release.json")))
        let archive = try manifest.archiveURL(beside: folder)
        if operation == "--install" {
          let backup = try updater.install(manifest, archive: archive)
          print("Navigator \(manifest.version) bereitgestellt. Sicherung: \(backup.path)")
        } else {
          let checked = try updater.check(manifest, archive: archive)
          print("Navigator \(checked.version) (\(checked.build)) · Signatur und Archiv geprüft.")
        }
      } catch {
        FileHandle.standardError.write(
          Data(("Navigator-Update: " + error.localizedDescription + "\n").utf8))
        exit(1)
      }
    }
  }
#endif
