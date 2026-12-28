import Foundation
import XCTest
@testable import Runner

final class PassphraseTests: XCTestCase {
  private func input(_ value: String) -> IOSPassphraseUTF8? {
    Array(value.utf8).withUnsafeBufferPointer { IOSPassphraseUTF8($0) }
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
}
