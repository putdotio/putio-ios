import Foundation

@MainActor
protocol PutioSessionClock: AnyObject {
  var now: Date { get }
  func sleep(until deadline: Date) async throws
  func sleep(for duration: Duration) async throws
}

@MainActor
final class PutioSystemSessionClock: PutioSessionClock {
  var now: Date { .now }

  func sleep(until deadline: Date) async throws {
    try await Task.sleep(for: .seconds(deadline.timeIntervalSinceNow))
  }

  func sleep(for duration: Duration) async throws {
    try await Task.sleep(for: duration)
  }
}
