import SwiftUI

#if SWIFT_PACKAGE
  import NavigatorCore
#endif

struct TagEditor: View {
  let originals: [URL: ObjectIdentity]
  let engine: FileEngine
  let changed: () -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var tags: [String: Int] = [:]
  @State private var messages: [String] = []
  @State private var name = ""
  @State private var busy = true
  private var urls: [URL] { originals.keys.sorted { $0.path < $1.path } }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Finder-Tags").font(.headline)
      Text(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) ausgewählte Objekte")
        .foregroundStyle(.secondary).lineLimit(2)
      List {
        ForEach(
          tags.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, id: \.self
        ) { tag in
          HStack {
            Label(tag, systemImage: "tag")
            Spacer()
            if urls.count > 1 {
              Text("\(tags[tag] ?? 0) / \(urls.count)").foregroundStyle(.secondary)
            }
            Button {
              update(tag: tag, adding: false)
            } label: {
              Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless).accessibilityLabel("Tag \(tag) entfernen").disabled(busy)
          }
        }
      }.overlay {
        if tags.isEmpty && !busy { Text("Keine Tags").foregroundStyle(.secondary) }
        if busy { ProgressView().controlSize(.small) }
      }
      if !messages.isEmpty {
        ScrollView {
          Text(messages.joined(separator: "\n")).font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: 63)
      }
      HStack {
        TextField("Tagname", text: $name).onSubmit(add)
        Button("Hinzufügen", action: add)
          .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
      }
      HStack {
        Spacer()
        Button("Fertig") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
      }
    }.padding(16).frame(width: 420, height: 365)
      .interactiveDismissDisabled(busy)
      .task { await reload() }
  }

  private func add() {
    guard !busy else { return }
    update(tag: name, adding: true)
  }

  private func update(tag: String, adding: Bool) {
    guard !busy else { return }
    busy = true
    let originals = originals
    let engine = engine
    Task {
      let failures = await Task.detached {
        originals.compactMap { url, identity in
          do {
            try engine.changeTag(tag, on: url, adding: adding, expectedSource: identity)
            return nil as String?
          } catch { return url.lastPathComponent + " · " + error.localizedDescription }
        }
      }.value
      if adding && failures.isEmpty { name = "" }
      changed()
      await reload(extra: failures)
    }
  }

  private func reload(extra: [String] = []) async {
    let originals = originals
    let report = await Task.detached {
      var summary: [String: Int] = [:]
      var failures: [String] = []
      for (url, identity) in originals {
        do {
          guard try ObjectIdentity.read(url).sameObject(as: identity) else {
            throw BrowserError.changed
          }
          for tag in Set(try FinderTags.names(for: url)) { summary[tag, default: 0] += 1 }
        } catch { failures.append(url.lastPathComponent + " · " + error.localizedDescription) }
      }
      return (summary, failures)
    }.value
    tags = report.0
    messages = Array(Set(extra + report.1)).sorted()
    busy = false
  }
}
