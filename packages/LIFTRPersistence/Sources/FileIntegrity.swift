import CryptoKit
import Foundation

public enum FileIntegrity {
  public static func sha256(_ url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var digest = SHA256()
    while try autoreleasepool(invoking: { () throws -> Bool in
      guard let data = try handle.read(upToCount: 1_048_576), !data.isEmpty else { return false }
      digest.update(data: data)
      return true
    }) {}
    return digest.finalize().map { String(format: "%02x", $0) }.joined()
  }
  public static func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
  static func durableWrite(_ data: Data, to url: URL) throws {
    try data.write(to: url, options: .atomic)
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.synchronize()
  }
}
