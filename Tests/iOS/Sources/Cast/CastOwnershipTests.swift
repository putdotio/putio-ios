import Foundation
import PutioCore
import Testing

@testable import Putio

struct CastOwnershipTests {
  private let suite = "CastOwnershipTests.\(UUID().uuidString)"

  @Test func recoveryBeforeAnAccountExists() {
    #expect(PutioCastAccount(.unknown, cleanupPending: false) == .restoring)
    #expect(PutioCastAccount(.unknown, cleanupPending: true) == .inactive)
    #expect(PutioCastAccount(.signingOut, cleanupPending: true) == .inactive)
    #expect(PutioCastAccount(.signedOut(.userSignedOut), cleanupPending: false) == .inactive)
    #expect(PutioCastAccount(.signedOut(.sessionExpired), cleanupPending: false) == .inactive)
    let locked = PutioSessionState.signedOut(.restoreFailed(.secureStorage, message: "locked"))
    #expect(PutioCastAccount(locked, cleanupPending: false) == .restoring)
  }

  @Test(arguments: [false, true])
  func interruptedEnd(accepted: Bool) throws {
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var cast = PutioCastOwnership(defaults: defaults)
    cast.restored(1)
    #expect(cast.arrival(.started("tv")) == .attach)
    cast.leave()
    var attempts = 0
    let retry = cast.needsEndRetry(receiver: "E3A4ADFA") {
      attempts += 1
      return accepted
    }
    #expect(attempts == 1)
    #expect(retry == !accepted)
    PutioCastReceiver.remember(usesPutioReceiver: false, in: defaults)
    #expect(PutioCastOwnership.takeCleanupReceiver(in: defaults) == "E3A4ADFA")
    #expect(PutioCastOwnership.takeCleanupReceiver(in: defaults) == nil)
    #expect(!PutioCastReceiver.rememberedChoice(in: defaults))
    var relaunched = PutioCastOwnership(defaults: defaults)
    #expect(relaunched.arrival(.existing) == .wait)
    relaunched.leave()
    #expect(relaunched.arrival(.resumed) == .end)
    relaunched.clearCleanupReceiver()
    relaunched.restored(1)
    #expect(relaunched.arrival(.started("tv")) == .end)
    #expect(!relaunched.canControl)
  }

  @Test func coldExitAndExplicitReconnect() throws {
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var cast = PutioCastOwnership(defaults: defaults)
    #expect(cast.arrival(.resumed) == .wait)
    cast.leave()
    #expect(cast.arrival(.existing) == .end)
    cast.restored(2)
    cast.connecting(to: "speaker")
    cast.startFailed()
    #expect(cast.arrival(.started("speaker")) == .end)
    cast.connecting(to: "speaker")
    #expect(cast.arrival(.resumed) == .end)
    #expect(cast.arrival(.started("tv")) == .end)
    #expect(cast.arrival(.started("speaker")) == .attach)
    #expect(cast.canControl)
    var restored = PutioCastOwnership(defaults: defaults)
    restored.restored(2)
    #expect(restored.arrival(.resumed) == .attach)
    var other = PutioCastOwnership(defaults: defaults)
    other.restored(3)
    #expect(other.arrival(.existing) == .end)
  }
}
