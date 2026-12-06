import Foundation
import LIFTRCore

/// Validates every sample without materializing a workout-sized JSON document.
enum StreamingRecordingReader {
  static func scan(_ url: URL, maxPoints: Int = 400) throws -> RecordingPreview {
    let input = try JSONInput(url)
    try input.expect(123)
    var seen = Set<String>()
    var metadata: RecordingMetadata?
    var annotations: [SetAnnotation] = []
    var count = 0
    var first: Double?
    var last: Double?
    var largest = 0.0
    var waveform: [PreviewSample] = []
    var stride = 1
    while try input.peek() != 125 {
      let keyData = try input.value(maximum: 4096)
      let key = try JSONDecoder().decode(String.self, from: keyData)
      guard seen.insert(key).inserted else { throw ReadError.duplicateKey }
      try input.expect(58)
      if key == "samples" {
        try input.expect(91)
        while try input.peek() != 93 {
          let s: MotionSample = try autoreleasepool {
            let bytes = try input.value(maximum: 16_384)
            return try RecordingJSON.decoder().decode(MotionSample.self, from: bytes)
          }
          let values = [
            s.timestamp, s.userAcceleration.x, s.userAcceleration.y, s.userAcceleration.z,
            s.rotationRate.x, s.rotationRate.y, s.rotationRate.z, s.gravity.x, s.gravity.y,
            s.gravity.z,
            s.attitude.x, s.attitude.y, s.attitude.z, s.attitude.w,
          ]
          guard values.allSatisfy(\.isFinite), s.timestamp >= 0,
            last.map({ s.timestamp > $0 }) ?? true
          else { throw ReadError.invalidSample }
          let q = s.attitude
          guard abs(sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w) - 1) < 0.05 else {
            throw ReadError.invalidSample
          }
          if let last { largest = max(largest, s.timestamp - last) }
          if first == nil { first = s.timestamp }
          last = s.timestamp
          if count % stride == 0 {
            let a = s.userAcceleration
            let w = s.rotationRate
            waveform.append(
              .init(
                timestamp: s.timestamp,
                accelerationMagnitude: sqrt(a.x * a.x + a.y * a.y + a.z * a.z),
                rotationMagnitude: sqrt(w.x * w.x + w.y * w.y + w.z * w.z)))
            if waveform.count > max(16, maxPoints) {
              waveform = waveform.enumerated().compactMap {
                $0.offset.isMultiple(of: 2) ? $0.element : nil
              }
              stride *= 2
            }
          }
          count += 1
          if try input.peek() == 44 {
            try input.expect(44)
            guard try input.peek() != 93 else { throw ReadError.syntax }
          } else {
            break
          }
        }
        try input.expect(93)
      } else {
        let bytes = try input.value(maximum: 4_194_304)
        if key == "metadata" {
          metadata = try RecordingJSON.decoder().decode(RecordingMetadata.self, from: bytes)
        } else if key == "annotations" {
          annotations = try RecordingJSON.decoder().decode([SetAnnotation].self, from: bytes)
        } else {
          _ = try JSONSerialization.jsonObject(with: bytes, options: [.fragmentsAllowed])
        }
      }
      if try input.peek() == 44 {
        try input.expect(44)
        guard try input.peek() != 125 else { throw ReadError.syntax }
      } else {
        break
      }
    }
    try input.expect(125)
    guard try input.peek() == nil, seen.isSuperset(of: ["metadata", "samples", "annotations"]),
      let metadata
    else { throw ReadError.syntax }
    guard [1, 2].contains(metadata.schemaVersion),
      metadata.sensorConfiguration.accelerationUnit == "g",
      metadata.sensorConfiguration.rotationRateUnit == "rad/s",
      metadata.sensorConfiguration.timestampUnit == "seconds_since_boot",
      metadata.sensorConfiguration.targetHz.isFinite, metadata.sensorConfiguration.targetHz > 0,
      metadata.weightKG.map({ $0.isFinite && $0 >= 0 }) ?? true,
      metadata.actualReps.map({ $0 >= 0 }) ?? true
    else { throw ReadError.invalidMetadata }
    guard !metadata.participantID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !metadata.watchWrist.isEmpty, !metadata.watchModel.isEmpty, !metadata.watchOSVersion.isEmpty,
      metadata.startedAt.timeIntervalSince1970.isFinite,
      metadata.endedAt.map({ $0 >= metadata.startedAt }) ?? true
    else { throw ReadError.invalidMetadata }
    var known = Set(ExerciseLibrary.all.map(\.id))
    if metadata.schemaVersion == 2 {
      guard count >= 2, let end = metadata.endedAt, end >= metadata.startedAt else {
        throw ReadError.invalidMetadata
      }
      guard let info = metadata.sessionInfo, !info.timeZoneIdentifier.isEmpty,
        TimeZone(identifier: info.timeZoneIdentifier) != nil, !info.taxonomySnapshot.isEmpty,
        Set(info.taxonomySnapshot.map(\.id)).count == info.taxonomySnapshot.count,
        info.startedMonotonicTimestamp.map({ $0.isFinite && $0 >= 0 }) ?? true,
        info.endedMonotonicTimestamp.map({ $0.isFinite && $0 >= 0 }) ?? true,
        info.detectorConfiguration?.values.allSatisfy(\.isFinite) ?? true
      else { throw ReadError.invalidMetadata }
      known.formUnion(info.taxonomySnapshot.map(\.id))
    }
    if let id = metadata.exerciseID, !known.contains(id) { throw ReadError.invalidMetadata }
    var ids = Set<UUID>()
    for a in annotations {
      guard known.contains(a.exerciseID), ids.insert(a.id).inserted, a.startTimestamp.isFinite,
        a.endTimestamp.isFinite,
        a.endTimestamp > a.startTimestamp, a.actualReps.map({ $0 >= 0 }) ?? true,
        a.weightKG.map({ $0.isFinite && $0 >= 0 }) ?? true
      else { throw ReadError.invalidAnnotation }
      if let first, let last {
        guard a.startTimestamp >= first - 0.001, a.endTimestamp <= last + 0.001 else {
          throw ReadError.invalidAnnotation
        }
      } else {
        throw ReadError.invalidAnnotation
      }
      if let bounds = a.repBoundaries {
        guard bounds.allSatisfy({ $0.isFinite && $0 >= a.startTimestamp && $0 <= a.endTimestamp }),
          zip(bounds, bounds.dropFirst()).allSatisfy({ $0 < $1 })
        else { throw ReadError.invalidAnnotation }
      }
    }
    let sorted = annotations.sorted { $0.startTimestamp < $1.startTimestamp }
    guard zip(sorted, sorted.dropFirst()).allSatisfy({ $0.endTimestamp <= $1.startTimestamp })
    else { throw ReadError.invalidAnnotation }
    return .init(
      metadata: metadata, annotations: annotations, sampleCount: count, firstTimestamp: first,
      lastTimestamp: last, largestGap: largest, waveform: waveform)
  }
  enum ReadError: Error {
    case syntax, tooLarge, duplicateKey, invalidSample, invalidMetadata, invalidAnnotation
  }
}

/// Only a small element/value is buffered. The raw sample array is consumed one element at a time.
private final class JSONInput {
  let handle: FileHandle
  var data = Data(), position = 0
  init(_ url: URL) throws { handle = try FileHandle(forReadingFrom: url) }
  deinit { try? handle.close() }
  func rawPeek() throws -> UInt8? {
    if position >= data.count {
      data = try handle.read(upToCount: 65_536) ?? Data()
      position = 0
    }
    return position < data.count ? data[position] : nil
  }
  func take() throws -> UInt8 {
    guard let b = try rawPeek() else { throw StreamingRecordingReader.ReadError.syntax }
    position += 1
    return b
  }
  func peek() throws -> UInt8? {
    while let b = try rawPeek(), [9, 10, 13, 32].contains(b) { position += 1 }
    return try rawPeek()
  }
  func expect(_ byte: UInt8) throws {
    guard try peek() == byte else { throw StreamingRecordingReader.ReadError.syntax }
    _ = try take()
  }
  func value(maximum: Int) throws -> Data {
    guard let first = try peek() else { throw StreamingRecordingReader.ReadError.syntax }
    var out = Data()
    var stack: [UInt8] = []
    var inString = false
    var escaped = false
    if first == 123 || first == 91 {
      stack.append(first == 123 ? 125 : 93)
      out.append(try take())
      while !stack.isEmpty {
        let b = try take()
        out.append(b)
        guard out.count <= maximum else { throw StreamingRecordingReader.ReadError.tooLarge }
        if inString {
          if escaped {
            escaped = false
          } else if b == 92 {
            escaped = true
          } else if b == 34 {
            inString = false
          }
        } else if b == 34 {
          inString = true
        } else if b == 123 || b == 91 {
          stack.append(b == 123 ? 125 : 93)
          guard stack.count <= 32 else { throw StreamingRecordingReader.ReadError.tooLarge }
        } else if b == 125 || b == 93 {
          guard stack.popLast() == b else { throw StreamingRecordingReader.ReadError.syntax }
        }
      }
    } else if first == 34 {
      out.append(try take())
      while true {
        let b = try take()
        out.append(b)
        guard out.count <= maximum else { throw StreamingRecordingReader.ReadError.tooLarge }
        if escaped { escaped = false } else if b == 92 { escaped = true } else if b == 34 { break }
      }
    } else {
      while let b = try rawPeek(), ![9, 10, 13, 32, 44, 93, 125].contains(b) {
        out.append(try take())
        guard out.count <= maximum else { throw StreamingRecordingReader.ReadError.tooLarge }
      }
    }
    guard !out.isEmpty else { throw StreamingRecordingReader.ReadError.syntax }
    return out
  }
}
