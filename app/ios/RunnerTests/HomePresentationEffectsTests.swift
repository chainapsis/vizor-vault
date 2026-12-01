import Foundation
import XCTest
@testable import Runner

private final class HomeBannerTestDefaults: UserDefaults {
  var flushSucceeds = true
  var flushCount = 0

  override func synchronize() -> Bool {
    flushCount += 1
    return flushSucceeds && super.synchronize()
  }
}

final class HomePresentationEffectsTests: XCTestCase {
  func testRequestsRejectBooleanFloatingAndExtraArguments() {
    XCTAssertTrue(IOSHomePresentationRequest.isValid(["version": 1]))
    for value: Any in [NSNull(), ["version": true], ["version": 1.0],
                       ["version": 2], ["version": 1, "path": "ignored"], [:]] {
      XCTAssertFalse(IOSHomePresentationRequest.isValid(value))
    }
  }

  func testBannerPersistsAcrossFreshOwnersAndConsumesIdempotently() throws {
    let suite = "HomePresentationEffectsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(HomeBannerTestDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = IOSHomeConnectBannerPreferences(defaults: defaults)
    XCTAssertFalse(try store.read())
    XCTAssertTrue(try store.consume())
    XCTAssertTrue(try store.consume())
    XCTAssertEqual(defaults.flushCount, 2)
    let fresh = try XCTUnwrap(UserDefaults(suiteName: suite))
    XCTAssertTrue(try IOSHomeConnectBannerPreferences(defaults: fresh).read())
  }

  func testFailedFlushCannotBeAcknowledgedByAnInMemoryRetry() throws {
    let suite = "HomePresentationEffectsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(HomeBannerTestDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = IOSHomeConnectBannerPreferences(defaults: defaults)
    defaults.flushSucceeds = false
    XCTAssertThrowsError(try store.consume())
    XCTAssertThrowsError(try store.consume())
    XCTAssertEqual(defaults.flushCount, 2)
    defaults.flushSucceeds = true
    XCTAssertTrue(try store.consume())
    XCTAssertEqual(defaults.flushCount, 3)
  }

  func testMalformedStoredFlagIsNotCoercedIntoAnAcknowledgement() throws {
    let suite = "HomePresentationEffectsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("true", forKey: IOSHomeConnectBannerPreferences.key)
    XCTAssertThrowsError(try IOSHomeConnectBannerPreferences(defaults: defaults).read())
  }
}
