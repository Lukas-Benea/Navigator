import SwiftUI
import UniformTypeIdentifiers

#if SWIFT_PACKAGE
  import NavigatorCore
#endif
struct IconImage: View {
  let url: URL
  var layoutKey: String? = nil
  var directory = false
  @ObservedObject var settings = Settings.shared
  var body: some View {
    let slot = layoutKey.flatMap { settings.slots[$0] }
    let tint = slot?.tint.flatMap { FolderTone(rawValue: $0)?.color }
    if let bytes = slot?.icon, let im = NSImage(data: bytes) {
      Image(nsImage: im).resizable().scaledToFit()
        .overlay(alignment: .bottomTrailing) {
          if let tint {
            GeometryReader { geometry in
              let badge = min(16, max(5, geometry.size.width * 0.19))
              Circle().fill(tint).overlay { Circle().strokeBorder(.background, lineWidth: 1) }
                .frame(width: badge, height: badge)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
          }
        }
    } else if let tint, directory {
      Image(systemName: "folder.fill").resizable().scaledToFit()
        .symbolRenderingMode(.hierarchical).foregroundStyle(tint)
    } else {
      Image(
        nsImage: NSWorkspace.shared.icon(
          for: directory ? .folder : (UTType(filenameExtension: url.pathExtension) ?? .data))
      ).resizable().scaledToFit()
    }
  }
}
private struct BoardLayout {
  let points: [CGPoint]
  let pitch: CGFloat
  let size: CGSize
  let active: [Int]
  let headers: [Header]
  let offsets: [Int: CGFloat]
  let sections: [Int: String]
  struct Header: Identifiable {
    let id: String
    let title: String
    let count: Int
    let y: CGFloat
  }
}

struct IconBoard: View {
  let entries: [Entry], zoom: Double, arrange: Bool
  let revision: Int
  let options: IconOptions
  let folderBoard: FolderBoard
  let positions: [String: BoardPoint]
  let save: (FolderBoard) -> Void
  let groupMenu: (String) -> AnyView
  @Binding var selection: Set<URL>
  let session: Session
  let open: (Entry) -> Void, menu: (Entry) -> AnyView
  @ObservedObject var settings = Settings.shared
  @State private var cursor = SelectionCursor()
  @State private var delta: CGSize = .zero
  @State private var dragging = Set<URL>()
  @State private var dragSection: String?
  @State private var extensionWidth: CGFloat = 0
  @State private var extensionHeight: CGFloat = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var visible = CGRect(x: 0, y: 0, width: 1000, height: 800)
  @State private var scroll = ScrollPosition()
  @FocusState private var focused: Bool
  @GestureState private var lasso: CGRect?

  var body: some View {
    GeometryReader { proxy in
      let layout = layout(for: proxy.size)
      board(layout)
        .focusable().focusEffectDisabled().focused($focused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { key in
          guard key.modifiers.intersection([.command, .option, .control]).isEmpty else {
            return .ignored
          }
          let direction: IconDirection
          switch key.key {
          case .leftArrow: direction = .left
          case .rightArrow: direction = .right
          case .upArrow: direction = .up
          default: direction = .down
          }
          return move(direction, layout: layout, extend: key.modifiers.contains(.shift))
        }
        .overlay(alignment: .topLeading) {
          if focused {
            Capsule().fill(Contour.accent.opacity(0.72)).frame(width: 20, height: 2)
              .padding(.leading, 10).padding(.top, 2).allowsHitTesting(false)
          }
        }
        .onKeyPress(.escape) {
          if !dragging.isEmpty {
            dragging.removeAll()
            delta = .zero
          } else {
            selection.removeAll()
          }
          return .handled
        }
    }.onChange(of: arrange) { _, _ in
      dragging.removeAll()
      delta = .zero
    }
  }

  private func layout(for size: CGSize) -> BoardLayout {
    let largest = entries.compactMap { settings.slots[$0.layoutKey]?.size }.max() ?? 0
    let pitch = max(116, max(zoom, largest) + 36)
    let columns = max(1, Int(size.width / pitch))
    let grouped = folderBoard.grouping != nil && folderBoard.grouping != EntryGrouping.none
    let sections = EntrySection.sections(entries, board: folderBoard)
    let indices = Dictionary(uniqueKeysWithValues: entries.enumerated().map { ($1.url, $0) })
    var points = Array(repeating: CGPoint.zero, count: entries.count)
    var visibleIndices: [Int] = []
    var headers: [BoardLayout.Header] = []
    var offsets: [Int: CGFloat] = [:]
    var sectionIDs: [Int: String] = [:]
    var top: CGFloat = 0
    var right: CGFloat = 0
    for section in sections {
      if grouped {
        headers.append(.init(id: section.id, title: section.title, count: section.entries.count, y: top))
        top += 34
        if folderBoard.collapsed.contains(section.id) { continue }
      }
      let displayed = section.entries.compactMap { indices[$0.url] }
      let manual = displayed.map { index -> CGPoint? in
        let key = entries[index].layoutKey
        guard options.arrangement != .automatic else { return nil }
        let value = grouped
          ? folderBoard.groupedPositions?[section.id + "|" + key] : positions[key]
        guard let point = value?.position else { return nil }
        return point
      }
      let resolved = options.arrangement == .grid
        ? IconGrid.gridPositions(manual: manual, columns: columns, pitch: pitch)
        : IconGrid.positions(manual: manual, columns: columns, pitch: pitch)
      var sectionHeight: CGFloat = 0
      for (index, origin) in zip(displayed, resolved) {
        visibleIndices.append(index)
        points[index] = CGPoint(x: origin.x, y: origin.y + top)
        offsets[index] = top
        if grouped { sectionIDs[index] = section.id }
        sectionHeight = max(sectionHeight, origin.y + pitch / 2)
        right = max(right, origin.x + pitch / 2)
      }
      top += sectionHeight
    }
    return BoardLayout(
      points: points, pitch: pitch,
      size: CGSize(
        width: max(size.width, right, extensionWidth),
        height: max(size.height, top + (arrange ? pitch : 0), extensionHeight)),
      active: visibleIndices, headers: headers, offsets: offsets, sections: sectionIDs)
  }

  private func board(_ layout: BoardLayout) -> some View {
    let viewport = visible.insetBy(dx: -layout.pitch, dy: -layout.pitch)
    let indices = layout.active.filter {
      viewport.contains(layout.points[$0]) || dragging.contains(entries[$0].url)
    }
    return ScrollView([.horizontal, .vertical]) {
      ZStack(alignment: .topLeading) {
        selectionSurface(layout)
        ForEach(layout.headers) { header in
          groupHeader(header, layout: layout, width: min(layout.size.width, max(240, visible.width)))
            .offset(y: header.y)
        }
        ForEach(indices.map { Tile(index: $0, id: entries[$0].id) }) { tileIndex in
          let index = tileIndex.index
          let entry = entries[index]
          let point = layout.points[index]
          tile(entry, index: index, layout: layout)
            .position(
              x: point.x + (dragging.contains(entry.url) ? delta.width : 0),
              y: point.y + (dragging.contains(entry.url) ? delta.height : 0))
            .zIndex(dragging.contains(entry.url) ? 2 : selection.contains(entry.url) ? 1 : 0)
        }
        if let lasso {
          Rectangle().fill(Contour.accent.opacity(0.13))
            .overlay { Rectangle().strokeBorder(Contour.accent.opacity(0.68)) }
            .frame(width: lasso.width, height: lasso.height)
            .position(x: lasso.midX, y: lasso.midY)
            .allowsHitTesting(false)
        }
      }.frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .coordinateSpace(name: "navigator-icon-surface")
    }
    .background(Contour.canvas)
    .scrollPosition($scroll)
    .draggableFiles(selection, enabled: !arrange)
    .onScrollGeometryChange(for: CGRect.self) {
      $0.visibleRect
    } action: { _, frame in
      visible = frame
    }
  }

  private func groupHeader(_ header: BoardLayout.Header, layout: BoardLayout, width: CGFloat) -> some View {
    let collapsed = folderBoard.collapsed.contains(header.id)
    return Button {
      var board = folderBoard
      if collapsed {
        board.collapsed.remove(header.id)
      } else {
        board.collapsed.insert(header.id)
        selection.subtract(layout.active.filter { layout.sections[$0] == header.id }.map { entries[$0].url })
      }
      save(board)
    } label: {
      HStack(spacing: 7) {
        Image(systemName: collapsed ? "chevron.right" : "chevron.down").font(.caption2)
        Text(header.title).font(.callout.weight(.semibold)).lineLimit(1)
        Text(header.count.formatted()).font(.caption).foregroundStyle(.secondary)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 14)
      .frame(width: width, height: 32)
      .contentShape(Rectangle())
      .background(dragSection == header.id ? Contour.accent.opacity(0.20) : Contour.shelf)
    }
    .buttonStyle(.plain)
    .accessibilityValue(collapsed ? "Eingeklappt" : "Ausgeklappt")
    .contextMenu { groupMenu(header.id) }
  }

  private struct Tile: Identifiable {
    let index: Int
    let id: URL
  }

  private func selectionSurface(_ layout: BoardLayout) -> some View {
    Rectangle().fill(.clear).contentShape(Rectangle())
      .onTapGesture {
        focused = true
        selection.removeAll()
        cursor = SelectionCursor()
      }
      .gesture(
        DragGesture(coordinateSpace: .named("navigator-icon-surface"))
          .updating($lasso) { value, state, _ in state = rectangle(value) }
          .onEnded { value in
            focused = true
            let area = rectangle(value)
            let hits = Set(
              layout.active.filter {
                let point = layout.points[$0]
                let radius = min(
                  layout.pitch * 0.45, (settings.slots[entries[$0].layoutKey]?.size ?? zoom) / 2)
                return area.intersects(
                  CGRect(
                    x: point.x - radius, y: point.y - radius,
                    width: 2 * radius, height: 2 * radius))
              }.map { entries[$0].url })
            let flags = NSEvent.modifierFlags
            if flags.contains(.command) {
              selection.formSymmetricDifference(hits)
            } else if flags.contains(.shift) {
              selection.formUnion(hits)
            } else {
              selection = hits
            }
            cursor = SelectionCursor()
          })
  }

  private func rectangle(_ value: DragGesture.Value) -> CGRect {
    CGRect(
      x: min(value.startLocation.x, value.location.x),
      y: min(value.startLocation.y, value.location.y),
      width: abs(value.translation.width), height: abs(value.translation.height))
  }

  private func tile(_ entry: Entry, index: Int, layout: BoardLayout) -> some View {
    let size = settings.slots[entry.layoutKey]?.size ?? zoom
    let picked = selection.contains(entry.url)
    let normal = VStack(spacing: 5) {
      Group {
        if options.thumbnails {
          ItemThumbnail(entry: entry, revision: revision)
        } else {
          IconImage(url: entry.url, layoutKey: entry.layoutKey, directory: entry.directory)
        }
      }.frame(width: size, height: size)
      if options.labels {
        Text(entry.displayName(showExtensions: settings.appearance.showExtensions))
          .font(.system(size: settings.appearance.textSize - 1, weight: picked ? .semibold : .regular))
          .lineLimit(2).multilineTextAlignment(.center)
          .frame(width: layout.pitch - 15)
      }
    }
    .padding(4)
    .background(
      picked ? Contour.accent.opacity(0.14) : .clear,
      in: RoundedRectangle(cornerRadius: 10)
    )
    .overlay {
      if picked {
        RoundedRectangle(cornerRadius: 10).strokeBorder(Contour.accent.opacity(0.42))
          .allowsHitTesting(false)
      }
    }
    .contentShape(Rectangle())
    .onTapGesture(count: 2) { open(entry) }.onTapGesture { clicked(entry.url, layout: layout) }
    .accessibilityLabel(entry.name)
    .help(entry.name)
    .accessibilityAddTraits(selection.contains(entry.url) ? .isSelected : [])
    .accessibilityAction { clicked(entry.url, layout: layout) }
    .contextMenu { menu(entry) }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: picked)

    return Group {
      if arrange {
        normal.modifier(FileCopyTarget(folder: entry.url, session: session, enabled: entry.directory))
          .gesture(
          DragGesture(coordinateSpace: .named("navigator-icon-surface")).onChanged { change in
            if dragging.isEmpty {
              if !selection.contains(entry.url) { clicked(entry.url, layout: layout, modifiers: []) }
              dragging = Set(layout.active.filter {
                layout.sections[$0] == layout.sections[index] && selection.contains(entries[$0].url)
              }.map { entries[$0].url })
              focused = true
            }
            delta = change.translation
            dragSection = dropHeader(at: change.location, layout: layout)?.id
            extendCanvas(at: change.location, layout: layout)
          }.onEnded { change in
            defer {
              dragging.removeAll()
              delta = .zero
              dragSection = nil
            }
            let indexes = layout.active.filter { dragging.contains(entries[$0].url) }
            guard !indexes.isEmpty else { return }
            var board = folderBoard
            if let target = dropHeader(at: change.location, layout: layout) {
              let id = UUID(uuidString: target.id)
              board.checkpoint(positions, presentation: BoardPresentation(options: options, zoom: zoom))
              let allowed = Set(layout.active.map { entries[$0].url })
              for item in entries where selection.contains(item.url) && allowed.contains(item.url) {
                board.memberships[item.layoutKey] = id
              }
            } else {
              let top = layout.offsets[index] ?? 0
              let offset = IconGrid.groupOffset(
                from: indexes.map { CGPoint(x: layout.points[$0].x, y: layout.points[$0].y - top) },
                lead: CGPoint(x: layout.points[index].x, y: layout.points[index].y - top),
                requested: change.translation, pitch: layout.pitch,
                snap: options.arrangement == .grid || options.snap)
              let points = Dictionary(indexes.map { i in
                (entries[i].layoutKey, BoardPoint(CGPoint(
                  x: layout.points[i].x + offset.width,
                  y: layout.points[i].y - top + offset.height)))
              }.filter { $0.1.position != nil }, uniquingKeysWith: { _, updated in updated })
              board.place(points, current: positions, section: layout.sections[index],
                presentation: BoardPresentation(options: options, zoom: zoom))
            }
            save(board)
          }
        )
      } else {
        normal.draggable(containerItemID: entry.url)
          .modifier(FileCopyTarget(folder: entry.url, session: session, enabled: entry.directory))
      }
    }
  }

  private func dropHeader(at point: CGPoint, layout: BoardLayout) -> BoardLayout.Header? {
    guard folderBoard.grouping == .custom,
      point.x <= max(240, visible.width)
    else { return nil }
    return layout.headers.first { point.y >= $0.y && point.y < $0.y + 32 }
  }

  private func extendCanvas(at point: CGPoint, layout: BoardLayout) {
    let nearRight = point.x > visible.maxX - 28
    let nearBottom = point.y > visible.maxY - 28
    guard nearRight || nearBottom else { return }
    if nearRight { extensionWidth = max(extensionWidth, visible.maxX + layout.pitch) }
    if nearBottom { extensionHeight = max(extensionHeight, visible.maxY + layout.pitch) }
    scroll.scrollTo(point: CGPoint(
      x: visible.minX + (nearRight ? 18 : 0), y: visible.minY + (nearBottom ? 18 : 0)))
  }

  private func clicked(
    _ url: URL, layout: BoardLayout, modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags
  ) {
    focused = true
    selection = cursor.select(
      url, in: layout.active.map { entries[$0].url }, current: selection,
      spanning: modifiers.contains(.shift), toggling: modifiers.contains(.command))
  }

  private func move(_ direction: IconDirection, layout: BoardLayout, extend: Bool)
    -> KeyPress.Result
  {
    let current = layout.active.firstIndex {
      entries[$0].url == cursor.lead && selection.contains(entries[$0].url)
    } ?? layout.active.firstIndex { selection.contains(entries[$0].url) } ?? -1
    let displayed = layout.active.map { layout.points[$0] }
    guard let chosen = IconGrid.neighbor(from: current, points: displayed, direction: direction)
    else { return .ignored }
    let index = layout.active[chosen]
    selection = cursor.select(
      entries[index].url, in: layout.active.map { entries[$0].url }, current: selection,
      spanning: extend, toggling: false)
    let next = layout.points[index]
    if !visible.insetBy(dx: layout.pitch / 2, dy: layout.pitch / 2).contains(next) {
      scroll.scrollTo(
        point: CGPoint(
          x: max(0, next.x - visible.width / 2),
          y: max(0, next.y - visible.height / 2)))
    }
    return .handled
  }
}
