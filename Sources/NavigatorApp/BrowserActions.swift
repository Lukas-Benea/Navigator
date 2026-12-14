import SwiftUI
import UniformTypeIdentifiers

#if SWIFT_PACKAGE
  import NavigatorCore
#endif
struct ItemChoices: Identifiable {
  let id = UUID()
  let title: String
  let options: [String]
  let label: (String) -> String
  let perform: (String) -> Void
}
struct TagSelection: Identifiable {
  let id = UUID()
  let originals: [URL: ObjectIdentity]
}
struct RenameCandidate: Identifiable {
  let item: Entry
  let identity: ObjectIdentity
  let parent: ObjectIdentity
  var id: URL { item.url }
}
extension BrowserPane {
  func prepare(_ kind: String, _ value: String, _ url: URL? = nil) {
    let target = url?.deletingLastPathComponent() ?? folder
    do {
      creationIdentity = try ObjectIdentity.read(target.resolvingSymlinksInPath())
      renameIdentity = try url.map(ObjectIdentity.read)
    } catch {
      s.message = FileAccessMessage.describe(error, at: url ?? target)
      return
    }
    name = value
    renameGroup = []
    renameURL = url
    creationFolder = target
    nameError = nil
    action = kind
  }
  func prepareRename(_ entries: [Entry]) {
    guard !entries.isEmpty else { return }
    s.state.side = p
    if entries.count == 1, let entry = entries.first {
      prepare("Umbenennen", entry.name, entry.url)
      return
    }
    do {
      renameGroup = try entries.map { entry in
        RenameCandidate(
          item: entry, identity: try ObjectIdentity.read(entry.url),
          parent: try ObjectIdentity.read(
            entry.url.deletingLastPathComponent().resolvingSymlinksInPath()))
      }
      name = ""
      nameError = nil
      action = "Mehrere Objekte umbenennen"
    } catch { s.message = error.localizedDescription }
  }
  var plannedRenames: [Session.RenameRequest] {
    renameGroup.indices.map(renameRequest)
  }
  func renameRequest(_ index: Int) -> Session.RenameRequest {
    let entry = renameGroup[index]
    let digits = max(2, String(renameGroup.count).count)
    let suffix = entry.item.directory ? "" : entry.item.url.pathExtension
    let number = String(format: "%0*d", digits, index + 1)
    let base = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let filename = base + " " + number + (suffix.isEmpty ? "" : "." + suffix)
    return Session.RenameRequest(
      source: entry.item.url, name: filename, sourceIdentity: entry.identity,
      parentIdentity: entry.parent)
  }
  private func startRenaming(_ requests: [Session.RenameRequest]) -> Bool {
    let tabID = tab.id
    let target = folder
    return s.executeRenames(requests) { renamed in
      guard tab.id == tabID, folder.path == target.path else { return }
      s.state.panes[p].tab.selection = Set(
        renamed.filter {
          $0.deletingLastPathComponent().path == target.path
        })
      listing.load(target, hidden: hidden, reset: false)
    }
  }
  @ViewBuilder var creationMenu: some View {
    Button("Neuer Ordner") { prepare("Neuer Ordner", "Neuer Ordner") }.disabled(!writableFolder)
    Menu("Neues Dokument") {
      ForEach(DocumentTemplates.allCases, id: \.self) { t in
        Button(t.rawValue) { prepare(t.rawValue, t.filename) }
      }
    }.disabled(!writableFolder)
  }
  func paste(forceMove: Bool = false, into target: URL? = nil) {
    let destination = target ?? folder
    guard target == nil ? writableFolder : s.worker == nil && s.operation == nil else {
      s.message = "Dieser Ordner ist zurzeit kein beschreibbares Ziel."
      return
    }
    let request = FileClipboard.shared.request(forceMove: forceMove)
    guard !request.files.isEmpty else {
      s.message = "Die Zwischenablage enthält keine Dateien."
      return
    }
    let target = destination.resolvingSymlinksInPath().standardizedFileURL.path
    let otherFiles = request.files.filter {
      $0.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path != target
    }
    guard !otherFiles.isEmpty else {
      s.message = "Die ausgewählten Objekte liegen bereits im Zielordner."
      return
    }
    executeTransfer(otherFiles, request.action, destination, expectedSources: request.expectedSources) { completed in
      if let generation = request.generation {
        FileClipboard.shared.completedMove(completed, generation: generation)
      }
    }
  }

  func executeTransfer(
    _ urls: [URL], _ action: FileAction, _ target: URL,
    expectedSources: [String: ObjectIdentity] = [:], completed: @escaping ([URL]) -> Void = { _ in }
  ) {
    do {
      let destination = target.resolvingSymlinksInPath().standardizedFileURL
      if DirectoryReader.writable(destination) == false { throw CocoaError(.fileWriteNoPermission) }
      let identity = try ObjectIdentity.read(destination)
      s.execute(urls, action, target, expectedTarget: identity,
        expectedSources: expectedSources, didComplete: completed)
    } catch {
      AccessDiagnostics.denied(error, during: "Dateitransfer")
      s.message = ContourLayout.folderTitle(target) + " · " + error.localizedDescription
    }
  }

  func cut(_ urls: [URL]) {
    if !FileClipboard.shared.write(urls, cut: true) {
      s.message =
        "Dateien konnten nicht für das Verschieben in die Zwischenablage übernommen werden."
    }
  }

  private func editTags(_ urls: [URL]) {
    do {
      var originals: [URL: ObjectIdentity] = [:]
      for url in urls { originals[url] = try ObjectIdentity.read(url) }
      tagSelection = TagSelection(originals: originals)
    } catch { s.message = error.localizedDescription }
  }

  func folderTransfer(_ urls: [URL], action: FileAction) {
    var originals: [String: ObjectIdentity] = [:]
    do {
      for url in urls { originals[url.standardizedFileURL.path] = try ObjectIdentity.read(url) }
    } catch {
      s.message = error.localizedDescription
      return
    }
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.directoryURL = folder
    panel.prompt = action == .move ? "Verschieben" : "Kopieren"
    guard panel.runModal() == .OK, let target = panel.url else { return }
    do {
      let targetIdentity = try ObjectIdentity.read(target.resolvingSymlinksInPath())
      s.execute(urls, action, target, expectedTarget: targetIdentity, expectedSources: originals)
    } catch { s.message = error.localizedDescription }
  }

  func commit() {
    do {
      guard s.worker == nil, s.operation == nil else {
        nameError = "Ein Dateiauftrag läuft bereits."
        return
      }
      if !renameGroup.isEmpty {
        let base = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { throw BrowserError.invalidName }
        _ = try FileEngine.child(base, of: folder)
        guard startRenaming(plannedRenames) else { return }
      } else if action == "Umbenennen", let url = renameURL, let renameIdentity,
        let creationIdentity
      {
        _ = try FileEngine.child(name, of: url.deletingLastPathComponent())
        guard
          startRenaming([
            Session.RenameRequest(
              source: url, name: name, sourceIdentity: renameIdentity,
              parentIdentity: creationIdentity)
          ])
        else { return }
      } else if let target = creationFolder {
        let created: URL
        if action == "Neuer Ordner" {
          created = try s.engine.create(
            in: target, name: name, data: nil, expectedDestination: creationIdentity)
        } else if let template = DocumentTemplates(rawValue: action) {
          created = try s.engine.createDocument(
            in: target, name: name, template: template, expectedDestination: creationIdentity)
        } else {
          return
        }
        if target.path == folder.path { s.state.panes[p].tab.selection = [created] }
        s.invalidateRedo()
        listing.changed(target)
      }
      action = ""
    } catch {
      nameError = error.localizedDescription
    }
  }
  private func chooseFolderIcon(_ entry: Entry) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.image, .icns]
    panel.canChooseDirectories = false
    guard panel.runModal() == .OK, let url = panel.url else { return }
    Task {
      do {
        let bytes = try await Task.detached { try FolderArtwork.imported(from: url) }.value
        settings.slots[entry.layoutKey, default: Slot()].icon = bytes
        settings.rememberFavoriteIcon(entry.url, key: entry.layoutKey)
      } catch { s.message = error.localizedDescription }
    }
  }

  func showInformation(_ url: URL) {
    do { s.message = try ItemDetails.information(url) } catch {
      s.message = error.localizedDescription
    }
  }

  func copyPaths(_ urls: [URL]) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
  }

  @ViewBuilder func menu(_ e: Entry) -> some View {
    let selectedItems =
      !searching && tab.selection.contains(e.url)
      ? entries.filter { tab.selection.contains($0.url) } : [e]
    let urls = selectedItems.map(\.url)
    let canChangeSelection = canChange(selectedItems)
    let canReadSelection = selectedItems.allSatisfy { $0.readable != false }
    Button("Öffnen") { open(e) }.disabled(e.readable == false)
    if !e.directory {
      Button("Öffnen mit …") {
        let apps = NSWorkspace.shared.urlsForApplications(toOpen: e.url)
        choices = ItemChoices(
          title: "Öffnen mit", options: apps.map(\.path),
          label: {
            URL(filePath: $0, directoryHint: .isDirectory).deletingPathExtension().lastPathComponent
          }
        ) { path in
          NSWorkspace.shared.open(
            [e.url], withApplicationAt: URL(filePath: path, directoryHint: .isDirectory),
            configuration: NSWorkspace.OpenConfiguration()
          ) { _, err in if let err { Task { @MainActor in s.message = err.localizedDescription } } }
        }
      }
    }
    Button("Informationen anzeigen") { showInformation(e.url) }.disabled(e.readable == false)
    Button("Im Finder anzeigen") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    ShareLink(items: urls) { Label("Teilen", systemImage: "square.and.arrow.up") }

    if e.directory {
      Button(settings.isFavorite(e.url) ? "Aus Favoriten entfernen" : "Zu Favoriten hinzufügen") {
        settings.toggleFavorite(e.url, layoutKey: e.layoutKey)
      }
      Button("In neuem Tab öffnen") { s.newTab(e.url, p) }
      Button("In neuem Fenster öffnen") { openWindow(id: "browser", value: e.url) }
      Button("Im anderen Bereich öffnen") {
        s.state.split = true
        s.navigate(e.url, 1 - p)
      }
      Menu("Ordnerfarbe") {
        ForEach(FolderTone.allCases) { tone in
          let current = settings.slots[e.layoutKey]?.tint == tone.rawValue
            || (tone == .system && settings.slots[e.layoutKey]?.tint == nil)
          Button {
            settings.slots[e.layoutKey, default: Slot()].tint = tone == .system ? nil : tone.rawValue
            settings.rememberFavoriteIcon(e.url, key: e.layoutKey)
          } label: {
            Label {
              Text(current ? "✓ " + tone.rawValue : tone.rawValue)
            } icon: {
              Image(nsImage: tone.swatch)
            }
          }
        }
        Divider()
        Text("Farbe in Navigator")
      }
      Menu("Ordnersymbol") {
        Button("Eigenes Symbol auswählen …") { chooseFolderIcon(e) }
        Button("Aktuelles Finder-Symbol übernehmen") {
          do {
            settings.slots[e.layoutKey, default: Slot()].icon = try FolderArtwork.finderIcon(
              for: e.url)
            settings.rememberFavoriteIcon(e.url, key: e.layoutKey)
          } catch { s.message = error.localizedDescription }
        }
        Button("Eigenes Symbol zurücksetzen") { settings.slots[e.layoutKey]?.icon = nil }
          .disabled(settings.slots[e.layoutKey]?.icon == nil)
      }
    }
    Button("Finder-Tags bearbeiten …") { editTags(urls) }
      .disabled(s.worker != nil)
    Button("Quick Look") { preview = e.url }.disabled(e.readable == false)
    Divider()
    Button("Ausschneiden") { cut(urls) }.disabled(
      !canChangeSelection || !canReadSelection)
    Button("Kopieren") { FileClipboard.shared.write(urls, cut: false) }.disabled(!canReadSelection)
    if e.directory {
      Button("Hier einsetzen") { paste(into: e.url) }
        .disabled(s.worker != nil || e.writable == false)
    }
    Menu("In einen Ordner übertragen") {
      Button("Kopieren nach …") { folderTransfer(urls, action: .copy) }.disabled(!canReadSelection)
      Button("Verschieben nach …") { folderTransfer(urls, action: .move) }.disabled(
        !canChangeSelection)
    }
    .disabled(s.worker != nil)
    Button("Duplizieren") { s.execute(urls, .duplicate, e.url.deletingLastPathComponent()) }
      .disabled(!canChangeSelection || !canReadSelection)
    Button(urls.count == 1 ? "Umbenennen" : "\(urls.count) Objekte umbenennen …") {
      prepareRename(selectedItems)
    }.disabled(!canChangeSelection)
    if s.state.split {
      Button("Nach " + other.lastPathComponent + " kopieren") { executeTransfer(urls, .copy, other) }
        .disabled(!canReadSelection || s.worker != nil)
      Button("Nach " + other.lastPathComponent + " verschieben") { executeTransfer(urls, .move, other) }
        .disabled(!canChangeSelection)
    }
    Button("Pfad kopieren") { copyPaths(urls) }
    if !searching, !folderBoard.groups.isEmpty {
      Menu("Visuelle Gruppe") {
        ForEach(folderBoard.groups) { group in
          Button(group.title) {
            editBoard { board in
              for item in selectedItems { board.memberships[item.layoutKey] = group.id }
              board.grouping = .custom
            }
          }
        }
        Button("Aus Gruppe lösen") {
          editBoard { board in
            for item in selectedItems { board.memberships.removeValue(forKey: item.layoutKey) }
          }
        }.disabled(!selectedItems.contains { folderBoard.memberships[$0.layoutKey] != nil })
      }
    }
    if !searching, tab.mode == .icons {
      Menu("Individuelle Symbolgröße") {
        ForEach([40, 64, 88, 112], id: \.self) { v in
          Button("\(v) pt") { settings.slots[e.layoutKey, default: Slot()].size = Double(v) }
        }
        Button("Ansichtsgröße verwenden") {
          settings.slots[e.layoutKey, default: Slot()].size = nil
        }
      }
    }
    Divider()
    Button("In den Papierkorb legen") { s.execute(urls, .trash, folder) }
      .disabled(!canChangeSelection)
  }
}
