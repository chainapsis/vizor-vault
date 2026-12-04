import Foundation
import XCTest
@testable import Runner

final class PassphraseTests: XCTestCase {
  func testEdgeBackUsesTheSharedDistanceFlickAndReversalThresholds() {
    XCTAssertFalse(IOSPassphraseViewController.shouldCommitEdgeBack(translation: 63, velocity: 0))
    XCTAssertTrue(IOSPassphraseViewController.shouldCommitEdgeBack(translation: 64, velocity: 0))
    XCTAssertFalse(IOSPassphraseViewController.shouldCommitEdgeBack(translation: 15, velocity: 700))
    XCTAssertTrue(IOSPassphraseViewController.shouldCommitEdgeBack(translation: 16, velocity: 500))
    XCTAssertFalse(IOSPassphraseViewController.shouldCommitEdgeBack(translation: 80, velocity: -101))
    XCTAssertTrue(IOSPassphraseViewController.shouldCommitEdgeBack(translation: 80, velocity: -100))
    XCTAssertFalse(IOSPassphraseViewController.shouldCommitEdgeBack(translation: -80, velocity: 0))
  }

  func testConfirmationAvailabilityMatchesBIP39NFKDWithoutTrimmingOrCaseFolding() {
    XCTAssertFalse(IOSPassphraseConfirmation.matches("", ""))
    XCTAssertFalse(IOSPassphraseConfirmation.matches("public", ""))
    XCTAssertFalse(IOSPassphraseConfirmation.matches("public", "different"))
    XCTAssertFalse(IOSPassphraseConfirmation.matches("public", "Public"))
    XCTAssertFalse(IOSPassphraseConfirmation.matches(" public ", "public"))
    XCTAssertTrue(IOSPassphraseConfirmation.matches(" ", " "))
    XCTAssertTrue(IOSPassphraseConfirmation.matches("Caf\u{00e9}", "Cafe\u{0301}"))
    XCTAssertTrue(IOSPassphraseConfirmation.matches("\u{fb03}", "ffi"))
    XCTAssertTrue(IOSPassphraseConfirmation.matches("\u{ff21}", "A"))
    XCTAssertFalse(IOSPassphraseConfirmation.matches(String(repeating: "x", count: 1025),
      String(repeating: "x", count: 1025)))
  }

  private func submit(
    _ owner: IOSPassphraseContextOwner, _ first: IOSPassphraseUTF8, _ confirmation: IOSPassphraseUTF8,
    _ body: (VaultNativeToken, UnsafeBufferPointer<UInt8>, UnsafeBufferPointer<UInt8>) -> UInt32
  ) -> UInt32? {
    var status: UInt32?
    _ = first.withBytes { lhs in
      _ = confirmation.withBytes { rhs in status = owner.submit(first: lhs, confirmation: rhs, body: body) }
    }
    return status
  }

  func testUTF8AdapterPreservesUnicodeWhitespaceAndEmptyInputExactly() throws {
    for value in ["", "  spaced\n", "秘密", "e\u{301}", "é", "🛡️"] {
      let buffer = try XCTUnwrap(IOSPassphraseUTF8(value))
      defer { buffer.close() }
      let encoded = try XCTUnwrap(buffer.withBytes { Data(buffer: $0) })
      XCTAssertEqual(encoded, value.data(using: .utf8))
    }
  }

  func testUTF8AdapterRejectsOversizedInputBeforeEncodingWithoutTruncation() throws {
    let admitted = String(repeating: "a", count: IOSPassphraseUTF8.maximumUTF16Units)
    let buffer = try XCTUnwrap(IOSPassphraseUTF8(admitted))
    defer { buffer.close() }
    XCTAssertEqual(buffer.withBytes { $0.count }, IOSPassphraseUTF8.maximumUTF16Units)
    XCTAssertNil(IOSPassphraseUTF8(admitted + "a"))
  }

  func testStatusRequestRequiresExactIntegerVersionPacket() {
    XCTAssertTrue(IOSPassphraseRequest.parsesStatus(["version": NSNumber(value: 1)]))
    XCTAssertFalse(IOSPassphraseRequest.parsesStatus(["version": true]))
    XCTAssertFalse(IOSPassphraseRequest.parsesStatus(["version": 1, "id": "extra"]))
    XCTAssertFalse(IOSPassphraseRequest.parsesStatus(nil))
  }

  func testContextOwnerKeepsOneTokenAcrossMismatchAndPreparedCommit() throws {
    var token = VaultNativeToken()
    withUnsafeMutableBytes(of: &token.bytes) { $0[0] = 7 }
    var cancelled = 0, submitted: [Data] = []
    let owner = IOSPassphraseContextOwner(
      id: "owner", token: &token,
      cancel: { _ in cancelled += 1; return 0 })
    XCTAssertTrue(withUnsafeBytes(of: token.bytes) { $0.allSatisfy { $0 == 0 } })
    let first = try XCTUnwrap(IOSPassphraseUTF8("e\u{301}"))
    let second = try XCTUnwrap(IOSPassphraseUTF8("é"))
    XCTAssertEqual(submit(owner, first, second) { _, left, right in
      submitted = [Data(buffer: left), Data(buffer: right)]; return 16
    }, 16)
    XCTAssertTrue(owner.canRetryAuthentication == false)
    XCTAssertEqual(submit(owner, first, second) { _, _, _ in 0 }, 0)
    XCTAssertTrue(owner.canRetryAuthentication)
    XCTAssertEqual(owner.prepare { _ in 0 }, 0)
    XCTAssertTrue(owner.commit { _ in 0 })
    XCTAssertEqual(submitted, [Data("e\u{301}".utf8), Data("é".utf8)])
    XCTAssertTrue(owner.cancel())
    XCTAssertEqual(cancelled, 0)
  }

  func testContextOwnerCancelsFailedCommitExactlyOnce() throws {
    var token = VaultNativeToken()
    withUnsafeMutableBytes(of: &token.bytes) { $0[0] = 9 }
    var cancelled = 0
    let owner = IOSPassphraseContextOwner(
      id: "owner", token: &token,
      cancel: { _ in cancelled += 1; return 0 })
    let value = try XCTUnwrap(IOSPassphraseUTF8("same"))
    XCTAssertEqual(submit(owner, value, value) { _, _, _ in 0 }, 0)
    XCTAssertEqual(owner.prepare { _ in 0 }, 0)
    XCTAssertFalse(owner.commit { _ in 5 })
    XCTAssertEqual(cancelled, 1)
    XCTAssertTrue(owner.cancel())
    XCTAssertEqual(cancelled, 1)
  }
}
