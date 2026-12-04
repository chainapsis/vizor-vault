import XCTest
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
  static func record(_ id: String, profile: Profile, controller: UIViewController, test: XCTestCase,
                     setAppearance: Bool = true) throws {
    apply(profile, to: controller, setAppearance: setAppearance)
    let view = controller.view!
    let descendants = NativeRecoveryTestUI.descendants(view)
    for cell in descendants.compactMap({ $0 as? IOSSecretWordCell }) {
      if let value = cell.accessibilityValue {
        guard value == ([IOSNativeAccessibilityID.recoveryWord(24), IOSNativeAccessibilityID.phraseWord(24)].contains(cell.accessibilityIdentifier ?? "") && id != "restore-checksum-error" ? "art" : "abandon") else {
          throw NSError(domain: "NonPublicWordCaptureRefused", code: 1)
        }
      }
    }
    func visible(_ candidate: UIView) -> Bool {
      var current: UIView? = candidate
      while let value = current { if value.isHidden { return false }; current = value.superview }
      return true
    }
    let status = descendants.compactMap { $0 as? IOSNativeStatusContent }.first(where: visible)
    let scrollingNodes = status.map(NativeRecoveryTestUI.descendants) ?? descendants
    let scroll = scrollingNodes.compactMap { $0 as? UIScrollView }.first(where: visible)
    let original = scroll?.contentOffset ?? .zero
    defer { scroll?.setContentOffset(original, animated: false) }
    let bottom = max(0, (scroll?.contentSize.height ?? 0) + (scroll?.contentInset.bottom ?? 0) - (scroll?.bounds.height ?? 0))
    let headers = descendants.compactMap { $0 as? IOSSecretWordHeader }.map { header -> [String: Any] in
      let title = header.titleLabel
      let fitting = title.sizeThatFits(CGSize(width: title.bounds.width, height: .greatestFiniteMagnitude))
      XCTAssertEqual(title.numberOfLines, 0)
      XCTAssertFalse(title.adjustsFontSizeToFitWidth)
      XCTAssertGreaterThanOrEqual(title.font.pointSize, 24)
      XCTAssertEqual(title.font.fontName, "YoungSerif-Medium")
      XCTAssertGreaterThanOrEqual(title.bounds.height + 1, fitting.height)
      return ["title": title.text ?? "", "number_of_lines": title.numberOfLines,
              "adjusts_font_size_to_fit_width": title.adjustsFontSizeToFitWidth,
              "font_point_size": title.font.pointSize, "available_width": title.bounds.width,
              "close_hit_width": header.closeButton.bounds.width, "close_hit_height": header.closeButton.bounds.height,
              "close_image_width": header.closeButton.image(for: .normal)?.size.width ?? 0,
              "visible_height": title.bounds.height, "fitting_height": fitting.height]
    }
    XCTAssertTrue(descendants.compactMap { $0 as? UIScrollView }.allSatisfy { candidate in
      // The system picker may contain private scroll views; check Vault scroll views.
      var ancestor = candidate.superview
      while let current = ancestor {
        if current is UIPickerView { return true }
        ancestor = current.superview
      }
      return !candidate.showsVerticalScrollIndicator && !candidate.showsHorizontalScrollIndicator
    })
    var edgeStates: [[String: Any]] = []
    let stride = max(1, (scroll?.bounds.height ?? profile.height) - 32)
    let pages = min(32, max(1, Int(ceil(bottom / stride)) + 1))
    for page in 0..<pages {
      scroll?.setContentOffset(CGPoint(x: 0, y: min(bottom, CGFloat(page) * stride)), animated: false)
      view.layoutIfNeeded(); scroll?.layoutIfNeeded()
      let edges = scroll?.subviews.filter { $0.layer is CAGradientLayer }.sorted { $0.frame.minY < $1.frame.minY } ?? []
      edgeStates.append(["segment": page + 1, "offset_y": scroll?.contentOffset.y ?? 0,
        "edges": edges.map { edge -> [String: Any] in ["hidden": edge.isHidden,
          "x": edge.frame.minX, "y": edge.frame.minY, "width": edge.frame.width, "height": edge.frame.height,
          "interactive": edge.isUserInteractionEnabled, "accessibility_hidden": edge.accessibilityElementsHidden] }])
      let format = UIGraphicsImageRendererFormat(); format.scale = 3
      let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
        view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
      }
      let attachment = XCTAttachment(image: image)
      attachment.name = "polish-ios-\(id)-\(profile.name)-s\(page + 1).png"
      attachment.lifetime = .keepAlways; test.add(attachment)
    }
    let metadata: [String: Any] = [
      "screen_id": id, "profile": profile.name, "width": view.bounds.width, "height": view.bounds.height,
      "pixel_ratio": 3, "safe_area_top": view.safeAreaInsets.top, "safe_area_bottom": view.safeAreaInsets.bottom,
      "actual_body_text_scale": UIFont.preferredFont(forTextStyle: .body, compatibleWith: controller.traitCollection).pointSize / 17,
      "content_size_category": controller.traitCollection.preferredContentSizeCategory.rawValue,
      "requested_text_scale": profile.width == 320 ? 2 : 1,
      "native_body_role": "\(Int(IOSVaultFoundation.body.size))/\(Int(IOSVaultFoundation.body.lineHeight))", "public_text_metrics": publicTextMetrics(controller),
      "scroll_content_height": scroll?.contentSize.height ?? 0, "scroll_viewport_height": scroll?.bounds.height ?? 0,
      "segments": pages, "keyboard_included": false, "public_fixture_only": true,
      "header_geometry": headers, "scroll_edges": edgeStates,
    ]
    let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys]), uniformTypeIdentifier: "public.json")
    attachment.name = "polish-ios-\(id)-\(profile.name).json"; attachment.lifetime = .keepAlways; test.add(attachment)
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
  static func captureState(_ id: String, profile: Profile, controller: UIViewController,
                           test: XCTestCase, keyboard: Bool = false, field: UITextField? = nil) throws {
    try main { apply(profile, to: controller); controller.view.endEditing(true) }
    let settled = keyboardVisible(controller, false)
    try main { try record(id, profile: profile, controller: controller, test: test) }
    guard keyboard else { return }
    let input = try main { field ?? NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UITextField }.first }
    let focused = try main { () -> Bool in
      guard let input, input.window != nil, input.isEnabled else { return false }
      var node: UIView? = input
      while let view = node { if view.isHidden || view.alpha == 0 { return false }; node = view.superview }
      return input.becomeFirstResponder()
    }
    guard focused && keyboardVisible(controller, true) else {
      try main {
        let metadata: [String: Any] = ["screen_id": id, "profile": profile.name,
          "keyboard": true, "captured": false, "settled_keyboard_down": settled,
          "reason": focused ? "Software keyboard did not become visible on the owned Simulator" : "Current product input is hidden or no longer accepts focus (for example, three confirmation words entered)"]
        let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys]), uniformTypeIdentifier: "public.json")
        attachment.name = "keyboard-missing-\(id)-\(profile.name).json"; attachment.lifetime = .keepAlways; test.add(attachment)
      }
      return
    }
    let scroll = try main { NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UIScrollView }.first }
    if profile.width == 320 && (id.hasPrefix("restore-") || id.hasPrefix("create-confirm-")) {
      let facts: [String: Any] = try main {
        let fieldFrame = input.map { $0.convert($0.bounds, to: controller.view.window) } ?? .zero
        let keyboardFrame = controller.view.keyboardLayoutGuide.layoutFrame
        return ["screen_id": id, "profile": profile.name, "keyboard": true,
          "capture_phase": "after-focus-before-manual-scroll", "segment": 0,
          "scroll_offset_y": scroll?.contentOffset.y ?? 0, "first_responder": input?.isFirstResponder == true,
          "controller_width": controller.view.bounds.width, "controller_height": controller.view.bounds.height,
          "window_width": controller.view.window?.bounds.width ?? 0, "window_height": controller.view.window?.bounds.height ?? 0,
          "field_window_x": fieldFrame.minX, "field_window_y": fieldFrame.minY,
          "field_window_width": fieldFrame.width, "field_window_height": fieldFrame.height,
          "keyboard_y": keyboardFrame.minY, "keyboard_height": keyboardFrame.height,
          "safe_area_top": controller.view.safeAreaInsets.top, "safe_area_bottom": controller.view.safeAreaInsets.bottom,
          "actual_body_text_scale": UIFont.preferredFont(forTextStyle: .body, compatibleWith: controller.traitCollection).pointSize / 17,
          "native_body_role": "\(Int(IOSVaultFoundation.body.size))/\(Int(IOSVaultFoundation.body.lineHeight))", "public_text_metrics": publicTextMetrics(controller),
          "public_fixture_only": true]
      }
      try keyboardCheckpoint("\(id)-\(profile.name)-focus", test: test, metadata: facts)
    }
    let original = try main { scroll?.contentOffset ?? .zero }
    defer { try? main { scroll?.setContentOffset(original, animated: false); input?.resignFirstResponder() } }
    let bottom = try main { max(0, (scroll?.contentSize.height ?? 0) - (scroll?.bounds.height ?? 0)) }
    let stride = try main { max(1, (scroll?.bounds.height ?? profile.height) - 32) }
    let pages = min(32, max(1, Int(ceil(bottom / stride)) + 1))
    for page in 0..<pages {
      let metadata: [String: Any] = try main {
        apply(profile, to: controller)
        scroll?.setContentOffset(CGPoint(x: 0, y: min(bottom, CGFloat(page) * stride)), animated: false)
        controller.view.layoutIfNeeded()
        let frame = controller.view.frame, safe = controller.view.safeAreaInsets
        let keyboardFrame = controller.view.keyboardLayoutGuide.layoutFrame
        return ["screen_id": id, "profile": profile.name, "keyboard": true, "segment": page + 1,
          "segments": pages, "requested_width": profile.width, "requested_height": profile.height,
          "controller_width": controller.view.bounds.width, "controller_height": controller.view.bounds.height,
          "controller_x": frame.minX, "controller_y": frame.minY, "safe_area_top": safe.top, "safe_area_bottom": safe.bottom,
          "window_width": controller.view.window?.bounds.width ?? 0, "window_height": controller.view.window?.bounds.height ?? 0,
          "keyboard_x": keyboardFrame.minX, "keyboard_y": keyboardFrame.minY, "keyboard_width": keyboardFrame.width, "keyboard_height": keyboardFrame.height,
          "actual_body_text_scale": UIFont.preferredFont(forTextStyle: .body, compatibleWith: controller.traitCollection).pointSize / 17,
          "native_body_role": "\(Int(IOSVaultFoundation.body.size))/\(Int(IOSVaultFoundation.body.lineHeight))", "public_text_metrics": publicTextMetrics(controller),
          "content_size_category": controller.traitCollection.preferredContentSizeCategory.rawValue,
          "requested_text_scale": profile.width == 320 ? 2 : 1,
          "scroll_offset_y": scroll?.contentOffset.y ?? 0, "first_responder": input?.isFirstResponder == true,
          "secure_input": input?.isSecureTextEntry == true, "settled_keyboard_down_before_component": settled,
          "public_fixture_only": true]
      }
      try keyboardCheckpoint("\(id)-\(profile.name)-s\(page + 1)", test: test, metadata: metadata)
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

final class NativeRecoveryTestUI {
  let window: UIWindow
  let presenter = UIViewController()
  let controller: IOSRecoveryViewController
  private(set) var publicBackupPhase: IOSSetupBackupPhase?
  private weak var previousKeyWindow: UIWindow?
  init(_ controller: IOSRecoveryViewController, scene: UIWindowScene,
       publicBackup: Bool = false,
       beforePresent: ((UIViewController) -> Void)? = nil,
       shown: @escaping () -> Void) throws {
    precondition(Thread.isMainThread)
    self.controller = controller
    previousKeyWindow = scene.windows.first { $0.isKeyWindow }
    window = UIWindow(windowScene: scene)
    window.overrideUserInterfaceStyle = controller.overrideUserInterfaceStyle
    window.backgroundColor = IOSRecoveryStyle.ground
    presenter.overrideUserInterfaceStyle = controller.overrideUserInterfaceStyle
    presenter.view.backgroundColor = IOSRecoveryStyle.ground
    window.rootViewController = presenter
    window.makeKeyAndVisible()
    presenter.view.layoutIfNeeded()
    if publicBackup {
      controller.configurePublicBackup(from: presenter, accepted: {
        XCTFail("This fixture does not submit the public backup")
      }, transition: { [weak self] phase, _ in
        self?.publicBackupPhase = phase
        if phase == .backupIntroduction { shown() }
      })
    }
    beforePresent?(presenter)
    presenter.present(controller, animated: false, completion: publicBackup ? nil : shown)
    controller.view.layoutIfNeeded()
  }
  convenience init(_ controller: IOSRecoveryViewController,
                   publicBackup: Bool = false,
                   beforePresent: ((UIViewController) -> Void)? = nil,
                   shown: @escaping () -> Void) throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive })
    try self.init(controller, scene: scene, publicBackup: publicBackup,
      beforePresent: beforePresent, shown: shown)
  }
  func hide() { controller.close(); window.isHidden = true; previousKeyWindow?.makeKey() }
  func click(_ label: String) throws {
    func matchingButton() -> UIButton? {
      Self.descendants(controller.view).compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == label || $0.currentTitle == label }
    }
    let button = try XCTUnwrap(matchingButton())
    XCTAssertTrue(button.isEnabled)
    button.sendActions(for: .touchUpInside)
  }
  func showSetupWordsIfNeeded() throws {
    if publicBackupPhase == .backupIntroduction {
      XCTAssertTrue(controller.acknowledgeSetupChoiceFrame())
      try controller.continuePublicBackup(.revealWords)
      publicBackupPhase = nil
      presenter.present(controller, animated: false)
      RunLoop.main.run(until: Date().addingTimeInterval(0.5))
      return
    }
    if Self.descendants(controller.view).contains(where: {
      $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryShowWords
    }) {
      try click(IOSNativeCopy.showSetupWords)
      // Let the last attached cell receive its terminal timer tick before a
      // resting-state capture; progression is sampled separately below.
      RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    }
  }
  func startBackupQuiz() throws {
    try showSetupWordsIfNeeded()
    try click(IOSNativeCopy.wroteAllRecoveryWords)
  }
  func enter(_ word: String) throws {
    let input = try XCTUnwrap(Self.descendants(controller.view).compactMap { $0 as? UITextField }.first)
    input.text = word
    input.sendActions(for: .editingChanged)
    try click(word)
  }
  func typeAndSubmit(_ word: String) throws {
    let input = try XCTUnwrap(Self.descendants(controller.view).compactMap { $0 as? UITextField }.first)
    input.text = word
    input.sendActions(for: .editingChanged)
    XCTAssertFalse(input.delegate?.textFieldShouldReturn?(input) ?? true)
  }
  func activate(_ accessibilityLabel: String) throws {
    let element = try XCTUnwrap(Self.descendants(controller.view)
      .first { $0.accessibilityLabel == accessibilityLabel })
    XCTAssertTrue(element.accessibilityActivate())
  }
  func restoreAndConfirm() throws {
    for _ in 0..<23 { try enter("abandon") }
    try enter("art")
    try click("Continue")
  }
  func capture() -> Data {
    controller.view.layoutIfNeeded()
    return UIGraphicsImageRenderer(bounds: controller.view.bounds).image { _ in
      controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
    }.pngData()!
  }
  func captureVerifiedPublicFixture() -> Data {
    controller.view.layoutIfNeeded()
    return UIGraphicsImageRenderer(bounds: controller.view.bounds).image { context in
      controller.view.layer.render(in: context.cgContext)
    }.pngData()!
  }
  static func descendants(_ view: UIView) -> [UIView] {
    let accessory = (view as? UITextField)?.inputAccessoryView.map(descendants) ?? []
    return [view] + view.subviews.flatMap(descendants) + accessory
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
  var passcodeBackHandler: (() -> Void)?
  var passcodeResumeCount = 0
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
  func setPasscodeBackHandler(_ handler: @escaping () -> Void) {
    passcodeBackHandler = handler
  }
  func resumePasscodeEntry() -> Bool {
    guard submitted != nil else { return false }
    passcodeResumeCount += 1
    return true
  }
}

final class RecoveryFaultNative: IOSRecoveryNative {
  private let direct = IOSDirectRecoveryNative()
  var abortStatus: UInt32?
  var resetSucceeds = true
  var failWords = false
  var publicDisplay = false
  var zeroRestoreToken = false
  var aborts = 0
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
  func restore(_ bytes: UnsafeRawBufferPointer) -> VaultNativeLeaseResult {
    zeroRestoreToken ? VaultNativeLeaseResult(status: 0, lease: VaultNativeToken()) : direct.restore(bytes)
  }
  func words(_ token: VaultNativeToken) -> VaultNativeFinishResult {
    failWords ? VaultNativeFinishResult(status: 9, response: VaultMobileBuffer(data: nil, len: 0)) : publicWords(direct.words(token))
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

  private func publicQuizFrame(
    _ outcome: UInt8, index: UInt8, receive: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws {
    // Public options from the BIP39 dictionary, disjoint after each miss.
    let options: [[UInt16]] = [[136, 253, 439, 551], [651, 757, 833, 897], [952, 972, 992, 1068]]
    let words = outcome >= 3 ? Array(repeating: UInt16(0), count: 5)
      : [index == 23 ? UInt16(102) : 0] + options[Int(3 - attempts)]
    generation += 1
    let packet = [UInt8(1), outcome, index, attempts] + withUnsafeBytes(of: generation.bigEndian) { Array($0) }
      + words.flatMap { [UInt8($0 >> 8), UInt8(truncatingIfNeeded: $0)] }
    try packet.withUnsafeBufferPointer(receive)
  }
  func abort(_ token: VaultNativeToken) -> UInt32 { aborts += 1; return abortStatus ?? direct.abort(token) }
  func reset() -> Bool { resets += 1; return resetSucceeds && direct.reset() }
}

final class RecoveryTests: XCTestCase {
  private func finishPublicQuiz(_ session: IOSRecoverySession) throws {
    while session.phase == .confirming {
      try session.chooseQuiz(generation: session.quizGeneration, position: 0)
    }
  }

  private func choosePublicQuiz(_ ui: NativeRecoveryTestUI, option: Int) throws {
    let control = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
      .compactMap { $0 as? UIButton }.first {
        $0.accessibilityIdentifier == "vault.native.recovery.quiz_option_\(option + 1)"
      })
    XCTAssertTrue(control.isEnabled)
    control.sendActions(for: .touchUpInside)
    XCTAssertFalse(control.isUserInteractionEnabled)
    // Native validation has already run; wait only for presentation feedback.
    let deadline = Date().addingTimeInterval(1.5)
    while control.isDescendant(of: ui.controller.view), Date() < deadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    XCTAssertFalse(control.isDescendant(of: ui.controller.view))
  }

  private func finishPublicQuiz(_ ui: NativeRecoveryTestUI) throws {
    for _ in 0..<24 { try choosePublicQuiz(ui, option: 0) }
  }

  private func assertPublicBackupDetached(_ ui: NativeRecoveryTestUI,
                                          file: StaticString = #filePath,
                                          line: UInt = #line) {
    XCTAssertNil(ui.presenter.presentedViewController, file: file, line: line)
    XCTAssertNil(ui.controller.presentingViewController, file: file, line: line)
    XCTAssertNil(ui.controller.viewIfLoaded?.window, file: file, line: line)
    XCTAssertTrue(ui.presenter.view.accessibilityElementsHidden, file: file, line: line)
    XCTAssertTrue(ui.controller.view.accessibilityElementsHidden, file: file, line: line)
    XCTAssertFalse(NativeRecoveryTestUI.descendants(ui.presenter.view)
      .contains { $0 is IOSSecretWordCell }, file: file, line: line)
    XCTAssertFalse(NativeRecoveryTestUI.descendants(ui.controller.view)
      .contains { $0 is IOSSecretWordCell }, file: file, line: line)
    let covers = NativeRecoveryTestUI.descendants(ui.window).filter {
      $0.accessibilityIdentifier == "vault.native.setup_frame_cover" && !$0.isHidden && $0.alpha == 1
    }
    XCTAssertEqual(covers.count, 1, file: file, line: line)
    XCTAssertTrue(ui.window.subviews.last === covers.first, file: file, line: line)
    XCTAssertEqual(covers.first?.isOpaque, true, file: file, line: line)
    XCTAssertEqual(covers.first?.isHidden, false, file: file, line: line)
    XCTAssertEqual(covers.first?.alpha, 1, file: file, line: line)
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
    XCTAssertTrue(oldOptions.isDisjoint(with: (1..<5).compactMap(session.quizOption)))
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

  func testRestoreSpringContinuesAndCloseClearsIndexView() throws {
    let shown = expectation(description: "restore spring shown")
    let done = expectation(description: "restore spring retired")
    var ui: NativeRecoveryTestUI!
    try onMain {
      ui = try NativeRecoveryTestUI(IOSRecoveryViewController(testMode: .restore,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      try ui.typeAndSubmit("abandon")
      RunLoop.main.run(until: Date().addingTimeInterval(0.08))
      let before = ui.controller.testRestorePresentation
      XCTAssertGreaterThan(before.position, 0); XCTAssertLessThan(before.position, 1)
      XCTAssertGreaterThan(before.velocity, 0)
      try ui.typeAndSubmit("abandon")
      let after = ui.controller.testRestorePresentation
      XCTAssertEqual(after.position, before.position, accuracy: 0.05)
      XCTAssertEqual(after.velocity, before.velocity, accuracy: 1)
      XCTAssertTrue(after.clockActive); XCTAssertLessThanOrEqual(after.departingCount, 1)
      #if VAULT_NATIVE_POLISH_CAPTURE
      let profile = NativePolishCapture.Profile(name: "393-light", width: 393, height: 852, style: .light, category: .large)
      try NativePolishCapture.record("restore-retarget", profile: profile, controller: ui.controller, test: self)
      #endif
      ui.hide()
      XCTAssertFalse(ui.controller.testRestorePresentation.clockActive)
      XCTAssertEqual(ui.controller.testRestorePresentation.departingCount, 0)
      RunLoop.main.run(until: Date().addingTimeInterval(0.9))
      XCTAssertFalse(ui.controller.testRestorePresentation.clockActive)
      XCTAssertEqual(ui.controller.testRestorePresentation.departingCount, 0)
    }
    wait(for: [done], timeout: 8)
  }

  func testRetryUsesBalancedPublicCopy() throws {
    let shown = expectation(description: "public retry balance")
    let done = expectation(description: "public retry balance retired")
    let native = RecoveryFaultNative(); native.publicDisplay = true
    var ui: NativeRecoveryTestUI!
    try onMain {
      ui = try NativeRecoveryTestUI(IOSRecoveryViewController(testMode: .create, native: native,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      try ui.startBackupQuiz()
      for _ in 0..<3 { try choosePublicQuiz(ui, option: 1) }
      ui.controller.view.layoutIfNeeded()
      let detail = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? IOSNativeTextLabel }
        .first { $0.accessibilityLabel == IOSNativeCopy.backupQuizCheckPaperBody })
      XCTAssertEqual(detail.testBalancedPublicLines().first, "Three choices were wrong.")
      XCTAssertEqual(detail.testBalancedPublicLines().count, 3)
      ui.hide()
    }
    wait(for: [done], timeout: 8)
  }

  func testQuizFeedbackCannotReopenAfterClose() throws {
    let shown = expectation(description: "public quiz shown")
    let done = expectation(description: "feedback owner retired")
    let native = RecoveryFaultNative(); native.publicDisplay = true
    var ui: NativeRecoveryTestUI!
    try onMain {
      ui = try NativeRecoveryTestUI(IOSRecoveryViewController(testMode: .create, native: native,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      try ui.startBackupQuiz()
      let choice = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? UIButton }
        .first { $0.accessibilityIdentifier == "vault.native.recovery.quiz_option_2" })
      choice.sendActions(for: .touchUpInside)
      XCTAssertEqual(native.confirmationChecks, 1)
      XCTAssertFalse(choice.isUserInteractionEnabled)
      ui.controller.close()
      RunLoop.main.run(until: Date().addingTimeInterval(0.6))
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view).allSatisfy { !($0 is IOSSecretWordCell) })
      XCTAssertEqual(native.confirmationChecks, 1)
      XCTAssertEqual(native.aborts, 1)
      ui.hide()
    }
    wait(for: [done], timeout: 8)
  }

  func testBackupFailureUIReissuesChoicesAndReshowsTheSameDraft() throws {
    let shown = expectation(description: "public quiz presented")
    let done = expectation(description: "public quiz closed")
    let native = RecoveryFaultNative(); native.publicDisplay = true
    let committer = ManualRecoveryCommitter()
    var ui: NativeRecoveryTestUI!
    try onMain {
      ui = try NativeRecoveryTestUI(IOSRecoveryViewController(testMode: .create, native: native,
        committer: committer, capture: { .safe }) { _ in done.fulfill() }, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      try ui.startBackupQuiz()
      for attempt in 1...3 {
        let stale = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
          .compactMap { $0 as? UIButton }.first {
            $0.accessibilityIdentifier == "vault.native.recovery.quiz_option_2"
          })
        try choosePublicQuiz(ui, option: 1)
        stale.sendActions(for: .touchUpInside)
        XCTAssertEqual(native.confirmationChecks, attempt)
        let views = NativeRecoveryTestUI.descendants(ui.controller.view)
        let labels = views.compactMap { ($0 as? UILabel)?.text }
        XCTAssertFalse(labels.contains(IOSNativeCopy.backupConfirmed))
        XCTAssertFalse(views.contains { $0 is IOSSecretWordCell || $0 is UITextField })
        XCTAssertTrue(labels.contains(attempt < 3
          ? IOSNativeCopy.backupQuizTries(3 - attempt) : IOSNativeCopy.backupQuizCheckPaper))
      }
      XCTAssertNil(committer.token)
      XCTAssertEqual(native.aborts, 0)
      try ui.click(IOSNativeCopy.backupQuizShowWords)
      XCTAssertEqual(native.creates, 1)
      XCTAssertEqual(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? IOSSecretWordCell }.count, 24)
      ui.hide()
    }
    wait(for: [done], timeout: 8)
  }

  func testSetupCloseReportsExhaustionOnlyAfterThreeFailedChoices() throws {
    for exhausted in [false, true] {
      for closeWithButton in [false, true] {
        let shown = expectation(description: "setup close state shown")
        let done = expectation(description: "setup close result after dismissal")
        let native = RecoveryFaultNative(); native.publicDisplay = true
        let committer = ManualRecoveryCommitter()
        var ui: NativeRecoveryTestUI!
        try onMain {
          ui = try NativeRecoveryTestUI(IOSRecoveryViewController(testMode: .create, native: native,
            committer: committer, capture: { .safe }) { result in
            self.assertFailure(result, exhausted ? .backupExhausted : .cancelled)
            done.fulfill()
          }, shown: { shown.fulfill() })
        }
        wait(for: [shown], timeout: 8)
        try onMain {
          if exhausted {
            try ui.startBackupQuiz()
            for _ in 0..<3 { try choosePublicQuiz(ui, option: 1) }
            let views = NativeRecoveryTestUI.descendants(ui.controller.view)
            let exhausted = try XCTUnwrap(views.first {
              $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryConfirmationExhausted
            })
            let progress = try XCTUnwrap(views.compactMap { $0 as? IOSNativeSetupProgress }.first)
            XCTAssertEqual(progress.accessibilityLabel, IOSNativeCopy.setupProgress(step: 3, count: 3, name: IOSNativeCopy.setupBackupStep))
            XCTAssertEqual(progress.fraction, 0.08)
            ui.controller.view.layoutIfNeeded()
            XCTAssertLessThan(progress.convert(progress.bounds, to: ui.controller.view).minY,
              exhausted.convert(exhausted.bounds, to: ui.controller.view).minY)
          }
          if closeWithButton {
            let close = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
              .compactMap { $0 as? UIButton }.first {
                $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryCancel
              })
            close.sendActions(for: .touchUpInside)
          } else {
            ui.presenter.dismiss(animated: false)
          }
          XCTAssertNil(committer.token)
        }
        wait(for: [done], timeout: 8)
        onMain {
          XCTAssertTrue(ui.controller.testShieldVisible)
          XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view)
            .compactMap { $0 as? IOSSecretWordCell }.allSatisfy { $0.accessibilityValue == nil })
          XCTAssertEqual(native.confirmationChecks, exhausted ? 3 : 0)
          XCTAssertEqual(native.aborts, 1)
          XCTAssertEqual(native.resets, 0)
          ui.hide()
        }
      }
    }
  }

  func testBackupConfirmationFailureCatalog() throws {
    #if VAULT_NATIVE_POLISH_CAPTURE
    for profile in NativePolishCapture.n1Profiles {
      let shown = expectation(description: "public quiz capture shown")
      let done = expectation(description: "public quiz capture closed")
      let native = RecoveryFaultNative(); native.publicDisplay = true
      var ui: NativeRecoveryTestUI!
      try onMain {
        let controller = IOSRecoveryViewController(testMode: .create, native: native,
          committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }
        controller.overrideUserInterfaceStyle = profile.style
        ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
      }
      wait(for: [shown], timeout: 8)
      NativePolishCapture.awaitEntryEndpoint(controller: ui.controller, test: self)
      try onMain {
        NativePolishCapture.apply(profile, to: ui.controller)
      }
      try NativePolishCapture.captureState("backup-quiz-words-hidden", profile: profile, controller: ui.controller, test: self)
      try onMain { try ui.showSetupWordsIfNeeded() }
      try NativePolishCapture.captureState("backup-quiz-words-revealed", profile: profile, controller: ui.controller, test: self)
      try onMain { try ui.startBackupQuiz() }
      try NativePolishCapture.captureState("backup-quiz-first-word", profile: profile, controller: ui.controller, test: self)
      try onMain { try choosePublicQuiz(ui, option: 1) }
      try NativePolishCapture.captureState("backup-quiz-retry", profile: profile, controller: ui.controller, test: self)
      try onMain { for _ in 0..<2 { try choosePublicQuiz(ui, option: 1) } }
      try NativePolishCapture.captureState("backup-quiz-exhausted", profile: profile, controller: ui.controller, test: self)
      try onMain { try ui.click(IOSNativeCopy.backupQuizShowWords) }
      try NativePolishCapture.captureState("backup-quiz-words-again", profile: profile, controller: ui.controller, test: self)
      try onMain { try ui.startBackupQuiz() }
      try NativePolishCapture.captureState("backup-quiz-restart", profile: profile, controller: ui.controller, test: self)
      try onMain { try finishPublicQuiz(ui) }
      try NativePolishCapture.captureState("backup-quiz-success", profile: profile, controller: ui.controller, test: self)
      onMain { ui.hide() }
      wait(for: [done], timeout: 8)
    }
    #else
    throw XCTSkip("Excluded public native capture harness is not enabled")
    #endif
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

  func testCreationShowsSaveOnlyAfterTwentyFourChoices() throws {
    let shown = expectation(description: "public quiz shown")
    let done = expectation(description: "public quiz closed")
    let native = RecoveryFaultNative(); native.publicDisplay = true
    let committer = ManualRecoveryCommitter()
    var ui: NativeRecoveryTestUI!
    try onMain {
      ui = try NativeRecoveryTestUI(IOSRecoveryViewController(testMode: .create, native: native,
        committer: committer, capture: { .safe }) { _ in done.fulfill() }, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      try ui.startBackupQuiz()
      for index in 1...24 {
        let views = NativeRecoveryTestUI.descendants(ui.controller.view)
        XCTAssertFalse(views.contains { $0 is IOSSecretWordCell || $0 is UITextField })
        XCTAssertTrue(views.compactMap { ($0 as? UILabel)?.text }.contains(IOSNativeCopy.backupQuizSelectWord(index)))
        XCTAssertFalse(views.contains { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoverySave })
        try choosePublicQuiz(ui, option: 0)
      }
      XCTAssertEqual(native.confirmationChecks, 24)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { ($0 as? UILabel)?.text }.contains(IOSNativeCopy.backupConfirmed))
      XCTAssertNil(committer.token, "The quiz doesn't start a protected save")
      ui.hide()
    }
    wait(for: [done], timeout: 8)
  }

  func testOldQuizOptionCannotAnswerTheNextWord() throws {
    let native = RecoveryFaultNative(); native.publicDisplay = true
    let committer = ManualRecoveryCommitter()
    let shown = expectation(description: "public backup shown")
    let done = expectation(description: "public backup closed")
    var ui: NativeRecoveryTestUI!
    try onMain {
      ui = try NativeRecoveryTestUI(IOSRecoveryViewController(testMode: .create, native: native,
        committer: committer, capture: { .safe }) { result in
          self.assertFailure(result, .cancelled)
          done.fulfill()
        },
        shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      try ui.startBackupQuiz()
      let stale = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? UIButton }.first {
          $0.accessibilityIdentifier == "vault.native.recovery.quiz_option_1"
        })
      stale.sendActions(for: .touchUpInside)
      stale.sendActions(for: .touchUpInside)
      XCTAssertEqual(native.confirmationChecks, 1)
      XCTAssertFalse(stale.isUserInteractionEnabled)
      // The native choice is consumed now; only its public feedback waits.
      let deadline = Date().addingTimeInterval(1.5)
      while stale.isDescendant(of: ui.controller.view), Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
      }
      XCTAssertFalse(stale.isDescendant(of: ui.controller.view))
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { ($0 as? UILabel)?.text }.contains(IOSNativeCopy.backupQuizSelectWord(2)))
      stale.sendActions(for: .touchUpInside)
      XCTAssertEqual(native.confirmationChecks, 1)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { ($0 as? UILabel)?.text }.contains(IOSNativeCopy.backupQuizSelectWord(2)))
      XCTAssertFalse(ui.controller.testRecoveryInputIsFirstResponder)
      XCTAssertNil(committer.token)
      ui.hide()
    }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(native.confirmationChecks, 1)
    XCTAssertEqual(native.aborts, 1)
    XCTAssertEqual(native.resets, 0)
    XCTAssertNil(committer.token)
  }

  func testNativeVaultIconsLoadApprovedTemplateAssets() {
    XCTAssertEqual(IOSVaultIcon.allCases.map(\.rawValue),
      ["back", "check", "close", "eye", "lock", "shield", "warning", "priority_high", "chevron_right"])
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

  #if VAULT_NATIVE_POLISH_CAPTURE
  #endif

  func testOnlyYoungSerifMediumRegistersBundledFontWithLiningFigures() throws {
    try IOSRecoveryStyle.registerFonts()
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

  func testCreateWarningAndConfirmedMarkUseApprovedPresentation() throws {
    for style in [UIUserInterfaceStyle.light, .dark] {
      let shown = expectation(description: "public native create shown")
      let done = expectation(description: "public native create closed")
      let native = RecoveryFaultNative(); native.publicDisplay = true
      var ui: NativeRecoveryTestUI!
      try onMain {
        let controller = IOSRecoveryViewController(testMode: .create, native: native,
          committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }
        controller.overrideUserInterfaceStyle = style
        ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
      }
      wait(for: [shown], timeout: 8)
      try onMain {
        try ui.showSetupWordsIfNeeded()
        let intro = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
          .compactMap { $0 as? IOSSeedPhraseIntro }.first)
        XCTAssertEqual(NativeRecoveryTestUI.descendants(intro)
          .compactMap { ($0 as? UILabel)?.text },
          [IOSNativeCopy.setupPhraseTitle, IOSNativeCopy.setupPhrasePaper])
        let introTitle = try XCTUnwrap(NativeRecoveryTestUI.descendants(intro)
          .compactMap { $0 as? UILabel }.first { $0.text == IOSNativeCopy.setupPhraseTitle })
        XCTAssertEqual(introTitle.font.fontName,
          IOSVaultFoundation.title2.font(compatibleWith: introTitle.traitCollection).fontName)
        XCTAssertTrue(introTitle.font.fontDescriptor.symbolicTraits.contains(.traitBold))
        ui.controller.view.layoutIfNeeded()
        let notice = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
          .compactMap { $0 as? IOSNativeDashedNotice }.first)
        let noteViews = NativeRecoveryTestUI.descendants(notice)
        let message = try XCTUnwrap(noteViews.compactMap { $0 as? UILabel }.first)
        XCTAssertEqual(message.text, IOSNativeCopy.setupPhraseNotice)
        XCTAssertEqual(message.textAlignment, .center)
        XCTAssertEqual(notice.backgroundColor, .clear)
        let shield = try XCTUnwrap(noteViews.compactMap { $0 as? UIImageView }.first)
        XCTAssertNotNil(shield.image)
        XCTAssertEqual(shield.bounds.size, CGSize(width: 28, height: 28))
        XCTAssertEqual(shield.convert(shield.bounds, to: notice).midX, notice.bounds.midX, accuracy: 0.5)
        XCTAssertEqual(shield.convert(shield.bounds, to: notice).midY, 14, accuracy: 0.5)
        XCTAssertTrue(shield.superview?.accessibilityElementsHidden == true)
        try ui.startBackupQuiz()
        ui.controller.view.setNeedsLayout(); ui.controller.view.layoutIfNeeded()
        let header = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
          .compactMap { $0 as? IOSRecoveryTitleBar }.first)
        XCTAssertEqual(header.control.accessibilityLabel, IOSNativeCopy.walletPINBack)
        XCTAssertEqual(header.control.bounds.size, CGSize(width: 48, height: 48))
        let controls = NativeRecoveryTestUI.descendants(ui.controller.view)
        let progress = try XCTUnwrap(controls.compactMap { $0 as? IOSNativeSetupProgress }.first)
        XCTAssertEqual(progress.accessibilityLabel, "Step 3 of 3: Back up")
        XCTAssertEqual(progress.fraction, 0.08, accuracy: 0.001)
        XCTAssertFalse(controls.contains { $0 is UITextField })
        let prompt = try XCTUnwrap(controls.compactMap { $0 as? UILabel }.first {
          $0.text == IOSNativeCopy.backupQuizSelectWord(1)
        })
        XCTAssertEqual(prompt.font.fontName,
          IOSVaultFoundation.title.font(compatibleWith: prompt.traitCollection).fontName)
        try finishPublicQuiz(ui)
        let status = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
          .compactMap { $0 as? IOSNativeStatusContent }.first)
        status.layoutIfNeeded()
        let icon = try XCTUnwrap(NativeRecoveryTestUI.descendants(status).compactMap { $0 as? UIImageView }.first)
        XCTAssertEqual(icon.bounds.size, CGSize(width: 36, height: 36))
        XCTAssertFalse(try XCTUnwrap(icon.image).isSymbolImage)
        XCTAssertEqual(icon.tintColor.resolvedColor(with: icon.traitCollection),
          IOSRecoveryStyle.success.resolvedColor(with: icon.traitCollection))
        XCTAssertEqual(icon.superview?.layer.cornerRadius, 36)
        XCTAssertEqual(icon.superview?.layer.borderWidth, 0)
        ui.hide()
      }
      wait(for: [done], timeout: 8)
    }
  }

  func testCreatedSeedPhraseUsesOneRowMajorGridWithoutCopyingThePhrase() throws {
    for style in [UIUserInterfaceStyle.light, .dark] {
      try checkCreatedSeedPhraseGrid(style: style)
    }
  }

  private func checkCreatedSeedPhraseGrid(style: UIUserInterfaceStyle) throws {
    let shown = expectation(description: "public native secret passphrase shown")
    let done = expectation(description: "public native secret passphrase closed")
    let native = RecoveryFaultNative()
    native.publicDisplay = true
    var ui: NativeRecoveryTestUI!
    try onMain {
      let controller = IOSRecoveryViewController(testMode: .create, native: native,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }
      controller.overrideUserInterfaceStyle = style
      ui = try NativeRecoveryTestUI(controller, publicBackup: true, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      XCTAssertEqual(ui.publicBackupPhase, .backupIntroduction)
      assertPublicBackupDetached(ui)
      try ui.showSetupWordsIfNeeded()
      XCTAssertTrue(ui.presenter.presentedViewController === ui.controller)
      XCTAssertTrue(ui.controller.view.window === ui.window)
      for (width, category, columns) in [(393.0, UIContentSizeCategory.large, 3),
                                          (320.0, .accessibilityExtraExtraLarge, 1),
                                          (1024.0, .large, 3)] {
        let controller = ui.controller
        if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = category }
        controller.view.frame = CGRect(x: 0, y: 0, width: width, height: 740)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        let descendants = NativeRecoveryTestUI.descendants(controller.view)
        let ids = (1...24).map(IOSNativeAccessibilityID.recoveryWord)
        let cells = descendants.compactMap { $0 as? IOSSecretWordCell }
        XCTAssertEqual(cells.compactMap(\.accessibilityIdentifier), ids)
        XCTAssertEqual(cells.map(\.accessibilityValue), (Array(repeating: "abandon", count: 23) + ["art"]).map(Optional.some))
        let grid = try XCTUnwrap(descendants.compactMap { $0 as? IOSSecretWordGrid }.first)
        XCTAssertEqual(grid.columns, columns)
        XCTAssertEqual(grid.arrangedSubviews.count, 24 / columns)
        for (row, stack) in grid.arrangedSubviews.enumerated() {
          XCTAssertEqual((stack as? UIStackView)?.arrangedSubviews.compactMap(\.accessibilityIdentifier),
            Array(ids[(row * columns)..<((row + 1) * columns)]))
        }
        let card = try XCTUnwrap(grid.superview as? IOSSeedPhraseCard)
        XCTAssertEqual(card.layer.cornerRadius, 28)
        XCTAssertEqual(card.directionalLayoutMargins.leading, 12)
        XCTAssertEqual(card.directionalLayoutMargins.top, 12)
        XCTAssertLessThanOrEqual(card.bounds.width, 520.5)
        XCTAssertEqual(card.convert(card.bounds, to: controller.view).midX,
          controller.view.bounds.midX, accuracy: 1)
        XCTAssertEqual((grid.accessibilityElements as? [UIView])?.compactMap(\.accessibilityIdentifier), ids)
        let scroll = try XCTUnwrap(descendants.compactMap { $0 as? UIScrollView }.first)
        grid.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        if columns < 3 { XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height) }
        let last = try XCTUnwrap(cells.last)
        let rect = last.convert(last.bounds, to: scroll)
        XCTAssertFalse(rect.isEmpty)
        scroll.scrollRectToVisible(rect, animated: false)
        scroll.layoutIfNeeded()
        XCTAssertTrue(scroll.bounds.insetBy(dx: -1, dy: -1).contains(last.convert(last.bounds, to: scroll)))
        let attachment = XCTAttachment(data: ui.captureVerifiedPublicFixture(), uniformTypeIdentifier: "public.png")
        attachment.name = "public-handoff-create-grid-\(Int(width))-\(style == .dark ? "dark" : "light").png"
        attachment.lifetime = .keepAlways
        add(attachment)
      }
      try ui.startBackupQuiz()
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? IOSSecretWordCell }.isEmpty)
      ui.hide()
    }
    wait(for: [done], timeout: 8)
  }

  func testPublicTitleUsesApprovedLineBoxesWithoutClippingGlyphs() throws {
    try IOSRecoveryStyle.registerFonts()
    try onMain {
      for size in [CGFloat(24), CGFloat(28)] {
        let label = IOSNativeTitleLabel(size: size)
        label.text = "Your 24 recovery words\nPrivacy by default"
        label.frame = CGRect(x: 0, y: 0, width: 500, height: 200)
        label.setNeedsLayout(); label.layoutIfNeeded()
        let text = try XCTUnwrap(label.attributedText)
        let paragraph = try XCTUnwrap(text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        let line = size == 24 ? CGFloat(28) : 32
        XCTAssertEqual(paragraph.minimumLineHeight, line, accuracy: 0.01)
        XCTAssertEqual(paragraph.maximumLineHeight, line, accuracy: 0.01)
        let measured = label.sizeThatFits(CGSize(width: 500, height: CGFloat.greatestFiniteMagnitude))
        XCTAssertLessThanOrEqual(measured.height, line * 2 + 1)
        for value in ["Your 24 recovery words", "Privacy by default"] {
          let run = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: [.font: label.font!]))
          let ink = CTLineGetBoundsWithOptions(run, .useGlyphPathBounds)
          XCTAssertLessThanOrEqual(ink.height, line, "The actual public title glyphs fit the approved line box")
        }
      }
    }
  }

  func testNativeTitleFitsWholeWordsAtLargeTextWithoutReducingBodyScale() throws {
    try IOSRecoveryStyle.registerFonts()
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
      let previous = scene.windows.first { $0.isKeyWindow }
      let window = UIWindow(windowScene: scene), parent = UIViewController(), child = UIViewController()
      window.rootViewController = parent; window.makeKeyAndVisible()
      defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
      parent.addChild(child); parent.view.addSubview(child.view); child.didMove(toParent: parent)
      child.view.frame = CGRect(x: 0, y: 0, width: 320, height: 568)
      if #available(iOS 17.0, *) { child.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge }
      child.view.setNeedsLayout(); child.view.layoutIfNeeded()
      let title = IOSNativeTitleLabel(size: 28); title.text = "Open hidden vault"
      child.view.addSubview(title)
      let preferred = IOSRecoveryStyle.serif(28, compatibleWith: title.traitCollection)
      let preferredWordWidth = title.text!.split(separator: " ").map {
        (String($0) as NSString).size(withAttributes: [.font: preferred]).width
      }.max()!
      let narrowWidth = min(184, floor(preferredWordWidth) - 8)
      XCTAssertGreaterThan(preferredWordWidth, narrowWidth)
      title.frame = CGRect(x: 0, y: 0, width: narrowWidth, height: 240)
      title.setNeedsLayout(); title.layoutIfNeeded()
      print("N1 public trait metrics controller=\(child.traitCollection.preferredContentSizeCategory.rawValue) view=\(child.view.traitCollection.preferredContentSizeCategory.rawValue) label=\(title.traitCollection.preferredContentSizeCategory.rawValue) systemBody=\(UIFont.preferredFont(forTextStyle: .body, compatibleWith: child.traitCollection).pointSize) controllerGeist=\(IOSRecoveryStyle.font(16, "Regular", compatibleWith: child.traitCollection).pointSize) labelGeist=\(IOSRecoveryStyle.font(16, "Regular", compatibleWith: title.traitCollection).pointSize) preferredTitle=\(preferred.pointSize) fittedTitle=\(title.font.pointSize)")
      let widest = title.text!.split(separator: " ").map {
        (String($0) as NSString).size(withAttributes: [.font: title.font!]).width
      }.max()!
      XCTAssertLessThanOrEqual(widest, title.bounds.width)
      XCTAssertLessThan(title.font.pointSize, preferred.pointSize)
      let body = IOSRecoveryStyle.font(16, "Regular", compatibleWith: title.traitCollection)
      XCTAssertGreaterThan(body.pointSize, 16)
    }
  }

  func testNativeStatusTitleCapsScaleWithoutChangingGeneralTitleOrBody() throws {
    try IOSRecoveryStyle.registerFonts()
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
      let previous = scene.windows.first { $0.isKeyWindow }
      let window = UIWindow(windowScene: scene), parent = UIViewController(), child = UIViewController()
      window.rootViewController = parent; window.makeKeyAndVisible()
      defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
      parent.addChild(child); parent.view.addSubview(child.view); child.didMove(toParent: parent)
      child.view.frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
      if #available(iOS 17.0, *) {
        child.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
      }
      child.view.setNeedsLayout(); child.view.layoutIfNeeded()

      let status = IOSNativeStatusContent(title: IOSNativeCopy.backupConfirmed,
        body: IOSNativeCopy.backupConfirmedDetail)
      let general = IOSNativeTitleLabel(size: 28)
      general.text = IOSNativeCopy.recoveryContinue
      let body = IOSNativeTextLabel()
      body.text = IOSNativeCopy.backupConfirmedDetail
      for view in [status, general, body] {
        child.view.addSubview(view)
        view.frame = CGRect(x: 0, y: 0, width: 1000, height: 240)
        view.setNeedsLayout(); view.layoutIfNeeded()
      }

      let traits = child.traitCollection
      let expectedGeneral = IOSRecoveryStyle.serif(28, compatibleWith: traits).pointSize
      let expectedBody = IOSRecoveryStyle.font(15, "Regular", compatibleWith: traits).pointSize
      XCTAssertEqual(status.titleLabel.font.pointSize, 42, accuracy: 0.01)
      XCTAssertEqual(general.font.pointSize, expectedGeneral, accuracy: 0.01)
      XCTAssertGreaterThan(general.font.pointSize, status.titleLabel.font.pointSize)
      XCTAssertEqual(body.font.pointSize, expectedBody, accuracy: 0.01)
      XCTAssertGreaterThan(body.font.pointSize, 15)

      _ = status.titleLabel.sizeThatFits(CGSize(width: 1000, height: 240))
      let paragraph = try XCTUnwrap(status.titleLabel.attributedText?
        .attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
      XCTAssertEqual(paragraph.maximumLineHeight, 48, accuracy: 0.01)
      XCTAssertEqual(status.titleLabel.attributedText?.string, IOSNativeCopy.backupConfirmed)
    }
  }

  func testBackupStatusTitleFitsAgainstTheAvailableWidthAtLargeText() throws {
    try onMain {
      let host = UIViewController()
      host.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
      if #available(iOS 17.0, *) { host.traitOverrides.preferredContentSizeCategory = .large }
      let status = IOSNativeStatusContent(title: IOSNativeCopy.backupConfirmed,
        body: IOSNativeCopy.backupConfirmedDetail, icon: .check, backupPresentation: true)
      host.view.addSubview(status)
      for (width, category) in [(CGFloat(393), UIContentSizeCategory.large), (320, .accessibilityLarge)] {
        if #available(iOS 17.0, *) { host.traitOverrides.preferredContentSizeCategory = category }
        host.view.frame.size.width = width
        // Production supplies the 24-point gutter on the containing column.
        status.frame = host.view.bounds.insetBy(dx: 24, dy: 0)
        host.view.setNeedsLayout(); host.view.layoutIfNeeded()
        status.setNeedsLayout(); status.layoutIfNeeded()
        let label = status.titleLabel
        XCTAssertEqual(status.safeAreaLayoutGuide.layoutFrame.width, width - 48, accuracy: 0.5)
        XCTAssertEqual(label.bounds.width, status.safeAreaLayoutGuide.layoutFrame.width, accuracy: 0.5)
        XCTAssertEqual(label.bounds.width, width - 48, accuracy: 0.5)
        let fittedSize = label.font.pointSize
        XCTAssertGreaterThanOrEqual(fittedSize, IOSVaultFoundation.title.size)
        XCTAssertEqual(fittedSize,
          IOSVaultFoundation.title.font(compatibleWith: label.traitCollection).pointSize, accuracy: 0.01)
        XCTAssertEqual(label.text, IOSNativeCopy.backupConfirmed)
        XCTAssertEqual(label.attributedText?.string, IOSNativeCopy.backupConfirmed)
        XCTAssertEqual(label.textAlignment, .center)
        let measured = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
        XCTAssertLessThanOrEqual(measured.height, label.bounds.height + 0.5)
        let longestWord = IOSNativeCopy.backupConfirmed.split(whereSeparator: { $0.isWhitespace })
          .map { (String($0) as NSString).size(withAttributes: [.font: label.font!]).width }.max() ?? 0
        XCTAssertLessThanOrEqual(longestWord, label.bounds.width)
        label.setNeedsLayout(); label.layoutIfNeeded()
        XCTAssertEqual(label.font.pointSize, fittedSize, accuracy: 0.01)
      }
    }
  }

  #if VAULT_NATIVE_POLISH_CAPTURE
  func testNativeStatusTitleC10PublicCatalog() throws {
    try IOSRecoveryStyle.registerFonts()
    let scene = try waitForForegroundScene()
    func capture(_ profile: NativePolishCapture.Profile) throws {
      var window: UIWindow!, previous: UIWindow?
      var status: IOSNativeStatusContent!
      var control: UIViewController!, leftTitle: IOSNativeTitleLabel!
      var body: IOSNativeTextLabel!, button: IOSRecoveryButton!
      try onMain {
        previous = scene.windows.first { $0.isKeyWindow }
        window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = profile.style
        let shared = UIViewController()
        shared.view.backgroundColor = IOSRecoveryStyle.ground
        status = IOSNativeStatusContent(title: IOSNativeCopy.backupConfirmed,
          body: IOSNativeCopy.backupConfirmedDetail)
        status.translatesAutoresizingMaskIntoConstraints = false
        shared.view.addSubview(status)
        NSLayoutConstraint.activate([
          status.leadingAnchor.constraint(equalTo: shared.view.leadingAnchor),
          status.trailingAnchor.constraint(equalTo: shared.view.trailingAnchor),
          status.topAnchor.constraint(equalTo: shared.view.topAnchor),
          status.bottomAnchor.constraint(equalTo: shared.view.bottomAnchor),
        ])
        window.rootViewController = shared; window.makeKeyAndVisible()
        try NativePolishCapture.record("c10-shared-status", profile: profile,
          controller: shared, test: self)
      }
      defer { onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() } }
      try onMain {
        control = UIViewController()
        control.view.backgroundColor = IOSRecoveryStyle.ground
        let scroll = IOSNativeOverflowScrollView(); scroll.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView(); stack.axis = .vertical; stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        leftTitle = IOSNativeTitleLabel(size: 28)
        leftTitle.text = IOSNativeCopy.passphraseTitle; leftTitle.textAlignment = .left
        body = IOSNativeTextLabel(); body.text = IOSNativeCopy.passphraseExplanation
        button = IOSRecoveryButton(title: IOSNativeCopy.openWallet, filled: true)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true
        stack.addArrangedSubview(leftTitle); stack.addArrangedSubview(body); stack.addArrangedSubview(button)
        control.view.addSubview(scroll); scroll.addSubview(stack)
        NSLayoutConstraint.activate([
          scroll.leadingAnchor.constraint(equalTo: control.view.leadingAnchor),
          scroll.trailingAnchor.constraint(equalTo: control.view.trailingAnchor),
          scroll.topAnchor.constraint(equalTo: control.view.topAnchor),
          scroll.bottomAnchor.constraint(equalTo: control.view.bottomAnchor),
          stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
          stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
          stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 24),
          stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
          stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
        ])
        window.rootViewController = control
        try NativePolishCapture.record("c10-unclamped-controls", profile: profile,
          controller: control, test: self)

        let traits = control.traitCollection
        let expectedStatus = min(IOSRecoveryStyle.serif(28, compatibleWith: traits).pointSize, 42)
        let expectedTitle = IOSRecoveryStyle.serif(28, compatibleWith: traits).pointSize
        let expectedBody = IOSRecoveryStyle.font(15, "Regular", compatibleWith: traits).pointSize
        let expectedButton = IOSRecoveryStyle.font(16, "Medium", compatibleWith: traits).pointSize
        XCTAssertEqual(status.titleLabel.font.pointSize, expectedStatus, accuracy: 0.01)
        XCTAssertEqual(leftTitle.font.pointSize, expectedTitle, accuracy: 0.01)
        XCTAssertEqual(body.font.pointSize, expectedBody, accuracy: 0.01)
        XCTAssertEqual(button.titleLabel?.font.pointSize ?? 0, expectedButton, accuracy: 0.01)

        func lineHeight(_ label: UILabel) -> CGFloat {
          guard let attributed = label.attributedText, attributed.length > 0,
                let paragraph = attributed.attribute(.paragraphStyle, at: 0,
                  effectiveRange: nil) as? NSParagraphStyle else { return label.font.lineHeight }
          return paragraph.maximumLineHeight
        }
        let facts: [String: Any] = [
          "profile": profile.name, "public_fixture_only": true,
          "shared_component_not_full_wallet_flow": true,
          "status_title_point_size": status.titleLabel.font.pointSize,
          "status_title_line_height": lineHeight(status.titleLabel),
          "left_title_point_size": leftTitle.font.pointSize,
          "body_point_size": body.font.pointSize,
          "body_line_height": lineHeight(body),
          "button_point_size": button.titleLabel?.font.pointSize ?? 0,
          "status_maximum_point_size": 42,
        ]
        let attachment = XCTAttachment(data: try JSONSerialization.data(
          withJSONObject: facts, options: [.sortedKeys]), uniformTypeIdentifier: "public.json")
        attachment.name = "polish-ios-c10-metrics-\(profile.name).json"
        attachment.lifetime = .keepAlways; add(attachment)
      }
    }
    for profile in NativePolishCapture.n1Profiles { try capture(profile) }
  }
  #endif

  func testSecretWordHeaderWrapsLongTitleWithoutScalingOrClipping() throws {
    try IOSRecoveryStyle.registerFonts()
    onMain {
      let host = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
      let header = IOSSecretWordHeader(
        title: "Words before mixing",
        closeLabel: "Close",
        close: {}
      )
      header.translatesAutoresizingMaskIntoConstraints = false
      host.addSubview(header)
      NSLayoutConstraint.activate([
        header.leadingAnchor.constraint(equalTo: host.leadingAnchor),
        header.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        header.topAnchor.constraint(equalTo: host.topAnchor),
      ])
      host.layoutIfNeeded()

      XCTAssertEqual(header.titleLabel.numberOfLines, 0)
      XCTAssertFalse(header.titleLabel.adjustsFontSizeToFitWidth)
      XCTAssertGreaterThan(header.bounds.height, header.titleLabel.font.lineHeight)
      XCTAssertLessThanOrEqual(header.titleLabel.frame.maxY, header.bounds.maxY)
    }
  }

  func testDisabledConfirmBackupButtonUsesDedicatedSurfaceWithoutOpacityFade() throws {
    try IOSRecoveryStyle.registerFonts()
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
    try IOSRecoveryStyle.registerFonts()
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

  func testSensitiveAccessibilityFrozenWordCellPublishesItsIndividualValue() {
    onMain {
      let cell = IOSSecretWordCell(position: 0, label: "Word 1", readWord: { "abandon" })
      XCTAssertTrue(cell.isAccessibilityElement)
      XCTAssertTrue(cell.accessibilityLabel == "Word 1")
      XCTAssertTrue(cell.accessibilityValue == "abandon",
                    "Characterization only: the current word value is intentionally available to VoiceOver")
      XCTAssertNil(cell.accessibilityHint)
    }
  }
  #if VAULT_NATIVE_POLISH_CAPTURE
  func testNativeTitlesBalanceWithoutChangingWordsOrLineCount() throws {
    try onMain {
      try IOSRecoveryStyle.registerFonts()
      for alignment in [NSTextAlignment.left, .center] {
        let label = IOSNativeTitleLabel(size: 28)
        let original = IOSNativeCopy.phraseTitle
        label.text = original; label.textAlignment = alignment
        label.frame = CGRect(x: 0, y: 0, width: 250, height: 160)
        label.layoutIfNeeded()
        let full = label.bounds
        let balanced = label.balancedTextRect(in: full)
        XCTAssertGreaterThan(label.lineCount(at: full.width), 1)
        XCTAssertEqual(label.lineCount(at: balanced.width), label.lineCount(at: full.width))
        XCTAssertLessThan(balanced.width, full.width)
        XCTAssertEqual(label.text, original); XCTAssertEqual(label.attributedText?.string, original)
        XCTAssertEqual(label.font.fontName, "YoungSerif-Medium")
        XCTAssertEqual(balanced.minX, alignment == .center ? (full.width - balanced.width) / 2 : 0, accuracy: 0.01)
      }
      let single = IOSNativeTitleLabel(size: 24); single.text = "Wallet"
      single.frame = CGRect(x: 0, y: 0, width: 320, height: 56); single.layoutIfNeeded()
      XCTAssertEqual(single.balancedTextRect(in: single.bounds), single.bounds)
    }
  }
  func testNativePublicCopyKeepsScaledFixedLineHeights() throws {
    try onMain {
      try IOSRecoveryStyle.registerFonts()
      for (size, line) in [(CGFloat(15), CGFloat(22)), (14, 21), (14, 20)] {
        let label = IOSNativeTextLabel(size: size, lineHeight: line)
        label.text = IOSNativeCopy.passphraseExplanation
        for category in [UIContentSizeCategory.large, .accessibilityLarge] {
          let traits = UITraitCollection(preferredContentSizeCategory: category)
          label.font = IOSRecoveryStyle.font(size, "Regular", compatibleWith: traits)
          _ = label.sizeThatFits(CGSize(width: 288, height: 2000))
          let paragraph = label.attributedText?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
          XCTAssertEqual(paragraph?.maximumLineHeight ?? 0, label.font.pointSize * line / size, accuracy: 0.01)
          XCTAssertEqual(label.attributedText?.string, IOSNativeCopy.passphraseExplanation)
        }
      }
    }
  }
  func testNativeHeaderAndActiveCellKeepPublicGeometry() throws {
    try onMain {
      try IOSRecoveryStyle.registerFonts()
      let header = IOSSecretWordHeader(title: "", closeLabel: IOSNativeCopy.cancel) {}
      header.frame = CGRect(x: 16, y: 0, width: 358, height: 56); header.layoutIfNeeded()
      XCTAssertEqual(header.closeButton.bounds.size, CGSize(width: 44, height: 44))
      XCTAssertEqual(header.closeButton.center.y, 28, accuracy: 0.01)
      let cell = IOSSecretWordCell(position: 0, label: "Public fixture word", readWord: { "abandon" })
      let identifier = cell.accessibilityIdentifier
      cell.setCurrentInput(true); XCTAssertEqual(cell.layer.borderWidth, 2)
      cell.setCurrentInput(false); XCTAssertEqual(cell.layer.borderWidth, 1)
      XCTAssertEqual(cell.accessibilityValue, "abandon"); XCTAssertEqual(cell.accessibilityIdentifier, identifier)
    }
  }

  func testBackupAndCommittingAfterAt375Points() throws {
    let profile = NativePolishCapture.Profile(
      name: "375-light", width: 375, height: 812, style: .light, category: .large)
    let shown = expectation(description: "public backup shown")
    let done = expectation(description: "public backup cleaned up")
    let native = RecoveryFaultNative(); native.publicDisplay = true
    let committer = ManualRecoveryCommitter()
    var ui: NativeRecoveryTestUI!
    try onMain {
      let controller = IOSRecoveryViewController(testMode: .create, native: native,
        committer: committer, capture: { .safe }) { _ in done.fulfill() }
      controller.overrideUserInterfaceStyle = .light
      if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = .large }
      ui = try NativeRecoveryTestUI(controller) { shown.fulfill() }
    }
    wait(for: [shown], timeout: 8)
    NativePolishCapture.awaitEntryEndpoint(controller: ui.controller, test: self)
    defer {
      onMain { ui.hide(); committer.cleanup?(.success(())) }
      wait(for: [done], timeout: 8)
    }
    try onMain {
      try NativePolishCapture.record("backup-covered", profile: profile,
        controller: ui.controller, test: self)
      try ui.showSetupWordsIfNeeded()
      ui.controller.view.layoutIfNeeded()
      let descendants = NativeRecoveryTestUI.descendants(ui.controller.view)
      let cells = descendants.compactMap { $0 as? IOSSecretWordCell }
      XCTAssertEqual(cells.count, 24)
      XCTAssertEqual(cells.map(\.accessibilityValue), Array(repeating: "abandon", count: 23) + ["art"])
      let scroll = try XCTUnwrap(descendants.compactMap { $0 as? IOSNativeOverflowScrollView }.first)
      let warning = try XCTUnwrap(descendants.compactMap { $0 as? UILabel }.first {
        $0.text == IOSNativeCopy.setupPhraseNotice })
      XCTAssertLessThanOrEqual(warning.convert(warning.bounds, to: ui.controller.view).maxY,
        scroll.convert(scroll.bounds, to: ui.controller.view).maxY - 32)
      XCTAssertFalse(descendants.compactMap { $0 as? UILabel }.contains {
        $0.text == IOSNativeCopy.recoveryCardTotal })
      try NativePolishCapture.record("backup-revealed", profile: profile,
        controller: ui.controller, test: self)
      try ui.startBackupQuiz()
      try finishPublicQuiz(ui)
      let before = NativeRecoveryTestUI.descendants(ui.controller.view)
      let confirmed = try XCTUnwrap(before.compactMap { $0 as? UILabel }.first {
        $0.text == IOSNativeCopy.backupConfirmed })
      let originalSave = try XCTUnwrap(before.compactMap { $0 as? UIButton }.first {
        $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoverySave })
      try ui.click(IOSNativeCopy.saveWallet)
      let save = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? UIButton }.first {
          $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoverySave })
      XCTAssertFalse(save.isEnabled)
      XCTAssertTrue(save === originalSave)
      XCTAssertTrue(confirmed.isDescendant(of: ui.controller.view))
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? UIControl }.allSatisfy { !$0.isEnabled })
      save.sendActions(for: .touchUpInside)
      before.compactMap { $0 as? UIButton }.first {
        $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryCancel
      }?.sendActions(for: .touchUpInside)
      XCTAssertEqual(committer.submissions, 1)
      XCTAssertEqual(committer.cancels, 0)
      XCTAssertEqual(save.configuration?.showsActivityIndicator, true)
      XCTAssertEqual(save.accessibilityLabel, IOSNativeCopy.protectingVault)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? UILabel }.contains { $0.text == IOSNativeCopy.backupConfirmed })
      XCTAssertFalse(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? UILabel }.contains { $0.text == IOSNativeCopy.protectingVault })
      try NativePolishCapture.record("busy-save", profile: profile,
        controller: ui.controller, test: self)
    }
  }

  func testRestoreBusyContinueRetainsSurfaceAndWaitsForCleanup() throws {
    let profile = NativePolishCapture.Profile(
      name: "375-light", width: 375, height: 812, style: .light, category: .large)
    let shown = expectation(description: "restore shown")
    let done = expectation(description: "restore cleanup failure delivered")
    let committer = ManualRecoveryCommitter()
    var completions = 0
    var ui: NativeRecoveryTestUI!
    var busyButton: UIButton!
    try onMain {
      let controller = IOSRecoveryViewController(testMode: .restore,
        committer: committer, capture: { .safe }) { result in
          self.assertFailure(result, .storage)
          completions += 1
          done.fulfill()
        }
      controller.overrideUserInterfaceStyle = .light
      if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = .large }
      ui = try NativeRecoveryTestUI(controller) { shown.fulfill() }
    }
    wait(for: [shown], timeout: 8)
    NativePolishCapture.awaitEntryEndpoint(controller: ui.controller, test: self)
    try onMain {
      for _ in 0..<23 { try ui.enter("abandon") }
      try ui.enter("art")
    }
    XCTAssertTrue(NativePolishCapture.keyboardVisible(ui.controller, false))
    try onMain {
      let before = NativeRecoveryTestUI.descendants(ui.controller.view)
      let intro = try XCTUnwrap(before.compactMap { $0 as? IOSSeedPhraseIntro }.first)
      let word = try XCTUnwrap(before.compactMap { $0 as? IOSSecretWordCell }.first)
      XCTAssertEqual(word.accessibilityValue, "art")
      let proceed = try XCTUnwrap(before.compactMap { $0 as? UIButton }.first {
        $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryConfirm })
      ui.controller.view.layoutIfNeeded()
      let frame = proceed.convert(proceed.bounds, to: ui.controller.view)
      try ui.click(IOSNativeCopy.recoveryContinue)
      ui.controller.view.layoutIfNeeded()
      XCTAssertTrue(intro.isDescendant(of: ui.controller.view))
      XCTAssertTrue(proceed.isDescendant(of: ui.controller.view))
      XCTAssertEqual(proceed.convert(proceed.bounds, to: ui.controller.view), frame)
      XCTAssertEqual(proceed.configuration?.title, IOSNativeCopy.recoveryContinue)
      XCTAssertEqual(proceed.configuration?.showsActivityIndicator, true)
      XCTAssertEqual(proceed.accessibilityLabel, IOSNativeCopy.protectingVault)
      XCTAssertNil(word.accessibilityValue)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? UIControl }.allSatisfy { !$0.isEnabled })
      proceed.sendActions(for: .touchUpInside)
      XCTAssertEqual(committer.submissions, 1)
      busyButton = proceed
    }
    let busyShown = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      self.onMain {
        NativeRecoveryTestUI.descendants(busyButton).compactMap { $0 as? UIActivityIndicatorView }
          .contains { $0.isAnimating && !$0.isHidden && $0.window != nil &&
            ($0.layer.presentation()?.opacity ?? $0.layer.opacity) >= 0.99 }
      }
    }, object: nil)
    wait(for: [busyShown], timeout: 8)
    try onMain {
      XCTAssertFalse(busyButton.isEnabled)
      try NativePolishCapture.record("busy-restore", profile: profile,
        controller: ui.controller, test: self)
      ui.controller.interrupt()
      XCTAssertTrue(ui.controller.testShieldVisible)
      XCTAssertEqual(committer.cancels, 1)
      XCTAssertEqual(completions, 0, "The busy surface cannot bypass native cleanup")
      committer.cleanup?(.failure(.storage))
    }
    wait(for: [done], timeout: 8)
    onMain { ui.hide() }
  }

  func testFG13PublicSeedPhraseAndBackupCatalog() throws {
    for profile in NativePolishCapture.remainingBoardProfiles {
        let shown = expectation(description: "public word screen shown")
        let done = expectation(description: "public word screen closed")
        let native = RecoveryFaultNative()
        native.publicDisplay = true
        var ui: NativeRecoveryTestUI!
        try onMain {
          let controller = IOSRecoveryViewController(testMode: .create, native: native,
            committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }
          controller.overrideUserInterfaceStyle = profile.style
          if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = profile.category }
          ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
        }
        wait(for: [shown], timeout: 8)
        NativePolishCapture.awaitEntryEndpoint(controller: ui.controller, test: self)
        try onMain {
          func record(_ state: String) throws {
            try NativePolishCapture.record(state, profile: profile, controller: ui.controller, test: self)
          }
          try record("create-write")
          try ui.startBackupQuiz()
          try record("create-quiz-first-word")
          try choosePublicQuiz(ui, option: 1)
          try record("create-quiz-retry")
          try choosePublicQuiz(ui, option: 0)
          try record("create-quiz-second-word")
          for _ in 0..<22 { try choosePublicQuiz(ui, option: 0) }
          try record("create-quiz-last-word")
          try choosePublicQuiz(ui, option: 0)
          try record("create-confirmed")
          ui.hide()
        }
        wait(for: [done], timeout: 8)
    }
  }

  func testRulesRecoveryCatalog() throws {
    for profile in NativePolishCapture.rulesProfiles {
      for state in ["restore", "create"] {
        let shown = expectation(description: "public rules fixture shown")
        let done = expectation(description: "public rules fixture closed")
        let native = RecoveryFaultNative()
        native.publicDisplay = true
        let committer = ManualRecoveryCommitter()
        var ui: NativeRecoveryTestUI!
        let mode: IOSRecoverySession.Mode = state == "restore" ? .restore : .create
        try onMain {
          let controller = IOSRecoveryViewController(testMode: mode, native: native,
            committer: committer, capture: { .safe }) { _ in
              done.fulfill()
            }
          controller.overrideUserInterfaceStyle = profile.style
          if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = profile.category }
          ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
        }
        wait(for: [shown], timeout: 8)
        NativePolishCapture.awaitEntryEndpoint(controller: ui.controller, test: self)
        try onMain {
          func record(_ id: String) throws {
            try NativePolishCapture.record(id, profile: profile, controller: ui.controller, test: self)
          }
          switch state {
          case "restore":
            for _ in 0..<23 { try ui.enter("abandon") }
            try ui.enter("art")
            try record("restore-all-entered")
            try ui.click(IOSNativeCopy.recoveryContinue)
            XCTAssertTrue(committer.restored)
            try record("restore-protecting")
          case "create":
            try ui.startBackupQuiz()
            try finishPublicQuiz(ui)
            try record("create-confirmed")
            try ui.click(IOSNativeCopy.saveWallet)
            XCTAssertNotNil(committer.token)
            try record("create-protecting")
          default:
            XCTFail("Unexpected recovery catalog state")
          }
          ui.hide()
          committer.cleanup?(.success(()))
        }
        wait(for: [done], timeout: 8)
      }
    }
  }

  func testN1RestoreEntryAndReviewCatalog() throws {
    for profile in NativePolishCapture.n1Profiles {
      let shown = expectation(description: "fresh public restore shown"), done = expectation(description: "fresh public restore closed")
      var ui: NativeRecoveryTestUI!
      try onMain {
        let controller = IOSRecoveryViewController(testMode: .restore, committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }
        controller.overrideUserInterfaceStyle = profile.style
        if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = profile.category }
        ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
      }
      wait(for: [shown], timeout: 8)
      NativePolishCapture.awaitEntryEndpoint(controller: ui.controller, test: self)
      try NativePolishCapture.captureState("restore-entry-empty", profile: profile, controller: ui.controller, test: self, keyboard: true)
      try onMain {
        let input = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? UITextField }.first)
        input.text = "aban"; input.sendActions(for: .editingChanged)
      }
      try NativePolishCapture.captureState("restore-entry-one-match", profile: profile, controller: ui.controller, test: self, keyboard: true)
      try onMain {
        let input = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? UITextField }.first)
        input.text = "ab"; input.sendActions(for: .editingChanged)
      }
      try NativePolishCapture.captureState("restore-entry-several-matches", profile: profile, controller: ui.controller, test: self, keyboard: true)
      try onMain {
        for _ in 0..<3 { try ui.typeAndSubmit("abandon") }
        try ui.click(IOSNativeCopy.viewEnteredRecoveryWords)
      }
      try NativePolishCapture.captureState("restore-entered-words", profile: profile, controller: ui.controller, test: self)
      try onMain {
        try ui.click(IOSNativeCopy.close)
        let previous = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? UIButton }
          .first { $0.accessibilityLabel == IOSNativeCopy.previousRecoveryWord })
        previous.sendActions(for: .touchUpInside)
      }
      try NativePolishCapture.captureState("restore-entry-previous", profile: profile, controller: ui.controller, test: self, keyboard: true)
      try onMain { for _ in 0..<22 { try ui.typeAndSubmit("abandon") }; try ui.click("Continue") }
      try NativePolishCapture.captureState("restore-checksum-error", profile: profile, controller: ui.controller, test: self)
      try onMain {
        try ui.click("Start over")
        for index in 1...24 { try ui.typeAndSubmit(index == 24 ? "art" : "abandon") }
      }
      try NativePolishCapture.captureState("restore-all-entered", profile: profile, controller: ui.controller, test: self)
      onMain { ui.hide() }; wait(for: [done], timeout: 8)
    }
  }

  func testFidelityConfirmationTitleAndFocusedEdgeCatalog() throws {
    for profile in NativePolishCapture.n1Profiles {
      let shown = expectation(description: "public fidelity confirmation shown")
      let done = expectation(description: "public fidelity confirmation closed")
      let native = RecoveryFaultNative(); native.publicDisplay = true
      var ui: NativeRecoveryTestUI!
      try onMain {
        let controller = IOSRecoveryViewController(testMode: .create, native: native,
          committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }
        controller.overrideUserInterfaceStyle = profile.style
        if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = profile.category }
        ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
      }
      wait(for: [shown], timeout: 8)
      NativePolishCapture.awaitEntryEndpoint(controller: ui.controller, test: self)
      try onMain {
        try ui.startBackupQuiz()
        try NativePolishCapture.record("create-confirm-empty", profile: profile, controller: ui.controller, test: self)
        let field = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? UITextField }.first)
        field.text = "aban"; field.sendActions(for: .editingChanged)
        XCTAssertTrue(field.isSecureTextEntry)
        try NativePolishCapture.record("create-confirm-one-match", profile: profile, controller: ui.controller, test: self)
        for slot in 0..<2 {
          let prompt = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
            .compactMap { ($0 as? UITextField)?.accessibilityLabel }.first { $0.hasPrefix("Enter word ") })
          try ui.typeAndSubmit(prompt == "Enter word 24" ? "art" : "abandon")
          if slot == 0 { try NativePolishCapture.record("create-confirm-entered", profile: profile, controller: ui.controller, test: self) }
        }
        field.text = field.accessibilityLabel == "Enter word 24" ? "art" : "abandon"
        field.sendActions(for: .editingChanged)
        try NativePolishCapture.record("create-confirm-last-word", profile: profile, controller: ui.controller, test: self)
        try ui.typeAndSubmit(field.text ?? "")
      }
      let keyboardEnded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        !ui.controller.testRecoveryInputIsFirstResponder && ui.controller.testKeyboardTop == nil
      }, object: nil)
      wait(for: [keyboardEnded], timeout: 5)
      NativePolishCapture.awaitEntryEndpoint(controller: ui.controller, test: self)
      try onMain {
        try NativePolishCapture.record("create-confirm-done", profile: profile, controller: ui.controller, test: self)
      }
      if profile.width == 390 {
        try NativePolishCapture.keyboardCheckpoint("create-confirm-done-" + profile.name, test: self)
      }
      try onMain {
        try ui.click("Confirm backup")
        try NativePolishCapture.record("create-confirmed", profile: profile, controller: ui.controller, test: self)
        ui.hide()
      }
      wait(for: [done], timeout: 8)
    }
  }


  func testSharedFidelityRestoreRepresentative() throws {
    for profile in NativePolishCapture.supplementaryN1Profiles {
      let shown = expectation(description: "public shared fidelity shown")
      let done = expectation(description: "public shared fidelity closed")
      let native = RecoveryFaultNative(); native.publicDisplay = true
      var ui: NativeRecoveryTestUI!
      try onMain {
        let controller = IOSRecoveryViewController(testMode: .restore, native: native,
          committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }
        controller.overrideUserInterfaceStyle = profile.style
        if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = profile.category }
        ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
      }
      wait(for: [shown], timeout: 8)
      NativePolishCapture.awaitEntryEndpoint(controller: ui.controller, test: self)
      try onMain {
        try NativePolishCapture.record("restore-entry", profile: profile, controller: ui.controller, test: self)
        ui.hide()
      }
      wait(for: [done], timeout: 8)
    }
  }

  func testN1RecoveryEntryEndpoints() throws {
    for profile in NativePolishCapture.n1Profiles {
      for (mode, id) in [(IOSRecoverySession.Mode.restore, "restore-entry"), (.create, "create-write")] {
        let shown = expectation(description: "N1 public entry shown")
        let done = expectation(description: "N1 public entry closed")
        let native = RecoveryFaultNative(); native.publicDisplay = true
        var ui: NativeRecoveryTestUI!
        try onMain {
          let controller = IOSRecoveryViewController(testMode: mode, native: native,
            committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }
          controller.overrideUserInterfaceStyle = profile.style
          if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = profile.category }
          ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
        }
        wait(for: [shown], timeout: 8)
        NativePolishCapture.awaitEntryEndpoint(controller: ui.controller, test: self)
        try onMain {
          try NativePolishCapture.record(id, profile: profile, controller: ui.controller, test: self)
          ui.hide()
        }
        wait(for: [done], timeout: 8)
      }
    }
  }


  func testPolishRoundFourRecoveryCopyAndGridStatus() throws {
    func assertNoInputTimer(_ view: UIView) throws {
      let descendants = NativeRecoveryTestUI.descendants(view)
      XCTAssertFalse(descendants.compactMap { ($0 as? UILabel)?.text }
        .contains { $0.hasPrefix("Time remaining ") })
    }
    for profile in NativePolishCapture.profiles {
      for mode in [IOSRecoverySession.Mode.create, .restore] {
        let shown = expectation(description: "public changed recovery screen shown")
        let done = expectation(description: "public changed recovery screen closed")
        var ui: NativeRecoveryTestUI!
        try onMain {
          let native = RecoveryFaultNative(); native.publicDisplay = true
          let controller = IOSRecoveryViewController(testMode: mode, native: native,
            committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }
          controller.overrideUserInterfaceStyle = profile.style
          ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
        }
        wait(for: [shown], timeout: 8)
        NativePolishCapture.awaitEntryEndpoint(controller: ui.controller, test: self)
        try onMain {
          NativePolishCapture.apply(profile, to: ui.controller)
          try assertNoInputTimer(ui.controller.view)
          let texts = NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { ($0 as? UILabel)?.text }
          if mode != .restore {
            XCTAssertFalse(texts.contains("This screen closes automatically."))
            XCTAssertFalse(texts.contains("Do not photograph or share this screen."))
            XCTAssertEqual(texts.filter { $0.contains("Do not photograph or share this screen.") }.count, 1)
          }
          switch mode {
          case .create:
            XCTAssertEqual(texts.filter { $0.contains("Anyone with them can spend") }.count, 1)
            try NativePolishCapture.record("create-words", profile: profile, controller: ui.controller, test: self)
            try ui.startBackupQuiz()
            let buttons = NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? UIButton }
            XCTAssertTrue(buttons.contains { $0.configuration?.title == IOSNativeCopy.nextWord(16) && !$0.isEnabled })
            XCTAssertFalse(buttons.contains { $0.configuration?.title == "Protect vault" })
            try NativePolishCapture.record("create-confirm", profile: profile, controller: ui.controller, test: self)
            for _ in 0..<3 { try ui.typeAndSubmit("abandon") }
            try ui.click("Confirm backup")
            let completed = NativeRecoveryTestUI.descendants(ui.controller.view)
            XCTAssertTrue(completed.contains { ($0 as? UILabel)?.text == "Backup confirmed" })
            XCTAssertTrue(completed.contains { ($0 as? UILabel)?.text?.contains("Protect your vault on this device to finish setup.") == true })
            XCTAssertTrue(completed.contains { ($0 as? UIButton)?.configuration?.title == "Save vault" })
            XCTAssertFalse(completed.contains { ($0 as? UIButton)?.configuration?.title == "Confirm backup" })
            try NativePolishCapture.record("create-save", profile: profile, controller: ui.controller, test: self)
          case .restore:
            try NativePolishCapture.record("restore-entry", profile: profile, controller: ui.controller, test: self)
            try ui.typeAndSubmit("notaword")
            try assertNoInputTimer(ui.controller.view)
            try NativePolishCapture.record("restore-invalid", profile: profile, controller: ui.controller, test: self)
            for _ in 0..<23 { try ui.typeAndSubmit("abandon") }
            try ui.typeAndSubmit("art")
            try assertNoInputTimer(ui.controller.view)
            try NativePolishCapture.record("restore-all-entered", profile: profile, controller: ui.controller, test: self)
          }
          ui.hide()
        }
        wait(for: [done], timeout: 8)
      }
    }
  }



  func testPolishRoundTwoPrivacyCoverCatalog() throws {
    let scene = try waitForForegroundScene()
    for profile in NativePolishCapture.profiles {
      try onMain {
        let delegate = try XCTUnwrap(scene.delegate as? SceneDelegate)
        delegate.sceneWillResignActive(scene)
        let cover = try XCTUnwrap(delegate.window?.viewWithTag(0x5345414C))
        // Render the actual installed native cover at each requested component
        // viewport. Compositor screenshots remain separate, native-size evidence.
        let controller = UIViewController()
        controller.view = cover
        try NativePolishCapture.record("privacy-cover", profile: profile, controller: controller, test: self)
        cover.removeFromSuperview()
        delegate.sceneDidBecomeActive(scene)
      }
    }
  }

  func testPolishRoundOneRecoveryKeyboardAndCover() throws {
    let scene = try waitForForegroundScene()
    for profile in NativePolishCapture.profiles.prefix(2) {
      let shown = expectation(description: "public empty restore keyboard shown")
      let done = expectation(description: "restore keyboard closed")
      var ui: NativeRecoveryTestUI!
      try onMain {
        let controller = IOSRecoveryViewController(testMode: .restore,
          committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }
        controller.overrideUserInterfaceStyle = profile.style
        ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
      }
      wait(for: [shown], timeout: 8)
      try onMain {
        let fields = NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? UITextField }
        fields.first?.becomeFirstResponder()
        XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? IOSSecretWordCell }.allSatisfy { $0.accessibilityValue == nil })
      }
      try NativePolishCapture.keyboardCheckpoint("restore-entry-" + profile.name, test: self)
      try onMain { try ui.typeAndSubmit("notaword") }
      try NativePolishCapture.keyboardCheckpoint("restore-invalid-" + profile.name, test: self)
      onMain { ui.hide() }; wait(for: [done], timeout: 8)
      try onMain {
        let delegate = try XCTUnwrap(scene.delegate as? SceneDelegate)
        delegate.window?.overrideUserInterfaceStyle = profile.style
        delegate.sceneWillResignActive(scene)
        XCTAssertNotNil(delegate.window?.viewWithTag(0x5345414C))
      }
      try NativePolishCapture.keyboardCheckpoint("privacy-cover-" + profile.name, test: self)
      onMain { (scene.delegate as? SceneDelegate)?.sceneDidBecomeActive(scene) }
    }
  }
  func testPolishRoundOneRecoveryCatalog() throws {
    for profile in NativePolishCapture.profiles {
      for mode in [IOSRecoverySession.Mode.restore, .create] {
        let shown = expectation(description: "polish native recovery shown")
        let done = expectation(description: "polish native recovery closed")
        var ui: NativeRecoveryTestUI!
        let committer = ManualRecoveryCommitter()
        try onMain {
          let native = RecoveryFaultNative(); native.publicDisplay = true
          let controller = IOSRecoveryViewController(testMode: mode, native: native,
            committer: committer, capture: { .safe }) { _ in done.fulfill() }
          controller.overrideUserInterfaceStyle = profile.style
          ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
        }
        wait(for: [shown], timeout: 8)
        NativePolishCapture.awaitEntryEndpoint(controller: ui.controller, test: self)
        try onMain {
          func record(_ id: String) throws { try NativePolishCapture.record(id, profile: profile, controller: ui.controller, test: self) }
          if mode == .restore {
            try record("restore-entry")
            try ui.typeAndSubmit("notaword")
            try record("restore-invalid")
            for _ in 0..<3 { try ui.typeAndSubmit("abandon") }
            try record("restore-partial")
            for _ in 0..<21 { try ui.typeAndSubmit("abandon") }
            try ui.click("Continue")
            try record("restore-checksum-error")
            try ui.click("Start over")
            for index in 1...24 { try ui.typeAndSubmit(index == 24 ? "art" : "abandon") }
            try record("restore-all-entered")
            try ui.click("Continue")
            try record("restore-protecting")
          } else if mode == .create {
            try record("create-masked")
            try ui.click(IOSNativeCopy.showSetupWords)
            try record("create-words")
            try ui.startBackupQuiz()
            try record("create-confirm")
          }
          ui.hide()
          committer.cleanup?(.success(()))
        }
        wait(for: [done], timeout: 8)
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

  func testReadOnlyPhraseFitsOneUnbrokenWordAtNarrowWidth() throws {
    try onMain {
      let cell = IOSSecretWordCell(position: 23, label: "Word 24", inPhraseCard: true,
                                  readOnlyPhrase: true, readWord: { "squirrel" })
      cell.bounds.size.width = 200
      let height = cell.intrinsicContentSize.height
      cell.bounds.size.width = 55
      XCTAssertEqual(cell.intrinsicContentSize.height, height)
      XCTAssertEqual(cell.accessibilityLabel, "Word 24")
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
        let owner = IOSSetupFlowOwner(id: String(repeating: "a", count: 64), generation: 1, mode: .restore,
          capability: IOSVaultBiometrics.setupCapability(), start: { _, _, _ in },
          continueBackup: { _ in XCTFail() }, cancel: {}, releaseFrameCover: { true })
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

  func testAcceptedNativeRestoreCompletionTransfersDraftAndRetainsWordsUntilTerminalClose() throws {
    let native = RecoveryFaultNative()
    let session = try IOSRecoverySession(mode: .restore, native: native)
    try restoreWords(session)
    try session.beginConfirmation()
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
    XCTAssertEqual(session.selectedCount, 24)
    XCTAssertNil(try session.wordIndex(at: 23))
    XCTAssertNotNil(try session.passcodeBackWordIndex(at: 23))
    XCTAssertNoThrow(try session.close().get())
    XCTAssertEqual(session.selectedCount, 0)
    XCTAssertEqual(native.aborts, 0)
  }

  func testAcceptedNativeCreateCompletionRetainsExactDraftUntilTerminalClose() throws {
    let native = RecoveryFaultNative()
    native.publicDisplay = true
    let session = try IOSRecoverySession(mode: .create, native: native)
    let original = try (0..<24).map { try XCTUnwrap(session.wordIndex(at: $0)) }
    try session.beginQuiz()
    try finishPublicQuiz(session)
    XCTAssertEqual(session.phase, .backupConfirmed)
    XCTAssertTrue(try session.commit(confirmed: { token, answers in
      XCTAssertEqual(answers.count, 0)
      XCTAssertEqual(vault_custody_abort(token), 0)
      return true
    }, restored: { _ in
      XCTFail("Create must not use the restore admission path")
      return false
    }))
    XCTAssertEqual(session.phase, .committing)
    XCTAssertEqual(session.selectedCount, 24)
    XCTAssertNil(try session.wordIndex(at: 0))
    XCTAssertEqual(try (0..<24).map { try session.passcodeBackWordIndex(at: $0) }, original.map(Optional.some))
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

  func testAcceptedPublicationWinsCancellationOnlyAfterWorkerAndExactCleanup() throws {
    try checkAcceptedPublicationCancellationRace(cleanupFails: false)
  }

  func testAcceptedPublicationCleanupFailureStillFaultsCancellation() throws {
    try checkAcceptedPublicationCancellationRace(cleanupFails: true)
  }

  private func checkAcceptedPublicationCancellationRace(cleanupFails: Bool) throws {
    let scene = try waitForForegroundScene()
    let gate = IOSVaultStorageGate()
    let root = try gate.reserveOwner(), use = try root.acquireUse()
    let native = RecoveryFaultNative(); native.publicDisplay = true
    let committer = ManualRecoveryCommitter()
    let shown = expectation(description: "Native restore form attached")
    let done = expectation(description: "Actual accepted result published after exact cleanup")
    let entered = expectation(description: "Accepted native worker held")
    let release = DispatchSemaphore(value: 0)
    let worker = DispatchQueue(label: "recovery-publication-cancel-race")
    var ui: NativeRecoveryTestUI?
    var callbacks = 0
    var result: Result<Void, IOSVaultFailure>?
    try onMain {
      let controller = IOSRecoveryViewController(testMode: .restore, native: native,
        committer: committer, capture: { .safe }) { value in
          result = value; callbacks += 1
          if case .failure(.storage) = value { root.block() }
          use.close(); root.close()
          done.fulfill()
        }
      ui = try NativeRecoveryTestUI(controller, scene: scene, shown: { shown.fulfill() })
    }
    defer { release.signal(); use.close(); root.close(); onMain { ui?.hide() } }
    wait(for: [shown], timeout: 8)
    try onMain { try ui!.restoreAndConfirm() }
    XCTAssertEqual(committer.submissions, 1)
    worker.async {
      entered.fulfill()
      XCTAssertEqual(release.wait(timeout: .now() + 8), .success)
      DispatchQueue.main.async {
        // The real committer delivers its accepted terminal before its cleanup
        // waiters. Model publication already past its cancellation point.
        committer.submitted?(.success(()))
        XCTAssertEqual(callbacks, 0, "Publication alone cannot release the root before exact cleanup")
        committer.cleanup?(cleanupFails ? .failure(.storage) : .success(()))
      }
    }
    wait(for: [entered], timeout: 8)
    onMain { ui!.controller.close() }
    XCTAssertEqual(committer.cancels, 1)
    XCTAssertEqual(callbacks, 0)
    XCTAssertThrowsError(try gate.reserveOwner()) { XCTAssertEqual($0 as? IOSVaultFailure, .busy) }
    release.signal()
    wait(for: [done], timeout: 8)
    XCTAssertEqual(callbacks, 1)
    if cleanupFails { assertFailure(try XCTUnwrap(result), .storage) }
    else { assertSuccess(try XCTUnwrap(result)) }
    if cleanupFails {
      XCTAssertThrowsError(try gate.reserveOwner()) { XCTAssertEqual($0 as? IOSVaultFailure, .storage) }
    } else { let successor = try gate.reserveOwner(); successor.close() }
    onMain { XCTAssertNil(ui!.presenter.presentedViewController) }
  }

  func testCreatePublicBackupDetachesSecretsAcrossExhaustionAndFreshConfirmation() throws {
    let scene = try waitForForegroundScene()
    let native = RecoveryFaultNative(); native.publicDisplay = true
    let committer = ManualRecoveryCommitter()
    let done = expectation(description: "Detached public backup cleanup completed")
    var expectedTransition: (IOSSetupBackupPhase, XCTestExpectation)?
    var transitions: [IOSSetupBackupPhase] = []
    var ui: NativeRecoveryTestUI!
    var controller: IOSRecoveryViewController!
    controller = IOSRecoveryViewController(testMode: .create, native: native,
      committer: committer, capture: { .safe }) { result in
        self.assertFailure(result, .cancelled)
        controller.finishSetupFrameCover()
        done.fulfill()
      }
    let introduction = expectation(description: "Public backup introduction")
    expectedTransition = (.backupIntroduction, introduction)
    try onMain {
      ui = try NativeRecoveryTestUI(controller, scene: scene, beforePresent: { presenter in
        controller.configurePublicBackup(from: presenter, accepted: {
          XCTFail("This test does not submit the confirmed draft")
        }, transition: { phase, _ in
          transitions.append(phase)
          guard let expected = expectedTransition else {
            XCTFail("Unexpected public backup transition: \(phase)"); return
          }
          XCTAssertEqual(phase, expected.0)
          expected.1.fulfill()
        })
      }, shown: {})
    }
    defer {
      onMain {
        controller.finishSetupFrameCover()
        controller.close()
        ui.window.isHidden = true
      }
    }
    wait(for: [introduction], timeout: 8)
    try onMain {
      assertPublicBackupDetached(ui)
      XCTAssertEqual(native.creates, 1)
      XCTAssertThrowsError(try controller.continuePublicBackup(.revealWords)) {
        XCTAssertEqual($0 as? IOSVaultFailure, .invalidInput)
      }
    }

    let revealed = expectation(description: "Native recovery words reattached")
    try onMain {
      XCTAssertTrue(controller.acknowledgeSetupChoiceFrame())
      XCTAssertFalse(ui.presenter.view.accessibilityElementsHidden)
      try controller.continuePublicBackup(.revealWords)
      ui.presenter.present(controller, animated: false) { revealed.fulfill() }
    }
    wait(for: [revealed], timeout: 8)
    onMain { RunLoop.main.run(until: Date().addingTimeInterval(0.5)) }
    var retiredChoices: [UIButton] = []
    let exhausted = expectation(description: "Public backup exhaustion")
    expectedTransition = (.backupExhausted, exhausted)
    try onMain {
      let cells = NativeRecoveryTestUI.descendants(controller.view)
        .compactMap { $0 as? IOSSecretWordCell }
      XCTAssertEqual(cells.count, 24)
      XCTAssertEqual(cells.map(\.accessibilityValue),
        Array(repeating: "abandon", count: 23) + ["art"])
      try ui.startBackupQuiz()
      retiredChoices = NativeRecoveryTestUI.descendants(controller.view)
        .compactMap { $0 as? UIButton }.filter {
          $0.accessibilityIdentifier?.hasPrefix("vault.native.recovery.quiz_option_") == true
        }
      XCTAssertEqual(retiredChoices.count, 5)
      for _ in 0..<3 { try choosePublicQuiz(ui, option: 1) }
    }
    wait(for: [exhausted], timeout: 8)
    try onMain {
      assertPublicBackupDetached(ui)
      XCTAssertEqual(native.creates, 1)
      XCTAssertEqual(native.confirmationChecks, 3)
      XCTAssertThrowsError(try controller.continuePublicBackup(.showWordsAgain)) {
        XCTAssertEqual($0 as? IOSVaultFailure, .invalidInput)
      }
    }

    let shownAgain = expectation(description: "Same draft words reattached")
    try onMain {
      XCTAssertTrue(controller.acknowledgeSetupChoiceFrame())
      try controller.continuePublicBackup(.showWordsAgain)
      ui.presenter.present(controller, animated: false) { shownAgain.fulfill() }
    }
    wait(for: [shownAgain], timeout: 8)
    let confirmed = expectation(description: "Public backup confirmation")
    expectedTransition = (.backupConfirmed, confirmed)
    try onMain {
      XCTAssertEqual(native.creates, 1, "Showing the words again must retain the same draft")
      try ui.startBackupQuiz()
      let freshChoices = NativeRecoveryTestUI.descendants(controller.view)
        .compactMap { $0 as? UIButton }.filter {
          $0.accessibilityIdentifier?.hasPrefix("vault.native.recovery.quiz_option_") == true
        }
      XCTAssertEqual(freshChoices.count, 5)
      XCTAssertTrue(freshChoices.allSatisfy { fresh in
        retiredChoices.allSatisfy { retired in fresh !== retired }
      })
      XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view)
        .compactMap { ($0 as? UILabel)?.text }
        .contains(IOSNativeCopy.backupQuizTries(3)))
      try finishPublicQuiz(ui)
    }
    wait(for: [confirmed], timeout: 8)
    onMain {
      assertPublicBackupDetached(ui)
      XCTAssertEqual(native.creates, 1)
      XCTAssertEqual(native.confirmationChecks, 27)
      XCTAssertEqual(transitions,
        [.backupIntroduction, .backupExhausted, .backupConfirmed])
      controller.close()
    }
    wait(for: [done], timeout: 8)
  }

  func testAcceptedCreateSaveSurvivesRealPublicFrameDeadlineUntilExactCleanup() throws {
    try checkAcceptedCreateSavePresentation(losesSource: false)
  }

  func testAcceptedCreateSaveSourceLossWaitsForActualTerminalWithoutCancellation() throws {
    try checkAcceptedCreateSavePresentation(losesSource: true)
  }

  private func checkAcceptedCreateSavePresentation(losesSource: Bool) throws {
    let scene = try waitForForegroundScene()
    let id = String(repeating: "b", count: 64)
    let gate = IOSVaultStorageGate()
    let root = try gate.reserveOwner(), use = try root.acquireUse()
    let native = RecoveryFaultNative(); native.publicDisplay = true
    let committer = ManualRecoveryCommitter()
    let terminal = expectation(description: "Accepted save terminal cleanup")
    let exactCompletion = expectation(description: "Exact setup completion published")
    var completionCallbacks = 0
    var phaseReady: XCTestExpectation?
    var nativeShown: XCTestExpectation?
    var releaseControllerCover = false
    var ui: NativeRecoveryTestUI!
    var owner: IOSSetupFlowOwner!
    var controller: IOSRecoveryViewController!
    controller = IOSRecoveryViewController(testMode: .create, native: native,
      committer: committer, capture: { .safe }) { result in
        if case .failure(.storage) = result { root.block() }
        use.close(); root.close()
        controller.finishSetupFrameCover()
        owner.settle(result)
        terminal.fulfill()
      }
    owner = IOSSetupFlowOwner(id: id, generation: 1, mode: .create,
      capability: .init(
        presentation: .init(displayName: "Biometrics", systemImageName: "faceid"),
        availability: .noHardware),
      start: { _, _, _ in },
      continueBackup: { action in
        try controller.continuePublicBackup(action)
        if action != .save {
          let shown = try XCTUnwrap(nativeShown)
          ui.presenter.present(controller, animated: false) { shown.fulfill() }
        }
      }, cancel: { controller.close() }, releaseFrameCover: {
        !releaseControllerCover || controller.acknowledgeSetupChoiceFrame()
      })
    _ = try onMain {
      try owner.acknowledge(setupFlowRequest("acknowledgeSetupFrame", id: id, revision: 1))
      try owner.proceed(setupFlowRequest("continueSetupFlow", id: id, revision: 1)) { _ in }
      releaseControllerCover = true
    }
    let introduction = expectation(description: "Owner received backup introduction")
    phaseReady = introduction
    try onMain {
      ui = try NativeRecoveryTestUI(controller, scene: scene, beforePresent: { presenter in
        controller.configurePublicBackup(from: presenter,
          accepted: {
            owner.acceptCreateSave()
            if losesSource { ui.window.rootViewController = UIViewController() }
          },
          transition: { phase, _ in
            owner.presentBackup(phase)
            phaseReady?.fulfill()
          })
      }, shown: {})
    }
    defer {
      use.close(); root.close()
      onMain {
        controller.finishSetupFrameCover()
        controller.close()
        ui.window.isHidden = true
      }
    }
    wait(for: [introduction], timeout: 8)
    onMain {
      XCTAssertEqual(owner.snapshot["phase"] as? String, "backupIntroduction")
      XCTAssertEqual(owner.revision, 3)
      assertPublicBackupDetached(ui)
    }

    let revealed = expectation(description: "Owner reattached native words")
    nativeShown = revealed
    try onMain {
      _ = try owner.acknowledge(
        setupFlowRequest("acknowledgeSetupFrame", id: id, revision: 3))
      try owner.proceed(setupFlowRequest("continueSetupFlow", id: id,
        revision: 3, action: .revealWords)) { snapshot in
          XCTAssertEqual(snapshot["phase"] as? String, "backupConfirmed")
        }
    }
    wait(for: [revealed], timeout: 8)
    onMain { RunLoop.main.run(until: Date().addingTimeInterval(0.5)) }
    let confirmed = expectation(description: "Owner received backup confirmation")
    phaseReady = confirmed
    try onMain {
      try ui.startBackupQuiz()
      try finishPublicQuiz(ui)
    }
    wait(for: [confirmed], timeout: 8)
    onMain {
      XCTAssertEqual(owner.snapshot["phase"] as? String, "backupConfirmed")
      XCTAssertEqual(owner.revision, 5)
      XCTAssertEqual(committer.cancels, 0)
      assertPublicBackupDetached(ui)
    }

    let saving = losesSource ? nil : expectation(description: "Owner received accepted saving frame")
    phaseReady = saving
    try onMain {
      _ = try owner.acknowledge(
        setupFlowRequest("acknowledgeSetupFrame", id: id, revision: 5))
      XCTAssertEqual(committer.cancels, 0,
        "Acknowledging the public frame must not cancel native ownership")
      try owner.proceed(setupFlowRequest("continueSetupFlow", id: id,
        revision: 5, action: .save)) { snapshot in
          XCTAssertEqual(snapshot["phase"] as? String, losesSource ? "completed" : "saving")
          if losesSource { completionCallbacks += 1; exactCompletion.fulfill() }
        }
    }
    if losesSource {
      try onMain {
        XCTAssertEqual(owner.snapshot["phase"] as? String, "backupConfirmed")
        XCTAssertEqual(completionCallbacks, 0)
        XCTAssertEqual(committer.submissions, 1)
        XCTAssertEqual(committer.cancels, 0, "Presentation loss cannot cancel accepted work")
        XCTAssertTrue(root.isCurrent)
        XCTAssertThrowsError(try gate.reserveOwner()) { XCTAssertEqual($0 as? IOSVaultFailure, .busy) }
        XCTAssertEqual(vault_custody_abort(try XCTUnwrap(committer.token)), 0)
        committer.token = nil
        committer.submitted?(.success(()))
      }
      wait(for: [terminal, exactCompletion], timeout: 8)
      XCTAssertEqual(completionCallbacks, 1)
      XCTAssertEqual(owner.snapshot["phase"] as? String, "completed")
      XCTAssertEqual(committer.cancels, 0)
      let successor = try gate.reserveOwner(); successor.close()
      return
    }
    wait(for: [try XCTUnwrap(saving)], timeout: 8)
    try onMain {
      XCTAssertEqual(owner.snapshot["phase"] as? String, "saving")
      XCTAssertEqual(owner.revision, 6)
      XCTAssertEqual(committer.submissions, 1)
      XCTAssertEqual(committer.cancels, 0)
      XCTAssertTrue(root.isCurrent)
      assertPublicBackupDetached(ui)
      XCTAssertThrowsError(try gate.reserveOwner()) {
        XCTAssertEqual($0 as? IOSVaultFailure, .busy)
      }
      try owner.awaitCompletion(
        setupFlowRequest("awaitSetupCompletion", id: id, revision: 6)) { snapshot in
          XCTAssertEqual(snapshot["phase"] as? String, "completed")
          XCTAssertFalse(root.isCurrent)
          XCTAssertFalse(ui.presenter.view.accessibilityElementsHidden)
          XCTAssertFalse(NativeRecoveryTestUI.descendants(ui.window).contains {
            $0.accessibilityIdentifier == "vault.native.setup_frame_cover"
          })
          completionCallbacks += 1
          exactCompletion.fulfill()
        }
    }
    let realDeadline = expectation(description: "Real ten second public frame budget elapsed")
    DispatchQueue.main.asyncAfter(deadline: .now() + IOSSetupFlowOwner.frameBudget + 0.3) {
      realDeadline.fulfill()
    }
    wait(for: [realDeadline], timeout: IOSSetupFlowOwner.frameBudget + 2)
    try onMain {
      XCTAssertEqual(owner.snapshot["phase"] as? String, "saving")
      XCTAssertEqual(completionCallbacks, 0)
      XCTAssertEqual(committer.cancels, 0,
        "Losing the saving frame acknowledgement cannot cancel accepted work")
      XCTAssertTrue(root.isCurrent)
      assertPublicBackupDetached(ui)
      XCTAssertThrowsError(try owner.acknowledge(
        setupFlowRequest("acknowledgeSetupFrame", id: id, revision: 6))) {
          XCTAssertEqual($0 as? IOSVaultFailure, .invalidInput)
        }
      XCTAssertThrowsError(try gate.reserveOwner()) {
        XCTAssertEqual($0 as? IOSVaultFailure, .busy)
      }
      // The manual provider has no store. Consume its synthetic native draft
      // before issuing the authoritative terminal receipt, as a real commit does.
      XCTAssertEqual(vault_custody_abort(try XCTUnwrap(committer.token)), 0)
      committer.token = nil
      committer.submitted?(.success(()))
      XCTAssertEqual(committer.cancels, 0,
        "A successful accepted worker must not be converted to cancellation")
      XCTAssertEqual(committer.setupCancels, 1)
    }
    wait(for: [terminal, exactCompletion], timeout: 8)
    XCTAssertEqual(completionCallbacks, 1)
    let successor = try gate.reserveOwner(); successor.close()
  }

  func testRestoreKeepsNativeFinalWordAndBusyContinueWithPublicSetupBinding() throws {
    let scene = try waitForForegroundScene()
    let native = RecoveryFaultNative(); native.publicDisplay = true
    let committer = ManualRecoveryCommitter()
    let shown = expectation(description: "Native restore attached")
    let done = expectation(description: "Native restore exact cleanup")
    var completions = 0
    var ui: NativeRecoveryTestUI!
    try onMain {
      let controller = IOSRecoveryViewController(testMode: .restore, native: native,
        committer: committer, capture: { .safe }) { result in
          self.assertFailure(result, .storage); completions += 1; done.fulfill()
        }
      ui = try NativeRecoveryTestUI(controller, scene: scene, beforePresent: { presenter in
        controller.configurePublicBackup(from: presenter,
          accepted: { XCTFail("Restore has no public create save") },
          transition: { _, _ in XCTFail("Restore and its busy form remain native") })
      }, shown: { shown.fulfill() })
    }
    defer { onMain { ui.hide() } }
    wait(for: [shown], timeout: 8)
    try onMain {
      for _ in 0..<23 { try ui.enter("abandon") }
      try ui.enter("art")
      let views = NativeRecoveryTestUI.descendants(ui.controller.view)
      let word = try XCTUnwrap(views.compactMap { $0 as? IOSSecretWordCell }.first)
      let proceed = try XCTUnwrap(views.compactMap { $0 as? UIButton }.first {
        $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryConfirm
      })
      XCTAssertEqual(word.accessibilityValue, "art")
      try ui.click(IOSNativeCopy.recoveryContinue)
      XCTAssertTrue(ui.presenter.presentedViewController === ui.controller)
      XCTAssertTrue(ui.controller.view.window === ui.window)
      XCTAssertTrue(word.isDescendant(of: ui.controller.view))
      XCTAssertTrue(proceed.isDescendant(of: ui.controller.view))
      XCTAssertNil(word.accessibilityValue)
      XCTAssertEqual(proceed.configuration?.title, IOSNativeCopy.recoveryContinue)
      XCTAssertEqual(proceed.configuration?.showsActivityIndicator, true)
      XCTAssertFalse(proceed.isEnabled)
      proceed.sendActions(for: .touchUpInside)
      XCTAssertEqual(committer.submissions, 1)
      XCTAssertTrue(committer.restored)
      XCTAssertFalse(NativeRecoveryTestUI.descendants(ui.window).contains {
        $0.accessibilityIdentifier == "vault.native.setup_frame_cover"
      })
      ui.controller.interrupt()
      XCTAssertEqual(committer.cancels, 1)
      XCTAssertEqual(completions, 0)
      committer.cleanup?(.failure(.storage))
    }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(completions, 1)
  }

  func testCompactNoticeBadgeDoesNotCoverTheWarningText() throws {
    try onMain {
      try IOSRecoveryStyle.registerFonts()
      let notice = IOSNativeDashedNotice(text: IOSNativeCopy.passphraseTypoNote, compact: true)
      notice.frame = CGRect(x: 0, y: 0, width: 327, height: 100)
      notice.layoutIfNeeded()
      let label = try XCTUnwrap(notice.subviews.compactMap { $0 as? UILabel }.first)
      let badge = try XCTUnwrap(notice.subviews.first { !($0 is UILabel) })
      XCTAssertLessThanOrEqual(badge.frame.maxY, label.frame.minY)
    }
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
            self.assertFailure(result, state == .captured ? .screenCaptureActive : .unavailable)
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

  func testSetupCompletionWaitsForForegroundBeforeCreatingRecovery() throws {
    enum Exit: CaseIterable, Equatable { case foreground, background, capture, cancel }
    for exit in Exit.allCases {
      let shown = expectation(description: "admitted setup shown")
      let done = expectation(description: "setup terminal cleanup acknowledged")
      let committer = ManualRecoveryCommitter(); committer.holdsSetup = true
      let native = RecoveryFaultNative(); native.publicDisplay = true
      var foreground = true
      var capture = IOSRecoveryViewController.CaptureState.safe
      var outcome: Result<Void, IOSVaultFailure>?
      var ui: NativeRecoveryTestUI!
      try onMain {
        let controller = IOSRecoveryViewController(testMode: .create, native: native,
          committer: committer, capture: { capture }) { result in
            outcome = result
            done.fulfill()
          }
        controller.testForeground = { foreground }
        ui = try NativeRecoveryTestUI(controller) { shown.fulfill() }
      }
      defer { onMain { ui.hide() } }
      wait(for: [shown], timeout: 8)
      try onMain {
        XCTAssertNotNil(committer.setupReady)
        foreground = false
        committer.setupReady?(.success(()))
        XCTAssertNil(outcome, "Successful OS authentication before foreground must not end setup")
        XCTAssertEqual(native.creates, 0, "Inactive setup must not create a recovery-word session")
        XCTAssertTrue(ui.controller.testShieldVisible)
        switch exit {
        case .foreground: break
        case .background:
          NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        case .capture:
          capture = .captured
          ui.controller.testCaptureChanged()
        case .cancel:
          ui.controller.close()
        }
        foreground = true
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        if exit != .foreground {
          XCTAssertEqual(native.creates, 0)
          XCTAssertTrue(ui.controller.testShieldVisible)
          XCTAssertEqual(committer.setupCancels, 1)
          committer.setupReady?(.success(()))
          XCTAssertEqual(native.creates, 0, "A late OS callback cannot revive background-retired setup")
        } else {
          XCTAssertEqual(native.creates, 1, "The exact foreground return continues setup once")
          XCTAssertFalse(ui.controller.testShieldVisible)
          ui.controller.close()
          committer.cleanup?(.success(()))
        }
      }
      wait(for: [done], timeout: 8)
      let expected: IOSVaultFailure
      switch exit {
      case .foreground, .cancel: expected = .cancelled
      case .background: expected = .inactive
      case .capture: expected = .screenCaptureActive
      }
      if case .failure(let failure)? = outcome { XCTAssertEqual(failure, expected) }
      else { XCTFail("Setup must publish its exact terminal failure after cleanup") }
    }
  }

  func testRecoverySetupSurvivesInactiveButRetiresOnActualBackground() throws {
    let scene = try waitForForegroundScene()
    let done = expectation(description: "actual background retires recovery setup")
    let shown = expectation(description: "native recovery setup shown")
    var callbacks = 0
    var ui: NativeRecoveryTestUI?
    try onMain {
      let controller = IOSRecoveryViewController(
        testMode: .restore, committer: ManualRecoveryCommitter(), capture: { .safe }
      ) { result in
        callbacks += 1
        self.assertFailure(result, .recoveryInterrupted)
        done.fulfill()
      }
      ui = try NativeRecoveryTestUI(controller, scene: scene, shown: { shown.fulfill() })
    }
    defer { onMain { ui?.hide() } }
    wait(for: [shown], timeout: 8)

    onMain {
      NotificationCenter.default.post(
        name: UIApplication.willResignActiveNotification, object: nil)
      XCTAssertEqual(callbacks, 0)
      XCTAssertFalse(ui!.controller.testShieldVisible)
      XCTAssertTrue(
        NativeRecoveryTestUI.descendants(ui!.controller.view).contains { $0 is UITextInput })
      NotificationCenter.default.post(
        name: UIApplication.didEnterBackgroundNotification, object: nil)
    }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(callbacks, 1)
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
        self.assertFailure(result, .screenCaptureActive)
        callbacks += 1; done.fulfill()
      }
      ui = try NativeRecoveryTestUI(controller, scene: scene, shown: { shown.fulfill() })
    }
    defer { onMain { ui?.hide() } }
    wait(for: [shown], timeout: 8)
    try onMain {
      let controller = ui!.controller
      XCTAssertFalse(controller.testShieldVisible)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view).contains { $0 is UITextInput })
      try ui!.restoreAndConfirm()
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
    var unsafeCaptureObserved = false
    var callbacks = 0
    var ui: NativeRecoveryTestUI?
    try onMain {
      let controller = IOSRecoveryViewController(testMode: .create, native: native,
        committer: ManualRecoveryCommitter(), capture: {
          reads += 1
          unsafeCaptureObserved = unsafeCaptureObserved || reads > 2
          return reads <= 2 ? .safe : .captured
        }) { result in
          callbacks += 1
          self.assertFailure(result, .screenCaptureActive); done.fulfill()
        }
      ui = try NativeRecoveryTestUI(controller, scene: scene, shown: { shown.fulfill() })
    }
    defer { onMain { ui?.hide() } }
    wait(for: [shown, done], timeout: 8)
    onMain {
      XCTAssertTrue(ui!.controller.testShieldVisible)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? UIButton }.isEmpty)
    }
    // Additional display-safety guards may read capture state before reveal.
    XCTAssertTrue(unsafeCaptureObserved)
    XCTAssertEqual(callbacks, 1)
    XCTAssertEqual(native.creates, 1, "The capture change must happen after draft creation")
    XCTAssertEqual(native.aborts, 1)
  }

  func testRecoveryVoiceOverNoticeIsAssistiveOnlyAndOncePerSession() {
    onMain {
      let notice = IOSRecoveryVoiceOverNotice()
      var active = false
      var announcements: [String] = []
      notice.testIsVoiceOverRunning = { active }
      notice.testAnnouncement = { announcements.append($0) }
      notice.announceIfNeeded()
      XCTAssertTrue(announcements.isEmpty)
      active = true
      notice.announceIfNeeded()
      notice.announceIfNeeded()
      active = false
      notice.announceIfNeeded()
      active = true
      notice.announceIfNeeded()
      XCTAssertEqual(announcements, ["VoiceOver can read your secret passphrase aloud. Use a private space."])
    }
  }

  func testCreateGridAndConfirmationMoveFocusToNonSecretHeadingsAndSuppressLateFocus() throws {
    let shown = expectation(description: "native create shown")
    let initialFocused = expectation(description: "first reveal heading focused")
    let confirmationFocused = expectation(description: "confirmation heading focused")
    let lateFocus = expectation(description: "closed recovery must not move screen focus")
    lateFocus.isInverted = true
    let done = expectation(description: "native create cancelled")
    var suppressFocus = false
    var hasFocusedInitial = false
    var announcements: [String] = []
    var ui: NativeRecoveryTestUI?
    try onMain {
      let controller = IOSRecoveryViewController(testMode: .create,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { result in
          self.assertFailure(result, .cancelled)
          done.fulfill()
        }
      controller.testVoiceOverNotice.testIsVoiceOverRunning = { true }
      controller.testVoiceOverNotice.testAnnouncement = { announcements.append($0) }
      controller.testScreenFocus = { target in
        if suppressFocus { lateFocus.fulfill(); return }
        let label = target as? UILabel
        XCTAssertTrue(label?.accessibilityTraits.contains(.header) == true)
        XCTAssertNil(target.accessibilityValue, "Focus must not publish a recovery word")
        switch label?.text {
        case IOSNativeCopy.setupPhraseTitle: if !hasFocusedInitial { hasFocusedInitial = true; initialFocused.fulfill() }
        case IOSNativeCopy.backupQuizSelectWord(1): confirmationFocused.fulfill()
        default: break
        }
      }
      ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
    }
    wait(for: [shown, initialFocused], timeout: 8)
    try onMain {
      let header = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .compactMap { $0 as? IOSRecoveryTitleBar }.first)
      XCTAssertEqual(header.titleLabel.text, "")
      let covered = NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? IOSSecretWordCell }
      XCTAssertEqual(covered.count, 24); XCTAssertTrue(covered.allSatisfy { $0.accessibilityValue == nil })
      XCTAssertTrue(announcements.isEmpty)
      try ui!.click(IOSNativeCopy.showSetupWords)
      let cells = NativeRecoveryTestUI.descendants(ui!.controller.view).filter { $0 is IOSSecretWordCell }
      XCTAssertEqual(cells.count, 24)
      XCTAssertEqual((cells.first?.superview?.superview as? IOSSecretWordGrid)?.columns, 3)
      try ui!.startBackupQuiz()
    }
    wait(for: [confirmationFocused], timeout: 2)
    try onMain {
      let header = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .compactMap { $0 as? IOSRecoveryTitleBar }.first)
      XCTAssertEqual(header.titleLabel.text, "")
      suppressFocus = true
      XCTAssertEqual(header.control.accessibilityLabel, IOSNativeCopy.walletPINBack)
      header.control.sendActions(for: .touchUpInside)
      XCTAssertEqual(announcements, [IOSNativeCopy.phraseVoiceOverWarning])
      ui!.controller.close()
    }
    wait(for: [lateFocus], timeout: 0.2)
    wait(for: [done], timeout: 8)
    onMain { ui?.window.isHidden = true }
  }

  func testRecoveryKeepsVisibleSetupAwakeWithoutCountdownAndRestoresPriorPolicy() throws {
    let shown = expectation(description: "native create shown")
    let done = expectation(description: "native create cancelled")
    var ui: NativeRecoveryTestUI?
    var previousIdleTimerDisabled = false
    try onMain {
      previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
      UIApplication.shared.isIdleTimerDisabled = false
      let controller = IOSRecoveryViewController(testMode: .create,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { result in
          self.assertFailure(result, .cancelled)
          done.fulfill()
        }
      ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
    }
    defer {
      onMain {
        ui?.window.isHidden = true
        UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled
      }
    }
    wait(for: [shown], timeout: 8)
    onMain {
      XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)
      let texts = NativeRecoveryTestUI.descendants(ui!.controller.view)
        .compactMap { ($0 as? UILabel)?.text }
      XCTAssertFalse(texts.contains { $0.hasPrefix("Time remaining ") })
      XCTAssertFalse(texts.contains("This screen closes automatically."))
      ui!.hide()
      XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)
    }
    wait(for: [done], timeout: 8)
  }



  func testRestoreUIUsesSecureSystemInputLocalCandidatesAndOneRestoreAction() throws {
    let shown = expectation(description: "native restore shown")
    let done = expectation(description: "native restore cancelled")
    var announcements: [String] = []
    var ui: NativeRecoveryTestUI?
    try onMain {
      let controller = IOSRecoveryViewController(testMode: .restore,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { result in
          self.assertFailure(result, .cancelled); done.fulfill()
        }
      controller.testVoiceOverNotice.testIsVoiceOverRunning = { true }
      controller.testVoiceOverNotice.testAnnouncement = { announcements.append($0) }
      ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      let input = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .compactMap { $0 as? UITextField }.first)
      XCTAssertEqual(input.textAlignment, .left)
      XCTAssertEqual(input.font, IOSVaultFoundation.title2.font(compatibleWith: input.traitCollection))
      XCTAssertEqual(input.superview?.layer.cornerRadius, 20)
      XCTAssertEqual(input.superview?.bounds.height, 68)
      XCTAssertNil(input.inputAccessoryView)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui!.controller.view).allSatisfy { !($0 is IOSSecretWordCell) })
      XCTAssertTrue(input.isSecureTextEntry)
      XCTAssertEqual(input.textContentType, .oneTimeCode)
      XCTAssertEqual(input.autocorrectionType, .no)
      XCTAssertEqual(input.spellCheckingType, .no)
      XCTAssertEqual(input.smartQuotesType, .no)
      XCTAssertEqual(input.smartDashesType, .no)
      XCTAssertEqual(input.smartInsertDeleteType, .no)
      XCTAssertEqual(input.autocapitalizationType, .none)
      if #available(iOS 17.0, *) { XCTAssertEqual(input.inlinePredictionType, .no) }
      let keyboardTop = ui!.controller.view.bounds.height * 0.55
      let keyboardFrame = CGRect(x: 0, y: keyboardTop, width: ui!.controller.view.bounds.width,
                                 height: ui!.controller.view.bounds.height - keyboardTop)
      ui!.controller.testApplyKeyboardFrame(keyboardFrame)
      XCTAssertLessThanOrEqual(try XCTUnwrap(ui!.controller.testRecoveryInputFrame).maxY, keyboardTop)
      XCTAssertEqual(try XCTUnwrap(ui!.controller.testKeyboardTop), keyboardTop, accuracy: 0.5)
      XCTAssertFalse(input.delegate?.textField?(input, shouldChangeCharactersIn: NSRange(location: 0, length: 0),
        replacementString: "ABANDON!") ?? true)
      XCTAssertTrue(input.text?.isEmpty == true)
      input.text = "aban"
      input.sendActions(for: .editingChanged)
      let candidate = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == "abandon" })
      candidate.sendActions(for: .touchUpInside)
      XCTAssertTrue(input.text?.isEmpty == true)
      for _ in 0..<22 { try ui!.typeAndSubmit("abandon") }
      try ui!.typeAndSubmit("art")
      XCTAssertFalse(input.isDescendant(of: ui!.controller.view))
      XCTAssertTrue(input.text?.isEmpty == true)
      let words = NativeRecoveryTestUI.descendants(ui!.controller.view)
        .filter { $0.accessibilityLabel?.hasPrefix("Word ") == true && $0 is UIControl && !($0 is UITextField) }
      XCTAssertEqual(words.map(\.accessibilityLabel), ["Word 24"])
      XCTAssertNil(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == "Confirm recovery words" })
      XCTAssertNotNil(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == "Continue" })
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == "Continue" }?.isEnabled == true)
      ui!.controller.testApplyKeyboardFrame(nil)
      XCTAssertFalse(ui!.controller.testRecoveryInputIsFirstResponder)
      XCTAssertNil(ui!.controller.testKeyboardTop)
      XCTAssertFalse(NativeRecoveryTestUI.descendants(ui!.controller.view).contains { $0 is UITextField })
      XCTAssertLessThanOrEqual(try XCTUnwrap(ui!.controller.testRestoreActionFrame).maxY,
        ui!.controller.view.bounds.height - ui!.controller.view.safeAreaInsets.bottom)
      XCTAssertEqual(words.first?.accessibilityValue, "art")
      XCTAssertFalse(words.first?.accessibilityTraits.contains(.button) ?? true)
      XCTAssertTrue(announcements.isEmpty)
      ui!.hide()
    }
    wait(for: [done], timeout: 8)
  }

  func testRestoreUniquePrefixAndChecksumErrorStartsOver() throws {
    let shown = expectation(description: "restore shown")
    let done = expectation(description: "restore cancelled")
    var ui: NativeRecoveryTestUI?
    try onMain {
      let controller = IOSRecoveryViewController(testMode: .restore,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { result in
          self.assertFailure(result, .cancelled); done.fulfill()
        }
      ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
    }
    defer { onMain { ui?.hide() } }
    wait(for: [shown], timeout: 8)
    try onMain {
      func nextState(_ position: String, progress: String, enabled: Bool) throws {
        let views = NativeRecoveryTestUI.descendants(ui!.controller.view)
        let positions = views.compactMap { ($0 as? UILabel)?.text }
          .filter { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
        XCTAssertEqual(positions, [position])
        XCTAssertEqual(views.compactMap { $0 as? UITextField }.count, 1)
        let cosmetic = views.compactMap { $0 as? IOSSecretWordCell }
        XCTAssertLessThanOrEqual(cosmetic.count, 1)
        XCTAssertTrue(cosmetic.allSatisfy { $0.accessibilityElementsHidden })
        if !cosmetic.isEmpty {
          RunLoop.main.run(until: Date().addingTimeInterval(0.9))
          XCTAssertTrue(NativeRecoveryTestUI.descendants(ui!.controller.view).allSatisfy { !($0 is IOSSecretWordCell) })
        }
        XCTAssertFalse(views.compactMap { ($0 as? UILabel)?.text }.contains(progress))
        let step = try XCTUnwrap(views.compactMap { $0 as? IOSNativeSetupProgress }.first)
        XCTAssertEqual(step.accessibilityLabel, "Step 3 of 3: Back up")
        XCTAssertEqual(step.accessibilityValue, progress)
        XCTAssertEqual(step.fraction,
          0.08 + 0.92 * CGFloat((Int(position) ?? 1) - 1) / 24, accuracy: 0.001)
        let next = try XCTUnwrap(views.compactMap { $0 as? UIButton }
          .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryConfirm })
        XCTAssertEqual(next.configuration?.title, IOSNativeCopy.recoveryContinue)
        XCTAssertEqual(next.isEnabled, enabled)
      }
      var input = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? UITextField }.first)
      try nextState("1", progress: "0 of 24 words entered · Word 1", enabled: false)
      input.text = "aban"; input.sendActions(for: .editingChanged)
      XCTAssertEqual(input.text, "aban", "A unique prefix must not auto-advance")
      try nextState("1", progress: "0 of 24 words entered · Word 1", enabled: true)
      try ui!.click(IOSNativeCopy.recoveryContinue)
      // Native selection is already authoritative while the index-only departing cell is cosmetic.
      let departing = NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? IOSSecretWordCell }
      XCTAssertLessThanOrEqual(departing.count, 1)
      XCTAssertTrue(departing.allSatisfy { $0.accessibilityElementsHidden })
      RunLoop.main.run(until: Date().addingTimeInterval(0.08))
      let ring = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view).first { $0.layer.borderWidth == 3 })
      XCTAssertTrue(ring.transform.isIdentity)
      XCTAssertEqual(input.superview?.alpha, 1, "The public front plate must stay opaque")
      let previousBeforeModal = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? UIButton }
        .first { $0.accessibilityLabel == IOSNativeCopy.previousRecoveryWord })
      let previousAccessibility = previousBeforeModal.accessibilityElementsHidden
      try ui!.click(IOSNativeCopy.viewEnteredRecoveryWords)
      XCTAssertTrue(previousBeforeModal.accessibilityElementsHidden)
      let entered = NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? IOSSecretWordCell }
      XCTAssertEqual(entered.count, 24)
      XCTAssertEqual(entered.first?.accessibilityValue, "abandon")
      XCTAssertTrue(entered.dropFirst().allSatisfy { $0.accessibilityValue == nil })
      try ui!.click(IOSNativeCopy.close)
      XCTAssertEqual(previousBeforeModal.accessibilityElementsHidden, previousAccessibility)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui!.controller.view).allSatisfy { !($0 is IOSSecretWordCell) })
      let previous = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? UIButton }
        .first { $0.accessibilityLabel == IOSNativeCopy.previousRecoveryWord })
      previous.sendActions(for: .touchUpInside)
      try nextState("1", progress: "0 of 24 words entered · Word 1", enabled: false)
      try ui!.typeAndSubmit("abandon")
      input.text = "ab"; input.sendActions(for: .editingChanged)
      try nextState("2", progress: "1 of 24 words entered · Word 2", enabled: false)
      XCTAssertFalse(input.delegate?.textFieldShouldReturn?(input) ?? true)
      input.text = "aban"; input.sendActions(for: .editingChanged)
      XCTAssertFalse(input.delegate?.textField?(input, shouldChangeCharactersIn: NSRange(location: 4, length: 0), replacementString: " ") ?? true)
      input.text = "zzzz"; input.sendActions(for: .editingChanged)
      XCTAssertFalse(input.delegate?.textFieldShouldReturn?(input) ?? true)
      try nextState("3", progress: "2 of 24 words entered · Word 3", enabled: false)
      let inputError = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .compactMap { $0 as? IOSRecoveryInputErrorView }.first)
      XCTAssertFalse(inputError.isHidden)
      XCTAssertEqual(inputError.accessibilityLabel, IOSRecoveryInputErrorView.message)
      XCTAssertFalse(inputError.accessibilityLabel?.contains("zzzz") == true)
      XCTAssertEqual(inputError.messageLabel.textColor.resolvedColor(with: ui!.controller.traitCollection),
        IOSRecoveryStyle.recoveryDanger.resolvedColor(with: ui!.controller.traitCollection))
      XCTAssertEqual(inputError.iconView.tintColor.resolvedColor(with: ui!.controller.traitCollection),
        IOSRecoveryStyle.recoveryDanger.resolvedColor(with: ui!.controller.traitCollection))
      ui!.controller.view.layoutIfNeeded()
      XCTAssertEqual(inputError.iconView.bounds.size, CGSize(width: 16, height: 16))
      XCTAssertFalse(try XCTUnwrap(inputError.iconView.image).isSymbolImage)
      XCTAssertGreaterThanOrEqual(inputError.convert(inputError.bounds, to: ui!.controller.view).minY,
        input.convert(input.bounds, to: ui!.controller.view).maxY)
      try nextState("3", progress: "2 of 24 words entered · Word 3", enabled: false)
      input.text = "aban"; input.sendActions(for: .editingChanged)
      XCTAssertTrue(inputError.isHidden, "Changing the entry clears the stale validation error")
      XCTAssertFalse(input.delegate?.textFieldShouldReturn?(input) ?? true)
      for _ in 0..<20 { try ui!.typeAndSubmit("abandon") }
      try nextState("24", progress: "23 of 24 words entered · Word 24", enabled: false)
      input.text = "abandon"; input.sendActions(for: .editingChanged)
      try ui!.click(IOSNativeCopy.recoveryContinue)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { ($0 as? UILabel)?.text }
        .contains("All 24 words entered."))
      try ui!.click("Continue")
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { ($0 as? UILabel)?.text }
        .contains { $0.contains("don't form a valid secret passphrase") })
      XCTAssertFalse(NativeRecoveryTestUI.descendants(ui!.controller.view).contains { $0 is UITextField })
      try ui!.click("Start over")
      input = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? UITextField }.first)
      XCTAssertTrue(input.isSecureTextEntry)
      XCTAssertTrue(input.text?.isEmpty == true)
      try nextState("1", progress: "0 of 24 words entered · Word 1", enabled: false)
    }
    onMain { ui?.hide() }
    wait(for: [done], timeout: 8)
  }

  func testNativeWordGridAdaptsColumnsWithoutShrinkingTheWords() throws {
    XCTAssertEqual(IOSSecretWordGrid.columnCount(width: 342, fontScale: 1), 3)
    XCTAssertEqual(IOSSecretWordGrid.columnCount(width: 272, fontScale: 2), 1)
    XCTAssertEqual(IOSSecretWordGrid.columnCount(width: 342, fontScale: 1.4), 2)
    XCTAssertEqual(IOSSecretWordGrid.columnCount(width: 0, fontScale: 1), 1)
  }

  func testPublicPhraseRevealProgression() throws {
    let shown = expectation(description: "public reveal progression")
    let done = expectation(description: "public reveal progression retired")
    let native = RecoveryFaultNative(); native.publicDisplay = true
    var ui: NativeRecoveryTestUI!
    try onMain {
      let controller = IOSRecoveryViewController(testMode: .create, native: native,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }
      controller.overrideUserInterfaceStyle = .light
      ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      try ui.click(IOSNativeCopy.showSetupWords)
      let start = Date()
      for milliseconds in [0, 80, 200, 460] {
        RunLoop.main.run(until: start.addingTimeInterval(Double(milliseconds) / 1000))
        let cells = NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? IOSSecretWordCell }
        XCTAssertEqual(cells.count, 24)
        for (position, cell) in cells.enumerated() {
          if let word = cell.accessibilityValue { XCTAssertEqual(word, position == 23 ? "art" : "abandon") }
        }
        let image = XCTAttachment(data: ui.captureVerifiedPublicFixture(), uniformTypeIdentifier: "public.png")
        image.name = "native-reveal-progression-\(milliseconds)ms.png"; image.lifetime = .keepAlways; add(image)
        if milliseconds == 80 { XCTAssertNotNil(cells.first?.accessibilityValue); XCTAssertNil(cells.last?.accessibilityValue) }
        if milliseconds == 460 { XCTAssertTrue(cells.allSatisfy { $0.accessibilityValue != nil }) }
      }
      ui.hide()
    }
    wait(for: [done], timeout: 8)
  }

  #if VAULT_NATIVE_POLISH_CAPTURE
  func testPublicReadOnlyGridTrackingCaptures() throws {
    for profile in NativePolishCapture.rulesProfiles.filter({ $0.width == 393 }) {
      let shown = expectation(description: "public phrase typography")
      let done = expectation(description: "public phrase typography retired")
      let native = RecoveryFaultNative(); native.publicDisplay = true
      var ui: NativeRecoveryTestUI!
      try onMain {
        let controller = IOSRecoveryViewController(testMode: .create, native: native,
          committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }
        controller.overrideUserInterfaceStyle = profile.style
        ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
      }
      wait(for: [shown], timeout: 8)
      NativePolishCapture.awaitEntryEndpoint(controller: ui.controller, test: self)
      try onMain {
        NativePolishCapture.apply(profile, to: ui.controller)
        try NativePolishCapture.record("create-covered", profile: profile, controller: ui.controller, test: self)
        try ui.showSetupWordsIfNeeded()
        try NativePolishCapture.record("create-revealed", profile: profile, controller: ui.controller, test: self)
        ui.hide()
      }
      wait(for: [done], timeout: 8)
    }
  }

  func testPublicNativeSetupCanonicalCaptures() throws {
    for profile in NativePolishCapture.rulesProfiles {
      let shown = expectation(description: "public setup canonical frame")
      let done = expectation(description: "public setup canonical frame retired")
      let native = RecoveryFaultNative(); native.publicDisplay = true
      var ui: NativeRecoveryTestUI!
      try onMain {
        let controller = IOSRecoveryViewController(testMode: .create, native: native,
          committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }
        controller.overrideUserInterfaceStyle = profile.style
        if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = profile.category }
        ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
      }
      wait(for: [shown], timeout: 8)
      NativePolishCapture.awaitEntryEndpoint(controller: ui.controller, test: self)
      try onMain {
        NativePolishCapture.apply(profile, to: ui.controller)
        try NativePolishCapture.record("create-covered", profile: profile, controller: ui.controller, test: self)
        try ui.showSetupWordsIfNeeded()
        try NativePolishCapture.record("create-revealed", profile: profile, controller: ui.controller, test: self)
        try ui.startBackupQuiz()
        try NativePolishCapture.record("quiz", profile: profile, controller: ui.controller, test: self)
        let wrong = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? UIButton }
          .first { $0.accessibilityIdentifier == "vault.native.recovery.quiz_option_2" })
        wrong.sendActions(for: .touchUpInside)
        try NativePolishCapture.record("quiz-wrong", profile: profile, controller: ui.controller, test: self)
        let deadline = Date().addingTimeInterval(1.5)
        while wrong.isDescendant(of: ui.controller.view), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        for _ in 0..<2 { try choosePublicQuiz(ui, option: 1) }
        try NativePolishCapture.record("retry", profile: profile, controller: ui.controller, test: self)
        ui.hide()
      }
      wait(for: [done], timeout: 8)
    }
  }

  #endif

  func testPublicCreateGridDesignCaptures() throws {
    let profiles: [(String, CGFloat, CGFloat, UIUserInterfaceStyle, UIContentSizeCategory)] = [
      ("393-light", 393, 852, .light, .large), ("393-dark", 393, 852, .dark, .large),
      ("320-large-light", 320, 740, .light, .accessibilityExtraExtraLarge),
      ("320-large-dark", 320, 740, .dark, .accessibilityExtraExtraLarge),
    ]
    for (profile, width, height, style, category) in profiles {
      let shown = expectation(description: profile + " public create adapter shown")
      let done = expectation(description: profile + " public create adapter cancelled")
      var ui: NativeRecoveryTestUI?
      try onMain {
        let native = RecoveryFaultNative(); native.publicDisplay = true
        let controller = IOSRecoveryViewController(testMode: .create, native: native,
          committer: ManualRecoveryCommitter(), capture: { .safe }) { result in
            self.assertFailure(result, .cancelled); done.fulfill()
          }
        controller.overrideUserInterfaceStyle = style
        if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = category }
        ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
      }
      wait(for: [shown], timeout: 8)
      try onMain {
        let controller = ui!.controller
        defer { ui!.hide() }
        func capture(_ name: String, range: ClosedRange<Int>) -> Bool {
          controller.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
          controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
          let cells = NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? IOSSecretWordCell }
          let expected = Set(range.map(IOSNativeAccessibilityID.recoveryWord))
          let valid = cells.count == expected.count && Set(cells.compactMap(\.accessibilityIdentifier)) == expected &&
            cells.allSatisfy { cell in
              guard let role = cell.accessibilityIdentifier,
                    let position = Int(role.split(separator: ".").last ?? "") else { return false }
              return cell.accessibilityValue == (position == 24 ? "art" : "abandon")
            }
          guard valid else {
            controller.close(); XCTFail("Public display fixture did not match \(name); no screenshot retained"); return false
          }
          let attachment = XCTAttachment(data: ui!.captureVerifiedPublicFixture(),
            uniformTypeIdentifier: "public.png")
          attachment.name = "native-\(name)-\(profile).png"; attachment.lifetime = .keepAlways; add(attachment)
          return true
        }
        let masked = NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? IOSSecretWordCell }
        XCTAssertEqual(masked.count, 24); XCTAssertTrue(masked.allSatisfy { $0.accessibilityValue == nil })
        guard masked.count == 24,
              Set(masked.compactMap(\.accessibilityIdentifier)) == Set((1...24).map(IOSNativeAccessibilityID.recoveryWord)),
              masked.allSatisfy({ $0.accessibilityValue == nil }) else {
          controller.close(); XCTFail("Masked public fixture did not match; no screenshot retained"); return
        }
        let initial = XCTAttachment(data: ui!.captureVerifiedPublicFixture(), uniformTypeIdentifier: "public.png")
        initial.name = "native-create-masked-\(profile).png"; initial.lifetime = .keepAlways; add(initial)
        try ui!.click(IOSNativeCopy.showSetupWords)
        // The separately required progression test checks timing; this catalog
        // must capture only after every exact public fixture word is revealed.
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline {
          let cells = NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? IOSSecretWordCell }
          if cells.count == 24 && cells.allSatisfy({ cell in
            guard let role = cell.accessibilityIdentifier,
                  let position = Int(role.split(separator: ".").last ?? "") else { return false }
            return cell.accessibilityValue == (position == 24 ? "art" : "abandon")
          }) { break }
          RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        guard capture("create-grid", range: 1...24) else { return }
        let scroll = try XCTUnwrap(NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UIScrollView }.first)
        scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height)), animated: false)
        guard capture("create-grid-bottom", range: 1...24) else { return }
        try ui!.startBackupQuiz()
        let descendants = NativeRecoveryTestUI.descendants(controller.view)
        XCTAssertTrue(descendants.compactMap { $0 as? IOSSecretWordCell }.isEmpty)
        XCTAssertFalse(descendants.contains { $0 is UITextField })
        XCTAssertEqual(descendants.compactMap { $0 as? UIButton }.filter {
          $0.accessibilityIdentifier?.hasPrefix("vault.native.recovery.quiz_option_") == true
        }.count, 5)
      }
      wait(for: [done], timeout: 8)
    }
  }


  #if VAULT_NATIVE_POLISH_CAPTURE
  func testPublicRestoreEnteredDesignCaptures() throws {
    for profile in NativePolishCapture.rulesProfiles {
      let shown = expectation(description: "public entered-word preview")
      let done = expectation(description: "public entered-word preview retired")
      var ui: NativeRecoveryTestUI!
      try onMain {
        let controller = IOSRecoveryViewController(testMode: .restore,
          committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }
        controller.overrideUserInterfaceStyle = profile.style
        if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = profile.category }
        ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
      }
      wait(for: [shown], timeout: 8)
      NativePolishCapture.awaitEntryEndpoint(controller: ui.controller, test: self)
      try NativePolishCapture.captureState("restore-entry-empty", profile: profile, controller: ui.controller, test: self, keyboard: true)
      try onMain {
        for _ in 0..<3 { try ui.typeAndSubmit("abandon") }
        try ui.click(IOSNativeCopy.viewEnteredRecoveryWords)
      }
      try NativePolishCapture.captureState("restore-entered-words", profile: profile, controller: ui.controller, test: self)
      onMain { ui.hide() }
      wait(for: [done], timeout: 8)
    }
  }

  #endif

  func testPublicNativeRecoveryDesignCaptures() throws {
    let profiles: [(String, CGFloat, CGFloat, UIUserInterfaceStyle, UIContentSizeCategory)] = [
      ("390-light", 390, 844, .light, .large), ("390-dark", 390, 844, .dark, .large),
      ("320-large-light", 320, 740, .light, .accessibilityExtraExtraLarge),
      ("320-large-dark", 320, 740, .dark, .accessibilityExtraExtraLarge),
    ]
    for (profile, width, height, style, category) in profiles {
      let shown = expectation(description: profile + " restore shown")
      let done = expectation(description: profile + " restore cancelled")
      let committer = ManualRecoveryCommitter()
      var ui: NativeRecoveryTestUI?
      try onMain {
        let controller = IOSRecoveryViewController(testMode: .restore,
          committer: committer, capture: { .safe }) { result in
            self.assertFailure(result, .cancelled); done.fulfill()
          }
        controller.overrideUserInterfaceStyle = style
        if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = category }
        ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
      }
      wait(for: [shown], timeout: 8)
      try onMain {
        let controller = ui!.controller
        defer { ui!.hide() }
        func capture(_ name: String, enteredCount: Int, prefix: String? = nil,
                     finalWord: String? = nil, invalidChecksum: Bool = false,
                     enteredPreview: Bool = false) throws -> Bool {
          controller.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
          controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
          if prefix != nil && !enteredPreview {
            // The index-only departing word is cosmetic; entry has no inline grid.
            let deadline = Date().addingTimeInterval(1.5)
            while NativeRecoveryTestUI.descendants(controller.view).contains(where: { $0 is IOSSecretWordCell }),
                  Date() < deadline {
              RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
          }
          let views = NativeRecoveryTestUI.descendants(controller.view)
          let cells = views.compactMap { $0 as? IOSSecretWordCell }
          let inputs = views.compactMap { $0 as? UITextField }
          let labels = views.compactMap { ($0 as? UILabel)?.text }
          let progress = try XCTUnwrap(views.compactMap { $0 as? IOSNativeSetupProgress }.first)
          XCTAssertEqual(progress.accessibilityLabel, "Step 3 of 3: Back up")
          XCTAssertEqual(progress.fraction, IOSNativeSetupProgress.backupFraction(enteredCount), accuracy: 0.001)
          XCTAssertNil(committer.token)
          let noInlineGrid = !views.contains { $0 is IOSSecretWordGrid }
          var valid = noInlineGrid && committer.token == nil &&
            progress.accessibilityLabel == "Step 3 of 3: Back up" &&
            abs(progress.fraction - IOSNativeSetupProgress.backupFraction(enteredCount)) <= 0.001
          if enteredPreview {
            let expectedIDs = Set((1...24).map(IOSNativeAccessibilityID.recoveryWord))
            valid = valid && enteredCount == 23 && cells.count == 24 &&
              Set(cells.compactMap(\.accessibilityIdentifier)) == expectedIDs &&
              labels.contains(IOSNativeCopy.enteredRecoveryCount(enteredCount))
            valid = valid && cells.allSatisfy { cell in
              guard let row = cell.superview as? UIStackView else { return false }
              return row.axis == .horizontal && row.arrangedSubviews.compactMap { $0 as? IOSSecretWordCell }.count == 2
            }
            for position in 1...24 {
              let matches = cells.filter { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryWord(position) }
              valid = valid && matches.count == 1 &&
                matches.first?.accessibilityValue == (position <= enteredCount ? "abandon" : nil)
            }
          } else if let finalWord {
            let message = invalidChecksum ? IOSNativeCopy.invalidRecoveryPhrase : IOSNativeCopy.allWordsEntered
            let action = invalidChecksum ? IOSNativeCopy.restartRestore : IOSNativeCopy.recoveryContinue
            let primary = views.compactMap { $0 as? UIButton }.first {
              $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryConfirm
            }
            valid = valid && enteredCount == 24 && inputs.isEmpty && cells.count == 1 &&
              cells.first?.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryWord(24) &&
              cells.first?.accessibilityValue == finalWord && labels.contains(message) &&
              progress.accessibilityValue == message &&
              (primary?.configuration?.title == action || primary?.currentTitle == action) && primary?.isEnabled == true
          } else if let prefix {
            valid = valid && cells.isEmpty && inputs.count == 1 && inputs.first?.isSecureTextEntry == true &&
              inputs.first?.text == prefix && progress.accessibilityValue ==
                IOSNativeCopy.wordEntryProgress(count: enteredCount, next: enteredCount + 1)
          } else {
            valid = false
          }
          guard valid else {
            controller.close(); XCTFail("Public restore fixture did not match \(name); no screenshot retained"); return false
          }
          let attachment = XCTAttachment(data: ui!.capture(), uniformTypeIdentifier: "public.png")
          attachment.name = "native-restore-\(profile)-\(name).png"; attachment.lifetime = .keepAlways; add(attachment)
          var scroll: UIScrollView?
          if enteredPreview {
            var ancestor = cells.first?.superview
            while let view = ancestor {
              if let candidate = view as? UIScrollView { scroll = candidate; break }
              ancestor = view.superview
            }
          } else {
            scroll = views.compactMap { $0 as? UIScrollView }.first
          }
          let surfaceScroll = try XCTUnwrap(scroll)
          let data = try JSONSerialization.data(withJSONObject: [
            "schema": "vault.native-word-grid-design.v1", "syntheticOnly": true,
            "surface": name, "surfaceRole": enteredPreview ? "read-only-entered-preview" : finalWord == nil ? "entry" : "completed-last-word",
            "profile": profile, "width": width, "height": height,
            "columns": enteredPreview ? 2 : 0, "cells": cells.count, "enteredWordCount": enteredCount,
            "scrollContentHeight": surfaceScroll.contentSize.height, "scrollViewportHeight": surfaceScroll.bounds.height,
            "safeTop": controller.view.safeAreaInsets.top, "safeBottom": controller.view.safeAreaInsets.bottom,
            "keyboardIncluded": false, "protectedReadInvoked": false,
          ], options: [.sortedKeys])
          let metrics = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
          metrics.name = "native-restore-\(profile)-\(name).json"; metrics.lifetime = .keepAlways; add(metrics)
          return true
        }
        guard try capture("empty", enteredCount: 0, prefix: "") else { return }
        var input = try XCTUnwrap(NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UITextField }.first)
        input.text = "zzzz"; input.sendActions(for: .editingChanged)
        XCTAssertFalse(input.delegate?.textFieldShouldReturn?(input) ?? true)
        let inputError = try XCTUnwrap(NativeRecoveryTestUI.descendants(controller.view)
          .compactMap { $0 as? IOSRecoveryInputErrorView }.first)
        XCTAssertFalse(inputError.isHidden)
        guard try capture("invalid-word", enteredCount: 0, prefix: "zzzz") else { return }
        input.text = "aban"; input.sendActions(for: .editingChanged)
        XCTAssertTrue(inputError.isHidden)
        guard try capture("unique-prefix", enteredCount: 0, prefix: "aban") else { return }
        XCTAssertEqual(input.text, "aban")
        XCTAssertFalse(input.delegate?.textFieldShouldReturn?(input) ?? true)
        try ui!.typeAndSubmit("abandon"); try ui!.typeAndSubmit("abandon")
        guard try capture("three-words", enteredCount: 3, prefix: "") else { return }
        for _ in 0..<20 { try ui!.typeAndSubmit("abandon") }
        guard try capture("before-word-24", enteredCount: 23, prefix: "") else { return }
        try ui!.click(IOSNativeCopy.viewEnteredRecoveryWords)
        guard try capture("bad-vector-entered-preview", enteredCount: 23, enteredPreview: true) else { return }
        try ui!.click(IOSNativeCopy.close)
        try ui!.typeAndSubmit("abandon")
        guard try capture("bad-vector-all-entered", enteredCount: 24, finalWord: "abandon") else { return }
        try ui!.click("Continue")
        guard try capture("checksum-error", enteredCount: 24, finalWord: "abandon", invalidChecksum: true) else { return }
        try ui!.click("Start over")
        input = try XCTUnwrap(NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UITextField }.first)
        XCTAssertTrue(input.isSecureTextEntry); XCTAssertEqual(input.text, "")
        guard try capture("restart-empty", enteredCount: 0, prefix: "") else { return }
        for _ in 0..<23 { try ui!.typeAndSubmit("abandon") }
        guard try capture("valid-before-word-24", enteredCount: 23, prefix: "") else { return }
        try ui!.click(IOSNativeCopy.viewEnteredRecoveryWords)
        guard try capture("valid-vector-entered-preview", enteredCount: 23, enteredPreview: true) else { return }
        try ui!.click(IOSNativeCopy.close)
        try ui!.typeAndSubmit("art")
        guard try capture("all-entered", enteredCount: 24, finalWord: "art") else { return }
      }
      wait(for: [done], timeout: 8)
    }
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
  func testVisibleSetupWakeReleasesAfterConcealmentAndPreservesTheInterruptionFact() throws {
    let cases: [(IOSRecoverySession.Mode, Bool)] = [
      (.create, false), (.create, true), (.restore, false), (.restore, true),
    ]
    for (mode, screenshot) in cases {
      let native = RecoveryFaultNative(); native.publicDisplay = true
      let shown = expectation(description: "public native setup visible")
      let done = expectation(description: "exact interruption drained")
      var ui: NativeRecoveryTestUI!, disabled = false
      try onMain {
        let idle = IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 })
        let controller = IOSRecoveryViewController(testMode: mode, native: native,
          committer: ManualRecoveryCommitter(), capture: { .safe }, idle: idle) { result in
            self.assertFailure(result, screenshot ? .recoveryScreenshotExposure : .recoveryInterrupted)
            XCTAssertTrue(ui.controller.testShieldVisible)
            XCTAssertFalse(disabled, "The exact wake grant must end after concealment and before terminal delivery")
            done.fulfill()
          }
        ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
      }
      wait(for: [shown], timeout: 8)
      try onMain {
        XCTAssertTrue(disabled)
        if mode == .restore {
          if screenshot { try ui.typeAndSubmit("abandon") }
          else {
            for _ in 0..<23 { try ui.typeAndSubmit("abandon") }
            try ui.typeAndSubmit("art")
          }
        } else if mode == .create {
          if screenshot { try ui.click(IOSNativeCopy.showSetupWords) }
          else { try ui.startBackupQuiz() }
        }
        XCTAssertTrue(disabled, "The visible confirmation and completed restore entry keep the same wake owner")
        if screenshot { ui.controller.testScreenshotTaken() }
        else { ui.controller.interrupt() }
        XCTAssertTrue(ui.controller.testShieldVisible)
        XCTAssertFalse(disabled)
      }
      wait(for: [done], timeout: 8)
      onMain { ui.window.isHidden = true }
    }
  }

  func testInFlightSetupInterruptionDoesNotClaimThatAnAppDraftWasDiscarded() throws {
    let shown = expectation(description: "restore shown"), done = expectation(description: "commit interruption drained")
    let committer = ManualRecoveryCommitter()
    var ui: NativeRecoveryTestUI!
    try onMain {
      ui = try NativeRecoveryTestUI(IOSRecoveryViewController(testMode: .restore,
        committer: committer, capture: { .safe }) { result in
          self.assertFailure(result, .inactive)
          done.fulfill()
        }, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      try ui.restoreAndConfirm()
      ui.controller.interrupt()
      XCTAssertTrue(ui.controller.testShieldVisible)
      XCTAssertEqual(committer.cancels, 1)
      committer.cleanup?(.success(()))
    }
    wait(for: [done], timeout: 8)
    onMain { ui.window.isHidden = true }
  }
}


extension RecoveryTests {
  func testCompletedRestoreKeepsProgressAndReleasesWakeOnInterruption() throws {
    let shown = expectation(description: "restore shown")
    let done = expectation(description: "background interruption drained")
    let committer = ManualRecoveryCommitter()
    var disabled = false
    var ui: NativeRecoveryTestUI!
    try onMain {
      let idle = IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 })
      ui = try NativeRecoveryTestUI(IOSRecoveryViewController(
        testMode: .restore, committer: committer, capture: { .safe }, idle: idle
      ) { result in
        self.assertFailure(result, .recoveryInterrupted)
        XCTAssertFalse(disabled, "Terminal recovery delivery must release the wake lease")
        done.fulfill()
      }, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    let entrySettled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      self.onMain {
        ui.controller.view.subviews.filter { !$0.isHidden }.allSatisfy {
          $0.transform.isIdentity && $0.alpha >= 0.99
        }
      }
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [entrySettled], timeout: 2), .completed)
    try onMain {
      func progress() throws -> IOSNativeSetupProgress {
        try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
          .compactMap { $0 as? IOSNativeSetupProgress }.first)
      }
      func header() throws -> (intro: IOSSeedPhraseIntro, subtitle: UILabel) {
        ui.controller.view.layoutIfNeeded()
        let intro = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
          .compactMap { $0 as? IOSSeedPhraseIntro }.first)
        return (intro, try XCTUnwrap(intro.arrangedSubviews.last as? UILabel))
      }
      func position(_ label: UIView) -> [CGFloat] {
        let frame = label.convert(label.bounds, to: ui.controller.view)
        return [frame.minX, frame.minY, frame.width]
      }
      XCTAssertEqual(try progress().accessibilityLabel, "Step 3 of 3: Back up")
      XCTAssertEqual(try progress().fraction, 0.08, accuracy: 0.001)
      let entry = try header()
      let entryTitlePosition = position(entry.intro.titleLabel)
      let entrySubtitlePosition = position(entry.subtitle)
      for _ in 0..<23 { try ui.enter("abandon") }
      try ui.enter("art")
      XCTAssertTrue(disabled, "Completed entry retains the same secret wake lease")
      XCTAssertEqual(try progress().accessibilityLabel, "Step 3 of 3: Back up")
      XCTAssertEqual(try progress().fraction, 1, accuracy: 0.001)
      let views = NativeRecoveryTestUI.descendants(ui.controller.view)
      let review = try header()
      let heading = review.intro.titleLabel
      XCTAssertEqual(heading.text, "Enter your secret passphrase")
      XCTAssertTrue(heading.accessibilityTraits.contains(.header))
      XCTAssertEqual(heading.accessibilityIdentifier, IOSNativeAccessibilityID.recoveryScreen)
      XCTAssertEqual(position(heading), entryTitlePosition)
      XCTAssertEqual(position(review.subtitle), entrySubtitlePosition)
      XCTAssertEqual(review.subtitle.textAlignment, .center)
      XCTAssertEqual(review.subtitle.font, entry.subtitle.font)
      XCTAssertEqual(review.subtitle.textColor, entry.subtitle.textColor)
      XCTAssertTrue(views.contains { ($0 as? UILabel)?.text == "All 24 words entered." })
      XCTAssertFalse(views.contains { $0 is UITextField })
      XCTAssertNil(committer.token, "Completing entry precedes custody submission")
      ui.controller.interrupt()
      XCTAssertFalse(disabled, "Interrupting completed entry must release the wake lease")
    }
    wait(for: [done], timeout: 8)
    onMain { ui.window.isHidden = true }
  }

  func testPasscodeBackShowsCompletedEntryAndResumesSameDeadline() throws {
    let shown = expectation(description: "restore shown")
    let done = expectation(description: "explicit close drained")
    let committer = ManualRecoveryCommitter()
    var disabled = false
    var ui: NativeRecoveryTestUI!
    try onMain {
      let idle = IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 })
      ui = try NativeRecoveryTestUI(IOSRecoveryViewController(
        testMode: .restore, committer: committer, capture: { .safe }, idle: idle
      ) { result in
        self.assertFailure(result, .cancelled)
        done.fulfill()
      }, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      try ui.restoreAndConfirm()
      let exactDeadline = try XCTUnwrap(committer.deadline)
      XCTAssertFalse(disabled, "Passcode entry is not a secret-word presentation")
      committer.passcodeBackHandler?()
      XCTAssertTrue(disabled, "Back to the exact words must reacquire the secret wake lease")
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? UIScrollView }.allSatisfy(\.isScrollEnabled))
      XCTAssertFalse(ui.controller.testShieldVisible)
      let cells = NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? IOSSecretWordCell }
      XCTAssertEqual(cells.map(\.accessibilityLabel), ["Word 24"])
      XCTAssertEqual(cells.first?.accessibilityValue, "art")
      try ui.click(IOSNativeCopy.recoveryContinue)
      XCTAssertEqual(committer.passcodeResumeCount, 1)
      XCTAssertEqual(committer.deadline, exactDeadline,
        "Back and resume must not extend the admitted recovery deadline")
      XCTAssertFalse(disabled)
      ui.controller.close()
      XCTAssertEqual(committer.cancels, 1)
      committer.cleanup?(.success(()))
    }
    wait(for: [done], timeout: 8)
    onMain { ui.window.isHidden = true }
  }

  func testPasscodeBackScreenshotConcealsWordsReleasesWakeAndCleansDraft() throws {
    let shown = expectation(description: "restore shown")
    let done = expectation(description: "screenshot cleanup drained")
    let committer = ManualRecoveryCommitter()
    var disabled = false
    var ui: NativeRecoveryTestUI!
    try onMain {
      let idle = IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 })
      ui = try NativeRecoveryTestUI(IOSRecoveryViewController(
        testMode: .restore, committer: committer, capture: { .safe }, idle: idle
      ) { result in
        self.assertFailure(result, .recoveryScreenshotExposure)
        done.fulfill()
      }, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      try ui.restoreAndConfirm()
      committer.passcodeBackHandler?()
      XCTAssertTrue(disabled)
      ui.controller.testScreenshotTaken()
      XCTAssertTrue(ui.controller.testShieldVisible)
      XCTAssertFalse(disabled)
      XCTAssertEqual(committer.cancels, 1)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view)
        .allSatisfy { $0.accessibilityValue == nil })
      committer.cleanup?(.success(()))
    }
    wait(for: [done], timeout: 8)
    onMain { ui.window.isHidden = true }
  }

  func testPasscodeBackActualBackgroundConcealsWordsAndInterruptsKnownDraft() throws {
    let shown = expectation(description: "restore shown")
    let done = expectation(description: "background cleanup drained")
    let committer = ManualRecoveryCommitter()
    var disabled = false
    var ui: NativeRecoveryTestUI!
    try onMain {
      let idle = IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 })
      ui = try NativeRecoveryTestUI(IOSRecoveryViewController(
        testMode: .restore, committer: committer, capture: { .safe }, idle: idle
      ) { result in
        self.assertFailure(result, .recoveryInterrupted)
        done.fulfill()
      }, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      try ui.restoreAndConfirm()
      committer.passcodeBackHandler?()
      XCTAssertTrue(disabled)
      NotificationCenter.default.post(
        name: UIApplication.didEnterBackgroundNotification, object: nil)
      XCTAssertTrue(ui.controller.testShieldVisible)
      XCTAssertFalse(disabled)
      XCTAssertEqual(committer.cancels, 1)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view)
        .allSatisfy { $0.accessibilityValue == nil })
      committer.cleanup?(.success(()))
    }
    wait(for: [done], timeout: 8)
    onMain { ui.window.isHidden = true }
  }


  func testEmptyRestoreScreenshotIsNotReportedAsExposureOrExplicitCancellation() throws {
    let shown = expectation(description: "empty restore shown"), done = expectation(description: "explicit close")
    var ui: NativeRecoveryTestUI!
    try onMain {
      ui = try NativeRecoveryTestUI(IOSRecoveryViewController(testMode: .restore,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { result in
          self.assertFailure(result, .cancelled); done.fulfill()
        }, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      ui.controller.testScreenshotTaken()
      XCTAssertFalse(ui.controller.testShieldVisible)
      XCTAssertTrue(ui.controller.testRecoveryInputIsFirstResponder)
      try ui.typeAndSubmit("abandon")
      ui.controller.close()
    }
    wait(for: [done], timeout: 8)
    onMain { ui.window.isHidden = true }
  }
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
