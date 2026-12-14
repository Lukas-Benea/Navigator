import Foundation
import SQLite3

/// Each connection is short lived. SQLite transactions serialize writes from different windows.
public struct StateDatabase: Sendable {
  public let url: URL
  public init(_ url: URL) { self.url = url }
  public func values(_ bucket: String) throws -> [String: Data] {
    guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
    return try statement("SELECT key,value FROM records WHERE bucket=?1", bucket, nil, nil) { s in
      var result = [String: Data]()
      var code = sqlite3_step(s)
      while code == SQLITE_ROW {
        if let key = sqlite3_column_text(s, 0), let bytes = sqlite3_column_blob(s, 1) {
          result[String(cString: key)] = Data(bytes: bytes, count: Int(sqlite3_column_bytes(s, 1)))
        }
        code = sqlite3_step(s)
      }
      try check(code, s)
      return result
    }
  }
  public func put<T: Encodable>(_ value: T, bucket: String, key: String) throws {
    let blob = try JSONEncoder().encode(value)
    try statement(
      "INSERT OR REPLACE INTO records(bucket,key,value) VALUES(?1,?2,?3)", bucket, key, blob
    ) { s in try check(sqlite3_step(s), s) }
  }
  public func remove(bucket: String, key: String) throws {
    try statement("DELETE FROM records WHERE bucket=?1 AND key=?2", bucket, key, nil) { s in
      try check(sqlite3_step(s), s)
    }
  }
  private func check(_ code: Int32, _ s: OpaquePointer?) throws {
    guard code == SQLITE_DONE || code == SQLITE_OK else {
      throw NSError(
        domain: "Navigator.SQLite", code: Int(code),
        userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(sqlite3_db_handle(s)))]
      )
    }
    return
  }
  private func statement<T>(
    _ sql: String, _ bucket: String, _ key: String?, _ value: Data?,
    _ work: (OpaquePointer) throws -> T
  ) throws -> T {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    var db: OpaquePointer?
    let rc = sqlite3_open_v2(
      url.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil)
    defer { sqlite3_close(db) }
    guard rc == SQLITE_OK, let db else { throw NSError(domain: "Navigator.SQLite", code: Int(rc)) }
    sqlite3_busy_timeout(db, 2500)
    guard
      sqlite3_exec(
        db,
        "CREATE TABLE IF NOT EXISTS records(bucket TEXT,key TEXT,value BLOB NOT NULL,PRIMARY KEY(bucket,key))",
        nil, nil, nil) == SQLITE_OK
    else { throw NSError(domain: "Navigator.SQLite", code: Int(sqlite3_errcode(db))) }
    var st: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else {
      throw NSError(domain: "Navigator.SQLite", code: Int(sqlite3_errcode(db)))
    }
    defer { sqlite3_finalize(st) }
    let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    try check(sqlite3_bind_text(st, 1, bucket, -1, copy), st)
    if let key { try check(sqlite3_bind_text(st, 2, key, -1, copy), st) }
    if let value {
      try value.withUnsafeBytes {
        try check(sqlite3_bind_blob(st, 3, $0.baseAddress, Int32(value.count), copy), st)
      }
    }
    return try work(st)
  }
}
