import Foundation
import UniformTypeIdentifiers

public enum SearchKind: String, CaseIterable, Identifiable, Codable, Sendable {
  case any = "Alle Typen"
  case folder = "Ordner"
  case image = "Bilder"
  case document = "Dokumente"
  case presentation = "Präsentationen"
  case audio = "Audio"
  case video = "Videos"
  case archive = "Archive"
  public var id: Self { self }

  public var types: [UTType] {
    switch self {
    case .any: []
    case .folder: [.folder]
    case .image: [.image]
    case .document: Self.documentTypes
    case .presentation: [.presentation]
    case .audio: [.audio]
    case .video: [.movie]
    case .archive: [.archive]
    }
  }

  private static let documentTypes: [UTType] =
    [.text, .pdf, .rtf, .spreadsheet, .presentation]
    + ["doc", "docx", "xls", "xlsx", "ppt", "pptx"].compactMap { UTType(filenameExtension: $0) }

  private static let commonExtensions: [SearchKind: Set<String>] = [
    .image: [
      "png", "jpg", "jpeg", "gif", "heic", "heif", "tif", "tiff", "bmp", "webp", "svg", "avif",
    ],
    .document: [
      "txt", "md", "rtf", "pdf", "doc", "docx", "odt", "pages", "xls", "xlsx", "csv",
      "ods", "numbers", "ppt", "pptx", "odp", "key", "html", "json", "xml",
    ],
    .presentation: ["key", "ppt", "pptx", "odp"],
    .audio: ["mp3", "wav", "aiff", "m4a", "aac", "flac", "ogg", "opus", "caf", "alac"],
    .video: ["mov", "mp4", "m4v", "avi", "mkv", "webm", "mpeg", "mpg"],
    .archive: ["zip", "tar", "tgz", "gz", "bz2", "xz", "7z", "rar", "dmg"],
  ]

  public var filenameExtensions: Set<String> { Self.commonExtensions[self] ?? [] }

  public func matches(_ url: URL, folder: Bool) -> Bool {
    if self == .any { return true }
    if self == .folder { return folder }
    if folder { return false }
    let suffix = url.pathExtension.lowercased()
    if filenameExtensions.contains(suffix) { return true }
    let inferred = UTType(filenameExtension: suffix)
    let type =
      if let inferred, !inferred.isDynamic { inferred } else {
        (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? inferred
      }
    guard let type else { return false }
    return types.contains { type.conforms(to: $0) }
  }

}

public enum SearchScope: String, CaseIterable, Identifiable, Codable, Sendable {
  case folder = "Dieser Ordner"
  case tree = "Mit Unterordnern"
  case volume = "Dieses Laufwerk"
  case mac = "Dieser Mac"
  case custom = "Eigener Suchort"
  public var id: Self { self }
}

public struct SearchCriteria: Codable, Hashable, Sendable {
  public var name = ""
  public var suffixes = ""
  public var kind = SearchKind.any
  public var minimumBytes: Int64?
  public var maximumBytes: Int64?
  public var dateFrom: Date?
  public var dateBefore: Date?
  public var useCreationDate = false
  public var tags = ""
  public var content = ""
  public var fuzzy: Bool?
  public var filesOnly: Bool?
  public var otherDateFrom: Date?
  public var otherDateBefore: Date?
  public init() {}

  public var words: [String] { name.split(whereSeparator: \.isWhitespace).map(String.init) }
  public var extensions: [String] {
    suffixes.split(whereSeparator: { $0.isWhitespace || $0 == "," })
      .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() }
      .filter { !$0.isEmpty }
  }
  public var tagNames: [String] {
    tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
  }
  public var contentTerm: String { content.trimmingCharacters(in: .whitespacesAndNewlines) }
  public var isEmpty: Bool {
    filesOnly != true && words.isEmpty && extensions.isEmpty && kind == .any && minimumBytes == nil
      && maximumBytes == nil && dateFrom == nil && dateBefore == nil && tagNames.isEmpty
      && contentTerm.isEmpty && otherDateFrom == nil && otherDateBefore == nil
  }
  public func validate() throws {
    if let minimumBytes, minimumBytes < 0 { throw SearchIssue.bounds }
    if let maximumBytes, maximumBytes < (minimumBytes ?? 0) { throw SearchIssue.bounds }
    if let dateFrom, let dateBefore, dateFrom >= dateBefore { throw SearchIssue.bounds }
    if let otherDateFrom, let otherDateBefore, otherDateFrom >= otherDateBefore {
      throw SearchIssue.bounds
    }
  }

  public func matches(_ url: URL, values: URLResourceValues) -> Bool {
    let folder =
      values.isDirectory == true && values.isPackage != true
      && values.isSymbolicLink != true
    if filesOnly == true && folder { return false }
    if nameScore(url.lastPathComponent) == nil { return false }
    if !extensions.isEmpty && !extensions.contains(url.pathExtension.lowercased()) { return false }
    if !kind.matches(url, folder: folder) { return false }
    if minimumBytes != nil || maximumBytes != nil {
      guard !folder, let size = values.fileSize.map(Int64.init),
        size >= (minimumBytes ?? 0), size <= (maximumBytes ?? .max)
      else { return false }
    }
    if dateFrom != nil || dateBefore != nil {
      guard let date = useCreationDate ? values.creationDate : values.contentModificationDate,
        date >= (dateFrom ?? .distantPast), date < (dateBefore ?? .distantFuture)
      else { return false }
    }
    if otherDateFrom != nil || otherDateBefore != nil {
      guard let date = useCreationDate ? values.contentModificationDate : values.creationDate,
        date >= (otherDateFrom ?? .distantPast), date < (otherDateBefore ?? .distantFuture)
      else { return false }
    }
    return tagNames.allSatisfy { tag in
      (values.tagNames ?? []).contains {
        $0.compare(tag, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
      }
    }
  }

  public var resourceKeys: Set<URLResourceKey> { DirectoryReader.entryKeys }

  public func nameScore(_ label: String) -> Int? {
    let query = words
    guard !query.isEmpty else { return 0 }
    let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    let normalized = label.folding(options: options, locale: .current)
    let stem = (normalized as NSString).deletingPathExtension
    var score = 0
    for word in query {
      let term = word.folding(options: options, locale: .current)
      if normalized == term || stem == term { score += 12 }
      else if normalized.hasPrefix(term) { score += 8 }
      else if normalized.contains(term) { score += 5 }
      else if fuzzy == true && FileSearch.withinOneEdit(term, in: normalized) {
        score += FileSearch.singleEdit(term, stem) ? 2 : 1
      }
      else { return nil }
    }
    return score
  }
}

public enum SearchQuery {
  /// Filters entered in the form and inline operators both constrain the result.
  public static func parsed(_ form: SearchCriteria) throws -> SearchCriteria {
    var result = form
    var terms: [String] = []
    for part in form.words {
      let pieces = part.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
      guard pieces.count == 2 else { terms.append(part); continue }
      let key = pieces[0].lowercased()
      let value = String(pieces[1]).lowercased()
      switch key {
      case "ext":
        let extensions = value.split(separator: ",").map(String.init)
        guard !extensions.isEmpty else { throw SearchIssue.operatorValue(part) }
        try constrainExtensions(extensions, in: &result, operator: part)
      case "type":
        let kind: SearchKind? = switch value {
        case "image", "images", "bild", "bilder": .image
        case "folder", "directory", "ordner": .folder
        case "document", "documents", "dokument", "dokumente": .document
        case "presentation", "presentations", "präsentation", "präsentationen": .presentation
        case "audio": .audio
        case "video", "videos": .video
        case "archive", "archives", "archiv": .archive
        default: nil
        }
        if let kind {
          guard result.kind == .any || result.kind == kind else { throw SearchIssue.operatorConflict }
          result.kind = kind
        } else {
          try constrainExtensions([value], in: &result, operator: part)
        }
      case "size":
        try constrainSize(value, in: &result, operator: part)
      default:
        terms.append(part)
      }
    }
    result.name = terms.joined(separator: " ")
    guard result.kind != .folder || (result.filesOnly != true && result.minimumBytes == nil && result.maximumBytes == nil && result.extensions.isEmpty)
    else { throw SearchIssue.operatorConflict }
    try result.validate()
    return result
  }

  private static func constrainExtensions(
    _ values: [String], in result: inout SearchCriteria, operator formatted: String
  ) throws {
    let clean = Set(values.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) })
    guard clean.allSatisfy({ !$0.isEmpty && $0.unicodeScalars.count <= 32
      && $0.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }
    }) else { throw SearchIssue.operatorValue(formatted) }
    let form = Set(result.extensions)
    let selected = form.isEmpty ? clean : form.intersection(clean)
    guard !selected.isEmpty else { throw SearchIssue.operatorConflict }
    result.suffixes = selected.sorted().joined(separator: ",")
  }

  private static func constrainSize(
    _ text: String, in result: inout SearchCriteria, operator formatted: String
  ) throws {
    let comparison = [">=", "<=", ">", "<", "="].first { text.hasPrefix($0) } ?? "="
    let raw = text.hasPrefix(comparison) ? text.dropFirst(comparison.count) : text[...]
    let number = raw.prefix { $0.isASCII && ($0.isNumber || $0 == "." || $0 == ",") }
    let unit = String(raw.dropFirst(number.count))
    let scales: [String: Decimal] = [
      "": 1, "b": 1, "kb": 1_000, "mb": 1_000_000, "gb": 1_000_000_000, "tb": 1_000_000_000_000,
      "kib": 1_024, "mib": 1_048_576, "gib": 1_073_741_824, "tib": 1_099_511_627_776,
    ]
    let normalized = number.replacingOccurrences(of: ",", with: ".")
    guard normalized.range(of: #"^[0-9]+(?:\.[0-9]+)?$"#, options: .regularExpression) != nil,
      let value = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX")),
      let scale = scales[unit]
    else { throw SearchIssue.operatorValue(formatted) }

    var exact = value * scale
    guard !exact.isNaN, exact <= Decimal(Int64.max) else { throw SearchIssue.operatorValue(formatted) }
    var floorValue = Decimal()
    NSDecimalRound(&floorValue, &exact, 0, .down)
    let floorBytes = NSDecimalNumber(decimal: floorValue).int64Value
    let whole = floorValue == exact
    func lower(_ bytes: Int64) { result.minimumBytes = max(result.minimumBytes ?? 0, bytes) }
    func upper(_ bytes: Int64) { result.maximumBytes = min(result.maximumBytes ?? .max, bytes) }
    switch comparison {
    case ">":
      guard floorBytes < .max else { throw SearchIssue.operatorConflict }
      lower(floorBytes + 1)
    case ">=": lower(whole ? floorBytes : floorBytes + 1)
    case "<":
      guard !whole || floorBytes > 0 else { throw SearchIssue.operatorConflict }
      upper(whole ? floorBytes - 1 : floorBytes)
    case "<=": upper(floorBytes)
    default:
      guard whole else { throw SearchIssue.operatorConflict }
      lower(floorBytes)
      upper(floorBytes)
    }
  }
}

public enum SearchIssue: LocalizedError {
  case bounds, indexRequired, indexUnavailable, indexTimeout, operatorConflict
  case operatorValue(String)
  public var errorDescription: String? {
    switch self {
    case .bounds: "Prüfe Unter- und Obergrenze für Größe und Datum."
    case .operatorConflict: "Die Eingaben für Typ, Endung oder Größe widersprechen einander."
    case .operatorValue(let text): "Ungültiger Suchoperator „\(text)“. Beispiele: type:pdf, ext:png und size:>10MB."
    case .indexRequired: "Die Inhaltssuche erfordert den Spotlight-Index."
    case .indexUnavailable:
      "Spotlight konnte die Anfrage nicht starten. Suche direkt in einem Ordner oder prüfe die Spotlight-Einstellungen."
    case .indexTimeout:
      "Spotlight hat nicht rechtzeitig geantwortet. Versuche es erneut oder suche direkt in einem Ordner."
    }
  }
}

public struct SearchReport: Sendable {
  public let entries: [Entry]
  public let unreadable: Int
  public let limited: Bool
  public var accessDenied = 0
  public var contentSkipped = 0
  public var examined = 0
}

public enum FileSearch {
  public static let resultLimit = 1500

  public static func directory(
    _ root: URL, recursive: Bool, hidden: Bool, criteria: SearchCriteria, limit: Int = resultLimit,
    scanContent: Bool = false, progress: (@Sendable (SearchReport) -> Void)? = nil
  ) throws -> SearchReport {
    try Task.checkCancellation()
    try criteria.validate()
    let term = criteria.contentTerm
    guard scanContent || term.isEmpty else { throw SearchIssue.indexRequired }
    let keys = criteria.resourceKeys
    let root = root.resolvingSymlinksInPath()
    let original = try DirectoryReader.verifyReadAccess(root)
    let rootPath = root.standardizedFileURL.path
    var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
    if !recursive { options.insert(.skipsSubdirectoryDescendants) }
    if !hidden { options.insert(.skipsHiddenFiles) }
    var failures = 0
    var denied = 0
    var rootError: Error?
    let iterator = FileManager.default.enumerator(
      at: root, includingPropertiesForKeys: Array(keys), options: options
    ) { url, error in
      if url.resolvingSymlinksInPath().standardizedFileURL.path == rootPath {
        rootError = error
        return false
      }
      failures += 1
      if FileAccessMessage.denied(error) { denied += 1 }
      return true
    }
    guard let iterator else { throw CocoaError(.fileReadUnknown) }
    var entries: [Entry] = []
    var folderKeys: [String: String] = [:]
    var writableParents: [String: Bool] = [:]
    var more = false
    var skipped = 0
    var examined = 0
    let clock = ContinuousClock()
    var last = clock.now
    var hasReported = false

    func snapshot() -> SearchReport {
      SearchReport(
        entries: DirectoryReader.sorted(entries), unreadable: failures, limited: more,
        accessDenied: denied, contentSkipped: skipped, examined: examined)
    }

    for case let url as URL in iterator {
      try Task.checkCancellation()
      examined += 1
      do {
        let values = try url.resourceValues(forKeys: keys)
        if values.isSymbolicLink == true { iterator.skipDescendants() }
        if criteria.matches(url, values: values) {
          var matches = true
          if !term.isEmpty {
            if values.isDirectory == true || values.isSymbolicLink == true {
              matches = false
            } else {
              switch try LocalContentScan.read(url, term: term) {
              case .found: break
              case .absent: matches = false
              case .skipped:
                skipped += 1
                matches = false
              }
            }
          }
          if matches {
            if entries.count == max(1, limit) {
              more = true
              break
            }
            let parent = url.deletingLastPathComponent()
            let key =
              folderKeys[parent.path] ?? (try? DirectoryReader.folderKey(parent)) ?? parent.path
            folderKeys[parent.path] = key
            var item = DirectoryReader.entry(url, values: values, folderKey: key)
            let writable = writableParents[parent.path] ?? DirectoryReader.writable(parent)
            writableParents[parent.path] = writable
            item.parentWritable = writable
            entries.append(item)
          }
        }
      } catch is CancellationError { throw CancellationError() } catch {
        failures += 1
        if FileAccessMessage.denied(error) { denied += 1 }
      }
      if let progress,
        (!hasReported && !entries.isEmpty) || last.duration(to: clock.now) >= .milliseconds(250)
      {
        progress(snapshot())
        hasReported = true
        last = clock.now
      }
    }
    try Task.checkCancellation()
    if let rootError { throw rootError }
    guard try DirectoryReader.verifyReadAccess(root).sameObject(as: original) else {
      throw BrowserError.changed
    }
    return snapshot()
  }

  public static func directories(
    _ roots: [URL], recursive: Bool, hidden: Bool, criteria: SearchCriteria,
    limit: Int = resultLimit, progress: (@Sendable (SearchReport) -> Void)? = nil
  ) throws -> SearchReport {
    try Task.checkCancellation()
    var seen = Set<String>()
    let paths = roots.filter(\.isFileURL).map { $0.resolvingSymlinksInPath().standardizedFileURL }
      .filter { seen.insert($0.path).inserted }
    guard !paths.isEmpty else { throw BrowserError.invalidAddress }
    let uniqueRoots = recursive ? paths.filter { path in
      !paths.contains { parent in
        parent.path != path.path && path.path.hasPrefix(parent.path == "/" ? "/" : parent.path + "/")
      }
    } : paths

    var combined = SearchReport(entries: [], unreadable: 0, limited: false)
    var lastError: Error?
    var successes = 0
    for (index, root) in uniqueRoots.enumerated() {
      try Task.checkCancellation()
      let remain = max(1, limit) - combined.entries.count
      guard remain > 0 else {
        combined = adding(combined, SearchReport(entries: [], unreadable: 0, limited: true))
        break
      }
      let prior = combined
      do {
        let update: (@Sendable (SearchReport) -> Void)?
        if let progress {
          update = { progress(adding(prior, $0)) }
        } else {
          update = nil
        }
        let report = try directory(root, recursive: recursive, hidden: hidden,
          criteria: criteria, limit: remain, scanContent: true, progress: update)
        combined = adding(combined, report)
        successes += 1
        if index + 1 < uniqueRoots.count { progress?(combined) }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        lastError = error
        combined = adding(combined, SearchReport(entries: [], unreadable: 1, limited: false,
          accessDenied: FileAccessMessage.denied(error) ? 1 : 0))
      }
    }
    if successes == 0, let lastError { throw lastError }
    return combined
  }

  private static func adding(_ first: SearchReport, _ last: SearchReport) -> SearchReport {
    var paths = Set<String>()
    let entries = (first.entries + last.entries).filter {
      paths.insert($0.url.standardizedFileURL.path).inserted
    }
    return SearchReport(entries: entries, unreadable: first.unreadable + last.unreadable,
      limited: first.limited || last.limited, accessDenied: first.accessDenied + last.accessDenied,
      contentSkipped: first.contentSkipped + last.contentSkipped, examined: first.examined + last.examined)
  }

  public static func suggestions(_ candidates: [String], typing: String, limit: Int = 5) -> [String]
  {
    let query = typing.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty, limit > 0 else { return [] }
    let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    let prefix = query.folding(options: options, locale: .current)
    var seen = Set<String>()
    var suggestions: [String] = []
    for name in candidates {
      let key = name.folding(options: options, locale: .current)
      if key != prefix, key.hasPrefix(prefix), seen.insert(key).inserted {
        suggestions.append(name)
        if suggestions.count == limit { break }
      }
    }
    return suggestions
  }

  public static func withinOneEdit(_ query: String, in candidate: String) -> Bool {
    guard (4...32).contains(query.count) else { return false }
    return candidate.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains {
      singleEdit(query, String($0))
    }
  }

  static func singleEdit(_ query: String, _ candidate: String) -> Bool {
    guard abs(query.count - candidate.count) <= 1 else { return false }
    let left = Array(query), right = Array(candidate)
    if left.count == right.count {
      let different = left.indices.filter { left[$0] != right[$0] }
      if different.count <= 1 { return true }
      guard different.count == 2 else { return false }
      let a = different[0], b = different[1]
      return b == a + 1 && left[a] == right[b] && left[b] == right[a]
    }
    let short = left.count < right.count ? left : right
    let long = left.count < right.count ? right : left
    let prefix = zip(short, long).prefix(while: { $0.0 == $0.1 }).count
    return short.dropFirst(prefix).elementsEqual(long.dropFirst(prefix + 1))
  }

  /// Revalidate indexed URLs against the live filesystem, including hidden ancestors.
  public static func indexed(
    _ urls: [URL], root: URL?, immediate: Bool, hidden: Bool, criteria: SearchCriteria,
    indexLimited: Bool = false
  ) throws -> SearchReport {
    try criteria.validate()
    var seen = Set<String>()
    var failures = 0
    var denied = 0
    var items: [Entry] = []
    var limited = indexLimited
    let base = root?.resolvingSymlinksInPath().standardizedFileURL.path
    let keys = criteria.resourceKeys.union([.isHiddenKey])
    var folderKeys: [String: String] = [:]
    var writableParents: [String: Bool] = [:]
    var hiddenParents: [String: Bool] = [:]
    func parentIsHidden(_ start: URL) -> Bool {
      var folder = start
      var checked: [String] = []
      var hidden = false
      while folder.path != "/", folder.path != base {
        if let known = hiddenParents[folder.path] { hidden = known; break }
        checked.append(folder.path)
        if (try? folder.resourceValues(forKeys: [.isHiddenKey]).isHidden) == true {
          hidden = true
          break
        }
        folder.deleteLastPathComponent()
      }
      for path in checked { hiddenParents[path] = hidden }
      return hidden
    }

    for candidate in urls where candidate.isFileURL {
      try Task.checkCancellation()
      let parent = candidate.deletingLastPathComponent().resolvingSymlinksInPath()
        .standardizedFileURL
      let url = parent.appendingPathComponent(candidate.lastPathComponent)
      if !seen.insert(url.path).inserted { continue }
      if let base {
        let prefix = base == "/" ? "/" : base + "/"
        guard url.path != base, url.path.hasPrefix(prefix),
          !immediate || parent.path == base
        else { continue }
      }
      if !hidden {
        let path = base.map { String(url.path.dropFirst($0.count)) } ?? url.path
        if path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) || parentIsHidden(parent) {
          continue
        }
      }
      do {
        let values = try url.resourceValues(forKeys: keys)
        guard hidden || values.isHidden != true, criteria.matches(url, values: values),
          FileManager.default.fileExists(atPath: url.path) || values.isSymbolicLink == true
        else { continue }
        if items.count == resultLimit {
          limited = true
          break
        }
        let key = folderKeys[parent.path] ?? (try? DirectoryReader.folderKey(parent)) ?? parent.path
        folderKeys[parent.path] = key
        var item = DirectoryReader.entry(url, values: values, folderKey: key)
        let writable = writableParents[parent.path] ?? DirectoryReader.writable(parent)
        writableParents[parent.path] = writable
        item.parentWritable = writable
        items.append(item)
      } catch {
        failures += 1
        if FileAccessMessage.denied(error) { denied += 1 }
      }
    }
    return SearchReport(
      entries: DirectoryReader.sorted(items), unreadable: failures, limited: limited,
      accessDenied: denied, examined: seen.count)
  }
}

public struct TabSearch: Codable, Hashable, Sendable {
  public var visible = false
  public var scope: SearchScope
  public var customFolder: URL?
  public var customFolders: [URL]?
  public var submitted: SubmittedSearch?
  public var selectedResult: URL?
  public var collapsedResultGroups: Set<String>?
  public var anchoredRoot: URL?
  public var searchFolders: [URL] { customFolders ?? customFolder.map { [$0] } ?? [] }
  public var criteria = SearchCriteria()
  public var includeHidden = false
  public var minimum = ""
  public var maximum = ""
  public var sort = SearchSort.relevance
  public var grouping = EntryGrouping.none
  public var executed = false
  public var literal: Bool?

  public init(scope: SearchScope = .tree) {
    self.scope = scope
    criteria.fuzzy = true
  }
}

public struct SubmittedSearch: Codable, Hashable, Sendable {
  public let scope: SearchScope
  public let roots: [URL]
  public let filters: SearchCriteria
  public let includeHidden: Bool

  public init(scope: SearchScope, roots: [URL], filters: SearchCriteria, includeHidden: Bool) {
    self.scope = scope
    self.roots = roots
    self.filters = filters
    self.includeHidden = includeHidden
  }
}

public enum SearchSort: String, Codable, CaseIterable, Identifiable, Sendable {
  case relevance = "Relevanz"
  case name = "Name"
  case location = "Speicherort"
  case kind = "Art"
  case size = "Größe"
  case date = "Änderungsdatum"
  public var id: Self { self }

  public func sorted(_ entries: [Entry], criteria: SearchCriteria) -> [Entry] {
    let scores = self == .relevance
      ? Dictionary(uniqueKeysWithValues: entries.map { ($0.url, criteria.nameScore($0.name) ?? 0) })
      : [:]
    return entries.sorted { first, second in
      switch self {
      case .relevance:
        let a = scores[first.url] ?? 0, b = scores[second.url] ?? 0
        if a != b { return a > b }
      case .size:
        if first.size != second.size { return (first.size ?? -1) > (second.size ?? -1) }
      case .date:
        if first.modified != second.modified {
          return (first.modified ?? .distantPast) > (second.modified ?? .distantPast)
        }
      case .location:
        let a = first.url.deletingLastPathComponent().path
        let b = second.url.deletingLastPathComponent().path
        if a != b { return a.localizedStandardCompare(b) == .orderedAscending }
      case .kind:
        let a = first.kindLabel, b = second.kindLabel
        if a != b { return a.localizedStandardCompare(b) == .orderedAscending }
      case .name: break
      }
      let comparison = first.name.localizedStandardCompare(second.name)
      return comparison == .orderedSame
        ? first.url.path < second.url.path : comparison == .orderedAscending
    }
  }
}

public struct SavedSearch: Identifiable, Codable, Equatable, Sendable {
  public var id = UUID()
  public let title: String
  public let search: TabSearch
  public init(title: String, search: TabSearch) {
    self.title = title
    self.search = search
  }
}

public struct SearchLibrary: Codable, Equatable, Sendable {
  public var recent: [String] = []
  public var saved: [SavedSearch] = []
  public init() {}

  public mutating func record(_ term: String) {
    let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return }
    recent.removeAll { $0.compare(query, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    recent = Array(([query] + recent).prefix(12))
  }
}
