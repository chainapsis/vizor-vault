import CoreFoundation
import Foundation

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

/// Main-thread retained mailbox. Hints may be lost; snapshots and exact-revision
/// consumption are authoritative until the selected operation's real retirement.
final class IOSSelectedScanMailbox {
  struct Progress: Equatable {
    let unique: UInt32
    let expected: UInt32
    func valid(signingRound: Bool) -> Bool {
      (1...(signingRound ? UInt32(IOSSigningRoundLimits.requestUniqueFragments) : 256)).contains(unique) &&
        (1...(signingRound ? UInt32(IOSSigningRoundLimits.requestSourceParts) : 128)).contains(expected)
    }
    var wire: [String: Any] { ["uniqueFragments": unique, "expectedFragments": expected] }
  }
  enum Phase: String { case scanning, scanReady, error, revoked }
  let id: String
  let handle: String
  let generation: Int64
  private let signingRound: Bool
  private(set) var revision: Int64 = 1
  private(set) var consumed = false
  private(set) var phase: Phase = .scanning
  private(set) var contractFault = false
  private var progress: Progress
  private var code: String?
  private var nativeStatus: UInt32?
  private var retired = false
  private let changed: ([String: Any]) -> Void
  var currentProgress: Progress { progress }
  var isRetired: Bool { retired }

  init?(id: String, handle: String, generation: Int64, signingRound: Bool,
        progress: Progress,
        changed: @escaping ([String: Any]) -> Void) {
    guard IOSUnifiedScanCommand.identity(id) != nil,
          IOSUnifiedScanCommand.identity(handle) != nil, generation > 0,
          progress.valid(signingRound: signingRound) else { return nil }
    self.id = id; self.handle = handle; self.generation = generation
    self.signingRound = signingRound
    self.progress = progress; self.changed = changed
  }

  @discardableResult
  func publishProgress(_ value: Progress) -> Bool {
    precondition(Thread.isMainThread)
    guard !retired, phase == .scanning, value.valid(signingRound: signingRound), value.unique >= progress.unique,
          value.expected == progress.expected else { return false }
    if value == progress { return true }
    guard advance() else { return false }
    progress = value; notify(); return true
  }

  /// The caller must possess the exact capture-closed/app-drained record.
  @discardableResult
  func publishReady(_ value: Progress, captureClosed: () -> Bool) -> Bool {
    precondition(Thread.isMainThread)
    guard !retired, value.valid(signingRound: signingRound) else { return false }
    if phase == .scanReady { return progress == value }
    guard phase == .scanning else { return false }
    guard captureClosed() else { return false }
    guard value.unique >= progress.unique,
          value.expected == progress.expected, advance() else { return false }
    progress = value; phase = .scanReady; notify(); return true
  }

  @discardableResult
  func publishFailure(code value: String, revoked: Bool = false, nativeStatus: UInt32? = nil) -> Bool {
    precondition(Thread.isMainThread)
    guard !retired, !value.isEmpty, value.utf8.count <= 96,
          value.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }) else { return false }
    if let nativeStatus {
      guard !revoked, value == "native", VaultNativeStatusTable.unifiedRefusalStatuses.contains(nativeStatus) else {
        contractFault = true
        return false
      }
    }
    let next: Phase = revoked ? .revoked : .error
    if phase == .error || phase == .revoked {
      if phase == next && code == value && self.nativeStatus == nativeStatus { return true }
      contractFault = true; return false
    }
    if phase == .scanReady && consumed {
      contractFault = true
      return false
    }
    guard phase == .scanning || (phase == .scanReady && !consumed), advance() else { return false }
    phase = next; code = value; self.nativeStatus = nativeStatus; notify(); return true
  }

  func read(_ command: IOSSelectedScanCommand) -> [String: Any]? {
    precondition(Thread.isMainThread)
    guard command.method == .read, matches(command) else { return nil }
    if retired { return envelope(status: "retired") }
    var reply = envelope(status: "snapshot")
    reply["revision"] = revision; reply["phase"] = phase.rawValue; reply["consumed"] = consumed
    if phase == .error || phase == .revoked {
      if let nativeStatus { reply["nativeStatus"] = nativeStatus }
      else { reply["code"] = code! }
    }
    else {
      reply["progress"] = progress.wire
    }
    return reply
  }

  func consume(_ command: IOSSelectedScanCommand) -> [String: Any]? {
    precondition(Thread.isMainThread)
    guard command.method == .consume, matches(command), let expected = command.revision else { return nil }
    let same = !retired && expected == revision
    if same { consumed = true }
    var reply = envelope(status: same ? "consumed" : "changed"); reply["revision"] = expected
    return reply
  }

  /// Called only by the selected operation's terminal cleanup, not consume or
  /// camera closure. Native keeps the identity-only retired receipt separately.
  func retire() { precondition(Thread.isMainThread); retired = true }

  private func matches(_ command: IOSSelectedScanCommand) -> Bool { command.id == id && command.handle == handle }
  private func envelope(status: String) -> [String: Any] { ["version": 1, "id": id, "handle": handle, "status": status] }
  private func advance() -> Bool {
    guard revision < Int64.max else { contractFault = true; return false }
    revision += 1; consumed = false; return true
  }

  private func notify() { changed(["version": 1, "id": id, "handle": handle, "revision": revision]) }
}
