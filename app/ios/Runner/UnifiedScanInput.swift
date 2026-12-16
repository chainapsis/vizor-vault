import CoreFoundation
import Foundation

struct IOSUnifiedScanCommand: Equatable {
  enum Selection: String { case request, address }
  enum Purpose: String { case any, address }

  static let methods: Set<String> = [
    "startUnifiedScan",
    "adoptUnifiedScan",
    "acknowledgeUnifiedScanSelection",
    "cancelUnifiedScan",
    "acknowledgeUnifiedScanCancelledHidden",
  ]

  let method: String
  let id: String
  let handle: String?
  let generation: Int64?
  let selection: Selection?
  let selectedHandle: String?
  let purpose: Purpose?

  static func parse(method: String, arguments: Any?) -> IOSUnifiedScanCommand? {
    guard methods.contains(method), let source = arguments as? [String: Any],
          let id = identity(source["id"])
    else { return nil }
    if method == "startUnifiedScan" {
      guard Set(source.keys) == ["version", "id", "purpose"],
            strictInteger(source["version"]) == 2,
            let raw = source["purpose"] as? String,
            let purpose = Purpose(rawValue: raw) else { return nil }
      return IOSUnifiedScanCommand(
        method: method, id: id, handle: nil, generation: nil,
        selection: nil, selectedHandle: nil, purpose: purpose)
    }
    guard strictInteger(source["version"]) == 1 else { return nil }
    let selectionMethod = method == "acknowledgeUnifiedScanSelection"
    var expected: Set<String> = ["version", "id", "handle", "generation"]
    if selectionMethod { expected.formUnion(["selection", "selectedHandle"]) }
    guard Set(source.keys) == expected,
          let handle = identity(source["handle"]),
          let generation = strictInteger(source["generation"]), generation > 0
    else { return nil }
    if !selectionMethod {
      return IOSUnifiedScanCommand(
        method: method, id: id, handle: handle, generation: generation,
        selection: nil, selectedHandle: nil, purpose: nil)
    }
    guard let raw = source["selection"] as? String,
          let selection = Selection(rawValue: raw),
          let selected = identity(source["selectedHandle"]), selected != handle
    else { return nil }
    return IOSUnifiedScanCommand(
      method: method, id: id, handle: handle, generation: generation,
      selection: selection, selectedHandle: selected, purpose: nil)
  }

  static func identity(_ value: Any?) -> String? {
    guard let value = value as? String, IOSQrFrameValidator.isValidHandle(value),
          value.contains(where: { $0 != "0" }) else { return nil }
    return value
  }

  private static func strictInteger(_ value: Any?) -> Int64? {
    guard let number = value as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(),
          !CFNumberIsFloatType(number) else { return nil }
    return number.int64Value
  }
}

final class IOSUnifiedFrozenFrame {
  private let lock = NSLock()
  private var bytes: [UInt8]

  init(_ bytes: [UInt8]) { self.bytes = bytes }

  func withBytes<T>(_ body: (UnsafeBufferPointer<UInt8>) -> T) -> T? {
    lock.lock()
    defer { lock.unlock() }
    guard !bytes.isEmpty else { return nil }
    return bytes.withUnsafeBufferPointer(body)
  }

  func copy() -> [UInt8]? { withBytes(Array.init) }

  func close() {
    lock.lock()
    bytes.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    bytes.removeAll(keepingCapacity: false)
    lock.unlock()
  }

  deinit { close() }
}
