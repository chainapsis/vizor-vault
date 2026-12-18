import Foundation

final class IOSAddressBytes {
  private let lock = NSLock()
  private var value: [UInt8]
  init(_ bytes: UnsafeBufferPointer<UInt8>) { value = Array(bytes) }
  func withBytes<T>(_ body: (UnsafeBufferPointer<UInt8>) -> T) -> T? {
    lock.lock(); defer { lock.unlock() }
    guard !value.isEmpty else { return nil }
    return value.withUnsafeBufferPointer(body)
  }
  func close() {
    lock.lock(); defer { lock.unlock() }
    value.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    value.removeAll(keepingCapacity: false)
  }
  deinit { close() }
}

final class IOSAddressVerificationInput {
  private let lock = NSLock()
  private var handle: VaultNativeToken
  private var closed = false
  private let candidate: IOSAddressBytes
  let expectedNetwork: UInt32
  init(_ handle: VaultNativeToken, _ candidate: UnsafeBufferPointer<UInt8>, expectedNetwork: UInt32) {
    self.handle = handle; self.candidate = IOSAddressBytes(candidate); self.expectedNetwork = expectedNetwork
  }
  func withToken<T>(_ body: (VaultNativeToken) -> T) -> T? {
    lock.lock()
    if closed { lock.unlock(); return nil }
    var copy = handle
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &copy) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return body(copy)
  }
  func withInputs<T>(_ body: (VaultNativeToken, UnsafeBufferPointer<UInt8>) -> T) -> T? {
    withToken { token in candidate.withBytes { body(token, $0) } } ?? nil
  }
  // Call only after the protected serial worker has drained.
  func close() {
    lock.lock(); closed = true
    withUnsafeMutableBytes(of: &handle) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    lock.unlock()
    candidate.close()
  }
  deinit { close() }
}

struct IOSAddressClassification: Equatable {
  let status: UInt32
  let category: UInt32
  let detectedNetwork: UInt32
  let addressKind: UInt32
  let receiverMask: UInt32

  var terminalFailure: IOSVaultFailure? {
    VaultNativeStatusTable.addressCandidateFailure(status)
  }

  static func classify(_ bytes: UnsafeBufferPointer<UInt8>) -> IOSAddressClassification {
    var native = vault_address_classify_candidate(bytes.baseAddress, bytes.count)
    defer { withUnsafeMutableBytes(of: &native) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return IOSAddressClassification(
      status: native.status, category: native.category, detectedNetwork: native.detected_network,
      addressKind: native.address_kind, receiverMask: native.receiver_mask)
  }
}

final class IOSAddressVerificationResult {
  private let verdict: UInt32
  private let addressKind: UInt32
  private let activeNetwork: UInt32
  private let detectedNetwork: UInt32
  private let receiverMask: UInt32
  private let orchardState: UInt32
  private let saplingState: UInt32
  private let transparentState: UInt32
  private let unsupportedMask: UInt32
  private let searchLimit: UInt32
  private let address: IOSAddressBytes
  private init(_ values: [UInt32], _ address: UnsafeBufferPointer<UInt8>) {
    verdict = values[0]; addressKind = values[1]; activeNetwork = values[2]
    detectedNetwork = values[3]; receiverMask = values[4]; orchardState = values[5]
    saplingState = values[6]; transparentState = values[7]
    unsupportedMask = values[8]; searchLimit = values[9]
    self.address = IOSAddressBytes(address)
  }
  static func accept(_ result: inout VaultAddressVerificationResult,
                     expected: UnsafeBufferPointer<UInt8>, expectedNetwork: UInt32) -> Result<IOSAddressVerificationResult, IOSVaultFailure> {
    let values = [result.verdict, result.address_kind, result.active_network, result.detected_network,
                  result.receiver_mask, result.orchard_state, result.sapling_state, result.transparent_state,
                  result.unsupported_mask, result.search_limit]
    let status = result.status, count = result.address_len
    guard status == 0 else { return .failure(VaultNativeStatusTable.addressVerificationFailure(status)) }
    return withUnsafeBytes(of: &result.original_address) { bytes in
      // The answer is for the network and the exact address native asked about.
      guard values[2] == expectedNetwork, bytes.prefix(Int(count)).elementsEqual(expected) else { return .failure(.storage) }
      return .success(IOSAddressVerificationResult(values, expected))
    }
  }
  func copy() -> IOSAddressVerificationResult? {
    let values = [verdict, addressKind, activeNetwork, detectedNetwork, receiverMask,
                  orchardState, saplingState, transparentState, unsupportedMask, searchLimit]
    return address.withBytes { IOSAddressVerificationResult(values, $0) }
  }
  func presentation(handle: String) -> [String: Any]? {
    guard let verdictName = VaultNativeStatusTable.addressVerdictLabels[verdict],
          let kind = VaultNativeStatusTable.addressKindLabels[addressKind],
          let active = VaultNativeStatusTable.addressNetworkLabels[activeNetwork],
          let detected = VaultNativeStatusTable.addressNetworkLabels[detectedNetwork],
          let orchard = VaultNativeStatusTable.addressComponentStateLabels[orchardState],
          let sapling = VaultNativeStatusTable.addressComponentStateLabels[saplingState],
          let transparent = VaultNativeStatusTable.addressComponentStateLabels[transparentState] else { return nil }
    return address.withBytes { bytes in
      ["handle": handle, "accountIndex": 0, "verdict": verdictName,
       "addressKind": kind, "activeNetwork": active, "detectedNetwork": detected,
       "receiverMask": Int(receiverMask), "orchardState": orchard,
       "saplingState": sapling, "transparentState": transparent,
       "unsupportedMask": Int(unsupportedMask),
       "searchLimit": Int(searchLimit),
       "address": String(decoding: bytes, as: UTF8.self)]
    }
  }
  func close() { address.close() }
  deinit { close() }
}
