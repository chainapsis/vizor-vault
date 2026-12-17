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
    switch status {
    case 0, 1: return nil
    case 9: return .storage
    default: return .native
    }
  }

  static func classify(_ bytes: UnsafeBufferPointer<UInt8>) -> IOSAddressClassification? {
    var native = vault_address_classify_candidate(bytes.baseAddress, bytes.count)
    defer { withUnsafeMutableBytes(of: &native) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    guard let result = accept(status: native.status, category: native.category,
                              detectedNetwork: native.detected_network, addressKind: native.address_kind,
                              receiverMask: native.receiver_mask),
          result.accepts(candidateLength: bytes.count) else { return nil }
    return result
  }

  static func accept(status: UInt32, category: UInt32, detectedNetwork: UInt32,
                     addressKind: UInt32, receiverMask: UInt32) -> IOSAddressClassification? {
    if status != 0 {
      guard [UInt32(1), 7, 9, 13].contains(status), category == 0,
            detectedNetwork == 0, addressKind == 0, receiverMask == 0 else { return nil }
      return IOSAddressClassification(status: status, category: 0, detectedNetwork: 0,
                                      addressKind: 0, receiverMask: 0)
    }
    guard (1...4).contains(category) else { return nil }
    if category >= 3 {
      guard detectedNetwork == 0, addressKind == 0, receiverMask == 0 else { return nil }
    } else {
      guard (1...3).contains(detectedNetwork), legalAddressKindMask(addressKind, receiverMask),
            category != 2 || addressKind == 1 else { return nil }
    }
    return IOSAddressClassification(status: status, category: category,
                                    detectedNetwork: detectedNetwork, addressKind: addressKind,
                                    receiverMask: receiverMask)
  }

  func accepts(candidateLength: Int) -> Bool {
    if status != 0 { return true }
    guard (1...4096).contains(candidateLength) else { return false }
    return category == 1 ? candidateLength <= 512 : category != 2 || candidateLength > 512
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
    return withUnsafeBytes(of: &result.original_address) { bytes in
      guard status == 0 else {
        guard [UInt32(1), 2, 4, 5, 7, 9, 14, 15].contains(status),
              values.allSatisfy({ $0 == 0 }), count == 0,
              bytes.allSatisfy({ $0 == 0 }) else { return .failure(.storage) }
        if status == 9 { return .failure(.storage) }
        if [UInt32(7), 14, 15].contains(status) { return .failure(.unavailable) }
        return .failure(status == 5 ? .expired : (status == 4 ? .busy : .native))
      }
      guard validateVerification(values, expectedNetwork: expectedNetwork), (1...512).contains(count),
            Int(count) == expected.count,
            expected.allSatisfy({ (0x21...0x7e).contains($0) }),
            bytes.prefix(expected.count).elementsEqual(expected),
            bytes.dropFirst(expected.count).allSatisfy({ $0 == 0 }) else { return .failure(.storage) }
      return .success(IOSAddressVerificationResult(values, expected))
    }
  }
  func copy() -> IOSAddressVerificationResult? {
    let values = [verdict, addressKind, activeNetwork, detectedNetwork, receiverMask,
                  orchardState, saplingState, transparentState, unsupportedMask, searchLimit]
    return address.withBytes { IOSAddressVerificationResult(values, $0) }
  }
  func presentation(handle: String) -> [String: Any]? {
    let verdicts = [1: "ownedReceive", 2: "ownedChange", 3: "ownedMixed", 4: "foreign",
                    5: "inconclusive", 6: "partial", 7: "mixedMismatch", 8: "unsupported",
                    9: "wrongNetwork", 10: "unavailableNetwork"]
    let kinds = [1: "UA", 2: "P2PKH", 3: "P2SH", 4: "TEX", 5: "Sapling", 6: "Sprout"]
    let networks = [1: "mainnet", 2: "testnet", 3: "regtest"]
    let states = [0: "absent", 1: "ownedReceive", 2: "ownedChange", 3: "foreign",
                  4: "notFoundInWindow", 5: "notChecked"]
    guard let verdictName = verdicts[Int(verdict)], let kind = kinds[Int(addressKind)],
          let active = networks[Int(activeNetwork)], let detected = networks[Int(detectedNetwork)],
          let orchard = states[Int(orchardState)], let sapling = states[Int(saplingState)],
          let transparent = states[Int(transparentState)] else { return nil }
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

private func legalAddressKindMask(_ kind: UInt32, _ mask: UInt32) -> Bool {
  switch kind {
  case 1: return (1...0x1f).contains(mask) && mask & 0x0a != 0x0a
  case 2, 4: return mask == 2
  case 3: return mask == 8
  case 5: return mask == 4
  case 6: return mask == 16
  default: return false
  }
}

private func validateVerification(_ values: [UInt32], expectedNetwork: UInt32) -> Bool {
  guard values.count == 10 else { return false }
  let verdict = values[0], kind = values[1], active = values[2], detected = values[3]
  let receivers = values[4], orchard = values[5], sapling = values[6], transparent = values[7]
  let unsupported = values[8], limit = values[9]
  // Only verification can identify the selected account's prepared PQ receiver.
  if receivers == 0x20 {
    return kind == 1 && (1...2).contains(active) && active == expectedNetwork &&
      detected == active && verdict == 1 && orchard == 0 && sapling == 0 &&
      transparent == 1 && unsupported == 0 && limit == 0
  }
  guard (1...10).contains(verdict), (1...6).contains(kind), (1...2).contains(active),
        (1...3).contains(detected), active == expectedNetwork, (1...0x1f).contains(receivers),
        unsupported == receivers & 0x18, orchard <= 5, sapling <= 5, transparent <= 5,
        legalAddressKindMask(kind, receivers) else { return false }
  let hasO = receivers & 1 != 0, hasS = receivers & 4 != 0, hasT = receivers & 2 != 0
  guard hasO != (orchard == 0), orchard != 4, hasS != (sapling == 0), sapling != 4,
        hasT != (transparent == 0), transparent != 3 else { return false }
  if detected == 3 || detected != active {
    return verdict == (detected == 3 ? 10 : 9) && orchard == (hasO ? 5 : 0) &&
      sapling == (hasS ? 5 : 0) && transparent == (hasT ? 5 : 0) && limit == 0
  }
  guard (!hasO || (1...3).contains(orchard)), (!hasS || (1...3).contains(sapling)),
        (!hasT || [UInt32(1), 2, 4].contains(transparent)),
        hasT ? limit == 256 : limit == 0 else { return false }
  let states = [hasO ? orchard : nil, hasS ? sapling : nil, hasT ? transparent : nil].compactMap { $0 }
  let reduced: UInt32
  if unsupported == 0 && states.allSatisfy({ $0 == 1 || $0 == 2 }) {
    reduced = states.allSatisfy({ $0 == 1 }) ? 1 : (states.allSatisfy({ $0 == 2 }) ? 2 : 3)
  } else if hasO && orchard == 3 || hasS && sapling == 3 {
    reduced = receivers == 1 || receivers == 4 ? 4 : 7
  }
  else if unsupported != 0 && states.contains(where: { $0 == 1 || $0 == 2 }) { reduced = 6 }
  else if !hasO && !hasS && !hasT { reduced = 8 }
  else { reduced = 5 }
  return verdict == reduced
}
