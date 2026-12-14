import Foundation
import ImageIO
import XCTest

@testable import NavigatorApp
@testable import NavigatorCore

final class AtelierSearchTests: XCTestCase {
  private func fixture() throws -> URL {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("Navigator-AtelierSearch-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    addTeardownBlock { try FileManager.default.removeItem(at: root) }
    return root
  }

  private func interpreted(_ query: String, form: SearchCriteria = .init()) -> NaturalSearchInterpretation {
    var form = form
    form.name = query
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Vienna")!
    let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 14))!
    return NaturalSearch.interpret(form, now: now, calendar: calendar)
  }

  func testNaturalSearchUsesLocalHalfOpenDatesAndPDFType() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Vienna")!
    func november(_ day: Int) -> Date? {
      calendar.date(from: DateComponents(year: 2026, month: 11, day: day))
    }
    let week = interpreted("PDFs von letzter Woche")
    XCTAssertNil(week.clarification)
    XCTAssertEqual(week.filters.map(\.title), ["PDF", "Geändert · letzte Woche"])
    let pdf = try SearchQuery.parsed(week.criteria)
    XCTAssertEqual(pdf.extensions, ["pdf"])
    XCTAssertEqual(pdf.dateFrom, november(16))
    XCTAssertEqual(pdf.dateBefore, november(23))
    XCTAssertTrue(pdf.name.isEmpty)

    let yesterday = try SearchQuery.parsed(interpreted("Dateien von gestern").criteria)
    XCTAssertEqual(yesterday.filesOnly, true)
    XCTAssertEqual(yesterday.dateFrom, november(24))
    XCTAssertEqual(yesterday.dateBefore, november(25))
    let created = interpreted("PDFs erstellt gestern")
    XCTAssertNil(created.criteria.dateFrom)
    XCTAssertEqual(created.criteria.otherDateFrom, november(24))
  }

  func testNaturalSearchCombinesTypeSizeDatesAndExplicitOperators() throws {
    let largeImage = interpreted("Bilder größer als 10 MB ext:png höchstens 20 MB")
    XCTAssertNil(largeImage.clarification)
    let image = try SearchQuery.parsed(largeImage.criteria)
    XCTAssertEqual(image.kind, .image)
    XCTAssertEqual(image.extensions, ["png"])
    XCTAssertEqual(image.minimumBytes, 10_000_001)
    XCTAssertEqual(image.maximumBytes, 20_000_000)

    let talk = interpreted("Präsentationen für Schule")
    XCTAssertEqual(talk.criteria.kind, .presentation)
    XCTAssertEqual(talk.criteria.name, "Schule")
    XCTAssertTrue(SearchKind.presentation.matches(URL(fileURLWithPath: "/Schule.key"), folder: false))
    XCTAssertEqual(NaturalSearch.removing("für Schule", from: "Präsentationen  für Schule"), "Präsentationen")
    XCTAssertEqual(NaturalSearch.removing("Bilder", from: "Bilder größer als 10 MB"), "größer als 10 MB")
    XCTAssertEqual(try SearchQuery.parsed(interpreted("Bilder ext:png size:>10MB").criteria).minimumBytes, 10_000_001)
    XCTAssertThrowsError(try SearchQuery.parsed(interpreted("PDFs ext:png").criteria))
  }

  func testNaturalSearchRequestsClarificationAndKeepsOrdinaryNames() throws {
    let vague = interpreted("Große Videos")
    XCTAssertNotNil(vague.clarification)
    XCTAssertNil(vague.criteria.minimumBytes)
    let confirmed = interpreted(try XCTUnwrap(vague.suggestedQuery))
    XCTAssertNil(confirmed.clarification)
    XCTAssertEqual(try SearchQuery.parsed(confirmed.criteria).minimumBytes, 100_000_000)
    let bounded = interpreted("Große Videos größer als 10 MB")
    XCTAssertNil(bounded.clarification)
    XCTAssertEqual(try SearchQuery.parsed(bounded.criteria).minimumBytes, 10_000_001)
    XCTAssertNotNil(interpreted("Dateien von irgendwann").clarification)
    XCTAssertNotNil(interpreted("Dateien von gestern oder vorgestern").clarification)
    XCTAssertNotNil(interpreted("Bilder größer als mehrere MB").clarification)
    XCTAssertEqual(interpreted("Bericht für Schule").criteria.name, "Bericht für Schule")
    XCTAssertEqual(interpreted("PDF-Plan").criteria.name, "PDF-Plan")
    XCTAssertTrue(interpreted("ext:png size:>10MB").filters.isEmpty)
    var form = SearchCriteria()
    form.kind = .folder
    XCTAssertNotNil(interpreted("Bilder von gestern", form: form).clarification)
  }

  func testInterpretedNameAndTypeWorkAcrossSearchFoldersWithRelevance() throws {
    let first = try fixture()
    let second = try fixture()
    let best = first.appending(path: "Schule.pptx")
    let lessSpecific = second.appending(path: "Mein Projekt Schule.key")
    let nonMatch = first.appending(path: "Schule.txt")
    for url in [best, lessSpecific, nonMatch] { try Data("Test".utf8).write(to: url) }
    let criteria = try SearchQuery.parsed(interpreted("Präsentationen für Schule").criteria)
    let direct = try FileSearch.directories([second, first], recursive: true, hidden: false, criteria: criteria)
    let indexed = try FileSearch.indexed([nonMatch, lessSpecific, best], root: nil,
      immediate: false, hidden: true, criteria: criteria, indexLimited: false)
    for report in [direct, indexed] {
      XCTAssertEqual(SearchSort.relevance.sorted(report.entries, criteria: criteria).map(\.name),
        ["Schule.pptx", "Mein Projekt Schule.key"])
    }
  }

  @MainActor func testSpotlightPrefiltersPresentationExtensionsAndBothDateFields() throws {
    let query = interpreted("Präsentationen erstellt gestern geändert heute ext:key")
    let criteria = try SearchQuery.parsed(query.criteria)
    let predicate = SpotlightSearch.predicate(for: criteria)
    let valid: [String: Any] = [
      NSMetadataItemFSNameKey: "Schule.key",
      NSMetadataItemFSCreationDateKey: try XCTUnwrap(criteria.otherDateFrom),
      NSMetadataItemFSContentChangeDateKey: try XCTUnwrap(criteria.dateFrom),
    ]
    XCTAssertTrue(predicate.evaluate(with: valid))
    var outsideDate = valid
    outsideDate[NSMetadataItemFSCreationDateKey] = try XCTUnwrap(criteria.otherDateBefore)
    XCTAssertFalse(predicate.evaluate(with: outsideDate))
  }

  func testSavedLiteralModeRoundTripsAndRemainsCompatibleWithOlderDrafts() throws {
    var state = TabSearch()
    state.criteria.name = "Große Videos"
    let oldDraft = try JSONEncoder().encode(state)
    XCTAssertNil(try JSONDecoder().decode(TabSearch.self, from: oldDraft).literal)
    state.literal = true
    let reopened = try JSONDecoder().decode(TabSearch.self, from: JSONEncoder().encode(state))
    XCTAssertEqual(reopened.literal, true)
    XCTAssertEqual(reopened.criteria.name, "Große Videos")
  }

  func testBoardLayoutRestoresBothViewsAfterReopeningDatabase() throws {
    let db = StateDatabase(try fixture().appendingPathComponent("layout.sqlite"))
    let positions = [
      "a": BoardPoint(CGPoint(x: 177, y: 240)),
      "b": BoardPoint(CGPoint(x: 253, y: 277)),
    ]
    var state = FolderBoard()
    state.groupedPositions = ["A|b": BoardPoint(CGPoint(x: 250, y: 290))]
    state.place(positions, current: [:])
    state.changeArrangement(.grid, current: positions)
    state.changeArrangement(.automatic, current: positions)
    try db.put(state, bucket: "boards.v1", key: "folder")
    let reopened = StateDatabase(db.url)
    let bytes = try XCTUnwrap(reopened.values("boards.v1")["folder"])
    var restart = try JSONDecoder().decode(FolderBoard.self, from: bytes)
    restart.restore(current: restart.positions ?? [:])
    XCTAssertEqual(restart.positions, positions)
    XCTAssertEqual(restart.groupedPositions, state.groupedPositions)
    XCTAssertEqual(restart.arrangement, .free)
    restart.changeArrangement(.free, current: positions, replacement: [:])
    XCTAssertEqual(restart.positions, [:])
    restart.restore(current: [:])
    XCTAssertEqual(restart.positions, positions)
    XCTAssertEqual(restart.groupedPositions, state.groupedPositions)
  }

  func testOriginalFreePositionsSurviveRasterEditsCleanupAndSeveralRestarts() throws {
    let db = StateDatabase(try fixture().appendingPathComponent("layout.sqlite"))
    let a = ["item": BoardPoint(CGPoint(x: 177, y: 219))]
    let b = ["item": BoardPoint(CGPoint(x: 250, y: 350))]
    let c = ["item": BoardPoint(CGPoint(x: 301, y: 442))]
    var board = FolderBoard()
    var options = IconOptions()
    options.thumbnails = false
    options.order = .size
    let theme = BoardPresentation(options: options, zoom: 93)
    let group = VisualGroup("Visuell")
    board.groups = [group]
    board.memberships["item"] = group.id
    board.grouping = .custom
    board.place(a, current: [:], presentation: theme)
    board.changeArrangement(.grid, current: a, presentation: theme)
    board.place(b, current: a)
    board.place(c, current: b)
    board.changeArrangement(.free, current: c, replacement: [:])
    board.changeArrangement(.automatic, current: [:])
    board.changeArrangement(.free, current: [:], replacement: [:])
    try db.put(board, bucket: "boards.v1", key: "folder")
    let bytes = try XCTUnwrap(StateDatabase(db.url).values("boards.v1")["folder"])
    var reopened = try JSONDecoder().decode(FolderBoard.self, from: bytes)
    let original = try XCTUnwrap(reopened.retainedFreeLayout)
    XCTAssertEqual(original.positions, a)
    XCTAssertEqual(original.presentation, theme)
    XCTAssertEqual(original.groups, [group])
    XCTAssertEqual(original.memberships, ["item": group.id])
    let raster = try XCTUnwrap(reopened.recoverableLayouts.first { $0.positions == b })
    reopened.restore(raster, current: [:])
    XCTAssertEqual(reopened.arrangement, .grid)
    XCTAssertEqual(reopened.positions, b)
    try db.put(reopened, bucket: "boards.v1", key: "folder")
    var again = try JSONDecoder().decode(FolderBoard.self,
      from: XCTUnwrap(StateDatabase(db.url).values("boards.v1")["folder"]))
    again.restore(try XCTUnwrap(again.retainedFreeLayout), current: b)
    XCTAssertEqual(again.positions, a)
    XCTAssertEqual(again.arrangement, .free)
  }

  func testBuildTenCheckpointImportsWithoutDroppingCurrentGroups() throws {
    let bytes = Data(#"{"positions":{},"previous":{"entry":{"x":135,"y":190}},"arrangement":"Raster","groups":[],"memberships":{},"collapsed":[]}"#.utf8)
    var board = try JSONDecoder().decode(FolderBoard.self, from: bytes)
    let group = VisualGroup("Weiterhin vorhanden")
    board.groups = [group]
    board.importPreviousLayout()
    board.importPreviousLayout()
    XCTAssertEqual(board.recoverableLayouts.count, 1)
    board.restore(try XCTUnwrap(board.retainedFreeLayout), current: [:])
    XCTAssertEqual(board.groups, [group])
    XCTAssertEqual(board.positions?["entry"], BoardPoint(CGPoint(x: 135, y: 190)))
  }

  func testFreeAndGridArrangementWithOverlaps() {
    let point = CGPoint(x: 155, y: 158)
    let input = [point, point, nil, CGPoint(x: 470, y: 332)]
    XCTAssertEqual(IconGrid.positions(manual: input, columns: 3, pitch: 100)[0], point)
    let grid = IconGrid.gridPositions(manual: input, columns: 3, pitch: 100)
    XCTAssertEqual(Set(grid).count, 4)
    XCTAssertEqual(grid[0], CGPoint(x: 150, y: 150))
    XCTAssertTrue(grid.allSatisfy { $0.x.truncatingRemainder(dividingBy: 100) == 50 })
    let delta = IconGrid.groupOffset(
      from: [CGPoint(x: 85, y: 103), CGPoint(x: 170, y: 155)], lead: CGPoint(x: 170, y: 155),
      requested: CGSize(width: 27, height: 42), pitch: 100, snap: false)
    XCTAssertEqual(delta, CGSize(width: 27, height: 42))
    XCTAssertNil(BoardPoint(CGPoint(x: CGFloat.infinity, y: 0)).position)
  }

  func testVisualGroupsChangeMembershipWithoutMovingFiles() throws {
    let root = try fixture()
    let document = root.appendingPathComponent("Projekt.txt")
    let folder = root.appendingPathComponent("Archiv", isDirectory: true)
    try Data("Test".utf8).write(to: document)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let entries = try DirectoryReader.read(root)
    let item = try XCTUnwrap(entries.first { $0.name == "Projekt.txt" })
    var board = FolderBoard()
    let work = VisualGroup("Arbeit")
    let archive = VisualGroup("Archiv")
    board.groups = [work, archive]
    board.grouping = .custom
    board.memberships[item.layoutKey] = work.id
    board.collapsed.insert(work.id.uuidString)
    XCTAssertEqual(EntrySection.sections(entries, board: board).map(\.title), ["Arbeit", "Archiv", "Ohne Gruppe"])
    XCTAssertEqual(EntrySection.sections(entries, board: board).first?.entries.map(\.name), ["Projekt.txt"])
    board.removeGroup(work.id)
    XCTAssertNil(board.memberships[item.layoutKey])
    XCTAssertFalse(board.collapsed.contains(work.id.uuidString))
    XCTAssertEqual(try Data(contentsOf: document), Data("Test".utf8))
    XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: root.path)), ["Projekt.txt", "Archiv"])
  }

  func testSearchToleratesOneEditAndRanksExactNamesFirst() throws {
    let root = try fixture()
    for name in ["Nordhafen.png", "Nordhfaen.png", "Nordhafen-Plan.png", "Südhafen.png", "Nordhafen.txt"] {
      try Data().write(to: root.appendingPathComponent(name))
    }
    var criteria = TabSearch().criteria
    criteria.name = "Nordhfaen"
    criteria.suffixes = "png"
    let report = try FileSearch.directory(root, recursive: false, hidden: false, criteria: criteria)
    XCTAssertEqual(SearchSort.relevance.sorted(report.entries, criteria: criteria).map(\.name),
      ["Nordhfaen.png", "Nordhafen.png", "Nordhafen-Plan.png"])
    XCTAssertTrue(FileSearch.withinOneEdit("nordhfen", in: "nordhafen-plan.png"))
    XCTAssertTrue(FileSearch.withinOneEdit("nordhaffen", in: "nordhafen.png"))
    XCTAssertFalse(FileSearch.withinOneEdit("nordxxfen", in: "nordhafen.png"))
    criteria.fuzzy = false
    XCTAssertEqual(try FileSearch.directory(root, recursive: false, hidden: false, criteria: criteria)
      .entries.map(\.name), ["Nordhfaen.png"])
  }

  func testTabSearchAndLegacyViewOptionsRoundTrip() throws {
    let root = try fixture()
    var window = WindowState(root)
    var tab = window.panes[0].tab
    var search = TabSearch(scope: .custom)
    search.visible = true
    search.customFolder = root
    search.criteria.name = "Plan"
    search.criteria.tags = "Wichtig"
    search.criteria.otherDateFrom = Date(timeIntervalSinceReferenceDate: 1_000)
    search.includeHidden = true
    tab.search = search
    let old = Data(#"{"arrangement":"Raster","order":"Name","labels":true,"snap":false,"thumbnails":false}"#.utf8)
    var options = try JSONDecoder().decode(IconOptions.self, from: old)
    XCTAssertFalse(options.thumbnails)
    options.order = .kind
    options.thumbnails = false
    tab.iconOptions = options
    window.panes[0].tab = tab
    let restored = try XCTUnwrap(WindowState.restored(from: JSONEncoder().encode(window)))
    XCTAssertEqual(restored.panes[0].tab.search, search)
    XCTAssertNil(restored.panes[1].tab.search)
    XCTAssertEqual(restored.panes[0].tab.iconOptions, options)
    let legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(options)) as? [String: Any])
    XCTAssertEqual(legacy["arrangement"] as? String, "Raster")
    XCTAssertEqual(legacy["order"] as? String, "Name")
    XCTAssertEqual(legacy["thumbnails"] as? Bool, false)
  }

  @MainActor func testAppearanceFavoritesAndFolderColorPersistInIsolatedProfile() throws {
    let root = try fixture()
    let db = StateDatabase(root.appendingPathComponent("state.sqlite"))
    let first = Settings(database: db)
    first.appearance.scheme = .dark
    first.appearance.accent = .teal
    first.appearance.density = .comfortable
    let sample = root.appendingPathComponent("Entwürfe", isDirectory: true)
    let second = root.appendingPathComponent("Archiv", isDirectory: true)
    first.toggleFavorite(sample, layoutKey: "key")
    first.toggleFavorite(second)
    first.moveFavorite(second, by: -1)
    first.searchHistory.record("Skizze")
    first.searchHistory.record("skizze")
    first.slots["key"] = Slot(size: 57, tint: FolderTone.yellow.rawValue, icon: Data([1, 2, 3]))
    first.slots["key"]?.tint = FolderTone.teal.rawValue
    first.flush()
    let reopened = Settings(database: db)
    XCTAssertEqual(reopened.appearance, first.appearance)
    XCTAssertEqual(reopened.favorites.map(\.path), [second.path, sample.path])
    XCTAssertEqual(reopened.favoriteIcons[sample.path], "key")
    XCTAssertEqual(reopened.searchHistory.recent, ["skizze"])
    XCTAssertEqual(reopened.slots["key"]?.tint, FolderTone.teal.rawValue)
    XCTAssertEqual(reopened.slots["key"]?.icon, Data([1, 2, 3]))
    XCTAssertEqual(FolderTone.allCases.count, 10)
  }

  @MainActor func testLegacyBoardIncludesHiddenAndUnlistedEntriesWhenFirstSaved() throws {
    let db = StateDatabase(try fixture().appendingPathComponent("state.sqlite"))
    try db.put(Slot(x: 177, y: 210), bucket: "layout.v1", key: "volume|folder|visible")
    try db.put(Slot(x: 267, y: 320), bucket: "layout.v1", key: "volume|folder|hidden")
    try db.put(Slot(x: 291, y: 340), bucket: "layout.v1", key: "volume|sibling|other")
    let settings = Settings(database: db)
    let prefix = "volume|folder|"
    var board = FolderBoard()
    let moved = BoardPoint(CGPoint(x: 295, y: 345))
    board.place([prefix + "visible": moved], current: settings.legacyBoardPositions(folderKey: prefix))
    settings.saveBoard(board, key: prefix)
    let positions = try XCTUnwrap(Settings(database: db).boards[prefix]?.positions)
    XCTAssertEqual(positions, [
      prefix + "visible": moved,
      prefix + "hidden": BoardPoint(CGPoint(x: 267, y: 320)),
    ])
  }

  func testOperatorsComposeWithFormAndFindOnlyMatchingFiles() throws {
    let root = try fixture()
    let expected = root.appendingPathComponent("Budget.pdf")
    let small = root.appendingPathComponent("Budget-klein.pdf")
    let wrong = root.appendingPathComponent("Budget.png")
    for (file, bytes) in [(expected, 10_000_001), (small, 10_000_000), (wrong, 10_000_001)] {
      try Data().write(to: file)
      let handle = try FileHandle(forWritingTo: file)
      try handle.truncate(atOffset: UInt64(bytes))
      try handle.close()
    }
    var form = SearchCriteria()
    form.name = "Budget type:PDF ext:pdf,png size:>10MB size:<11MB"
    form.kind = .document
    let parsed = try SearchQuery.parsed(form)
    XCTAssertEqual(parsed.words, ["Budget"])
    XCTAssertEqual(parsed.extensions, ["pdf"])
    XCTAssertEqual(parsed.minimumBytes, 10_000_001)
    XCTAssertEqual(parsed.maximumBytes, 10_999_999)
    XCTAssertEqual(try FileSearch.directory(root, recursive: false, hidden: false, criteria: parsed)
      .entries.map(\.name), ["Budget.pdf"])
    form.name = "type:pdf ext:png"
    XCTAssertThrowsError(try SearchQuery.parsed(form))
    form.name = "size:>1.25MiB"
    XCTAssertEqual(try SearchQuery.parsed(form).minimumBytes, 1_310_721)
    form.name = "size:>8Q"
    XCTAssertThrowsError(try SearchQuery.parsed(form))
    form.name = "size:1e12MB"
    XCTAssertThrowsError(try SearchQuery.parsed(form))
    form.name = "unbekannt:wort"
    XCTAssertEqual(try SearchQuery.parsed(form).words, ["unbekannt:wort"])
  }

  func testMultipleSearchFoldersDeduplicateAndSeparateSubmittedQueryFromDraft() throws {
    let parent = try fixture()
    let books = parent.appendingPathComponent("Bücher", isDirectory: true)
    try FileManager.default.createDirectory(at: books, withIntermediateDirectories: false)
    let other = try fixture()
    let missing = other.appendingPathComponent("nicht-da")
    for root in [books, other] {
      try Data().write(to: root.appendingPathComponent("Titel.txt"))
    }
    var form = SearchCriteria()
    form.name = "Titel"
    let result = try FileSearch.directories([books, parent, other, books, missing], recursive: true,
      hidden: false, criteria: form)
    XCTAssertEqual(result.entries.count, 2)
    XCTAssertEqual(Set(result.entries.map { $0.url.deletingLastPathComponent().standardizedFileURL.path }),
      [books.resolvingSymlinksInPath().standardizedFileURL.path,
        other.resolvingSymlinksInPath().standardizedFileURL.path])
    XCTAssertTrue(try FileSearch.directories([parent, other], recursive: true,
      hidden: false, criteria: form, limit: 1).limited)
    XCTAssertThrowsError(try FileSearch.directories([missing], recursive: true, hidden: false, criteria: form))
    var tab = TabSearch(scope: .custom)
    tab.customFolder = books
    XCTAssertEqual(tab.searchFolders, [books])
    tab.customFolders = [books, other]
    tab.submitted = SubmittedSearch(scope: .custom, roots: tab.searchFolders, filters: form, includeHidden: false)
    tab.criteria.name = "Noch nicht ausgeführt"
    tab.selectedResult = other.appendingPathComponent("Titel.txt")
    tab.collapsedResultGroups = ["Bücher"]
    let decoded = try JSONDecoder().decode(TabSearch.self, from: JSONEncoder().encode(tab))
    XCTAssertEqual(decoded, tab)
    XCTAssertEqual(decoded.submitted?.filters.name, "Titel")
    XCTAssertEqual(decoded.submitted?.roots, [books, other])
  }

  func testDateGroupsAreChronologicalRatherThanAlphabetical() throws {
    let root = try fixture()
    let calendar = Calendar(identifier: .gregorian)
    let current = try XCTUnwrap(calendar.date(from: DateComponents(year: 2025, month: 5, day: 20)))
    let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: current))
    let older = try XCTUnwrap(calendar.date(byAdding: .month, value: -1, to: current))
    let entries = [("Gestern", yesterday), ("Alt", older), ("Heute", current)].map { name, date in
      Entry(layoutKey: name, url: root.appendingPathComponent(name), name: name,
        directory: false, symbolicLink: false, size: nil, modified: date, created: date)
    }
    var board = FolderBoard()
    for grouping in [EntryGrouping.created, .modified] {
      board.grouping = grouping
      let sections = EntrySection.sections(entries, board: board, calendar: calendar, now: current)
      XCTAssertEqual(sections.map { $0.entries[0].name }, ["Heute", "Gestern", "Alt"])
    }
  }

  func testCutLedgerRetainsOnlyUnfinishedFiles() throws {
    let directory = try fixture()
    let first = directory.appendingPathComponent("A")
    let last = directory.appendingPathComponent("B")
    for url in [first, last] { try Data().write(to: url) }
    var cut = PendingCut(generation: 11, sources: [
      first.path: try ObjectIdentity.read(first), last.path: try ObjectIdentity.read(last),
    ])
    XCTAssertEqual(cut.unfinished(in: [first, last]), [first, last])
    cut.finish([first])
    XCTAssertEqual(cut.unfinished(in: [first, last]), [last])
    XCTAssertTrue(cut.unfinished(in: [directory, last]).isEmpty)
    cut.finish([last])
    XCTAssertTrue(cut.unfinished(in: [first, last]).isEmpty)
  }

  @MainActor func testTransferCompletionReportsOnlySuccessfulSources() async throws {
    let base = try fixture()
    let source = try fixture()
    let first = source.appendingPathComponent("A")
    let missing = source.appendingPathComponent("B")
    try Data("A".utf8).write(to: first)
    let session = Session(database: StateDatabase(base.appendingPathComponent("profile.sqlite")), initial: source)
    var completed: [URL]?
    XCTAssertTrue(session.execute([first, missing], .move, base, didComplete: { completed = $0 }))
    let job = try XCTUnwrap(session.worker)
    await job.value
    XCTAssertEqual(completed?.map(\.path), [first.path])
    XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
    XCTAssertEqual(try Data(contentsOf: base.appendingPathComponent("A")), Data("A".utf8))
  }

  func testAppearanceDecodesEarlierRecordsWithoutReplacingStoredFalseValues() throws {
    let bytes = Data(#"{"scheme":"Dunkel","accent":"Graphit","iconSize":95,"showExtensions":false,"showStatus":false,"initialInspector":true,"searchScope":"Diese Version"}"#.utf8)
    XCTAssertThrowsError(try JSONDecoder().decode(AppearancePreferences.self, from: bytes))
    let prior = Data(#"{"scheme":"Dunkel","accent":"Graphit","iconSize":95,"showExtensions":false,"showStatus":false,"initialInspector":true}"#.utf8)
    let decoded = try JSONDecoder().decode(AppearancePreferences.self, from: prior)
    XCTAssertEqual(decoded.scheme, .dark)
    XCTAssertEqual(decoded.accent, .graphite)
    XCTAssertEqual(decoded.iconSize, 95)
    XCTAssertFalse(decoded.showExtensions)
    XCTAssertFalse(decoded.showStatus)
    XCTAssertFalse(decoded.showSelectionSize)
    XCTAssertTrue(decoded.initialInspector)
    XCTAssertEqual(try JSONDecoder().decode(AppearancePreferences.self,
      from: JSONEncoder().encode(decoded)), decoded)
  }

  @MainActor func test024WriterProfileIsReadableWithoutRewritingIt() throws {
    guard let location = ProcessInfo.processInfo.environment["NAVIGATOR_024_MIGRATION_FIXTURE"]
    else { throw XCTSkip("Erzeugtes 0.2.4-Profil für den Integrationslauf erforderlich.") }
    let root = URL(fileURLWithPath: location, isDirectory: true)
    let source = root.appending(path: "Quelle", directoryHint: .isDirectory)
    let other = root.appending(path: "Ziel", directoryHint: .isDirectory)
    let styled = source.appending(path: "Farbig", directoryHint: .isDirectory)
    let db = StateDatabase(root.appending(path: "Zustand-v1.sqlite3"))
    let favorites = root.appending(path: "Favoriten-v1.json")
    let preferences = root.appending(path: "local.navigator.dateimanager.plist")
    let scene = root.appending(path: "Navigator.savedState/session.v1")
    let observed = [db.url, favorites, preferences, scene]
    let before = try observed.map { try Data(contentsOf: $0) }
    let settings = Settings(database: db)
    XCTAssertNil(settings.persistenceError)
    XCTAssertEqual(settings.favorites.map(\.path), [styled.path, other.path])
    XCTAssertEqual(settings.slots.values.first { $0.tint == "Rot" },
      Slot(x: 189, y: 281, size: 88, tint: "Rot", icon: Data([11, 12, 13])))
    let points = settings.legacyBoardPositions(folderKey: try DirectoryReader.folderKey(source))
    XCTAssertEqual(points.values.sorted { $0.x < $1.x },
      [BoardPoint(CGPoint(x: 189, y: 281)), BoardPoint(CGPoint(x: 420, y: 315))])
    let windows = try db.values("windows.v1")
    XCTAssertEqual(Set(windows.keys), ["first", "second"])
    let state = try XCTUnwrap(WindowState.restored(from: XCTUnwrap(windows["first"])))
    let left = state.panes[0].tab
    let icons = try XCTUnwrap(left.iconOptions)
    XCTAssertFalse(icons.thumbnails)
    XCTAssertFalse(icons.labels)
    XCTAssertTrue(icons.snap)
    XCTAssertEqual(icons.arrangement, .grid)
    XCTAssertEqual(icons.order, .size)
    XCTAssertEqual(left.history.current.path, source.path)
    XCTAssertEqual(left.history.forward.map(\.path), [other.path])
    XCTAssertEqual(left.zoom, 101)
    XCTAssertEqual(left.anchor?.path, styled.path)
    XCTAssertEqual(left.selection.map(\.path), [styled.path])
    XCTAssertEqual(left.listOrder?.field, .date)
    XCTAssertEqual(left.listOrder?.ascending, false)
    XCTAssertEqual(state.panes[0].tabs.count, 2)
    XCTAssertEqual(state.panes[0].closed.count, 1)
    XCTAssertEqual(state.panes[1].tab.mode, .gallery)
    XCTAssertEqual(state.panes[1].tab.zoom, 55)
    XCTAssertFalse(state.panes[1].tab.resolvedIconOptions.thumbnails)
    XCTAssertTrue(TabState(other).resolvedIconOptions.thumbnails)
    XCTAssertEqual(state.side, 1)
    XCTAssertTrue(state.split)
    XCTAssertTrue(state.inspector)
    XCTAssertNotNil(WindowState.restored(from: try Data(contentsOf: scene)))
    let flags = try XCTUnwrap(PropertyListSerialization.propertyList(
      from: Data(contentsOf: preferences), options: [], format: nil) as? [String: Bool])
    XCTAssertEqual(flags, ["showHidden": true, "restoreFolders": false])
    settings.flush()
    for (file, data) in zip(observed, before) {
      XCTAssertEqual(try Data(contentsOf: file), data, file.lastPathComponent)
    }
  }

  func testMiniaturesDecodeRealFixturesInMultipleFormats() throws {
    guard let location = ProcessInfo.processInfo.environment["NAVIGATOR_IMAGE_FIXTURES"]
    else { throw XCTSkip("Eigens erzeugte Formatproben für den Integrationslauf erforderlich.") }
    let root = URL(fileURLWithPath: location, isDirectory: true)
    for suffix in ["png", "jpg", "jpeg", "tiff", "gif", "bmp", "webp"] {
      let file = root.appending(path: "bild." + suffix)
      let image = try XCTUnwrap(ImageThumbnailDecoder.decode(file, pixels: 96), suffix)
      XCTAssertEqual(image.width, 96, suffix)
      XCTAssertEqual(image.height, 48, suffix)
    }
    for suffix in ["heic", "heif"] {
      let file = root.appending(path: "bild." + suffix)
      if FileManager.default.fileExists(atPath: file.path) {
        let image = try XCTUnwrap(ImageThumbnailDecoder.decode(file, pixels: 96), suffix)
        XCTAssertEqual(image.width, 96, suffix)
        XCTAssertEqual(image.height, 48, suffix)
      }
    }
  }

  func testImageIOUsesBoundedAspectCorrectThumbnailAndHandlesCorruption() throws {
    let root = try fixture()
    let imageURL = root.appendingPathComponent("bild.png")
    let badURL = root.appendingPathComponent("kaputt.png")
    let source = try XCTUnwrap(CGContext(data: nil, width: 512, height: 256,
      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    source.setFillColor(red: 0.5, green: 0.3, blue: 0.9, alpha: 0.8)
    source.fill(CGRect(x: 0, y: 0, width: 512, height: 256))
    let image = try XCTUnwrap(source.makeImage())
    let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(imageURL as CFURL, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(writer, image, nil)
    XCTAssertTrue(CGImageDestinationFinalize(writer))
    try Data("ungültig".utf8).write(to: badURL)
    let thumbnail = try XCTUnwrap(ImageThumbnailDecoder.decode(imageURL, pixels: 96))
    XCTAssertEqual(thumbnail.width, 96)
    XCTAssertEqual(thumbnail.height, 48)
    XCTAssertNotEqual(thumbnail.alphaInfo, .none)
    XCTAssertNil(ImageThumbnailDecoder.decode(badURL, pixels: 96))
  }
}
