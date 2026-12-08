import Foundation

@testable import PutioDomain

@MainActor
final class ManualSessionClock: PutioSessionClock {
  private struct Sleeper {
    let deadline: Date
    let continuation: CheckedContinuation<Void, any Error>
  }

  private(set) var now: Date
  private var sleepers: [UUID: Sleeper] = [:]

  init(now: Date = Date(timeIntervalSinceReferenceDate: 800_000_000)) {
    self.now = now
  }

  var sleeperCount: Int { sleepers.count }

  func sleep(until deadline: Date) async throws {
    guard deadline > now else {
      try Task.checkCancellation()
      return
    }
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        sleepers[id] = Sleeper(deadline: deadline, continuation: continuation)
        if Task.isCancelled { resume(id, throwing: CancellationError()) }
      }
    } onCancel: {
      Task { @MainActor in self.resume(id, throwing: CancellationError()) }
    }
  }

  func sleep(for duration: Duration) async throws {
    try await sleep(until: now.addingTimeInterval(Self.seconds(duration)))
  }

  func advance(by duration: Duration) {
    advance(to: now.addingTimeInterval(Self.seconds(duration)))
  }

  func advance(to date: Date) {
    now = date
    for (id, sleeper) in sleepers where sleeper.deadline <= now { resume(id) }
  }

  private func resume(_ id: UUID, throwing error: (any Error)? = nil) {
    guard let sleeper = sleepers.removeValue(forKey: id) else { return }
    if let error {
      sleeper.continuation.resume(throwing: error)
    } else {
      sleeper.continuation.resume()
    }
  }

  private static func seconds(_ duration: Duration) -> TimeInterval {
    let (seconds, attoseconds) = duration.components
    return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
  }
}
