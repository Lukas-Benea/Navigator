import SwiftUI
import UniformTypeIdentifiers

#if SWIFT_PACKAGE
  import NavigatorCore
#endif

struct SessionFocus: FocusedValueKey { typealias Value = Session }
extension FocusedValues {
  var navigatorSession: Session? {
    get { self[SessionFocus.self] }
    set { self[SessionFocus.self] = newValue }
  }
}
extension Notification.Name {
  static let editAddress = Self("navigator.editAddress")
  static let findFiles = Self("navigator.findFiles")
  static let filterFolder = Self("navigator.filterFolder")
}
@main struct Navigator: App {
  @FocusedValue(\.navigatorSession) var active
  @FocusedValue(\.fileActions) var fileActions
  var body: some Scene {
    WindowGroup("Navigator", id: "browser", for: URL.self) { value in
      BrowserWindow(initial: value.wrappedValue)
    }
    .defaultSize(width: 1200, height: 740)
    .commands {
      CommandGroup(after: .newItem) {
        Button("Neuer Tab") {
          if let s = active {
            let p = s.state.side
            s.newTab(s.tab(p).history.current, p)
          }
        }.keyboardShortcut("t")
        Button("Tab schließen") { if let s = active { s.close(s.state.side) } }.keyboardShortcut(
          "w", modifiers: [.command, .option])
        Button("Geschlossenen Tab öffnen") { if let s = active { s.reopen(s.state.side) } }
          .keyboardShortcut("t", modifiers: [.command, .shift])
      }
      CommandMenu("Gehe zu") {
        Button("Dateien suchen") {
          NotificationCenter.default.post(name: .findFiles, object: active)
        }.keyboardShortcut("f")
          .disabled(active == nil)
        Button("Aktuellen Ordner filtern") {
          NotificationCenter.default.post(name: .filterFolder, object: active)
        }
        .keyboardShortcut("f", modifiers: [.command, .option])
        .disabled(active == nil)
        Button("Pfad bearbeiten") {
          NotificationCenter.default.post(name: .editAddress, object: active)
        }.keyboardShortcut("l")
        Button("Zurück") {
          if let s = active { s.followHistory(s.state.side, back: true) }
        }.keyboardShortcut("[")
        Button("Vorwärts") { if let s = active { s.followHistory(s.state.side, back: false) } }
          .keyboardShortcut("]")
        Button("Übergeordneter Ordner") {
          if let s = active {
            let p = s.state.side
            s.navigate(s.tab(p).history.current.deletingLastPathComponent(), p)
          }
        }.keyboardShortcut(.upArrow)
        Divider()
        Button("Zweiten Bereich umschalten") { active?.toggleSplit() }.keyboardShortcut(
          "2", modifiers: [.command, .option])
      }
      CommandMenu("Dateiaktionen") {
        if let active { ReversalCommands(session: active) }
        Button("Wiederherstellung …") { active?.showRecovery = true }.disabled(active == nil)
        Divider()
        ForEach(FileCommand.allCases) { command in
          Button(command.title) { fileActions?.perform(command) }
            .keyboardShortcut(command.shortcut)
            .disabled(fileActions?.enabled.contains(command) != true)
        }
      }
    }
    SwiftUI.Settings { AppearanceSettingsView() }
  }
}
private struct ReversalCommands: View {
  @ObservedObject var session: Session
  var body: some View {
    Button(session.undo.last.map { "Rückgängig · " + $0.menuTitle } ?? "Dateiaktion rückgängig") {
      session.reverse(redoing: false)
    }.keyboardShortcut("z", modifiers: [.command, .option])
      .disabled(session.undo.isEmpty || session.operation != nil)
    Button(session.redo.last.map { "Wiederholen · " + $0.menuTitle } ?? "Dateiaktion wiederholen") {
      session.reverse(redoing: true)
    }.keyboardShortcut("z", modifiers: [.command, .option, .shift])
      .disabled(session.redo.isEmpty || session.operation != nil)
    if let batch = session.undo.last, batch.blocked {
      Button("Offene Rückgängig-Schritte aus Verlauf entfernen …") {
        session.discardPrompt = Session.HistoryDiscard(
          redoing: false, id: batch.id, count: batch.steps.count)
      }.disabled(session.operation != nil)
    }
    if let batch = session.redo.last, batch.blocked {
      Button("Offene Wiederholen-Schritte aus Verlauf entfernen …") {
        session.discardPrompt = Session.HistoryDiscard(
          redoing: true, id: batch.id, count: batch.steps.count)
      }.disabled(session.operation != nil)
    }
  }
}
struct BrowserWindow: View {
  let initial: URL?
  @StateObject var s = Session()
  @ObservedObject var settings = Settings.shared
  @SceneStorage("session.v1") var saved: Data?
  @SceneStorage("window.key.v1") var windowKey: String?
  @State private var persistenceKey: String?
  @State var trashHistory = false
  @State var restored = false
  @State var persist: Task<Void, Never>?
  @State var visibility: NavigationSplitViewVisibility = .all
  @AppStorage("restoreFolders") var restoreFolders = true
  @AppStorage("showHidden") private var storedHidden = false
  @State private var testHidden = false
  @State private var receivingFavorite = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var hidden: Bool { hiddenPreference.wrappedValue }
  private var hiddenPreference: Binding<Bool> {
    Storage.profileOverride == nil ? $storedHidden : $testHidden
  }

  private var currentFolder: URL { s.tab(s.state.side).history.current }
  @ToolbarContentBuilder private var windowToolbar: some ToolbarContent {
    ToolbarItem(placement: .primaryAction) {
      Button {
        NotificationCenter.default.post(name: .findFiles, object: s)
      } label: {
        Label("Dateien suchen", systemImage: "magnifyingglass").labelStyle(.titleAndIcon)
      }
      .help("Dateien suchen (⌘F)")
      .accessibilityLabel("Dateien suchen")
    }
    ToolbarItemGroup(placement: .automatic) {
      Button {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.17)) { s.toggleSplit() }
      } label: {
        Label("Zweiter Bereich", systemImage: "rectangle.split.2x1")
      }
      .help(s.state.split ? "Zweiten Bereich ausblenden" : "Zweiten Bereich einblenden")
      .accessibilityAddTraits(s.state.split ? .isSelected : [])
      Button {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.17)) {
          s.state.inspector.toggle()
        }
      } label: {
        Label("Inspektor", systemImage: "sidebar.trailing")
      }
      .help(s.state.inspector ? "Inspektor ausblenden" : "Inspektor einblenden")
      .accessibilityAddTraits(s.state.inspector ? .isSelected : [])
      Menu {
        SettingsLink { Label("Erscheinungsbild …", systemImage: "paintpalette") }
        Divider()
        Toggle("Letzte Ordner beim Start öffnen", isOn: $restoreFolders)
          .disabled(Storage.profileOverride != nil)
        Text("Wiederhergestellte Ordner werden beim Start gelesen.")
      } label: {
        Label("Startverhalten", systemImage: "gearshape")
      }
      Toggle(isOn: hiddenPreference) { Label("Versteckte Dateien", systemImage: "eye") }.help(
        "Versteckte Dateien einblenden")
    }
  }

  var body: some View {
    NavigationSplitView(columnVisibility: $visibility) {
      List {
        Section {
          ForEach(settings.favorites, id: \.self) { u in
            place(u, "star", favorite: true).contextMenu {
              Button("Aus Favoriten entfernen") { settings.toggleFavorite(u) }
              Button("Nach oben") { settings.moveFavorite(u, by: -1) }
                .disabled(settings.favorites.first == u)
              Button("Nach unten") { settings.moveFavorite(u, by: 1) }
                .disabled(settings.favorites.last == u)
            }
          }.onMove { settings.favorites.move(fromOffsets: $0, toOffset: $1) }
          Button(settings.isFavorite(currentFolder) ? "Aus Favoriten entfernen" : "Zu Favoriten hinzufügen",
            systemImage: settings.isFavorite(currentFolder) ? "star.slash" : "star.badge.plus") {
            settings.toggleFavorite(currentFolder)
          }
          .listRowBackground(receivingFavorite ? Contour.accent.opacity(0.18) : nil)
          .onDrop(of: [UTType.fileURL], isTargeted: $receivingFavorite, perform: favoriteDrop)
        } header: {
          Text("Favoriten").foregroundStyle(.secondary)
            .onDrop(of: [UTType.fileURL], isTargeted: nil, perform: favoriteDrop)
        }
        Section("Orte") {
          place(FileManager.default.homeDirectoryForCurrentUser, "house")
          ForEach(SidebarPlace.allCases, id: \.self) { kind in
            place(
              kind.url(in: FileManager.default.homeDirectoryForCurrentUser), kind.sidebarSymbol,
              label: kind.rawValue)
          }
        }
        Section {
          Button("Papierkorbverlauf", systemImage: "trash") { trashHistory = true }
        }
        Section("Ordnerbaum") {
          TreeBranch(
            url: URL(fileURLWithPath: "/"),
            currentPath: s.tab(s.state.side).history.current.standardizedFileURL.path,
            select: { s.navigate($0, s.state.side) })
        }
        Section { VolumePlaces { s.navigate($0, s.state.side) } }

      }
      .listStyle(.sidebar)
      .navigationSplitViewColumnWidth(min: 165, ideal: settings.appearance.sidebarWidth, max: 330)
    } detail: {
      VStack(spacing: 0) {
        if restored {
          HSplitView {
            BrowserPane(s: s, p: 0, hidden: hidden).frame(minWidth: 290)
            if s.state.split { BrowserPane(s: s, p: 1, hidden: hidden).frame(minWidth: 290) }
          }
        }
        if let op = s.operation {
          Divider()
          HStack {
            ProgressView().controlSize(.small)
            Text(op).lineLimit(1)
            Spacer()
            if s.worker != nil { Button("Abbrechen") { s.cancel() } }
          }.padding(7)
        }
        if s.needsRecovery {
          Divider()
          HStack {
            Label("Dateiaufträge zur Prüfung", systemImage: "exclamationmark.circle")
            Spacer()
            Button("Wiederherstellung öffnen") { s.showRecovery = true }
          }.padding(7)
        }
      }
    }
    .frame(minWidth: 660, minHeight: 370)
    .toolbar { windowToolbar }
    .environment(\.navigatorDensity, settings.appearance.density)
    .preferredColorScheme(settings.appearance.scheme.colorScheme)
    .accentColor(settings.appearance.accent.color)
    .tint(settings.appearance.accent.color)
    .navigationTitle("Navigator")
    .focusedSceneValue(\.navigatorSession, s)
    .task { await s.refreshRecovery() }
    .onAppear {
      guard !restored else { return }
      let first = !settings.initialWindowClaimed
      settings.initialWindowClaimed = true
      let isolated = Storage.profileOverride != nil
      let generatedKey = first ? "first" : UUID().uuidString
      let restoreKey = isolated ? generatedKey : windowKey ?? generatedKey
      persistenceKey = restoreKey
      if !isolated { windowKey = restoreKey }
      s.newTabAppearance = settings.appearance
      var fresh = s.state
      if let initial { fresh = WindowState(initial) }
      fresh.inspector = settings.appearance.initialInspector
      for index in fresh.panes.indices {
        fresh.panes[index].tab.mode = settings.appearance.initialMode
        fresh.panes[index].tab.zoom = settings.appearance.iconSize
      }
      s.state = fresh
      if initial == nil, (restoreFolders || isolated) && !CommandLine.arguments.contains("--folder") {
        if !isolated, let saved, let decoded = WindowState.restored(from: saved) {
          s.state = decoded
        } else if let archive = try? Storage.database.values("windows.v1")[restoreKey],
          let decoded = WindowState.restored(from: archive)
        {
          s.state = decoded
        }
      }
      restored = true
    }
    .onChange(of: settings.appearance) { s.newTabAppearance = settings.appearance }
    .onReceive(s.$state) { v in
      if restored {
        if Storage.profileOverride == nil { saved = try? JSONEncoder().encode(v) }
        persist?.cancel()
        persist = Task {
          try? await Task.sleep(for: .milliseconds(350))
          if !Task.isCancelled { saveSession(v) }
        }
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) {
      _ in
      settings.flush()
      saveSession(s.state)
    }
    .onDisappear {
      s.cancel()
      persist?.cancel()
      saveSession(s.state)
    }
    .sheet(isPresented: $trashHistory) { TrashHistory(session: s) }
    .sheet(isPresented: $s.showRecovery) {
      RecoveryView(engine: s.engine) { Task { await s.refreshRecovery() } }
    }
    .confirmationDialog(
      "Offene Schritte aus Verlauf entfernen?",
      isPresented: Binding(
        get: { s.discardPrompt != nil }, set: { if !$0 { s.discardPrompt = nil } }),
      titleVisibility: .visible, presenting: s.discardPrompt
    ) { request in
      Button("Aus Verlauf entfernen") {
        s.discardBlockedBatch(redoing: request.redoing, id: request.id)
      }
    } message: { request in
      Text(
        "\(request.count) Verlaufsschritte werden entfernt. Die Dateien bleiben an ihren aktuellen Orten."
      )
    }
    .sheet(item: $s.conflict) { issue in
      VStack(alignment: .leading, spacing: 14) {
        Label("Name bereits vergeben", systemImage: "doc.on.doc").font(.headline)
        Text("Quelle").font(.caption)
        Text(issue.source.path).textSelection(.enabled)
        Text("Vorhandenes Ziel").font(.caption)
        Text(issue.target.path).textSelection(.enabled)
        HStack {
          Button("Abbrechen") { s.resolve(.stop) }
          Button("Überspringen") { s.resolve(.skip) }
          Button("Beide behalten") { s.resolve(.keep) }
        }
      }.padding(22).frame(minWidth: 410).interactiveDismissDisabled()
    }
    .onReceive(settings.$persistenceError) {
      if let e = $0 { s.message = "Speichern fehlgeschlagen: " + e }
    }
    .alert(
      "Navigator",
      isPresented: Binding(get: { s.message != nil }, set: { if !$0 { s.message = nil } })
    ) {
      Button("OK") { s.message = nil }
    } message: {
      Text(s.message ?? "")
    }
  }
  func saveSession(_ state: WindowState) {
    guard restored, let persistenceKey else { return }
    do { try Storage.database.put(state, bucket: "windows.v1", key: persistenceKey) } catch {
      s.message = error.localizedDescription
    }
  }
  private func favoriteDrop(_ providers: [NSItemProvider]) -> Bool {
    let valid = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
    for provider in valid {
      provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
        guard let data, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL,
          let info = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
          info.isDirectory == true, info.isPackage != true
        else { return }
        Task { @MainActor in
          if !settings.isFavorite(url) { settings.toggleFavorite(url) }
        }
      }
    }
    return !valid.isEmpty
  }

  func place(_ url: URL, _ symbol: String, label: String? = nil, favorite: Bool = false) -> some View {
    let selected =
      s.tab(s.state.side).history.current.standardizedFileURL.path
      == url.standardizedFileURL.path
    return Button {
      s.navigate(url, s.state.side)
    } label: {
      Label {
        Text(label ?? ContourLayout.folderTitle(url)).lineLimit(1)
          .fontWeight(selected ? .semibold : .regular)
      } icon: {
        if favorite, let key = settings.favoriteIcons[url.standardizedFileURL.path],
          settings.slots[key]?.icon != nil || settings.slots[key]?.tint != nil
        {
          IconImage(url: url, layoutKey: key, directory: true).frame(width: 16, height: 16)
        } else {
          Image(systemName: symbol).foregroundStyle(Contour.accent)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, settings.appearance.density.inset / 2)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .listRowBackground(
      selected ? RoundedRectangle(cornerRadius: 7).fill(Contour.accent.opacity(0.15)) : nil
    )
    .accessibilityAddTraits(selected ? .isSelected : [])
    .help(url.path)
  }
}

extension SidebarPlace {
  fileprivate var sidebarSymbol: String {
    switch self {
    case .desktop: "display"
    case .documents: "doc.on.doc"
    case .downloads: "arrow.down.circle"
    case .pictures: "photo"
    case .music: "music.note"
    case .movies: "film"
    }
  }
}

struct TreeBranch: View {
  let url: URL
  let currentPath: String
  let select: (URL) -> Void
  var layoutKey: String? = nil
  @State var expanded = false
  @State var items: [Entry] = []
  @State var error: String?
  var body: some View {
    DisclosureGroup(isExpanded: $expanded) {
      ForEach(items) { item in
        TreeBranch(url: item.url, currentPath: currentPath, select: select, layoutKey: item.layoutKey)
      }
      if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
    } label: {
      Button {
        select(url)
      } label: {
        Label {
          Text(url.path == "/" ? "Macintosh HD" : url.lastPathComponent)
        } icon: {
          if let layoutKey {
            IconImage(url: url, layoutKey: layoutKey, directory: true).frame(width: 16, height: 16)
          } else {
            Image(systemName: "internaldrive")
          }
        }
        .lineLimit(1)
        .fontWeight(url.standardizedFileURL.path == currentPath ? .semibold : .regular)
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(url.standardizedFileURL.path == currentPath ? .isSelected : [])
      .help(url.path)
    }
    .task(id: expanded) {
      guard expanded else { return }
      do {
        let u = url
        let worker = Task.detached { try DirectoryReader.read(u).filter(\.directory) }
        let v = try await withTaskCancellationHandler(
          operation: { try await worker.value }, onCancel: { worker.cancel() })
        if !Task.isCancelled {
          items = v
          error = nil
        }
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }
}

private struct VolumePlaces: View {
  let choose: (URL) -> Void
  @State private var expanded = false
  @State private var urls: [URL] = []
  var body: some View {
    DisclosureGroup("Volumes", isExpanded: $expanded) {
      ForEach(urls, id: \.path) { u in
        Button {
          choose(u)
        } label: {
          Label(u.path == "/" ? "/" : u.lastPathComponent, systemImage: "externaldrive")
        }.buttonStyle(.plain)
      }
    }.task(id: expanded) {
      guard expanded else { return }
      let found = await Task.detached {
        FileManager.default.mountedVolumeURLs(
          includingResourceValuesForKeys: [], options: .skipHiddenVolumes) ?? []
      }.value
      if !Task.isCancelled { urls = found }
    }
  }
}
