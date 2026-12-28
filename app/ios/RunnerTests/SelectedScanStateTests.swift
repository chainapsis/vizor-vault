import Foundation
import XCTest
@testable import Runner

final class SelectedScanStateTests: XCTestCase {
  private let id = String(repeating: "1", count: 64)
  private let handle = String(repeating: "3", count: 64)

  func testCommandsAreExactLocalObservationMaps() {
    for method in ["readSelectedScanState", "consumeSelectedScanState"] {
      var valid: [String: Any] = ["version": 1, "id": id, "handle": handle]
      if method == "consumeSelectedScanState" { valid["revision"] = Int64(1) }
      XCTAssertNotNil(IOSSelectedScanCommand.parse(method: method, arguments: valid))
      for addition in [["extra": 1], ["generation": 7], ["version": true], ["version": 1.0],
                       ["handle": String(repeating: "0", count: 64)]] as [[String: Any]] {
        XCTAssertNil(IOSSelectedScanCommand.parse(method: method,
          arguments: valid.merging(addition) { _, new in new }))
      }
    }
    for value: Any in [true, 1.0, Int64(0), Int64(-1)] {
      XCTAssertNil(IOSSelectedScanCommand.parse(method: "consumeSelectedScanState",
        arguments: ["version": 1, "id": id, "handle": handle, "revision": value]))
    }
  }
}
