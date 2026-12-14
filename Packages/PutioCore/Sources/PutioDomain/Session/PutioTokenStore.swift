import Foundation
import Synchronization

public enum PutioTokenStoreError: Error, Equatable {
  case keychainFailure(Int32)
  case credentialChanged
}

public protocol PutioTokenStore: Sendable {
  func read() throws -> String?
  func readSignOutPending() throws -> Bool
  func removalAccountID() throws -> Int?
  func markRemoval(accountID: Int, token: String) throws
  func write(_ token: String) throws
  func markSignOutPending() throws
  func clear() throws
}

public final class PutioInMemoryTokenStore: PutioTokenStore {
  private struct Credential {
    var token: String?
    var signOutPending = false
    var removalAccountID: Int?
  }

  private let credential: Mutex<Credential>

  public init(token: String? = nil) {
    credential = Mutex(Credential(token: token))
  }

  public func read() throws -> String? {
    credential.withLock { $0.token }
  }

  public func readSignOutPending() throws -> Bool {
    credential.withLock { $0.token != nil && $0.signOutPending }
  }

  public func removalAccountID() throws -> Int? {
    credential.withLock { $0.removalAccountID }
  }

  public func markRemoval(accountID: Int, token: String) throws {
    try credential.withLock {
      guard $0.token == token, accountID > 0 else { throw PutioTokenStoreError.credentialChanged }
      $0.removalAccountID = accountID
      $0.signOutPending = true
    }
  }

  public func write(_ token: String) throws {
    credential.withLock { $0 = Credential(token: token) }
  }

  public func markSignOutPending() throws {
    credential.withLock {
      $0.signOutPending = $0.token != nil
      $0.removalAccountID = nil
    }
  }

  public func clear() throws {
    credential.withLock { $0 = Credential() }
  }
}
