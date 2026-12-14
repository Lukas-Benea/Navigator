import Darwin
import Foundation

public enum FinderTags {
  public static func names(for url: URL) throws -> [String] {
    try checkedFile(url)
    return try URL(filePath: url.path).resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []
  }

  static func edited(_ current: [String], tag: String, adding: Bool) throws -> [String] {
    let cleaned = tag.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleaned.isEmpty, !cleaned.utf8.contains(0),
      cleaned.rangeOfCharacter(from: .newlines) == nil
    else { throw BrowserError.invalidName }
    let exists = current.contains { $0.caseInsensitiveCompare(cleaned) == .orderedSame }
    if adding { return exists ? current : current + [cleaned] }
    return current.filter { $0.caseInsensitiveCompare(cleaned) != .orderedSame }
  }

  static func checkedFile(_ url: URL) throws {
    guard url.isFileURL else { throw BrowserError.invalidAddress }
    var status = stat()
    guard lstat(url.path, &status) == 0 else { throw posix(url) }
    guard status.st_mode & S_IFMT != S_IFLNK else { throw BrowserError.unsupported }
  }
}
