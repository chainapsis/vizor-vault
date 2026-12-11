import XCTest
import Flutter
import CoreText
import CryptoKit
import UIKit
import LocalAuthentication
@testable import Runner

#if VAULT_NATIVE_POLISH_CAPTURE
/// Excluded screenshot harness. Only the fixed public BIP39 vector is admitted.
enum NativePolishCapture {
  struct Profile {
    let name: String, width: CGFloat, height: CGFloat
    let style: UIUserInterfaceStyle
    let category: UIContentSizeCategory
  }
  static var canvas390: Bool {
    guard let value = ProcessInfo.processInfo.environment["VAULT_NATIVE_CANVAS_390"] else { return false }
    precondition(value == "1", "Invalid native canvas profile option")
    return true
  }
  private static let canvasProfiles = [
    Profile(name: "light", width: 390, height: 844, style: .light, category: .large),
    Profile(name: "dark", width: 390, height: 844, style: .dark, category: .large),
  ]
  private static let defaultProfiles = [
    Profile(name: "light", width: 375, height: 812, style: .light, category: .large),
    Profile(name: "dark", width: 375, height: 812, style: .dark, category: .large),
    Profile(name: "dense-light", width: 320, height: 568, style: .light, category: .accessibilityLarge),
    Profile(name: "dense-dark", width: 320, height: 568, style: .dark, category: .accessibilityLarge),
  ]
  static var profiles: [Profile] { remainingBoards ? remainingBoardProfiles : (canvas390 ? canvasProfiles : defaultProfiles) }
  private static let defaultN1Profiles = [
    Profile(name: "light", width: 390, height: 844, style: .light, category: .large),
    Profile(name: "dark", width: 390, height: 844, style: .dark, category: .large),
    Profile(name: "compact-light", width: 320, height: 740, style: .light, category: .accessibilityLarge),
    Profile(name: "compact-dark", width: 320, height: 740, style: .dark, category: .accessibilityLarge),
  ]
  static var n1Profiles: [Profile] { rules ? rulesProfiles : remainingBoards ? remainingBoardProfiles : (canvas390 ? canvasProfiles : defaultN1Profiles) }
  static var remainingBoardProfiles: [Profile] {
    if ProcessInfo.processInfo.environment["VAULT_CAPTURE_IPAD"] == "1" {
      return [
        Profile(name: "ipad-light", width: 1024, height: 1366, style: .light, category: .large),
        Profile(name: "ipad-dark", width: 1024, height: 1366, style: .dark, category: .large),
      ]
    }
    return phoneBoardProfiles
  }
  private static let phoneBoardProfiles = [
    Profile(name: "393-light", width: 393, height: 852, style: .light, category: .large),
    Profile(name: "393-dark", width: 393, height: 852, style: .dark, category: .large),
    Profile(name: "375-105-light", width: 375, height: 812, style: .light, category: .extraLarge),
    Profile(name: "375-105-dark", width: 375, height: 812, style: .dark, category: .extraLarge),
    Profile(name: "320-200-light", width: 320, height: 740, style: .light, category: .accessibilityLarge),
    Profile(name: "320-200-dark", width: 320, height: 740, style: .dark, category: .accessibilityLarge),
  ]
  static var rulesProfiles: [Profile] {
    remainingBoardProfiles.filter { $0.width != 375 }
  }
  static var rules: Bool {
    ProcessInfo.processInfo.environment["VAULT_CAPTURE_RULES_NATIVE"] == "1"
  }
  static var remainingBoards: Bool {
    ProcessInfo.processInfo.environment["VAULT_CAPTURE_REMAINING_BOARDS"] == "1"
  }
  static var supplementaryN1Profiles: [Profile] {
    canvas390 ? n1Profiles : Array(n1Profiles.dropFirst())
  }
  static func apply(_ profile: Profile, to controller: UIViewController, setAppearance: Bool = true) {
    if setAppearance { controller.overrideUserInterfaceStyle = profile.style }
    if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = profile.category }
    controller.view.frame = CGRect(x: 0, y: 0, width: profile.width, height: profile.height)
    controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
  }

  static func awaitEntryEndpoint(controller: UIViewController, test: XCTestCase) {
    // Observe the existing public entry animation's endpoint without changing it.
    let ready = test.expectation(description: "public native entry endpoint")
    DispatchQueue.main.asyncAfter(deadline: .now() + IOSNativeEntryAppearance.duration + 0.05) { ready.fulfill() }
    test.wait(for: [ready], timeout: 2)
    let opaque = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      controller.view.subviews.filter { !$0.isHidden }.allSatisfy {
        $0.alpha >= 0.99 && ($0.layer.presentation()?.opacity ?? $0.layer.opacity) >= 0.99
      }
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [opaque], timeout: 2), .completed,
      "Initial-state captures wait for the existing entry's actual opacity endpoint")
  }
  static func main<T>(_ body: () throws -> T) throws -> T {
    if Thread.isMainThread { return try body() }
    var result: Result<T, Error>!
    DispatchQueue.main.sync { result = Result { try body() } }
    return try result.get()
  }
  static func keyboardVisible(_ controller: UIViewController, _ expected: Bool) -> Bool {
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      (try? main {
        controller.view.layoutIfNeeded()
        return (controller.view.keyboardLayoutGuide.layoutFrame.height > controller.view.safeAreaInsets.bottom + 1) == expected
      }) ?? false
    }, object: nil)
    return XCTWaiter.wait(for: [ready], timeout: 4) == .completed
  }
  static func publicTextMetrics(_ controller: UIViewController) -> [[String: Any]] {
    NativeRecoveryTestUI.descendants(controller.view).compactMap { view in
      guard let label = view as? IOSNativeTextLabel else { return nil }
      var ancestor: UIView? = label
      while let current = ancestor {
        if current.isHidden || current.alpha == 0 { return nil }
        ancestor = current.superview
      }
      let paragraph = label.attributedText.flatMap { value -> NSParagraphStyle? in
        guard value.length > 0 else { return nil }
        return value.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
      }
      return ["font_name": label.font.fontName, "point_size": label.font.pointSize,
        "line_height": paragraph?.maximumLineHeight ?? label.font.lineHeight,
        "identifier": label.accessibilityIdentifier ?? ""]
    }
  }

  static func keyboardCheckpoint(_ name: String, test: XCTestCase, metadata: [String: Any] = [:]) throws {
    let run = ProcessInfo.processInfo.environment["VAULT_POLISH_CAPTURE_RUN"] ?? ""
    guard !run.isEmpty else { throw NSError(domain: "MissingPolishCaptureRun", code: 1) }
    let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("native-polish-keyboard")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var packet = metadata; packet["name"] = name; packet["run"] = run
    try JSONSerialization.data(withJSONObject: packet, options: [.sortedKeys])
      .write(to: directory.appendingPathComponent("checkpoint.json"), options: .atomic)
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      FileManager.default.fileExists(atPath: directory.appendingPathComponent(name + "-" + run + ".ack").path)
    }, object: nil)
    test.wait(for: [ready], timeout: 45)
  }
}

#endif

enum NativeRecoveryTestUI {
  static func descendants(_ view: UIView) -> [UIView] {
    [view] + view.subviews.flatMap(descendants)
  }
}

final class ManualRecoveryCommitter: IOSRecoveryCommitter {
  var holdsSetup = false
  var setupReady: ((Result<Void, IOSVaultFailure>) -> Void)?
  var setupCancels = 0
  func beginSetup(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    if holdsSetup { setupReady = completion } else { completion(.success(())) }
  }
  func cancelSetup(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    setupCancels += 1
    completion(.success(()))
  }
  var accept = true
  var submissions = 0
  var token: VaultNativeToken?
  var submitted: ((Result<Void, IOSVaultFailure>) -> Void)?
  var cleanup: ((Result<Void, IOSVaultFailure>) -> Void)?
  var cancels = 0
  var restored = false
  var deadline: TimeInterval?
  func protectRecovery(token: VaultNativeToken, answers: UnsafeRawBufferPointer, deadline: TimeInterval,
                       completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) -> Bool {
    if !accept { completion(.failure(.busy)); return false }
    submissions += 1
    XCTAssertEqual(answers.count, 0)
    self.token = token
    self.deadline = deadline
    submitted = completion
    return true
  }
  func completeRestoredDraft(token: VaultNativeToken,
                             deadline: TimeInterval,
                             completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) -> Bool {
    if !accept { completion(.failure(.busy)); return false }
    submissions += 1
    restored = true
    self.token = token
    self.deadline = deadline
    submitted = completion
    return true
  }
  func cancelRecovery(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    cancels += 1
    if let token { XCTAssertEqual(vault_custody_abort(token), 0); self.token = nil }
    cleanup = completion
  }
}

final class RecoveryFaultNative: IOSRecoveryNative {
  private let direct = IOSDirectRecoveryNative()
  var abortStatus: UInt32?
  var resetSucceeds = true
  var failWords = false
  private(set) var wordReads = 0
  var publicDisplay = false
  var zeroRestoreToken = false
  var aborts = 0
  private(set) var abortStatuses: [UInt32] = []
  var resets = 0
  var creates = 0
  var confirmationChecks = 0
  var beforeConfirmationReturn: (() -> Void)?
  var quizFailure: IOSVaultFailure?
  private var index: UInt8?
  private var attempts: UInt8 = 3
  private var generation: UInt64 = 0
  func dictionary() -> VaultNativeFinishResult { direct.dictionary() }
  func create() -> VaultNativeLeaseResult { creates += 1; return direct.create() }
  var restoreStatus: UInt32?
  private(set) var restoreInput: UnsafeRawBufferPointer?
  func restore(_ bytes: UnsafeRawBufferPointer) -> VaultNativeLeaseResult {
    restoreInput = bytes
    if let restoreStatus { return VaultNativeLeaseResult(status: restoreStatus, lease: VaultNativeToken()) }
    return zeroRestoreToken ? VaultNativeLeaseResult(status: 0, lease: VaultNativeToken()) : direct.restore(bytes)
  }
  func words(_ token: VaultNativeToken) -> VaultNativeFinishResult {
    wordReads += 1
    return failWords ? VaultNativeFinishResult(status: 9, response: VaultMobileBuffer(data: nil, len: 0)) : publicWords(direct.words(token))
  }
  private func publicWords(_ result: VaultNativeFinishResult) -> VaultNativeFinishResult {
    guard publicDisplay, result.status == 0, result.response.len == 48, let data = result.response.data else { return result }
    // Excluded capture adapter: overwrite the native display packet with the
    // fixed public vector before a generated word can reach a test screenshot.
    data.update(repeating: 0, count: 48)
    data[47] = 102 // Public BIP39 vector: 23 x abandon, then art.
    return result
  }
  func beginQuiz(
    _ token: VaultNativeToken, receive: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws {
    if !publicDisplay { try direct.beginQuiz(token, receive: receive); return }
    XCTAssertNil(index)
    index = 0
    attempts = 3
    try publicQuizFrame(0, index: 0, receive: receive)
  }

  func chooseQuiz(
    _ token: VaultNativeToken, generation: UInt64, option: UInt8,
    receive: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws {
    confirmationChecks += 1
    if let quizFailure { throw quizFailure }
    if !publicDisplay {
      try direct.chooseQuiz(token, generation: generation, option: option, receive: receive)
      return
    }
    guard generation == self.generation, let index, attempts > 0, option < 5 else {
      throw IOSVaultFailure.bindingMismatch
    }
    beforeConfirmationReturn?()
    if option == 0 {
      if index == 23 {
        self.index = nil
        try publicQuizFrame(4, index: index, receive: receive)
      } else {
        self.index = index + 1
        try publicQuizFrame(1, index: index + 1, receive: receive)
      }
    } else {
      attempts -= 1
      try publicQuizFrame(attempts == 0 ? 3 : 2, index: index, receive: receive)
    }
  }

  func returnQuiz(_ token: VaultNativeToken) -> UInt32 {
    if !publicDisplay { return direct.returnQuiz(token) }
    guard index != nil, attempts == 0 else { return 1 }
    index = nil
    return 0
  }

  func resumeQuiz(_ token: VaultNativeToken, generation: UInt64,
    receive: (UnsafeBufferPointer<UInt8>) throws -> Void) throws {
    if !publicDisplay { try direct.resumeQuiz(token, generation: generation, receive: receive); return }
    guard generation == self.generation, let index, attempts > 0 else { throw IOSVaultFailure.bindingMismatch }
    try publicQuizFrame(5, index: index, receive: receive)
  }

  private func publicQuizFrame(
    _ outcome: UInt8, index: UInt8, receive: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws {
    // Stable synthetic public options; Rust independently tests shuffling.
    let options: [UInt16] = [136, 253, 439, 551]
    let words = (3...4).contains(outcome) ? Array(repeating: UInt16(0), count: 5)
      : [index == 23 ? UInt16(102) : 0] + options
    generation += 1
    let packet = [UInt8(1), outcome, index, attempts] + withUnsafeBytes(of: generation.bigEndian) { Array($0) }
      + words.flatMap { [UInt8($0 >> 8), UInt8(truncatingIfNeeded: $0)] }
    try packet.withUnsafeBufferPointer(receive)
  }
  func abort(_ token: VaultNativeToken) -> UInt32 {
    aborts += 1
    let status = abortStatus ?? direct.abort(token)
    abortStatuses.append(status)
    return status
  }
  func reset() -> Bool { resets += 1; return resetSucceeds && direct.reset() }
}

final class RecoveryTests: XCTestCase {
  private func finishPublicQuiz(_ session: IOSRecoverySession) throws {
    while session.phase == .confirming {
      try session.chooseQuiz(generation: session.quizGeneration, position: 0)
    }
  }

  private func setupFlowRequest(_ command: String, id: String,
                                revision: Int64? = nil,
                                action: IOSSetupBackupAction? = nil) -> IOSSetupFlowRequest {
    var value: [String: Any] = ["version": 1, "id": id, "generation": 1]
    if let revision { value["revision"] = revision }
    if command == "continueSetupFlow" {
      if let action { value["action"] = action.rawValue }
      else { value["method"] = "pin"; value["useBiometrics"] = false }
    }
    return IOSSetupFlowRequest.parse(command, value)!
  }

  func testFlutterRestoreErasesIndicesOnEveryNonChecksumFailure() throws {
    var submitted = [UInt8](repeating: 0, count: 48)
    for position in 0..<24 { submitted[position * 2 + 1] = UInt8(position) }
    let failures: [(UInt32, IOSVaultFailure)] = [(4, .busy), (5, .expired), (7, .unavailable), (9, .native)]
    for (status, expected) in failures {
      let native = RecoveryFaultNative(); native.restoreStatus = status
      let session = try IOSRecoverySession(mode: .restore, native: native)
      defer { _ = session.close() }
      XCTAssertThrowsError(try submitted.withUnsafeBufferPointer { try session.adoptRestoreIndices($0) }) {
        XCTAssertEqual($0 as? IOSVaultFailure, expected)
      }
      XCTAssertTrue(try XCTUnwrap(native.restoreInput).allSatisfy { $0 == 0 })
      XCTAssertEqual(session.selectedCount, 0)
      XCTAssertFalse(session.readyForConfirmation)
    }
    let native = RecoveryFaultNative(); native.restoreStatus = 1
    let session = try IOSRecoverySession(mode: .restore, native: native)
    defer { _ = session.close() }
    XCTAssertThrowsError(try submitted.withUnsafeBufferPointer { try session.adoptRestoreIndices($0) }) {
      XCTAssertEqual($0 as? IOSVaultFailure, .corrupt)
    }
    XCTAssertTrue(session.readyForConfirmation)
    try session.restartRestore()
    XCTAssertTrue(try XCTUnwrap(native.restoreInput).allSatisfy { $0 == 0 })
  }

  func testQuizOptionsPacketUsesTheExactPublishedNativeLayout() throws {
    let native = RecoveryFaultNative(); native.publicDisplay = true
    let session = try IOSRecoverySession(mode: .create, native: native)
    defer { _ = session.close() }
    try session.beginQuiz()
    XCTAssertEqual(session.quizIndex, 0)
    XCTAssertEqual(session.quizTriesLeft, 3)
    XCTAssertEqual(Set((0..<5).compactMap { session.quizOption($0)?.first }).count, 5)
    XCTAssertNil(session.quizOption(-1))
    XCTAssertNil(session.quizOption(5))
    XCTAssertNil(try session.wordIndex(at: 0))
  }

  func testQuizOptionsAreRetiredWhenClosing() throws {
    let native = RecoveryFaultNative(); native.publicDisplay = true
    let session = try IOSRecoverySession(mode: .create, native: native)
    try session.beginQuiz()
    XCTAssertNotNil(session.quizOption(0))
    XCTAssertNil(try session.wordIndex(at: 0))
    XCTAssertThrowsError(try session.replacePrefix("abandon"))
    XCTAssertNoThrow(try session.close().get())
    XCTAssertNil(session.quizOption(0))
    XCTAssertNil(session.quizIndex)
    XCTAssertEqual(native.aborts, 1)
    XCTAssertEqual(native.resets, 0)
  }

  func testExhaustedQuizClosePreservesReplacementDraft() throws {
    let native = RecoveryFaultNative(); native.publicDisplay = true
    let session = try IOSRecoverySession(mode: .create, native: native)
    try session.beginQuiz()
    for _ in 0..<3 { try session.chooseQuiz(generation: session.quizGeneration, position: 1) }
    XCTAssertEqual(session.phase, .confirmationExhausted)
    XCTAssertNoThrow(try session.close().get())
    let replacement = vault_custody_create()
    XCTAssertEqual(replacement.status, 0)
    defer { XCTAssertEqual(vault_custody_abort(replacement.lease), 0) }
    XCTAssertNoThrow(try session.close().get())
    let words = vault_custody_words(replacement.lease)
    defer { vault_mobile_free(words.response) }
    XCTAssertEqual(words.status, 0)
    XCTAssertEqual(native.aborts, 1)
    XCTAssertEqual(native.resets, 0)
  }

  func testBackupMismatchRetainsDraftAndOnlyAllNativeChoicesEnableOneSave() throws {
    let native = RecoveryFaultNative(); native.publicDisplay = true
    let session = try IOSRecoverySession(mode: .create, native: native)
    defer { _ = session.close() }
    try session.beginQuiz()
    let generation = session.quizGeneration
    let oldOptions = Set((1..<5).compactMap(session.quizOption))
    try session.chooseQuiz(generation: generation, position: 1)
    XCTAssertEqual(session.quizIndex, 0)
    XCTAssertEqual(session.quizTriesLeft, 2)
    XCTAssertTrue(session.quizWrong)
    XCTAssertEqual(oldOptions, Set((1..<5).compactMap(session.quizOption)))
    try session.chooseQuiz(generation: generation, position: 0)
    XCTAssertEqual(native.confirmationChecks, 1)
    for _ in 0..<23 { try session.chooseQuiz(generation: session.quizGeneration, position: 0) }
    XCTAssertEqual(session.quizIndex, 23)
    XCTAssertThrowsError(try session.commit(confirmed: { _, _ in XCTFail(); return false },
                                            restored: { _ in XCTFail(); return false }))
    try session.chooseQuiz(generation: session.quizGeneration, position: 0)
    XCTAssertEqual(session.phase, .backupConfirmed)
    XCTAssertEqual(session.quizTriesLeft, 2)
    XCTAssertEqual(native.creates, 1)
    var saves = 0
    XCTAssertTrue(try session.commit(confirmed: { token, answers in
      XCTAssertTrue(answers.isEmpty)
      XCTAssertEqual(vault_custody_abort(token), 0)
      saves += 1
      return true
    }, restored: { _ in XCTFail(); return false }))
    XCTAssertThrowsError(try session.commit(confirmed: { _, _ in XCTFail(); return false },
                                            restored: { _ in XCTFail(); return false }))
    XCTAssertEqual(saves, 1)
  }

  func testTransientQuizResumeRefreshesGenerationWithoutReplayingAnswerOrRefundingTries() throws {
    let native = RecoveryFaultNative(); native.publicDisplay = true
    let session = try IOSRecoverySession(mode: .create, native: native)
    defer { _ = session.close() }
    try session.beginQuiz()
    let old = session.quizGeneration
    let choices = Set((0..<5).compactMap(session.quizOption))
    try session.chooseQuiz(generation: old, position: 1)
    session.discardDisplayChoices()
    try session.resumeDisplay()
    XCTAssertEqual(Set((0..<5).compactMap(session.quizOption)), choices)
    XCTAssertEqual(session.quizTriesLeft, 2)
    XCTAssertEqual(session.quizIndex, 0)
    XCTAssertGreaterThan(session.quizGeneration, old)
    XCTAssertEqual(native.confirmationChecks, 1)
    try session.chooseQuiz(generation: old, position: 0)
    XCTAssertEqual(native.confirmationChecks, 1)
    try session.chooseQuiz(generation: session.quizGeneration, position: 0)
    session.discardDisplayChoices()
    try session.resumeDisplay()
    XCTAssertEqual(session.quizIndex, 1)
    XCTAssertEqual(session.quizTriesLeft, 2)
    XCTAssertEqual(native.confirmationChecks, 2)
  }

  func testExhaustedQuizShowsTheSameWordsBeforeASeparateAcknowledgment() throws {
    let native = RecoveryFaultNative(); native.publicDisplay = true
    let session = try IOSRecoverySession(mode: .create, native: native)
    defer { _ = session.close() }
    let original = try (0..<24).map { try session.wordIndex(at: $0) }
    try session.beginQuiz()
    for _ in 0..<3 { try session.chooseQuiz(generation: session.quizGeneration, position: 1) }
    XCTAssertEqual(session.phase, .confirmationExhausted)
    XCTAssertEqual(session.quizTriesLeft, 0)
    XCTAssertThrowsError(try session.commit(confirmed: { _, _ in XCTFail(); return false },
                                            restored: { _ in XCTFail(); return false }))
    XCTAssertNil(session.quizOption(0))
    XCTAssertEqual(native.aborts, 0)
    let exhausted = session.quizGeneration
    try session.returnToQuizWords()
    XCTAssertEqual(try (0..<24).map { try session.wordIndex(at: $0) }, original)
    XCTAssertEqual(native.creates, 1)
    XCTAssertEqual(session.phase, .revealing)
    try session.beginQuiz()
    XCTAssertEqual(session.quizIndex, 0)
    XCTAssertEqual(session.quizTriesLeft, 3)
    XCTAssertGreaterThan(session.quizGeneration, exhausted)
  }

  func testQuizFailureClosesExactDraftRatherThanEnablingSave() throws {
    let native = RecoveryFaultNative(); native.publicDisplay = true
    let session = try IOSRecoverySession(mode: .create, native: native)
    try session.beginQuiz()
    native.quizFailure = .native
    XCTAssertThrowsError(try session.chooseQuiz(generation: session.quizGeneration, position: 0))
    XCTAssertEqual(session.phase, .closed)
    XCTAssertNil(session.quizOption(0))
    XCTAssertEqual(native.aborts, 1)
    XCTAssertEqual(native.resets, 0)
    XCTAssertNoThrow(try session.close().get())
    XCTAssertEqual(native.aborts, 1)
  }

  func testLateQuizResultCannotReviveClosedEditorOrResetReplacement() throws {
    let native = RecoveryFaultNative(); native.publicDisplay = true
    let session = try IOSRecoverySession(mode: .create, native: native)
    try session.beginQuiz()
    var replacement: VaultNativeLeaseResult?
    native.beforeConfirmationReturn = {
      if case .failure = session.close() { XCTFail("Expected exact quiz cleanup") }
      replacement = vault_custody_create()
      XCTAssertEqual(replacement?.status, 0)
    }
    XCTAssertThrowsError(try session.chooseQuiz(generation: session.quizGeneration, position: 0)) {
      XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
    }
    XCTAssertEqual(session.phase, .closed)
    XCTAssertNil(session.quizOption(0))
    XCTAssertEqual(native.resets, 0)
    let fresh = try XCTUnwrap(replacement)
    defer { XCTAssertEqual(vault_custody_abort(fresh.lease), 0) }
    let words = vault_custody_words(fresh.lease)
    defer { vault_mobile_free(words.response) }
    XCTAssertEqual(words.status, 0)
  }

  func testNativeScrollEdgesFollowOverflowAndKeyboardInsets() throws {
    try onMain {
      let scroll = IOSNativeOverflowScrollView(frame: CGRect(x: 0, y: 0, width: 320, height: 300))
      scroll.contentInsetAdjustmentBehavior = .never
      scroll.contentSize = CGSize(width: 320, height: 900)
      func edges() -> [UIView] {
        scroll.setNeedsLayout(); scroll.layoutIfNeeded()
        return scroll.subviews.filter { $0.layer is CAGradientLayer }.sorted { $0.frame.minY < $1.frame.minY }
      }
      var paint = edges(); XCTAssertEqual(paint.count, 2)
      XCTAssertTrue(paint[0].isHidden); XCTAssertFalse(paint[1].isHidden)
      XCTAssertEqual(paint[0].frame.height, 24); XCTAssertEqual(paint[1].frame.height, 32)
      scroll.contentOffset.y = 200; paint = edges()
      XCTAssertFalse(paint[0].isHidden); XCTAssertFalse(paint[1].isHidden)
      XCTAssertEqual(paint[0].frame.minY, scroll.bounds.minY)
      XCTAssertEqual(paint[1].frame.maxY, scroll.bounds.maxY)
      scroll.contentOffset.y = 600; paint = edges()
      XCTAssertFalse(paint[0].isHidden); XCTAssertTrue(paint[1].isHidden)
      scroll.contentOffset = .zero; scroll.contentInset.bottom = 100; paint = edges()
      XCTAssertEqual(paint[1].frame.maxY, scroll.bounds.maxY - 100,
        "The bottom edge stays above the keyboard-covered inset")
      scroll.contentInset = .zero; scroll.contentSize.height = 300; paint = edges()
      XCTAssertTrue(paint.allSatisfy(\.isHidden))
    }
  }

  func testNativeScrollEdgeDoesNotCoverFocusedInputOrMoveFocus() throws {
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
      let previous = scene.windows.first { $0.isKeyWindow }, window = UIWindow(windowScene: scene)
      let controller = UIViewController(); window.rootViewController = controller; window.makeKeyAndVisible()
      defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
      let scroll = IOSNativeOverflowScrollView(frame: CGRect(x: 0, y: 80, width: 320, height: 300))
      scroll.contentInsetAdjustmentBehavior = .never; scroll.contentSize = CGSize(width: 320, height: 900)
      controller.view.addSubview(scroll)
      let input = UITextField(frame: CGRect(x: 16, y: 260, width: 288, height: 40))
      input.isSecureTextEntry = true; scroll.addSubview(input)
      XCTAssertTrue(input.becomeFirstResponder())
      scroll.setNeedsLayout(); scroll.layoutIfNeeded()
      let edges = scroll.subviews.filter { $0.layer is CAGradientLayer }.sorted { $0.frame.minY < $1.frame.minY }
      XCTAssertEqual(edges.count, 2); XCTAssertTrue(edges[1].isHidden)
      XCTAssertTrue(input.isFirstResponder, "Painting must not move or retire input focus")
      input.resignFirstResponder(); scroll.setNeedsLayout(); scroll.layoutIfNeeded()
      XCTAssertFalse(edges[1].isHidden)
    }
  }

  func testNativeScrollEdgesArePassiveThemePaintWithoutContentCopies() throws {
    try onMain {
      let scroll = IOSNativeOverflowScrollView(frame: CGRect(x: 0, y: 0, width: 320, height: 300))
      scroll.contentInsetAdjustmentBehavior = .never
      scroll.contentSize = CGSize(width: 320, height: 900); scroll.contentOffset.y = 150
      XCTAssertFalse(scroll.showsVerticalScrollIndicator); XCTAssertFalse(scroll.showsHorizontalScrollIndicator)
      for style in [UIUserInterfaceStyle.light, .dark] {
        scroll.overrideUserInterfaceStyle = style; scroll.setNeedsLayout(); scroll.layoutIfNeeded()
        let edges = scroll.subviews.filter { $0.layer is CAGradientLayer }.sorted { $0.frame.minY < $1.frame.minY }
        for edge in edges {
          XCTAssertFalse(edge.isUserInteractionEnabled); XCTAssertFalse(edge.isAccessibilityElement)
          XCTAssertTrue(edge.accessibilityElementsHidden); XCTAssertFalse(edge.layer.shouldRasterize)
          XCTAssertNil(edge.layer.contents); XCTAssertNil(edge.layer.mask)
        }
        let top = edges[0].layer as! CAGradientLayer
        let colors = try XCTUnwrap(top.colors as? [CGColor])
        XCTAssertEqual(UIColor(cgColor: colors[0]), IOSRecoveryStyle.ground.resolvedColor(with: scroll.traitCollection))
        XCTAssertEqual(colors[1].alpha, 0)
        XCTAssertNil(scroll.delegate)
      }
    }
  }

  func testNativeVaultIconsLoadApprovedTemplateAssets() {
    XCTAssertEqual(IOSVaultIcon.allCases.map(\.rawValue),
      ["close", "chevron_right"])
    for icon in IOSVaultIcon.allCases {
      XCTAssertFalse(icon.image.isSymbolImage, "\(icon.rawValue) must not fall back to an SF Symbol")
      XCTAssertEqual(icon.image.renderingMode, .alwaysTemplate)
      XCTAssertEqual(icon.image.size, CGSize(width: 24, height: 24))
    }
  }

  func testNativeHeaderCloseUsesApprovedAssetAndPreservesAction() throws {
    try onMain {
      let button = UIButton(type: .custom); button.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
      var callbacks = 0
      button.addAction(UIAction { _ in callbacks += 1 }, for: .touchUpInside)
      IOSRecoveryStyle.configureCloseButton(button); button.layoutIfNeeded()
      let image = try XCTUnwrap(button.image(for: .normal))
      XCTAssertEqual(image.size, CGSize(width: 24, height: 24))
      XCTAssertFalse(image.isSymbolImage); XCTAssertEqual(image.renderingMode, .alwaysTemplate)
      XCTAssertEqual(button.backgroundColor, .clear)
      XCTAssertEqual(button.bounds.size, CGSize(width: 44, height: 44))
      XCTAssertEqual(button.imageView?.bounds.size, CGSize(width: 24, height: 24))
      XCTAssertEqual(button.imageView?.contentMode, .scaleAspectFit)
      for style in [UIUserInterfaceStyle.light, .dark] {
        button.overrideUserInterfaceStyle = style
        XCTAssertEqual(button.tintColor.resolvedColor(with: button.traitCollection),
          IOSRecoveryStyle.buttonFill.resolvedColor(with: button.traitCollection))
      }
      button.sendActions(for: .touchUpInside); XCTAssertEqual(callbacks, 1)
    }
  }

  // Native presentation tests still exercise the bundled font fixtures; the
  // Flutter-owned product screens no longer register fonts through UIKit.
  private func registerFixtureFonts() throws {
    for name in ["Geist-Regular", "Geist-Medium", "Geist-SemiBold", "GeistMono-Regular",
                 IOSRecoveryStyle.serifPostScriptName] {
      if UIFont(name: name, size: 16) != nil { continue }
      let frameworks = try XCTUnwrap(Bundle.main.privateFrameworksURL)
      let bundle = try XCTUnwrap(Bundle(url: frameworks.appendingPathComponent("App.framework")))
      let url = try XCTUnwrap(bundle.url(
        forResource: name, withExtension: "ttf", subdirectory: "flutter_assets/assets/fonts"))
      CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
      _ = try XCTUnwrap(UIFont(name: name, size: 16))
    }
  }

  func testOnlyYoungSerifMediumRegistersBundledFontWithLiningFigures() throws {
    try registerFixtureFonts()
    let frameworks = try XCTUnwrap(Bundle.main.privateFrameworksURL)
    let bundle = try XCTUnwrap(Bundle(url: frameworks.appendingPathComponent("App.framework")))
    let url = try XCTUnwrap(bundle.url(
      forResource: "YoungSerif-Medium", withExtension: "ttf",
      subdirectory: "flutter_assets/assets/fonts"))
    let data = try Data(contentsOf: url)
    XCTAssertEqual(data.count, 280128)
    XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
      "f9e187cffb65be6295fd52653890f83b1983a47196df8e4c2ffaddefed8aec29")

    let uiFont = IOSRecoveryStyle.serif(24)
    XCTAssertEqual(uiFont.fontName, "YoungSerif-Medium")
    let font = CTFontCreateWithName(uiFont.fontName as CFString, uiFont.pointSize, nil)
    XCTAssertEqual(CTFontCopyPostScriptName(font) as String, "YoungSerif-Medium")
    XCTAssertTrue((CTFontCopyName(font, kCTFontVersionNameKey) as String?)?.contains("6.002") == true)
    let registeredUrl = try XCTUnwrap(CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL)
    XCTAssertEqual(try Data(contentsOf: registeredUrl), data,
      "The actual native lookup must use the pinned bundled Medium font, not a fallback")

    let settings = try XCTUnwrap(
      uiFont.fontDescriptor.fontAttributes[.featureSettings]
        as? [[UIFontDescriptor.FeatureKey: Any]])
    XCTAssertTrue(settings.contains { setting in
      (setting[.type] as? NSNumber)?.intValue == kNumberCaseType
        && (setting[.selector] as? NSNumber)?.intValue == kUpperCaseNumbersSelector
    })

    func glyphs(_ value: String, font: UIFont) -> [CGGlyph] {
      let line = CTLineCreateWithAttributedString(
        NSAttributedString(string: value, attributes: [.font: font]))
      return (CTLineGetGlyphRuns(line) as! [CTRun]).flatMap { run in
        let count = CTRunGetGlyphCount(run)
        var result = [CGGlyph](repeating: 0, count: count)
        CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &result)
        return result
      }
    }
    let defaultMedium = try XCTUnwrap(UIFont(name: "YoungSerif-Medium", size: 28))
    XCTAssertNotEqual(glyphs("0", font: uiFont), glyphs("0", font: defaultMedium),
      "The selected number-case feature must resolve the font's distinct lining zero")
    XCTAssertNotEqual(glyphs("0", font: uiFont), glyphs("o", font: uiFont),
      "The lining zero must stay distinct from lowercase o")
  }

  #if VAULT_NATIVE_POLISH_CAPTURE

  #endif

  func testDisabledConfirmBackupButtonUsesDedicatedSurfaceWithoutOpacityFade() throws {
    try registerFixtureFonts()
    onMain {
      let button = IOSRecoveryButton(title: "Confirm backup", filled: true)
      button.isEnabled = false
      // Exercise the handler UIKit installs for a state change; invoking the
      // subclass override point directly does not call this handler.
      button.configurationUpdateHandler?(button)
      XCTAssertEqual(button.alpha, 1)
      XCTAssertEqual(button.configuration?.baseForegroundColor?.resolvedColor(with: button.traitCollection),
                     IOSRecoveryStyle.secondary.resolvedColor(with: button.traitCollection))
      XCTAssertEqual(button.configuration?.background.backgroundColor?.resolvedColor(with: button.traitCollection),
                     IOSRecoveryStyle.disabledFill.resolvedColor(with: button.traitCollection))
    }
  }

  func testSeedPhraseContinueUsesExactHeldFillAndLegibleInkInBothAppearances() throws {
    try registerFixtureFonts()
    try onMain {
      for style in [UIUserInterfaceStyle.light, .dark] {
        let button = IOSRecoveryButton(title: IOSNativeCopy.wroteAllRecoveryWords, filled: true)
        button.overrideUserInterfaceStyle = style
        button.isHighlighted = true
        button.configurationUpdateHandler?(button)
        let traits = button.traitCollection
        XCTAssertEqual(
          button.configuration?.background.backgroundColor?.resolvedColor(with: traits),
          UIColor(red: 0x86 / 255, green: 0x2D / 255, blue: 0x4E / 255, alpha: 1))
        XCTAssertEqual(
          button.configuration?.baseForegroundColor?.resolvedColor(with: traits),
          UIColor.white)
      }
    }
  }

  #if VAULT_NATIVE_POLISH_CAPTURE

  func testNativePublicCopyKeepsScaledFixedLineHeights() throws {
    try onMain {
      try self.registerFixtureFonts()
      for (size, line) in [(CGFloat(15), CGFloat(22)), (14, 21), (14, 20)] {
        let label = IOSNativeTextLabel(size: size, lineHeight: line)
        label.text = "Your 24 words plus an extra word open a hidden vault. The extra word isn't stored, and a typo opens an empty vault."
        for category in [UIContentSizeCategory.large, .accessibilityLarge] {
          let traits = UITraitCollection(preferredContentSizeCategory: category)
          label.font = IOSRecoveryStyle.font(size, "Regular", compatibleWith: traits)
          _ = label.sizeThatFits(CGSize(width: 288, height: 2000))
          let paragraph = label.attributedText?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
          XCTAssertEqual(paragraph?.maximumLineHeight ?? 0, label.font.pointSize * line / size, accuracy: 0.01)
          XCTAssertEqual(label.attributedText?.string, "Your 24 words plus an extra word open a hidden vault. The extra word isn't stored, and a typo opens an empty vault.")
        }
      }
    }
  }

  func testPolishRoundOneCredentialAvailability() throws {
    var observations: [[String: Any]] = []
    for reason in ["Unlock Vizor Vault.", "Sign the reviewed transaction.",
                   "Unlock your wallet.", "Confirm your device passcode to keep QR screens open",
                   "Authenticate to view your recovery words.", "Confirm your device passcode to remove this vault"] {
      let done = expectation(description: "actual passcode-only API completion")
      let context = LAContext()
      let control = try XCTUnwrap(SecAccessControlCreateWithFlags(nil,
        kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .devicePasscode, nil))
      context.evaluateAccessControl(control, operation: .useItem, localizedReason: reason) { accepted, error in
        let error = error as NSError?
        observations.append(["reason": reason, "accepted": accepted, "domain": error?.domain ?? "",
                             "code": error?.code ?? 0, "description": error?.localizedDescription ?? ""])
        done.fulfill()
      }
      wait(for: [done], timeout: 10)
      context.invalidate()
    }
    let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: observations, options: [.sortedKeys]), uniformTypeIdentifier: "public.json")
    attachment.name = "polish-ios-credential-availability.json"; attachment.lifetime = .keepAlways; add(attachment)
  }
  #endif

  func testRecoveryButtonRecalculatesConfigurationTypographyAndHeightForDynamicType() throws {
    try registerFixtureFonts()
    let scene = try waitForForegroundScene()
    struct Measurement { let font: CGFloat; let height: CGFloat }
    for (style, suffix) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
      let (large, accessibility): (Measurement, Measurement) = try onMain {
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 480)
        let host = UIViewController()
        let content = UIViewController()
        window.rootViewController = host
        host.addChild(content)
        host.view.addSubview(content.view)
        content.view.frame = window.bounds
        content.didMove(toParent: host)
        window.makeKeyAndVisible()
        defer {
          content.willMove(toParent: nil)
          content.view.removeFromSuperview()
          content.removeFromParent()
          window.isHidden = true
          previousKeyWindow?.makeKey()
        }

        let surface = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 104))
        surface.backgroundColor = IOSRecoveryStyle.ground
        content.view.addSubview(surface)
        let button = IOSRecoveryButton(title: "I've written all 24 recovery words", filled: true)
        button.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(button)
        NSLayoutConstraint.activate([
          button.topAnchor.constraint(equalTo: surface.topAnchor, constant: 24),
          button.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 24),
          button.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -24),
          button.heightAnchor.constraint(greaterThanOrEqualToConstant: 56),
        ])

        func apply(_ category: UIContentSizeCategory, name: String) -> Measurement {
          host.setOverrideTraitCollection(UITraitCollection(traitsFrom: [
            UITraitCollection(preferredContentSizeCategory: category),
            UITraitCollection(userInterfaceStyle: style),
          ]), forChild: content)
          host.view.setNeedsLayout(); host.view.layoutIfNeeded()
          button.setNeedsLayout(); button.layoutIfNeeded()
          let size = button.systemLayoutSizeFitting(
            CGSize(width: 272, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
          surface.frame.size.height = max(104, ceil(size.height) + 48)
          host.view.setNeedsLayout(); host.view.layoutIfNeeded()
          let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in
            surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true)
          }
          let attachment = XCTAttachment(image: image)
          attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
          return Measurement(font: button.titleLabel!.font.pointSize, height: button.bounds.height)
        }

        let large = apply(.large, name: "native-button-large-\(suffix)-320.png")
        let accessibility = apply(.accessibilityExtraExtraExtraLarge,
          name: "native-button-accessibility-xxxl-\(suffix)-320.png")
        return (large, accessibility)
      }
      XCTAssertGreaterThan(accessibility.font, large.font)
      XCTAssertGreaterThan(accessibility.height, large.height)
      XCTAssertGreaterThanOrEqual(large.height, 56)
    }
  }

  func testRecoveryLaunchRejectsExpansionWrongPlatformAndNonintegerVersion() throws {
    let request: [String: Any] = ["version": 1, "id": String(repeating: "a", count: 64),
      "mode": "restore", "profile": "ios-keychain-device-passcode"]
    XCTAssertEqual(IOSSetupFlowRequest.parse("beginSetupFlow", request)?.mode, .restore)
    XCTAssertEqual(IOSSetupFlowRequest.parse("beginSetupFlow",
      request.merging(["mode": "create"]) { _, new in new })?.mode, .create)
    for change in [["version": true], ["version": 1.0], ["version": 2], ["mode": "createDice"],
                   ["profile": "ios-keychain-user-presence"], ["profile": "android-strongbox"],
                   ["profile": "software"], ["words": Data()]] as [[String: Any]] {
      XCTAssertNil(IOSSetupFlowRequest.parse("beginSetupFlow", request.merging(change) { _, new in new }))
    }
    for invalid: Any? in [nil, Data(), [:], ["version": 1, "mode": "restore"]] {
      XCTAssertNil(IOSSetupFlowRequest.parse("beginSetupFlow", invalid))
    }
  }

  func testRecoveryLaunchStatusDoesNotConvertFaultsToCancellation() {
    onMain {
      for failure: IOSVaultFailure in [.inactive, .busy, .expired, .denied, .unavailable,
                                      .alreadyExists, .missing, .corrupt, .storage, .native] {
        let owner = IOSSetupFlowOwner(work: testSetupPrivateWork(), id: String(repeating: "a", count: 64), generation: 1, mode: .restore,
          capability: IOSVaultBiometrics.setupCapability(), start: { _, _, _ in },
          continueBackup: { _ in XCTFail() }, cancel: {})
        owner.settle(.failure(failure))
        XCTAssertEqual(owner.snapshot["phase"] as? String, "failed")
        XCTAssertNotNil(owner.snapshot["code"])
      }
    }
  }

  override func setUp() { super.setUp(); XCTAssertTrue(IOSNativeOwner.reset()) }
  override func tearDown() { XCTAssertTrue(IOSNativeOwner.reset()); super.tearDown() }

  func testGeneratedDraftShowsOnlyBoundedIndividualWordsAndClosesOnce() throws {
    let native = RecoveryFaultNative()
    let session = try IOSRecoverySession(mode: .create, native: native)
    XCTAssertEqual(session.phase, .revealing)
    XCTAssertEqual(session.selectedCount, 24)
    for position in 0..<24 { XCTAssertTrue((0..<2048).contains(try XCTUnwrap(session.wordIndex(at: position)))) }
    XCTAssertNil(try session.wordIndex(at: 24))
    XCTAssertNoThrow(try session.close().get())
    XCTAssertNoThrow(try session.close().get())
    XCTAssertEqual(native.aborts, 1)
    XCTAssertEqual(session.selectedCount, 0)
    XCTAssertThrowsError(try session.wordIndex(at: 0))
  }

  func testCreateInputHasNoElapsedTimeExpiry() throws {
    var time: TimeInterval = 100
    let session = try IOSRecoverySession(mode: .create, now: { time })
    time = 10_000
    XCTAssertNotNil(try session.wordIndex(at: 0))
    XCTAssertNoThrow(try session.close().get())
  }

  func testRestoreSkipsBackupChallengeAndRemainsUntimedUntilSubmit() throws {
    var time: TimeInterval = 100
    let session = try IOSRecoverySession(mode: .restore, now: { time })
    for _ in 0..<23 { try enterWord(session, "abandon"); time += 10 }
    try enterWord(session, "art")
    XCTAssertEqual(try session.wordIndex(at: 23), 102)
    try session.beginConfirmation()
    XCTAssertNil(session.quizIndex)
    XCTAssertNil(try session.wordIndex(at: 0))
    XCTAssertEqual(session.phase, .readyToProtect)
    time += 10_000
    XCTAssertNoThrow(try session.requireLive())
    XCTAssertEqual(session.phase, .readyToProtect)
    XCTAssertNoThrow(try session.close().get())
  }

  func testInvalidChecksumRetainsWordsUntilStartOver() throws {
    let session = try IOSRecoverySession(mode: .restore)
    for _ in 0..<24 { try enterWord(session, "abandon") }
    XCTAssertThrowsError(try session.beginConfirmation()) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
    XCTAssertTrue(session.readyForConfirmation)
    XCTAssertEqual(session.selectedCount, 24)
    XCTAssertEqual(try session.wordIndex(at: 23), 0)
    try session.restartRestore()
    XCTAssertEqual(try session.inputPosition(), 0)
    XCTAssertEqual(session.selectedCount, 0)
    XCTAssertEqual(session.prefixLength, 0)
    XCTAssertNil(try session.wordIndex(at: 23))
    try restoreWords(session)
    try session.beginConfirmation()
    XCTAssertEqual(session.phase, .readyToProtect)
    XCTAssertThrowsError(try session.restartRestore())
    XCTAssertNoThrow(try session.close().get())
  }

  func testInputPrefixIsBoundedAndDeletionClearsSelectedWords() throws {
    let session = try IOSRecoverySession(mode: .restore)
    for _ in 0..<20 { try session.type(97) }
    XCTAssertEqual(session.prefixLength, 8)
    XCTAssertEqual(try session.prefixText(), "aaaaaaaa")
    for _ in 0..<8 { try session.eraseLast() }
    XCTAssertEqual(session.prefixLength, 0)
    try enterWord(session, "abandon")
    try session.eraseLast()
    XCTAssertEqual(session.selectedCount, 0)
    XCTAssertNil(try session.wordIndex(at: 0))
    XCTAssertNoThrow(try session.close().get())
  }

  func testOldEntryCanCreateAndCommitDraftAfterFormerInputDeadline() throws {
    var time: TimeInterval = 100
    let native = RecoveryFaultNative()
    let session = try IOSRecoverySession(mode: .restore, native: native, now: { time })
    try restoreWords(session)
    time = 400
    XCTAssertNoThrow(try session.beginConfirmation())
    XCTAssertEqual(native.aborts, 0)
    XCTAssertEqual(session.phase, .readyToProtect)
    var accepted = false
    XCTAssertTrue(try session.commit(confirmed: { _, _ in accepted = true; return true },
                                     restored: { _ in
                                       accepted = true
                                       return true
                                     }))
    XCTAssertTrue(accepted)
  }

  func testAcceptedNativeRestoreCompletionTransfersDraftAndErasesWordsOnAcceptance() throws {
    let native = RecoveryFaultNative()
    let session = try IOSRecoverySession(mode: .restore, native: native)
    try restoreWords(session)
    try session.beginConfirmation()
    let reads = native.wordReads
    XCTAssertTrue(try session.commit(confirmed: { _, _ in
      XCTFail("Restore must not use backup answers")
      return false
    }, restored: { token in
      let result = vault_custody_complete_restore(token)
      defer { vault_mobile_free(result.response) }
      XCTAssertEqual(result.status, 0)
      XCTAssertEqual(result.response.len, 80)
      return result.status == 0
    }))
    XCTAssertEqual(session.phase, .committing)
    XCTAssertEqual(native.wordReads, reads, "Admission must not re-read the draft words")
    XCTAssertEqual(session.selectedCount, 0)
    XCTAssertTrue(session.testIndicesErased, "Accepted restore drafts keep no word indices")
    XCTAssertTrue(try (0..<24).allSatisfy { try session.wordIndex(at: $0) == nil },
      "Transferred draft words have no post-credential re-reveal path")
    XCTAssertNoThrow(try session.close().get())
    XCTAssertEqual(session.selectedCount, 0)
    XCTAssertEqual(native.aborts, 0)
  }

  func testAcceptedNativeCreateCompletionErasesWordsOnAcceptance() throws {
    let native = RecoveryFaultNative()
    native.publicDisplay = true
    let session = try IOSRecoverySession(mode: .create, native: native)
    let original = try (0..<24).map { try XCTUnwrap(session.wordIndex(at: $0)) }
    try session.beginQuiz()
    try finishPublicQuiz(session)
    XCTAssertEqual(session.phase, .backupConfirmed)
    let reads = native.wordReads
    XCTAssertTrue(try session.commit(confirmed: { token, answers in
      XCTAssertEqual(answers.count, 0)
      XCTAssertEqual(vault_custody_abort(token), 0)
      return true
    }, restored: { _ in
      XCTFail("Create must not use the restore admission path")
      return false
    }))
    XCTAssertEqual(session.phase, .committing)
    XCTAssertEqual(native.wordReads, reads, "Admission must not re-read the draft words")
    XCTAssertEqual(session.selectedCount, 0)
    XCTAssertTrue(session.testIndicesErased, "Accepted creation drafts keep no word indices")
    XCTAssertEqual(original.count, 24)
    XCTAssertTrue(try (0..<24).allSatisfy { try session.wordIndex(at: $0) == nil },
      "No word index is displayable after publication starts")
    XCTAssertNoThrow(try session.close().get())
    XCTAssertEqual(session.selectedCount, 0)
    XCTAssertEqual(native.aborts, 0)
  }

  func testRejectedNativeAdmissionRetainsExactDraftCleanupWithEditor() throws {
    let native = RecoveryFaultNative()
    let session = try IOSRecoverySession(mode: .restore, native: native)
    try restoreWords(session)
    try session.beginConfirmation()
    XCTAssertFalse(try session.commit(confirmed: { _, _ in XCTFail(); return false },
                                      restored: { _ in false }))
    XCTAssertEqual(session.phase, .closed)
    XCTAssertEqual(native.aborts, 1)
    XCTAssertEqual(native.resets, 0)
  }

  func testUnconfirmedAbortRequiresResetAndKeepsCleanupFailureTerminal() throws {
    let native = RecoveryFaultNative()
    native.abortStatus = 6
    native.resetSucceeds = false
    var faults = 0
    let session = try IOSRecoverySession(mode: .create, native: native, cleanupFailure: { faults += 1 })
    XCTAssertThrowsError(try session.close().get()) { XCTAssertEqual($0 as? IOSVaultFailure, .storage) }
    XCTAssertThrowsError(try session.close().get()) { XCTAssertEqual($0 as? IOSVaultFailure, .storage) }
    XCTAssertEqual(native.aborts, 1)
    XCTAssertEqual(native.resets, 1)
    XCTAssertEqual(faults, 1)
    XCTAssertEqual(session.selectedCount, 0)
  }

  func testFailedWordReadRetiresTheExactCreatedDraft() {
    let native = RecoveryFaultNative()
    native.failWords = true
    XCTAssertThrowsError(try IOSRecoverySession(mode: .create, native: native))
    XCTAssertEqual(native.aborts, 1)
  }

  func testRejectedSecondBeginPreservesTheExistingNativeDraft() throws {
    let first = try IOSRecoverySession(mode: .create)
    XCTAssertThrowsError(try IOSRecoverySession(mode: .create)) { XCTAssertEqual($0 as? IOSVaultFailure, .busy) }
    XCTAssertNoThrow(try first.beginQuiz())
    XCTAssertEqual(first.quizIndex, 0)
    XCTAssertNoThrow(try first.close().get())
  }

  func testLateCloseWithoutCurrentAdmissionCannotResetAReplacementDraft() throws {
    let first = try IOSRecoverySession(mode: .create)
    XCTAssertTrue(IOSNativeOwner.reset())
    let replacement = try IOSRecoverySession(mode: .create)
    XCTAssertThrowsError(try first.close().get()) { XCTAssertEqual($0 as? IOSVaultFailure, .storage) }
    XCTAssertNoThrow(try replacement.beginQuiz())
    XCTAssertEqual(replacement.quizIndex, 0)
    XCTAssertNoThrow(try replacement.close().get())
  }

  func testUnconfirmedMalformedSuccessImmediatelyErasesAndPermanentlyClosesRestoreInput() throws {
    let native = RecoveryFaultNative()
    native.zeroRestoreToken = true
    native.resetSucceeds = false
    var faults = 0
    let session = try IOSRecoverySession(mode: .restore, native: native, cleanupFailure: { faults += 1 })
    try restoreWords(session)
    XCTAssertThrowsError(try session.beginConfirmation()) { XCTAssertEqual($0 as? IOSVaultFailure, .storage) }
    XCTAssertEqual(session.phase, .closed)
    XCTAssertEqual(session.selectedCount, 0)
    XCTAssertThrowsError(try session.close().get()) { XCTAssertEqual($0 as? IOSVaultFailure, .storage) }
    XCTAssertThrowsError(try session.type(97))
    XCTAssertEqual(native.resets, 1)
    XCTAssertEqual(faults, 1)
  }

  func testSynchronousRejectedSubmissionCannotCancelAnotherCustodyOperation() throws {
    let session = try IOSRecoverySession(mode: .restore)
    try restoreWords(session); try session.beginConfirmation()
    let committer = ManualRecoveryCommitter(); committer.accept = false
    let submission = IOSRecoverySubmission(session: session, committer: committer)
    var callbacks = 0
    try submission.submit { result in
      self.assertFailure(result, .busy)
      submission.cancel { self.assertSuccess($0); callbacks += 1 }
    }
    XCTAssertEqual(callbacks, 1)
    XCTAssertEqual(committer.cancels, 0)
    XCTAssertEqual(session.phase, .closed)
  }

  func testAcceptedSubmissionAcknowledgesCancellationOnlyAfterOwnedCleanup() throws {
    var time: TimeInterval = 100
    let session = try IOSRecoverySession(mode: .restore, now: { time })
    try restoreWords(session); try session.beginConfirmation()
    let committer = ManualRecoveryCommitter()
    let submission = IOSRecoverySubmission(session: session, committer: committer, now: { time })
    time = 10_000
    try submission.submit { _ in XCTFail("Closing must suppress the late creation callback") }
    XCTAssertEqual(committer.deadline, 10_300)
    var closed = 0
    submission.cancel { self.assertSuccess($0); closed += 1 }
    submission.cancel { self.assertSuccess($0); closed += 1 }
    XCTAssertEqual(committer.cancels, 1)
    XCTAssertEqual(closed, 0)
    committer.submitted?(.success(()))
    XCTAssertEqual(closed, 0)
    committer.cleanup?(.success(()))
    XCTAssertEqual(closed, 2)
    XCTAssertEqual(session.phase, .closed)
  }

  func testNativeQuizKeepsVisibleSetupAwakeWithoutCountdownAndRestoresPriorPolicy() throws {
    // The setup parent owns Q's wake lifetime, including W release and feedback.
    try onMain {
      for prior in [false, true] {
        var disabled = prior
        let idle = IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 })
        let id = String(repeating: "e", count: 64)
        let flow = IOSSetupFlowOwner(work: testSetupPrivateWork(), id: id, generation: 1, mode: .create,
          capability: .init(presentation: .init(displayName: "Biometrics", systemImageName: "faceid"),
            availability: .noHardware), idle: idle,
          start: { _, _, _ in }, continueBackup: { _ in }, cancel: {})
        func request(_ revision: Int64, action: String? = nil) -> IOSSetupFlowRequest {
          var fields: [String: Any] = ["version": 1, "id": id, "generation": 1, "revision": revision]
          if let action { fields["action"] = action }
          else { fields["method"] = "pin"; fields["useBiometrics"] = false }
          return IOSSetupFlowRequest.parse("continueSetupFlow", fields)!
        }
        try flow.proceed(request(1)) { _ in }
        flow.presentBackup(.backupIntroduction)
        try flow.proceed(request(3, action: "revealWords")) { _ in }
        let words = IOSWordDisplayRequest(id: id, generation: 1, revision: 4)
        flow.deliveredWords(words)
        try flow.awaitTermination(IOSSetupFlowRequest.parse("awaitSetupTermination",
          ["version": 1, "id": id, "generation": 1])!) { _ in }
        try flow.beginQuizScope(words)
        XCTAssertTrue(disabled, "Hold begins before W's continued cleanup")
        flow.continuedWords(words)
        try flow.proceed(request(4, action: "beginQuiz")) { _ in }
        try flow.publishQuiz(.ready(round: 1, triesLeft: 3))
        for round in 1...24 {
          XCTAssertTrue(disabled, "Same parent scope survives every inter-read/feedback gap")
          let read = IOSWordDisplayRequest(id: id, generation: 1, revision: flow.revision, round: Int64(round))
          try flow.reserveQuizAnswer(read)
          XCTAssertTrue(disabled)
          try flow.publishQuiz(round == 24 ? .confirmed : .ready(round: round + 1, triesLeft: 3), advancing: true)
        }
        XCTAssertFalse(flow.quizScopeActive)
        XCTAssertEqual(disabled, prior, "Settled final advance restores the captured OS preference")
      }
    }
  }

  #if VAULT_NATIVE_POLISH_CAPTURE

  #endif

  #if VAULT_NATIVE_POLISH_CAPTURE

  #endif

  private func enterWord(_ session: IOSRecoverySession, _ word: String) throws {
    for letter in word.utf8 { try session.type(letter) }
    let index = try XCTUnwrap(session.dictionary.firstIndex(of: word))
    XCTAssertTrue(try session.candidates().contains(index))
    try session.select(index)
  }
  private func assertSuccess(_ result: Result<Void, IOSVaultFailure>, file: StaticString = #filePath, line: UInt = #line) {
    if case .failure(let error) = result { XCTFail("Unexpected recovery failure: \(error)", file: file, line: line) }
  }
  private func assertFailure(_ result: Result<Void, IOSVaultFailure>, _ expected: IOSVaultFailure,
                             file: StaticString = #filePath, line: UInt = #line) {
    switch result {
    case .failure(let error): XCTAssertEqual(error, expected, file: file, line: line)
    case .success: XCTFail("Expected a terminal recovery failure", file: file, line: line)
    }
  }
  private func restoreWords(_ session: IOSRecoverySession) throws {
    for _ in 0..<23 { try enterWord(session, "abandon") }
    try enterWord(session, "art")
  }
  private func waitForForegroundScene() throws -> UIWindowScene {
    var scene: UIWindowScene?
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      self.onMain {
        scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          .first { $0.activationState == .foregroundActive }
      }
      return scene != nil
    }, object: nil)
    wait(for: [ready], timeout: 8)
    return try XCTUnwrap(scene)
  }
  private func onMain<T>(_ action: () throws -> T) rethrows -> T {
    if Thread.isMainThread { return try action() }
    return try DispatchQueue.main.sync(execute: action)
  }
}

extension RecoveryTests {

}

extension RecoveryTests {

}
// RunnerTests access the owner through the same public native quiz ABI.
// Compare one dictionary index in borrowed buffers. Never retain or print words.
struct CreatedQuizProbe {
  let outcome: UInt8
  let index: UInt8
  let attempts: UInt8
  let generation: UInt64
  let correct: UInt8?
}

func checkedCreatedQuiz(
  _ token: VaultNativeToken, _ result: VaultNativeFinishResult
) throws -> CreatedQuizProbe {
  defer { vault_mobile_free(result.response) }
  XCTAssertEqual(result.status, 0)
  let bytes = UnsafeBufferPointer(
    start: try XCTUnwrap(result.response.data), count: result.response.len)
  guard bytes.count == 22, bytes[0] == 1, bytes[1] <= 4, bytes[2] < 24 else {
    throw NSError(domain: "PublicQuizProbePacket", code: 1)
  }
  let index = bytes[2]
  let generation = bytes[4..<12].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
  let correct: UInt8?
  if bytes[1] <= 2 {
    let words = vault_custody_words(token)
    defer { vault_mobile_free(words.response) }
    guard words.status == 0, words.response.len == 48 else {
      throw NSError(domain: "PublicQuizProbeDraft", code: 2)
    }
    let word = try XCTUnwrap(words.response.data).advanced(by: Int(index) * 2)
    correct = try XCTUnwrap((0..<5).first { option in
      let offset = 12 + option * 2
      return bytes[offset] == word[0] && bytes[offset + 1] == word[1]
    }.map(UInt8.init))
  } else {
    XCTAssertTrue(bytes[12...].allSatisfy { $0 == 0 })
    correct = nil
  }
  return CreatedQuizProbe(outcome: bytes[1], index: index, attempts: bytes[3],
    generation: generation, correct: correct)
}

func finishCreatedQuiz(
  _ token: VaultNativeToken, from state: CreatedQuizProbe? = nil
) throws {
  var active = try state ?? checkedCreatedQuiz(token, vault_custody_quiz_begin(token))
  for index in Int(active.index)..<24 {
    XCTAssertEqual(active.index, UInt8(index))
    let correct = try XCTUnwrap(active.correct)
    active = try checkedCreatedQuiz(token,
      vault_custody_quiz_choose(token, active.generation, correct))
    XCTAssertEqual(active.outcome, index == 23 ? 4 : 1)
  }
}

extension RecoveryTests {
  private func inputOwner(_ native: RecoveryFaultNative = RecoveryFaultNative(),
      committer: ManualRecoveryCommitter = ManualRecoveryCommitter(),
      work: IOSTestPrivateWork = IOSTestPrivateWork(),
      cleanupFailure: @escaping () -> Void = { XCTFail("Unexpected owner cleanup failure") },
      safe: @escaping () -> Bool = { true },
      transition: @escaping (IOSSetupBackupPhase, Bool) -> Void = { _, _ in },
      completion: @escaping (Result<Void, IOSVaultFailure>) -> Void = { _ in }) throws -> IOSRecoveryOwner {
    let owner = IOSRecoveryOwner(workEffects: IOSPrivateWorkEffects { _ in work }, mode: .restore, native: native, committer: committer,
      safe: safe, cleanupFailure: cleanupFailure, completion: completion)
    owner.configurePublicBackup(accepted: {}, transition: transition)
    try owner.start()
    return owner
  }

  private func submitPublicInput(_ owner: IOSRecoveryOwner, operation: String,
                                token: IOSWalletBytes, valid: Bool = true) throws -> Bool {
    var indices = [UInt8](repeating: 0, count: 48)
    if valid { indices[47] = 102 } // Explicit public BIP39 test vector.
    defer { indices.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return try token.withBytes { token in
      try indices.withUnsafeBufferPointer { try owner.submitInput(operation, token: token, indices: $0) }
    }
  }

  func testFlutterRestoreOwnerPublishesOnlyInputAndRetiresStaleCapabilities() throws {
    try onMain {
      var phases: [IOSSetupBackupPhase] = []
      let owner = try inputOwner(transition: { phases.append($0); XCTAssertFalse($1) })
      defer { owner.close() }
      XCTAssertEqual(phases, [.restoreInput])
      let first = try owner.beginInput(String(repeating: "1", count: 64))
      defer { first.erase() }
      XCTAssertThrowsError(try owner.beginInput(String(repeating: "2", count: 64)))
      XCTAssertTrue(try owner.cancelInput(String(repeating: "1", count: 64)))
      let second = try owner.beginInput(String(repeating: "2", count: 64))
      defer { second.erase() }
      XCTAssertFalse(try owner.cancelInput(String(repeating: "1", count: 64)))
      XCTAssertThrowsError(try submitPublicInput(owner, operation: String(repeating: "1", count: 64), token: first))
      XCTAssertTrue(try owner.cancelInput(String(repeating: "2", count: 64)))
    }
  }

  func testRestoreInputUnknownWorkEndCannotReportSuccessfulCancellation() throws {
    try onMain {
      let work = IOSTestPrivateWork()
      var faults = 0
      let owner = try inputOwner(work: work, cleanupFailure: { faults += 1 })
      defer { owner.close() }
      let operation = String(repeating: "1", count: 64)
      let token = try owner.beginInput(operation)
      defer { token.erase() }
      XCTAssertEqual(work.pending.count, 1)
      work.failEnd = true
      XCTAssertThrowsError(try owner.cancelInput(operation)) { XCTAssertEqual($0 as? IOSVaultFailure, .storage) }
      XCTAssertTrue(work.pending.isEmpty); XCTAssertTrue(work.faulted)
      XCTAssertEqual(faults, 1)
      XCTAssertFalse(try owner.cancelInput(operation))
    }
  }

  func testFlutterRestoreChecksumFailureWipesNativeInputAndRequiresFreshCapability() throws {
    try onMain {
      let committer = ManualRecoveryCommitter()
      let owner = try inputOwner(committer: committer)
      defer { owner.close() }
      let operation = String(repeating: "3", count: 64)
      let token = try owner.beginInput(operation)
      defer { token.erase() }
      XCTAssertFalse(try submitPublicInput(owner, operation: operation, token: token, valid: false))
      XCTAssertTrue(owner.restoreInputActive)
      XCTAssertEqual(committer.submissions, 0)
      XCTAssertThrowsError(try submitPublicInput(owner, operation: operation, token: token))
      let fresh = try owner.beginInput(String(repeating: "4", count: 64))
      fresh.erase()
    }
  }

  func testFlutterRestoreSubmitConsumesOnceAndCancellationWaitsForActualCleanup() throws {
    try onMain {
      let committer = ManualRecoveryCommitter()
      var terminal: Result<Void, IOSVaultFailure>?
      let owner = try inputOwner(committer: committer, completion: { terminal = $0 })
      let operation = String(repeating: "5", count: 64)
      let token = try owner.beginInput(operation)
      defer { token.erase() }
      XCTAssertTrue(try submitPublicInput(owner, operation: operation, token: token))
      XCTAssertEqual(committer.submissions, 1)
      XCTAssertFalse(owner.restoreInputActive)
      XCTAssertThrowsError(try submitPublicInput(owner, operation: operation, token: token))
      owner.interrupt()
      XCTAssertNil(terminal)
      XCTAssertEqual(committer.cancels, 1)
      committer.cleanup?(.success(()))
      assertFailure(try XCTUnwrap(terminal), .inactive)
      owner.close()
      XCTAssertEqual(committer.cancels, 1)
    }
  }

  func testFlutterRestoreDelaysSessionUntilExistingForegroundSafetyReturns() throws {
    try onMain {
      let committer = ManualRecoveryCommitter(); committer.holdsSetup = true
      var safe = true
      var phases: [IOSSetupBackupPhase] = []
      let owner = try inputOwner(committer: committer, safe: { safe }, transition: { phase, _ in phases.append(phase) })
      defer { owner.close() }
      safe = false
      committer.setupReady?(.success(()))
      XCTAssertFalse(owner.testHasRecoverySession)
      XCTAssertTrue(phases.isEmpty)
      safe = true; owner.resume()
      XCTAssertTrue(owner.testHasRecoverySession)
      XCTAssertEqual(phases, [.restoreInput])
      owner.resume()
      XCTAssertEqual(phases, [.restoreInput])
    }
  }

  func testFlutterRestoreSuspensionReleasesWakeUntilSafeLiveReturn() throws {
    try onMain {
      for prior in [false, true] {
        var disabled = prior
        var safe = true
        var phases: [IOSSetupBackupPhase] = []
        let owner = IOSRecoveryOwner(
          workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() },
          mode: .restore, native: RecoveryFaultNative(),
          committer: ManualRecoveryCommitter(), safe: { safe },
          cleanupFailure: { XCTFail("Unexpected cleanup failure") },
          idle: IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 })
        ) { _ in }
        owner.configurePublicBackup(accepted: {}, transition: { phase, _ in phases.append(phase) })
        defer { owner.close() }
        try owner.start()
        let operation = String(repeating: "9", count: 64)
        let token = try owner.beginInput(operation)
        defer { token.erase() }
        XCTAssertTrue(disabled)
        XCTAssertTrue(owner.restoreInputActive)

        owner.suspendDisplay()
        XCTAssertEqual(disabled, prior, "Inactive display must release only its own wake hold")
        XCTAssertTrue(owner.restoreInputActive)
        safe = false
        owner.resume()
        XCTAssertEqual(disabled, prior, "Unsafe return must not acquire a wake hold")
        safe = true
        owner.resume()
        XCTAssertTrue(disabled)
        XCTAssertEqual(phases, [.restoreInput], "Resume must retain the same input stage")
        XCTAssertTrue(try owner.cancelInput(operation))
        owner.close()
        XCTAssertEqual(disabled, prior)
        owner.resume()
        XCTAssertEqual(disabled, prior, "Closed input must not acquire a wake hold")
      }
    }
  }

  func testFlutterRestoreScreenshotKeepsInputWithConfirmedShield() throws {
    try onMain {
      var disabled = false
      var shielded = true
      var terminal: Result<Void, IOSVaultFailure>?
      let owner = IOSRecoveryOwner(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, mode: .restore, native: RecoveryFaultNative(),
        committer: ManualRecoveryCommitter(), screenshotShielded: { shielded }, safe: { true },
        cleanupFailure: { XCTFail() },
        idle: IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 })) { terminal = $0 }
      owner.configurePublicBackup(accepted: {}, transition: { _, _ in })
      try owner.start()
      NotificationCenter.default.post(name: UIApplication.userDidTakeScreenshotNotification, object: nil)
      XCTAssertNil(terminal)
      XCTAssertFalse(owner.closed)
      XCTAssertTrue(disabled)
      shielded = false
      NotificationCenter.default.post(name: UIApplication.userDidTakeScreenshotNotification, object: nil)
      assertFailure(try XCTUnwrap(terminal), .screenshotTaken)
    }
  }

  func testFlutterRestoreScreenshotInterruptsWithScreenshotCauseAndReleasesWake() throws {
    try onMain {
      var disabled = false
      var terminal: Result<Void, IOSVaultFailure>?
      let owner = IOSRecoveryOwner(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, mode: .restore, native: RecoveryFaultNative(),
        committer: ManualRecoveryCommitter(), safe: { true }, cleanupFailure: { XCTFail() },
        idle: IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 })) { terminal = $0 }
      owner.configurePublicBackup(accepted: {}, transition: { _, _ in })
      try owner.start()
      XCTAssertTrue(disabled)
      NotificationCenter.default.post(name: UIApplication.userDidTakeScreenshotNotification, object: nil)
      XCTAssertFalse(disabled)
      assertFailure(try XCTUnwrap(terminal), .screenshotTaken)
      XCTAssertTrue(owner.closed)
    }
  }
}

#if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
// setup busy capture gate tests begin
final class SetupBusyCaptureGateTests: XCTestCase {
  private func onMain<T>(_ action: () throws -> T) rethrows -> T {
    if Thread.isMainThread { return try action() }
    return try DispatchQueue.main.sync(execute: action)
  }

  func testAcceptedActualResultIsHeldUntilReleaseForBothCallbackOrders() {
    var held: [String] = []
    var delivered: [String] = []

    onMain {
      let normal = IOSSetupBusyCaptureResultGate<String>(budget: 1,
        onHeld: { held.append("normal") }, onExpired: { XCTFail("Unexpected expiration") },
        onDelivered: {}, completion: { delivered.append($0) })
      normal.resolveAdmission(true)
      normal.receive("normal actual")
      XCTAssertEqual(held, ["normal"])
      XCTAssertTrue(delivered.isEmpty)
      normal.release()
      XCTAssertEqual(delivered, ["normal actual"])

      let early = IOSSetupBusyCaptureResultGate<String>(budget: 1,
        onHeld: { held.append("early") }, onExpired: { XCTFail("Unexpected expiration") },
        onDelivered: {}, completion: { delivered.append($0) })
      early.receive("early actual")
      XCTAssertEqual(held, ["normal"])
      XCTAssertEqual(delivered, ["normal actual"])
      early.resolveAdmission(true)
      XCTAssertEqual(held, ["normal", "early"])
      XCTAssertEqual(delivered, ["normal actual"])
      early.release()
    }

    XCTAssertEqual(delivered, ["normal actual", "early actual"])
  }

  func testRejectedActualResultIsDeliveredImmediatelyWithoutHolding() {
    var held = 0
    var expired = 0
    var delivered: [String] = []

    onMain {
      let gate = IOSSetupBusyCaptureResultGate<String>(budget: 1,
        onHeld: { held += 1 }, onExpired: { expired += 1 },
        onDelivered: {}, completion: { delivered.append($0) })
      gate.receive("actual rejection")
      gate.resolveAdmission(false)
    }

    XCTAssertEqual(held, 0)
    XCTAssertEqual(expired, 0)
    XCTAssertEqual(delivered, ["actual rejection"])
  }

  func testReleaseBeforeResultAndAdmissionDoesNotManufactureAResult() {
    var delivered: [String] = []
    var receipts = 0

    onMain {
      let gate = IOSSetupBusyCaptureResultGate<String>(budget: 1,
        onHeld: { XCTFail("A pre-released result must not be held") },
        onExpired: { XCTFail("A pre-released gate must not expire") },
        onDelivered: { receipts += 1 }, completion: { delivered.append($0) })
      gate.release()
      XCTAssertTrue(delivered.isEmpty)
      XCTAssertEqual(receipts, 0)
      gate.receive("actual late result")
      XCTAssertTrue(delivered.isEmpty)
      XCTAssertEqual(receipts, 0)
      gate.resolveAdmission(true)
    }

    XCTAssertEqual(receipts, 1)
    XCTAssertEqual(delivered, ["actual late result"])
  }

  func testDuplicateActualResultsAreDeliveredExactlyOnce() {
    var receipts = 0
    var delivered: [String] = []

    onMain {
      let gate = IOSSetupBusyCaptureResultGate<String>(budget: 1,
        onHeld: {}, onExpired: { XCTFail("Unexpected expiration") },
        onDelivered: { receipts += 1 }, completion: { delivered.append($0) })
      gate.resolveAdmission(true)
      gate.receive("first actual result")
      gate.receive("duplicate before release")
      gate.release()
      gate.receive("duplicate after release")
      gate.release()
    }

    XCTAssertEqual(receipts, 1)
    XCTAssertEqual(delivered, ["first actual result"])
  }

  func testFiniteBudgetReleasesHeldActualValueExactlyOnce() {
    let expired = expectation(description: "finite gate budget expired")
    let completed = expectation(description: "held actual value delivered")
    var held = 0
    var receipts = 0
    var delivered: [String] = []
    var gate: IOSSetupBusyCaptureResultGate<String>!

    onMain {
      gate = IOSSetupBusyCaptureResultGate<String>(budget: 0.03,
        onHeld: { held += 1 }, onExpired: { expired.fulfill() },
        onDelivered: { receipts += 1 }, completion: {
          delivered.append($0)
          completed.fulfill()
        })
      gate.resolveAdmission(true)
      gate.receive("actual held value")
    }
    wait(for: [expired, completed], timeout: 1)
    onMain {
      gate.release()
      gate.receive("duplicate actual value")
    }

    XCTAssertEqual(held, 1)
    XCTAssertEqual(receipts, 1)
    XCTAssertEqual(delivered, ["actual held value"])
    gate = nil
  }

  func testBudgetExpirationBeforeActualResultPreservesLateActualFailure() {
    let expired = expectation(description: "empty gate budget expired")
    let completed = expectation(description: "late actual failure delivered")
    var receipts = 0
    var delivered: [String] = []
    var gate: IOSSetupBusyCaptureResultGate<String>!

    onMain {
      gate = IOSSetupBusyCaptureResultGate<String>(budget: 0.03,
        onHeld: { XCTFail("No actual result existed to hold") },
        onExpired: { expired.fulfill() }, onDelivered: { receipts += 1 },
        completion: {
          delivered.append($0)
          completed.fulfill()
        })
      gate.resolveAdmission(true)
    }
    wait(for: [expired], timeout: 1)
    XCTAssertEqual(receipts, 0)
    XCTAssertTrue(delivered.isEmpty)

    onMain { gate.receive("actual late failure") }
    wait(for: [completed], timeout: 1)
    XCTAssertEqual(receipts, 1)
    XCTAssertEqual(delivered, ["actual late failure"])
    gate = nil
  }

  func testCancellationReleasePublishesReceiptBeforeCleanupWaiter() {
    var events: [String] = []

    onMain {
      let gate = IOSSetupBusyCaptureResultGate<String>(budget: 1,
        onHeld: { events.append("held") },
        onExpired: { XCTFail("Unexpected expiration") },
        onDelivered: { events.append("delivery receipt") },
        completion: { events.append("terminal \($0)") })
      gate.resolveAdmission(true)
      gate.receive("actual result")

      gate.release()
      events.append("cleanup waiter forwarded")
    }

    XCTAssertEqual(events, [
      "held", "delivery receipt", "terminal actual result", "cleanup waiter forwarded",
    ])
  }

  func testDeliveryCallbacksCanReenterWithoutReplayingAnActualResult() {
    var events: [String] = []
    var gate: IOSSetupBusyCaptureResultGate<String>!

    onMain {
      gate = IOSSetupBusyCaptureResultGate<String>(budget: 1,
        onHeld: { events.append("held"); gate.release() },
        onExpired: { XCTFail("Released delivery must not expire") },
        onDelivered: {
          events.append("receipt")
          gate.receive("duplicate during receipt")
          gate.release()
        }, completion: {
          events.append($0)
          gate.release()
        })
      gate.resolveAdmission(true)
      gate.receive("actual result")
      gate.receive("duplicate after terminal")
    }
    XCTAssertEqual(events, ["held", "receipt", "actual result"])
    gate = nil
  }
}
// setup busy capture gate tests end
#endif
