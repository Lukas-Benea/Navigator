import CryptoKit
import Darwin
import Foundation

/// A logical comparison of the source and destination omits device-specific inode numbers.
struct TransferManifest: Equatable {
  private struct Item: Equatable {
    let mode: mode_t
    let user: uid_t
    let group: gid_t
    let flags: UInt32
    let modified: Int
    let attributes: [String: SHA256.Digest]
    let accessControl: String?
    let content: SHA256.Digest?
    let link: String?
    let hardLinkTo: String?
  }

  private struct SourceStamp: Equatable, Encodable {
    let identity: ObjectIdentity
    let modified: Int
    let modifiedNanos: Int
    let changed: Int
    let changedNanos: Int
    let size: Int64
  }

  private var items: [String: Item] = [:]
  private var stamps: [String: SourceStamp] = [:]

  func equivalent(to other: Self) -> Bool { items == other.items }

  /// ctime detects writes, metadata edits and link changes. A root rename itself updates ctime.
  static func revision(_ root: URL) throws -> FileRevision {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let paths = try sortedPaths(root)
    var digest = SHA256()
    var rootChanged = (0, 0)
    var identity: ObjectIdentity?
    var stamps: [String: SourceStamp] = [:]
    for (path, url) in paths {
      try Task.checkCancellation()
      let info = try statOf(url)
      let current = stamp(info)
      stamps[path] = current
      if path.isEmpty {
        rootChanged = (current.changed, current.changedNanos)
        identity = current.identity
      }
      let normalized = SourceStamp(
        identity: current.identity, modified: current.modified,
        modifiedNanos: current.modifiedNanos,
        changed: path.isEmpty ? 0 : current.changed,
        changedNanos: path.isEmpty ? 0 : current.changedNanos,
        size: current.size)
      digest.update(data: try encoder.encode(path))
      digest.update(data: try encoder.encode(normalized))
      digest.update(
        data: try encoder.encode([
          Int(info.st_mode), Int(info.st_uid), Int(info.st_gid), Int(info.st_flags),
        ]))
    }
    var count = 0
    try walk(root) { path, _, info in
      guard stamps[path] == stamp(info) else { throw BrowserError.changed }
      count += 1
    }
    guard let identity, count == paths.count else { throw BrowserError.changed }
    return FileRevision(
      identity: identity, digest: Data(digest.finalize()), changed: rootChanged.0,
      changedNanos: rootChanged.1)
  }

  func revalidate(_ root: URL) throws {
    var current: [String: SourceStamp] = [:]
    try Self.walk(root) { path, _, info in current[path] = Self.stamp(info) }
    guard current == stamps else { throw BrowserError.changed }
  }

  static func read(_ root: URL) throws -> Self {
    var manifest = Self()
    var hardLinks: [UInt64: String] = [:]
    for (path, url) in try sortedPaths(root) {
      try Task.checkCancellation()
      let info = try statOf(url)
      let before = stamp(info)
      let kind = info.st_mode & S_IFMT
      let regular = kind == S_IFREG
      let link = kind == S_IFLNK
      let hardLinkTo = regular && info.st_nlink > 1 ? hardLinks[info.st_ino] : nil
      if regular && info.st_nlink > 1 && hardLinkTo == nil { hardLinks[info.st_ino] = path }
      let item = try Item(
        mode: info.st_mode, user: info.st_uid, group: info.st_gid, flags: info.st_flags,
        modified: link ? 0 : info.st_mtimespec.tv_sec,
        attributes: extendedAttributes(url), accessControl: accessControl(url, isLink: link),
        content: regular && hardLinkTo == nil ? content(url) : nil,
        link: link ? FileManager.default.destinationOfSymbolicLink(atPath: url.path) : nil,
        hardLinkTo: hardLinkTo)
      guard before == stamp(try statOf(url)) else { throw BrowserError.changed }
      manifest.items[path] = item
      manifest.stamps[path] = before
    }
    try manifest.revalidate(root)
    return manifest
  }

  private static func sortedPaths(_ root: URL) throws -> [(String, URL)] {
    var paths: [(String, URL)] = []
    try walk(root) { path, url, _ in paths.append((path, url)) }
    return paths.sorted { $0.0 < $1.0 }
  }

  private static func walk(_ root: URL, visit: (String, URL, stat) throws -> Void) throws {
    let rootInfo = try statOf(root)
    var pending: [(String, URL)] = [("", root)]
    while let (path, url) = pending.popLast() {
      try Task.checkCancellation()
      let info = try statOf(url)
      let kind = info.st_mode & S_IFMT
      guard info.st_dev == rootInfo.st_dev, [S_IFREG, S_IFLNK, S_IFDIR].contains(kind) else {
        throw BrowserError.unsupported
      }
      try visit(path, url, info)
      if kind == S_IFDIR {
        let children = try FileManager.default.contentsOfDirectory(atPath: url.path)
        pending.append(
          contentsOf: children.map {
            (path.isEmpty ? $0 : path + "/" + $0, url.appendingPathComponent($0))
          })
      }
    }
  }

  private static func statOf(_ url: URL) throws -> stat {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { throw posix(url) }
    return info
  }

  private static func stamp(_ info: stat) -> SourceStamp {
    SourceStamp(
      identity: ObjectIdentity.captured(info), modified: info.st_mtimespec.tv_sec,
      modifiedNanos: info.st_mtimespec.tv_nsec, changed: info.st_ctimespec.tv_sec,
      changedNanos: info.st_ctimespec.tv_nsec, size: info.st_size)
  }

  private static func content(_ url: URL) throws -> SHA256.Digest {
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard descriptor >= 0 else { throw posix(url) }
    let stream = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer { try? stream.close() }
    var hash = SHA256()
    while let bytes = try stream.read(upToCount: 1 << 20), !bytes.isEmpty {
      try Task.checkCancellation()
      hash.update(data: bytes)
    }
    return hash.finalize()
  }

  private static func extendedAttributes(_ url: URL) throws -> [String: SHA256.Digest] {
    let count = listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
    guard count >= 0 else {
      if errno == ENOTSUP { return [:] }
      throw posix(url)
    }
    guard count > 0 else { return [:] }
    var names = [CChar](repeating: 0, count: count)
    let actual = listxattr(url.path, &names, count, XATTR_NOFOLLOW)
    guard actual >= 0 else { throw posix(url) }
    var result: [String: SHA256.Digest] = [:]
    for name in names.prefix(actual).split(separator: 0) {
      try Task.checkCancellation()
      let key = String(decoding: name.map { UInt8(bitPattern: $0) }, as: UTF8.self)
      let length = getxattr(url.path, key, nil, 0, 0, XATTR_NOFOLLOW)
      guard length >= 0 else { throw posix(url) }
      var data = Data(count: length)
      let read = data.withUnsafeMutableBytes {
        getxattr(url.path, key, $0.baseAddress, length, 0, XATTR_NOFOLLOW)
      }
      guard read >= 0 else { throw posix(url) }
      guard read == length else { throw BrowserError.changed }
      result[key] = SHA256.hash(data: data)
    }
    return result
  }

  private static func accessControl(_ url: URL, isLink: Bool) throws -> String? {
    let acl =
      isLink
      ? acl_get_link_np(url.path, ACL_TYPE_EXTENDED) : acl_get_file(url.path, ACL_TYPE_EXTENDED)
    guard let acl else {
      if [ENOENT, ENOTSUP].contains(errno) { return nil }
      throw posix(url)
    }
    defer { acl_free(UnsafeMutableRawPointer(acl)) }
    guard let text = acl_to_text(acl, nil) else { throw posix(url) }
    defer { acl_free(text) }
    var entry: acl_entry_t?
    return acl_get_entry(acl, Int32(ACL_FIRST_ENTRY.rawValue), &entry) == 0
      ? String(cString: text) : nil
  }
}
