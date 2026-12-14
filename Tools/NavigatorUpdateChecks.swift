import Darwin
import Foundation

private func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
  guard try condition() else { throw UpdateFailure(message) }
}

private func expectFailure(_ label: String, _ body: () throws -> Void) throws {
  do { try body() } catch { return }
  throw UpdateFailure(label + " hätte fehlschlagen müssen.")
}

@main struct NavigatorUpdateChecks {
  static func main() throws {
    let args = CommandLine.arguments
    if args.count == 7, args[1] == "--interrupt" {
      let fixture = URL(fileURLWithPath: args[2])
      let appRoot = URL(fileURLWithPath: args[3])
      let profileRoot = URL(fileURLWithPath: args[4])
      let archive = URL(fileURLWithPath: args[5])
      let plan = try JSONDecoder().decode(
        ReleaseManifest.self, from: Data(contentsOf: URL(fileURLWithPath: args[6])))
      let interrupted = NavigatorUpdater(
        applications: appRoot, home: profileRoot, temporary: fixture,
        checkProcesses: {}, afterSwapCheck: { _exit(73) })
      _ = try interrupted.install(plan, archive: archive)
      throw UpdateFailure("Unterbrechung wurde nicht erreicht.")
    }
    let oldArchive = URL(fileURLWithPath: args[1])
    let newArchive = URL(fileURLWithPath: args[2])
    let manifest = try JSONDecoder().decode(
      ReleaseManifest.self, from: Data(contentsOf: URL(fileURLWithPath: args[3])))
    let oldApp = URL(fileURLWithPath: args[4])
    let old = try NavigatorUpdater.inspect(oldApp)
    let signed = BundleFingerprint(version: "0.2.3", build: 8, hash: "vorher", team: "TEAM-A")
    let next = BundleFingerprint(version: "0.2.4", build: 9, hash: "nachher", team: "TEAM-A")
    let wrongTeam = BundleFingerprint(version: "0.2.4", build: 9, hash: "fremd", team: "TEAM-B")
    let adHoc = BundleFingerprint(version: "0.2.4", build: 9, hash: "lokal", team: nil)
    let equalBuild = BundleFingerprint(
      version: "0.2.3", build: 8, hash: "abweichend", team: "TEAM-A")
    try UpdateEligibility.check(next, installed: nil)
    try UpdateEligibility.check(next, installed: signed)
    try expectFailure("Derselbe Build vor der Freigabe") {
      try UpdateEligibility.check(signed, installed: signed)
    }
    try expectFailure("Gleiche Buildnummer mit abweichendem Hash") {
      try UpdateEligibility.check(equalBuild, installed: signed)
    }
    try expectFailure("Fremdes Entwicklerteam") {
      try UpdateEligibility.check(wrongTeam, installed: signed)
    }
    try expectFailure("Ad-hoc als Ersatz eines signierten Releases") {
      try UpdateEligibility.check(adHoc, installed: signed)
    }
    print("Grafische und technische Freigabelogik für Build und Signaturteam bestanden.")
    let oldManifest = ReleaseManifest(
      version: old.version, build: old.build, archive: oldArchive.lastPathComponent,
      sha256: try NavigatorUpdater.sha256(oldArchive), cdHash: old.hash)
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: "Navigator-Update-Test-" + UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let apps = root.appending(path: "Applications")
    let home = root.appending(path: "home")
    let profile = home.appending(path: "Library/Application Support/Navigator-Dateimanager")
    let profileFile = profile.appending(path: "Zustand-v1.sqlite3")
    let settings = home.appending(path: "Library/Preferences/local.navigator.dateimanager.plist")
    let scene = home.appending(
      path: "Library/Saved Application State/local.navigator.dateimanager.savedState")
    try fm.createDirectory(at: apps, withIntermediateDirectories: false)
    try fm.createDirectory(at: profile, withIntermediateDirectories: true)
    try fm.createDirectory(
      at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createDirectory(at: scene, withIntermediateDirectories: true)
    let favorites = profile.appending(path: "Favoriten-v1.json")
    let sceneItem = scene.appending(path: "probe")
    if args.count == 6 {
      let sample = URL(fileURLWithPath: args[5], isDirectory: true)
      for (name, target) in [
        ("Zustand-v1.sqlite3", profileFile),
        ("Favoriten-v1.json", favorites),
        ("local.navigator.dateimanager.plist", settings),
        ("Navigator.savedState/session.v1", sceneItem),
      ] { try fm.copyItem(at: sample.appending(path: name), to: target) }
    } else {
      try NavigatorUpdater.command(
        "/usr/bin/sqlite3",
        [
          profileFile.path,
          "CREATE TABLE records(bucket TEXT,key TEXT,value BLOB); INSERT INTO records VALUES('windows.v1','first',x'0102'),('layout.v1','item',x'0304');",
        ])
      try Data("[]".utf8).write(to: favorites)
      try PropertyListSerialization.data(
        fromPropertyList: ["showHidden": true], format: .binary, options: 0).write(to: settings)
      try Data([7, 8]).write(to: sceneItem)
    }
    let tokens = try Data(contentsOf: profileFile)
    let prefs = try Data(contentsOf: settings)
    let bookmarkBytes = try Data(contentsOf: favorites)
    let sceneBytes = try Data(contentsOf: sceneItem)
    var running = true
    var failAfterSwap = false
    let updater = NavigatorUpdater(
      applications: apps, home: home, temporary: root,
      checkProcesses: { if running { throw UpdateFailure("Isolierter Testprozess aktiv.") } },
      afterSwapCheck: { if failAfterSwap { throw UpdateFailure("Isolierter Prüfungsfehler.") } })

    _ = try updater.check(manifest, archive: newArchive)
    try expect(!fm.fileExists(atPath: updater.target.path), "Prüfmodus hat eine App installiert.")
    try expectFailure("Installieren bei laufender App") {
      _ = try updater.install(oldManifest, archive: oldArchive)
    }
    try expect(
      !fm.fileExists(atPath: updater.target.path),
      "Laufender Prozess hat die Installation nicht blockiert.")
    print("Prüfmodus und Prozesssperre bestanden.")

    running = false
    failAfterSwap = true
    try expectFailure("Fehlgeschlagene Erstinstallation") {
      _ = try updater.install(oldManifest, archive: oldArchive)
    }
    try expect(
      !fm.fileExists(atPath: updater.target.path), "Erstinstallation ließ eine App zurück.")
    failAfterSwap = false
    _ = try updater.install(oldManifest, archive: oldArchive)
    try expect(
      try NavigatorUpdater.inspect(updater.target) == old, "Erstinstallation stimmt nicht.")
    try expect(!updater.offersRollback(), "Erstinstallation bietet eine Vorversion an.")
    print("Erstinstallation und Rücknahme eines Prüfungsfehlers bestanden.")

    failAfterSwap = true
    try expectFailure("Nachprüfung eines Updates") {
      _ = try updater.install(manifest, archive: newArchive)
    }
    try expect(
      try NavigatorUpdater.inspect(updater.target) == old, "Vorversion ging beim Fehler verloren.")
    failAfterSwap = false
    let backup = try updater.install(manifest, archive: newArchive)
    try expect(
      updater.offersRollback(), "Vorversion wird für ein erfolgreiches Update nicht angeboten.")
    try expect(
      try NavigatorUpdater.inspect(updater.target).hash == manifest.cdHash, "Update stimmt nicht.")
    try expect(
      try Data(contentsOf: backup.appending(path: "Navigator-Dateimanager/Zustand-v1.sqlite3"))
        == tokens,
      "Profilbackup fehlt.")
    try expect(
      try Data(contentsOf: backup.appending(path: "local.navigator.dateimanager.plist")) == prefs,
      "Voreinstellungsbackup fehlt.")
    try expect(
      try Data(contentsOf: backup.appending(path: "Navigator.savedState/probe")) == sceneBytes,
      "Sicherung des Szenenzustands fehlt.")
    try expect(
      try Data(contentsOf: backup.appending(path: "Navigator-Dateimanager/Favoriten-v1.json")) == bookmarkBytes,
      "Favoritensicherung fehlt.")
    try expect(try Data(contentsOf: profileFile) == tokens, "Vorhandenes Profil wurde verändert.")
    try expect(try Data(contentsOf: favorites) == bookmarkBytes, "Aktive Favoriten wurden verändert.")
    try expect(try Data(contentsOf: settings) == prefs, "Aktive Voreinstellungen wurden verändert.")
    try expect(try Data(contentsOf: sceneItem) == sceneBytes, "Aktiver Fensterzustand wurde verändert.")
    try expect(
      try fm.contentsOfDirectory(atPath: apps.path) == ["Navigator.app"],
      "Zusätzliches App-Bundle gefunden.")
    print("Atomares Update, automatische Rücknahme und Profilsicherung bestanden.")

    try expectFailure("Gleiches Release erneut installieren") {
      _ = try updater.install(manifest, archive: newArchive)
    }
    _ = try updater.rollback()
    try expect(
      try NavigatorUpdater.inspect(updater.target) == old, "Expliziter Rückweg stimmt nicht.")
    try expect(try Data(contentsOf: profileFile) == tokens, "Rückweg änderte das aktive Profil.")
    print("Expliziter Rückweg ohne Änderung der Profildaten bestanden.")

    let interrupted = Process()
    interrupted.executableURL = URL(fileURLWithPath: args[0]).standardizedFileURL
    interrupted.arguments = [
      "--interrupt", root.path, apps.path, home.path, newArchive.path,
      URL(fileURLWithPath: args[3]).standardizedFileURL.path,
    ]
    try interrupted.run()
    interrupted.waitUntilExit()
    try expect(interrupted.terminationStatus == 73, "Abrupte Unterbrechung wurde nicht erreicht.")
    try expect(updater.offersRollback(), "Offener Wechsel wird dem Frontend nicht angeboten.")
    try expect(
      try NavigatorUpdater.inspect(updater.target).hash == manifest.cdHash,
      "Neuer Build nach unterbrochener Nachprüfung fehlt.")
    _ = try updater.rollback()
    try expect(
      try NavigatorUpdater.inspect(updater.target) == old,
      "Offener Wechsel wurde nicht sicher eingeordnet.")
    try expect(
      try fm.contentsOfDirectory(atPath: apps.path) == ["Navigator.app"],
      "Nach dem Wiederanlauf sind zusätzliche App-Bundles geblieben.")
    print("Wiederanlauf nach abruptem Prozessende zwischen Austausch und Nachprüfung bestanden.")

    let corrupt = root.appending(path: "defekt.zip")
    try Data("ungültiges Release".utf8).write(to: corrupt)
    try expectFailure("Verändertes Archiv") { _ = try updater.install(manifest, archive: corrupt) }
    let substituted = ReleaseManifest(
      version: manifest.version, build: manifest.build, archive: manifest.archive,
      sha256: manifest.sha256, cdHash: old.hash)
    try expectFailure("Abweichender Code-Hash") {
      _ = try updater.check(substituted, archive: newArchive)
    }
    try expect(
      try NavigatorUpdater.inspect(updater.target) == old,
      "Ungültiges Release änderte die Installation.")

    let foreign = apps.appending(path: "Nicht-Navigator")
    try fm.moveItem(at: updater.target, to: foreign)
    try fm.createSymbolicLink(at: updater.target, withDestinationURL: foreign)
    try expectFailure("Symbolischer Installationspfad") {
      _ = try updater.install(manifest, archive: newArchive)
    }
    try expect(
      try NavigatorUpdater.inspect(foreign) == old, "Der verlinkte Ordner wurde verändert.")
    print("Prüfsummen, Code-Identität und fremder Zielpfad bestanden.")
  }
}
