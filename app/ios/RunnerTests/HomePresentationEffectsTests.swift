import Foundation
import UIKit
import XCTest
@testable import Runner

final class HomePresentationEffectsTests: XCTestCase {
  func testOnlyPortraitPublishesGyroAxesAndOtherOrientationsResetOnce() throws {
    for orientation: UIInterfaceOrientation? in [nil, .unknown, .portraitUpsideDown,
                                                .landscapeLeft, .landscapeRight] {
      var projection = IOSHomeMotionProjection()
      let portrait = try XCTUnwrap(projection.event(x: 0.2, y: -0.3, z: 0.4, timestamp: 10,
                                                   orientation: .portrait))
      XCTAssertEqual(Set(portrait.keys), ["version", "x", "y", "z", "timestamp"])
      XCTAssertEqual(portrait["x"] as? Double, 0.2)
      XCTAssertEqual(portrait["y"] as? Double, -0.3)
      XCTAssertEqual(portrait["z"] as? Double, 0.4)
      XCTAssertEqual(portrait["timestamp"] as? Double, 10)

      let reset = try XCTUnwrap(projection.event(x: 9, y: 9, z: 9, timestamp: 11,
                                                orientation: orientation))
      XCTAssertEqual(Set(reset.keys), ["version", "reset"])
      XCTAssertEqual(reset["version"] as? Int, 1)
      XCTAssertEqual(reset["reset"] as? Bool, true)
      XCTAssertNil(projection.event(x: 9, y: 9, z: 9, timestamp: 12,
                                    orientation: orientation))

      let resumed = try XCTUnwrap(projection.event(x: -0.5, y: 0.6, z: 0, timestamp: 13,
                                                  orientation: .portrait))
      XCTAssertEqual(resumed["x"] as? Double, -0.5)
      XCTAssertEqual(resumed["y"] as? Double, 0.6)
      XCTAssertEqual(resumed["timestamp"] as? Double, 13)
      XCTAssertNotNil(projection.event(x: 0, y: 0, z: 0, timestamp: 14,
                                       orientation: orientation))
    }
  }

  func testStartingOutsidePortraitResetsWithoutPublishingRawAxes() throws {
    var projection = IOSHomeMotionProjection()
    let reset = try XCTUnwrap(projection.event(x: 1, y: 2, z: 3, timestamp: 1,
                                              orientation: nil))
    XCTAssertEqual(Set(reset.keys), ["version", "reset"])
    XCTAssertNil(projection.event(x: 1, y: 2, z: 3, timestamp: 2, orientation: .landscapeLeft))
    XCTAssertNotNil(projection.event(x: 1, y: 2, z: 3, timestamp: 3, orientation: .portrait))
  }

  func testRequestsRejectBooleanFloatingAndExtraArguments() {
    XCTAssertTrue(IOSHomePresentationRequest.isValid(["version": 1]))
    for value: Any in [NSNull(), ["version": true], ["version": 1.0],
                       ["version": 2], ["version": 1, "path": "ignored"], [:]] {
      XCTAssertFalse(IOSHomePresentationRequest.isValid(value))
    }
  }
}
