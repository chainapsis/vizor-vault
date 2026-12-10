import Foundation
import XCTest
@testable import Runner

final class PassphraseTests: XCTestCase {
  private func input(_ value: String) -> IOSPassphraseUTF8? {
    Array(value.utf8).withUnsafeBufferPointer { IOSPassphraseUTF8($0) }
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
      let buffer = try XCTUnwrap(input(value))
      defer { buffer.close() }
      let encoded = try XCTUnwrap(buffer.withBytes { Data(buffer: $0) })
      XCTAssertEqual(encoded, value.data(using: .utf8))
    }
  }

  func testRawAdapterRejectsOversizedBorrowWithoutTruncation() throws {
    let admitted = String(repeating: "a", count: 256)
    let buffer = try XCTUnwrap(input(admitted))
    defer { buffer.close() }
    XCTAssertEqual(buffer.withBytes { $0.count }, 256)
    XCTAssertNil(input(admitted + "a"))
  }

  func testContextReplyMetadataRequiresIntegerVersion() throws {
    for (version, copied) in [(NSNumber(value: 1), true), (NSNumber(value: true), false),
                              (NSNumber(value: 1.5), false)] {
      let bytes = try XCTUnwrap(IOSSessionSnapshot.metadata(method: "fixture", arguments: nil,
        reply: ["version": version]))
      let fields = try XCTUnwrap(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
      let reply = try XCTUnwrap(fields["reply"] as? [String: Any])
      XCTAssertEqual(reply["version"] != nil, copied)
    }
  }

  func testContextOwnerKeepsOneTokenAcrossMismatchAndPreparedCommit() throws {
    var token = VaultNativeToken()
    withUnsafeMutableBytes(of: &token.bytes) { $0[0] = 7 }
    var cancelled = 0, submitted: [Data] = []
    let owner = IOSPassphraseContextOwner(
      id: "owner", token: &token,
      cancel: { _ in cancelled += 1; return 0 })
    XCTAssertTrue(withUnsafeBytes(of: token.bytes) { $0.allSatisfy { $0 == 0 } })
    let first = try XCTUnwrap(input("e\u{301}"))
    let second = try XCTUnwrap(input("é"))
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
    let value = try XCTUnwrap(input("same"))
    XCTAssertEqual(submit(owner, value, value) { _, _, _ in 0 }, 0)
    XCTAssertEqual(owner.prepare { _ in 0 }, 0)
    XCTAssertFalse(owner.commit { _ in 5 })
    XCTAssertEqual(cancelled, 1)
    XCTAssertTrue(owner.cancel())
    XCTAssertEqual(cancelled, 1)
  }
}
