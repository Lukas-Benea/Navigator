import SwiftUI

#if SWIFT_PACKAGE
  import NavigatorCore
#endif

enum FileCommand: CaseIterable, Identifiable {
  case open, preview, info, rename, duplicate, cut, pasteMove, copyPath, selectAll, newFolder,
    trash,
    reload
  var id: Self { self }

  var title: String {
    switch self {
    case .open: "Auswahl öffnen"
    case .preview: "Übersicht"
    case .info: "Informationen"
    case .rename: "Umbenennen"
    case .duplicate: "Duplizieren"
    case .cut: "Dateien ausschneiden"
    case .pasteMove: "Objekte hierher bewegen"
    case .copyPath: "Vollständigen Pfad kopieren"
    case .selectAll: "Alle sichtbaren Dateien auswählen"
    case .newFolder: "Neuer Ordner"
    case .trash: "In den Papierkorb legen"
    case .reload: "Ordner erneut laden"
    }
  }

  var shortcut: KeyboardShortcut {
    switch self {
    case .open: KeyboardShortcut(.downArrow)
    case .preview: KeyboardShortcut(.space, modifiers: [])
    case .info: KeyboardShortcut("i")
    case .rename: KeyboardShortcut(.return, modifiers: [])
    case .duplicate: KeyboardShortcut("d")
    case .cut: KeyboardShortcut("x")
    case .pasteMove: KeyboardShortcut("v", modifiers: [.command, .option])
    case .copyPath: KeyboardShortcut("c", modifiers: [.command, .option])
    case .selectAll: KeyboardShortcut("a")
    case .newFolder: KeyboardShortcut("n", modifiers: [.command, .shift])
    case .trash: KeyboardShortcut(.delete)
    case .reload: KeyboardShortcut("r")
    }
  }
}

struct FileActionContext {
  let enabled: Set<FileCommand>
  let perform: (FileCommand) -> Void
}

private struct FileActionFocus: FocusedValueKey { typealias Value = FileActionContext }

extension FocusedValues {
  var fileActions: FileActionContext? {
    get { self[FileActionFocus.self] }
    set { self[FileActionFocus.self] = newValue }
  }
}

extension BrowserPane {
  var writableFolder: Bool {
    listingIsCurrent && !listing.loading && listing.writable != false && listing.error == nil
      && s.worker == nil && s.operation == nil
  }

  func canChange(_ entries: [Entry]) -> Bool {
    guard s.worker == nil, s.operation == nil, !entries.isEmpty,
      entries.allSatisfy({ $0.immutable != true && $0.parentWritable != false })
    else {
      return false
    }
    return !entries.contains { entry in
      entry.url.deletingLastPathComponent().path == folder.path && !writableFolder
    }
  }

  var actionContext: FileActionContext {
    let selection = tab.selection
    let items = selection.isEmpty ? [] : entries.filter { selection.contains($0.url) }
    return actionContext(for: items, searchResult: false)
  }

  func actionContext(for items: [Entry], searchResult: Bool) -> FileActionContext {
    let enabled = Set(
      FileCommand.allCases.filter { command in
        switch command {
        case .reload: return !searchResult
        case .newFolder, .pasteMove: return !searchResult && writableFolder
        case .open: return items.count == 1 && items[0].readable != false
        case .preview, .info: return items.count == 1 && items[0].readable != false
        case .rename: return canChange(items)
        case .duplicate:
          return canChange(items) && items.allSatisfy { $0.readable != false }
        case .trash: return canChange(items)
        case .cut: return canChange(items) && items.allSatisfy { $0.readable != false }
        case .copyPath: return !items.isEmpty
        case .selectAll: return !searchResult && !entries.isEmpty
        }
      })
    return FileActionContext(enabled: enabled) { command in
      guard enabled.contains(command) else { return }
      perform(command, items: items)
    }
  }

  private func perform(_ command: FileCommand, items: [Entry]) {
    let urls = items.map(\.url)
    switch command {
    case .open: if let item = items.first { open(item) }
    case .preview: preview = urls.first
    case .info: if let url = urls.first { showInformation(url) }
    case .rename: prepareRename(items)
    case .duplicate:
      if let parent = urls.first?.deletingLastPathComponent() { s.execute(urls, .duplicate, parent) }
    case .cut: cut(urls)
    case .pasteMove: paste(forceMove: true)
    case .copyPath: copyPaths(urls)
    case .selectAll: selection.wrappedValue = Set(entries.map(\.url))
    case .newFolder: prepare("Neuer Ordner", "Neuer Ordner")
    case .trash: s.execute(urls, .trash, folder)
    case .reload: listing.load(folder, hidden: hidden, reset: false)
    }
  }
}
