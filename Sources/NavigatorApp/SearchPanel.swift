import SwiftUI

#if SWIFT_PACKAGE
  import NavigatorCore
#endif

struct SearchPanel: View {
  let root: URL
  let names: [String]
  @Binding var state: TabSearch
  let focusRequest: Int
  let close: () -> Void
  let open: (Entry) -> Void
  let reveal: (Entry) -> Void
  let openLocation: (Entry) -> Void
  let quickLook: (URL) -> Void
  let actions: (Entry) -> AnyView
  let fileActions: ([Entry]) -> FileActionContext

  @ObservedObject private var settings = Settings.shared
  @State private var advanced = false
  @State private var request: SearchRequest?
  @State private var report: SearchReport?
  @State private var pendingInput: Task<Void, Never>?
  @State private var requestedInput: SubmittedSearch?
  @State private var suggestionIndex: Int?
  @State private var selectedSuggestion: String?
  private var picked: URL? { state.selectedResult }
  private var collapsed: Set<String> { state.collapsedResultGroups ?? [] }
  @State private var displayedVolume: URL?
  @State private var error: String?
  @State private var running = false
  @State private var cancelled = false
  @State private var showSave = false
  @State private var saveTitle = ""
  @State private var spotlightUnavailable = false
  @State private var panelWidth: CGFloat = 0
  @FocusState private var focused: Bool
  @FocusState private var resultsFocused: Bool

  private struct Draft: Equatable {
    let filters: SearchCriteria
    let scope: SearchScope
    let roots: [URL]
    let minimum: String
    let maximum: String
    let hidden: Bool
    let literal: Bool
  }

  private struct SearchRequest: Hashable {
    let id = UUID()
    let definition: SubmittedSearch
    var scope: SearchScope { definition.scope }
    var filters: SearchCriteria { definition.filters }
    var hidden: Bool { definition.includeHidden }
    var indexed: Bool { scope == .mac }
  }

  private var currentFolder: URL { state.anchoredRoot ?? root }
  private var scopeLabel: String {
    switch state.scope {
    case .volume:
      guard let displayedVolume else { return "Volume wird ermittelt …" }
      return displayedVolume.path == "/" ? "Startvolume" : ContourLayout.folderTitle(displayedVolume)
    case .custom:
      if state.searchFolders.count == 1, let path = state.searchFolders.first {
        return ContourLayout.folderTitle(path)
      }
      return state.searchFolders.isEmpty ? "Ordner wählen …" : "\(state.searchFolders.count) Ordner"
    default: return ContourLayout.folderTitle(currentFolder)
    }
  }
  private var volumeLookup: URL? { state.scope == .volume ? currentFolder : nil }

  private var draft: Draft {
    .init(filters: state.criteria, scope: state.scope,
      roots: state.scope == .custom ? state.searchFolders : [currentFolder],
      minimum: state.minimum, maximum: state.maximum, hidden: state.includeHidden,
      literal: state.literal == true)
  }
  private var interpretation: NaturalSearchInterpretation? {
    guard state.literal != true else { return nil }
    var filters = state.criteria
    filters.minimumBytes = try? parseSize(state.minimum)
    filters.maximumBytes = try? parseSize(state.maximum)
    return NaturalSearch.interpret(filters)
  }
  private var resultCriteria: SearchCriteria {
    request?.filters ?? requestedInput?.filters ?? state.criteria
  }
  private var suggestions: [String] {
    guard interpretation?.clarification == nil,
      interpretation?.filters.isEmpty != false, state.literal != true else { return [] }
    return FileSearch.suggestions(names + settings.searchHistory.recent, typing: state.criteria.name)
  }
  private var query: Binding<String> {
    Binding(get: { state.criteria.name }, set: {
      state.criteria.name = $0
      state.literal = nil
    })
  }

  var body: some View {
    VStack(spacing: 0) {
      searchBar
      scopeBar
      interpretationNotice
      if focused && interpretation?.clarification == nil && (report == nil || !suggestions.isEmpty) { shortcuts }
      Divider()
      results
      if let report { notes(report) }
    }
    .background(Contour.canvas)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { panelWidth = $0 }
    .task {
      focused = true
      if let submitted = state.submitted, state.executed {
        running = true
        requestedInput = submitted
        request = SearchRequest(definition: submitted)
      } else {
        start(record: false)
      }
    }
    .task(id: volumeLookup) {
      displayedVolume = nil
      guard let location = volumeLookup else { return }
      let volume = await Task.detached(priority: .utility) {
        try? location.resourceValues(forKeys: [.volumeURLKey]).volume
      }.value
      if !Task.isCancelled { displayedVolume = volume }
    }
    .onChange(of: focusRequest) { focused = true }
    .onChange(of: draft) { scheduleLiveSearch() }
    .onDisappear { pendingInput?.cancel() }
    .task(id: request) {
      guard let request else { return }
      await run(request)
    }
    .onChange(of: root) { close() }
    .onExitCommand { close() }
    .alert("Suche speichern", isPresented: $showSave) {
      TextField("Name", text: $saveTitle)
      Button("Abbrechen", role: .cancel) {}
      Button("Speichern") {
        let title = saveTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
          var saved = state
          saved.anchoredRoot = currentFolder
          saved.selectedResult = nil
          saved.submitted = nil
          saved.executed = false
          settings.searchHistory.saved.append(.init(title: title, search: saved))
        }
      }
    }
  }

  private var searchBar: some View {
    HStack(spacing: 8) {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass").foregroundStyle(Contour.accent).accessibilityHidden(true)
        TextField("Name, Typ oder Zeitraum", text: query)
          .textFieldStyle(.plain).font(.system(size: 16))
          .accessibilityLabel("Dateien suchen")
          .accessibilityHint("Pfeil nach unten wechselt zu Suchvorschlägen oder Treffern.")
          .focused($focused).onSubmit { submitFromField() }
          .onKeyPress(.downArrow) { moveFromField(by: 1) }
          .onKeyPress(.upArrow) { moveFromField(by: -1) }
        if !state.criteria.name.isEmpty {
          Button {
            query.wrappedValue = ""
            clearResults()
            focused = true
          } label: { Image(systemName: "xmark.circle.fill") }
            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Suchtext löschen")
        }
      }
      .padding(.horizontal, 10).padding(.vertical, 8)
      .background(.background, in: RoundedRectangle(cornerRadius: 9))
      .overlay {
        RoundedRectangle(cornerRadius: 9)
          .strokeBorder(focused ? Contour.accent.opacity(0.65) : Contour.rule)
          .allowsHitTesting(false)
      }
      Button { start() } label: {
        if panelWidth >= 360 { Label("Suchen", systemImage: "return") }
        else { Image(systemName: "return") }
      }.accessibilityLabel("Suchen")
        .buttonStyle(ContourButtonStyle(prominent: true))
        .help("Suche ausführen")
      Button(action: close) { Image(systemName: "xmark") }
        .buttonStyle(ContourButtonStyle()).help("Suche schließen")
        .accessibilityLabel("Suche schließen")
    }
    .padding(.horizontal, 13).padding(.vertical, 9)
    .background(Contour.shelf)
  }

  private var scopeBar: some View {
    HStack(spacing: 7) {
      Picker("Suchbereich", selection: Binding(get: { state.scope }, set: {
        state.scope = $0
        state.anchoredRoot = nil
        clearResults()
      })) {
        ForEach(SearchScope.allCases) { Text($0.rawValue).tag($0) }
      }
      .labelsHidden().accessibilityLabel("Suchbereich").fixedSize()
      if state.scope == .custom {
        Button(action: chooseFolder) {
          Label(scopeLabel, systemImage: "folder").lineLimit(1)
        }.buttonStyle(ContourButtonStyle())
          .help(state.searchFolders.isEmpty ? "Suchordner auswählen" : state.searchFolders.map(\.path).joined(separator: "\n"))
      } else if state.scope != .mac {
        Text(scopeLabel).lineLimit(1)
          .font(.caption).foregroundStyle(.secondary)
          .help(state.scope == .volume ? displayedVolume?.path ?? "Aktuelles Laufwerk" : currentFolder.path)
      }
      Spacer(minLength: 0)
      Button { advanced.toggle() } label: {
        if panelWidth >= 380 { Label("Filter", systemImage: "line.3.horizontal.decrease") }
        else { Image(systemName: "line.3.horizontal.decrease") }
      }
      .buttonStyle(ContourButtonStyle(selected: advanced || !chips.isEmpty))
      .accessibilityLabel("Suchfilter").help("Suchfilter")
      .popover(isPresented: $advanced, arrowEdge: .bottom) { filterForm }
      Menu {
        Picker("Sortieren", selection: $state.sort) {
          ForEach(SearchSort.allCases) { Text($0.rawValue).tag($0) }
        }
        Picker("Gruppieren", selection: $state.grouping) {
          ForEach(EntryGrouping.allCases.filter { $0 != .custom }) { Text($0.rawValue).tag($0) }
        }
      } label: { Image(systemName: "arrow.up.arrow.down") }
      .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Suchergebnisse sortieren und gruppieren")
      Menu {
        Button("Aktuelle Suche speichern …") {
          saveTitle = state.criteria.name.isEmpty ? "Dateisuche" : state.criteria.name
          showSave = true
        }.disabled(state.criteria.isEmpty && state.minimum.isEmpty && state.maximum.isEmpty)
        if !settings.searchHistory.saved.isEmpty {
          Section("Gespeicherte Suchen") {
            ForEach(settings.searchHistory.saved) { saved in
              Menu(saved.title) {
                Button("Öffnen") {
                  clearResults()
                  state = saved.search
                  state.visible = true
                  start()
                }
                Button("Entfernen") { settings.searchHistory.saved.removeAll { $0.id == saved.id } }
              }
            }
          }
        }
        if !settings.searchHistory.recent.isEmpty {
          Section("Letzte Suchbegriffe") {
            ForEach(settings.searchHistory.recent, id: \.self) { query in
              Button(query) { self.query.wrappedValue = query; start() }
            }
            Button("Suchverlauf löschen") { settings.searchHistory.recent = [] }
          }
        }
      } label: { Image(systemName: "bookmark") }
      .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Suchverlauf und gespeicherte Suchen")
    }
    .padding(.horizontal, 13).padding(.bottom, 7)
    .background(Contour.shelf)
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if !chips.isEmpty {
        ScrollView(.horizontal) {
          HStack(spacing: 6) {
            ForEach(chips) { chip in
              Button {
                chip.clear()
                focused = true
              } label: {
                Label(chip.title, systemImage: "xmark").font(.caption)
                  .padding(.horizontal, 8).padding(.vertical, 4)
                  .background(Contour.accent.opacity(0.14), in: Capsule())
              }.buttonStyle(.plain).accessibilityLabel(chip.title + " entfernen")
            }
            if interpretation?.filters.isEmpty == false && interpretation?.clarification == nil {
              Button("Wörtlich suchen") { state.literal = true; start() }
                .buttonStyle(ContourButtonStyle())
            }
            if chips.contains(where: { !$0.id.hasPrefix("inferred-") }) {
              Button("Manuelle Filter zurücksetzen", action: resetFilters)
                .buttonStyle(ContourButtonStyle())
            }
          }.padding(.horizontal, 13)
        }.scrollIndicators(.hidden).padding(.bottom, 4).background(Contour.shelf)
      }
    }
  }

  private struct FilterChip: Identifiable {
    let id: String
    let title: String
    let clear: () -> Void
    init(_ id: String, _ title: String, _ clear: @escaping () -> Void) {
      self.id = id
      self.title = title
      self.clear = clear
    }
  }

  private var chips: [FilterChip] {
    let criteria = state.criteria
    var filters: [FilterChip] = []
    if criteria.kind != .any { filters.append(.init("type", criteria.kind.rawValue) { state.criteria.kind = .any }) }
    if !criteria.extensions.isEmpty {
      filters.append(.init("ext", criteria.extensions.map { "." + $0 }.joined(separator: ", ")) {
        state.criteria.suffixes = ""
      })
    }
    if !state.minimum.isEmpty { filters.append(.init("min", "Ab " + state.minimum + " MiB") { state.minimum = "" }) }
    if !state.maximum.isEmpty { filters.append(.init("max", "Bis " + state.maximum + " MiB") { state.maximum = "" }) }
    if criteria.dateFrom != nil || criteria.dateBefore != nil {
      filters.append(.init("modified", "Geändert") {
        state.criteria.dateFrom = nil
        state.criteria.dateBefore = nil
      })
    }
    if criteria.otherDateFrom != nil || criteria.otherDateBefore != nil {
      filters.append(.init("created", "Erstellt") {
        state.criteria.otherDateFrom = nil
        state.criteria.otherDateBefore = nil
      })
    }
    if !criteria.tagNames.isEmpty {
      filters.append(.init("tags", "Tags · " + criteria.tagNames.joined(separator: ", ")) { state.criteria.tags = "" })
    }
    if !criteria.contentTerm.isEmpty {
      filters.append(.init("content", "Inhalt · " + criteria.contentTerm) { state.criteria.content = "" })
    }
    if state.includeHidden {
      filters.append(.init("hidden", "Versteckte Dateien") { state.includeHidden = false })
    }
    for filter in interpretation?.filters ?? [] {
      filters.append(.init("inferred-" + filter.phrase, filter.title) {
        query.wrappedValue = NaturalSearch.removing(filter.phrase, from: query.wrappedValue)
      })
    }
    return filters
  }

  @ViewBuilder private var interpretationNotice: some View {
    if let notice = interpretation?.clarification {
      VStack(alignment: .leading, spacing: 5) {
        Label(notice, systemImage: "questionmark.circle").font(.callout)
          .fixedSize(horizontal: false, vertical: true)
        HStack {
          if let suggestion = interpretation?.suggestedQuery {
            Button("Ab 100 MB suchen") { query.wrappedValue = suggestion; start() }
              .buttonStyle(ContourButtonStyle(prominent: true))
          }
          Button("Wörtlich suchen") { state.literal = true; start() }
            .buttonStyle(ContourButtonStyle())
        }
      }
      .padding(.horizontal, 13).padding(.bottom, 7)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Contour.shelf)
    } else if state.literal == true {
      Button("Wörtliche Suche · Interpretation einschalten") {
        state.literal = nil
        focused = true
      }.buttonStyle(ContourButtonStyle())
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 13).padding(.bottom, 5).background(Contour.shelf)
    }
  }

  private var shortcuts: some View {
    ScrollViewReader { reader in
      ScrollView(.horizontal) {
        HStack(spacing: 7) {
          if !suggestions.isEmpty {
            ForEach(suggestions, id: \.self) { suggestion in
              Button(suggestion) { applySuggestion(suggestion) }
                .buttonStyle(ContourButtonStyle(selected: suggestion == selectedSuggestion))
                .accessibilityAddTraits(suggestion == selectedSuggestion ? .isSelected : [])
                .id(suggestion)
            }
          } else if state.criteria.isEmpty {
            shortcut("PDFs von letzter Woche", image: "doc")
            shortcut("Bilder größer als 10 MB", image: "photo")
            shortcut("Dateien von gestern", image: "calendar")
          }
        }.padding(.horizontal, 12).padding(.vertical, 5)
      }.scrollIndicators(.hidden)
        .onChange(of: selectedSuggestion) { _, selected in
          if let selected { reader.scrollTo(selected, anchor: .center) }
        }
    }
  }

  private func shortcut(_ query: String, image: String) -> some View {
    Button { self.query.wrappedValue = query; start() } label: { Label(query, systemImage: image) }
      .buttonStyle(ContourButtonStyle())
  }

  private func applySuggestion(_ suggestion: String) {
    query.wrappedValue = suggestion
    if names.contains(suggestion) { state.literal = true }
    start()
  }

  private func submitFromField() {
    if let selectedSuggestion { applySuggestion(selectedSuggestion) }
    else { start() }
  }

  private func moveFromField(by step: Int) -> KeyPress.Result {
    let candidates = suggestions
    let next = (suggestionIndex ?? (step > 0 ? -1 : candidates.count)) + step
    if candidates.indices.contains(next) {
      suggestionIndex = next
      selectedSuggestion = candidates[next]
      return .handled
    }
    if step < 0 {
      suggestionIndex = nil
      selectedSuggestion = nil
      return .ignored
    }
    guard let entries = report?.entries, !entries.isEmpty else { return .ignored }
    let sorted = state.sort.sorted(entries, criteria: resultCriteria)
    var board = FolderBoard()
    board.grouping = state.grouping
    guard let first = EntrySection.sections(sorted, board: board)
      .first(where: { !collapsed.contains($0.id) })?.entries.first else { return .ignored }
    state.selectedResult = first.url
    suggestionIndex = nil
    selectedSuggestion = nil
    resultsFocused = true
    return .handled
  }

  @ViewBuilder private var results: some View {
    if let report, !report.entries.isEmpty {
      let sorted = state.sort.sorted(report.entries, criteria: resultCriteria)
      let selectedEntry = sorted.first { $0.url == picked }
      if panelWidth >= 470 {
        HSplitView {
          resultList(sorted).frame(minWidth: 210)
          if let selectedEntry {
            resultPreview(selectedEntry).frame(minWidth: 180, idealWidth: 250, maxWidth: 320)
          }
        }
      } else {
        VSplitView {
          resultList(sorted).frame(minHeight: 120)
          if let selectedEntry {
            resultPreview(selectedEntry).frame(minHeight: 160, idealHeight: 240)
          }
        }
      }
    } else {
      ContentUnavailableView {
        Label(running ? "Dateien werden gesucht" :
          cancelled ? "Suche abgebrochen" :
          error != nil ? "Suche nicht verfügbar" :
          report == nil ? (interpretation?.clarification == nil ? "Dateien suchen" : "Suchanfrage präzisieren") : "Keine Treffer",
          systemImage: running ? "magnifyingglass" : "doc.text.magnifyingglass")
      } description: {
        Text(error ?? (running ? "Treffer erscheinen, sobald sie gefunden werden." :
          interpretation?.clarification != nil ? "Die Suche wartet auf deine Auswahl." :
          "Wähle einen Suchbereich, gib einen Namen ein oder kombiniere mehrere Filter."))
      } actions: {
        if running {
          Button("Abbrechen", action: cancel)
        } else if spotlightUnavailable || state.scope == .mac && report?.entries.isEmpty == true {
          Button("Diesen Ordner direkt durchsuchen", action: fallbackToFolder)
          Button("Andere Suchorte wählen …", action: chooseDirectFolders)
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private func resultPreview(_ entry: Entry) -> some View {
    PreviewInspector(items: [entry.url], revision: 0, quickLook: quickLook, entry: entry)
  }

  private func resultList(_ items: [Entry]) -> some View {
    var board = FolderBoard()
    board.grouping = state.grouping
    return List(selection: $state.selectedResult) {
      ForEach(EntrySection.sections(items, board: board)) { section in
        if section.title.isEmpty {
          ForEach(section.entries) { resultRow($0) }
        } else {
          Section {
            if !collapsed.contains(section.id) {
              ForEach(section.entries) { resultRow($0) }
            }
          } header: {
            Button {
              var values = collapsed
              if values.remove(section.id) == nil {
                values.insert(section.id)
                if section.entries.contains(where: { $0.url == picked }) { state.selectedResult = nil }
              }
              state.collapsedResultGroups = values
            } label: {
              Label(section.title, systemImage: collapsed.contains(section.id) ? "chevron.right" : "chevron.down")
            }.buttonStyle(.plain)
          }
        }
      }
    }
    .listStyle(.inset)
    .focused($resultsFocused)
    .focusedValue(\.fileActions, fileActions(items.filter { $0.url == picked }))
    .onCopyCommand { picked.map { [NSItemProvider(object: $0 as NSURL)] } ?? [] }
    .environment(\.defaultMinListRowHeight, settings.appearance.density.rowHeight)
    .onKeyPress(.space) {
      guard let picked else { return .ignored }
      quickLook(picked)
      return .handled
    }
    .onKeyPress(.return) {
      guard let picked, let item = items.first(where: { $0.url == picked }) else { return .ignored }
      open(item)
      return .handled
    }
  }

  private func resultRow(_ item: Entry) -> some View {
    HStack(spacing: 9) {
      ItemThumbnail(entry: item, imagesOnly: true).frame(width: 32, height: 32)
      VStack(alignment: .leading, spacing: 3) {
        Text(highlighted(item)).font(.system(size: settings.appearance.textSize, weight: .medium))
          .lineLimit(1).truncationMode(.middle)
        Text(item.url.deletingLastPathComponent().path).font(.caption)
          .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        let metadata = [item.kindLabel,
          item.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) },
          item.modified?.formatted(date: .abbreviated, time: .omitted),
          item.tags.isEmpty ? nil : item.tags.joined(separator: ", ")].compactMap { $0 }
        Text(metadata.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: 0)
      Button { quickLook(item.url) } label: { Image(systemName: "eye") }
        .buttonStyle(ContourButtonStyle()).accessibilityLabel("Quick Look")
        .help("Übersicht öffnen")
    }
    .padding(.vertical, 4).contentShape(Rectangle()).tag(item.url)
    .onTapGesture(count: 2) { open(item) }
    .contextMenu {
      Button("Im übergeordneten Ordner anzeigen") { reveal(item) }
      Button("Speicherort in neuem Tab öffnen") { openLocation(item) }
      actions(item)
    }
  }

  private func highlighted(_ entry: Entry) -> AttributedString {
    let name = entry.displayName(showExtensions: settings.appearance.showExtensions)
    var label = AttributedString(name)
    for word in resultCriteria.words {
      var start = name.startIndex
      while start < name.endIndex,
        let range = name.range(of: word, options: [.caseInsensitive, .diacriticInsensitive],
          range: start..<name.endIndex)
      {
        if let lower = AttributedString.Index(range.lowerBound, within: label),
          let upper = AttributedString.Index(range.upperBound, within: label)
        {
          label[lower..<upper].foregroundColor = Contour.accent
          label[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
        }
        start = range.upperBound
      }
    }
    return label
  }

  private func notes(_ report: SearchReport) -> some View {
    let details = [
      "\(report.entries.count) Treffer",
      spotlightUnavailable ? error : cancelled ? "Abgebrochen · Teiltreffer" : nil,
      request?.indexed == true ? "Spotlight · nur indizierte Dateien" : nil,
      running ? "\(report.examined) Objekte geprüft" : nil,
      report.accessDenied > 0 ? "\(report.accessDenied) ohne Lesezugriff" : nil,
      report.contentSkipped > 0 ? "\(report.contentSkipped) Inhalte übersprungen" : nil,
      report.limited ? "Trefferlimit erreicht" : nil,
      report.unreadable > report.accessDenied ? "\(report.unreadable - report.accessDenied) weitere Pfade übersprungen" : nil,
    ].compactMap { $0 }
    return HStack {
      Text(details.joined(separator: " · ")).lineLimit(2)
      Spacer(minLength: 0)
      if running {
        ProgressView().controlSize(.small)
        Button("Abbrechen", action: cancel).buttonStyle(ContourButtonStyle())
      } else if spotlightUnavailable {
        Button("Ordner direkt durchsuchen", action: fallbackToFolder)
          .buttonStyle(ContourButtonStyle())
      }
    }.font(.caption).foregroundStyle(.secondary).padding(8).background(Contour.shelf)
  }

  private var filterForm: some View {
    VStack(alignment: .leading, spacing: 10) {
      Picker("Dateityp", selection: $state.criteria.kind) {
        ForEach(SearchKind.allCases) { Text($0.rawValue).tag($0) }
      }
      TextField("Endungen, z. B. pdf, docx", text: $state.criteria.suffixes)
      HStack {
        TextField("Mindestens MiB", text: $state.minimum)
        TextField("Höchstens MiB", text: $state.maximum)
      }
      dateField("Geändert ab", date: $state.criteria.dateFrom)
      dateField("Geändert bis", date: $state.criteria.dateBefore)
      dateField("Erstellt ab", date: $state.criteria.otherDateFrom)
      dateField("Erstellt bis", date: $state.criteria.otherDateBefore)
      TextField("Finder-Tags, mit Komma getrennt", text: $state.criteria.tags)
      TextField("Text im Dokument", text: $state.criteria.content)
      Toggle("Versteckte Dateien einbeziehen", isOn: $state.includeHidden)
      Toggle("Ähnliche Dateinamen finden", isOn: Binding(
        get: { state.criteria.fuzzy == true }, set: { state.criteria.fuzzy = $0 }))
      Text(state.scope == .mac
        ? "Spotlight durchsucht den Systemindex. Ausgeschlossene Orte fehlen."
        : "Inhaltssuche in Textdateien und durchsuchbaren PDFs bis 8 MiB.")
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Text("Suchoperatoren: type:pdf, ext:png, size:>10MB. Größen akzeptieren MB und MiB.")
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        Button("Filter zurücksetzen", action: resetFilters)
        Spacer()
        Button("Anwenden") { advanced = false; start() }.keyboardShortcut(.defaultAction)
      }
    }.padding(15).frame(width: 350)
  }

  private func dateField(_ title: String, date: Binding<Date?>) -> some View {
    HStack {
      Toggle(title, isOn: Binding(
        get: { date.wrappedValue != nil }, set: { date.wrappedValue = $0 ? Date() : nil }))
      Spacer()
      if date.wrappedValue != nil {
        DatePicker(title, selection: Binding(
          get: { date.wrappedValue ?? Date() }, set: { date.wrappedValue = $0 }),
          displayedComponents: .date).labelsHidden().accessibilityLabel(title)
      }
    }
  }

  private func resetFilters() {
    let name = state.criteria.name
    state.criteria = TabSearch().criteria
    state.criteria.name = name
    state.minimum = ""
    state.maximum = ""
    state.includeHidden = false
    clearResults()
  }

  private func chooseFolder() { pickFolders(startSearch: false) }
  private func chooseDirectFolders() { pickFolders(startSearch: true) }

  private func pickFolders(startSearch: Bool) {
    let picker = NSOpenPanel()
    picker.directoryURL = state.searchFolders.first ?? currentFolder
    picker.canChooseFiles = false
    picker.canChooseDirectories = true
    picker.allowsMultipleSelection = true
    picker.prompt = "Suchorte übernehmen"
    if picker.runModal() == .OK {
      state.customFolders = picker.urls
      state.customFolder = picker.urls.first
      state.scope = .custom
      clearResults()
      if startSearch { start() }
    }
  }

  private func fallbackToFolder() {
    state.scope = .tree
    state.anchoredRoot = nil
    start()
  }

  private func clearResults() {
    pendingInput?.cancel()
    request = nil
    requestedInput = nil
    report = nil
    error = nil
    running = false
    cancelled = false
    spotlightUnavailable = false
    state.selectedResult = nil
    state.executed = false
  }

  private func cancel() {
    pendingInput?.cancel()
    request = nil
    running = false
    cancelled = true
    state.executed = false
  }

  private func scheduleLiveSearch() {
    suggestionIndex = nil
    selectedSuggestion = nil
    pendingInput?.cancel()
    if let definition = try? definition(), definition == requestedInput { return }
    clearResults()
    pendingInput = Task {
      do { try await Task.sleep(for: .milliseconds(330)) } catch { return }
      guard !Task.isCancelled else { return }
      start(record: false)
    }
  }

  private func definition() throws -> SubmittedSearch? {
    guard state.scope != .custom || !state.searchFolders.isEmpty else { return nil }
    var filters = state.criteria
    filters.minimumBytes = try parseSize(state.minimum)
    filters.maximumBytes = try parseSize(state.maximum)
    let calendar = Calendar.current
    func nextDay(_ date: Date) -> Date? {
      calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date))
    }
    filters.dateFrom = filters.dateFrom.map { calendar.startOfDay(for: $0) }
    filters.dateBefore = filters.dateBefore.flatMap(nextDay)
    filters.otherDateFrom = filters.otherDateFrom.map { calendar.startOfDay(for: $0) }
    filters.otherDateBefore = filters.otherDateBefore.flatMap(nextDay)
    if state.literal == true {
      filters.fuzzy = false
      try filters.validate()
    } else {
      let interpreted = NaturalSearch.interpret(filters)
      guard interpreted.clarification == nil else { return nil }
      filters = try SearchQuery.parsed(interpreted.criteria)
    }
    guard !filters.isEmpty else { return nil }
    return SubmittedSearch(scope: state.scope, roots: draft.roots, filters: filters,
      includeHidden: state.includeHidden)
  }

  private func start(record: Bool = true) {
    if record { pendingInput?.cancel() }
    suggestionIndex = nil
    selectedSuggestion = nil
    do {
      guard let submitted = try definition() else {
        if state.scope == .custom && state.searchFolders.isEmpty && record {
          error = "Wähle einen eigenen Suchordner aus."
        }
        return
      }
      if record {
        settings.searchHistory.record(state.criteria.name)
        state.executed = true
        state.submitted = submitted
      }
      guard requestedInput != submitted || request == nil else { return }
      error = nil
      cancelled = false
      spotlightUnavailable = false
      report = nil
      state.selectedResult = nil
      running = true
      requestedInput = submitted
      request = SearchRequest(definition: submitted)
    } catch { self.error = error.localizedDescription }
  }

  private func parseSize(_ text: String) throws -> Int64? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return nil }
    guard let value = Double(trimmed.replacingOccurrences(of: ",", with: ".")), value >= 0,
      let bytes = Int64(exactly: (value * 1_048_576).rounded())
    else { throw SearchIssue.bounds }
    return bytes
  }

  private func run(_ request: SearchRequest) async {
    do {
      let job: Task<SearchReport, Error>
      if request.indexed {
        let candidates = try await SpotlightSearch.candidates(for: request.filters, root: nil) { urls, limited in
          let worker = Task.detached(priority: .utility) {
            try FileSearch.indexed(urls, root: nil, immediate: false, hidden: request.hidden,
              criteria: request.filters, indexLimited: limited)
          }
          let partial = await withTaskCancellationHandler(
            operation: { try? await worker.value }, onCancel: { worker.cancel() })
          guard self.request == request, running, let partial, !partial.entries.isEmpty else { return }
          report = partial
        }
        job = Task.detached {
          try FileSearch.indexed(candidates.urls, root: nil, immediate: false,
            hidden: request.hidden, criteria: request.filters, indexLimited: candidates.limited)
        }
      } else {
        job = Task.detached(priority: .userInitiated) {
          var roots = request.definition.roots
          if request.scope == .volume {
            guard let current = roots.first,
              let volume = try current.resourceValues(forKeys: [.volumeURLKey]).volume
            else { throw CocoaError(.fileNoSuchFile) }
            roots = [volume]
          }
          return try FileSearch.directories(roots, recursive: request.scope != .folder,
            hidden: request.hidden, criteria: request.filters) { partial in
            Task { @MainActor in
              guard self.request == request, running else { return }
              report = partial
            }
          }
        }
      }
      let result = try await withTaskCancellationHandler(
        operation: { try await job.value }, onCancel: { job.cancel() })
      guard !Task.isCancelled, self.request == request else { return }
      report = result
      running = false
    } catch {
      guard !Task.isCancelled, self.request == request else { return }
      if request.indexed {
        self.error = error.localizedDescription
        spotlightUnavailable = true
        if report?.entries.isEmpty == false { cancelled = true }
      } else {
        AccessDiagnostics.denied(error, during: "Direkte Suche")
        self.error = FileAccessMessage.describe(error, at: request.definition.roots.first ?? root)
      }
      running = false
      requestedInput = nil
      state.executed = false
    }
  }
}
