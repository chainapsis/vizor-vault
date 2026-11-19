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
  func checkConfirmation(_ token: VaultNativeToken, answers: UnsafeRawBufferPointer) -> VaultBackupCheckResult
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
  func checkConfirmation(_ token: VaultNativeToken, answers: UnsafeRawBufferPointer) -> VaultBackupCheckResult {
    vault_custody_check_confirmation(token, answers.baseAddress?.assumingMemoryBound(to: UInt8.self), answers.count)
  }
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
final class IOSWalletStartSelection {
  enum Mode: Equatable { case unknown, month, height }

  private let currentMonth: () -> UInt32
  private(set) var mode: Mode = .unknown
  private(set) var month: UInt32?
  private(set) var heightText = ""

  init(currentMonth: @escaping () -> UInt32 = { IOSWalletStartSelection.localMonth() }) {
    self.currentMonth = currentMonth
  }

  func selectUnknown() { mode = .unknown }
  func selectMonth() { mode = .month }
  func selectHeight() { mode = .height }

  @discardableResult
  func setMonth(_ value: UInt32) -> Bool {
    guard IOSWalletStartChoice.isCanonicalMonth(value), value <= currentMonth() else { return false }
    month = value
    return true
  }

  @discardableResult
  func replaceHeightText(_ value: String) -> Bool {
    let bytes = Array(value.utf8)
    guard bytes.count <= 10, bytes.allSatisfy({ (48...57).contains($0) }) else { return false }
    heightText = value
    return true
  }

  var normalizedHeightText: String? {
    guard let value = UInt32(heightText), value >= IOSWalletStartChoice.minimumHeight else { return nil }
    return String(value)
  }

  func validatedChoice() throws -> IOSWalletStartChoice {
    switch mode {
    case .unknown: return .none
    case .month:
      guard let month, IOSWalletStartChoice.isCanonicalMonth(month), month <= currentMonth() else {
        throw IOSVaultFailure.invalidInput
      }
      return .month(month)
    case .height:
      guard let value = UInt32(heightText), value >= IOSWalletStartChoice.minimumHeight else {
        throw IOSVaultFailure.invalidInput
      }
      return .height(value)
    }
  }

  func reset() {
    mode = .unknown
    month = nil
    heightText = ""
  }

  static func localMonth(date: Date = Date(), timeZone: TimeZone = .current) -> UInt32 {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let components = calendar.dateComponents([.year, .month], from: date)
    guard let year = components.year, let month = components.month,
          (1...9999).contains(year), (1...12).contains(month) else { return 0 }
    return UInt32(year * 100 + month)
  }
}

final class IOSRecoverySession {
  enum Mode { case create, createDice, restore }
  enum Phase {
    case diceBase, diceEntry, entering, reviewingRestoredDraft, walletStart
    case revealing, confirming, backupConfirmed, confirmationExhausted, readyToProtect
    case committing, closed
  }
  enum ConfirmationOutcome: Equatable { case matched, mismatch, exhausted }
  enum DiceFinish { case ready, tooFew, biased }

  static let minimumDiceRolls = 50
  static let maximumDiceRolls = 256
  let dictionary: [String]
  private(set) var phase: Phase
  private(set) var selectedCount = 0
  private(set) var answerCount = 0
  private(set) var prefixLength = 0
  private(set) var editingPosition: Int?
  private(set) var lastEditedPosition: Int?
  private(set) var diceCount = 0
  private(set) var diceRestartRequired = false
  private(set) var confirmationMismatch = false
  let walletStartSelection: IOSWalletStartSelection

  private let native: IOSRecoveryNative
  private let cleanupFailure: () -> Void
  private let indices = IOSRecoveryBytes(48)
  private let answers = IOSRecoveryBytes(6)
  private let prefix = IOSRecoveryBytes(8)
  private let positions = IOSRecoveryBytes(3)
  private var hasChallenge = false
  private var confirmationVerified = false
  private var token: VaultNativeToken?
  private var terminalFailure: IOSVaultFailure?

  init(mode: Mode, native: IOSRecoveryNative = IOSDirectRecoveryNative(),
       now _: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       currentMonth: @escaping () -> UInt32 = { IOSWalletStartSelection.localMonth() },
       cleanupFailure: @escaping () -> Void = {}) throws {
    self.native = native
    self.cleanupFailure = cleanupFailure
    walletStartSelection = IOSWalletStartSelection(currentMonth: currentMonth)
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
    if phase == .confirmationExhausted { throw IOSVaultFailure.backupExhausted }
    guard phase != .closed else { throw IOSVaultFailure.cancelled }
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
  }

  func eraseLast() throws {
    try requireInput()
    if prefixLength > 0 {
      prefixLength -= 1; prefix[prefixLength] = 0
    } else if phase == .entering, editingPosition != nil {
      return
    } else if phase == .entering, selectedCount > 0 {
      selectedCount -= 1; indices.setIndex(0, at: selectedCount); lastEditedPosition = nil
    } else if phase == .confirming, answerCount > 0 {
      answerCount -= 1; answers.setIndex(0, at: answerCount)
    }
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
  }

  func wordIndex(at position: Int) throws -> Int? {
    try requireLive()
    guard (phase == .diceBase || phase == .entering || phase == .reviewingRestoredDraft || phase == .revealing),
          (0..<selectedCount).contains(position) else { return nil }
    return indices.index(at: position)
  }

  /// Read-only access for the exact draft shown after Back from passcode setup.
  /// Ordinary committing state remains unreadable so no other persistence path
  /// can treat transferred draft indices as generally visible.
  func passcodeBackWordIndex(at position: Int) throws -> Int? {
    try requireLive()
    guard phase == .committing, selectedCount == 24,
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
    if phase == .reviewingRestoredDraft {
      guard let token else { throw IOSVaultFailure.native }
      let status = native.abort(token)
      guard status == 0 else { throw failCleanup() }
      eraseToken()
      walletStartSelection.reset()
      phase = .entering
    }
    guard phase == .entering else { throw IOSVaultFailure.cancelled }
    guard token == nil, (0..<selectedCount).contains(position) else {
      throw IOSVaultFailure.corrupt
    }
    editingPosition = position
    lastEditedPosition = nil
    answers.erase(); positions.erase(); answerCount = 0; hasChallenge = false
    erasePrefix()
  }

  func keepCurrentWord() throws {
    try requireLive()
    guard phase == .entering, editingPosition != nil else { throw IOSVaultFailure.cancelled }
    erasePrefix()
    editingPosition = nil
    lastEditedPosition = nil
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
      answers.erase(); erasePrefix()
      answerCount = 0
      editingPosition = nil; lastEditedPosition = nil
      walletStartSelection.reset()
      phase = .walletStart
      return
    } else if phase != .revealing { throw IOSVaultFailure.cancelled }
    guard let token else { throw IOSVaultFailure.native }
    do {
      if !hasChallenge { try readChallenge(token) }
      try requireLive()
      indices.erase(); answers.erase(); erasePrefix()
      selectedCount = 0; answerCount = 0
      editingPosition = nil; lastEditedPosition = nil
      phase = .confirming
    } catch { let cleanup = close(); throw cleanup.failure ?? error }
  }

  func showRestoredWords() throws {
    try requireLive()
    guard phase == .walletStart, token != nil, selectedCount == 24 else {
      throw IOSVaultFailure.cancelled
    }
    phase = .reviewingRestoredDraft
  }

  func returnToWalletStart() throws {
    try requireLive()
    guard phase == .reviewingRestoredDraft, token != nil, selectedCount == 24 else {
      throw IOSVaultFailure.cancelled
    }
    phase = .walletStart
  }

  /// Native display only: requested positions and the user's actual entries.
  /// Never reads the expected-answer packet or produces a word/string snapshot.
  func confirmationRequestedPosition(at slot: Int) throws -> Int? {
    try requireLive()
    guard phase == .confirming, hasChallenge, token != nil, (0..<3).contains(slot) else { return nil }
    return Int(positions[slot])
  }
  func confirmationEnteredIndex(at slot: Int) throws -> Int? {
    try requireLive()
    guard phase == .confirming, hasChallenge, token != nil, (0..<3).contains(slot), slot < answerCount else { return nil }
    let index = answers.index(at: slot)
    guard dictionary.indices.contains(index) else { throw IOSVaultFailure.corrupt }
    return index
  }

  private func readChallenge(_ token: VaultNativeToken) throws {
    try Self.withResult(native.challenge(token), exact: 3) { bytes in
      guard bytes.allSatisfy({ $0 < 24 }), Set(bytes).count == 3 else { throw IOSVaultFailure.native }
      positions.pointer.update(from: bytes.baseAddress!, count: 3)
    }
    hasChallenge = true
  }

  func confirmationPosition() throws -> Int? {
    try requireLive()
    guard phase == .confirming, answerCount < 3, hasChallenge else { return nil }
    return Int(positions[answerCount])
  }

  /// Only the exact native draft can accept the three answers. This check is
  /// keyless and does not create or extend the final protected-work ticket.
  @discardableResult
  func checkConfirmation() throws -> ConfirmationOutcome {
    try requireLive()
    guard phase == .confirming, answerCount == 3, let token else {
      throw IOSVaultFailure.bindingMismatch
    }
    let result = answers.borrow { native.checkConfirmation(token, answers: $0) }
    guard phase == .confirming, answerCount == 3, self.token != nil else {
      throw terminalFailure ?? IOSVaultFailure.cancelled
    }
    switch result.status {
    case 0 where result.attempts_remaining <= 2:
      confirmationVerified = true
      confirmationMismatch = false
      phase = .backupConfirmed
      return .matched
    case 24 where (1...2).contains(result.attempts_remaining):
      answers.erase(); answerCount = 0; erasePrefix()
      confirmationVerified = false; confirmationMismatch = true
      do { try readChallenge(token) }
      catch { let cleanup = close(); throw cleanup.failure ?? error }
      return .mismatch
    case 25 where result.attempts_remaining == 0:
      // Rust has already retired this exact draft. Never abort a replacement.
      eraseToken()
      eraseBuffers()
      phase = .confirmationExhausted
      return .exhausted
    case 1: throw IOSVaultFailure.invalidInput
    case 6:
      // The check authoritatively reports this exact token absent. Detach it
      // before failure cleanup so an old abort/reset cannot touch a replacement.
      eraseToken(); eraseBuffers()
      throw IOSVaultFailure.bindingMismatch
    case 3: throw IOSVaultFailure.bindingMismatch
    case 4: throw IOSVaultFailure.busy
    case 5: throw IOSVaultFailure.expired
    case 9: throw IOSVaultFailure.storage
    default: throw IOSVaultFailure.native
    }
  }

  func showWordsAgain() throws {
    try requireLive()
    guard phase == .confirming || phase == .backupConfirmed else { throw IOSVaultFailure.cancelled }
    do { try readWords() }
    catch { let cleanup = close(); throw cleanup.failure ?? error }
    // Re-enter all three answers and require a fresh Rust result. Rust keeps
    // the original budget and admits the same verified answers idempotently.
    answers.erase(); answerCount = 0
    confirmationVerified = false; confirmationMismatch = false
    erasePrefix(); phase = .revealing
  }

  /// Acceptance synchronously copies the answers inside the native coordinator.
  /// Rejected admission cannot cancel a different signing/export operation.
  func commit(confirmed: (VaultNativeToken, UnsafeRawBufferPointer) -> Bool,
              restored: (VaultNativeToken, IOSWalletStartChoice) -> Bool) throws -> Bool {
    try requireLive()
    let isRestore = phase == .walletStart
    guard (isRestore || (phase == .backupConfirmed && confirmationVerified && answerCount == 3)), let token else {
      throw IOSVaultFailure.bindingMismatch
    }
    // The passcode controller may return to the exact 24-word draft after
    // admission. Re-read those indices from the still-owned Rust draft before
    // transfer so both creation and restoration retain one native-only,
    // read-only presentation without reconstructing a phrase.
    do { try readWords() }
    catch { let cleanup = close(); throw cleanup.failure ?? error }
    phase = .committing
    let accepted = isRestore
      ? restored(token, try walletStartSelection.validatedChoice())
      : answers.borrow { confirmed(token, $0) }
    // The committer owns the native draft after admission, but the recovery
    // controller retains its native word indices while passcode setup is
    // pending. Back can therefore reveal the same draft without reconstructing
    // or exporting the phrase. Final completion/cancellation closes the session
    // and erases these buffers.
    if accepted {
      eraseToken()
      // Only the 24 word indices remain for the explicit passcode Back path.
      // Confirmation answers and challenge positions are no longer needed once
      // native admission has synchronously consumed them.
      answers.erase(); positions.erase(); erasePrefix()
      answerCount = 0; hasChallenge = false
      confirmationVerified = false; confirmationMismatch = false
    }
    else if let failure = close().failure { throw failure }
    return accepted
  }

  @discardableResult
  func close() -> Result<Void, IOSVaultFailure> {
    guard phase != .closed else { return terminalFailure.map { .failure($0) } ?? .success(()) }
    phase = .closed
    var owned = token
    eraseToken()
    defer { if owned != nil { withUnsafeMutableBytes(of: &owned!) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } } }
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
  private func eraseToken() {
    if token != nil {
      withUnsafeMutableBytes(of: &token!) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
      token = nil
    }
  }
  private func erasePrefix() { prefix.erase(); prefixLength = 0 }
  private func eraseBuffers() {
    indices.erase(); answers.erase(); prefix.erase(); positions.erase()
    selectedCount = 0; answerCount = 0; prefixLength = 0
    diceCount = 0; diceRestartRequired = false
    editingPosition = nil; lastEditedPosition = nil
    hasChallenge = false
    confirmationVerified = false; confirmationMismatch = false
    walletStartSelection.reset()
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
    eraseToken()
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
