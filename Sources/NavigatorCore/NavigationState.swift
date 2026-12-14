import Foundation

public enum Mode: String, Codable, CaseIterable {
  case list = "Liste"
  case icons = "Symbole"
  case columns = "Spalten"
  case gallery = "Galerie"
  public var icon: String {
    switch self {
    case .list: "list.bullet"
    case .icons: "square.grid.2x2"
    case .columns: "rectangle.split.3x1"
    case .gallery: "rectangle.stack"
    }
  }
}
public struct TabState: Identifiable, Codable {
  public var id = UUID()
  public var history: History
  public var mode: Mode = .list
  public var selection = Set<URL>()
  public var anchor: URL?
  public var zoom: Double = 68
  public var iconOptions: IconOptions?
  public var listOrder: ListOrder?
  public var search: TabSearch?
  public var quickFilter: String?
  private var defaultThumbnails: Bool? = true
  public var resolvedIconOptions: IconOptions {
    if let iconOptions { return iconOptions }
    var defaults = IconOptions()
    defaults.thumbnails = defaultThumbnails ?? false
    return defaults
  }
  public init(_ url: URL) { history = History(url) }
}
public struct PaneState: Codable {
  public var tabs: [TabState]
  public var active: UUID
  public var closed: [TabState] = []
  public init(_ url: URL) {
    let t = TabState(url)
    tabs = [t]
    active = t.id
  }
  public var index: Int { tabs.firstIndex { $0.id == active } ?? 0 }
  public var tab: TabState {
    get { tabs[index] }
    set { tabs[index] = newValue }
  }
}
public struct WindowState: Codable {
  public var panes: [PaneState]
  public var side = 0, split = false, inspector = false
  public init(_ url: URL) { panes = [PaneState(url), PaneState(url)] }
}

public enum SidebarPlace: String, CaseIterable {
  case desktop = "Schreibtisch"
  case documents = "Dokumente"
  case downloads = "Downloads"
  case pictures = "Bilder"
  case music = "Musik"
  case movies = "Filme"
  public func url(in home: URL) -> URL {
    let component =
      switch self {
      case .desktop: "Desktop"
      case .documents: "Documents"
      case .downloads: "Downloads"
      case .pictures: "Pictures"
      case .music: "Music"
      case .movies: "Movies"
      }
    return home.appending(component: component, directoryHint: .isDirectory)
  }
}
extension WindowState {
  public static func restored(from data: Data) -> Self? {
    guard var w = try? JSONDecoder().decode(Self.self, from: data), w.panes.count == 2,
      (0...1).contains(w.side)
    else { return nil }
    for i in w.panes.indices {
      let tabs = w.panes[i].tabs
      var seen = Set(tabs.map(\.id))
      guard !tabs.isEmpty, seen.count == tabs.count, tabs.allSatisfy(hasValidPath)
      else { return nil }
      if !tabs.contains(where: { $0.id == w.panes[i].active }) { w.panes[i].active = tabs[0].id }
      w.panes[i].tabs = tabs.map(clampZoom)
      w.panes[i].closed = w.panes[i].closed.filter {
        hasValidPath($0) && seen.insert($0.id).inserted
      }.map(clampZoom)
    }
    if !w.split { w.side = 0 }
    return w
  }

  private static func hasValidPath(_ tab: TabState) -> Bool {
    let current = tab.history.current
    return current.isFileURL && current.path.hasPrefix("/") && !current.path.utf8.contains(0)
  }

  private static func clampZoom(_ tab: TabState) -> TabState {
    var tab = tab
    tab.zoom = min(120, max(32, tab.zoom))
    return tab
  }
}

public enum IconArrangement: String, CaseIterable, Identifiable, Codable, Sendable {
  case free = "Frei"
  case grid = "Raster"
  case automatic = "Automatisch"
  public var label: String {
    switch self {
    case .free: "Frei platzieren"
    case .grid: "Am Raster ausrichten"
    case .automatic: "Automatisch sortieren"
    }
  }
  public var id: Self { self }
}

public enum IconOrder: String, CaseIterable, Identifiable, Codable, Sendable {
  case name = "Name"
  case kind = "Art"
  case date = "Änderungsdatum"
  case size = "Größe"
  public var id: Self { self }
}

public struct IconOptions: Codable, Equatable, Sendable {
  public var arrangement = IconArrangement.free
  public var order = IconOrder.name
  public var labels = true
  public var snap = false
  private var imageThumbnails: Bool? = true
  public var thumbnails: Bool {
    get { imageThumbnails ?? true }
    set { imageThumbnails = newValue }
  }
  public init() {}

  private enum CodingKeys: String, CodingKey {
    case arrangement, advancedArrangement, order, advancedOrder, labels, snap, thumbnails, imageThumbnails
  }

  public init(from decoder: any Decoder) throws {
    let data = try decoder.container(keyedBy: CodingKeys.self)
    arrangement = try data.decodeIfPresent(IconArrangement.self, forKey: .advancedArrangement)
      ?? data.decodeIfPresent(IconArrangement.self, forKey: .arrangement) ?? .free
    order = try data.decodeIfPresent(IconOrder.self, forKey: .advancedOrder)
      ?? data.decodeIfPresent(IconOrder.self, forKey: .order) ?? .name
    labels = try data.decodeIfPresent(Bool.self, forKey: .labels) ?? true
    snap = try data.decodeIfPresent(Bool.self, forKey: .snap) ?? false
    imageThumbnails = try data.decodeIfPresent(Bool.self, forKey: .imageThumbnails)
      ?? data.decodeIfPresent(Bool.self, forKey: .thumbnails) ?? true
  }

  public func encode(to encoder: any Encoder) throws {
    var data = encoder.container(keyedBy: CodingKeys.self)
    try data.encode(arrangement == .automatic ? .free : arrangement, forKey: .arrangement)
    if arrangement == .automatic { try data.encode(arrangement, forKey: .advancedArrangement) }
    try data.encode(order == .kind ? .name : order, forKey: .order)
    if order == .kind { try data.encode(order, forKey: .advancedOrder) }
    try data.encode(labels, forKey: .labels)
    try data.encode(snap, forKey: .snap)
    try data.encode(thumbnails, forKey: .thumbnails)
    try data.encode(thumbnails, forKey: .imageThumbnails)
  }

  public func sorted(_ entries: [Entry]) -> [Entry] {
    entries.sorted { a, b in
      if a.directory != b.directory { return a.directory }
      switch order {
      case .date:
        if a.modified != b.modified {
          return (a.modified ?? .distantPast) > (b.modified ?? .distantPast)
        }
      case .size:
        if a.size != b.size { return (a.size ?? -1) > (b.size ?? -1) }
      case .kind:
        let compared = a.kindLabel.localizedStandardCompare(b.kindLabel)
        if compared != .orderedSame { return compared == .orderedAscending }
      case .name: break
      }
      return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
  }
}

public enum IconGrid {
  public static func positions(manual: [CGPoint?], columns: Int, pitch: CGFloat) -> [CGPoint] {
    let columns = max(columns, 1)
    var taken = Set<Int>()
    for point in manual.compactMap({ $0 }) {
      let c = max(0, Int(point.x / pitch))
      let r = max(0, Int(point.y / pitch))
      for row in max(0, r - 1)...r + 1 {
        for column in max(0, c - 1)...c + 1 where column < columns {
          let x = (CGFloat(column) + 0.5) * pitch
          let y = (CGFloat(row) + 0.5) * pitch
          if abs(point.x - x) < pitch * 0.95 && abs(point.y - y) < pitch * 0.95 {
            taken.insert(row * columns + column)
          }
        }
      }
    }
    var next = 0
    return manual.map { point in
      if let point { return point }
      while taken.contains(next) { next += 1 }
      let result = CGPoint(
        x: (CGFloat(next % columns) + 0.5) * pitch,
        y: (CGFloat(next / columns) + 0.5) * pitch)
      next += 1
      return result
    }
  }

  public static func gridPositions(manual: [CGPoint?], columns: Int, pitch: CGFloat) -> [CGPoint] {
    guard pitch.isFinite, pitch > 0 else { return Array(repeating: .zero, count: manual.count) }
    var reserved = Set<CGPoint>()
    let snapped = manual.map { point -> CGPoint? in
      guard let point = point.flatMap({ BoardPoint($0).position }) else { return nil }
      let initial = aligned(point, pitch: pitch, snap: true)
      var candidate = initial
      while !reserved.insert(candidate).inserted { candidate.y += pitch }
      return candidate
    }
    return positions(manual: snapped, columns: columns, pitch: pitch)
  }

  public static func aligned(_ point: CGPoint, pitch: CGFloat, snap: Bool) -> CGPoint {
    func coordinate(_ value: CGFloat) -> CGFloat {
      let clamped = max(pitch / 2, value)
      return snap ? (floor(clamped / pitch) + 0.5) * pitch : clamped
    }
    return CGPoint(x: coordinate(point.x), y: coordinate(point.y))
  }
}

public struct ListOrder: Codable, Equatable, Sendable {
  public var field: IconOrder = .name
  public var ascending = true
  public init() {}

  public mutating func toggle(_ value: IconOrder) {
    if field == value {
      ascending.toggle()
    } else {
      field = value
      ascending = value == .name
    }
  }

  public func sorted(_ entries: [Entry]) -> [Entry] {
    entries.sorted { a, b in
      if a.directory != b.directory { return a.directory }
      switch field {
      case .size:
        if a.size != b.size {
          if a.size == nil { return false }
          if b.size == nil { return true }
          return ascending ? (a.size ?? 0) < (b.size ?? 0) : (a.size ?? 0) > (b.size ?? 0)
        }
      case .date:
        if a.modified != b.modified {
          if a.modified == nil { return false }
          if b.modified == nil { return true }
          return ascending
            ? (a.modified ?? .distantPast) < (b.modified ?? .distantPast)
            : (a.modified ?? .distantPast) > (b.modified ?? .distantPast)
        }
      case .kind:
        let compared = a.kindLabel.localizedStandardCompare(b.kindLabel)
        if compared != .orderedSame {
          return ascending ? compared == .orderedAscending : compared == .orderedDescending
        }
      case .name: break
      }
      let result = a.name.localizedStandardCompare(b.name)
      if result == .orderedSame { return a.url.path < b.url.path }
      return field == .name && !ascending
        ? result == .orderedDescending : result == .orderedAscending
    }
  }
}

public struct BoardPoint: Codable, Equatable, Sendable {
  public let x: Double
  public let y: Double

  public init(_ point: CGPoint) {
    x = point.x
    y = point.y
  }

  public var position: CGPoint? {
    guard (0...1_000_000).contains(x), (0...1_000_000).contains(y) else { return nil }
    return CGPoint(x: x, y: y)
  }
}

public struct VisualGroup: Codable, Equatable, Identifiable, Sendable {
  public var id = UUID()
  public var title: String
  public init(_ title: String) { self.title = title }
}

public struct BoardPresentation: Codable, Equatable, Sendable {
  public var options: IconOptions
  public var zoom: Double
  public init(options: IconOptions, zoom: Double) {
    self.options = options
    self.zoom = zoom
  }
}

public struct BoardVersion: Codable, Equatable, Identifiable, Sendable {
  public let id: UUID
  public let savedAt: Date
  public let arrangement: IconArrangement
  public let positions: [String: BoardPoint]
  public let groupedPositions: [String: BoardPoint]?
  public let presentation: BoardPresentation?
  public let groups: [VisualGroup]?
  public let memberships: [String: UUID]?
  public let grouping: EntryGrouping?
  public let collapsed: Set<String>?
  fileprivate init(
    _ board: FolderBoard, positions: [String: BoardPoint], arrangement: IconArrangement,
    presentation: BoardPresentation?, includeGroups: Bool = true
  ) {
    id = UUID()
    savedAt = Date()
    self.arrangement = arrangement
    self.positions = positions
    groupedPositions = board.groupedPositions
    self.presentation = presentation
    groups = includeGroups ? board.groups : nil
    memberships = includeGroups ? board.memberships : nil
    grouping = includeGroups ? board.grouping : nil
    collapsed = includeGroups ? board.collapsed : nil
  }

  fileprivate func hasSameLayout(as other: Self) -> Bool {
    arrangement == other.arrangement && positions == other.positions
      && groupedPositions == other.groupedPositions && presentation == other.presentation
      && groups == other.groups && memberships == other.memberships
      && grouping == other.grouping && collapsed == other.collapsed
  }
}

public struct FolderBoard: Codable, Equatable, Sendable {
  public var positions: [String: BoardPoint]?
  private var previous: [String: BoardPoint]?
  private var previousGroupedPositions: [String: BoardPoint]?
  private var history: [BoardVersion]?
  public private(set) var retainedFreeLayout: BoardVersion?
  public var arrangement: IconArrangement?
  public var groups: [VisualGroup] = []
  public var groupedPositions: [String: BoardPoint]?
  public var memberships: [String: UUID] = [:]
  public var grouping: EntryGrouping?
  public var collapsed: Set<String> = []
  public init() {}

  // The old checkpoint has no ID. It is imported just once, alongside newly recorded versions.
  public mutating func importPreviousLayout() {
    guard let previous else { return }
    var old = FolderBoard()
    old.groupedPositions = previousGroupedPositions
    let imported = BoardVersion(
      old, positions: previous, arrangement: .free, presentation: nil, includeGroups: false)
    retainedFreeLayout = retainedFreeLayout ?? imported
    history = [imported] + (history ?? [])
    self.previous = nil
    previousGroupedPositions = nil
  }

  public var recoverableLayouts: [BoardVersion] { Array((history ?? []).reversed()) }

  public mutating func checkpoint(
    _ current: [String: BoardPoint], presentation: BoardPresentation? = nil
  ) {
    importPreviousLayout()
    let mode = arrangement ?? presentation?.options.arrangement ?? .free
    let version = BoardVersion(self, positions: current, arrangement: mode, presentation: presentation)
    if mode == .free && (retainedFreeLayout == nil || !current.isEmpty || groupedPositions?.isEmpty == false) {
      retainedFreeLayout = version
    }
    if history?.last?.hasSameLayout(as: version) != true {
      history = Array(((history ?? []) + [version]).suffix(24))
    }
  }

  public mutating func place(
    _ points: [String: BoardPoint], current: [String: BoardPoint], section: String? = nil,
    presentation: BoardPresentation? = nil
  ) {
    guard !points.isEmpty else { return }
    if let section {
      var grouped = groupedPositions ?? [:]
      for (key, value) in points { grouped[section + "|" + key] = value }
      guard grouped != groupedPositions else { return }
      checkpoint(current, presentation: presentation)
      groupedPositions = grouped
    } else {
      let updated = current.merging(points) { _, updated in updated }
      guard updated != current else { return }
      checkpoint(current, presentation: presentation)
      positions = updated
    }
  }

  public mutating func changeArrangement(
    _ mode: IconArrangement, current: [String: BoardPoint], replacement: [String: BoardPoint]? = nil,
    presentation: BoardPresentation? = nil
  ) {
    let before = arrangement ?? presentation?.options.arrangement ?? .free
    guard before != mode || replacement != nil else { return }
    checkpoint(current, presentation: presentation)
    if let replacement {
      positions = replacement
      groupedPositions = nil
    } else if mode == .free, before != .free, let retainedFreeLayout {
      positions = retainedFreeLayout.positions
      groupedPositions = retainedFreeLayout.groupedPositions
    } else {
      positions = current
    }
    arrangement = mode
  }

  public mutating func restore(
    _ version: BoardVersion, current: [String: BoardPoint], presentation: BoardPresentation? = nil
  ) {
    checkpoint(current, presentation: presentation)
    positions = version.positions
    groupedPositions = version.groupedPositions
    if let groups = version.groups { self.groups = groups }
    if let memberships = version.memberships { self.memberships = memberships }
    if let collapsed = version.collapsed {
      self.collapsed = collapsed
      grouping = version.grouping
    }
    arrangement = version.arrangement
    if version.arrangement == .free { retainedFreeLayout = version }
  }

  public mutating func restore(current: [String: BoardPoint]) {
    importPreviousLayout()
    if let version = retainedFreeLayout ?? recoverableLayouts.first {
      restore(version, current: current)
    }
  }

  public mutating func removeGroup(_ id: UUID) {
    groups.removeAll { $0.id == id }
    memberships = memberships.filter { $0.value != id }
    collapsed.remove(id.uuidString)
    let prefix = id.uuidString + "|"
    groupedPositions = groupedPositions?.filter { !$0.key.hasPrefix(prefix) }
  }
}

public enum EntryGrouping: String, Codable, CaseIterable, Identifiable, Sendable {
  case none = "Keine"
  case kind = "Art"
  case name = "Name"
  case modified = "Änderungsdatum"
  case created = "Erstellungsdatum"
  case size = "Größe"
  case tags = "Finder-Tags"
  case custom = "Eigene Gruppen"
  public var id: Self { self }
}

public struct EntrySection: Identifiable, Sendable {
  public let id: String
  public let title: String
  public let entries: [Entry]

  public static func sections(
    _ entries: [Entry], board: FolderBoard, calendar: Calendar = .current, now: Date = .now
  ) -> [Self] {
    let grouping = board.grouping ?? .none
    guard grouping != .none else { return [Self(id: "all", title: "", entries: entries)] }
    if grouping == .custom {
      let valid = Set(board.groups.map(\.id))
      let divided = Dictionary(grouping: entries) { entry in
        board.memberships[entry.layoutKey].flatMap { valid.contains($0) ? $0 : nil }
      }
      return board.groups.map {
        Self(id: $0.id.uuidString, title: $0.title, entries: divided[$0.id] ?? [])
      } + [Self(id: "unassigned", title: "Ohne Gruppe", entries: divided[nil] ?? [])]
    }
    func dateLabel(_ date: Date?) -> String {
      guard let date else { return "Ohne Datum" }
      if calendar.isDate(date, inSameDayAs: now) { return "Heute" }
      if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
        calendar.isDate(date, inSameDayAs: yesterday) { return "Gestern" }
      return date.formatted(.dateTime.month(.wide).year())
    }
    let divided = Dictionary(grouping: entries) { entry in
      switch grouping {
      case .name: return entry.name.first.map { $0.isLetter ? $0.uppercased() : "#" } ?? "#"
      case .kind: return entry.kindLabel
      case .modified: return dateLabel(entry.modified)
      case .created: return dateLabel(entry.created)
      case .size:
        guard let size = entry.size else { return "Ordner und unbekannte Größe" }
        if size < 1_048_576 { return "Unter 1 MiB" }
        if size < 104_857_600 { return "1 bis unter 100 MiB" }
        return "Ab 100 MiB"
      case .tags: return entry.tags.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        .first ?? "Ohne Tags"
      case .none, .custom: return ""
      }
    }
    let order = divided.keys.sorted { left, right in
      if grouping == .created || grouping == .modified {
        let date: (Entry) -> Date? = { grouping == .created ? $0.created : $0.modified }
        let a = divided[left]?.compactMap(date).max() ?? .distantPast
        let b = divided[right]?.compactMap(date).max() ?? .distantPast
        if a != b { return a > b }
      }
      if grouping == .size {
        let labels = ["Unter 1 MiB", "1 bis unter 100 MiB", "Ab 100 MiB", "Ordner und unbekannte Größe"]
        if let a = labels.firstIndex(of: left), let b = labels.firstIndex(of: right) { return a < b }
      }
      return left.localizedStandardCompare(right) == .orderedAscending
    }
    return order.map {
      Self(id: grouping.rawValue + "|" + $0, title: $0, entries: divided[$0] ?? [])
    }
  }
}
