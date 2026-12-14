import Foundation

public struct NaturalSearchFilter: Identifiable, Equatable, Sendable {
  public let title: String
  public let phrase: String
  public var id: String { phrase }
}

public struct NaturalSearchInterpretation: Equatable, Sendable {
  public let criteria: SearchCriteria
  public let filters: [NaturalSearchFilter]
  public let clarification: String?
  public let suggestedQuery: String?
}

public enum NaturalSearch {
  public static func interpret(
    _ form: SearchCriteria, now: Date = Date(), calendar: Calendar = .current
  ) -> NaturalSearchInterpretation {
    let source = form.words.joined(separator: " ")
    var scanner = Scanner(remainder: source, criteria: form)
    let qualifiedVideo = scanner.take(#"^große[nr]? videos?(?=\s|$)"#)
    let type = qualifiedVideo ?? scanner.take(
      #"^(pdfs?|bild(?:er)?|fotos?|videos?|präsentation(?:en)?|dokumente?|datei(?:en)?)(?=\s|$)"#)
    if let type {
      let kind: SearchKind? = switch type.lowercased() {
      case "bild", "bilder", "foto", "fotos": .image
      case "video", "videos": .video
      case "präsentation", "präsentationen": .presentation
      case "dokument", "dokumente": .document
      default: qualifiedVideo == nil ? nil : .video
      }
      if let kind {
        scanner.add(type, title: kind.rawValue)
        if form.kind == .any || form.kind == kind {
          scanner.criteria.kind = kind
        } else {
          scanner.issue = "Erkannter Dateityp und ausgewählter Typfilter passen nicht zusammen."
        }
      } else if type.lowercased().hasPrefix("pdf") {
        scanner.add(type, title: "PDF")
        scanner.operators.append("ext:pdf")
      } else if scanner.remainder.isEmpty {
        return .init(criteria: form, filters: [], clarification: nil, suggestedQuery: nil)
      } else {
        scanner.add(type, title: "Nur Dateien")
        scanner.criteria.filesOnly = true
      }
    }

    var hasSize = false
    while !scanner.remainder.isEmpty {
      if let inline = scanner.take(#"^(?:type|ext|size):[^ ]*(?= |$)"#) {
        scanner.operators.append(inline)
        continue
      }
      let datePattern = #"^(?:(erstellt|geändert) )?(?:von )?(vorgestern|gestern|heute|letzte[nr]? woche|diese[nr]? woche|letzte[nr]? monat|diese[nr]? monat)(?=\s|$)"#
      if let date = scanner.takeGroups(datePattern),
        let interval = period(date[2].lowercased(), now: now, calendar: calendar)
      {
        let created = date[1].lowercased() == "erstellt"
        scanner.constrain(interval, primary: created == form.useCreationDate)
        let periodLabel = switch date[2].lowercased() {
        case "letzter woche", "letzten woche": "letzte Woche"
        case "dieser woche", "diesen woche": "diese Woche"
        case "letzten monat", "letzte monat", "letzter monat": "letzter Monat"
        case "diesen monat", "diese monat", "dieser monat": "dieser Monat"
        default: date[2].lowercased()
        }
        scanner.add(date[0], title: (created ? "Erstellt · " : "Geändert · ") + periodLabel)
        continue
      }
      let sizePattern = #"^(größer als|kleiner als|mindestens|höchstens|ab|bis) ([0-9]+(?:[,.][0-9]+)?) ?(kib|mib|gib|tib|kb|mb|gb|tb|b)(?=\s|$)"#
      if let size = scanner.takeGroups(sizePattern) {
        let comparison = switch size[1].lowercased() {
        case "größer als": ">"
        case "kleiner als": "<"
        case "mindestens", "ab": ">="
        default: "<="
        }
        scanner.operators.append("size:" + comparison + size[2] + size[3])
        scanner.add(size[0], title: "Größe " + comparison + " " + size[2] + " " + size[3].uppercased())
        hasSize = true
        continue
      }
      break
    }

    if scanner.filters.isEmpty { return .init(criteria: form, filters: [], clarification: nil, suggestedQuery: nil) }
    let unresolved = #"^(?:von|erstellt|geändert|größer|kleiner|mindestens|höchstens|ab|bis|und|oder)(?=\s|$)"#
    if scanner.remainder.range(of: unresolved, options: [.regularExpression, .caseInsensitive]) != nil {
      scanner.issue = "Zeitraum, Größenangabe oder Verknüpfung ist nicht eindeutig. Präzisiere die Anfrage oder suche wörtlich."
    } else if let keyword = scanner.takeGroups(#"^(?:für|namens|mit namen) (.+)$"#) {
      scanner.remainder = keyword[1]
      scanner.add(keyword[0], title: "Dateiname · " + keyword[1])
    } else if scanner.remainder.caseInsensitiveCompare("für") == .orderedSame {
      scanner.issue = "Nach „für“ fehlt ein Begriff für den Dateinamen."
    }
    let hasExplicitSize = scanner.operators.contains { $0.lowercased().hasPrefix("size:") }
      || scanner.remainder.split(separator: " ").contains { $0.lowercased().hasPrefix("size:") }
    if let qualifiedVideo, !hasSize && !hasExplicitSize
      && form.minimumBytes == nil && form.maximumBytes == nil && scanner.issue == nil
    {
      scanner.issue = "Ab welcher Größe gilt ein Video für dich als groß?"
      scanner.suggestion = replacing(qualifiedVideo, in: form.name, with: "Videos mindestens 100 MB")
    }
    scanner.criteria.name = ([scanner.remainder] + scanner.operators)
      .filter { !$0.isEmpty }.joined(separator: " ")
    return .init(criteria: scanner.criteria, filters: scanner.filters,
      clarification: scanner.issue, suggestedQuery: scanner.suggestion)
  }

  public static func removing(_ phrase: String, from query: String) -> String {
    replacing(phrase, in: query, with: "")
  }

  private static func replacing(_ phrase: String, in query: String, with replacement: String) -> String {
    var normalized = query.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard let range = normalized.range(of: phrase, options: .caseInsensitive) else { return query }
    normalized.replaceSubrange(range, with: replacement)
    return normalized.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  private static func period(_ phrase: String, now: Date, calendar: Calendar) -> DateInterval? {
    var calendar = calendar
    calendar.firstWeekday = 2
    calendar.minimumDaysInFirstWeek = 4
    let component: Calendar.Component = phrase.hasSuffix("woche") ? .weekOfYear
      : phrase.hasSuffix("monat") ? .month : .day
    let offset = phrase == "vorgestern" ? -2 : (phrase == "gestern" || phrase.hasPrefix("letzt") ? -1 : 0)
    guard let current = calendar.dateInterval(of: component, for: now),
      let day = calendar.date(byAdding: component, value: offset, to: current.start)
    else { return nil }
    return calendar.dateInterval(of: component, for: day)
  }

  private struct Scanner {
    var remainder: String
    var criteria: SearchCriteria
    var filters: [NaturalSearchFilter] = []
    var operators: [String] = []
    var issue: String?
    var suggestion: String?

    mutating func take(_ pattern: String) -> String? { takeGroups(pattern)?.first }

    mutating func takeGroups(_ pattern: String) -> [String]? {
      guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
        let match = regex.firstMatch(in: remainder, range: NSRange(remainder.startIndex..., in: remainder)),
        let matchedRange = Range(match.range, in: remainder)
      else { return nil }
      let groups = (0..<match.numberOfRanges).map { index in
        Range(match.range(at: index), in: remainder).map { String(remainder[$0]) } ?? ""
      }
      remainder = remainder[matchedRange.upperBound...].trimmingCharacters(in: .whitespaces)
      return groups
    }

    mutating func add(_ phrase: String, title: String) {
      if !filters.contains(where: { $0.phrase == phrase }) {
        filters.append(.init(title: title, phrase: phrase))
      }
    }

    mutating func constrain(_ interval: DateInterval, primary: Bool) {
      if primary {
        criteria.dateFrom = max(criteria.dateFrom ?? .distantPast, interval.start)
        criteria.dateBefore = min(criteria.dateBefore ?? .distantFuture, interval.end)
      } else {
        criteria.otherDateFrom = max(criteria.otherDateFrom ?? .distantPast, interval.start)
        criteria.otherDateBefore = min(criteria.otherDateBefore ?? .distantFuture, interval.end)
      }
    }
  }
}
