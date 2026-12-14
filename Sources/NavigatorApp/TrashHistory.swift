import SwiftUI

#if SWIFT_PACKAGE
  import NavigatorCore
#endif

struct TrashHistory: View {
  @ObservedObject var session: Session
  @Environment(\.dismiss) var dismiss
  @State var items: [String: Reversal] = [:]
  @State var error: String?
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Mit Navigator in den Papierkorb gelegt").font(.headline)
      if let error { Text(error).foregroundStyle(.red) }
      if items.isEmpty { Text("Keine wiederherstellbaren Einträge.").foregroundStyle(.secondary) }
      ScrollView {
        LazyVStack(alignment: .leading) {
          ForEach(items.keys.sorted(), id: \.self) { id in
            if let r = items[id] {
              HStack {
                VStack(alignment: .leading) {
                  Text(r.to.lastPathComponent)
                  Text(r.to.deletingLastPathComponent().path).font(.caption).foregroundStyle(
                    .secondary)
                }
                Spacer()
                Button("Zurücklegen") {
                  Task {
                    do {
                      try await session.restoreTrashed(r)
                      items.removeValue(forKey: id)
                      try session.engine.database?.remove(bucket: "trash.v1", key: id)
                    } catch { self.error = error.localizedDescription }
                  }
                }.disabled(session.operation != nil || !r.canAttempt)
              }.padding(.vertical, 4)
            }
          }
        }
      }.frame(minHeight: 105)
      HStack {
        Spacer()
        Button("Schließen") { dismiss() }.keyboardShortcut(.cancelAction)
      }
    }.padding(18).frame(width: 540, height: 320).task {
      do {
        let records = try session.engine.database?.values("trash.v1") ?? [:]
        let all = records.compactMapValues {
          try? JSONDecoder().decode(Reversal.self, from: $0)
        }
        if records.count != all.count {
          self.error = "Einige Papierkorbeinträge sind nicht lesbar."
        }
        items = all.filter {
          (try? ObjectIdentity.read($0.value.from).sameObject(as: $0.value.identity)) == true
        }
      } catch { self.error = error.localizedDescription }
    }
  }
}
