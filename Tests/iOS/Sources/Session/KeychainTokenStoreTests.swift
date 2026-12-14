import Foundation
import PutioCore
import Security
import XCTest

final class KeychainTokenStoreTests: XCTestCase {
  private let service = "io.put.dev.tests.keychain-\(UUID().uuidString)"
  private var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: "putio-oauth-token",
    ]
  }

  override func tearDown() {
    SecItemDelete(query as CFDictionary)
  }

  func testOverwritingAnExistingItemReappliesTheDeviceOnlyAccessibility() throws {
    var seeded = query
    seeded[kSecValueData as String] = Data("old-token".utf8)
    seeded[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
    XCTAssertEqual(SecItemAdd(seeded as CFDictionary, nil), errSecSuccess)

    let store = PutioKeychainTokenStore(service: service)
    try store.write("new-token")

    XCTAssertEqual(try store.read(), "new-token")
    var lookup = query
    lookup[kSecReturnAttributes as String] = true
    lookup[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    XCTAssertEqual(SecItemCopyMatching(lookup as CFDictionary, &result), errSecSuccess)
    let attributes = try XCTUnwrap(result as? [String: Any])
    XCTAssertEqual(
      attributes[kSecAttrAccessible as String] as? String,
      kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
  }

  func testRemovalIsBoundToTheCurrentCredentialAndSurvivesReopening() throws {
    let store = PutioKeychainTokenStore(service: service)
    XCTAssertThrowsError(try store.markRemoval(accountID: 1001, token: "absent"))
    try store.write("first")
    XCTAssertThrowsError(try store.markRemoval(accountID: 1001, token: "stale"))
    XCTAssertFalse(try store.readSignOutPending())
    try store.markRemoval(accountID: 1001, token: "first")
    let reopened = PutioKeychainTokenStore(service: service)
    XCTAssertEqual(try reopened.removalAccountID(), 1001)
    XCTAssertTrue(try reopened.readSignOutPending())
    try reopened.markSignOutPending()
    XCTAssertNil(try store.removalAccountID())
    XCTAssertTrue(try store.readSignOutPending())
    try store.markRemoval(accountID: 1001, token: "first")
    try store.write("second")
    XCTAssertNil(try reopened.removalAccountID())
    XCTAssertFalse(try reopened.readSignOutPending())
  }

  func testSignOutMarkStaysWithTheCredentialUntilANewTokenOrAClear() throws {
    let store = PutioKeychainTokenStore(service: service)
    try store.markSignOutPending()
    XCTAssertFalse(try store.readSignOutPending())

    try store.write("signed-in-token")
    XCTAssertFalse(try store.readSignOutPending())

    try store.markSignOutPending()
    XCTAssertTrue(try store.readSignOutPending())
    XCTAssertEqual(try store.read(), "signed-in-token")
    XCTAssertTrue(try PutioKeychainTokenStore(service: service).readSignOutPending())

    try store.write("new-token")
    XCTAssertFalse(try store.readSignOutPending())

    try store.markSignOutPending()
    try store.clear()
    XCTAssertFalse(try store.readSignOutPending())
    XCTAssertNil(try store.read())
  }
}
