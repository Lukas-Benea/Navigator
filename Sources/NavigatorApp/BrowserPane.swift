import QuickLook
import SwiftUI
import UniformTypeIdentifiers

#if SWIFT_PACKAGE
  import NavigatorCore
#endif

struct BrowserPane: View {
  @ObservedObject var s: Session
  let p: Int, hidden: Bool
  @StateObject var listing = Listing()
  @ObservedObject var settings = Settings.shared
  @State var name = ""
  @State var action = ""
  @State var renameURL: URL?
  @State var renameGroup: [RenameCandidate] = []
  @State var renameIdentity: ObjectIdentity?
  @State var creationFolder: URL?
  @State var creationIdentity: ObjectIdentity?
  @State var nameError: String?
  @State var tagSelection: TagSelection?
  @State var preview: URL?
  var filter: String { tab.quickFilter ?? "" }
  private var quickFilter: Binding<String> {
    Binding(get: { filter }, set: { s.state.panes[p].tab.quickFilter = $0.isEmpty ? nil : $0 })
  }
  @State private var searchFocusRequest = 0
  @State private var fileDragging = false
  @State private var showFolderFilter = false
  @State private var showIconSize = false
  @FocusState private var folderFilterFocused: Bool
  @State private var groupEditor = false
  @State private var groupTitle = ""
  @State private var editingGroup: UUID?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State var choices: ItemChoices?
  @State private var paneWidth: CGFloat = 0
  @State private var compactInspector = false
  @State private var hasLoadedFolder = false
  @FocusState private var paneFocused: Bool
  @FocusState private var emptyFocused: Bool
  @FocusState private var nameFocused: Bool
  @Environment(\.openWindow) var openWindow
  var tab: TabState { s.tab(p) }
  var iconOptions: Binding<IconOptions> {
    Binding(
      get: { tab.resolvedIconOptions },
      set: { s.state.panes[p].tab.iconOptions = $0 })
  }
  var folderBoard: FolderBoard {
    listingIsCurrent ? listing.boardKey.flatMap { settings.boards[$0] } ?? FolderBoard() : FolderBoard()
  }
  var arrangement: IconArrangement { folderBoard.arrangement ?? iconOptions.wrappedValue.arrangement }
  var arranging: Bool { arrangement != .automatic && !fileDragging && tab.mode == .icons }
  var boardPositions: [String: BoardPoint] {
    if let positions = folderBoard.positions { return positions }
    guard listingIsCurrent, let key = listing.boardKey else { return [:] }
    return settings.legacyBoardPositions(folderKey: key)
  }
  @discardableResult func saveBoard(_ board: FolderBoard) -> Bool {
    guard listingIsCurrent, let key = listing.boardKey else { return false }
    return settings.saveBoard(board, key: key)
  }
  @discardableResult func editBoard(remember: Bool = true, _ edit: (inout FolderBoard) -> Void) -> Bool {
    var board = folderBoard
    edit(&board)
    guard board != folderBoard else { return false }
    if remember {
      var prior = folderBoard
      prior.checkpoint(boardPositions, presentation: boardPresentation)
      prior.groups = board.groups
      prior.memberships = board.memberships
      prior.grouping = board.grouping
      prior.groupedPositions = board.groupedPositions
      prior.collapsed = board.collapsed
      board = prior
    }
    return saveBoard(board)
  }
  private var boardPresentation: BoardPresentation {
    BoardPresentation(options: effectiveIconOptions, zoom: tab.zoom)
  }
  var order: ListOrder { tab.listOrder ?? ListOrder() }

  private var searchBinding: Binding<TabSearch> {
    let id = tab.id
    return Binding(
      get: {
        s.state.panes[p].tabs.first { $0.id == id }?.search
          ?? TabSearch(scope: settings.appearance.searchScope)
      },
      set: { updated in
        guard let index = s.state.panes[p].tabs.firstIndex(where: { $0.id == id }) else { return }
        s.state.panes[p].tabs[index].search = updated
      })
  }
  var searching: Bool { tab.search?.visible == true }

  func showSearch() {
    showFolderFilter = false
    s.state.side = p
    if !searching {
      var search = searchBinding.wrappedValue
      if tab.search == nil { search.includeHidden = hidden }
      search.visible = true
      searchBinding.wrappedValue = search
    }
    searchFocusRequest += 1
  }

  private func closeSearch() {
    var search = searchBinding.wrappedValue
    search.visible = false
    searchBinding.wrappedValue = search
  }

  var folder: URL { tab.history.current }
  var other: URL { s.tab(1 - p).history.current }
  var listingIsCurrent: Bool { listing.folder?.path == folder.path && listing.hidden == hidden }
  var listedEntries: [Entry] { listingIsCurrent ? listing.entries : [] }
  var entries: [Entry] {
    filter.isEmpty
      ? listedEntries
      : listedEntries.filter { $0.name.localizedCaseInsensitiveContains(filter) }
  }
  var selection: Binding<Set<URL>> {
    Binding(
      get: {
        Set(selected)
      },
      set: {
        s.state.side = p
        s.state.panes[p].tab.selection = $0
      })
  }
  var selected: [URL] {
    let selection = tab.selection
    guard !selection.isEmpty else { return [] }
    return entries.lazy.map(\.url).filter(selection.contains).sorted { $0.path < $1.path }
  }
  private var inspecting: Bool { s.state.inspector && s.state.side == p }
  private var inspectorWidth: CGFloat? { ContourLayout.inspectorWidth(for: paneWidth) }

  private var paneContents: some View {
    VStack(spacing: 0) {
      VStack(spacing: 0) {
        if s.state.panes[p].tabs.count > 1 { tabs }
        PathBar(s: s, p: p, compact: paneWidth < 505) {
          if !searching { paneActions }
          else if s.state.panes[p].tabs.count == 1 { newTabButton }
        }
      }.modifier(ContourShelf())
      if searching {
        SearchPanel(
          root: folder, names: listedEntries.prefix(3_000).map(\.name), state: searchBinding,
          focusRequest: searchFocusRequest, close: closeSearch,
          open: { item in
            if item.directory { closeSearch() }
            open(item)
          }, reveal: revealSearchEntry,
          openLocation: { s.newTab($0.url.deletingLastPathComponent(), p) },
          quickLook: { preview = $0 }, actions: { AnyView(menu($0)) },
          fileActions: { actionContext(for: $0, searchResult: true) }
        )
        .id(tab.id)
        .frame(maxHeight: .infinity)
        .transition(reduceMotion ? .identity : .opacity)
      } else {
        fileArea
        footer
      }
    }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: searching)
    .onGeometryChange(for: CGFloat.self) {
      $0.size.width
    } action: {
      paneWidth = $0
    }
    .onChange(of: inspectorWidth != nil) { if inspectorWidth != nil { compactInspector = false } }
    .onChange(of: inspecting) { if !inspecting { compactInspector = false } }
  }

  private var tabs: some View {
    let items = s.state.panes[p].tabs
    let titles = ContourLayout.tabTitles(items.map { $0.history.current })
    return HStack(spacing: 4) {
      ScrollViewReader { proxy in
        ScrollView(.horizontal) {
          HStack(spacing: 5) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
              tabControl(item, title: titles[index]).id(item.id)
            }
          }
          .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
        .onAppear { proxy.scrollTo(tab.id, anchor: .center) }
        .onChange(of: tab.id) { proxy.scrollTo(tab.id, anchor: .center) }
      }
      newTabButton
    }
    .padding(.horizontal, 8)
    .padding(.top, 3)
    .overlay(alignment: .bottom) { Divider().opacity(0.6).allowsHitTesting(false) }
  }

  private var newTabButton: some View {
    Button {
      s.newTab(folder, p)
    } label: {
      Image(systemName: "plus.rectangle")
    }.buttonStyle(ContourButtonStyle())
      .accessibilityLabel("Neuer Tab").help("Neuer Tab (⌘T)")
  }

  private func tabControl(_ item: TabState, title: String) -> some View {
    let active = item.id == tab.id
    let path = item.history.current
    return HStack(spacing: 1) {
      Button {
        s.state.side = p
        s.state.panes[p].active = item.id
      } label: {
        Label {
          Text(title)
            .lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: ContourLayout.tabTitleWidth(for: paneWidth), alignment: .leading)
        } icon: {
          Image(systemName: active ? "folder.fill" : "folder")
        }
      }
      .buttonStyle(ContourButtonStyle(selected: active))
      .accessibilityLabel(title)
      .accessibilityAddTraits(active ? .isSelected : [])
      .help(path.path)
      if active, s.state.panes[p].tabs.count > 1 {
        Button {
          s.close(p)
        } label: {
          Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
        }
        .buttonStyle(ContourButtonStyle())
        .accessibilityLabel("Tab schließen")
        .help("Tab schließen")
      }
    }
    .background(active ? Contour.activeTab : .clear, in: RoundedRectangle(cornerRadius: 8))
    .overlay {
      if active {
        RoundedRectangle(cornerRadius: 8).strokeBorder(Contour.rule).allowsHitTesting(false)
      }
    }
    .contextMenu {
      Button("Tab nach links") { shift(item.id, -1) }.disabled(
        s.state.panes[p].tabs.first?.id == item.id)
      Button("Tab nach rechts") { shift(item.id, 1) }.disabled(
        s.state.panes[p].tabs.last?.id == item.id)
    }
    .modifier(FileCopyTarget(folder: path, session: s))
  }

  private var paneActions: some View {
    let expanded = paneWidth >= 690
    return HStack(spacing: 3) {
      Menu {
        viewPicker
      } label: {
        if expanded { Label(tab.mode.rawValue, systemImage: tab.mode.icon) }
        else { Image(systemName: tab.mode.icon) }
      }
      .menuStyle(.borderlessButton).fixedSize()
      .accessibilityLabel("Dateiansicht").help("Dateiansicht: " + tab.mode.rawValue)
      if expanded {
        if tab.mode == .icons {
          Menu { iconConfiguration } label: { Image(systemName: "slider.horizontal.3") }
            .menuStyle(.borderlessButton).fixedSize()
            .accessibilityLabel("Symboloptionen").help("Anordnung, Größe und Miniaturen")
          Button { fileDragging.toggle() } label: {
            Image(systemName: fileDragging ? "arrow.up.and.down.and.arrow.left.and.right" : "tray.and.arrow.up")
          }
          .buttonStyle(ContourButtonStyle(selected: fileDragging))
          .accessibilityLabel(transferModeTitle).help(transferModeTitle)
          .disabled(arrangement == .automatic)
          Button { showIconSize.toggle() } label: { Image(systemName: "textformat.size") }
            .buttonStyle(ContourButtonStyle()).accessibilityLabel("Symbolgröße").help("Symbolgröße")
            .popover(isPresented: $showIconSize, arrowEdge: .top) { iconSizeControl }
        }
        Menu { groupingMenu } label: { Image(systemName: "rectangle.3.group") }
          .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Gruppieren nach")
          .help("Gruppieren nach")
        Menu { creationMenu } label: { Image(systemName: "plus.circle") }
          .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Erstellen").help("Erstellen")
      } else {
        Menu {
          if s.state.panes[p].tabs.count == 1 {
            Button("Neuer Tab", systemImage: "plus.rectangle") { s.newTab(folder, p) }
          }
          Menu("Gruppieren nach", systemImage: "rectangle.3.group") { groupingMenu }
          if tab.mode == .icons {
            Menu("Symboloptionen", systemImage: "slider.horizontal.3") { iconConfiguration }
            Button(transferModeTitle, systemImage: "tray.and.arrow.up") { fileDragging.toggle() }
              .disabled(arrangement == .automatic)
            Button("Symbolgröße …", systemImage: "textformat.size") { showIconSize = true }
          }
          Menu("Erstellen", systemImage: "plus.circle") { creationMenu }
        } label: { Image(systemName: "ellipsis.circle") }
          .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Weitere Dateiwerkzeuge")
          .help("Gruppieren, Symbole und neue Dateien")
          .popover(isPresented: $showIconSize, arrowEdge: .top) { iconSizeControl }
      }
      folderFilterButton
      if expanded && s.state.panes[p].tabs.count == 1 { newTabButton }
    }
  }

  private var transferModeTitle: String {
    fileDragging ? "Symbole anordnen" : "Dateien per Drag & Drop übertragen"
  }

  private var viewPicker: some View {
    Picker("Ansicht", selection: Binding(get: { tab.mode }, set: { mode in
      withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
        s.state.panes[p].tab.mode = mode
      }
    })) {
      ForEach(Mode.allCases, id: \.self) { mode in
        Label(mode.rawValue, systemImage: mode.icon).tag(mode)
      }
    }
  }

  private var iconSizeControl: some View {
    VStack(alignment: .leading, spacing: 7) {
      Text("Symbolgröße").font(.callout.weight(.semibold))
      HStack {
        Slider(value: Binding(get: { tab.zoom }, set: { s.state.panes[p].tab.zoom = $0 }),
          in: 32...120).accessibilityLabel("Symbolgröße")
        Text("\(Int(tab.zoom.rounded())) pt").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
      }
    }.padding(12).frame(width: 218)
  }

  private var folderFilterButton: some View {
    Button {
      s.state.side = p
      showFolderFilter.toggle()
    } label: {
      Image(systemName: filter.isEmpty ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
    }
    .buttonStyle(ContourButtonStyle(selected: !filter.isEmpty))
    .accessibilityLabel("Aktuellen Ordner filtern")
    .accessibilityValue(filter.isEmpty ? "Kein Filter" : filter)
    .help(filter.isEmpty ? "Aktuellen Ordner filtern (⌥⌘F)" : "Ordnerfilter: " + filter)
    .popover(isPresented: $showFolderFilter, arrowEdge: .top) {
      HStack(spacing: 6) {
        TextField("Namen in diesem Ordner filtern", text: quickFilter)
          .textFieldStyle(.roundedBorder).accessibilityLabel("Aktuellen Ordner nach Namen filtern")
          .focused($folderFilterFocused).onSubmit { showFolderFilter = false }
          .onExitCommand { showFolderFilter = false }
        Button {
          quickFilter.wrappedValue = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
        }.buttonStyle(ContourButtonStyle()).accessibilityLabel("Ordnerfilter löschen")
          .disabled(filter.isEmpty)
      }
      .padding(11).frame(width: 264)
      .task { folderFilterFocused = true }
    }
  }

  private var fileArea: some View {
    HStack(spacing: 0) {
      ZStack {
        if !listingIsCurrent {
          ProgressView()
        } else if let error = listing.error {
          ContentUnavailableView {
            Label("Ordner nicht lesbar", systemImage: "folder.badge.questionmark")
          } description: {
            Text(error)
          } actions: {
            Button("Erneut laden") { listing.load(folder, hidden: hidden) }
          }
        } else if listing.loading && listing.entries.isEmpty {
          ProgressView()
        } else if entries.isEmpty {
          Label(filter.isEmpty ? "Leerer Ordner" : "Keine Treffer", systemImage: "folder")
            .font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .focusable().focusEffectDisabled().focused($emptyFocused)
            .onTapGesture { emptyFocused = true }
        } else {
          content
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .focusedValue(\.fileActions, actionContext)
      .onCopyCommand { selected.map { NSItemProvider(object: $0 as NSURL) } }
      .onPasteCommand(of: [.fileURL]) { _ in paste() }
      if inspecting, let width = inspectorWidth {
        Divider()
        inspector.frame(width: width)
      }
    }
    .contextMenu {
      creationMenu
      Button("Einsetzen") { paste() }.disabled(!writableFolder)
      Button("Ordner erneut laden") { listing.load(folder, hidden: hidden, reset: false) }
      if tab.mode == .icons { Menu("Symboloptionen") { iconConfiguration } }
    }
    .modifier(FileCopyTarget(folder: folder, session: s, enabled: writableFolder))
  }

  private var inspector: some View {
    PreviewInspector(items: selected, revision: listing.revision, quickLook: { preview = $0 },
      entry: selected.count == 1 ? entries.first { $0.url == selected.first } : nil)
  }

  private var status: some View {
    HStack(spacing: 5) {
      if settings.appearance.showStatus {
        Text(filter.isEmpty
          ? "\(listedEntries.count) Objekte · \(selected.count) ausgewählt"
          : "\(entries.count) von \(listedEntries.count) sichtbar · \(selected.count) ausgewählt")
          .lineLimit(1).foregroundStyle(.secondary)
      }
      if settings.appearance.showSelectionSize, !tab.selection.isEmpty {
        let sizes = entries.filter { tab.selection.contains($0.url) }.compactMap(\.size)
        if !sizes.isEmpty {
          let bytes = sizes.reduce(Int64(0)) { total, size in total > Int64.max - size ? Int64.max : total + size }
          Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
            .monospacedDigit().foregroundStyle(.secondary)
            .help("Gesamtgröße ausgewählter Dateien")
        }
      }
      if tab.mode == .icons, arrangement != .automatic {
        Label(fileDragging ? "Dateiübertragung" : arrangement.label,
          systemImage: fileDragging ? "tray.and.arrow.up" : "arrow.up.and.down.and.arrow.left.and.right")
          .lineLimit(1).foregroundStyle(.secondary)
      }
      if inspecting, inspectorWidth == nil {
        Button {
          compactInspector.toggle()
        } label: {
          Image(systemName: "sidebar.trailing")
        }
        .buttonStyle(ContourButtonStyle(selected: compactInspector))
        .accessibilityLabel("Vorschauinspektor öffnen")
        .help("Vorschauinspektor öffnen")
        .popover(isPresented: $compactInspector, arrowEdge: .bottom) {
          inspector.frame(width: 300, height: 430)
        }
      }
    }
  }

  private var footer: some View {
    VStack(spacing: 0) {
      Divider()
      if s.state.split {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 9) {
            status.fixedSize()
            Spacer(minLength: 0)
            transferControls.fixedSize()
          }
          VStack(alignment: .leading, spacing: 3) {
            status
            transferControls.frame(maxWidth: .infinity, alignment: .trailing)
          }
        }
      } else {
        HStack {
          status
          Spacer()
        }
      }
    }
    .font(.caption)
    .padding(.horizontal, 10)
    .padding(.vertical, 5)
    .background(Contour.shelf)
  }

  private var transferControls: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 4) {
        transferTarget.fixedSize()
        transferButtons.fixedSize()
      }
      VStack(alignment: .trailing, spacing: 3) {
        transferTarget
        transferButtons
      }
    }
  }

  private var transferTarget: some View {
    Label("Nach " + ContourLayout.folderTitle(other), systemImage: "arrow.right")
      .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
      .help(other.path)
  }

  private var transferButtons: some View {
    let selection = tab.selection
    let items = selection.isEmpty ? [] : entries.filter { selection.contains($0.url) }
    let ready =
      listingIsCurrent && s.operation == nil && s.worker == nil
      && ContourLayout.showsTransfer(source: folder, target: other)
    let target = ContourLayout.folderTitle(other)
    return HStack(spacing: 4) {
      Button {
        executeTransfer(items.map(\.url), .copy, other)
      } label: {
        Label("Kopieren", systemImage: "plus.square.on.square")
      }
      .buttonStyle(ContourButtonStyle(prominent: s.state.side == p))
      .disabled(!ready || items.isEmpty || items.contains { $0.readable == false })
      .accessibilityLabel("Nach " + target + " kopieren")
      .help("Kopieren nach " + other.path)
      Button {
        executeTransfer(items.map(\.url), .move, other)
      } label: {
        Label("Verschieben", systemImage: "arrow.right.to.line")
      }
      .buttonStyle(ContourButtonStyle())
      .disabled(!ready || !canChange(items))
      .accessibilityLabel("Nach " + target + " verschieben")
      .help("Verschieben nach " + other.path)
    }
    .fixedSize(horizontal: true, vertical: false)
  }

  private var interactivePane: some View {
    paneContents.overlay(alignment: .topLeading) {
      if s.state.split, s.state.side == p {
        Capsule().fill(Contour.accent.opacity(0.80))
          .frame(width: 3, height: 18).padding(.top, 8).padding(.leading, 2)
          .allowsHitTesting(false)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(s.state.split ? (p == 0 ? "Linker Bereich" : "Rechter Bereich") : "Dateibereich")
    .accessibilityValue(s.state.side == p ? "Aktiv" : "")
    .focused($paneFocused)
    .onChange(of: paneFocused) { _, focused in if focused { s.state.side = p } }
    .onChange(of: emptyFocused) { _, focused in if focused { s.state.side = p } }
    .simultaneousGesture(TapGesture().onEnded { s.state.side = p })
    .task(id: folder.path + "|" + String(hidden)) {
      let phase = hasLoadedFolder ? "Navigation und Ordneransicht" : "Fensterstart und Ordneransicht"
      hasLoadedFolder = true
      listing.load(folder, hidden: hidden, phase: phase)
    }
    .onChange(of: tab.mode) { fileDragging = false }
    .onChange(of: arrangement) { fileDragging = false }
    .onDisappear { listing.stop() }
    .onChange(of: tab.id) {
      showFolderFilter = false
      showIconSize = false
      fileDragging = false
      preview = nil
      compactInspector = false
    }
    .onChange(of: folder) {
      preview = nil
      fileDragging = false
    }
    .onChange(of: listing.revision) {
      guard listingIsCurrent else { return }
      selectionWithoutFocus(listing.entries)
      let favoritePaths = Set(settings.favorites.map { $0.standardizedFileURL.path })
      for entry in listing.entries where entry.directory && favoritePaths.contains(entry.url.standardizedFileURL.path) {
        if settings.slots[entry.layoutKey]?.icon != nil || settings.slots[entry.layoutKey]?.tint != nil {
          settings.rememberFavoriteIcon(entry.url, key: entry.layoutKey)
        }
      }
    }
  }

  var body: some View {
    interactivePane
      .alert(editingGroup == nil ? "Neue visuelle Gruppe" : "Gruppe umbenennen",
        isPresented: $groupEditor) {
        TextField("Gruppenname", text: $groupTitle)
        Button("Abbrechen", role: .cancel) {}
        Button("Speichern") { saveGroupTitle() }
      } message: {
        Text("Visuelle Gruppen werden in Navigator gespeichert. Dateien bleiben in ihrem Ordner.")
      }
      .quickLookPreview($preview)
      .onReceive(NotificationCenter.default.publisher(for: .filterFolder)) { n in
        guard n.object as? Session === s, s.state.side == p else { return }
        if searching { closeSearch() }
        showFolderFilter = true
      }
      .onReceive(NotificationCenter.default.publisher(for: .findFiles)) { n in
        if n.object as? Session === s, s.state.side == p { showSearch() }
      }
      .sheet(item: $tagSelection) { request in
        TagEditor(originals: request.originals, engine: s.engine) { listing.changed(folder) }
      }
      .sheet(item: $choices) { choice in
        VStack(alignment: .leading, spacing: 12) {
          Text(choice.title).font(.headline)
          if choice.options.isEmpty {
            Text("Keine Einträge verfügbar.").foregroundStyle(.secondary)
          }
          List(choice.options, id: \.self) { value in
            Button(choice.label(value)) {
              choices = nil
              choice.perform(value)
            }.buttonStyle(.plain)
          }
          HStack {
            Spacer()
            Button("Schließen") { choices = nil }.keyboardShortcut(.cancelAction)
          }
        }.padding(16).frame(width: 390, height: 310)
      }
      .sheet(isPresented: Binding(get: { !action.isEmpty }, set: { if !$0 { action = "" } })) {
        VStack(alignment: .leading, spacing: 14) {
          Text(action).font(.headline)
          TextField(renameGroup.isEmpty ? "Name" : "Basisname", text: $name)
            .focused($nameFocused).onSubmit { commit() }
          if !renameGroup.isEmpty {
            Text("Navigator nummeriert die Auswahl und behält Dateiendungen bei.")
              .font(.caption).foregroundStyle(.secondary)
            ForEach(renameGroup.indices.prefix(4), id: \.self) { index in
              let item = renameRequest(index)
              LabeledContent(item.source.lastPathComponent, value: item.name)
                .lineLimit(1).font(.caption)
            }
            if renameGroup.count > 4 {
              Text("\(renameGroup.count - 4) weitere Objekte")
                .font(.caption).foregroundStyle(.secondary)
            }
          }
          if let nameError { Text(nameError).font(.caption).foregroundStyle(.secondary) }
          HStack {
            Spacer()
            Button("Abbrechen") { action = "" }.keyboardShortcut(.cancelAction)
            Button("Bestätigen") { commit() }.keyboardShortcut(.defaultAction)
          }
        }.padding(20).frame(width: 340)
          .task {
            await Task.yield()
            nameFocused = true
          }
      }
  }
  func selectionWithoutFocus(_ list: [Entry]) {
    let ids = Set(list.map(\.url))
    let keep = tab.selection.intersection(ids)
    if keep != tab.selection { s.state.panes[p].tab.selection = keep }
  }
  @ViewBuilder var content: some View {
    switch tab.mode {
    case .list: itemList(order.sorted(entries))
    case .columns:
      let parent = folder.deletingLastPathComponent()
      let grandparent = parent.deletingLastPathComponent()
      ViewThatFits(in: .horizontal) {
        HSplitView {
          if folder.path != "/", grandparent.path != parent.path {
            FolderColumn(
              folder: grandparent, highlighted: parent, session: s, hidden: hidden,
              choose: { s.navigate($0, p) }
            ).frame(minWidth: 110, idealWidth: 145)
          }
          if folder.path != "/" {
            FolderColumn(
              folder: parent, highlighted: folder, session: s, hidden: hidden,
              choose: { s.navigate($0, p) }
            ).frame(minWidth: 115, idealWidth: 150)
          }
          itemList(order.sorted(entries)).frame(minWidth: 170)
        }.frame(minWidth: folder.path == "/" ? 170 : grandparent.path != parent.path ? 400 : 285)
        HSplitView {
          if folder.path != "/" {
            FolderColumn(
              folder: parent, highlighted: folder, session: s, hidden: hidden,
              choose: { s.navigate($0, p) }
            ).frame(minWidth: 100, idealWidth: 125)
          }
          itemList(order.sorted(entries)).frame(minWidth: 140)
        }
      }
    case .gallery:
      GalleryView(
        allEntries: order.sorted(entries), board: folderBoard, revision: listing.revision,
        selection: selection, session: s, open: open,
        toggleGroup: toggleGroup,
        groupMenu: { AnyView(groupActions($0)) },
        groupDrop: { id in groupDropReceiver(id: id, folderKey: listing.boardKey) },
        menu: { AnyView(menu($0)) }
      )
      .id(tab.id)
    case .icons:
      let options = effectiveIconOptions
      IconBoard(
        entries: options.sorted(entries), zoom: tab.zoom, arrange: arranging,
        revision: listing.revision,
        options: options, folderBoard: folderBoard, positions: boardPositions,
        save: { _ = saveBoard($0) }, groupMenu: { AnyView(groupActions($0)) },
        selection: selection, session: s,
        open: open,
        menu: { entry in AnyView(menu(entry)) }
      )
      .id(BoardIdentity(tab: tab.id, folder: folder))
    }
  }

  private struct BoardIdentity: Hashable {
    let tab: UUID
    let folder: URL
  }

  func itemList(_ rows: [Entry]) -> some View {
    GeometryReader { geometry in
      let columns = ContourLayout.ListColumns(width: geometry.size.width)
      VStack(spacing: 0) {
        listHeader(columns)
        ScrollViewReader { reader in
          List(selection: selection) {
            ForEach(EntrySection.sections(rows, board: folderBoard)) { section in
              if section.title.isEmpty {
                ForEach(section.entries) { listRow($0, columns: columns) }
              } else {
                Section {
                  if !folderBoard.collapsed.contains(section.id) {
                    ForEach(section.entries) { listRow($0, columns: columns) }
                  }
                } header: {
                  Button {
                    toggleGroup(section.id)
                  } label: {
                    Label(section.title + " · " + section.entries.count.formatted(),
                      systemImage: folderBoard.collapsed.contains(section.id) ? "chevron.right" : "chevron.down")
                      .font(.caption.weight(.semibold))
                  }.buttonStyle(.plain)
                    .accessibilityValue(folderBoard.collapsed.contains(section.id) ? "Eingeklappt" : "Ausgeklappt")
                    .contextMenu { groupActions(section.id) }
                    .modifier(VisualGroupTarget(enabled: folderBoard.grouping == .custom,
                      receive: groupDropReceiver(id: section.id, folderKey: listing.boardKey)))
                }
              }
            }
          }
          .listStyle(.inset)
          .environment(\.defaultMinListRowHeight, settings.appearance.density.rowHeight)
          .draggableFiles(selection.wrappedValue)
          .onChange(of: tab.selection) { _, sel in
            if let anchor = tab.anchor, sel.contains(anchor) { return }
            s.state.panes[p].tab.anchor = rows.first { sel.contains($0.url) }?.url
          }
          .onAppear { if let u = tab.anchor { reader.scrollTo(u) } }
          .onChange(of: listing.revision) { if let u = tab.anchor { reader.scrollTo(u) } }
          .onChange(of: tab.id) { if let u = tab.anchor { reader.scrollTo(u) } }
        }
      }
    }
  }

  private func listRow(_ entry: Entry, columns: ContourLayout.ListColumns) -> some View {
    HStack(spacing: 8) {
      ItemThumbnail(entry: entry, imagesOnly: true, revision: listing.revision).frame(width: 21, height: 21)
      Text(entry.displayName(showExtensions: settings.appearance.showExtensions))
        .font(.system(size: settings.appearance.textSize))
        .lineLimit(1).truncationMode(.middle)
        .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 9) {
        if columns.date {
          Text(entry.modified?.formatted(date: .abbreviated, time: .omitted) ?? "–")
            .lineLimit(1).frame(width: 77, alignment: .trailing)
        }
        if columns.size { fileSize(entry) }
      }.font(.caption).monospacedDigit().foregroundStyle(.secondary)
    }
    .contentShape(Rectangle()).tag(entry.url).id(entry.url)
    .onTapGesture(count: 2) { open(entry) }
    .contextMenu { menu(entry) }.draggable(containerItemID: entry.url)
    .modifier(FileCopyTarget(folder: entry.url, session: s, enabled: entry.directory))
    .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 2, trailing: 12))
  }

  private func setOrder(_ field: IconOrder) {
    var next = order
    next.toggle(field)
    s.state.panes[p].tab.listOrder = next
  }

  private func sortHeading(_ title: String, field: IconOrder) -> some View {
    Button {
      setOrder(field)
    } label: {
      HStack(spacing: 4) {
        Text(title).lineLimit(1)
        if order.field == field {
          Image(systemName: order.ascending ? "chevron.up" : "chevron.down").font(.caption2)
        }
      }
    }
    .buttonStyle(.borderless)
    .foregroundStyle(order.field == field ? Contour.accent : Color.secondary)
    .accessibilityLabel("Sortieren nach " + field.rawValue)
    .accessibilityValue(
      order.field == field ? (order.ascending ? "Aufsteigend" : "Absteigend") : "")
  }

  private func listHeader(_ columns: ContourLayout.ListColumns) -> some View {
    HStack(spacing: 9) {
      sortHeading("Name", field: .name)
      if !columns.date {
        Menu {
          Button("Nach Änderungsdatum sortieren") { setOrder(.date) }
          if !columns.size { Button("Nach Größe sortieren") { setOrder(.size) } }
        } label: {
          Image(systemName: "arrow.up.arrow.down")
        }
        .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Weitere Sortierung")
      }
      Spacer(minLength: 0)
      if columns.date {
        sortHeading("Geändert", field: .date).frame(width: 77, alignment: .trailing)
      }
      if columns.size {
        sortHeading("Größe", field: .size).frame(width: 55, alignment: .trailing)
      }
    }
    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
    .padding(.horizontal, 20).frame(height: 30)
    .modifier(ContourShelf())
  }

  private func fileSize(_ entry: Entry) -> some View {
    Text(entry.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "–")
      .lineLimit(1).frame(width: 55, alignment: .trailing)
  }

  private var effectiveIconOptions: IconOptions {
    var value = iconOptions.wrappedValue
    value.arrangement = arrangement
    return value
  }

  @ViewBuilder private var iconConfiguration: some View {
    Picker("Anordnung", selection: Binding(get: { arrangement }, set: { mode in
      changeBoardArrangement(mode)
    })) {
      ForEach(IconArrangement.allCases) { Text($0.label).tag($0) }
    }
    Picker("Reihenfolge", selection: iconOptions.order) {
      ForEach(IconOrder.allCases) { Text($0.rawValue).tag($0) }
    }
    Menu("Gruppierung") { groupingMenu }
    Divider()
    Toggle("Dateinamen anzeigen", isOn: iconOptions.labels)
    Toggle("Miniaturen anzeigen", isOn: iconOptions.thumbnails)
    Divider()
    Button("Aufräumen") {
      changeBoardArrangement(.free, clearing: true)
    }
    Button("Am Raster ausrichten") {
      changeBoardArrangement(.grid)
    }
    Button("Automatisch sortieren") {
      changeBoardArrangement(.automatic)
    }
    if let version = folderBoard.retainedFreeLayout {
      Button("Letzte freie Anordnung wiederherstellen") { restoreBoard(version) }
    }
    Menu("Gespeicherte Anordnungen") {
      ForEach(Array(folderBoard.recoverableLayouts.enumerated()), id: \.element.id) { index, version in
        Button("\(index + 1) · \(version.arrangement.label) · \(version.savedAt.formatted(date: .abbreviated, time: .standard))") {
          restoreBoard(version)
        }
      }
    }.disabled(folderBoard.recoverableLayouts.isEmpty)
    Button("Standardanordnung wiederherstellen") {
      guard changeBoardArrangement(.free, clearing: true) else { return }
      iconOptions.wrappedValue = IconOptions()
      s.state.panes[p].tab.zoom = settings.appearance.iconSize
    }
  }

  @discardableResult private func changeBoardArrangement(_ mode: IconArrangement, clearing: Bool = false) -> Bool {
    editBoard(remember: false) {
      $0.changeArrangement(
        mode, current: boardPositions, replacement: clearing ? [:] : nil,
        presentation: boardPresentation)
    }
  }

  private func restoreBoard(_ version: BoardVersion) {
    let restored = editBoard(remember: false) {
      $0.restore(version, current: boardPositions, presentation: boardPresentation)
    }
    if restored, let saved = version.presentation {
      iconOptions.wrappedValue = saved.options
      s.state.panes[p].tab.zoom = min(120, max(32, saved.zoom))
    }
  }

  @ViewBuilder private var groupingMenu: some View {
    Picker("Gruppieren nach", selection: Binding(
      get: { folderBoard.grouping ?? EntryGrouping.none },
      set: { mode in editBoard { $0.grouping = mode } }
    )) {
      ForEach(EntryGrouping.allCases) { Text($0.rawValue).tag($0) }
    }
    Button("Neue visuelle Gruppe …") {
      groupTitle = ""
      editingGroup = nil
      groupEditor = true
    }
    .disabled(listing.boardKey == nil)
  }

  private func toggleGroup(_ id: String) {
    let closing = !folderBoard.collapsed.contains(id)
    editBoard(remember: false) {
      if closing { $0.collapsed.insert(id) } else { $0.collapsed.remove(id) }
    }
    if closing, let section = EntrySection.sections(entries, board: folderBoard).first(where: { $0.id == id }) {
      s.state.panes[p].tab.selection.subtract(section.entries.map(\.url))
    }
  }

  private func groupDropReceiver(id: String, folderKey: String?) -> @MainActor ([URL]) -> Void {
    { urls in
      guard let folderKey, listingIsCurrent, listing.boardKey == folderKey,
        folderBoard.grouping == .custom
      else { return }
      let group = UUID(uuidString: id)
      guard id == "unassigned" || folderBoard.groups.contains(where: { $0.id == group }) else { return }
      let paths = Set(urls.map { $0.standardizedFileURL.path })
      let keys = listedEntries.filter { paths.contains($0.url.standardizedFileURL.path) }.map(\.layoutKey)
      guard !keys.isEmpty else { return }
      editBoard { board in
        for key in keys { board.memberships[key] = group }
      }
    }
  }

  @ViewBuilder private func groupActions(_ id: String) -> some View {
    if let groupID = UUID(uuidString: id),
      let index = folderBoard.groups.firstIndex(where: { $0.id == groupID })
    {
      Button("Gruppe umbenennen …") {
        editingGroup = groupID
        groupTitle = folderBoard.groups[index].title
        groupEditor = true
      }
      Button("Gruppe nach oben") { editBoard { $0.groups.swapAt(index, index - 1) } }
        .disabled(index == 0)
      Button("Gruppe nach unten") { editBoard { $0.groups.swapAt(index, index + 1) } }
        .disabled(index + 1 == folderBoard.groups.count)
      Button("Gruppe auflösen") { editBoard { $0.removeGroup(groupID) } }
    }
  }

  private func saveGroupTitle() {
    let title = groupTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else { return }
    editBoard { board in
      if let editingGroup, let index = board.groups.firstIndex(where: { $0.id == editingGroup }) {
        board.groups[index].title = title
      } else {
        board.groups.append(VisualGroup(title))
      }
      board.grouping = .custom
    }
  }

  private func revealSearchEntry(_ item: Entry) {
    guard s.navigate(item.url.deletingLastPathComponent(), p) else { return }
    selection.wrappedValue = [item.url]
    s.state.panes[p].tab.anchor = item.url
    closeSearch()
  }
  func shift(_ id: UUID, _ offset: Int) {
    guard let i = s.state.panes[p].tabs.firstIndex(where: { $0.id == id }),
      s.state.panes[p].tabs.indices.contains(i + offset)
    else { return }
    s.state.panes[p].tabs.swapAt(i, i + offset)
  }
  func open(_ entry: Entry) {
    if entry.directory {
      s.navigate(entry.url, p)
    } else if !NSWorkspace.shared.open(entry.url) {
      s.message = "Öffnen fehlgeschlagen: " + entry.name
    }
  }

}
