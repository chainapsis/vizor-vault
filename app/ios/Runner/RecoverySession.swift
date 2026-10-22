import Darwin
import Foundation

struct IOSRecoveryLaunch {
  let mode: IOSRecoverySession.Mode
  var isCreation: Bool { mode != .restore }

  static func parse(_ arguments: Any?) -> Self? {
    guard let source = arguments as? [String: Any], Set(source.keys) == ["version", "mode", "profile"],
          let version = source["version"] as? NSNumber,
          CFGetTypeID(version) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: version.objCType)),
          version.int64Value == 1,
          source["profile"] as? String == "ios-keychain-device-passcode" else { return nil }
    switch source["mode"] as? String {
    case "create": return Self(mode: .create)
    case "createDice": return Self(mode: .createDice)
    case "restore": return Self(mode: .restore)
    default: return nil
    }
  }

  static func completed(_ result: Result<Void, IOSVaultFailure>) -> [String: Any]? {
    switch result {
    case .success: return ["version": 1, "status": "completed"]
    case .failure(.cancelled): return ["version": 1, "status": "cancelled"]
    default: return nil
    }
  }
}

protocol IOSRecoveryNative {
  func dictionary() -> VaultNativeFinishResult
  func create() -> VaultNativeLeaseResult
  func createDice() -> VaultNativeLeaseResult
  func diceBaseWords(_ token: VaultNativeToken) -> VaultNativeFinishResult
  func diceAppend(_ token: VaultNativeToken, face: UInt32) -> VaultDiceMutationResult
  func diceUndo(_ token: VaultNativeToken) -> VaultDiceMutationResult
  func diceFinish(_ token: VaultNativeToken) -> UInt32
  func restore(_ bytes: UnsafeRawBufferPointer) -> VaultNativeLeaseResult
  func words(_ token: VaultNativeToken) -> VaultNativeFinishResult
  func challenge(_ token: VaultNativeToken) -> VaultNativeFinishResult
  func abort(_ token: VaultNativeToken) -> UInt32
  func reset() -> Bool
}

struct IOSDirectRecoveryNative: IOSRecoveryNative {
  private let resetIfOwned: () -> Bool
  init(resetIfOwned: @escaping () -> Bool = { false }) { self.resetIfOwned = resetIfOwned }
  func dictionary() -> VaultNativeFinishResult { vault_custody_dictionary() }
  func create() -> VaultNativeLeaseResult { vault_custody_create() }
  func createDice() -> VaultNativeLeaseResult { vault_custody_create_dice() }
  func diceBaseWords(_ token: VaultNativeToken) -> VaultNativeFinishResult {
    vault_custody_dice_base_words(token)
  }
  func diceAppend(_ token: VaultNativeToken, face: UInt32) -> VaultDiceMutationResult {
    vault_custody_dice_append(token, face)
  }
  func diceUndo(_ token: VaultNativeToken) -> VaultDiceMutationResult {
    vault_custody_dice_undo(token)
  }
  func diceFinish(_ token: VaultNativeToken) -> UInt32 { vault_custody_dice_finish(token) }
  func restore(_ bytes: UnsafeRawBufferPointer) -> VaultNativeLeaseResult {
    vault_custody_restore(bytes.baseAddress?.assumingMemoryBound(to: UInt8.self), bytes.count)
  }
  func words(_ token: VaultNativeToken) -> VaultNativeFinishResult { vault_custody_words(token) }
  func challenge(_ token: VaultNativeToken) -> VaultNativeFinishResult { vault_custody_challenge(token) }
  func abort(_ token: VaultNativeToken) -> UInt32 { vault_custody_abort(token) }
  func reset() -> Bool { resetIfOwned() }
}

private final class IOSRecoveryBytes {
  let pointer: UnsafeMutablePointer<UInt8>
  let count: Int

  init(_ count: Int) {
    self.count = count
    pointer = .allocate(capacity: count)
    pointer.initialize(repeating: 0, count: count)
  }

  deinit { erase(); pointer.deallocate() }
  func erase() { _ = memset_s(pointer, count, 0, count) }
  subscript(_ index: Int) -> UInt8 {
    get { precondition((0..<count).contains(index)); return pointer[index] }
    set { precondition((0..<count).contains(index)); pointer[index] = newValue }
  }
  func index(at position: Int) -> Int { Int(self[position * 2]) * 256 + Int(self[position * 2 + 1]) }
  func setIndex(_ value: Int, at position: Int) {
    self[position * 2] = UInt8(value >> 8)
    self[position * 2 + 1] = UInt8(value & 255)
  }
  func borrow<T>(_ body: (UnsafeRawBufferPointer) throws -> T) rethrows -> T {
    try body(UnsafeRawBufferPointer(start: pointer, count: count))
  }
}

/// Owns native-only bounded secret indices and input. The painter resolves one
/// public dictionary entry at a time; there is no complete-phrase getter.
final class IOSRecoverySession {
  enum Mode { case create, createDice, restore }
  enum Phase { case diceBase, diceEntry, entering, revealing, confirming, readyToProtect, committing, closed }
  enum DiceFinish { case ready, tooFew, biased }

  static let minimumDiceRolls = 50
  static let maximumDiceRolls = 256
  static let recoveryLifetime: TimeInterval = 300
  static let diceRecoveryLifetime: TimeInterval = 900

  let dictionary: [String]
  private(set) var deadline: TimeInterval
  private(set) var phase: Phase
  private(set) var selectedCount = 0
  private(set) var answerCount = 0
  private(set) var prefixLength = 0
  private(set) var editingPosition: Int?
  private(set) var lastEditedPosition: Int?
  private(set) var diceCount = 0
  private(set) var diceRestartRequired = false

  private let native: IOSRecoveryNative
  private let now: () -> TimeInterval
  private let cleanupFailure: () -> Void
  private let indices = IOSRecoveryBytes(48)
  private let answers = IOSRecoveryBytes(6)
  private let prefix = IOSRecoveryBytes(8)
  private let positions = IOSRecoveryBytes(3)
  private var hasChallenge = false
  private var token: VaultNativeToken?
  private var terminalFailure: IOSVaultFailure?

  init(mode: Mode, native: IOSRecoveryNative = IOSDirectRecoveryNative(),
       now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       cleanupFailure: @escaping () -> Void = {}) throws {
    self.native = native
    self.now = now
    self.cleanupFailure = cleanupFailure
    deadline = now() + (mode == .createDice ? Self.diceRecoveryLifetime : Self.recoveryLifetime)
    switch mode {
    case .create: phase = .revealing
    case .createDice: phase = .diceBase
    case .restore: phase = .entering
    }
    dictionary = try Self.withResult(native.dictionary(), maximum: 20 * 1024) { bytes in
      guard let text = String(bytes: bytes, encoding: .ascii), text.last == "\n" else { throw IOSVaultFailure.native }
      let words = text.dropLast().split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
      guard words.count == 2048, Set(words).count == 2048, words == words.sorted(),
            words.allSatisfy({ (1...8).contains($0.utf8.count) && $0.utf8.allSatisfy { (97...122).contains($0) } })
      else { throw IOSVaultFailure.native }
      return words
    }
    if mode == .create || mode == .createDice {
      do {
        try takeDraft(mode == .create ? native.create() : native.createDice())
        if mode == .create { try readWords() } else { try readDiceBase() }
      }
      catch { let cleanup = close(); throw cleanup.failure ?? error }
    }
  }

  deinit { _ = close() }

  func requireLive() throws {
    guard phase != .closed else { throw IOSVaultFailure.cancelled }
    if now() >= deadline { throw close().failure ?? IOSVaultFailure.expired }
  }

  func remainingSeconds() -> Int {
    max(0, Int(ceil(deadline - now())))
  }

  func replacePrefix(_ value: String) throws {
    try requireInput()
    let bytes = Array(value.utf8)
    guard bytes.count <= prefix.count, bytes.allSatisfy({ (97...122).contains($0) }) else {
      throw IOSVaultFailure.corrupt
    }
    let unchanged = bytes.count == prefixLength && bytes.indices.allSatisfy { prefix[$0] == bytes[$0] }
    if unchanged { return }
    guard canEnter || bytes.isEmpty else { throw IOSVaultFailure.corrupt }
    prefix.erase(); prefixLength = 0
    for byte in bytes { prefix[prefixLength] = byte; prefixLength += 1 }
    refreshRestoreInactivity()
  }

  func finishDiceBasePreview() throws {
    try requireLive()
    guard phase == .diceBase, selectedCount == 24 else { throw IOSVaultFailure.cancelled }
    indices.erase()
    selectedCount = 0
    phase = .diceEntry
  }

  @discardableResult
  func appendDice(_ face: UInt32) throws -> Bool {
    try requireDiceEntry()
    guard !diceRestartRequired else { return false }
    guard (1...6).contains(face), let token else { throw IOSVaultFailure.corrupt }
    guard let updated = try diceMutation(native.diceAppend(token, face: face)) else { return false }
    guard updated == diceCount + 1, (1...Self.maximumDiceRolls).contains(updated) else {
      throw IOSVaultFailure.native
    }
    diceCount = updated
    return true
  }

  @discardableResult
  func undoDice() throws -> Bool {
    try requireDiceEntry()
    guard !diceRestartRequired else { return false }
    guard let token, let updated = try diceMutation(native.diceUndo(token)),
          updated == max(0, diceCount - 1) else { throw IOSVaultFailure.native }
    diceCount = updated
    return true
  }

  func finishDice() throws -> DiceFinish {
    try requireDiceEntry()
    guard let token else { throw IOSVaultFailure.native }
    switch native.diceFinish(token) {
    case 0:
      try readWords()
      diceCount = 0
      phase = .revealing
      return .ready
    case 17: return .tooFew
    case 18:
      if diceCount == Self.maximumDiceRolls { diceRestartRequired = true }
      return .biased
    case 5:
      _ = close()
      throw IOSVaultFailure.expired
    case 13: throw IOSVaultFailure.resourceLimit
    default: throw IOSVaultFailure.native
    }
  }

  func type(_ letter: UInt8) throws {
    try requireInput()
    guard canEnter, (97...122).contains(letter), prefixLength < prefix.count else { return }
    prefix[prefixLength] = letter
    prefixLength += 1
    refreshRestoreInactivity()
  }

  func eraseLast() throws {
    try requireInput()
    var changed = false
    if prefixLength > 0 {
      prefixLength -= 1; prefix[prefixLength] = 0
      changed = true
    } else if phase == .entering, editingPosition != nil {
      return
    } else if phase == .entering, selectedCount > 0 {
      selectedCount -= 1; indices.setIndex(0, at: selectedCount); lastEditedPosition = nil
      changed = true
    } else if phase == .confirming, answerCount > 0 {
      answerCount -= 1; answers.setIndex(0, at: answerCount)
      changed = true
    }
    if changed { refreshRestoreInactivity() }
  }

  func candidates() throws -> [Int] {
    try requireInput()
    guard canEnter, prefixLength > 0 else { return [] }
    var result: [Int] = []
    for index in dictionary.indices {
      let word = dictionary[index].utf8
      if word.count >= prefixLength,
         zip(word, 0..<prefixLength).allSatisfy({ $0.0 == prefix[$0.1] }) {
        result.append(index)
        if result.count == 6 { break }
      }
    }
    return result
  }

  func select(_ index: Int) throws {
    try requireInput()
    guard try candidates().contains(index) else { throw IOSVaultFailure.corrupt }
    if phase == .entering {
      if let position = editingPosition {
        indices.setIndex(index, at: position)
        editingPosition = nil
        lastEditedPosition = position
      } else {
        guard selectedCount < 24 else { throw IOSVaultFailure.corrupt }
        indices.setIndex(index, at: selectedCount); selectedCount += 1
        lastEditedPosition = nil
      }
    } else {
      guard answerCount < 3 else { throw IOSVaultFailure.corrupt }
      answers.setIndex(index, at: answerCount); answerCount += 1
    }
    erasePrefix()
    refreshRestoreInactivity()
  }

  func wordIndex(at position: Int) throws -> Int? {
    try requireLive()
    guard (phase == .diceBase || phase == .entering || phase == .revealing),
          (0..<selectedCount).contains(position) else { return nil }
    return indices.index(at: position)
  }

  var readyForConfirmation: Bool {
    phase == .entering && selectedCount == 24 &&
      editingPosition == nil && prefixLength == 0
  }

  func inputPosition() throws -> Int? {
    try requireLive()
    if phase == .entering { return editingPosition ?? (selectedCount < 24 ? selectedCount : nil) }
    guard phase == .confirming, answerCount < 3, hasChallenge else { return nil }
    return Int(positions[answerCount])
  }

  func prefixText() throws -> String {
    try requireInput()
    return String(bytes: UnsafeBufferPointer(start: prefix.pointer, count: prefixLength), encoding: .ascii) ?? ""
  }

  func beginEditing(at position: Int) throws {
    try requireLive()
    guard phase == .entering else { throw IOSVaultFailure.cancelled }
    guard token == nil, (0..<selectedCount).contains(position) else {
      throw IOSVaultFailure.corrupt
    }
    editingPosition = position
    lastEditedPosition = nil
    answers.erase(); positions.erase(); answerCount = 0; hasChallenge = false
    erasePrefix()
    refreshRestoreInactivity()
  }

  func keepCurrentWord() throws {
    try requireLive()
    guard phase == .entering, editingPosition != nil else { throw IOSVaultFailure.cancelled }
    erasePrefix()
    editingPosition = nil
    lastEditedPosition = nil
    refreshRestoreInactivity()
  }

  func drawPrefix(_ draw: (UnsafeBufferPointer<UInt8>) -> Void) throws {
    try requireInput()
    draw(UnsafeBufferPointer(start: prefix.pointer, count: prefixLength))
  }

  func beginConfirmation() throws {
    try requireLive()
    if phase == .entering {
      guard readyForConfirmation else { throw IOSVaultFailure.corrupt }
      // Invalid checksum leaves no draft; the input remains editable.
      try indices.borrow { try takeDraft(native.restore($0)) }
      deadline = now() + Self.recoveryLifetime
      indices.erase(); answers.erase(); erasePrefix()
      selectedCount = 0; answerCount = 0
      editingPosition = nil; lastEditedPosition = nil
      phase = .readyToProtect
      return
    } else if phase != .revealing { throw IOSVaultFailure.cancelled }
    guard let token else { throw IOSVaultFailure.native }
    do {
      if !hasChallenge {
        try Self.withResult(native.challenge(token), exact: 3) { bytes in
          guard bytes.allSatisfy({ $0 < 24 }), Set(bytes).count == 3 else { throw IOSVaultFailure.native }
          positions.pointer.update(from: bytes.baseAddress!, count: 3)
        }
        hasChallenge = true
      }
      try requireLive()
      indices.erase(); answers.erase(); erasePrefix()
      selectedCount = 0; answerCount = 0
      editingPosition = nil; lastEditedPosition = nil
      phase = .confirming
    } catch { let cleanup = close(); throw cleanup.failure ?? error }
  }

  func confirmationPosition() throws -> Int? {
    try requireLive()
    guard phase == .confirming, answerCount < 3, hasChallenge else { return nil }
    return Int(positions[answerCount])
  }

  func showWordsAgain() throws {
    try requireLive()
    guard phase == .confirming else { throw IOSVaultFailure.cancelled }
    do { try readWords() }
    catch { let cleanup = close(); throw cleanup.failure ?? error }
    answers.erase(); answerCount = 0; erasePrefix(); phase = .revealing
  }

  /// Acceptance synchronously copies the answers inside the native coordinator.
  /// Rejected admission cannot cancel a different signing/export operation.
  func commit(confirmed: (VaultNativeToken, UnsafeRawBufferPointer) -> Bool,
              restored: (VaultNativeToken) -> Bool) throws -> Bool {
    try requireLive()
    let isRestore = phase == .readyToProtect
    guard (isRestore || (phase == .confirming && answerCount == 3)), let token else {
      throw IOSVaultFailure.corrupt
    }
    phase = .committing
    let accepted = isRestore ? restored(token) : answers.borrow { confirmed(token, $0) }
    if accepted { self.token = nil; eraseBuffers() }
    else if let failure = close().failure { throw failure }
    return accepted
  }

  @discardableResult
  func close() -> Result<Void, IOSVaultFailure> {
    guard phase != .closed else { return terminalFailure.map { .failure($0) } ?? .success(()) }
    phase = .closed
    let owned = token
    token = nil
    var released = true
    if let owned {
      let status = native.abort(owned)
      released = status == 0 || status == 5 || native.reset()
    }
    eraseBuffers()
    if !released { return .failure(failCleanup()) }
    return .success(())
  }

  private var canEnter: Bool {
    phase == .entering ? editingPosition != nil || selectedCount < 24 : answerCount < 3
  }
  private func requireDiceEntry() throws {
    try requireLive()
    guard phase == .diceEntry else { throw IOSVaultFailure.cancelled }
  }
  private func requireInput() throws {
    try requireLive()
    guard phase == .entering || phase == .confirming else { throw IOSVaultFailure.cancelled }
  }
  private func refreshRestoreInactivity() {
    if phase == .entering { deadline = now() + Self.recoveryLifetime }
  }
  private func erasePrefix() { prefix.erase(); prefixLength = 0 }
  private func eraseBuffers() {
    indices.erase(); answers.erase(); prefix.erase(); positions.erase()
    selectedCount = 0; answerCount = 0; prefixLength = 0
    diceCount = 0; diceRestartRequired = false
    editingPosition = nil; lastEditedPosition = nil
    hasChallenge = false
  }
  private func takeDraft(_ result: VaultNativeLeaseResult) throws {
    guard result.status == 0 else {
      // Every failed begin leaves this caller without a draft. In particular,
      // Pending belongs to another owner and must never trigger global reset.
      switch result.status {
      case 1: throw IOSVaultFailure.corrupt
      case 4: throw IOSVaultFailure.busy
      case 5: throw IOSVaultFailure.expired
      case 7: throw IOSVaultFailure.unavailable
      default: throw IOSVaultFailure.native
      }
    }
    var lease = result.lease
    guard withUnsafeBytes(of: &lease, { $0.contains { $0 != 0 } }) else {
      if !native.reset() { throw failCleanup() }
      throw IOSVaultFailure.native
    }
    token = lease
    try requireLive()
  }
  private func failCleanup() -> IOSVaultFailure {
    let firstFailure = terminalFailure == nil
    terminalFailure = .storage
    phase = .closed
    token = nil
    eraseBuffers()
    if firstFailure { cleanupFailure() }
    return .storage
  }
  private func readWords() throws {
    guard let token else { throw IOSVaultFailure.native }
    try Self.withResult(native.words(token), exact: 48) { bytes in
      guard (0..<24).allSatisfy({ Int(bytes[$0 * 2]) * 256 + Int(bytes[$0 * 2 + 1]) < 2048 })
      else { throw IOSVaultFailure.native }
      indices.pointer.update(from: bytes.baseAddress!, count: 48)
    }
    try requireLive()
    selectedCount = 24
  }
  private func readDiceBase() throws {
    guard let token else { throw IOSVaultFailure.native }
    try Self.withResult(native.diceBaseWords(token), exact: 48) { bytes in
      guard (0..<24).allSatisfy({ Int(bytes[$0 * 2]) * 256 + Int(bytes[$0 * 2 + 1]) < 2048 })
      else { throw IOSVaultFailure.native }
      indices.pointer.update(from: bytes.baseAddress!, count: 48)
    }
    try requireLive()
    selectedCount = 24
  }
  private func diceMutation(_ result: VaultDiceMutationResult) throws -> Int? {
    guard result.reserved == 0, result.status == 0 || result.count == 0 else {
      throw IOSVaultFailure.native
    }
    switch result.status {
    case 0: return Int(result.count)
    case 5:
      _ = close()
      throw IOSVaultFailure.expired
    case 13:
      guard result.count == 0 else { throw IOSVaultFailure.native }
      return nil
    default: throw IOSVaultFailure.native
    }
  }
  private static func withResult<T>(_ result: VaultNativeFinishResult, exact: Int? = nil,
                                    maximum: Int = 48,
                                    _ body: (UnsafeBufferPointer<UInt8>) throws -> T) throws -> T {
    defer { vault_mobile_free(result.response) }
    guard result.status == 0 else { throw result.status == 5 ? IOSVaultFailure.expired : IOSVaultFailure.native }
    guard let pointer = result.response.data, result.response.len > 0, result.response.len <= maximum,
          exact == nil || result.response.len == exact else { throw IOSVaultFailure.native }
    return try body(UnsafeBufferPointer(start: pointer, count: result.response.len))
  }
}

private extension Result where Failure == IOSVaultFailure {
  var failure: IOSVaultFailure? { if case .failure(let failure) = self { return failure }; return nil }
}
