import Foundation
import KeychainAccess

class PutioKeychain {
    static let sharedInstance = PutioKeychain()

    static let shipped258ServiceKey = "com.putio.tvOS"

    let tokenKey: String = "access_token"
    private let tokenOwnerKey = "access_token_account_id"
    private let signedOutAccountKey = "signed_out_account_id"
    let keychain: Keychain
    private let legacyKeychain: Keychain?
    private let signedOutAccountQueue: DispatchQueue

    init(
        serviceKey: String = APP_KEYCHAIN_SERVICE,
        legacyServiceKey: String? = PutioKeychain.shipped258ServiceKey,
        signedOutAccountQueue: DispatchQueue = DispatchQueue(label: "io.put.keychain.signed-out-account", qos: .utility)
    ) {
        keychain = Keychain(service: serviceKey)
        legacyKeychain = legacyServiceKey.flatMap { $0 == serviceKey ? nil : Keychain(service: $0) }
        self.signedOutAccountQueue = signedOutAccountQueue
    }

    func getToken(adoptsShipped258Token: Bool = false) -> String? {
        if let token = keychain[tokenKey] {
            return token
        }

        guard let legacyKeychain, let token = legacyKeychain[tokenKey] else { return nil }
        guard adoptsShipped258Token else {
            legacyKeychain[tokenKey] = nil
            return nil
        }
        keychain[tokenKey] = token
        if keychain[tokenKey] == token {
            legacyKeychain[tokenKey] = nil
        }
        return token
    }

    func setToken(_ token: String) {
        if keychain[tokenKey] != token {
            keychain[tokenOwnerKey] = nil
        }
        self.keychain[tokenKey] = token
    }

    var tokenOwnerID: Int? {
        guard keychain[tokenKey] != nil else { return nil }
        return keychain[tokenOwnerKey].flatMap(Int.init)
    }

    func setTokenOwner(accountID: Int, for token: String) {
        guard keychain[tokenKey] == token else { return }
        keychain[tokenOwnerKey] = String(accountID)
    }

    var signedOutAccountID: Int? {
        signedOutAccountQueue.sync { keychain[signedOutAccountKey].flatMap(Int.init) }
    }

    func signOut(cachedUserID: Int?) {
        if let accountID = tokenOwnerID ?? cachedUserID {
            recordSignedOutAccount(accountID)
        }
        clearToken()
    }

    func signIn(token: String, cachedUserID: Int?) {
        if let cachedUserID {
            recordSignedOutAccount(cachedUserID)
        }
        setToken(token)
    }

    private func recordSignedOutAccount(_ accountID: Int) {
        signedOutAccountQueue.sync { keychain[signedOutAccountKey] = String(accountID) }
    }

    func clearSignedOutAccount() {
        signedOutAccountQueue.async { [keychain, signedOutAccountKey] in
            keychain[signedOutAccountKey] = nil
        }
    }

    func clearToken() {
        self.keychain[tokenKey] = nil
        self.keychain[tokenOwnerKey] = nil
        legacyKeychain?[tokenKey] = nil
    }
}
