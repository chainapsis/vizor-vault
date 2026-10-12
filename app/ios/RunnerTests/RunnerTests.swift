import Flutter
import LocalAuthentication
import Security
import UIKit
import XCTest
@testable import Runner

class RunnerTests: XCTestCase {
  func testSimulatorResultIsAlwaysUnverified() {
    let report = IOSCapabilityClassifier.classify(
      isSimulator: true,
      policyAvailable: true,
      policyErrorCode: nil,
      accessControlCreated: true,
      randomStatus: errSecSuccess,
      preflightCleanupStatus: errSecSuccess,
      addStatus: errSecSuccess,
      cleanupStatus: errSecSuccess
    )

    XCTAssertEqual(report.status, .unverified)
    XCTAssertEqual(report.profileStatus, .unverified)
  }

  func testPhysicalRuntimeNeedsEveryProbeStep() {
    let report = IOSCapabilityClassifier.classify(
      isSimulator: false,
      policyAvailable: true,
      policyErrorCode: nil,
      accessControlCreated: true,
      randomStatus: errSecSuccess,
      preflightCleanupStatus: errSecSuccess,
      addStatus: errSecSuccess,
      cleanupStatus: errSecSuccess
    )

    XCTAssertEqual(report.status, .available)
    XCTAssertFalse(report.asDictionary["physicalValidation"] as? Bool ?? true)
  }

  func testCleanupFailureIsUnverifiedAndDoesNotClaimRemoval() {
    let report = IOSCapabilityClassifier.classify(
      isSimulator: false,
      policyAvailable: true,
      policyErrorCode: nil,
      accessControlCreated: true,
      randomStatus: errSecSuccess,
      preflightCleanupStatus: errSecSuccess,
      addStatus: errSecSuccess,
      cleanupStatus: errSecInteractionNotAllowed
    )

    XCTAssertEqual(report.status, .unverified)
    XCTAssertEqual(report.profileStatus, .unverified)
    XCTAssertTrue(report.profileReason.contains("remove"))
    XCTAssertTrue(report.details[0].contains("not confirmed"))
  }

  func testRandomFailureIsReportedAtRandomStage() {
    let report = IOSCapabilityClassifier.classify(
      isSimulator: false,
      policyAvailable: true,
      policyErrorCode: nil,
      accessControlCreated: true,
      randomStatus: errSecNotAvailable,
      preflightCleanupStatus: errSecSuccess,
      addStatus: errSecSuccess,
      cleanupStatus: errSecSuccess
    )

    XCTAssertEqual(report.status, .unverified)
    XCTAssertTrue(report.profileReason.contains("synthetic probe bytes"))
  }

  func testKnownUnavailablePolicyIsUnsupported() {
    let report = IOSCapabilityClassifier.classify(
      isSimulator: false,
      policyAvailable: false,
      policyErrorCode: LAError.Code.passcodeNotSet.rawValue,
      accessControlCreated: false,
      randomStatus: errSecSuccess,
      preflightCleanupStatus: errSecSuccess,
      addStatus: errSecSuccess,
      cleanupStatus: errSecSuccess
    )

    XCTAssertEqual(report.status, .unsupported)
    XCTAssertEqual(report.profileStatus, .unsupported)
  }

  func testTransientPolicyFailureIsUnverified() {
    let report = IOSCapabilityClassifier.classify(
      isSimulator: false,
      policyAvailable: false,
      policyErrorCode: LAError.Code.notInteractive.rawValue,
      accessControlCreated: false,
      randomStatus: errSecSuccess,
      preflightCleanupStatus: errSecSuccess,
      addStatus: errSecSuccess,
      cleanupStatus: errSecSuccess
    )

    XCTAssertEqual(report.status, .unverified)
    XCTAssertTrue(report.profileReason.contains("not be verified"))
  }

  func testAddFailureIsUnverifiedAndReportedAtAddStage() {
    let report = IOSCapabilityClassifier.classify(
      isSimulator: false,
      policyAvailable: true,
      policyErrorCode: nil,
      accessControlCreated: true,
      randomStatus: errSecSuccess,
      preflightCleanupStatus: errSecSuccess,
      addStatus: errSecInteractionNotAllowed,
      cleanupStatus: errSecSuccess
    )

    XCTAssertEqual(report.status, .unverified)
    XCTAssertTrue(report.profileReason.contains("protected Keychain item"))
  }

  func testPreviousProbeCleanupFailureIsUnverifiedAndReported() {
    let report = IOSCapabilityClassifier.classify(
      isSimulator: false,
      policyAvailable: true,
      policyErrorCode: nil,
      accessControlCreated: true,
      randomStatus: errSecSuccess,
      preflightCleanupStatus: errSecInteractionNotAllowed,
      addStatus: errSecSuccess,
      cleanupStatus: errSecSuccess
    )

    XCTAssertEqual(report.status, .unverified)
    XCTAssertTrue(report.profileReason.contains("earlier probe"))
  }

  func testLifecycleTicketsAreInvalidatedBeforeResetAndAcrossReactivation() {
    let gate = IOSLifecycleGate()

    XCTAssertNil(gate.ticketIfActive())
    gate.didBecomeActive()
    let firstTicket = try! XCTUnwrap(gate.ticketIfActive())
    XCTAssertTrue(gate.isCurrent(firstTicket))

    gate.didBecomeInactive()
    XCTAssertFalse(gate.isCurrent(firstTicket))
    XCTAssertNil(gate.ticketIfActive())

    gate.didBecomeActive()
    let secondTicket = try! XCTUnwrap(gate.ticketIfActive())
    XCTAssertFalse(gate.isCurrent(firstTicket))
    XCTAssertTrue(gate.isCurrent(secondTicket))
  }
}
