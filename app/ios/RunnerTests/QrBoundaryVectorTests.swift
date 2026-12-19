import Foundation
import XCTest
@testable import Runner

/// Camera admission only. Rust owns piece-data and typed UR decoding outcomes.
final class QrBoundaryVectorTests: XCTestCase {
  private struct Vector {
    let id: String
    let size: Int
    let preflight: String
    let publicReceiver: String
    let text: String
  }

  private struct Observation {
    var submitted: [String] = []
    var emitted: [Data] = []
    var stops = 0
    var releases = 0
    var resourceLimits = 0
    var nonASCIICalls = 0
  }

  private enum CameraPurpose { case requestReview, receiveAddress, unified }
  private let purposes: [CameraPurpose] = [.requestReview, .receiveAddress, .unified]

  private func vectors() throws -> [Vector] {
    let url = try XCTUnwrap(Bundle(for: Self.self).url(
      forResource: "qr-transport-boundaries", withExtension: "tsv"))
    let text = try String(contentsOf: url, encoding: .utf8)
    let rows = try text.split(separator: "\n").filter { !$0.hasPrefix("#") }.map { line in
      let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
      XCTAssertEqual(fields.count, 7, "Fixture stage columns changed")
      guard fields.count == 7 else {
        throw NSError(domain: "QrBoundaryVectorTests", code: 1)
      }
      return Vector(id: String(fields[0]), size: try XCTUnwrap(Int(fields[2])),
        preflight: String(fields[3]), publicReceiver: String(fields[5]), text: String(fields[6]))
    }
    XCTAssertEqual(rows.count, 8)
    return rows
  }

  private func observe(_ text: String, purpose: CameraPurpose) throws -> Observation {
    var result = Observation()
    let progress = try JSONSerialization.data(withJSONObject: [
      "ok": true, "handle": String(repeating: "a", count: 64), "status": "incomplete",
      "uniqueFragments": 1, "expectedFragments": 2,
    ])
    let coordinator = IOSQrFrameCoordinator(
      submit: { fragment, done in
        result.submitted.append(fragment)
        // A deterministic progress reply observes the real coordinator handoff;
        // it does not simulate acceptance by a native UR/transaction receiver.
        done(progress)
      },
      emit: { data, delivered in result.emitted.append(data); delivered() },
      onResourceLimit: { result.resourceLimits += 1 },
      stop: { result.stops += 1 },
      stopAddress: { $0() },
      nonASCIIFrame: {
        result.nonASCIICalls += 1
        // Same purpose policy as IOSQrCameraView's selected admission.
        switch purpose {
        case .requestReview: return .fail
        case .receiveAddress: return .ignore
        case .unified: return .submit
        }
      })
    coordinator.receive(text) { result.releases += 1 }
    return result
  }

  func testMixedCaseBodyIsForwardedUnchangedForEveryPurpose() throws {
    let row = try XCTUnwrap(try vectors().first { $0.id == "mixed-case-body" })
    XCTAssertEqual(row.preflight, "invalid_ur_framing")
    XCTAssertEqual(row.publicReceiver, "invalid_ur_framing")
    XCTAssertTrue(row.text.hasPrefix("ur:vv-round-request/"))
    XCTAssertNotEqual(row.text, row.text.lowercased())
    for purpose in purposes {
      let result = try observe(row.text, purpose: purpose)
      XCTAssertEqual(result.submitted, [row.text], "\(purpose)")
      XCTAssertEqual(result.emitted.map(IOSQrCameraResponse.classify), [.progress])
      XCTAssertEqual(result.stops, 0)
      XCTAssertEqual(result.resourceLimits, 0)
      XCTAssertEqual(result.nonASCIICalls, 0)
      XCTAssertEqual(result.releases, 1)
    }
  }

  func testOversizeNonASCIIIsInvalidBeforePurposePolicyForEveryPurpose() throws {
    let row = try XCTUnwrap(try vectors().first { $0.id == "non-ascii-length" })
    XCTAssertEqual(row.size, 1500)
    XCTAssertEqual(row.text, String(repeating: "\u{D55C}", count: row.size))
    XCTAssertEqual(row.text.utf16.count, 1500)
    XCTAssertEqual(row.text.utf8.count, 4500)
    XCTAssertEqual(IOSQrFrameValidator.maximumFragmentBytes, 4096)
    XCTAssertEqual(row.preflight, "invalid_ur_framing")
    XCTAssertEqual(row.publicReceiver, "unsupported_request")
    for purpose in purposes {
      let result = try observe(row.text, purpose: purpose)
      XCTAssertTrue(result.submitted.isEmpty, "\(purpose)")
      XCTAssertEqual(result.nonASCIICalls, 0, "Oversize input never consults the purpose policy")
      XCTAssertEqual(result.resourceLimits, 0, "Non-ASCII validity fails before the ASCII size gate")
      XCTAssertEqual(result.stops, 1)
      XCTAssertEqual(result.releases, 1)
      XCTAssertEqual(result.emitted.count, 1)
      let data = try XCTUnwrap(result.emitted.first)
      let error = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
      XCTAssertEqual(error["error"] as? String, "camera_invalid_frame", "\(purpose)")
      XCTAssertEqual(IOSQrCameraResponse.classify(data), .terminal)
    }
  }

  func testBothSinglePartDataBoundariesReachSubmitForEveryPurpose() throws {
    let rows = try vectors()
    for size in [1536, 1537] {
      let row = try XCTUnwrap(rows.first { $0.id == "single-\(size)" })
      XCTAssertEqual(row.size, size)
      XCTAssertEqual(row.publicReceiver, size == 1536 ? "complete" : "fragment_data_limit")
      XCTAssertLessThanOrEqual(row.text.utf8.count, IOSQrFrameValidator.maximumFragmentBytes)
      XCTAssertTrue(row.text.utf8.allSatisfy { $0 < 128 })
      for purpose in purposes {
        let result = try observe(row.text, purpose: purpose)
        XCTAssertEqual(result.submitted, [row.text], "\(size) \(purpose)")
        XCTAssertEqual(result.emitted.map(IOSQrCameraResponse.classify), [.progress])
        XCTAssertEqual(result.stops, 0)
        XCTAssertEqual(result.resourceLimits, 0)
        XCTAssertEqual(result.nonASCIICalls, 0)
        XCTAssertEqual(result.releases, 1)
      }
    }
  }
}
