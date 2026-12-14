import SwiftUI

#if SWIFT_PACKAGE
  import NavigatorCore
#endif

struct PathBar<Actions: View>: View {
  @ObservedObject var s: Session
  let p: Int
  let compact: Bool
  @ViewBuilder let actions: () -> Actions
  @State var edit = false
  @State var text = ""
  @FocusState var focus: Bool
  var tab: TabState { s.tab(p) }
  var parts: [URL] {
    var u = tab.history.current.standardizedFileURL
    var all = [u]
    while u.path != "/" && !u.path.isEmpty {
      u.deleteLastPathComponent()
      all.append(u)
    }
    return all.reversed()
  }
  var body: some View {
    HStack(spacing: 4) {
      Button {
        s.followHistory(p, back: true)
      } label: {
        Image(systemName: "chevron.left")
      }
      .buttonStyle(ContourButtonStyle()).disabled(tab.history.back.isEmpty)
      .accessibilityLabel("Zurück").help("Zurück")
      if !compact || edit {
        Button {
          s.followHistory(p, back: false)
        } label: {
          Image(systemName: "chevron.right")
        }
        .buttonStyle(ContourButtonStyle()).disabled(tab.history.forward.isEmpty)
        .accessibilityLabel("Vorwärts").help("Vorwärts")
        Button {
          s.navigate(tab.history.current.deletingLastPathComponent(), p)
        } label: {
          Image(systemName: "arrow.up")
        }
        .buttonStyle(ContourButtonStyle()).disabled(tab.history.current.path == "/")
        .accessibilityLabel("Übergeordneter Ordner").help("Übergeordneter Ordner")
      } else {
        Menu {
          Button("Vorwärts", systemImage: "chevron.right") { s.followHistory(p, back: false) }
            .disabled(tab.history.forward.isEmpty)
          Button("Übergeordneter Ordner", systemImage: "arrow.up") {
            s.navigate(tab.history.current.deletingLastPathComponent(), p)
          }.disabled(tab.history.current.path == "/")
          Button("Pfad bearbeiten", systemImage: "pencil", action: start)
          Button("Pfad kopieren", systemImage: "document.on.document", action: copyPath)
        } label: {
          Image(systemName: "ellipsis")
        }.menuStyle(.borderlessButton).fixedSize()
          .accessibilityLabel("Weitere Navigation").help("Vorwärts, übergeordneter Ordner und Pfad")
      }
      if edit {
        TextField("Vollständiger Pfad", text: $text).textFieldStyle(.roundedBorder)
          .focused($focus).onSubmit {
            do {
              let u = try DirectoryReader.address(text)
              if s.navigate(u, p) { edit = false }
            } catch { s.message = error.localizedDescription }
          }.onExitCommand { edit = false }
      } else {
        ViewThatFits(in: .horizontal) {
          breadcrumb(keeping: parts.count).fixedSize(horizontal: true, vertical: false)
          breadcrumb(keeping: 2).fixedSize(horizontal: true, vertical: false)
          breadcrumb(keeping: 1)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, minHeight: 27, alignment: .leading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
        if !compact {
          Button(action: start) {
            Image(systemName: "pencil")
          }.buttonStyle(ContourButtonStyle()).accessibilityLabel("Vollständigen Pfad bearbeiten")
            .help("Vollständigen Pfad bearbeiten (⌘L)")
        }
        actions().fixedSize(horizontal: true, vertical: false)
      }
    }
      .buttonStyle(.borderless).padding(.horizontal, 8).padding(.vertical, 4)
      .contextMenu { Button("Pfad kopieren", action: copyPath) }
      .onReceive(NotificationCenter.default.publisher(for: .editAddress)) { n in
        if n.object as? Session === s, s.state.side == p { start() }
      }
      .onChange(of: tab.id) { edit = false }
      .onChange(of: tab.history.current) { edit = false }
  }
  private func breadcrumb(keeping count: Int) -> some View {
    let segments = ContourLayout.breadcrumbSegments(parts, keeping: count)
    return HStack(spacing: 3) {
      if !segments.hidden.isEmpty {
        Menu {
          ForEach(segments.hidden, id: \.path) { segment in
            segmentButton(segment)
          }
        } label: {
          Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton).fixedSize()
        .accessibilityLabel("Übergeordnete Pfadsegmente")
        .help("Übergeordnete Pfadsegmente")
      }
      ForEach(segments.visible, id: \.path) { segment in
        let current = segment.path == tab.history.current.path
        segmentButton(segment)
          .modifier(FileCopyTarget(folder: segment, session: s))
          .layoutPriority(current ? 1 : 0)
        ChildMenu(url: segment) { s.navigate($0, p) }
          .fixedSize()
      }
    }
  }

  private func segmentButton(_ url: URL) -> some View {
    Button(url.path == "/" ? "Macintosh HD" : ContourLayout.folderTitle(url)) {
      s.navigate(url, p)
    }
    .buttonStyle(ContourButtonStyle(selected: url.path == tab.history.current.path))
    .lineLimit(1)
    .truncationMode(.middle)
    .help(url.path)
  }
  private func copyPath() {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(tab.history.current.path, forType: .string)
  }

  func start() {
    s.state.side = p
    text = tab.history.current.path
    edit = true
    let tabID = tab.id
    Task { @MainActor in
      if edit && tab.id == tabID { focus = true }
    }
  }
}
struct ChildMenu: View {
  let url: URL, select: (URL) -> Void
  @State var shown = false
  @State var items: [Entry] = []
  @State var error: String?
  @State var loading = false
  var body: some View {
    Button {
      shown.toggle()
    } label: {
      Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
        .foregroundStyle(.secondary).padding(.horizontal, 2)
    }.accessibilityLabel("Unterordner von " + url.lastPathComponent)
      .popover(isPresented: $shown) {
        ScrollView {
          VStack(alignment: .leading, spacing: 7) {
            if loading {
              ProgressView()
            } else if let error {
              Text(error)
            } else if items.isEmpty {
              Text("Keine Unterordner").foregroundStyle(.secondary)
            }
            ForEach(items) { e in
              Button {
                shown = false
                select(e.url)
              } label: {
                Label(e.name, systemImage: "folder")
              }.buttonStyle(.plain)
            }
          }.padding(12)
        }.frame(width: 235, height: 220).task {
          loading = true
          do {
            let u = url
            let worker = Task.detached { try DirectoryReader.read(u).filter(\.directory) }
            let children = try await withTaskCancellationHandler(
              operation: { try await worker.value }, onCancel: { worker.cancel() })
            guard !Task.isCancelled else { return }
            items = children
            error = nil
          } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
          }
          loading = false
        }
      }
  }
}
