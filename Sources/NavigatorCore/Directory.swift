import Darwin
import Foundation
import UniformTypeIdentifiers

public enum BrowserError: LocalizedError {
  case invalidAddress, invalidName, recursiveDestination, otherVolume, changed, unsupported,
    missing, metadataMismatch, unverifiable, busy
  public var errorDescription: String? {
    switch self {
    case .invalidAddress: "Bitte einen absoluten Pfad oder einen Pfad mit ~ eingeben."
    case .invalidName: "Der Name muss einen einzelnen gültigen Dateinamen enthalten."
    case .recursiveDestination: "Der Zielordner liegt innerhalb der Auswahl."
    case .otherVolume:
      "Sicheres Verschieben ist hier nur innerhalb desselben Volumes verfügbar. Kopieren ist möglich."
    case .metadataMismatch:
      "Das Ziellaufwerk konnte Inhalt oder Metadaten nicht unverändert übernehmen. Die Quelle wurde beibehalten."
    case .changed: "Das Objekt wurde inzwischen geändert oder ersetzt."
    case .unsupported: "Diese Aktion wird für dieses Objekt nicht unterstützt."
    case .missing: "Das Objekt ist an diesem Ort nicht mehr verfügbar."
    case .unverifiable:
      "Der unveränderte Zustand dieses Objekts lässt sich nicht sicher bestätigen."
    case .busy: "Ein Dateiauftrag läuft bereits."
    }
  }
}

public struct Entry: Identifiable, Hashable, Sendable {
  public let layoutKey: String
  public let url: URL
  public let name: String
  public let directory: Bool
  public let symbolicLink: Bool
  public let size: Int64?
  public let modified: Date?
  public var readable: Bool? = nil
  public var immutable: Bool? = nil
  public var writable: Bool? = nil
  public var parentWritable: Bool? = nil
  public var created: Date? = nil
  public var tags: [String] = []
  public var isImage: Bool {
    let ext = url.pathExtension.lowercased()
    return Self.imageExtensions.contains(ext) || UTType(filenameExtension: ext)?.conforms(to: .image) == true
  }
  private static let imageExtensions: Set<String> = [
    "png", "jpg", "jpeg", "jfif", "heic", "heif", "webp", "tif", "tiff", "gif", "bmp",
    "avif", "ico", "icns", "dng", "cr2", "cr3", "nef", "arw",
  ]
  public var kindLabel: String {
    if directory { return "Ordner" }
    if symbolicLink { return "Verknüpfung" }
    let suffix = url.pathExtension
    return UTType(filenameExtension: suffix)?.localizedDescription
      ?? (suffix.isEmpty ? "Datei" : suffix.uppercased())
  }
  public func displayName(showExtensions: Bool) -> String {
    guard !showExtensions, !directory, !url.pathExtension.isEmpty else { return name }
    return url.deletingPathExtension().lastPathComponent
  }
  public var id: URL { url }
}

public enum DirectoryReader {
  public static func address(_ text: String) throws -> URL {
    guard !text.utf8.contains(0) else { throw BrowserError.invalidAddress }
    let path = (text as NSString).expandingTildeInPath
    guard path.hasPrefix("/") else { throw BrowserError.invalidAddress }
    return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
  }
  public static func read(
    _ folder: URL, hidden: Bool = false, firstBatch: (@Sendable ([Entry]) -> Void)? = nil
  ) throws -> [Entry] {
    let keys = entryKeys
    let original = try verifyReadAccess(folder)
    let prefix = try folderKey(folder)
    var readError: Error?
    var options: FileManager.DirectoryEnumerationOptions = [.skipsSubdirectoryDescendants]
    if !hidden { options.insert(.skipsHiddenFiles) }
    guard
      let urls = FileManager.default.enumerator(
        at: folder, includingPropertiesForKeys: Array(keys), options: options,
        errorHandler: { _, e in
          readError = e
          return false
        })
    else { throw CocoaError(.fileReadUnknown) }

    var result: [Entry] = []
    result.reserveCapacity(128)
    for case let url as URL in urls {
      try Task.checkCancellation()
      let v = try? url.resourceValues(forKeys: keys)
      result.append(entry(url, values: v, folderKey: prefix))
      if result.count == 128 { firstBatch?(result) }
    }
    if let readError { throw readError }
    guard try verifyReadAccess(folder).sameObject(as: original) else { throw BrowserError.changed }
    return sorted(result)
  }

  static let entryKeys: Set<URLResourceKey> = [
    .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
    .isReadableKey, .isWritableKey, .isUserImmutableKey, .creationDateKey, .tagNamesKey,
  ]

  @discardableResult
  public static func verifyReadAccess(_ folder: URL) throws -> ObjectIdentity {
    guard folder.isFileURL else { throw BrowserError.invalidAddress }
    guard let directory = opendir(folder.path) else { throw posix(folder) }
    defer { closedir(directory) }
    var info = stat()
    guard fstat(dirfd(directory), &info) == 0 else { throw posix(folder) }
    return ObjectIdentity.captured(info)
  }

  public static func writable(_ folder: URL) -> Bool? {
    if access(folder.path, W_OK | X_OK) == 0 { return true }
    return [EPERM, EACCES, EROFS, ENOENT, ENOTDIR].contains(errno) ? false : nil
  }

  public static func folderKey(_ folder: URL) throws -> String {
    let values = try folder.resourceValues(forKeys: [.volumeUUIDStringKey, .isDirectoryKey])
    guard values.isDirectory == true else { throw BrowserError.invalidAddress }
    return (values.volumeUUIDString ?? folder.path) + "|" + (try ObjectIdentity.read(folder)).token
      + "|"
  }

  static func entry(_ url: URL, values: URLResourceValues?, folderKey: String) -> Entry {
    let directory =
      values?.isDirectory == true && values?.isPackage != true
      && values?.isSymbolicLink != true
    let identity = try? ObjectIdentity.read(url)
    let key =
      folderKey + (identity?.token ?? url.path)
      + ((identity?.multipleLinks == true && !directory) ? "|" + url.lastPathComponent : "")
    return Entry(
      layoutKey: key, url: url, name: url.lastPathComponent, directory: directory,
      symbolicLink: values?.isSymbolicLink == true,
      size: directory ? nil : values?.fileSize.map(Int64.init),
      modified: values?.contentModificationDate,
      readable: values?.isReadable, immutable: values?.isUserImmutable,
      writable: values?.isWritable, created: values?.creationDate, tags: values?.tagNames ?? [])
  }

  static func sorted(_ result: [Entry]) -> [Entry] {
    result.sorted { a, b in
      if a.directory != b.directory { return a.directory }
      return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
  }
}

public struct History: Codable, Sendable {
  public private(set) var current: URL
  public private(set) var back: [URL] = []
  public private(set) var forward: [URL] = []
  public init(_ url: URL) { current = url }
  public mutating func visit(_ url: URL) {
    guard current.standardizedFileURL.path != url.standardizedFileURL.path else { return }
    back.append(current)
    current = url
    forward.removeAll()
  }
  public mutating func previous() {
    guard let url = back.popLast() else { return }
    forward.append(current)
    current = url
  }
  public mutating func next() {
    guard let url = forward.popLast() else { return }
    back.append(current)
    current = url
  }
}

public final class DirectoryWatch: @unchecked Sendable {
  private let source: DispatchSourceFileSystemObject
  public init?(_ url: URL, onChange: @escaping @Sendable () -> Void) {
    let fd = open(url.path, O_EVTONLY | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd, eventMask: [.write, .delete, .rename, .attrib, .revoke, .extend],
      queue: .global(qos: .utility))
    source.setEventHandler(handler: onChange)
    source.setCancelHandler { close(fd) }
    source.resume()
  }
  deinit { source.cancel() }
}

public enum FileAccessMessage {
  public static func describe(_ failure: Error, at location: URL) -> String {
    let name = location.lastPathComponent.isEmpty ? location.path : location.lastPathComponent
    let error = failure as NSError
    if denied(error) {
      return "Kein Lesezugriff auf „" + name
        + "“. Prüfe die Zugriffsrechte im Finder und die macOS-Freigaben unter „Datenschutz & Sicherheit → Dateien & Ordner“."
    }
    if matches(
      error, cocoa: [.fileNoSuchFile, .fileReadNoSuchFile],
      posix: [ENOENT, ENOTDIR, ENODEV, ENXIO, ESTALE])
    {
      return "„" + name
        + "“ ist nicht verfügbar. Prüfe den Ordnerpfad oder verbinde das Laufwerk erneut."
    }
    return name + " · " + failure.localizedDescription
  }

  public static func denied(_ failure: Error) -> Bool {
    matches(
      failure as NSError, cocoa: [.fileReadNoPermission, .fileWriteNoPermission],
      posix: [EACCES, EPERM])
  }

  private static func matches(_ error: NSError, cocoa: [CocoaError.Code], posix: [Int32]) -> Bool {
    if error.domain == NSCocoaErrorDomain && cocoa.contains(where: { $0.rawValue == error.code }) {
      return true
    }
    if error.domain == NSPOSIXErrorDomain && posix.contains(where: { Int($0) == error.code }) {
      return true
    }
    if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
      return matches(underlying, cocoa: cocoa, posix: posix)
    }
    return false
  }
}
