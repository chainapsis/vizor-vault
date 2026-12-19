import Foundation
import XCTest
@testable import Runner

final class NativeWorkTests: XCTestCase {
  func testPublicPackageVersionMetadata() {
    let value = IOSAppVersionMetadata.payload(
      name: "0.1.0", build: "2026101909", supportedNetworkUpgrade: "public upgrade")
    XCTAssertEqual(value["version"] as? Int, 1)
    XCTAssertEqual(value["name"] as? String, "0.1.0")
    XCTAssertEqual(value["build"] as? String, "2026101909")
    XCTAssertEqual(value["supportedNetworkUpgrade"] as? String, "public upgrade")
    XCTAssertEqual(Set(value.keys), ["version", "name", "build", "supportedNetworkUpgrade"])
    let unavailable = IOSAppVersionMetadata.payload(name: nil, build: nil, supportedNetworkUpgrade: nil)
    XCTAssertTrue(unavailable["name"] is NSNull)
    XCTAssertTrue(unavailable["build"] is NSNull)
    XCTAssertTrue(unavailable["supportedNetworkUpgrade"] is NSNull)
    for invalid in [nil, "", "bad\n", String(repeating: "x", count: 81)] as [String?] {
      XCTAssertTrue(IOSAppVersionMetadata.payload(
        name: "0.1.0", build: "2", supportedNetworkUpgrade: invalid)["name"] is NSNull)
    }
    XCTAssertTrue(IOSAppVersionMetadata.payload(
      name: "0.1.0\n", build: "2", supportedNetworkUpgrade: "public upgrade")["name"] is NSNull)
  }
  func testSupportedUpgradeMetadataCopiesBoundedPublicBytesAndAlwaysFrees() {
    for bytes: [UInt8] in [Array("public upgrade".utf8), [], [0], [0xc3, 0xa9], [UInt8](repeating: 65, count: 81)] {
      let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, bytes.count))
      for (index, byte) in bytes.enumerated() { pointer[index] = byte }
      var frees = 0
      let value = IOSAppVersionMetadata.supportedUpgrade(
        read: { VaultMobileBuffer(data: pointer, len: bytes.count) },
        free: { buffer in
          XCTAssertEqual(buffer.data, pointer)
          frees += 1
          pointer.deallocate()
        })
      XCTAssertEqual(value, bytes == Array("public upgrade".utf8) ? "public upgrade" : nil)
      XCTAssertEqual(frees, 1)
    }
    var nilFrees = 0
    XCTAssertNil(IOSAppVersionMetadata.supportedUpgrade(
      read: { VaultMobileBuffer(data: nil, len: 3) }, free: { _ in nilFrees += 1 }))
    XCTAssertEqual(nilFrees, 1)
    XCTAssertNotNil(IOSAppVersionMetadata.supportedUpgrade(), "Actual linked core getter supplies the public name")
  }
  private func fails(_ expected: IOSVaultFailure, _ body: () throws -> Void) {
    do { try body(); XCTFail("Unexpected admission") }
    catch { XCTAssertEqual(error as? IOSVaultFailure, expected) }
  }
  func testDetachedCameraStopRetainsExclusionThroughActualQueueDrain() throws {
    let gate = IOSVaultStorageGate(), owner = try gate.reserveOwner(), use = try owner.acquireUse()
    let entered = expectation(description: "camera stop entered"), finished = expectation(description: "camera stop drained")
    let release = DispatchSemaphore(value: 0)
    var running = true
    owner.close()
    IOSCameraShutdown.stop(on: DispatchQueue(label: "test.camera.stop"), use: use,
      isRunning: { running }, stopRunning: {
        entered.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 8), .success); running = false
      }, completion: { finished.fulfill() })
    wait(for: [entered], timeout: 8)
    fails(.busy) { _ = try gate.reserveRemoval() }
    release.signal()
    wait(for: [finished], timeout: 8)
    let removal = try gate.reserveRemoval(); removal.close()
  }
  func testUnconfirmedCameraStopPoisonsCustodyBeforeCompletion() throws {
    let gate = IOSVaultStorageGate(), owner = try gate.reserveOwner(), use = try owner.acquireUse()
    let finished = expectation(description: "unconfirmed stop blocked")
    owner.close()
    IOSCameraShutdown.stop(on: DispatchQueue(label: "test.camera.stop"), use: use,
      isRunning: { true }, stopRunning: {}, completion: {
        XCTAssertTrue(gate.hasCleanupFault); finished.fulfill()
      })
    wait(for: [finished], timeout: 8)
    fails(.storage) { _ = try gate.reserveRemoval() }
  }
}
