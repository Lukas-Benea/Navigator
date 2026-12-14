import Foundation

#if SWIFT_PACKAGE
  import NavigatorCore
#endif

@MainActor enum SpotlightSearch {
  @MainActor private final class Completion {
    var finished = false
  }

  static func candidates(
    for criteria: SearchCriteria, root: URL?, deadline: Duration = .seconds(12),
    progress: (([URL], Bool) async -> Void)? = nil
  ) async throws -> (urls: [URL], limited: Bool) {
    let query = NSMetadataQuery()
    query.searchScopes = root.map { [$0] } ?? [NSMetadataQueryLocalComputerScope]
    query.predicate = predicate(for: criteria)
    query.sortDescriptors = [NSSortDescriptor(key: NSMetadataItemFSNameKey, ascending: true)]
    let completion = Completion()
    let observer = NotificationCenter.default.addObserver(
      forName: .NSMetadataQueryDidFinishGathering, object: query, queue: .main
    ) { _ in
      Task { @MainActor in completion.finished = true }
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    guard query.start() else { throw SearchIssue.indexUnavailable }
    defer { query.stop() }
    let clock = ContinuousClock()
    let end = clock.now.advanced(by: deadline)
    let candidateLimit = 6_000
    func snapshot() -> (urls: [URL], limited: Bool) {
      query.disableUpdates()
      defer { query.enableUpdates() }
      let count = query.resultCount
      return (
        (0..<min(count, candidateLimit)).compactMap {
          query.value(ofAttribute: NSMetadataItemURLKey, forResultAt: $0) as? URL
        }, count > candidateLimit
      )
    }
    var last = 0
    var lastUpdate = clock.now
    while !completion.finished {
      try Task.checkCancellation()
      guard clock.now < end else { throw SearchIssue.indexTimeout }
      let count = min(query.resultCount, candidateLimit)
      if let progress, count > last, last == 0 || lastUpdate.duration(to: clock.now) >= .milliseconds(350) {
        let partial = snapshot()
        last = count
        lastUpdate = clock.now
        await progress(partial.urls, partial.limited)
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    try Task.checkCancellation()
    return snapshot()
  }

  static func predicate(for criteria: SearchCriteria) -> NSPredicate {
    var constraints: [NSPredicate] = criteria.words.map { word in
      let exact = NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, word)
      guard criteria.fuzzy == true, (4...32).contains(word.count) else { return exact }
      let letters = Array(word)
      let fragments = letters.count >= 7
        ? (0..<(letters.count - 1)).map { String(letters[$0...($0 + 1)]) }
        : letters.map(String.init)
      return NSCompoundPredicate(orPredicateWithSubpredicates: Array(Set(fragments)).sorted().map {
        NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, $0)
      })
    }
    if !criteria.contentTerm.isEmpty {
      constraints.append(
        NSPredicate(
          format: "%K CONTAINS[cd] %@", NSMetadataItemTextContentKey, criteria.contentTerm))
    }
    func suffixPredicates(_ suffixes: [String]) -> [NSPredicate] {
      suffixes.map { NSPredicate(format: "%K ENDSWITH[c] %@", NSMetadataItemFSNameKey, "." + $0) }
    }
    if !criteria.extensions.isEmpty {
      constraints.append(NSCompoundPredicate(orPredicateWithSubpredicates: suffixPredicates(criteria.extensions)))
    }
    if criteria.kind != .any {
      let types = criteria.kind.types.map {
        NSPredicate(format: "%K == %@", NSMetadataItemContentTypeTreeKey, $0.identifier)
      }
      let extensions = suffixPredicates(criteria.kind.filenameExtensions.sorted())
      constraints.append(NSCompoundPredicate(orPredicateWithSubpredicates: types + extensions))
    }
    if let min = criteria.minimumBytes {
      constraints.append(
        NSPredicate(format: "%K >= %@", NSMetadataItemFSSizeKey, NSNumber(value: min)))
    }
    if let max = criteria.maximumBytes {
      constraints.append(
        NSPredicate(format: "%K <= %@", NSMetadataItemFSSizeKey, NSNumber(value: max)))
    }
    let created = NSMetadataItemFSCreationDateKey
    let modified = NSMetadataItemFSContentChangeDateKey
    func addDateRange(key: String, from: Date?, before: Date?) {
      if let from { constraints.append(NSPredicate(format: "%K >= %@", key, from as NSDate)) }
      if let before { constraints.append(NSPredicate(format: "%K < %@", key, before as NSDate)) }
    }
    addDateRange(key: criteria.useCreationDate ? created : modified,
      from: criteria.dateFrom, before: criteria.dateBefore)
    addDateRange(key: criteria.useCreationDate ? modified : created,
      from: criteria.otherDateFrom, before: criteria.otherDateBefore)
    return constraints.isEmpty
      ? NSPredicate(format: "%K LIKE %@", NSMetadataItemFSNameKey, "*")
      : NSCompoundPredicate(andPredicateWithSubpredicates: constraints)
  }
}
