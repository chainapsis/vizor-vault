import Foundation

/// A versioned reveal identity; this does not authorize a key read.
struct IOSAccountReveal {
  static func parse(_ arguments: Any?) -> String? {
    guard let source = arguments as? [String: Any], Set(source.keys) == ["version", "id"],
          let version = source["version"] as? NSNumber,
          CFGetTypeID(version) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: version.objCType)),
          version.int64Value == 1, let id = source["id"] as? String,
          id.utf8.count == 64, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
    else { return nil }
    return id
  }

  static func intentBytes(_ id: String) -> [UInt8]? {
    guard id.utf8.count == 64,
          id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
    var result = [UInt8]()
    result.reserveCapacity(32)
    var index = id.startIndex
    while index < id.endIndex {
      let end = id.index(index, offsetBy: 2)
      guard let byte = UInt8(id[index..<end], radix: 16) else { return nil }
      result.append(byte)
      index = end
    }
    guard result.count == 32, result.contains(where: { $0 != 0 }) else { return nil }
    return result
  }
}

/// Retains a cancelled reveal until its exact-id hidden-frame acknowledgement
/// and native cleanup have both completed. Different ids cannot join cleanup.
final class IOSAccountCleanup {
  private var id: String?
  private var outcome: Result<Void, IOSVaultFailure>?
  private var waiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  var isBusy: Bool { id != nil }

  func reserve(_ id: String) {
    precondition(self.id == nil)
    self.id = id
  }
  @discardableResult
  func join(_ id: String, completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) -> Bool {
    guard self.id == id else { return false }
    if let outcome {
      self.id = nil
      self.outcome = nil
      completion(outcome)
    } else { waiters.append(completion) }
    return true
  }
  func finish(_ id: String, _ outcome: Result<Void, IOSVaultFailure>) {
    guard self.id == id, self.outcome == nil else { return }
    if waiters.isEmpty { self.outcome = outcome; return }
    let callbacks = waiters
    self.id = nil
    waiters.removeAll()
    callbacks.forEach { $0(outcome) }
  }
}
