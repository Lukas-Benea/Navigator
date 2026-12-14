import ImageIO
import QuickLookThumbnailing
import QuickLookUI
import SwiftUI

#if SWIFT_PACKAGE
  import NavigatorCore
#endif

struct Preview: NSViewRepresentable {
  let url: URL
  func makeNSView(context: Context) -> NSView {
    QLPreviewView(frame: .zero, style: .normal) ?? NSView()
  }
  func updateNSView(_ view: NSView, context: Context) {
    guard let preview = view as? QLPreviewView else { return }
    if preview.previewItem?.previewItemURL != url { preview.previewItem = url as NSURL }
  }
  static func dismantleNSView(_ view: NSView, coordinator: ()) {
    (view as? QLPreviewView)?.previewItem = nil
  }
}

struct PreviewInspector: View {
  let items: [URL]
  let revision: Int
  let quickLook: (URL) -> Void
  var entry: Entry? = nil
  @State private var rendered: InspectorResult?

  var body: some View {
    let request = InspectorRequest(items: items, revision: revision)
    let result = rendered?.request == request ? rendered?.result : nil
    let metadata = try? result?.get()
    let loaded = result != nil
    let error = result?.failureMessage
    VStack(alignment: .leading, spacing: 0) {
      Label("Vorschau", systemImage: "sidebar.trailing")
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.primary)
        .padding(.horizontal, 14).padding(.vertical, 10)
      Divider()
      if items.count == 1, let file = items.first {
        Group {
          if metadata?.directory == true {
            IconImage(url: file, layoutKey: entry?.layoutKey, directory: true)
              .frame(width: 78, height: 66)
              .accessibilityHidden(true)
          } else if loaded, error == nil {
            Preview(url: file)
          } else if !loaded {
            ProgressView().controlSize(.small)
          } else {
            Image(systemName: "doc.badge.ellipsis")
              .font(.title2).foregroundStyle(.secondary)
              .accessibilityHidden(true)
          }
        }
        .frame(maxWidth: .infinity, minHeight: 90, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay {
          RoundedRectangle(cornerRadius: 9).strokeBorder(Contour.rule).allowsHitTesting(false)
        }
        .padding(12)
        Divider()
        ScrollView {
          VStack(alignment: .leading, spacing: 7) {
            Text(file.lastPathComponent)
              .font(.subheadline.weight(.semibold)).lineLimit(2).truncationMode(.middle)
              .help(file.lastPathComponent)
            if let metadata {
              ForEach(metadata.lines) { row in
                LabeledContent(row.title) {
                  Text(row.value).multilineTextAlignment(.trailing).textSelection(.enabled)
                }
                .font(.caption)
              }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
            Button {
              quickLook(file)
            } label: {
              Label("Übersicht öffnen", systemImage: "eye")
            }
            .buttonStyle(ContourButtonStyle(prominent: true))
            .disabled(!loaded || error != nil)
          }
          .padding(.horizontal, 13).padding(.vertical, 9)
        }
        .frame(idealHeight: 133, maxHeight: 168)
      } else {
        ContentUnavailableView(
          items.isEmpty ? "Objekt auswählen" : "\(items.count) Objekte ausgewählt",
          systemImage: items.isEmpty ? "doc.viewfinder" : "square.on.square"
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Contour.inspector)
    .task(id: request) {
      guard items.count == 1, let url = items.first else { return }
      let result = await Task.detached { Result { try ItemDetails.read(url) } }.value
      guard !Task.isCancelled else { return }
      rendered = InspectorResult(request: request, result: result)
    }
  }
  private struct InspectorRequest: Hashable {
    let items: [URL]
    let revision: Int
  }
  private struct InspectorResult {
    let request: InspectorRequest
    let result: Result<ItemDetails, Error>
  }

}

extension Result where Failure == Error {
  fileprivate var failureMessage: String? {
    if case .failure(let error) = self { return error.localizedDescription }
    return nil
  }
}

struct GalleryView: View {
  @ObservedObject private var settings = Settings.shared
  let allEntries: [Entry]
  let board: FolderBoard
  let revision: Int
  @Binding var selection: Set<URL>
  let session: Session
  let open: (Entry) -> Void
  let toggleGroup: (String) -> Void
  let groupMenu: (String) -> AnyView
  let groupDrop: (String) -> @MainActor ([URL]) -> Void
  let menu: (Entry) -> AnyView

  @State private var cursor = SelectionCursor()
  @FocusState private var focused: Bool

  private var sections: [EntrySection] { EntrySection.sections(allEntries, board: board) }
  private var entries: [Entry] {
    sections.filter { !board.collapsed.contains($0.id) }.flatMap(\.entries)
  }

  private var currentIndex: Int {
    entries.firstIndex { $0.url == cursor.lead && selection.contains($0.url) }
      ?? entries.firstIndex(where: { selection.contains($0.url) }) ?? entries.startIndex
  }

  var body: some View {
    VStack(spacing: 0) {
      if entries.indices.contains(currentIndex) {
        let current = entries[currentIndex]
        if current.directory {
          Button {
            open(current)
          } label: {
            VStack(spacing: 10) {
              IconImage(url: current.url, layoutKey: current.layoutKey, directory: true)
                .frame(width: 78, height: 66)
              Text("Ordner öffnen")
            }
          }.buttonStyle(.plain).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          Preview(url: current.url).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        navigation(current)
      } else {
        ContentUnavailableView("Keine sichtbaren Objekte", systemImage: "rectangle.stack")
      }
      filmstrip
    }
    .accessibilityLabel("Galerie").focusable().focusEffectDisabled().focused($focused)
    .overlay(alignment: .topLeading) {
      if focused {
        Capsule().fill(Contour.accent).frame(width: 20, height: 2)
          .padding(.leading, 10).padding(.top, 2).allowsHitTesting(false)
      }
    }
    .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
      guard key.modifiers.intersection([.command, .option, .control]).isEmpty else { return .ignored }
      step(key.key == .leftArrow ? -1 : 1, extend: key.modifiers.contains(.shift))
      return .handled
    }
  }

  private func navigation(_ current: Entry) -> some View {
    HStack {
      Button { step(-1) } label: { Image(systemName: "chevron.left") }
        .disabled(currentIndex == entries.startIndex).accessibilityLabel("Vorheriges Objekt")
      Text(current.displayName(showExtensions: settings.appearance.showExtensions))
        .font(.system(size: settings.appearance.textSize, weight: .medium)).lineLimit(1)
      Spacer()
      Text("\(currentIndex + 1) / \(entries.count)").font(.caption).foregroundStyle(.secondary)
      Button { step(1) } label: { Image(systemName: "chevron.right") }
        .disabled(currentIndex >= entries.count - 1).accessibilityLabel("Nächstes Objekt")
    }
    .buttonStyle(ContourButtonStyle()).padding(.horizontal, 10)
    .padding(.vertical, settings.appearance.density.inset).modifier(ContourShelf())
  }

  private var filmstrip: some View {
    let current = entries.indices.contains(currentIndex) ? entries[currentIndex].id : nil
    return ScrollViewReader { proxy in
      ScrollView(.horizontal) {
        LazyHStack(spacing: 5) {
          ForEach(sections) { section in
            if !section.title.isEmpty {
              Button { toggleGroup(section.id) } label: {
                Label(section.title, systemImage: board.collapsed.contains(section.id) ? "chevron.right" : "chevron.down")
                  .font(.caption).lineLimit(2).frame(maxWidth: 108)
              }
              .buttonStyle(ContourButtonStyle())
              .contextMenu { groupMenu(section.id) }
              .modifier(VisualGroupTarget(enabled: board.grouping == .custom, receive: groupDrop(section.id)))
            }
            if !board.collapsed.contains(section.id) { ForEach(section.entries) { tile($0) } }
          }
        }.padding(.horizontal, 8)
      }
      .frame(height: 75 + settings.appearance.density.inset)
      .draggableFiles(selection)
      .onAppear { if let current { proxy.scrollTo(current, anchor: .center) } }
      .onChange(of: current) { _, id in if let id { proxy.scrollTo(id, anchor: .center) } }
    }
  }

  private func tile(_ entry: Entry) -> some View {
    Button {
      let modifiers = NSEvent.modifierFlags
      setSelection(entry.url, extend: modifiers.contains(.shift), toggle: modifiers.contains(.command))
    } label: {
      VStack(spacing: 4) {
        ItemThumbnail(entry: entry, revision: revision).frame(width: 68, height: 44)
        Text(entry.displayName(showExtensions: settings.appearance.showExtensions))
          .font(.system(size: settings.appearance.textSize - 1)).lineLimit(1)
      }.frame(width: 92).padding(4)
    }
    .buttonStyle(.plain)
    .background(selection.contains(entry.url) ? Contour.accent.opacity(0.16) : .clear,
      in: RoundedRectangle(cornerRadius: 8))
    .accessibilityAddTraits(selection.contains(entry.url) ? .isSelected : [])
    .contextMenu { menu(entry) }
    .draggable(containerItemID: entry.url)
    .modifier(FileCopyTarget(folder: entry.url, session: session, enabled: entry.directory))
    .id(entry.id)
  }

  private func setSelection(_ url: URL, extend: Bool, toggle: Bool) {
    focused = true
    selection = cursor.select(
      url, in: entries.map(\.url), current: selection, spanning: extend, toggling: toggle)
  }

  private func step(_ direction: Int, extend: Bool = false) {
    let index = currentIndex + direction
    guard entries.indices.contains(index) else { return }
    setSelection(entries[index].url, extend: extend, toggle: false)
  }
}

/// Decodes only thumbnail-sized bitmaps. The permit queue also bounds work from fast scrolling.
actor ImageThumbnailDecoder {
  static let shared = ImageThumbnailDecoder()
  private var active = 0
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func thumbnail(_ url: URL, pixels: Int) async -> CGImage? {
    if active < 3 {
      active += 1
    } else {
      await withCheckedContinuation { waiting.append($0) }
    }
    defer {
      if waiting.isEmpty { active -= 1 } else { waiting.removeFirst().resume() }
    }
    guard !Task.isCancelled else { return nil }
    return await Task.detached(priority: .utility) { Self.decode(url, pixels: pixels) }.value
  }

  nonisolated static func decode(_ url: URL, pixels: Int) -> CGImage? {
    guard (16...512).contains(pixels), !Task.isCancelled else { return nil }
    let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
      CGImageSourceGetCount(source) > 0
    else { return nil }
    let settings: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: pixels,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, settings as CFDictionary)
  }
}

struct ItemThumbnail: View {
  let entry: Entry
  var imagesOnly = false
  var pixels = 256
  var revision = 0
  @State private var rendered: Rendered?
  @State private var request: QLThumbnailGenerator.Request?
  private static let cache: NSCache<NSString, CGImage> = {
    let cache = NSCache<NSString, CGImage>()
    cache.countLimit = 384
    cache.totalCostLimit = 48 * 1024 * 1024
    return cache
  }()

  private struct Rendered {
    let key: String
    let image: CGImage
  }

  private var key: String {
    [entry.layoutKey, entry.url.path, String(entry.modified?.timeIntervalSinceReferenceDate ?? 0),
      String(entry.size ?? -1), String(pixels), String(revision)].joined(separator: "|")
  }

  var body: some View {
    Group {
      if let rendered, rendered.key == key {
        Image(decorative: rendered.image, scale: 1).resizable().scaledToFit()
      } else {
        IconImage(url: entry.url, layoutKey: entry.layoutKey, directory: entry.directory)
      }
    }
    .task(id: key) { await load() }
    .onDisappear { cancel() }
  }

  private func cancel() {
    if let request { QLThumbnailGenerator.shared.cancel(request) }
    request = nil
  }

  private func accept(_ image: CGImage, key: String) {
    Self.cache.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height)
    rendered = Rendered(key: key, image: image)
  }

  private func load() async {
    cancel()
    rendered = nil
    guard !entry.directory, !entry.symbolicLink, entry.readable != false else { return }
    let imageType = entry.isImage
    guard imageType || !imagesOnly else { return }
    let key = key
    if let cached = Self.cache.object(forKey: key as NSString) {
      rendered = Rendered(key: key, image: cached)
      return
    }
    if imageType {
      if let image = await ImageThumbnailDecoder.shared.thumbnail(entry.url, pixels: pixels),
        !Task.isCancelled
      { accept(image, key: key) }
      return
    }
    let size = CGSize(width: pixels / 2, height: pixels / 2)
    let job = QLThumbnailGenerator.Request(fileAt: entry.url, size: size, scale: 2,
      representationTypes: [.thumbnail])
    request = job
    if let result = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: job),
      !Task.isCancelled
    {
      accept(result.cgImage, key: key)
    }
  }
}

struct FolderColumn: View {
  let folder: URL
  let highlighted: URL
  let session: Session
  let hidden: Bool
  let choose: (URL) -> Void
  @StateObject private var listing = Listing()

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(folder.path == "/" ? "Macintosh HD" : ContourLayout.folderTitle(folder)).font(
        .caption.weight(.semibold)
      )
      .lineLimit(1).padding(.horizontal, 11).frame(height: 30)
      Divider()
      let current = listing.folder?.path == folder.path && listing.hidden == hidden
      if current, let error = listing.error {
        Text(error).font(.caption).foregroundStyle(.secondary).padding(8)
      }
      List {
        ForEach(current ? listing.entries.filter(\.directory) : []) { entry in
          Button {
            choose(entry.url)
          } label: {
            HStack {
              IconImage(url: entry.url, layoutKey: entry.layoutKey, directory: true)
                .frame(width: 18, height: 18)
              Text(entry.name).font(.system(size: Settings.shared.appearance.textSize)).lineLimit(1)
              Spacer()
              Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }.padding(.vertical, 2).contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityAddTraits(
            entry.url.path == highlighted.path ? .isSelected : []
          )
          .listRowBackground(
            entry.url.path == highlighted.path ? Contour.accent.opacity(0.15) : .clear
          )
          .modifier(FileCopyTarget(folder: entry.url, session: session))
        }
      }.listStyle(.plain)
    }
    .task(id: ColumnRequest(folder: folder, hidden: hidden)) {
      listing.load(folder, hidden: hidden)
    }
    .onDisappear { listing.stop() }
  }

  private struct ColumnRequest: Hashable {
    let folder: URL
    let hidden: Bool
  }
}
