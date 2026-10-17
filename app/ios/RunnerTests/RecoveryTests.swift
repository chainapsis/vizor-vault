import XCTest
import UIKit
@testable import Runner

final class NativeRecoveryTestUI {
  let window: UIWindow
  let presenter = UIViewController()
  let controller: IOSRecoveryViewController
  private weak var previousKeyWindow: UIWindow?
  init(_ controller: IOSRecoveryViewController, scene: UIWindowScene,
       shown: @escaping () -> Void) throws {
    precondition(Thread.isMainThread)
    self.controller = controller
    previousKeyWindow = scene.windows.first { $0.isKeyWindow }
    window = UIWindow(windowScene: scene)
    window.rootViewController = presenter
    window.makeKeyAndVisible()
    presenter.view.layoutIfNeeded()
    presenter.present(controller, animated: false, completion: shown)
    controller.view.layoutIfNeeded()
  }
  convenience init(_ controller: IOSRecoveryViewController,
                   shown: @escaping () -> Void) throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive })
    try self.init(controller, scene: scene, shown: shown)
  }
  func hide() { controller.close(); window.isHidden = true; previousKeyWindow?.makeKey() }
  func click(_ label: String) throws {
    let button = try XCTUnwrap(Self.descendants(controller.view).compactMap { $0 as? UIButton }
      .first { $0.configuration?.title == label || $0.currentTitle == label })
    XCTAssertTrue(button.isEnabled)
    button.sendActions(for: .touchUpInside)
  }
  func enter(_ word: String) throws {
    for letter in word { try click(String(letter)) }
    try click(word)
  }
  func activate(_ accessibilityLabel: String) throws {
    let element = try XCTUnwrap(Self.descendants(controller.view)
      .first { $0.accessibilityLabel == accessibilityLabel })
    XCTAssertTrue(element.accessibilityActivate())
  }
  func restoreAndConfirm() throws {
    for _ in 0..<23 { try enter("abandon") }
    try enter("art")
    try click("Confirm recovery words")
    for _ in 0..<3 {
      let label = try XCTUnwrap(Self.descendants(controller.view).compactMap { ($0 as? UILabel)?.text }
        .first { $0.range(of: "^Enter word [0-9]+$", options: .regularExpression) != nil })
      try enter(label == "Enter word 24" ? "art" : "abandon")
    }
  }
  func capture() -> Data {
    controller.view.layoutIfNeeded()
    return UIGraphicsImageRenderer(bounds: controller.view.bounds).image { _ in
      controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
    }.pngData()!
  }
  static func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
}

private final class ManualRecoveryCommitter: IOSRecoveryCommitter {
  var accept = true
  var token: SealNativeToken?
  var submitted: ((Result<Void, IOSVaultFailure>) -> Void)?
  var cleanup: ((Result<Void, IOSVaultFailure>) -> Void)?
  var cancels = 0
  func protectRecovery(token: SealNativeToken, answers: UnsafeRawBufferPointer, deadline: TimeInterval,
                       completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) -> Bool {
    if !accept { completion(.failure(.busy)); return false }
    XCTAssertEqual(answers.count, 6)
    self.token = token
    submitted = completion
    return true
  }
  func cancelRecovery(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    cancels += 1
    if let token { XCTAssertEqual(seal_vault_abort(token), 0); self.token = nil }
    cleanup = completion
  }
}

private final class RecoveryFaultNative: IOSRecoveryNative {
  private let direct = IOSDirectRecoveryNative()
  var abortStatus: UInt32?
  var resetSucceeds = true
  var failWords = false
  var zeroRestoreToken = false
  var aborts = 0
  var resets = 0
  func dictionary() -> SealNativeFinishResult { direct.dictionary() }
  func create() -> SealNativeLeaseResult { direct.create() }
  func restore(_ bytes: UnsafeRawBufferPointer) -> SealNativeLeaseResult {
    zeroRestoreToken ? SealNativeLeaseResult(status: 0, lease: SealNativeToken()) : direct.restore(bytes)
  }
  func words(_ token: SealNativeToken) -> SealNativeFinishResult {
    failWords ? SealNativeFinishResult(status: 9, response: SealMobileBuffer(data: nil, len: 0)) : direct.words(token)
  }
  func challenge(_ token: SealNativeToken) -> SealNativeFinishResult { direct.challenge(token) }
  func abort(_ token: SealNativeToken) -> UInt32 { aborts += 1; return abortStatus ?? direct.abort(token) }
  func reset() -> Bool { resets += 1; return resetSucceeds && direct.reset() }
}

final class RecoveryTests: XCTestCase {
  func testRecoveryButtonRecalculatesConfigurationTypographyAndHeightForDynamicType() throws {
    try IOSRecoveryStyle.registerFonts()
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

  func testRecoveryWordLayoutWrapsAtLargeTextWithoutShrinking() {
    let font = UIFont.systemFont(ofSize: 72, weight: .medium)
    let narrow = IOSRecoveryWordLayout.height("squirrel", font: font, width: 224)
    let wide = IOSRecoveryWordLayout.height("squirrel", font: font, width: 680)
    XCTAssertGreaterThan(narrow, wide)
    XCTAssertGreaterThan(narrow, font.lineHeight + 32)
    XCTAssertGreaterThanOrEqual(wide, font.lineHeight + 32)
    XCTAssertGreaterThanOrEqual(IOSRecoveryWordLayout.origin(font), 64)
    let image = UIGraphicsImageRenderer(size: CGSize(width: 224, height: narrow)).image { _ in
      IOSRecoveryWordLayout.draw("squirrel", position: 23, font: font,
        bounds: CGRect(x: 0, y: 0, width: 224, height: narrow))
    }
    XCTAssertEqual(image.size.height, narrow)
  }

  func testRecoveryWordLayoutKeepsOrdinaryTextCompact() {
    let font = UIFont.systemFont(ofSize: 18, weight: .medium)
    let height = IOSRecoveryWordLayout.height("squirrel", font: font, width: 272)
    XCTAssertEqual(height, ceil(font.lineHeight) + 32)
  }

  func testRecoveryPrefixWrapsInsideTheBorrowedBuffer() {
    let font = UIFont.systemFont(ofSize: 72, weight: .medium)
    let fixture = Array("squirrel".utf8)
    fixture.withUnsafeBufferPointer { bytes in
      let narrow = IOSRecoveryWordLayout.prefix(bytes, font: font, width: 96, drawing: false)
      let wide = IOSRecoveryWordLayout.prefix(bytes, font: font, width: 680, drawing: false)
      XCTAssertGreaterThan(narrow, wide)
      XCTAssertGreaterThan(narrow, font.lineHeight + 32)
      XCTAssertEqual(wide, ceil(font.lineHeight) + 32)
    }
  }

  func testRecoveryLaunchRejectsExpansionWrongPlatformAndNonintegerVersion() {
    let request: [String: Any] = ["version": 1, "mode": "restore", "profile": "ios-keychain-device-passcode"]
    XCTAssertEqual(IOSRecoveryLaunch.parse(request)?.mode, .restore)
    XCTAssertEqual(IOSRecoveryLaunch.parse(request.merging(["mode": "create"]) { _, new in new })?.mode, .create)
    let changes: [[String: Any]] = [
      ["version": true], ["version": 1.0], ["version": 2], ["mode": "reveal"],
      ["profile": "ios-keychain-user-presence"], ["profile": "android-strongbox"],
      ["profile": "software"], ["words": Data()],
    ]
    for change in changes { XCTAssertNil(IOSRecoveryLaunch.parse(request.merging(change) { _, new in new })) }
    for invalid: Any? in [nil, Data(), [:], ["version": 1, "mode": "restore"]] {
      XCTAssertNil(IOSRecoveryLaunch.parse(invalid))
    }
  }

  func testRecoveryLaunchStatusDoesNotConvertFaultsToCancellation() {
    XCTAssertEqual(IOSRecoveryLaunch.completed(.success(()))?["status"] as? String, "completed")
    XCTAssertEqual(IOSRecoveryLaunch.completed(.failure(.cancelled))?["status"] as? String, "cancelled")
    for failure: IOSVaultFailure in [.inactive, .busy, .expired, .denied, .unavailable,
                                    .alreadyExists, .missing, .corrupt, .storage, .native] {
      XCTAssertNil(IOSRecoveryLaunch.completed(.failure(failure)))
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

  func testRestoreConfirmsThreeDistinctPositionsAndRevisitingDoesNotRenewDeadline() throws {
    var time: TimeInterval = 100
    let session = try IOSRecoverySession(mode: .restore, now: { time })
    try restoreWords(session)
    XCTAssertEqual(try session.wordIndex(at: 23), 102)
    try session.beginConfirmation()
    var requested: [Int] = []
    for _ in 0..<3 {
      let position = try XCTUnwrap(session.confirmationPosition())
      requested.append(position)
      try enterWord(session, position == 23 ? "art" : "abandon")
    }
    XCTAssertEqual(Set(requested).count, 3)
    XCTAssertNil(try session.confirmationPosition())
    XCTAssertNil(try session.wordIndex(at: 0))
    time = 399
    try session.showWordsAgain()
    XCTAssertEqual(session.deadline, 400)
    XCTAssertEqual(session.answerCount, 0)
    try session.beginConfirmation()
    XCTAssertEqual(try session.confirmationPosition(), requested[0])
    time = 400
    XCTAssertThrowsError(try session.requireLive()) { XCTAssertEqual($0 as? IOSVaultFailure, .expired) }
    XCTAssertEqual(session.phase, .closed)
  }

  func testInvalidChecksumCanBeCorrectedWithoutReplacingAnAcceptedDraft() throws {
    let session = try IOSRecoverySession(mode: .restore)
    for _ in 0..<24 { try enterWord(session, "abandon") }
    XCTAssertThrowsError(try session.beginConfirmation()) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
    XCTAssertEqual(session.phase, .entering)
    XCTAssertEqual(session.selectedCount, 24)
    try session.beginEditing(at: 23)
    try enterWord(session, "art")
    try session.beginConfirmation()
    XCTAssertEqual(session.phase, .confirming)
    XCTAssertNoThrow(try session.close().get())
  }

  func testInvalidEarlyWordCanBeReplacedWithoutChangingTheOtherTwentyThree() throws {
    let session = try IOSRecoverySession(mode: .restore)
    try enterWord(session, "ability")
    for _ in 1..<23 { try enterWord(session, "abandon") }
    try enterWord(session, "art")
    let second = try XCTUnwrap(session.wordIndex(at: 1))
    let last = try XCTUnwrap(session.wordIndex(at: 23))

    XCTAssertThrowsError(try session.beginConfirmation()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .corrupt)
    }
    XCTAssertThrowsError(try session.beginEditing(at: -1))
    XCTAssertThrowsError(try session.beginEditing(at: 24))
    try session.beginEditing(at: 1)
    try session.type(97)
    try session.keepCurrentWord()
    XCTAssertTrue(session.reviewingWords)
    XCTAssertNil(session.editingPosition)
    XCTAssertEqual(session.prefixLength, 0)
    XCTAssertEqual(try session.wordIndex(at: 1), second)
    try session.beginEditing(at: 0)
    XCTAssertEqual(try session.inputPosition(), 0)
    XCTAssertFalse(session.readyForConfirmation)
    XCTAssertThrowsError(try session.beginConfirmation()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .corrupt)
    }
    try enterWord(session, "abandon")

    XCTAssertEqual(session.selectedCount, 24)
    XCTAssertEqual(session.lastEditedPosition, 0)
    XCTAssertNil(session.editingPosition)
    XCTAssertEqual(try session.wordIndex(at: 1), second)
    XCTAssertEqual(try session.wordIndex(at: 23), last)
    XCTAssertTrue(session.readyForConfirmation)
    XCTAssertNoThrow(try session.beginConfirmation())
    XCTAssertEqual(session.phase, .confirming)
    XCTAssertThrowsError(try session.beginEditing(at: 0)) {
      XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
    }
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

  func testEditingStateAndPrefixAreErasedOnExactClose() throws {
    let native = RecoveryFaultNative()
    let session = try IOSRecoverySession(mode: .restore, native: native)
    try restoreWords(session)
    try session.beginEditing(at: 4)
    try session.type(97)
    XCTAssertEqual(session.editingPosition, 4)
    XCTAssertEqual(try session.prefixText(), "a")

    XCTAssertNoThrow(try session.close().get())
    XCTAssertNil(session.editingPosition)
    XCTAssertNil(session.lastEditedPosition)
    XCTAssertEqual(session.prefixLength, 0)
    XCTAssertEqual(session.selectedCount, 0)
    XCTAssertEqual(native.aborts, 0)
  }

  func testExpiredEntryCannotCreateOrCommitADraftWithoutATimer() throws {
    var time: TimeInterval = 100
    let native = RecoveryFaultNative()
    let session = try IOSRecoverySession(mode: .restore, native: native, now: { time })
    try restoreWords(session)
    time = 400
    XCTAssertThrowsError(try session.beginConfirmation()) { XCTAssertEqual($0 as? IOSVaultFailure, .expired) }
    XCTAssertEqual(native.aborts, 0)
    XCTAssertEqual(session.selectedCount, 0)
    var accepted = false
    XCTAssertThrowsError(try session.commit { _, _ in accepted = true; return true })
    XCTAssertFalse(accepted)
  }

  func testAcceptedNativeConfirmationTransfersCancellationAndErasesEditorState() throws {
    let native = RecoveryFaultNative()
    let session = try IOSRecoverySession(mode: .restore, native: native)
    try restoreWords(session)
    try confirmWords(session)
    XCTAssertTrue(try session.commit { token, answers in
      let result = seal_vault_confirm(token, answers.baseAddress?.assumingMemoryBound(to: UInt8.self), answers.count)
      defer { seal_mobile_free(result.response) }
      XCTAssertEqual(result.status, 0)
      XCTAssertEqual(result.response.len, 80)
      return result.status == 0
    })
    XCTAssertEqual(session.phase, .committing)
    XCTAssertEqual(session.answerCount, 0)
    XCTAssertEqual(session.selectedCount, 0)
    XCTAssertNoThrow(try session.close().get())
    XCTAssertEqual(native.aborts, 0)
  }

  func testRejectedNativeAdmissionRetainsExactDraftCleanupWithEditor() throws {
    let native = RecoveryFaultNative()
    let session = try IOSRecoverySession(mode: .restore, native: native)
    try restoreWords(session)
    try confirmWords(session)
    XCTAssertFalse(try session.commit { _, _ in false })
    XCTAssertEqual(session.phase, .closed)
    XCTAssertEqual(native.aborts, 1)
    XCTAssertEqual(native.resets, 0)
    XCTAssertEqual(session.answerCount, 0)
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
    XCTAssertNoThrow(try first.beginConfirmation())
    XCTAssertNotNil(try first.confirmationPosition())
    XCTAssertNoThrow(try first.close().get())
  }

  func testLateCloseWithoutCurrentAdmissionCannotResetAReplacementDraft() throws {
    let first = try IOSRecoverySession(mode: .create)
    XCTAssertTrue(IOSNativeOwner.reset())
    let replacement = try IOSRecoverySession(mode: .create)
    XCTAssertThrowsError(try first.close().get()) { XCTAssertEqual($0 as? IOSVaultFailure, .storage) }
    XCTAssertNoThrow(try replacement.beginConfirmation())
    XCTAssertNotNil(try replacement.confirmationPosition())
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
    try restoreWords(session); try confirmWords(session)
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
    let session = try IOSRecoverySession(mode: .restore)
    try restoreWords(session); try confirmWords(session)
    let committer = ManualRecoveryCommitter()
    let submission = IOSRecoverySubmission(session: session, committer: committer)
    try submission.submit { _ in XCTFail("Closing must suppress the late creation callback") }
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

  func testInitiallyCapturedOrUnknownUIHasNoDraftOrSecretControls() throws {
    let scene = try waitForForegroundScene()
    for state in [IOSRecoveryViewController.CaptureState.captured, .unknown] {
      let done = expectation(description: "unsafe display rejected")
      let shown = expectation(description: "native presentation completed")
      let native = RecoveryFaultNative()
      var ui: NativeRecoveryTestUI?
      try onMain {
        let controller = IOSRecoveryViewController(testMode: .create, native: native,
          committer: ManualRecoveryCommitter(), capture: { state }) { result in
            self.assertFailure(result, .unavailable)
            done.fulfill()
          }
        ui = try NativeRecoveryTestUI(controller, scene: scene, shown: { shown.fulfill() })
        XCTAssertTrue(controller.testShieldVisible)
        XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UIButton }.isEmpty)
      }
      wait(for: [shown, done], timeout: 8)
      XCTAssertEqual(native.aborts, 0)
      XCTAssertEqual(native.resets, 0)
      onMain { ui?.hide() }
    }
  }

  func testCaptureDuringOwnedProtectionKeepsShieldThroughTerminalCleanup() throws {
    let scene = try waitForForegroundScene()
    let committer = ManualRecoveryCommitter()
    var capture = IOSRecoveryViewController.CaptureState.safe
    let done = expectation(description: "capture cancellation acknowledged")
    let shown = expectation(description: "native presentation completed")
    var callbacks = 0
    var ui: NativeRecoveryTestUI?
    try onMain {
      let controller = IOSRecoveryViewController(testMode: .restore, committer: committer, capture: { capture }) { result in
        self.assertFailure(result, .unavailable)
        callbacks += 1; done.fulfill()
      }
      ui = try NativeRecoveryTestUI(controller, scene: scene, shown: { shown.fulfill() })
    }
    defer { onMain { ui?.hide() } }
    wait(for: [shown], timeout: 8)
    try onMain {
      let controller = ui!.controller
      XCTAssertFalse(controller.testShieldVisible)
      XCTAssertFalse(NativeRecoveryTestUI.descendants(controller.view).contains { $0 is UITextInput })
      try ui!.restoreAndConfirm()
      try ui!.click("Protect vault")
      capture = .captured
      controller.testCaptureChanged()
      controller.testCaptureChanged()
      XCTAssertTrue(controller.testShieldVisible)
      XCTAssertEqual(committer.cancels, 1)
      XCTAssertEqual(callbacks, 0)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UIButton }.isEmpty)
      capture = .safe
      controller.testCaptureChanged()
      XCTAssertTrue(controller.testShieldVisible)
      committer.cleanup?(.success(()))
    }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(callbacks, 1)
  }

  func testCaptureStartingDuringInitialRenderNeverRevealsSecretControls() throws {
    let scene = try waitForForegroundScene()
    let native = RecoveryFaultNative()
    let shown = expectation(description: "native presentation completed")
    let done = expectation(description: "unsafe render retired")
    var reads = 0
    var ui: NativeRecoveryTestUI?
    try onMain {
      let controller = IOSRecoveryViewController(testMode: .create, native: native,
        committer: ManualRecoveryCommitter(), capture: {
          reads += 1
          return reads == 1 ? .safe : .captured
        }) { result in self.assertFailure(result, .unavailable); done.fulfill() }
      ui = try NativeRecoveryTestUI(controller, scene: scene, shown: { shown.fulfill() })
    }
    defer { onMain { ui?.hide() } }
    wait(for: [shown, done], timeout: 8)
    onMain {
      XCTAssertTrue(ui!.controller.testShieldVisible)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? UIButton }.isEmpty)
    }
    XCTAssertEqual(reads, 2)
    XCTAssertEqual(native.aborts, 1)
  }

  func testCreatePagesAndConfirmationMoveFocusToNonSecretHeadingsAndSuppressLateFocus() throws {
    let shown = expectation(description: "native create shown")
    let initialFocused = expectation(description: "first reveal heading focused")
    let secondPageFocused = expectation(description: "second reveal page heading focused")
    let confirmationFocused = expectation(description: "confirmation heading focused")
    let lateFocus = expectation(description: "closed recovery must not move screen focus")
    lateFocus.isInverted = true
    let done = expectation(description: "native create cancelled")
    var suppressFocus = false
    var ui: NativeRecoveryTestUI?
    try onMain {
      let controller = IOSRecoveryViewController(testMode: .create,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { result in
          self.assertFailure(result, .cancelled)
          done.fulfill()
        }
      controller.testScreenFocus = { target in
        if suppressFocus { lateFocus.fulfill(); return }
        let label = target as? UILabel
        XCTAssertTrue(label?.accessibilityTraits.contains(.header) == true)
        XCTAssertNil(target.accessibilityValue, "Focus must not publish a recovery word")
        let texts = NativeRecoveryTestUI.descendants(controller.view).compactMap { ($0 as? UILabel)?.text }
        switch (label?.text, texts.contains("Words 1–6 of 24"), texts.contains("Words 7–12 of 24")) {
        case ("Write down your recovery words", true, _): initialFocused.fulfill()
        case ("Write down your recovery words", _, true): secondPageFocused.fulfill()
        case ("Confirm your backup", _, _): confirmationFocused.fulfill()
        default: break
        }
      }
      ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
    }
    wait(for: [shown, initialFocused], timeout: 8)
    try onMain { try ui!.click("Next words") }
    wait(for: [secondPageFocused], timeout: 2)
    try onMain {
      try ui!.click("Next words")
      try ui!.click("Next words")
      try ui!.click("I've written all 24 words")
    }
    wait(for: [confirmationFocused], timeout: 2)
    try onMain {
      suppressFocus = true
      try ui!.click("Show words again")
      ui!.controller.close()
    }
    wait(for: [lateFocus], timeout: 0.2)
    wait(for: [done], timeout: 8)
    onMain { ui?.window.isHidden = true }
  }

  func testRestoreUIExposesAllNumberedWordsAndBoundedEditStateToAccessibility() throws {
    let shown = expectation(description: "native restore shown")
    let done = expectation(description: "native restore cancelled")
    let initialFocused = expectation(description: "restore heading focused")
    let reviewFocused = expectation(description: "restore review heading focused")
    let keptFocused = expectation(description: "kept word review focus")
    let replacedFocused = expectation(description: "replaced word review focus")
    var ui: NativeRecoveryTestUI?
    try onMain {
      let controller = IOSRecoveryViewController(testMode: .restore,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { result in
          self.assertFailure(result, .cancelled)
          done.fulfill()
        }
      controller.testReviewFocus = { target in
        switch target.accessibilityLabel {
        case "Word 2 kept": keptFocused.fulfill()
        case "Word 1 replaced": replacedFocused.fulfill()
        default: XCTFail("Unexpected review focus target: \(target.accessibilityLabel ?? "nil")")
        }
      }
      controller.testScreenFocus = { target in
        let label = target as? UILabel
        XCTAssertTrue(label?.accessibilityTraits.contains(.header) == true)
        XCTAssertNil(target.accessibilityValue, "Focus must not publish a recovery word")
        switch label?.text {
        case "Restore your vault": initialFocused.fulfill()
        case "Review your recovery words": reviewFocused.fulfill()
        default: XCTFail("Unexpected recovery screen focus target: \(label?.text ?? "nil")")
        }
      }
      ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
    }
    wait(for: [shown, initialFocused], timeout: 8)
    try onMain {
      let initialPrefix = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .first { $0.accessibilityLabel == "Recovery word input, word 1 of 24" })
      XCTAssertEqual(initialPrefix.accessibilityValue, "No letters entered")

      for _ in 0..<4 { try ui!.enter("abandon") }
      let recent = NativeRecoveryTestUI.descendants(ui!.controller.view)
        .filter { $0.accessibilityLabel?.hasPrefix("Recovery word ") == true && $0 is UIControl }
      XCTAssertEqual(recent.count, 3)
      XCTAssertNil(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == "Confirm recovery words" })
      for _ in 4..<23 { try ui!.enter("abandon") }
      try ui!.enter("art")
      let words = NativeRecoveryTestUI.descendants(ui!.controller.view)
        .filter { $0.accessibilityLabel?.hasPrefix("Recovery word ") == true && $0 is UIControl }
      XCTAssertEqual(words.count, 24)
      XCTAssertNil(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == "a" })
      XCTAssertNotNil(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == "Confirm recovery words" })
      XCTAssertEqual(words.first { $0.accessibilityLabel == "Recovery word 2" }?.accessibilityValue, "abandon")
      XCTAssertEqual(words.first { $0.accessibilityLabel == "Recovery word 24" }?.accessibilityValue, "art")
    }
    wait(for: [reviewFocused], timeout: 2)
    try onMain {
      try ui!.activate("Recovery word 2")
      try ui!.click("a")
      try ui!.click("Keep current word")
      XCTAssertEqual(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .first { $0.accessibilityLabel == "Recovery word 2" }?.accessibilityValue, "abandon")
      XCTAssertNotNil(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == "Confirm recovery words" })
    }
    wait(for: [keptFocused], timeout: 2)

    try onMain {
      try ui!.activate("Recovery word 1")
      let editPrefix = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .first { $0.accessibilityLabel == "Recovery word input, word 1 of 24" })
      XCTAssertEqual(editPrefix.accessibilityValue, "No letters entered")
      try ui!.click("a")
      XCTAssertEqual(editPrefix.accessibilityValue, "Prefix a")
      try ui!.click("abandon")
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { ($0 as? UILabel)?.text }
        .contains("Word 1 replaced. Review all 24 words."))
      XCTAssertEqual(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .first { $0.accessibilityLabel == "Recovery word 24" }?.accessibilityValue, "art")
    }
    wait(for: [replacedFocused], timeout: 2)
    try onMain {
      ui!.hide()
    }
    wait(for: [done], timeout: 8)
  }

  func testDelayedReviewFocusIsSuppressedAfterRecoveryCloses() throws {
    let shown = expectation(description: "native restore shown")
    let done = expectation(description: "native restore cancelled")
    let focus = expectation(description: "closed recovery must not move accessibility focus")
    focus.isInverted = true
    var ui: NativeRecoveryTestUI?
    try onMain {
      let controller = IOSRecoveryViewController(testMode: .restore,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { result in
          self.assertFailure(result, .cancelled)
          done.fulfill()
        }
      controller.testReviewFocus = { _ in focus.fulfill() }
      ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      for _ in 0..<23 { try ui!.enter("abandon") }
      try ui!.enter("art")
      try ui!.activate("Recovery word 2")
      try ui!.click("Keep current word")
      ui!.hide()
    }
    wait(for: [focus], timeout: 0.2)
    wait(for: [done], timeout: 8)
  }

  func testCancelledExternalDisappearanceKeepsSecretsHiddenAndCompletesOnce() throws {
    let scene = try waitForForegroundScene()
    let native = RecoveryFaultNative()
    let shown = expectation(description: "native presentation completed")
    let done = expectation(description: "cancelled transition retired")
    var callbacks = 0
    var ui: NativeRecoveryTestUI?
    try onMain {
      let controller = IOSRecoveryViewController(testMode: .create, native: native,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { result in
          self.assertFailure(result, .cancelled); callbacks += 1; done.fulfill()
        }
      ui = try NativeRecoveryTestUI(controller, scene: scene, shown: { shown.fulfill() })
    }
    defer { onMain { ui?.hide() } }
    wait(for: [shown], timeout: 8)
    onMain {
      let controller = ui!.controller
      XCTAssertFalse(controller.testShieldVisible)
      controller.beginAppearanceTransition(false, animated: true)
      XCTAssertTrue(controller.testShieldVisible)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UIButton }.isEmpty)
      XCTAssertEqual(native.aborts, 1)
      XCTAssertEqual(callbacks, 0)
      // Model UIKit cancelling the transition without sending didDisappear.
      controller.beginAppearanceTransition(true, animated: true)
      controller.endAppearanceTransition()
      XCTAssertTrue(controller.testShieldVisible)
    }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(callbacks, 1)
    XCTAssertEqual(native.aborts, 1)
    onMain { XCTAssertNil(ui!.controller.presentingViewController) }
  }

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
  private func confirmWords(_ session: IOSRecoverySession) throws {
    try session.beginConfirmation()
    for _ in 0..<3 {
      let position = try XCTUnwrap(session.confirmationPosition())
      try enterWord(session, position == 23 ? "art" : "abandon")
    }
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
