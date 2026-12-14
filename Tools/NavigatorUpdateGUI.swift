import AppKit
import Darwin
import Foundation

struct UpdatePayload: Sendable {
  let manifest: ReleaseManifest
  let archive: URL

  static func bundled(in app: Bundle) throws -> Self {
    guard app.bundleIdentifier == "local.navigator.updater", let resources = app.resourceURL else {
      throw UpdateFailure("Die Ressourcen des Update-Bundles fehlen.")
    }
    try NavigatorUpdater.command("/usr/bin/codesign", ["--verify", "--strict", app.bundleURL.path])
    let manifest = try JSONDecoder().decode(
      ReleaseManifest.self, from: Data(contentsOf: resources.appending(path: "Release.json")))
    return Self(manifest: manifest, archive: try manifest.archiveURL(beside: resources))
  }
}

@MainActor
final class UpdateWindow: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 520, height: 340),
    styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
  private let installed = NSTextField(labelWithString: "Installiert    Wird geprüft …")
  private let packaged = NSTextField(labelWithString: "Im Paket    Wird geprüft …")
  private let status = NSTextField(wrappingLabelWithString: "Update-Paket wird geprüft …")
  private let spinner = NSProgressIndicator()
  private lazy var installButton = NSButton(
    title: "Aktualisieren …", target: self, action: #selector(confirmInstall))
  private lazy var backButton = NSButton(
    title: "Vorversion …", target: self, action: #selector(confirmRollback))
  private lazy var refreshButton = NSButton(
    title: "Erneut prüfen", target: self, action: #selector(recheck))
  private lazy var launchButton = NSButton(
    title: "Navigator öffnen", target: self, action: #selector(openNavigator))
  private var busy = false
  private var payload: UpdatePayload?
  private var canRollback = false
  private var hasInstalledApp = false

  func applicationDidFinishLaunching(_ notification: Notification) {
    window.title = "Navigator aktualisieren"
    window.delegate = self
    window.isReleasedWhenClosed = false
    window.contentView = makeContent()
    window.center()
    window.makeKeyAndOrderFront(nil)
    NSApp.activate()
    refresh()
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    busy ? .terminateCancel : .terminateNow
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool { !busy }

  private func makeContent() -> NSView {
    let view = NSView()
    let title = NSTextField(labelWithString: "Navigator aktualisieren")
    title.font = .systemFont(ofSize: 23, weight: .semibold)
    let subtitle = NSTextField(labelWithString: "/Applications/Navigator.app")
    subtitle.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
    subtitle.textColor = .secondaryLabelColor
    subtitle.isSelectable = true
    let heading = NSStackView(views: [title, subtitle])
    heading.orientation = .vertical
    heading.alignment = .leading
    heading.spacing = 4
    let symbol = NSImageView()
    symbol.image = NSImage(systemSymbolName: "arrow.down.app.fill", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 33, weight: .regular))
    symbol.contentTintColor = .controlAccentColor
    let top = NSStackView(views: [symbol, heading])
    top.spacing = 12
    top.alignment = .centerY

    status.lineBreakMode = .byWordWrapping
    status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    status.isSelectable = true
    spinner.style = .spinning
    spinner.controlSize = .small
    spinner.isDisplayedWhenStopped = false
    let info = NSStackView(views: [spinner, status])
    info.spacing = 8
    info.alignment = .centerY

    installButton.bezelStyle = .rounded
    installButton.keyEquivalent = "\r"
    backButton.bezelStyle = .rounded
    launchButton.bezelStyle = .rounded
    refreshButton.bezelStyle = .rounded
    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let actions = NSStackView(views: [
      backButton, spacer, refreshButton, launchButton, installButton,
    ])
    actions.spacing = 7

    let stack = NSStackView(views: [top, installed, packaged, info, actions])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 14
    stack.setCustomSpacing(21, after: top)
    stack.setCustomSpacing(20, after: info)
    view.addSubview(stack)
    stack.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 23),
      stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -23),
      stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 22),
      stack.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -17),
      info.widthAnchor.constraint(equalTo: stack.widthAnchor),
      actions.widthAnchor.constraint(equalTo: stack.widthAnchor),
      status.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
    ])
    return view
  }

  private func setBusy(_ flag: Bool) {
    busy = flag
    if flag { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    refreshButton.isEnabled = !flag
    installButton.isEnabled = !flag && payload != nil
    backButton.isEnabled = !flag && canRollback
    launchButton.isEnabled = !flag && hasInstalledApp
  }

  @objc private func recheck() { refresh() }

  private func refresh(note: String? = nil) {
    setBusy(true)
    status.stringValue = "Signatur, Version und Rückweg werden geprüft …"
    Task {
      let snapshot = await Task.detached {
        let updater = NavigatorUpdater.production()
        let incumbent = Result { try updater.installedBuild() }
        let candidate = Result {
          let package = try UpdatePayload.bundled(in: .main)
          let checked = try updater.check(package.manifest, archive: package.archive)
          return (package, checked)
        }
        return (incumbent, candidate, updater.offersRollback())
      }.value
      payload = nil
      canRollback = snapshot.2
      hasInstalledApp = false
      packaged.stringValue = "Im Paket    Prüfung fehlgeschlagen"
      if case .success(let (_, checked)) = snapshot.1 {
        packaged.stringValue = "Im Paket    \(checked.version) (\(checked.build))"
      }
      do {
        let current = try snapshot.0.get()
        hasInstalledApp = current != nil
        installed.stringValue =
          current.map { "Installiert    \($0.version) (\($0.build))" }
          ?? "Installiert    Noch keine Version"
        installButton.title = current == nil ? "Installieren …" : "Aktualisieren …"
        let (package, candidate) = try snapshot.1.get()
        try UpdateEligibility.check(candidate, installed: current)
        payload = package
        status.stringValue =
          note ?? "Das Paket ist geprüft. Beende vor dem Wechsel alle Navigator-Instanzen."
      } catch {
        if case .failure = snapshot.0 {
          installed.stringValue = "Installiert    Prüfung fehlgeschlagen"
        }
        status.stringValue = note ?? error.localizedDescription
      }
      setBusy(false)
    }
  }

  @objc private func confirmInstall() {
    guard !busy, let payload else { return }
    let verb = hasInstalledApp ? "Aktualisieren" : "Installieren"
    confirm(
      title: "Navigator \(payload.manifest.version) bereitstellen?",
      detail:
        "Navigator wird unter /Applications/Navigator.app bereitgestellt. Vorher werden laufende Kopien geprüft und vorhandene Einstellungen gesichert.",
      verb: verb
    ) { [weak self] in self?.perform(rollback: false, expected: payload.manifest) }
  }

  @objc private func confirmRollback() {
    guard !busy, canRollback else { return }
    confirm(
      title: "Vorherigen Build wiederherstellen?",
      detail:
        "Der geprüfte vorherige Build wird unter /Applications/Navigator.app eingesetzt. Deine aktiven Einstellungen behalten ihren Stand.",
      verb: "Vorversion bereitstellen"
    ) { [weak self] in self?.perform(rollback: true, expected: nil) }
  }

  private func confirm(title: String, detail: String, verb: String, action: @escaping () -> Void) {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    alert.addButton(withTitle: verb)
    alert.addButton(withTitle: "Abbrechen")
    alert.beginSheetModal(for: window) { response in
      if response == .alertFirstButtonReturn { action() }
    }
  }

  private func perform(rollback: Bool, expected: ReleaseManifest?) {
    guard !busy else { return }
    setBusy(true)
    status.stringValue = "Profil und App werden geprüft. Lass Navigator bis zum Ende geschlossen."
    Task {
      let result = await Task.detached {
        Result {
          guard geteuid() != 0 else {
            throw UpdateFailure("Öffne das Update im eigenen macOS-Benutzerkonto.")
          }
          let updater = NavigatorUpdater.production()
          if rollback {
            _ = try UpdatePayload.bundled(in: .main)
            return try updater.rollback()
          }
          let package = try UpdatePayload.bundled(in: .main)
          guard package.manifest == expected else {
            throw UpdateFailure("Das Update-Paket hat sich seit der Freigabe geändert.")
          }
          return try updater.install(package.manifest, archive: package.archive)
        }
      }.value
      switch result {
      case .success(let backup):
        refresh(note: "Wechsel abgeschlossen. Sicherung: \(backup.path)")
      case .failure(let error):
        refresh(note: error.localizedDescription)
      }
    }
  }

  @objc private func openNavigator() {
    guard hasInstalledApp, !busy else { return }
    NSWorkspace.shared.openApplication(
      at: URL(fileURLWithPath: "/Applications/Navigator.app"),
      configuration: NSWorkspace.OpenConfiguration()
    ) { [weak self] _, error in
      if let error {
        Task { @MainActor in self?.status.stringValue = error.localizedDescription }
      }
    }
  }
}

@main struct NavigatorUpdateGUI {
  @MainActor static func main() {
    if Array(CommandLine.arguments.dropFirst()) == ["--check-bundled"] {
      do {
        let payload = try UpdatePayload.bundled(in: .main)
        let version = try NavigatorUpdater.production().check(
          payload.manifest, archive: payload.archive)
        print("Grafisches Update-Paket für \(version.version) (\(version.build)) geprüft.")
        return
      } catch {
        FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        exit(1)
      }
    }
    let application = NSApplication.shared
    let controller = UpdateWindow()
    application.delegate = controller
    application.setActivationPolicy(.regular)
    withExtendedLifetime(controller) { application.run() }
  }
}
