import Darwin
import Foundation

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
  func resumeQuiz(_ token: VaultNativeToken, generation: UInt64,
    receive: (UnsafeBufferPointer<UInt8>) throws -> Void) throws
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
  func resumeQuiz(_ token: VaultNativeToken, generation: UInt64,
    receive: (UnsafeBufferPointer<UInt8>) throws -> Void) throws { throw IOSVaultFailure.native }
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
      throw result.status == VaultStatusCode.expired ? IOSVaultFailure.expired : IOSVaultFailure.native
    }
    guard result.response.len == 22, let data = result.response.data else {
      throw IOSVaultFailure.native
    }
    try receive(UnsafeBufferPointer(start: data, count: result.response.len))
  }
  func returnQuiz(_ token: VaultNativeToken) -> UInt32 { vault_custody_quiz_return(token) }
  func resumeQuiz(_ token: VaultNativeToken, generation: UInt64,
    receive: (UnsafeBufferPointer<UInt8>) throws -> Void) throws {
    try withQuiz(vault_custody_quiz_resume(token, generation), receive: receive)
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

/// Owns native-only bounded secret indices and input. The word-display packet
/// builder resolves one public dictionary entry at a time; there is no
/// complete-phrase getter.
final class IOSRecoverySession {
  enum Mode { case create, restore }
  enum Phase {
    case entering
    case revealing, confirming, backupConfirmed, confirmationExhausted, readyToProtect
    case committing, closed
  }
  let dictionary: [String]
  private(set) var phase: Phase
  private(set) var selectedCount = 0

  private let mode: Mode
  private let native: IOSRecoveryNative
  private let cleanupFailure: () -> Void
  private let indices = IOSRecoveryBytes(48)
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
       cleanupFailure: @escaping () -> Void = {}) throws {
    self.mode = mode
    self.native = native
    self.cleanupFailure = cleanupFailure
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
        var result = native.create()
        try takeDraft(&result)
        try readWords()
      }
      catch { let cleanup = close(); throw cleanup.failure ?? error }
    }
  }

  deinit { _ = close() }

  #if DEBUG
  var testIndicesErased: Bool { (0..<indices.count).allSatisfy { indices[$0] == 0 } }
  #endif

  func requireLive() throws {
    guard phase != .closed else { throw IOSVaultFailure.cancelled }
  }

  func wordIndex(at position: Int) throws -> Int? {
    try requireLive()
    guard (phase == .entering || phase == .revealing),
          (0..<selectedCount).contains(position) else { return nil }
    return indices.index(at: position)
  }

  var readyForConfirmation: Bool {
    phase == .entering && selectedCount == 24
  }

  func restartRestore() throws {
    guard readyForConfirmation, token == nil else { throw IOSVaultFailure.cancelled }
    indices.erase()
    selectedCount = 0
  }

  private func beginConfirmation() throws {
    try requireLive()
    guard mode == .restore, readyForConfirmation else { throw IOSVaultFailure.corrupt }
    var result = indices.borrow { native.restore($0) }
    try takeDraft(&result)
    phase = .readyToProtect
  }

  /// One synchronous channel borrow; Rust remains the checksum authority.
  func adoptRestoreIndices(_ bytes: UnsafeBufferPointer<UInt8>) throws {
    try requireLive()
    guard mode == .restore, phase == .entering, selectedCount == 0, token == nil,
          bytes.count == 48,
          (0..<24).allSatisfy({ bytes[$0 * 2] < 8 }) else { throw IOSVaultFailure.invalidInput }
    for index in 0..<48 { indices[index] = bytes[index] }
    selectedCount = 24
    do {
      try beginConfirmation()
    } catch IOSVaultFailure.corrupt {
      // Only a checksum rejection stays ready for the owner's restart;
      // every other failure ends this one-shot submission.
      throw IOSVaultFailure.corrupt
    } catch {
      indices.erase(); selectedCount = 0
      throw error
    }
    indices.erase(); selectedCount = 0
  }

  func beginQuiz() throws {
    try requireLive()
    guard mode == .create, phase == .revealing, let token else {
      throw IOSVaultFailure.bindingMismatch
    }
    do {
      try native.beginQuiz(token) { try acceptQuiz($0) }
      indices.erase()
      selectedCount = 0
    } catch {
      let cleanup = close()
      throw cleanup.failure ?? error
    }
  }

  /// Retire W's indices before mounting Q. The same Rust draft still owns the
  /// challenge; only its explicit beginQuiz may supply native candidate words.
  func discardDisplayWords() {
    guard mode == .create, phase == .revealing else { return }
    indices.erase(); selectedCount = 0
  }

  func discardDisplayChoices() { quizOptions.erase() }

  func resumeDisplay() throws {
    try requireLive()
    guard mode == .create, let token else { throw IOSVaultFailure.cancelled }
    do {
      switch phase {
      case .revealing: try readWords()
      case .confirming:
        guard quizIndex != nil else { throw IOSVaultFailure.cancelled }
        try native.resumeQuiz(token, generation: quizGeneration) {
          try acceptQuiz($0)
        }
      case .backupConfirmed, .confirmationExhausted: break
      default: throw IOSVaultFailure.cancelled
      }
    } catch {
      let cleanup = close()
      throw cleanup.failure ?? error
    }
  }

  func quizOption(_ position: Int) -> String? {
    quizOptionIndex(position).map { dictionary[$0] }
  }
  func quizOptionIndex(_ position: Int) -> Int? {
    guard phase == .confirming, quizIndex != nil, (0..<5).contains(position) else { return nil }
    return quizOptions.index(at: position)
  }

  func chooseQuiz(generation: UInt64, position: Int) throws {
    try requireLive()
    guard phase == .confirming, quizIndex != nil, let token,
          generation == quizGeneration, (0..<5).contains(position) else { return }
    do {
      try native.chooseQuiz(token, generation: generation, option: UInt8(position)) {
        try acceptQuiz($0)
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

  /// Rust validated this packet against its own challenge; native only stores it.
  private func acceptQuiz(_ bytes: UnsafeBufferPointer<UInt8>) throws {
    try requireLive()
    guard bytes.count == 22, let base = bytes.baseAddress else { throw IOSVaultFailure.native }
    let outcome = UInt32(bytes[1])
    quizComplete = outcome == VAULT_QUIZ_COMPLETE
    quizWrong = outcome == VAULT_QUIZ_RETRY
    quizTriesLeft = Int(bytes[3])
    quizGeneration = bytes[4..<12].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    quizOptions.pointer.update(from: base.advanced(by: 12), count: quizOptions.count)
    switch outcome {
    case VAULT_QUIZ_COMPLETE: quizIndex = nil; phase = .backupConfirmed
    case VAULT_QUIZ_EXHAUSTED: quizIndex = nil; phase = .confirmationExhausted
    default: quizIndex = Int(bytes[2]); phase = .confirming
    }
  }

  /// Only a completed creation quiz or validated restore draft can be transferred.
  /// Rejected admission cannot cancel a different signing/export operation.
  func commit(confirmed: (VaultNativeToken, UnsafeRawBufferPointer) -> Bool,
              restored: (VaultNativeToken) -> Bool) throws -> Bool {
    try requireLive()
    let isRestore = phase == .readyToProtect
    guard (isRestore || (phase == .backupConfirmed && quizComplete)), let token else {
      throw IOSVaultFailure.bindingMismatch
    }
    phase = .committing
    let accepted = isRestore
      ? restored(token)
      : confirmed(token, UnsafeRawBufferPointer(start: nil, count: 0))
    // The credential is chosen before recovery entry, so no Back path can
    // reveal the draft after admission. The committer owns the native draft;
    // this session keeps no word indices.
    if accepted {
      eraseToken()
      eraseBuffers()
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
      released = VaultNativeStatusTable.draftReleasedStatuses.contains(status) || native.reset()
    }
    eraseBuffers()
    if !released { return .failure(failCleanup()) }
    return .success(())
  }

  private func eraseToken() {
    if token != nil {
      withUnsafeMutableBytes(of: &token!) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
      token = nil
    }
  }
  private func eraseBuffers() {
    indices.erase()
    quizOptions.erase(); quizGeneration = 0; quizIndex = nil
    quizComplete = false; quizWrong = false; quizTriesLeft = 3
    selectedCount = 0
  }
  private func takeDraft(_ result: inout VaultNativeLeaseResult) throws {
    defer { withUnsafeMutableBytes(of: &result) { IOSSharedSpendBytes.erase($0) } }
    guard result.status == 0 else {
      // Every failed begin leaves this caller without a draft. In particular,
      // Pending belongs to another owner and must never trigger global reset.
      throw VaultNativeStatusTable.recoveryFailure(result.status)
    }
    guard withUnsafeBytes(of: result.lease, { $0.contains { $0 != 0 } }) else {
      if !native.reset() { throw failCleanup() }
      throw IOSVaultFailure.native
    }
    token = result.lease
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
    guard result.status == 0 else { throw result.status == VaultStatusCode.expired ? IOSVaultFailure.expired : IOSVaultFailure.native }
    guard let pointer = result.response.data, result.response.len > 0, result.response.len <= maximum,
          exact == nil || result.response.len == exact else { throw IOSVaultFailure.native }
    return try body(UnsafeBufferPointer(start: pointer, count: result.response.len))
  }
}

private extension Result where Failure == IOSVaultFailure {
  var failure: IOSVaultFailure? { if case .failure(let failure) = self { return failure }; return nil }
}
