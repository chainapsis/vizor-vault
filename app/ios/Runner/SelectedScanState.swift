import CoreFoundation
import Foundation

/// Native progress counts retained for the selected request mailbox relay.
struct IOSSelectedScanProgress: Equatable {
  let unique: UInt32
  let expected: UInt32
}

/// Local selected-request observation only. No capture, hidden or custody proof.
struct IOSSelectedScanCommand {
  enum Method: String { case read = "readSelectedScanState", consume = "consumeSelectedScanState" }
  let method: Method
  let id: String
  let handle: String
  let revision: Int64?

  static func parse(method: String, arguments: Any?) -> IOSSelectedScanCommand? {
    guard let method = Method(rawValue: method), let map = arguments as? [String: Any],
          integer(map["version"]) == 1,
          let id = IOSUnifiedScanCommand.identity(map["id"]),
          let handle = IOSUnifiedScanCommand.identity(map["handle"]) else { return nil }
    let keys: Set<String> = method == .read ? ["version", "id", "handle"] : ["version", "id", "handle", "revision"]
    guard Set(map.keys) == keys else { return nil }
    let revision = method == .consume ? integer(map["revision"]) : nil
    guard method != .consume || revision.map({ $0 > 0 }) == true else { return nil }
    return Self(method: method, id: id, handle: handle, revision: revision)
  }

  static func integer(_ value: Any?) -> Int64? {
    guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
          !CFNumberIsFloatType(n) else { return nil }
    return n.int64Value
  }
}
