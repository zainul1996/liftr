import Foundation
import LIFTRCore
import XCTest

@testable import LIFTRMotion

private final class PipelineObservations: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [(UUID, Int, Int)] = []
  func add(_ id: UUID, samples: Int, dropped: Int) {
    lock.lock()
    values.append((id, samples, dropped))
    lock.unlock()
  }
  func all() -> [(UUID, Int, Int)] {
    lock.lock()
    defer { lock.unlock() }
    return values
  }
}
final class LiveMotionPipelineTests: XCTestCase {
  private func sample(_ time: Double) -> MotionSample {
    .init(
      timestamp: time, userAcceleration: .init(x: 0, y: 0, z: 0),
      rotationRate: .init(x: 0, y: 0, z: 0), gravity: .init(x: 0, y: 0, z: -1),
      attitude: .init(x: 0, y: 0, z: 0, w: 1))
  }
  func testQueuedOldGenerationCannotUpdateNewSession() async {
    let queue = DispatchQueue(label: "synthetic-generation-test")
    queue.suspend()
    let callback = expectation(description: "new session update")
    let values = PipelineObservations()
    let pipeline = LiveMotionPipeline(queue: queue) { id, _, snapshot, dropped in
      values.add(id, samples: snapshot.retainedSamples, dropped: dropped)
      callback.fulfill()
    }
    let old = UUID()
    let new = UUID()
    pipeline.start(recordingID: old)
    pipeline.accept(recordingID: old, sample: sample(100))
    pipeline.stop(recordingID: old)
    pipeline.start(recordingID: new)
    pipeline.accept(recordingID: old, sample: sample(100.02))
    pipeline.accept(recordingID: new, sample: sample(200))
    queue.resume()
    await fulfillment(of: [callback], timeout: 2)
    XCTAssertEqual(values.all().map { $0.0 }, [new])
    XCTAssertEqual(values.all().first?.1, 1)
    pipeline.stop(recordingID: new)
  }
  func testBackpressureMailboxIsBoundedAndReportsLostAnalysisContinuity() async {
    let queue = DispatchQueue(label: "synthetic-backpressure-test")
    queue.suspend()
    let callback = expectation(description: "bounded batch update")
    let values = PipelineObservations()
    let pipeline = LiveMotionPipeline(capacity: 8, queue: queue) { id, _, snapshot, dropped in
      values.add(id, samples: snapshot.retainedSamples, dropped: dropped)
      callback.fulfill()
    }
    let id = UUID()
    pipeline.start(recordingID: id)
    for index in 0..<500 {
      pipeline.accept(recordingID: id, sample: sample(100 + Double(index) / 50))
    }
    queue.resume()
    await fulfillment(of: [callback], timeout: 2)
    XCTAssertEqual(values.all().first?.1, 8)
    XCTAssertEqual(values.all().first?.2, 492)
    pipeline.stop(recordingID: id)
  }
}
