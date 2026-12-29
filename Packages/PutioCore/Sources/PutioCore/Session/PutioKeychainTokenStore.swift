import Foundation
import Security

// Keychain-backed token storage keyed to the app identity. The token is
// available after first unlock so a background relaunch can restore the
// session, and it never syncs off the device.
public struct PutioKeychainTokenStore: PutioTokenStore {
  private let service: String
  private let account = "putio-oauth-token"
  private static let savedMark = Data("saved".utf8)
  private static let signOutPendingMark = "sign-out-pending"

  public init(service: String? = nil) {
    self.service = service ?? Bundle.main.bundleIdentifier ?? "io.put.dev"
  }

  public func read() throws -> String? {
    var query = baseQuery
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne

    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    switch status {
    case errSecSuccess:
      guard let data = result as? Data, let token = String(data: data, encoding: .utf8),
        !token.isEmpty
      else {
        return nil
      }
      return token
    case errSecItemNotFound:
      return nil
    default:
      throw PutioTokenStoreError.keychainFailure(status)
    }
  }

  private static let removalPrefix = "sign-out-remove:"

  public func readSignOutPending() throws -> Bool {
    let mark = try credentialMark()
    return mark == Self.signOutPendingMark || mark.hasPrefix(Self.removalPrefix)
  }

  public func removalAccountID() throws -> Int? {
    let mark = try credentialMark()
    guard mark.hasPrefix(Self.removalPrefix) else { return nil }
    guard let id = Int(mark.dropFirst(Self.removalPrefix.count)), id > 0 else {
      throw PutioTokenStoreError.keychainFailure(errSecDecode)
    }
    return id
  }

  public func markRemoval(accountID: Int, token: String) throws {
    guard accountID > 0, try read() == token else { throw PutioTokenStoreError.credentialChanged }
    let mark = Data("\(Self.removalPrefix)\(accountID)".utf8)
    let status = SecItemUpdate(baseQuery as CFDictionary, [kSecAttrGeneric: mark] as CFDictionary)
    guard status == errSecSuccess else { throw PutioTokenStoreError.keychainFailure(status) }
  }

  private func credentialMark() throws -> String {
    var query = baseQuery
    query[kSecReturnAttributes as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne

    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    switch status {
    case errSecSuccess:
      let attributes = result as? [String: Any]
      let mark = attributes?[kSecAttrGeneric as String] as? Data ?? Data()
      return String(decoding: mark, as: UTF8.self)
    case errSecItemNotFound:
      return ""
    default:
      throw PutioTokenStoreError.keychainFailure(status)
    }
  }

  public func write(_ token: String) throws {
    let data = Data(token.utf8)
    var update = [String: Any]()
    update[kSecValueData as String] = data
    update[kSecAttrGeneric as String] = Self.savedMark
    // Items written before this policy keep their old class unless reapplied.
    update[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

    let updateStatus = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
    if updateStatus == errSecSuccess {
      return
    }
    guard updateStatus == errSecItemNotFound else {
      throw PutioTokenStoreError.keychainFailure(updateStatus)
    }

    var add = baseQuery
    add[kSecValueData as String] = data
    add[kSecAttrGeneric as String] = Self.savedMark
    add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    let addStatus = SecItemAdd(add as CFDictionary, nil)
    guard addStatus == errSecSuccess else {
      throw PutioTokenStoreError.keychainFailure(addStatus)
    }
  }

  public func markSignOutPending() throws {
    let update = [kSecAttrGeneric as String: Data(Self.signOutPendingMark.utf8)]
    let status = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw PutioTokenStoreError.keychainFailure(status)
    }
  }

  public func clear() throws {
    let status = SecItemDelete(baseQuery as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw PutioTokenStoreError.keychainFailure(status)
    }
  }

  private var baseQuery: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
  }
}
