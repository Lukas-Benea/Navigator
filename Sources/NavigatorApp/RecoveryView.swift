import SwiftUI

#if SWIFT_PACKAGE
  import NavigatorCore
#endif

struct RecoveryView: View {
  let engine: FileEngine
  let changed: () -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var entries: [RecoveryEntry] = []
  @State private var unreadable = 0
  @State private var selection: String?
  @State private var currentReview: (id: String, details: RecoveryReview)?
  @State private var checking = false
  @State private var error: String?
  @State private var confirmation: Request?
  @State private var visiblePaths = 25

  private enum Request: Identifiable {
    case acknowledge(RecoveryEntry)
    case removeEmptyStage(RecoveryEntry)
    case restoreOriginal(RecoveryEntry)

    var entry: RecoveryEntry {
      switch self {
      case .acknowledge(let entry), .removeEmptyStage(let entry), .restoreOriginal(let entry): entry
      }
    }
    var id: String { entry.id }
    var title: String {
      switch self {
      case .acknowledge: "Auftrag als geprüft markieren?"
      case .removeEmptyStage: "Leeren Zwischenordner entfernen?"
      case .restoreOriginal: "Original an den Ausgangsort zurücklegen?"
      }
    }
    var explanation: String {
      switch self {
      case .acknowledge: "Nur der Hinweis im Navigator-Journal wird entfernt."
      case .removeEmptyStage:
        "Navigator prüft erneut, ob der Zwischenordner identisch und leer ist."
      case .restoreOriginal:
        "Navigator prüft das Original und das freie Ziel erneut. Eine bereits veröffentlichte Kopie bleibt erhalten."
      }
    }
    var action: String {
      switch self {
      case .acknowledge: "Als geprüft markieren"
      case .removeEmptyStage: "Leeren Ordner entfernen"
      case .restoreOriginal: "Original zurücklegen"
      }
    }
  }

  private var selected: RecoveryEntry? { entries.first { $0.id == selection } }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Wiederherstellung von Dateiaufträgen").font(.headline)
      Text("Vergleiche den letzten protokollierten Schritt mit dem aktuellen Dateizustand.")
        .foregroundStyle(.secondary)
      if unreadable > 0 {
        Label(
          "\(unreadable) Journaleinträge sind unlesbar.", systemImage: "exclamationmark.triangle")
      }
      if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
      if let selected {
        HSplitView {
          List(selection: $selection) {
            ForEach(entries) { entry in
              VStack(alignment: .leading, spacing: 3) {
                Text(entry.intent.action)
                Text(entry.intent.target.lastPathComponent).foregroundStyle(.secondary).lineLimit(1)
              }.padding(.vertical, 3).tag(entry.id)
            }
          }.frame(minWidth: 190, idealWidth: 215)
          details(selected).frame(minWidth: 355)
        }
      } else if checking {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if entries.isEmpty {
        ContentUnavailableView(
          "Keine prüfbaren Aufträge", systemImage: "checkmark.circle")
      } else {
        Button("Ersten Auftrag anzeigen") { selection = entries.first?.id }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      HStack {
        Button("Aktualisieren") { Task { await reload() } }.disabled(checking)
        Spacer()
        Button("Schließen") { dismiss() }.keyboardShortcut(.cancelAction)
      }
    }
    .padding(18).frame(width: 735, height: 490)
    .task { await reload() }
    .task(id: selection) {
      visiblePaths = 25
      await inspectSelected()
    }
    .confirmationDialog(
      confirmation?.title ?? "",
      isPresented: Binding(
        get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
      titleVisibility: .visible, presenting: confirmation
    ) { request in
      Button(request.action) { Task { await apply(request) } }
    } message: { request in
      Text(request.explanation)
    }
  }

  private func details(_ entry: RecoveryEntry) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        Text(entry.intent.action).font(.title3.weight(.semibold))
        if let time = entry.started {
          Text(time.formatted(date: .abbreviated, time: .standard))
            .foregroundStyle(.secondary)
        }
        Text("Letzter protokollierter Schritt").font(.subheadline.weight(.semibold))
        Text(entry.intent.phase ?? "Kein Schritt im älteren Journaleintrag gespeichert.")
        Divider()
        Text("Aktueller Dateizustand").font(.subheadline.weight(.semibold))
        if let review = currentReview, review.id == entry.id {
          ForEach(review.details.points) { point in
            VStack(alignment: .leading, spacing: 3) {
              HStack {
                Text(point.title).fontWeight(.medium)
                Spacer()
                if point.canReveal {
                  Button("Im Finder zeigen") {
                    NSWorkspace.shared.activateFileViewerSelecting([point.url])
                  }.buttonStyle(.link)
                }
              }
              Text(point.url.path).font(.caption).textSelection(.enabled)
              Text(point.status.rawValue).font(.caption).foregroundStyle(.secondary)
            }
          }
          if let expected = entry.affectedCount {
            Divider()
            Text("Betroffene Pfade").font(.subheadline.weight(.semibold))
            if review.details.affectedPaths.count == expected {
              ForEach(
                Array(review.details.affectedPaths.prefix(visiblePaths).enumerated()), id: \.offset
              ) {
                _, path in
                Text(path.path).font(.caption).textSelection(.enabled)
              }
              if visiblePaths < expected {
                Button("Weitere Pfade anzeigen") { visiblePaths += 25 }.buttonStyle(.link)
              }
            } else {
              Text("Der Auftragsplan mit \(expected) Pfaden ist nicht lesbar.")
                .foregroundStyle(.secondary)
            }
          }
          Divider()
          if review.details.canRestoreOriginal {
            Button("Original zurücklegen …") { confirmation = .restoreOriginal(entry) }
              .disabled(checking)
          }
          if review.details.canRemoveEmptyStage {
            Button("Leeren Zwischenordner entfernen …") {
              confirmation = .removeEmptyStage(entry)
            }.disabled(checking)
          }
          Button("Als geprüft markieren …") { confirmation = .acknowledge(entry) }
            .disabled(checking)
        } else if checking {
          ProgressView().controlSize(.small)
        }
      }.frame(maxWidth: .infinity, alignment: .leading).padding(9)
    }
  }

  private func reload() async {
    checking = true
    currentReview = nil
    error = nil
    let engine = engine
    let result = await Task.detached { Result { try engine.recoveryEntries() } }.value
    guard !Task.isCancelled else { return }
    switch result {
    case .success(let snapshot):
      entries = snapshot.entries
      unreadable = snapshot.unreadable
      if !entries.contains(where: { $0.id == selection }) { selection = entries.first?.id }
    case .failure(let failure):
      entries = []
      selection = nil
      error = failure.localizedDescription
    }
    checking = false
    await inspectSelected()
  }

  private func inspectSelected() async {
    currentReview = nil
    guard let entry = selected else { return }
    let engine = engine
    checking = true
    let result = await Task.detached { Result { try engine.inspectRecovery(entry) } }.value
    guard !Task.isCancelled, selection == entry.id else { return }
    checking = false
    switch result {
    case .success(let review): currentReview = (entry.id, review)
    case .failure(let failure): error = failure.localizedDescription
    }
  }

  private func apply(_ request: Request) async {
    checking = true
    error = nil
    let engine = engine
    let result = await Task.detached {
      Result {
        switch request {
        case .acknowledge(let entry): try engine.acknowledgeRecovery(entry)
        case .removeEmptyStage(let entry): try engine.removeEmptyRecoveryStage(entry)
        case .restoreOriginal(let entry): try engine.restoreRecoveryOriginal(entry)
        }
      }
    }.value
    await reload()
    if case .failure(let failure) = result { error = failure.localizedDescription }
    changed()
  }
}
