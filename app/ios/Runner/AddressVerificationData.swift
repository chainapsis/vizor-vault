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
  private let orchardKeys: UInt32
  private let address: IOSAddressBytes
  private init(_ values: [UInt32], _ address: UnsafeBufferPointer<UInt8>) {
    verdict = values[0]; addressKind = values[1]; activeNetwork = values[2]
    detectedNetwork = values[3]; receiverMask = values[4]; orchardState = values[5]
    saplingState = values[6]; transparentState = values[7]
    unsupportedMask = values[8]; searchLimit = values[9]; orchardKeys = values[10]
    self.address = IOSAddressBytes(address)
  }
  /// Rust binds the address and network to the check; this bounds the copy.
  static func accept(_ result: inout VaultAddressVerificationResult) -> Result<IOSAddressVerificationResult, IOSVaultFailure> {
    let values = [result.verdict, result.address_kind, result.active_network, result.detected_network,
                  result.receiver_mask, result.orchard_state, result.sapling_state, result.transparent_state,
                  result.unsupported_mask, result.search_limit, result.orchard_keys]
    let status = result.status, count = result.address_len
    guard status == 0 else { return .failure(VaultNativeStatusTable.addressVerificationFailure(status)) }
    if result.receiver_mask == VAULT_ADDRESS_RECEIVER_PQ_HYBRID_IRONWOOD {
      guard (1...2).contains(result.active_network),
            (result.detected_network == 1 && count == VAULT_MAINNET_HYBRID_ADDRESS_BYTES) ||
            (result.detected_network == 2 && count == VAULT_TESTNET_HYBRID_ADDRESS_BYTES) else { return .failure(.storage) }
    } else if !(1...512).contains(count) { return .failure(.storage) }
    return withUnsafeBytes(of: &result.original_address) { bytes in
      guard (1...bytes.count).contains(Int(count)) else { return .failure(.storage) }
      return .success(IOSAddressVerificationResult(values, UnsafeBufferPointer(rebasing: bytes.bindMemory(to: UInt8.self).prefix(Int(count)))))
    }
  }
  func presentation(handle: String) -> [String: Any]? {
    guard let verdictName = VaultNativeStatusTable.addressVerdictLabels[verdict],
          let kind = VaultNativeStatusTable.addressKindLabels[addressKind],
          let active = VaultNativeStatusTable.addressNetworkLabels[activeNetwork],
          let detected = VaultNativeStatusTable.addressNetworkLabels[detectedNetwork],
          let orchard = VaultNativeStatusTable.addressComponentStateLabels[orchardState],
          let sapling = VaultNativeStatusTable.addressComponentStateLabels[saplingState],
          let transparent = VaultNativeStatusTable.addressComponentStateLabels[transparentState],
          let keys = VaultNativeStatusTable.addressOrchardKeysLabels[orchardKeys] else { return nil }
    return address.withBytes { bytes in
      ["handle": handle, "accountIndex": 0, "verdict": verdictName,
       "addressKind": kind, "activeNetwork": active, "detectedNetwork": detected,
       "receiverMask": Int(receiverMask), "orchardState": orchard, "orchardKeys": keys,
       "saplingState": sapling, "transparentState": transparent,
       "unsupportedMask": Int(unsupportedMask),
       "searchLimit": Int(searchLimit),
       "address": String(decoding: bytes, as: UTF8.self)]
    }
  }
  func close() { address.close() }
  deinit { close() }
}
