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
  func restore(_ bytes: UnsafeRawBufferPointer) -> VaultNativeLeaseResult
  func words(_ token: VaultNativeToken) -> VaultNativeFinishResult
  func beginQuiz(
    _ token: VaultNativeToken, receive: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws
  func chooseQuiz(
    _ token: VaultNativeToken, generation: UInt64, option: UInt8,
    receive: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws
  func returnQuiz(_ token: VaultNativeToken) -> UInt32
  func abort(_ token: VaultNativeToken) -> UInt32
  func reset() -> Bool
}

extension IOSRecoveryNative {
  // Test adapters that cover restore only do not admit a creation quiz.
  func beginQuiz(
    _ token: VaultNativeToken, receive: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws { throw IOSVaultFailure.native }
  func chooseQuiz(
    _ token: VaultNativeToken, generation: UInt64, option: UInt8,
    receive: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws { throw IOSVaultFailure.native }
  func returnQuiz(_ token: VaultNativeToken) -> UInt32 { 7 }
}

struct IOSDirectRecoveryNative: IOSRecoveryNative {
  private let resetIfOwned: () -> Bool
  init(resetIfOwned: @escaping () -> Bool = { false }) { self.resetIfOwned = resetIfOwned }
  func dictionary() -> VaultNativeFinishResult { vault_custody_dictionary() }
  func create() -> VaultNativeLeaseResult { vault_custody_create() }
  func restore(_ bytes: UnsafeRawBufferPointer) -> VaultNativeLeaseResult {
    vault_custody_restore(bytes.baseAddress?.assumingMemoryBound(to: UInt8.self), bytes.count)
  }
  func words(_ token: VaultNativeToken) -> VaultNativeFinishResult { vault_custody_words(token) }
  func beginQuiz(
    _ token: VaultNativeToken, receive: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws {
    try withQuiz(vault_custody_quiz_begin(token), receive: receive)
  }
  func chooseQuiz(
    _ token: VaultNativeToken, generation: UInt64, option: UInt8,
    receive: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws {
    try withQuiz(vault_custody_quiz_choose(token, generation, option), receive: receive)
  }
  private func withQuiz(
    _ result: VaultNativeFinishResult, receive: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws {
    defer { vault_mobile_free(result.response) }
    guard result.status == 0 else {
      throw result.status == 5 ? IOSVaultFailure.expired : IOSVaultFailure.native
    }
    guard result.response.len == 22, let data = result.response.data else {
      throw IOSVaultFailure.native
    }
    try receive(UnsafeBufferPointer(start: data, count: result.response.len))
  }
  func returnQuiz(_ token: VaultNativeToken) -> UInt32 { vault_custody_quiz_return(token) }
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
  enum Mode { case create, restore }
  enum Phase {
    case entering, reviewingRestoredDraft, walletStart
    case revealing, confirming, backupConfirmed, confirmationExhausted, readyToProtect
    case committing, closed
  }
  let dictionary: [String]
  private(set) var phase: Phase
  private(set) var selectedCount = 0
  private(set) var prefixLength = 0
  private(set) var editingPosition: Int?
  private(set) var lastEditedPosition: Int?
  let walletStartSelection: IOSWalletStartSelection

  private let mode: Mode
  private let native: IOSRecoveryNative
  private let cleanupFailure: () -> Void
  private let indices = IOSRecoveryBytes(48)
  private let prefix = IOSRecoveryBytes(8)
  private let quizOptions = IOSRecoveryBytes(10)
  private(set) var quizGeneration: UInt64 = 0
  private(set) var quizIndex: Int?
  private(set) var quizTriesLeft: Int = 3
  private(set) var quizWrong = false
  private var quizComplete = false
  private var token: VaultNativeToken?
  private var terminalFailure: IOSVaultFailure?

  init(mode: Mode, native: IOSRecoveryNative = IOSDirectRecoveryNative(),
       now _: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       currentMonth: @escaping () -> UInt32 = { IOSWalletStartSelection.localMonth() },
       cleanupFailure: @escaping () -> Void = {}) throws {
    self.mode = mode
    self.native = native
    self.cleanupFailure = cleanupFailure
    walletStartSelection = IOSWalletStartSelection(currentMonth: currentMonth)
    switch mode {
    case .create: phase = .revealing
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
    if mode == .create {
      do {
        try takeDraft(native.create())
        try readWords()
      }
      catch { let cleanup = close(); throw cleanup.failure ?? error }
    }
  }

  deinit { _ = close() }

  func requireLive() throws {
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
    if let position = editingPosition {
      indices.setIndex(index, at: position)
      editingPosition = nil
      lastEditedPosition = position
    } else {
      guard selectedCount < 24 else { throw IOSVaultFailure.corrupt }
      indices.setIndex(index, at: selectedCount)
      selectedCount += 1
      lastEditedPosition = nil
    }
    erasePrefix()
  }

  func wordIndex(at position: Int) throws -> Int? {
    try requireLive()
    guard (phase == .entering || phase == .reviewingRestoredDraft || phase == .revealing),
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
    guard phase == .entering else { return nil }
    return editingPosition ?? (selectedCount < 24 ? selectedCount : nil)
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
    guard mode == .restore, readyForConfirmation else { throw IOSVaultFailure.corrupt }
    try takeDraft(indices.borrow { native.restore($0) })
    erasePrefix()
    editingPosition = nil
    lastEditedPosition = nil
    walletStartSelection.reset()
    phase = .walletStart
  }

  func beginQuiz() throws {
    try requireLive()
    guard mode == .create, phase == .revealing, let token else {
      throw IOSVaultFailure.bindingMismatch
    }
    do {
      try native.beginQuiz(token) { try acceptQuiz($0, previousIndex: nil) }
      indices.erase()
      selectedCount = 0
    } catch {
      let cleanup = close()
      throw cleanup.failure ?? error
    }
  }

  func quizOption(_ position: Int) -> String? {
    guard phase == .confirming, quizIndex != nil, (0..<5).contains(position) else { return nil }
    return dictionary[quizOptions.index(at: position)]
  }

  func chooseQuiz(generation: UInt64, position: Int) throws {
    try requireLive()
    guard phase == .confirming, let index = quizIndex, let token,
          generation == quizGeneration, (0..<5).contains(position) else { return }
    do {
      try native.chooseQuiz(token, generation: generation, option: UInt8(position)) {
        try acceptQuiz($0, previousIndex: index)
      }
    } catch {
      let cleanup = close()
      throw cleanup.failure ?? error
    }
  }

  func returnToQuizWords() throws {
    try requireLive()
    guard phase == .confirmationExhausted, let token else {
      throw IOSVaultFailure.bindingMismatch
    }
    do {
      guard native.returnQuiz(token) == 0 else { throw IOSVaultFailure.native }
      try readWords()
    } catch {
      let cleanup = close()
      throw cleanup.failure ?? error
    }
    quizIndex = nil
    quizTriesLeft = 3
    quizOptions.erase()
    quizWrong = false
    phase = .revealing
  }

  private func acceptQuiz(_ bytes: UnsafeBufferPointer<UInt8>, previousIndex: Int?) throws {
    try requireLive()
    guard token != nil, phase == (previousIndex == nil ? .revealing : .confirming) else {
      throw IOSVaultFailure.cancelled
    }
    guard bytes.count == 22 else { throw IOSVaultFailure.native }
    let index = Int(bytes[2]), remaining = Int(bytes[3])
    let generation = bytes[4..<12].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    let outcome = bytes[1]
    guard bytes[0] == 1, index < 24, generation > quizGeneration else {
      throw IOSVaultFailure.native
    }
    let active = switch outcome {
    case 0: previousIndex == nil && index == 0 && remaining == 3
    case 1: previousIndex.map { index == $0 + 1 } == true && remaining == quizTriesLeft
    case 2: previousIndex == index && remaining == quizTriesLeft - 1 && remaining > 0
    default: false
    }
    let terminal = switch outcome {
    case 3: previousIndex == index && quizTriesLeft == 1 && remaining == 0
    case 4: previousIndex == 23 && index == 23 && remaining == quizTriesLeft
    default: false
    }
    if active {
      var initials = Set<UInt8>()
      for position in 0..<5 {
        let offset = 12 + position * 2
        let word = Int(bytes[offset]) * 256 + Int(bytes[offset + 1])
        guard dictionary.indices.contains(word),
              let initial = dictionary[word].utf8.first,
              initials.insert(initial).inserted else { throw IOSVaultFailure.native }
      }
      quizOptions.pointer.update(from: bytes.baseAddress!.advanced(by: 12), count: quizOptions.count)
      quizIndex = index
      phase = .confirming
    } else if terminal {
      guard bytes[12...].allSatisfy({ $0 == 0 }) else { throw IOSVaultFailure.native }
      quizOptions.erase()
      quizIndex = nil
      quizComplete = outcome == 4
      phase = quizComplete ? .backupConfirmed : .confirmationExhausted
    } else {
      throw IOSVaultFailure.native
    }
    quizWrong = outcome == 2
    quizTriesLeft = remaining
    quizGeneration = generation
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

  /// Only a completed creation quiz or validated restore draft can be transferred.
  /// Rejected admission cannot cancel a different signing/export operation.
  func commit(confirmed: (VaultNativeToken, UnsafeRawBufferPointer) -> Bool,
              restored: (VaultNativeToken, IOSWalletStartChoice) -> Bool) throws -> Bool {
    try requireLive()
    let isRestore = phase == .walletStart
    guard (isRestore || (phase == .backupConfirmed && quizComplete)), let token else {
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
      : confirmed(token, UnsafeRawBufferPointer(start: nil, count: 0))
    // The committer owns the native draft after admission, but the recovery
    // controller retains its native word indices while passcode setup is
    // pending. Back can therefore reveal the same draft without reconstructing
    // or exporting the phrase. Final completion/cancellation closes the session
    // and erases these buffers.
    if accepted {
      eraseToken()
      // Only the 24 word indices remain for the explicit passcode Back path.
      quizOptions.erase()
      quizComplete = false
      erasePrefix()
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
    phase == .entering && (editingPosition != nil || selectedCount < 24)
  }
  private func requireInput() throws {
    try requireLive()
    guard phase == .entering else { throw IOSVaultFailure.cancelled }
  }
  private func eraseToken() {
    if token != nil {
      withUnsafeMutableBytes(of: &token!) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
      token = nil
    }
  }
  private func erasePrefix() { prefix.erase(); prefixLength = 0 }
  private func eraseBuffers() {
    indices.erase(); prefix.erase()
    quizOptions.erase(); quizGeneration = 0; quizIndex = nil
    quizComplete = false; quizWrong = false; quizTriesLeft = 3
    selectedCount = 0; prefixLength = 0
    editingPosition = nil; lastEditedPosition = nil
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
