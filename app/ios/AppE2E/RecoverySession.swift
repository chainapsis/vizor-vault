#if DEBUG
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
#endif
