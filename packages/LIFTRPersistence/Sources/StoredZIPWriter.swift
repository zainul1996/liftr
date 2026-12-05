import CryptoKit
import Foundation

/// ZIP STORE uses native streaming I/O. No compression library or runtime dependency.
/// ZIP32 is deliberately limited to 2 GiB total and 65,535 members; ZIP64 is not emitted.
final class StoredZIPWriter {
  struct Member: Codable, Sendable {
    var path: String
    var size: UInt64
    var sha256: String
  }
  private struct Entry {
    var name: Data
    var crc: UInt32
    var size: UInt32
    var offset: UInt32
  }
  private let handle: FileHandle
  private var offset: UInt64 = 0
  private var entries: [Entry] = []
  private var names = Set<String>()
  private let limit: UInt64 = 2_147_483_648
  init(url: URL) throws {
    guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
      throw RecordingStore.StoreError.invalidMetadata
    }
    handle = try FileHandle(forWritingTo: url)
  }
  deinit { try? handle.close() }
  private func write(_ data: Data) throws {
    guard offset + UInt64(data.count) <= limit else {
      throw RecordingStore.StoreError.exportTooLarge
    }
    try handle.write(contentsOf: data)
    offset += UInt64(data.count)
  }
  func add(path: String, file: URL) throws -> Member {
    let h = try FileHandle(forReadingFrom: file)
    defer { try? h.close() }
    return try add(path: path) { try h.read(upToCount: 1_048_576) }
  }
  func add(path: String, data: Data) throws -> Member {
    var sent = false
    return try add(path: path) {
      if sent { return nil }
      sent = true
      return data
    }
  }
  private func add(path: String, next: () throws -> Data?) throws -> Member {
    guard !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0"),
      !path.split(separator: "/").contains(".."), !path.isEmpty,
      names.insert(path).inserted, entries.count < 65_535
    else { throw RecordingStore.StoreError.invalidMetadata }
    let name = Data(path.utf8)
    guard name.count <= 65_535 else { throw RecordingStore.StoreError.exportTooLarge }
    let start = UInt32(offset)
    var header = Data()
    header.le32(0x0403_4b50)
    header.le16(20)
    header.le16(0x0808)
    header.le16(0)
    header.le16(0)
    header.le16(33)
    header.le32(0)
    header.le32(0)
    header.le32(0)
    header.le16(UInt16(name.count))
    header.le16(0)
    header.append(name)
    try write(header)
    var crc: UInt32 = 0xffff_ffff
    var size: UInt64 = 0
    var sha = SHA256()
    while try autoreleasepool(invoking: { () throws -> Bool in
      guard let chunk = try next(), !chunk.isEmpty else { return false }
      size += UInt64(chunk.count)
      guard size <= limit else { throw RecordingStore.StoreError.exportTooLarge }
      sha.update(data: chunk)
      crc = CRC32.update(crc, chunk)
      try write(chunk)
      return true
    }) {}
    crc ^= 0xffff_ffff
    var descriptor = Data()
    descriptor.le32(0x0807_4b50)
    descriptor.le32(crc)
    descriptor.le32(UInt32(size))
    descriptor.le32(UInt32(size))
    try write(descriptor)
    entries.append(.init(name: name, crc: crc, size: UInt32(size), offset: start))
    return .init(
      path: path, size: size, sha256: sha.finalize().map { String(format: "%02x", $0) }.joined())
  }
  func finish() throws {
    let start = UInt32(offset)
    for entry in entries {
      var data = Data()
      data.le32(0x0201_4b50)
      data.le16(20)
      data.le16(20)
      data.le16(0x0808)
      data.le16(0)
      data.le16(0)
      data.le16(33)
      data.le32(entry.crc)
      data.le32(entry.size)
      data.le32(entry.size)
      data.le16(UInt16(entry.name.count))
      data.le16(0)
      data.le16(0)
      data.le16(0)
      data.le16(0)
      data.le32(0)
      data.le32(entry.offset)
      data.append(entry.name)
      try write(data)
    }
    let size = UInt32(offset) - start
    var end = Data()
    end.le32(0x0605_4b50)
    end.le16(0)
    end.le16(0)
    end.le16(UInt16(entries.count))
    end.le16(UInt16(entries.count))
    end.le32(size)
    end.le32(start)
    end.le16(0)
    try write(end)
    try handle.synchronize()
    try handle.close()
  }
}
private enum CRC32 {
  static let table: [UInt32] = (0..<256).map { value in
    var c = UInt32(value)
    for _ in 0..<8 { c = (c & 1 != 0) ? 0xedb8_8320 ^ (c >> 1) : c >> 1 }
    return c
  }
  static func update(_ crc: UInt32, _ data: Data) -> UInt32 {
    var result = crc
    for byte in data { result = table[Int((result ^ UInt32(byte)) & 255)] ^ (result >> 8) }
    return result
  }
}
extension Data {
  fileprivate mutating func le16(_ value: UInt16) {
    append(UInt8(value & 255))
    append(UInt8((value >> 8) & 255))
  }
  fileprivate mutating func le32(_ value: UInt32) {
    le16(UInt16(value & 65535))
    le16(UInt16(value >> 16))
  }
}
