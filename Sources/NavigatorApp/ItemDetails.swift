import Foundation

struct ItemDetails: Sendable {
  struct Row: Identifiable, Sendable {
    let title: String
    let value: String
    var id: String { title }
  }

  let path: String
  let directory: Bool
  let lines: [Row]

  static func read(_ url: URL) throws -> Self {
    let values = try url.resourceValues(forKeys: [
      .localizedTypeDescriptionKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey,
      .tagNamesKey, .isWritableKey, .isDirectoryKey, .isPackageKey,
    ])
    var rows: [Row] = []
    func add(_ title: String, _ value: String?) {
      if let value, !value.isEmpty { rows.append(Row(title: title, value: value)) }
    }
    let directory = values.isDirectory == true && values.isPackage != true
    add("Art", values.localizedTypeDescription)
    if !directory {
      add(
        "Größe",
        values.fileSize.map {
          ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
        })
    }
    add("Erstellt", values.creationDate?.formatted(date: .abbreviated, time: .shortened))
    add("Geändert", values.contentModificationDate?.formatted(date: .abbreviated, time: .shortened))
    add("Tags", values.tagNames?.joined(separator: ", "))
    add("Zugriff", values.isWritable.map { $0 ? "Beschreibbar" : "Schreibgeschützt" })
    return Self(path: url.path, directory: directory, lines: rows)
  }

  static func information(_ url: URL) throws -> String {
    let details = try read(url)
    return ([details.path] + details.lines.map { $0.title + " · " + $0.value }).joined(
      separator: "\n")
  }
}
