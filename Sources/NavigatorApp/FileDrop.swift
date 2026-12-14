import SwiftUI
import UniformTypeIdentifiers

#if SWIFT_PACKAGE
  import NavigatorCore
#endif

/// Existing files are promised as URLs. Drops commit a copy, so a sender never
/// deletes its files on the assumption that Navigator moved them.
struct FileCopyTarget: ViewModifier {
  let folder: URL
  let session: Session
  var enabled = true
  @State private var targeted = false

  @ViewBuilder func body(content: Content) -> some View {
    if enabled {
      content
        .onDrop(
          of: [UTType.fileURL],
          delegate: FileCopyDrop(
            folder: folder, session: session, targeted: $targeted)
        )
        .overlay(alignment: .topTrailing) {
          if targeted {
            RoundedRectangle(cornerRadius: 5)
              .strokeBorder(Color.accentColor, lineWidth: 2)
              .overlay(alignment: .topTrailing) {
                Label(
                  "Kopieren nach " + (folder.path == "/" ? "/" : folder.lastPathComponent),
                  systemImage: "plus.circle.fill"
                )
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
                .padding(2)
              }
              .allowsHitTesting(false)
          }
        }
    } else {
      content
    }
  }
}

private struct FileCopyDrop: DropDelegate {
  let folder: URL
  let session: Session
  @Binding var targeted: Bool

  func validateDrop(info: DropInfo) -> Bool {
    session.operation == nil && session.worker == nil
      && info.hasItemsConforming(to: [UTType.fileURL])
  }

  func dropEntered(info: DropInfo) { targeted = validateDrop(info: info) }
  func dropExited(info: DropInfo) { targeted = false }

  func dropUpdated(info: DropInfo) -> DropProposal? {
    DropProposal(operation: validateDrop(info: info) ? .copy : .forbidden)
  }

  func performDrop(info: DropInfo) -> Bool {
    targeted = false
    guard validateDrop(info: info) else { return false }
    let providers = info.itemProviders(for: [UTType.fileURL])
    guard !providers.isEmpty else { return false }
    let destination: ObjectIdentity
    do {
      let resolved = folder.resolvingSymlinksInPath()
      destination = try ObjectIdentity.read(resolved)
      if DirectoryReader.writable(resolved) == false { throw CocoaError(.fileWriteNoPermission) }
    } catch {
      session.message = folder.path + " · " + error.localizedDescription
      return false
    }
    let batch = FileDropBatch(
      count: providers.count, folder: folder, destination: destination, session: session)
    // Start each load while the drop session still grants access to the providers.
    for (index, provider) in providers.enumerated() {
      provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
        let url = data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
        Task { @MainActor in batch.receive(url, at: index) }
      }
    }
    return true
  }
}

@MainActor private final class FileDropBatch {
  private var pending: Int
  private var items: [URL?]
  private let folder: URL
  private let destination: ObjectIdentity
  private weak var session: Session?

  init(count: Int, folder: URL, destination: ObjectIdentity, session: Session) {
    pending = count
    items = Array(repeating: nil, count: count)
    self.folder = folder
    self.destination = destination
    self.session = session
  }

  func receive(_ url: URL?, at index: Int) {
    items[index] = url
    pending -= 1
    guard pending == 0, let session else { return }
    do {
      let paths = try DropFiles.validated(items, target: folder)
      if !paths.isEmpty { session.execute(paths, .copy, folder, expectedTarget: destination) }
    } catch {
      session.message = error.localizedDescription
    }
  }
}

enum DropFiles {
  static func validated(_ items: [URL?], target: URL) throws -> [URL] {
    let files = items.compactMap { $0 }
    guard target.isFileURL, files.count == items.count,
      files.allSatisfy({ $0.isFileURL && $0.path.hasPrefix("/") && !$0.path.utf8.contains(0) })
    else { throw BrowserError.invalidAddress }

    let destination = target.resolvingSymlinksInPath().standardizedFileURL.path
    var seen = Set<String>()
    return files.map(\.standardizedFileURL).filter { file in
      let parent = file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
      return parent.path != destination
        && seen.insert(parent.appendingPathComponent(file.lastPathComponent).path).inserted
    }
  }
}

struct FileDragItem: Transferable, Identifiable, Sendable {
  let url: URL
  var id: URL { url }

  static var transferRepresentation: some TransferRepresentation {
    DataRepresentation(exportedContentType: .fileURL) { item in
      Data(item.url.absoluteString.utf8)
    }
  }
}

extension View {
  func draggableFiles(_ selection: Set<URL>, enabled: Bool = true) -> some View {
    modifier(FileDragContainer(selection: selection, enabled: enabled))
  }
}

private struct FileDragContainer: ViewModifier {
  let selection: Set<URL>
  let enabled: Bool

  @ViewBuilder func body(content: Content) -> some View {
    if enabled {
      content
        .dragContainer(for: FileDragItem.self) { (ids: [URL]) in
          ids.filter(\.isFileURL).map { FileDragItem(url: $0) }
        }
        .dragContainerSelection(Array(selection))
        .dragConfiguration(
          DragConfiguration(
            operationsWithinApp: .init(allowCopy: true),
            operationsOutsideApp: .init(allowCopy: true)))
    } else {
      content
    }
  }
}

/// The caller resolves URLs against entries already listed in this folder. This modifier
/// only decodes the drag payload and never passes it to the file operation engine.
struct VisualGroupTarget: ViewModifier {
  let enabled: Bool
  let receive: @MainActor ([URL]) -> Void
  @State private var targeted = false

  @ViewBuilder func body(content: Content) -> some View {
    if enabled {
      content
        .onDrop(of: [UTType.fileURL], isTargeted: $targeted) { providers in
          for provider in providers {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
              guard let data, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL
              else { return }
              Task { @MainActor in receive([url]) }
            }
          }
          return !providers.isEmpty
        }
        .background(targeted ? Contour.accent.opacity(0.16) : .clear)
    } else {
      content
    }
  }
}
