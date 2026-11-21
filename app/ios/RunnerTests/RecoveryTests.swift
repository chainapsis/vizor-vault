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
  static let remainingBoardProfiles = [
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
      XCTAssertEqual(title.font.fontName, "YoungSerif-Regular")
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
      "native_body_role": "15/22", "public_text_metrics": publicTextMetrics(controller),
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
          "native_body_role": "15/22", "public_text_metrics": publicTextMetrics(controller),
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
          "native_body_role": "15/22", "public_text_metrics": publicTextMetrics(controller),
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
    func matchingButton() -> UIButton? {
      Self.descendants(controller.view).compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == label || $0.currentTitle == label }
    }
    if label == IOSNativeCopy.wroteAllRecoveryWords, matchingButton() == nil,
       let next = Self.descendants(controller.view).compactMap({ $0 as? UIButton })
         .first(where: { $0.configuration?.title == IOSNativeCopy.nextSeedPhrasePage }) {
      XCTAssertTrue(next.isEnabled)
      next.sendActions(for: .touchUpInside)
    }
    let button = try XCTUnwrap(matchingButton())
    XCTAssertTrue(button.isEnabled)
    button.sendActions(for: .touchUpInside)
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
    try click("Restore wallet")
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
  var accept = true
  var token: VaultNativeToken?
  var submitted: ((Result<Void, IOSVaultFailure>) -> Void)?
  var cleanup: ((Result<Void, IOSVaultFailure>) -> Void)?
  var cancels = 0
  var restored = false
  var restoredWalletStarts: [IOSWalletStartChoice] = []
  var deadline: TimeInterval?
  var passcodeBackHandler: (() -> Void)?
  var passcodeResumeCount = 0
  func protectRecovery(token: VaultNativeToken, answers: UnsafeRawBufferPointer, deadline: TimeInterval,
                       completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) -> Bool {
    if !accept { completion(.failure(.busy)); return false }
    XCTAssertEqual(answers.count, 6)
    self.token = token
    self.deadline = deadline
    submitted = completion
    return true
  }
  func completeRestoredDraft(token: VaultNativeToken, walletStart: IOSWalletStartChoice,
                             deadline: TimeInterval,
                             completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) -> Bool {
    if !accept { completion(.failure(.busy)); return false }
    restored = true
    restoredWalletStarts.append(walletStart)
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
  func resumeRestoredPasscodeEntry(walletStart: IOSWalletStartChoice) -> Bool {
    guard submitted != nil, restored else { return false }
    restoredWalletStarts.append(walletStart)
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
  var exhaustedRetirements = 0
  var confirmationResults: [VaultBackupCheckResult] = []
  func dictionary() -> VaultNativeFinishResult { direct.dictionary() }
  func create() -> VaultNativeLeaseResult { creates += 1; return direct.create() }
  func createDice() -> VaultNativeLeaseResult { direct.createDice() }
  func diceBaseWords(_ token: VaultNativeToken) -> VaultNativeFinishResult { publicWords(direct.diceBaseWords(token)) }
  func diceAppend(_ token: VaultNativeToken, face: UInt32) -> VaultDiceMutationResult {
    direct.diceAppend(token, face: face)
  }
  func diceUndo(_ token: VaultNativeToken) -> VaultDiceMutationResult { direct.diceUndo(token) }
  func diceFinish(_ token: VaultNativeToken) -> UInt32 { direct.diceFinish(token) }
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
  private var publicRetry = 0
  func challenge(_ token: VaultNativeToken) -> VaultNativeFinishResult {
    let result = direct.challenge(token)
    if publicDisplay, result.status == 0, result.response.len == 3, let data = result.response.data {
      let positions: [[UInt8]] = [[4, 15, 5], [12, 17, 14], [1, 6, 23]]
      positions[min(publicRetry, 2)].withUnsafeBufferPointer { bytes in
        data.update(from: bytes.baseAddress!, count: bytes.count)
      }
    }
    return result
  }
  func checkConfirmation(_ token: VaultNativeToken, answers: UnsafeRawBufferPointer) -> VaultBackupCheckResult {
    confirmationChecks += 1
    defer { beforeConfirmationReturn?() }
    XCTAssertEqual(answers.count, 6)
    if !confirmationResults.isEmpty {
      let result = confirmationResults.removeFirst()
      if result.status == 24 { publicRetry += 1 }
      if result.status == 25 {
        // This UI-only adapter retires its synthetic owner as the real Rust
        // exhausted result does. It never supplies a production Save proof.
        XCTAssertEqual(direct.abort(token), 0)
        exhaustedRetirements += 1
      }
      return result
    }
    if publicDisplay { return VaultBackupCheckResult(status: 0, attempts_remaining: 2) }
    return direct.checkConfirmation(token, answers: answers)
  }
  func abort(_ token: VaultNativeToken) -> UInt32 { aborts += 1; return abortStatus ?? direct.abort(token) }
  func reset() -> Bool { resets += 1; return resetSucceeds && direct.reset() }
}

final class RecoveryTests: XCTestCase {
  func testKeepCurrentWordAcceptsItsInScreenControl() throws {
    try exerciseKeepCurrentOwnership(.installed)
  }

  func testKeepCurrentWordRejectsDetachedAndForeignControls() throws {
    try exerciseKeepCurrentOwnership(.detached)
    try exerciseKeepCurrentOwnership(.foreignView)
  }

  func testKeepCurrentWordRejectsRetiredControlsAndActionsAfterClose() throws {
    try exerciseKeepCurrentOwnership(.retired)
    try exerciseKeepCurrentOwnership(.closed)
  }

  private enum KeepCurrentPlacement {
    case installed, detached, foreignView, retired, closed
  }

  private func exerciseKeepCurrentOwnership(_ placement: KeepCurrentPlacement) throws {
    let shown = expectation(description: "public restore shown"), done = expectation(description: "restore closed")
    var ui: NativeRecoveryTestUI!
    var completions = 0
    try onMain {
      ui = try NativeRecoveryTestUI(IOSRecoveryViewController(testMode: .restore,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in
          completions += 1; done.fulfill()
        }, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      for index in 0..<24 { try ui.typeAndSubmit(index == 23 ? "art" : "abandon") }
      try ui.activate("Word 2")
      let input = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? UITextField }.first)
      XCTAssertNil(input.inputAccessoryView)
      let keep = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? UIButton }
        .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryKeepCurrent })
      XCTAssertTrue(keep.isDescendant(of: ui.controller.view))
      let foreignView = UIView()
      switch placement {
      case .installed: break
      case .detached: keep.removeFromSuperview()
      case .foreignView: foreignView.addSubview(keep)
      case .retired:
        try ui.typeAndSubmit("abandon")
        try ui.activate("Word 3")
      case .closed: ui.controller.close()
      }
      keep.sendActions(for: .touchUpInside)
      let editing = NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? UITextField }.first
      switch placement {
      case .installed:
        XCTAssertNil(editing, "The in-screen action must return to the 24-word review")
        let words = NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? IOSSecretWordCell }
        XCTAssertEqual(words.map { $0.accessibilityValue }, Array(repeating: "abandon", count: 23) + ["art"])
        XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view).contains {
          $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryRestore
        })
      case .closed: XCTAssertTrue(ui.controller.testShieldVisible)
      default:
        XCTAssertNotNil(editing, "A detached, foreign or retired control must not end editing")
      }
      ui.hide()
    }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(completions, 1)
  }

  private func fillPublicConfirmation(_ session: IOSRecoverySession, wrong: Int = 0) throws {
    for slot in 0..<3 {
      let position = try XCTUnwrap(session.confirmationRequestedPosition(at: slot))
      let word = slot < wrong ? "ability" : (position == 23 ? "art" : "abandon")
      try session.replacePrefix(word)
      try session.select(try XCTUnwrap(session.dictionary.firstIndex(of: word)))
    }
  }

  private func fillPublicConfirmation(_ ui: NativeRecoveryTestUI) throws {
    for _ in 0..<3 {
      let prompt = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { ($0 as? UITextField)?.accessibilityLabel }.first { $0.hasPrefix("Enter word ") })
      try ui.typeAndSubmit(prompt == "Enter word 24" ? "art" : "abandon")
    }
  }

  func testBackupCheckResultHasThePublishedAllocationFreeLayout() {
    XCTAssertEqual(MemoryLayout<VaultBackupCheckResult>.size, 8)
    XCTAssertEqual(MemoryLayout<VaultBackupCheckResult>.alignment, 4)
  }

  func testBackupMismatchRetainsDraftAndOnlyNativeMatchEnablesOneSave() throws {
    let native = RecoveryFaultNative(); native.publicDisplay = true
    native.confirmationResults = [
      VaultBackupCheckResult(status: 24, attempts_remaining: 2),
      VaultBackupCheckResult(status: 24, attempts_remaining: 1),
      VaultBackupCheckResult(status: 0, attempts_remaining: 0),
    ]
    let session = try IOSRecoverySession(mode: .create, native: native)
    defer { _ = session.close() }
    try session.beginConfirmation()
    let positions = try (0..<3).map { try XCTUnwrap(session.confirmationRequestedPosition(at: $0)) }
    try fillPublicConfirmation(session, wrong: 1)
    XCTAssertThrowsError(try session.commit(confirmed: { _, _ in XCTFail("Unchecked Save"); return true }, restored: { _, _ in XCTFail(); return true })) {
      XCTAssertEqual($0 as? IOSVaultFailure, .bindingMismatch)
    }
    XCTAssertEqual(try session.checkConfirmation(), .mismatch)
    XCTAssertEqual(session.phase, .confirming)
    XCTAssertEqual(session.answerCount, 0)
    XCTAssertEqual(session.prefixLength, 0)
    XCTAssertEqual(native.aborts, 0)
    let retryPositions = try (0..<3).map { try XCTUnwrap(session.confirmationRequestedPosition(at: $0)) }
    XCTAssertTrue(Set(retryPositions).isDisjoint(with: positions))
    try session.showWordsAgain()
    try session.beginConfirmation()
    XCTAssertEqual(try (0..<3).map { try session.confirmationRequestedPosition(at: $0) }, retryPositions.map(Optional.some))
    try fillPublicConfirmation(session, wrong: 3)
    XCTAssertEqual(try session.checkConfirmation(), .mismatch)
    XCTAssertEqual(session.answerCount, 0)
    XCTAssertEqual(native.creates, 1, "Retry must keep the same Rust draft")
    try fillPublicConfirmation(session)
    XCTAssertEqual(try session.checkConfirmation(), .matched)
    XCTAssertEqual(session.phase, .backupConfirmed)
    var saves = 0
    XCTAssertTrue(try session.commit(confirmed: { token, answers in
      saves += 1; XCTAssertEqual(answers.count, 6)
      // The UI-only verifier above is a stub; simulate exact consumption here.
      XCTAssertEqual(vault_custody_abort(token), 0)
      return true
    }, restored: { _, _ in XCTFail(); return false }))
    XCTAssertThrowsError(try session.commit(confirmed: { _, _ in saves += 1; return true }, restored: { _, _ in XCTFail(); return true }))
    XCTAssertEqual(saves, 1)
    XCTAssertEqual(session.answerCount, 0)
  }

  func testMatchedThirdAttemptReentryClearsAnswersAndRequiresAnotherNativeResult() throws {
    let native = RecoveryFaultNative(); native.publicDisplay = true
    native.confirmationResults = [
      VaultBackupCheckResult(status: 24, attempts_remaining: 2),
      VaultBackupCheckResult(status: 24, attempts_remaining: 1),
      VaultBackupCheckResult(status: 0, attempts_remaining: 0),
      VaultBackupCheckResult(status: 0, attempts_remaining: 0),
    ]
    let session = try IOSRecoverySession(mode: .create, native: native)
    defer { _ = session.close() }
    try session.beginConfirmation()
    for _ in 0..<2 { try fillPublicConfirmation(session, wrong: 1); XCTAssertEqual(try session.checkConfirmation(), .mismatch) }
    try fillPublicConfirmation(session)
    XCTAssertEqual(try session.checkConfirmation(), .matched)
    try session.showWordsAgain()
    XCTAssertEqual(session.answerCount, 0)
    try session.beginConfirmation()
    XCTAssertEqual(session.phase, .confirming)
    XCTAssertThrowsError(try session.commit(confirmed: { _, _ in XCTFail(); return true }, restored: { _, _ in XCTFail(); return true }))
    try fillPublicConfirmation(session)
    XCTAssertEqual(try session.checkConfirmation(), .matched)
    XCTAssertEqual(native.confirmationChecks, 4)
    XCTAssertEqual(native.creates, 1)
  }

  func testExhaustedConfirmationDetachesOldTokenBeforeCloseAndReplacement() throws {
    let native = RecoveryFaultNative(); native.publicDisplay = true
    native.confirmationResults = [
      VaultBackupCheckResult(status: 24, attempts_remaining: 2),
      VaultBackupCheckResult(status: 24, attempts_remaining: 1),
      VaultBackupCheckResult(status: 25, attempts_remaining: 0),
    ]
    let session = try IOSRecoverySession(mode: .create, native: native)
    try session.beginConfirmation()
    for _ in 0..<2 { try fillPublicConfirmation(session, wrong: 3); XCTAssertEqual(try session.checkConfirmation(), .mismatch) }
    try fillPublicConfirmation(session, wrong: 3)
    XCTAssertEqual(try session.checkConfirmation(), .exhausted)
    XCTAssertEqual(session.phase, .confirmationExhausted)
    XCTAssertEqual(session.answerCount, 0)
    XCTAssertEqual(native.exhaustedRetirements, 1)
    XCTAssertThrowsError(try session.checkConfirmation()) { XCTAssertEqual($0 as? IOSVaultFailure, .backupExhausted) }
    XCTAssertThrowsError(try session.commit(confirmed: { _, _ in XCTFail(); return true }, restored: { _, _ in XCTFail(); return true })) {
      XCTAssertEqual($0 as? IOSVaultFailure, .backupExhausted)
    }
    let replacement = vault_custody_create()
    XCTAssertEqual(replacement.status, 0)
    defer { XCTAssertEqual(vault_custody_abort(replacement.lease), 0) }
    XCTAssertNoThrow(try session.close().get())
    XCTAssertNoThrow(try session.close().get())
    XCTAssertEqual(native.aborts, 0)
    XCTAssertEqual(native.resets, 0)
    let words = vault_custody_words(replacement.lease)
    defer { vault_mobile_free(words.response) }
    XCTAssertEqual(words.status, 0, "Old exhaustion cleanup must not reset a replacement")
  }

  func testStaleBackupCheckDetachesTokenBeforeFailureCleanup() throws {
    let native = RecoveryFaultNative(); native.publicDisplay = true
    native.confirmationResults = [VaultBackupCheckResult(status: 6, attempts_remaining: 0)]
    let session = try IOSRecoverySession(mode: .create, native: native)
    try session.beginConfirmation()
    try fillPublicConfirmation(session)
    // Replace the old synthetic owner before its stale status reaches Swift.
    XCTAssertTrue(IOSNativeOwner.reset())
    let replacement = vault_custody_create()
    XCTAssertEqual(replacement.status, 0)
    defer { XCTAssertEqual(vault_custody_abort(replacement.lease), 0) }
    XCTAssertThrowsError(try session.checkConfirmation()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .bindingMismatch)
    }
    XCTAssertEqual(session.answerCount, 0)
    XCTAssertNoThrow(try session.close().get())
    XCTAssertEqual(native.aborts, 0)
    XCTAssertEqual(native.resets, 0)
    let words = vault_custody_words(replacement.lease)
    defer { vault_mobile_free(words.response) }
    XCTAssertEqual(words.status, 0)
  }

  func testLateMatchedResultCannotReviveClosedEditorOrResetReplacement() throws {
    let native = RecoveryFaultNative(); native.publicDisplay = true
    let session = try IOSRecoverySession(mode: .create, native: native)
    try session.beginConfirmation()
    try fillPublicConfirmation(session)
    var replacement: VaultNativeLeaseResult?
    native.beforeConfirmationReturn = {
      switch session.close() {
      case .success: break
      case .failure: XCTFail("Closing the old editor must release its exact draft")
      }
      replacement = vault_custody_create()
      XCTAssertEqual(replacement?.status, 0)
    }
    XCTAssertThrowsError(try session.checkConfirmation()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
    }
    XCTAssertEqual(session.phase, .closed)
    XCTAssertEqual(session.answerCount, 0)
    XCTAssertEqual(native.resets, 0)
    let fresh = try XCTUnwrap(replacement)
    defer { XCTAssertEqual(vault_custody_abort(fresh.lease), 0) }
    let words = vault_custody_words(fresh.lease)
    defer { vault_mobile_free(words.response) }
    XCTAssertEqual(words.status, 0)
  }

  func testBackupFailureUIRetriesAndOffersFreshCreationWithoutFalseSuccess() throws {
    let shown = expectation(description: "backup retry shown")
    let done = expectation(description: "backup retry closed")
    let native = RecoveryFaultNative(); native.publicDisplay = true
    native.confirmationResults = [
      VaultBackupCheckResult(status: 24, attempts_remaining: 2),
      VaultBackupCheckResult(status: 24, attempts_remaining: 1),
      VaultBackupCheckResult(status: 25, attempts_remaining: 0),
    ]
    let committer = ManualRecoveryCommitter()
    var ui: NativeRecoveryTestUI!
    try onMain {
      ui = try NativeRecoveryTestUI(IOSRecoveryViewController(testMode: .create, native: native,
        committer: committer, capture: { .safe }) { _ in done.fulfill() }, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      try ui.click(IOSNativeCopy.wroteAllRecoveryWords)
      for attempt in 1...3 {
        try fillPublicConfirmation(ui)
        let confirm = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? UIButton }
          .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryConfirm })
        try ui.click(IOSNativeCopy.confirmBackupAction)
        confirm.sendActions(for: .touchUpInside)
        XCTAssertEqual(native.confirmationChecks, attempt, "Retired controls cannot consume another attempt")
        let views = NativeRecoveryTestUI.descendants(ui.controller.view)
        let labels = views.compactMap { ($0 as? UILabel)?.text }
        XCTAssertFalse(labels.contains(IOSNativeCopy.backupConfirmed))
        XCTAssertFalse(views.compactMap { $0 as? UIButton }.contains { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoverySave })
        if attempt < 3 {
          XCTAssertTrue(labels.contains(IOSNativeCopy.confirmationMismatch))
          XCTAssertTrue(ui.controller.testRecoveryInputIsFirstResponder)
          XCTAssertEqual(views.compactMap { $0 as? IOSSecretWordCell }.compactMap(\.accessibilityValue).count, 0)
        } else {
          XCTAssertTrue(labels.contains(IOSNativeCopy.confirmationExhausted))
          XCTAssertFalse(ui.controller.testRecoveryInputIsFirstResponder)
        }
      }
      XCTAssertNil(committer.token)
      XCTAssertEqual(native.aborts, 0)
      try ui.click(IOSNativeCopy.createNewWallet)
      XCTAssertEqual(native.creates, 2)
      XCTAssertEqual(native.resets, 0)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { ($0 as? UILabel)?.text }.contains(IOSNativeCopy.writeDownRecoveryWords))
      ui.hide()
    }
    wait(for: [done], timeout: 8)
  }

  func testSetupCloseReportsExhaustionOnlyAfterThreeFailedBackupChecks() throws {
    for exhausted in [false, true] {
      for closeWithButton in [false, true] {
        let shown = expectation(description: "setup close state shown")
        let done = expectation(description: "setup close result after dismissal")
        let dismissed = closeWithButton ? nil : expectation(description: "UIKit dismissal completed")
        let native = RecoveryFaultNative(); native.publicDisplay = true
        native.confirmationResults = [
          VaultBackupCheckResult(status: 24, attempts_remaining: 2),
          VaultBackupCheckResult(status: 24, attempts_remaining: 1),
          VaultBackupCheckResult(status: 25, attempts_remaining: 0),
        ]
        let committer = ManualRecoveryCommitter()
        var completions = 0
        var ui: NativeRecoveryTestUI!
        try onMain {
          ui = try NativeRecoveryTestUI(IOSRecoveryViewController(testMode: .create, native: native,
            committer: committer, capture: { .safe }) { result in
            completions += 1
            self.assertFailure(result, exhausted ? .backupExhausted : .cancelled)
            done.fulfill()
          }, shown: { shown.fulfill() })
        }
        wait(for: [shown], timeout: 8)
        let assertConcealed = {
          let state = "exhausted=\(exhausted), closeWithButton=\(closeWithButton)"
          XCTAssertTrue(ui.controller.testShieldVisible, state)
          XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view)
            .compactMap { $0 as? IOSSecretWordCell }.allSatisfy { $0.accessibilityValue == nil }, state)
        }
        try onMain {
          if exhausted {
            try ui.click(IOSNativeCopy.wroteAllRecoveryWords)
            for _ in 0..<3 {
              try fillPublicConfirmation(ui)
              try ui.click(IOSNativeCopy.confirmBackupAction)
            }
            XCTAssertNotNil(NativeRecoveryTestUI.descendants(ui.controller.view).first {
              $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryConfirmationExhausted
            })
            XCTAssertEqual(native.exhaustedRetirements, 1)
          }
          if closeWithButton {
            let close = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
              .compactMap { $0 as? UIButton }.first {
                $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryCancel
              })
            close.sendActions(for: .touchUpInside)
            assertConcealed()
          } else {
            ui.presenter.dismiss(animated: false) {
              assertConcealed()
              dismissed?.fulfill()
            }
          }
          XCTAssertNil(committer.token)
        }
        wait(for: [done] + (dismissed.map { [$0] } ?? []), timeout: 8)
        onMain {
          ui.controller.close()
          XCTAssertEqual(completions, 1)
          XCTAssertEqual(native.confirmationChecks, exhausted ? 3 : 0)
          XCTAssertEqual(native.resets, 0)
          if exhausted { XCTAssertEqual(native.aborts, 0) }
          XCTAssertNil(committer.token)
          ui.hide()
        }
      }
    }
  }

  func testBackupConfirmationFailureCatalog() throws {
    #if VAULT_NATIVE_POLISH_CAPTURE
    XCTAssertEqual(NativePolishCapture.n1Profiles.count, 4, "2088 needs both 390 and compact profiles")
    for profile in NativePolishCapture.n1Profiles {
      let shown = expectation(description: "public failure capture shown")
      let done = expectation(description: "public failure capture closed")
      let native = RecoveryFaultNative(); native.publicDisplay = true
      native.confirmationResults = [
        VaultBackupCheckResult(status: 24, attempts_remaining: 2),
        VaultBackupCheckResult(status: 24, attempts_remaining: 1),
        VaultBackupCheckResult(status: 25, attempts_remaining: 0),
      ]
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
        try ui.click(IOSNativeCopy.wroteAllRecoveryWords)
        try fillPublicConfirmation(ui)
        try ui.click(IOSNativeCopy.confirmBackupAction)
      }
      try NativePolishCapture.captureState("backup-confirmation-mismatch", profile: profile, controller: ui.controller, test: self)
      try onMain {
        for _ in 0..<2 { try fillPublicConfirmation(ui); try ui.click(IOSNativeCopy.confirmBackupAction) }
        XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { ($0 as? UILabel)?.text }.contains(IOSNativeCopy.confirmationExhausted))
      }
      try NativePolishCapture.captureState("backup-confirmation-exhausted", profile: profile, controller: ui.controller, test: self)
      onMain { ui.hide() }
      wait(for: [done], timeout: 8)
    }
    #else
    throw XCTSkip("Excluded public native capture harness is not enabled")
    #endif
  }

  func testConfirmationDisplayReadsOnlyRequestedPositionsAndActualEnteredIndices() throws {
    let native = RecoveryFaultNative(); native.publicDisplay = true
    let session = try IOSRecoverySession(mode: .create, native: native)
    defer { _ = session.close() }
    XCTAssertNil(try session.confirmationRequestedPosition(at: 0))
    try session.beginConfirmation()
    for slot in 0..<3 {
      let position = try XCTUnwrap(session.confirmationRequestedPosition(at: slot))
      XCTAssertTrue((0..<24).contains(position))
      XCTAssertNil(try session.confirmationEnteredIndex(at: slot), "An unentered slot cannot reveal an expected word")
    }
    XCTAssertNil(try session.confirmationRequestedPosition(at: -1))
    XCTAssertNil(try session.confirmationEnteredIndex(at: 3))
    try session.replacePrefix("abandon")
    try session.select(0)
    XCTAssertEqual(try session.confirmationEnteredIndex(at: 0), 0)
    XCTAssertNil(try session.confirmationEnteredIndex(at: 1))
    XCTAssertEqual(session.answerCount, 1)
    try session.showWordsAgain()
    XCTAssertNil(try session.confirmationEnteredIndex(at: 0))
    _ = session.close()
    XCTAssertThrowsError(try session.confirmationRequestedPosition(at: 0))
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

  func testCreationKeepsExplicitConfirmAfterThirdEntry() throws {
    let shown = expectation(description: "public confirmation shown")
    let done = expectation(description: "public confirmation closed")
    let native = RecoveryFaultNative(); native.publicDisplay = true
    let committer = ManualRecoveryCommitter()
    var ui: NativeRecoveryTestUI!
    try onMain {
      ui = try NativeRecoveryTestUI(IOSRecoveryViewController(testMode: .create, native: native,
        committer: committer, capture: { .safe }) { _ in done.fulfill() }, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      try ui.click(IOSNativeCopy.wroteAllRecoveryWords)
      var confirm = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? UIButton }
        .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryConfirm })
      XCTAssertFalse(confirm.isEnabled); XCTAssertTrue(confirm.isDescendant(of: ui.controller.view))
      for _ in 0..<3 {
        let prompt = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
          .compactMap { ($0 as? UITextField)?.accessibilityLabel }.first { $0.hasPrefix("Enter word ") })
        try ui.typeAndSubmit(prompt == "Enter word 24" ? "art" : "abandon")
      }
      ui.controller.view.setNeedsLayout(); ui.controller.view.layoutIfNeeded()
      confirm = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? UIButton }
        .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryConfirm })
      XCTAssertTrue(confirm.isEnabled); XCTAssertTrue(confirm.isDescendant(of: ui.controller.view))
      XCTAssertFalse(ui.controller.testRecoveryInputIsFirstResponder)
      let chips = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? IOSRecoveryPositionChips }.first)
      XCTAssertTrue(chips.accessibilityElementsHidden)
      XCTAssertEqual(chips.arrangedSubviews.compactMap { ($0 as? UILabel)?.text }, ["05", "16", "06"])
      XCTAssertFalse(NativeRecoveryTestUI.descendants(ui.controller.view).contains { $0 is IOSSecretWordCell })
      XCTAssertFalse(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { ($0 as? UILabel)?.text }.contains("Backup confirmed"))
      XCTAssertNil(committer.token)
      XCTAssertEqual(confirm.configuration?.title, IOSNativeCopy.confirmBackupAction)
      try ui.click("Confirm backup")
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { ($0 as? UILabel)?.text }.contains("Backup confirmed"))
      XCTAssertEqual(native.confirmationChecks, 1, "Only the native check may enable success")
      XCTAssertNil(committer.token, "The check does not start protected Save")
      try ui.click("Show words again")
      try ui.click(IOSNativeCopy.wroteAllRecoveryWords)
      confirm = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? UIButton }
        .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryConfirm })
      XCTAssertFalse(confirm.isEnabled, "A fresh confirmation cannot inherit the prior explicit acceptance")
      ui.hide()
    }
    wait(for: [done], timeout: 8)
  }

  func testNextWordButtonUsesExactOrUniquePrefixAndBackKeepsTheChallenge() throws {
    let native = RecoveryFaultNative()
    native.publicDisplay = true
    let shown = expectation(description: "public backup presented")
    let done = expectation(description: "public backup closed")
    var ui: NativeRecoveryTestUI!
    try onMain {
      ui = try NativeRecoveryTestUI(IOSRecoveryViewController(testMode: .create, native: native,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() },
        shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      try ui.click(IOSNativeCopy.wroteAllRecoveryWords)
      func descendants() -> [UIView] { NativeRecoveryTestUI.descendants(ui.controller.view) }
      let input = try XCTUnwrap(descendants().compactMap { $0 as? UITextField }.first)
      let next = try XCTUnwrap(descendants().compactMap { $0 as? UIButton }
        .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryConfirm })
      XCTAssertNil(input.inputAccessoryView)
      for prefix in ["", "zzyz", "a"] {
        input.text = prefix; input.sendActions(for: .editingChanged)
        XCTAssertFalse(next.isEnabled)
        XCTAssertEqual(input.accessibilityLabel, IOSNativeCopy.enterWord(5))
      }
      input.text = "aban"; input.sendActions(for: .editingChanged)
      XCTAssertTrue(next.isEnabled)
      try ui.click(IOSNativeCopy.nextWord(16))
      XCTAssertEqual(input.accessibilityLabel, IOSNativeCopy.enterWord(16))
      let back = try XCTUnwrap(descendants().compactMap { $0 as? UIButton }
        .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryShowWords })
      XCTAssertEqual(back.accessibilityLabel, IOSNativeCopy.showWordsAgain)
      back.sendActions(for: .touchUpInside)
      XCTAssertEqual(descendants().compactMap { $0 as? IOSSecretWordCell }.count, 12)
      try ui.click(IOSNativeCopy.wroteAllRecoveryWords)
      let fresh = try XCTUnwrap(descendants().compactMap { $0 as? UITextField }.first)
      XCTAssertEqual(fresh.accessibilityLabel, IOSNativeCopy.enterWord(5))
      try ui.typeAndSubmit("abandon")
      XCTAssertEqual(fresh.accessibilityLabel, IOSNativeCopy.enterWord(16))
      fresh.text = "aban"; fresh.sendActions(for: .editingChanged)
      XCTAssertFalse(fresh.delegate?.textField?(fresh, shouldChangeCharactersIn: NSRange(location: 4, length: 0),
        replacementString: " ") ?? true)
      XCTAssertEqual(fresh.accessibilityLabel, IOSNativeCopy.enterWord(6))
      XCTAssertEqual(native.confirmationChecks, 0)
      fresh.text = "abandon"; fresh.sendActions(for: .editingChanged)
      try ui.click(IOSNativeCopy.confirmBackupAction)
      XCTAssertEqual(native.confirmationChecks, 1)
      ui.hide()
    }
    wait(for: [done], timeout: 8)
  }

  func testNativeVaultIconsLoadApprovedTemplateAssets() {
    XCTAssertEqual(IOSVaultIcon.allCases.map(\.rawValue),
      ["back", "check", "close", "info", "lock", "trash", "warning", "chevron_right"])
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
  func testDiceCounterAndUndoUseOneNormalLineWithoutShrinkingText() throws {
    let shown = expectation(description: "public native dice layout shown")
    let done = expectation(description: "public native dice layout closed")
    let native = RecoveryFaultNative(); native.publicDisplay = true
    var ui: NativeRecoveryTestUI!
    try onMain {
      ui = try NativeRecoveryTestUI(IOSRecoveryViewController(testMode: .createDice, native: native,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      NativePolishCapture.apply(NativePolishCapture.n1Profiles[0], to: ui.controller)
      try ui.click("I've written all 24 starting words")
      for rolls in [0, 64] {
        if rolls > 0 { for _ in 0..<rolls { try ui.click("1") } }
        ui.controller.view.setNeedsLayout(); ui.controller.view.layoutIfNeeded()
        let nodes = NativeRecoveryTestUI.descendants(ui.controller.view)
        let counter = try XCTUnwrap(nodes.compactMap { $0 as? UILabel }.first { $0.text == "\(rolls) of at least 50 rolls" })
        let undo = try XCTUnwrap(nodes.compactMap { $0 as? UIButton }.first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryDiceUndo })
        let natural = (counter.text! as NSString).size(withAttributes: [.font: counter.font!])
        XCTAssertGreaterThanOrEqual(counter.bounds.width + 0.5, natural.width)
        XCTAssertLessThanOrEqual(counter.bounds.height, ceil(counter.font.lineHeight) + 1)
        XCTAssertEqual(counter.font.pointSize, 18); XCTAssertEqual(counter.font.fontName, "Geist-SemiBold")
        XCTAssertFalse(counter.adjustsFontSizeToFitWidth)
        XCTAssertGreaterThanOrEqual(undo.bounds.height, 44)
        XCTAssertLessThanOrEqual(counter.convert(counter.bounds, to: ui.controller.view).maxX,
          undo.convert(undo.bounds, to: ui.controller.view).minX)
      }
      ui.hide()
    }
    wait(for: [done], timeout: 8)
  }
  #endif

  func testPinnedGoogleYoungSerifRegistersTheBundledFont() throws {
    try IOSRecoveryStyle.registerFonts()
    let frameworks = try XCTUnwrap(Bundle.main.privateFrameworksURL)
    let bundle = try XCTUnwrap(Bundle(url: frameworks.appendingPathComponent("App.framework")))
    let url = try XCTUnwrap(bundle.url(forResource: "YoungSerif-Regular", withExtension: "ttf",
      subdirectory: "flutter_assets/assets/fonts"))
    let data = try Data(contentsOf: url)
    XCTAssertEqual(data.count, 106608)
    XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
      "42bb2602364b28569fdce5eeb6ab3d81cf8090ba81b211f1229ed69f33155523")
    let uiFont = IOSRecoveryStyle.serif(24)
    XCTAssertEqual(uiFont.fontName, "YoungSerif-Regular")
    let font = CTFontCreateWithName(uiFont.fontName as CFString, uiFont.pointSize, nil)
    XCTAssertEqual(CTFontCopyPostScriptName(font) as String, "YoungSerif-Regular")
    XCTAssertTrue((CTFontCopyName(font, kCTFontVersionNameKey) as String?)?.contains("3.003") == true)
    let registeredUrl = try XCTUnwrap(CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL)
    XCTAssertEqual(try Data(contentsOf: registeredUrl), data,
      "The actual native lookup must use the pinned bundled font, not a fallback")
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
        let intro = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
          .compactMap { $0 as? IOSSeedPhraseIntro }.first)
        XCTAssertEqual(NativeRecoveryTestUI.descendants(intro)
          .compactMap { ($0 as? UILabel)?.text },
          [IOSNativeCopy.phraseTitle, IOSNativeCopy.writeDownRecoveryWordsPaper])
        let notice = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
          .compactMap { $0 as? IOSNativeNoticeRow }.first)
        XCTAssertEqual(notice.arrangedSubviews.compactMap { ($0 as? UILabel)?.text },
          [IOSNativeCopy.writeDownRecoveryWordsWarning])
        XCTAssertNotNil(notice.arrangedSubviews.compactMap { $0 as? UIImageView }.first?.image)
        try ui.click(IOSNativeCopy.wroteAllRecoveryWords)
        ui.controller.view.setNeedsLayout(); ui.controller.view.layoutIfNeeded()
        let header = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
          .compactMap { $0 as? IOSRecoveryTitleBar }.first)
        XCTAssertEqual(header.control.accessibilityLabel, IOSNativeCopy.showWordsAgain)
        XCTAssertEqual(header.control.bounds.size, CGSize(width: 44, height: 50))
        for _ in 0..<3 {
          let prompt = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
            .compactMap { ($0 as? UITextField)?.accessibilityLabel }.first { $0.hasPrefix("Enter word ") })
          try ui.typeAndSubmit(prompt == "Enter word 24" ? "art" : "abandon")
        }
        try ui.click("Confirm backup")
        let status = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
          .compactMap { $0 as? IOSNativeStatusContent }.first)
        status.layoutIfNeeded()
        let icon = try XCTUnwrap(NativeRecoveryTestUI.descendants(status).compactMap { $0 as? UIImageView }.first)
        XCTAssertEqual(icon.bounds.size, CGSize(width: 28, height: 28))
        XCTAssertFalse(try XCTUnwrap(icon.image).isSymbolImage)
        XCTAssertEqual(icon.tintColor.resolvedColor(with: icon.traitCollection),
          IOSRecoveryStyle.success.resolvedColor(with: icon.traitCollection))
        XCTAssertEqual(icon.superview?.layer.cornerRadius, 32)
        XCTAssertEqual(icon.superview?.layer.borderWidth, 0)
        ui.hide()
      }
      wait(for: [done], timeout: 8)
    }
  }

  func testCreatedSeedPhraseUsesTwoTwelveWordPagesWithoutCopyingThePhrase() throws {
    let shown = expectation(description: "public native seed phrase shown")
    let done = expectation(description: "public native seed phrase closed")
    let native = RecoveryFaultNative()
    native.publicDisplay = true
    var ui: NativeRecoveryTestUI!
    try onMain {
      let controller = IOSRecoveryViewController(testMode: .create, native: native,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }
      ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      func assertPage(_ page: Int) throws {
        ui.controller.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        ui.controller.view.layoutIfNeeded()
        let descendants = NativeRecoveryTestUI.descendants(ui.controller.view)
        let cells = descendants.compactMap { $0 as? IOSSecretWordCell }
        let first = page * 12 + 1
        XCTAssertEqual(cells.compactMap(\.accessibilityIdentifier),
          (0..<6).flatMap { [first + $0, first + 6 + $0] }
            .map(IOSNativeAccessibilityID.recoveryWord))
        XCTAssertEqual(cells.map(\.accessibilityValue),
          (page == 0 ? Array(repeating: "abandon", count: 12)
            : Array(repeating: "abandon", count: 11) + ["art"]).map(Optional.some))
        let pages = try XCTUnwrap(descendants.compactMap { $0 as? IOSSeedPhrasePageIndicator }.first)
        XCTAssertEqual(pages.page, page)
        XCTAssertEqual(pages.accessibilityValue, IOSNativeCopy.seedPhrasePage(page))
        XCTAssertTrue(pages.accessibilityTraits.contains(.adjustable))
        XCTAssertGreaterThanOrEqual(pages.bounds.width, 44)
        XCTAssertGreaterThanOrEqual(pages.bounds.height, 44)
        let grid = try XCTUnwrap(descendants.compactMap { $0 as? IOSSecretWordGrid }.first)
        XCTAssertEqual(grid.columns, 2)
        XCTAssertEqual((grid.accessibilityElements as? [UIView])?.compactMap(\.accessibilityIdentifier),
          (first..<(first + 12)).map(IOSNativeAccessibilityID.recoveryWord))
      }

      try assertPage(0)
      try ui.click(IOSNativeCopy.nextSeedPhrasePage)
      try assertPage(1)
      let pageControl = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? IOSSeedPhrasePageIndicator }.first)
      pageControl.accessibilityDecrement()
      try assertPage(0)
      try ui.click(IOSNativeCopy.nextSeedPhrasePage)
      try ui.click(IOSNativeCopy.wroteAllRecoveryWords)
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
      let title = IOSNativeTitleLabel(size: 28); title.text = "Open a passphrase wallet"
      child.view.addSubview(title)
      title.frame = CGRect(x: 0, y: 0, width: 184, height: 240)
      title.setNeedsLayout(); title.layoutIfNeeded()
      let preferred = IOSRecoveryStyle.serif(28, compatibleWith: title.traitCollection)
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
      general.text = IOSNativeCopy.restoreWallet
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

  #if VAULT_NATIVE_POLISH_CAPTURE
  func testNativeStatusTitleC10PublicCatalog() throws {
    try IOSRecoveryStyle.registerFonts()
    let scene = try waitForForegroundScene()
    func capture(_ profile: NativePolishCapture.Profile) throws {
      var window: UIWindow!, previous: UIWindow?
      var status: IOSNativeStatusContent!, retirement: IOSRetirementViewController!
      var retirementTitle: IOSNativeTitleLabel!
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

        retirement = IOSRetirementViewController()
        window.rootViewController = retirement
        NativePolishCapture.apply(profile, to: retirement)
      }
      defer { onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() } }
      NativePolishCapture.awaitEntryEndpoint(controller: retirement, test: self)
      try onMain {
        try NativePolishCapture.record("c10-retirement-status", profile: profile,
          controller: retirement, test: self)
        retirementTitle = try XCTUnwrap(NativeRecoveryTestUI.descendants(retirement.view)
          .compactMap { $0 as? IOSNativeTitleLabel }
          .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.retirementScreen })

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
        XCTAssertEqual(retirementTitle.font.pointSize, expectedStatus, accuracy: 0.01)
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
          "retirement_title_point_size": retirementTitle.font.pointSize,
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
        let original = IOSNativeCopy.retirementTitle
        label.text = original; label.textAlignment = alignment
        label.frame = CGRect(x: 0, y: 0, width: 250, height: 160)
        label.layoutIfNeeded()
        let full = label.bounds
        let balanced = label.balancedTextRect(in: full)
        XCTAssertGreaterThan(label.lineCount(at: full.width), 1)
        XCTAssertEqual(label.lineCount(at: balanced.width), label.lineCount(at: full.width))
        XCTAssertLessThan(balanced.width, full.width)
        XCTAssertEqual(label.text, original); XCTAssertEqual(label.attributedText?.string, original)
        XCTAssertEqual(label.font.fontName, "YoungSerif-Regular")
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

  func testFG13PublicSeedPhraseAndBackupCatalog() throws {
    for profile in NativePolishCapture.remainingBoardProfiles {
      for mode in [IOSRecoverySession.Mode.create, .createDice] {
        let shown = expectation(description: "public word screen shown")
        let done = expectation(description: "public word screen closed")
        let native = RecoveryFaultNative()
        native.publicDisplay = true
        native.confirmationResults = [VaultBackupCheckResult(status: 24, attempts_remaining: 2)]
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
          func record(_ state: String) throws {
            try NativePolishCapture.record(state, profile: profile, controller: ui.controller, test: self)
          }
          if mode == .createDice {
            try record("dice-starting-words")
            try ui.click(IOSNativeCopy.wroteAllStartingWords)
            for index in 0..<49 { try ui.click(String(index % 6 + 1)) }
            try ui.click("2")
            try ui.click(IOSNativeCopy.mixAndShowWalletBackup)
            try record("dice-final-words")
          } else {
            try record("create-write")
            try ui.click(IOSNativeCopy.wroteAllRecoveryWords)
            try record("create-confirm-empty")
            let field = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? UITextField }.first)
            XCTAssertNil(field.inputAccessoryView)
            field.text = "aban"; field.sendActions(for: .editingChanged)
            try record("create-confirm-one-match")
            try ui.click(IOSNativeCopy.nextWord(16))
            try record("create-confirm-one")
            try ui.typeAndSubmit("abandon")
            field.text = "abandon"; field.sendActions(for: .editingChanged)
            try record("create-confirm-last-word")
            try ui.typeAndSubmit("abandon")
            try record("create-confirm-three")
            try ui.click(IOSNativeCopy.confirmBackupAction)
            try record("backup-confirmation-mismatch")
          }
          ui.hide()
        }
        wait(for: [done], timeout: 8)
      }
    }
  }

  func testRulesRecoveryCatalog() throws {
    for profile in NativePolishCapture.rulesProfiles {
      for state in ["restore", "create", "dice", "biased"] {
        let shown = expectation(description: "public rules fixture shown")
        let done = expectation(description: "public rules fixture closed")
        let native = RecoveryFaultNative()
        native.publicDisplay = true
        let committer = ManualRecoveryCommitter()
        var ui: NativeRecoveryTestUI!
        let mode: IOSRecoverySession.Mode = state == "restore" ? .restore
          : (state == "create" ? .create : .createDice)
        try onMain {
          let controller = IOSRecoveryViewController(testMode: mode, native: native,
            committer: committer, capture: { .safe }, currentMonth: { 202611 }) { _ in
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
            try ui.click(IOSNativeCopy.restoreWallet)
            try record("wallet-start-unknown")
            try ui.activate(IOSNativeCopy.walletStartMonthAndYear)
            let row = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
              .compactMap { $0 as? IOSWalletStartMonthRow }.first)
            try record("wallet-start-month-empty")
            row.togglePicker()
            RunLoop.main.run(until: Date().addingTimeInterval(0.35))
            try record("wallet-start-month-picker")
            row.picker.select(month: 202303)
            row.confirmSelection()
            try record("wallet-start-month-confirmed")
            try ui.activate(IOSNativeCopy.walletStartBlockHeight)
            let height = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
              .compactMap { $0 as? UITextField }.first)
            for (value, result) in [("1", "invalid"), ("419200", "confirmed")] {
              height.text = value
              height.sendActions(for: .editingChanged)
              ui.controller.view.endEditing(true)
              try record("wallet-start-height-" + result)
            }
          case "create":
            try ui.click(IOSNativeCopy.wroteAllRecoveryWords)
            try fillPublicConfirmation(ui)
            try ui.click(IOSNativeCopy.confirmBackupAction)
            try record("create-confirmed")
            try ui.click(IOSNativeCopy.saveWallet)
            XCTAssertNotNil(committer.token)
            try record("create-protecting")
          case "dice":
            try ui.click("I've written all 24 starting words")
            try record("dice-entry")
            for index in 0..<49 { try ui.click(String(index % 6 + 1)) }
            try record("dice-before-minimum")
          default:
            try ui.click("I've written all 24 starting words")
            for _ in 0..<64 { try ui.click("1") }
            try ui.click("Mix and show wallet backup")
            try record("dice-biased")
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
      try NativePolishCapture.captureState("restore-entry-empty", profile: profile, controller: ui.controller, test: self, keyboard: !NativePolishCapture.remainingBoards)
      try onMain {
        let input = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? UITextField }.first)
        input.text = "aban"; input.sendActions(for: .editingChanged)
      }
      try NativePolishCapture.captureState("restore-entry-one-match", profile: profile, controller: ui.controller, test: self, keyboard: !NativePolishCapture.remainingBoards)
      try onMain {
        let input = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? UITextField }.first)
        input.text = "ab"; input.sendActions(for: .editingChanged)
      }
      try NativePolishCapture.captureState("restore-entry-several-matches", profile: profile, controller: ui.controller, test: self, keyboard: !NativePolishCapture.remainingBoards)
      try onMain { for _ in 0..<24 { try ui.typeAndSubmit("abandon") }; try ui.click("Restore wallet") }
      try NativePolishCapture.captureState("restore-checksum-error", profile: profile, controller: ui.controller, test: self)
      try onMain { try ui.activate("Word 24"); try ui.typeAndSubmit("art") }
      try NativePolishCapture.captureState("restore-check-24", profile: profile, controller: ui.controller, test: self)
      try onMain { try ui.activate("Word 1") }
      try NativePolishCapture.captureState("restore-edit-existing", profile: profile, controller: ui.controller, test: self, keyboard: !NativePolishCapture.remainingBoards)
      try onMain {
        let input = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? UITextField }.first)
        input.text = ""; input.sendActions(for: .editingChanged)
        XCTAssertNotNil(NativeRecoveryTestUI.descendants(ui.controller.view).first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryKeepCurrent })
      }
      try NativePolishCapture.captureState("restore-keep-current", profile: profile, controller: ui.controller, test: self, keyboard: !NativePolishCapture.remainingBoards)
      onMain { ui.hide() }; wait(for: [done], timeout: 8)
      if NativePolishCapture.remainingBoards { continue }
      for mode in [IOSRecoverySession.Mode.create, .createDice] {
        let setupShown = expectation(description: "fresh public setup shown"), setupDone = expectation(description: "fresh public setup cleanup")
        let native = RecoveryFaultNative(); native.publicDisplay = true
        let committer = ManualRecoveryCommitter(); var setup: NativeRecoveryTestUI!
        try onMain {
          let controller = IOSRecoveryViewController(testMode: mode, native: native, committer: committer, capture: { .safe }) { _ in setupDone.fulfill() }
          controller.overrideUserInterfaceStyle = profile.style
          if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = profile.category }
          setup = try NativeRecoveryTestUI(controller, shown: { setupShown.fulfill() })
        }
        wait(for: [setupShown], timeout: 8)
        NativePolishCapture.awaitEntryEndpoint(controller: setup.controller, test: self)
        if mode == .create {
          try NativePolishCapture.captureState("create-write", profile: profile, controller: setup.controller, test: self)
          try onMain { try setup.click(IOSNativeCopy.wroteAllRecoveryWords) }
          try NativePolishCapture.captureState("create-confirm-empty", profile: profile, controller: setup.controller, test: self, keyboard: true)
          for slot in 0..<3 {
            try onMain {
              let prompt = try XCTUnwrap(NativeRecoveryTestUI.descendants(setup.controller.view).compactMap { ($0 as? UITextField)?.accessibilityLabel }.first { $0.hasPrefix("Enter word ") })
              let position = try XCTUnwrap(Int(prompt.replacingOccurrences(of: "Enter word ", with: "")))
              try setup.typeAndSubmit(position == 24 ? "art" : "abandon")
            }
            if slot == 0 { try NativePolishCapture.captureState("create-confirm-one", profile: profile, controller: setup.controller, test: self, keyboard: true) }
          }
          try NativePolishCapture.captureState("create-confirm-three", profile: profile, controller: setup.controller, test: self, keyboard: true)
          try onMain { try setup.click("Confirm backup") }
          try NativePolishCapture.captureState("create-confirmed", profile: profile, controller: setup.controller, test: self)
          try onMain { try setup.click("Save wallet"); XCTAssertNotNil(committer.token) }
          try NativePolishCapture.captureState("create-protecting", profile: profile, controller: setup.controller, test: self)
        } else {
          try NativePolishCapture.captureState("dice-starting-words", profile: profile, controller: setup.controller, test: self)
          try onMain { try setup.click("I've written all 24 starting words") }
          try NativePolishCapture.captureState("dice-entry", profile: profile, controller: setup.controller, test: self)
          try onMain { for index in 0..<49 { try setup.click(String(index % 6 + 1)) } }
          try NativePolishCapture.captureState("dice-before-minimum", profile: profile, controller: setup.controller, test: self)
          try onMain { try setup.click("2"); try setup.click("Mix and show wallet backup") }
          try NativePolishCapture.captureState("dice-final-words", profile: profile, controller: setup.controller, test: self)
        }
        onMain { setup.hide(); committer.cleanup?(.success(())) }; wait(for: [setupDone], timeout: 8)
      }
      let biasedShown = expectation(description: "public biased dice shown"), biasedDone = expectation(description: "public biased dice closed")
      let biasedNative = RecoveryFaultNative(); biasedNative.publicDisplay = true
      let biasedCommitter = ManualRecoveryCommitter(); var biased: NativeRecoveryTestUI!
      try onMain {
        let controller = IOSRecoveryViewController(testMode: .createDice, native: biasedNative, committer: biasedCommitter, capture: { .safe }) { _ in biasedDone.fulfill() }
        controller.overrideUserInterfaceStyle = profile.style
        if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = profile.category }
        biased = try NativeRecoveryTestUI(controller, shown: { biasedShown.fulfill() })
      }
      wait(for: [biasedShown], timeout: 8); NativePolishCapture.awaitEntryEndpoint(controller: biased.controller, test: self)
      try onMain { try biased.click("I've written all 24 starting words"); for _ in 0..<64 { try biased.click("1") }; try biased.click("Mix and show wallet backup") }
      try NativePolishCapture.captureState("dice-biased", profile: profile, controller: biased.controller, test: self)
      onMain { biased.hide(); biasedCommitter.cleanup?(.success(())) }; wait(for: [biasedDone], timeout: 8)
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
        try ui.click(IOSNativeCopy.wroteAllRecoveryWords)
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

  func testSharedFidelityDiceAndRestoreRepresentatives() throws {
    for profile in NativePolishCapture.supplementaryN1Profiles {
      for mode in [IOSRecoverySession.Mode.restore, .createDice] {
        let shown = expectation(description: "public shared fidelity shown")
        let done = expectation(description: "public shared fidelity closed")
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
          if mode == .createDice { try ui.click("I've written all 24 starting words") }
          try NativePolishCapture.record(mode == .restore ? "restore-entry" : "dice-entry",
            profile: profile, controller: ui.controller, test: self)
          if mode == .createDice {
            for _ in 0..<64 { try ui.click("1") }
            try NativePolishCapture.record("dice-entry-64", profile: profile, controller: ui.controller, test: self)
          }
          ui.hide()
        }
        wait(for: [done], timeout: 8)
      }
    }
  }

  func testN1RecoveryEntryEndpoints() throws {
    for profile in NativePolishCapture.n1Profiles {
      for (mode, id) in [(IOSRecoverySession.Mode.restore, "restore-entry"), (.create, "create-write"), (.createDice, "dice-base")] {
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
      for mode in [IOSRecoverySession.Mode.create, .createDice, .restore] {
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
            try ui.click(IOSNativeCopy.wroteAllRecoveryWords)
            let buttons = NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { $0 as? UIButton }
            XCTAssertTrue(buttons.contains { $0.configuration?.title == IOSNativeCopy.nextWord(16) && !$0.isEnabled })
            XCTAssertFalse(buttons.contains { $0.configuration?.title == "Protect vault" })
            try NativePolishCapture.record("create-confirm", profile: profile, controller: ui.controller, test: self)
            for _ in 0..<3 { try ui.typeAndSubmit("abandon") }
            try ui.click("Confirm backup")
            let completed = NativeRecoveryTestUI.descendants(ui.controller.view)
            XCTAssertTrue(completed.contains { ($0 as? UILabel)?.text == "Backup confirmed" })
            XCTAssertTrue(completed.contains { ($0 as? UILabel)?.text?.contains("Protect your vault on this device to finish setup.") == true })
            XCTAssertTrue(completed.contains { ($0 as? UIButton)?.configuration?.title == "Save wallet" })
            XCTAssertFalse(completed.contains { ($0 as? UIButton)?.configuration?.title == "Confirm backup" })
            try NativePolishCapture.record("create-save", profile: profile, controller: ui.controller, test: self)
          case .createDice:
            XCTAssertTrue(texts.contains("Words before mixing"))
            XCTAssertTrue(texts.contains { $0.contains("not your wallet backup") })
            XCTAssertTrue(texts.contains { $0.contains("dice rolls in order on paper") && $0.contains("independently checked") })
            try NativePolishCapture.record("dice-base-words", profile: profile, controller: ui.controller, test: self)
          case .restore:
            try NativePolishCapture.record("restore-entry", profile: profile, controller: ui.controller, test: self)
            try ui.typeAndSubmit("notaword")
            try assertNoInputTimer(ui.controller.view)
            try NativePolishCapture.record("restore-invalid", profile: profile, controller: ui.controller, test: self)
            for _ in 0..<23 { try ui.typeAndSubmit("abandon") }
            try ui.typeAndSubmit("art")
            try assertNoInputTimer(ui.controller.view)
            try NativePolishCapture.record("restore-review", profile: profile, controller: ui.controller, test: self)
          }
          ui.hide()
        }
        wait(for: [done], timeout: 8)
      }
    }
  }

  func testPolishRoundFourDiceStartingWordsCopy() throws {
    for profile in NativePolishCapture.profiles {
      let shown = expectation(description: "public starting words shown")
      let done = expectation(description: "public starting words closed")
      var ui: NativeRecoveryTestUI!
      try onMain {
        let native = RecoveryFaultNative(); native.publicDisplay = true
        let controller = IOSRecoveryViewController(testMode: .createDice, native: native,
          committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }
        controller.overrideUserInterfaceStyle = profile.style
        ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
      }
      wait(for: [shown], timeout: 8)
      NativePolishCapture.awaitEntryEndpoint(controller: ui.controller, test: self)
      try onMain {
        NativePolishCapture.apply(profile, to: ui.controller)
        let nodes = NativeRecoveryTestUI.descendants(ui.controller.view)
        let texts = nodes.compactMap { ($0 as? UILabel)?.text }
        XCTAssertTrue(texts.contains("These 24 starting words are mixed with your dice rolls to create a new Seed Phrase. They are not your wallet backup. Do not photograph or share this screen."))
        XCTAssertTrue(texts.contains("Keep these starting words and your dice rolls in order on paper until you have independently checked the final Seed Phrase."))
        XCTAssertEqual(texts.filter { $0.contains("Do not photograph or share this screen.") }.count, 1)
        XCTAssertFalse(texts.contains("This screen closes automatically."))
        XCTAssertEqual(nodes.filter { $0.accessibilityLabel?.hasPrefix("Starting word ") == true }.count, 24)
        XCTAssertTrue(nodes.contains { ($0 as? UIButton)?.configuration?.title == "I've written all 24 starting words" })
        let labels = texts + nodes.compactMap { ($0 as? UIButton)?.configuration?.title }
        XCTAssertFalse(labels.contains { $0.lowercased().contains("recomput") || $0.lowercased().contains("base words") })
        XCTAssertFalse(texts.contains { $0.hasPrefix("Time remaining ") })
        try NativePolishCapture.record("dice-base-words", profile: profile, controller: ui.controller, test: self)
        ui.hide()
      }
      wait(for: [done], timeout: 8)
    }
  }

  func testPolishRoundFourDiceEntryCatalog() throws {
    for profile in NativePolishCapture.profiles {
      let shown = expectation(description: "public dice entry fixture shown")
      let done = expectation(description: "public dice entry fixture closed")
      var ui: NativeRecoveryTestUI!
      try onMain {
        let native = RecoveryFaultNative(); native.publicDisplay = true
        let controller = IOSRecoveryViewController(testMode: .createDice, native: native,
          committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }
        controller.overrideUserInterfaceStyle = profile.style
        ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
      }
      wait(for: [shown], timeout: 8)
      try onMain {
        try ui.click("I've written all 24 starting words")
        NativePolishCapture.apply(profile, to: ui.controller)
        let nodes = NativeRecoveryTestUI.descendants(ui.controller.view)
        let labels = nodes.compactMap { ($0 as? UILabel)?.text }
        XCTAssertTrue(labels.contains("Enter physical dice rolls"))
        XCTAssertTrue(labels.contains("Roll a physical six-sided die and tap the matching face for every roll. Record the rolls in order on paper so you can check the final Seed Phrase."))
        XCTAssertTrue(labels.contains("0 of at least 50 rolls"))
        XCTAssertFalse(nodes.contains { $0 is UITextInput || $0 is IOSSecretWordCell })
        XCTAssertEqual(nodes.filter { $0.accessibilityLabel?.hasPrefix("Dice face ") == true }.count, 6)
        XCTAssertTrue(nodes.compactMap { ($0 as? UIButton)?.configuration?.title }.contains("Mix and show wallet backup"))
        try NativePolishCapture.record("dice-entry", profile: profile, controller: ui.controller, test: self)
        ui.hide()
      }
      wait(for: [done], timeout: 8)
    }
  }

  func testPolishRoundThreeLongHeaderAt320Normal() throws {
    for profile in [
      NativePolishCapture.Profile(name: "compact-light", width: 320, height: 568, style: .light, category: .large),
      NativePolishCapture.Profile(name: "compact-dark", width: 320, height: 568, style: .dark, category: .large),
    ] {
      let shown = expectation(description: "public compact recomputation base shown")
      let done = expectation(description: "public compact recomputation base closed")
      var ui: NativeRecoveryTestUI!
      try onMain {
        let native = RecoveryFaultNative(); native.publicDisplay = true
        let controller = IOSRecoveryViewController(testMode: .createDice, native: native,
          committer: ManualRecoveryCommitter(), capture: { .safe }) { _ in done.fulfill() }
        controller.overrideUserInterfaceStyle = profile.style
        ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
      }
      wait(for: [shown], timeout: 8)
      try onMain {
        try NativePolishCapture.record("dice-base-words", profile: profile, controller: ui.controller, test: self)
        ui.hide()
      }
      wait(for: [done], timeout: 8)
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
      for mode in [IOSRecoverySession.Mode.restore, .create, .createDice] {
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
            try ui.click("Restore wallet")
            try record("restore-checksum-error")
            try ui.activate("Word 24"); try ui.typeAndSubmit("art")
            try record("restore-review")
            try ui.click("Restore wallet")
            try record("restore-protecting")
          } else if mode == .create {
            try record("create-words")
            try ui.click(IOSNativeCopy.wroteAllRecoveryWords)
            try record("create-confirm")
          } else {
            try record("dice-base-words")
            try ui.click("I've written all 24 starting words")
            try record("dice-entry")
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
                   "Authenticate to view your recovery words.", "Confirm your device passcode to remove this wallet"] {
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

  func testRecoveryLaunchRejectsExpansionWrongPlatformAndNonintegerVersion() throws {
    let request: [String: Any] = ["version": 1, "mode": "restore", "profile": "ios-keychain-device-passcode"]
    let restore = try XCTUnwrap(IOSRecoveryLaunch.parse(request))
    let create = try XCTUnwrap(IOSRecoveryLaunch.parse(request.merging(["mode": "create"]) { _, new in new }))
    let dice = try XCTUnwrap(IOSRecoveryLaunch.parse(request.merging(["mode": "createDice"]) { _, new in new }))
    XCTAssertEqual(restore.mode, .restore); XCTAssertFalse(restore.isCreation)
    XCTAssertEqual(create.mode, .create); XCTAssertTrue(create.isCreation)
    XCTAssertEqual(dice.mode, .createDice); XCTAssertTrue(dice.isCreation)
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

  func testDiceDraftRemainsInteractivePastFormerDeadlineAndTransitionsIntoOrdinaryBackup() throws {
    var time: TimeInterval = 100
    let session = try IOSRecoverySession(mode: .createDice, now: { time })
    XCTAssertEqual(session.phase, .diceBase)
    XCTAssertEqual(session.selectedCount, 24)
    for position in 0..<24 {
      XCTAssertTrue((0..<2048).contains(try XCTUnwrap(session.wordIndex(at: position))))
    }

    try session.finishDiceBasePreview()
    XCTAssertEqual(session.phase, .diceEntry)
    XCTAssertEqual(session.selectedCount, 0)
    XCTAssertNil(try session.wordIndex(at: 0))
    XCTAssertEqual(try session.finishDice(), .tooFew)
    for index in 0..<50 { XCTAssertTrue(try session.appendDice(UInt32(index % 6 + 1))) }
    XCTAssertEqual(session.diceCount, 50)
    XCTAssertTrue(try session.undoDice())
    XCTAssertEqual(session.diceCount, 49)
    XCTAssertTrue(try session.appendDice(2))
    time = 1001
    XCTAssertEqual(try session.finishDice(), .ready)
    XCTAssertEqual(session.phase, .revealing)
    XCTAssertEqual(session.diceCount, 0)
    XCTAssertEqual(session.selectedCount, 24)
    try session.beginConfirmation()
    XCTAssertEqual(session.phase, .confirming)
    XCTAssertNoThrow(try session.close().get())
  }

  func testCreateInputHasNoElapsedTimeExpiry() throws {
    var time: TimeInterval = 100
    let session = try IOSRecoverySession(mode: .create, now: { time })
    time = 10_000
    XCTAssertNotNil(try session.wordIndex(at: 0))
    XCTAssertNoThrow(try session.close().get())
  }

  func testDirectNativeDiceFlowReachesConfirmedOrdinaryDraftWithoutSecretArtifacts() throws {
    let begun = vault_custody_create_dice()
    guard begun.status == 0 else {
      XCTFail("Dice draft creation failed")
      return
    }
    var token = begun.lease
    var ownsDraft = true
    defer {
      if ownsDraft {
        XCTAssertEqual(vault_custody_abort(token), 0)
      }
      withUnsafeMutableBytes(of: &token) {
        _ = memset_s($0.baseAddress, $0.count, 0, $0.count)
      }
    }

    do {
      let base = vault_custody_dice_base_words(token)
      defer { vault_mobile_free(base.response) }
      guard base.status == 0,
            base.response.len == 48,
            base.response.data != nil else {
        XCTFail("Dice base packet was invalid")
        return
      }
    }

    for index in 0..<50 {
      let mutation = vault_custody_dice_append(token, UInt32(index % 6 + 1))
      guard mutation.status == 0,
            mutation.count == UInt16(index + 1),
            mutation.reserved == 0 else {
        XCTFail("Dice append failed")
        return
      }
    }
    guard vault_custody_dice_finish(token) == 0 else {
      XCTFail("Dice mixing failed")
      return
    }

    let words = UnsafeMutablePointer<UInt8>.allocate(capacity: 48)
    words.initialize(repeating: 0, count: 48)
    defer { _ = memset_s(words, 48, 0, 48); words.deallocate() }
    do {
      let wordResult = vault_custody_words(token)
      defer { vault_mobile_free(wordResult.response) }
      guard wordResult.status == 0,
            wordResult.response.len == 48,
            let wordData = wordResult.response.data else {
        XCTFail("Word packet was invalid")
        return
      }
      words.update(from: wordData, count: 48)
    }

    let answers = UnsafeMutablePointer<UInt8>.allocate(capacity: 6)
    answers.initialize(repeating: 0, count: 6)
    defer { _ = memset_s(answers, 6, 0, 6); answers.deallocate() }
    do {
      let challenge = vault_custody_challenge(token)
      defer { vault_mobile_free(challenge.response) }
      guard challenge.status == 0,
            challenge.response.len == 3,
            let positions = challenge.response.data else {
        XCTFail("Challenge packet was invalid")
        return
      }
      for offset in 0..<3 {
        let position = Int(positions[offset])
        guard (0..<24).contains(position) else {
          XCTFail("Challenge position was invalid")
          return
        }
        answers[offset * 2] = words[position * 2]
        answers[offset * 2 + 1] = words[position * 2 + 1]
      }
    }

    do {
      let checked = vault_custody_check_confirmation(token, answers, 6)
      XCTAssertEqual(checked.status, 0)
      XCTAssertLessThanOrEqual(checked.attempts_remaining, 2)
      let confirmed = vault_custody_confirm(token, answers, 6)
      defer { vault_mobile_free(confirmed.response) }
      guard confirmed.status == 0,
            confirmed.response.len == 80,
            confirmed.response.data != nil else {
        XCTFail("Confirmed payload was invalid")
        return
      }
    }
    ownsDraft = false
    XCTAssertEqual(vault_custody_abort(token), 6)
  }

  func testBiasedMaximumDiceSequenceBecomesCancelOnlyAndClearsOnClose() throws {
    let session = try IOSRecoverySession(mode: .createDice)
    try session.finishDiceBasePreview()
    for _ in 0..<IOSRecoverySession.maximumDiceRolls {
      XCTAssertTrue(try session.appendDice(1))
    }
    XCTAssertEqual(session.diceCount, IOSRecoverySession.maximumDiceRolls)
    XCTAssertFalse(try session.appendDice(2))
    XCTAssertEqual(session.diceCount, IOSRecoverySession.maximumDiceRolls)
    XCTAssertEqual(try session.finishDice(), .biased)
    XCTAssertTrue(session.diceRestartRequired)
    XCTAssertFalse(try session.appendDice(2))
    XCTAssertFalse(try session.undoDice())
    XCTAssertEqual(session.diceCount, IOSRecoverySession.maximumDiceRolls)
    XCTAssertNoThrow(try session.close().get())
    XCTAssertEqual(session.phase, .closed)
    XCTAssertEqual(session.diceCount, 0)
    XCTAssertFalse(session.diceRestartRequired)
  }

  func testDiceEntryRemainsInteractivePastFormerCreationDeadline() throws {
    var time: TimeInterval = 100
    let native = RecoveryFaultNative()
    let session = try IOSRecoverySession(mode: .createDice, native: native, now: { time })
    try session.finishDiceBasePreview()
    XCTAssertTrue(try session.appendDice(1))
    time = 1000
    XCTAssertTrue(try session.appendDice(2))
    XCTAssertEqual(session.phase, .diceEntry)
    XCTAssertEqual(session.diceCount, 2)
    XCTAssertEqual(native.aborts, 0)
    XCTAssertNoThrow(try session.close().get())
  }

  func testRestoreSkipsBackupChallengeAndRemainsUntimedUntilSubmit() throws {
    var time: TimeInterval = 100
    let session = try IOSRecoverySession(mode: .restore, now: { time })
    for _ in 0..<23 { try enterWord(session, "abandon"); time += 10 }
    try enterWord(session, "art")
    XCTAssertEqual(try session.wordIndex(at: 23), 102)
    try session.beginConfirmation()
    XCTAssertNil(try session.confirmationPosition())
    XCTAssertNil(try session.wordIndex(at: 0))
    XCTAssertEqual(session.phase, .walletStart)
    XCTAssertEqual(try session.walletStartSelection.validatedChoice(), .none)
    time += 10_000
    XCTAssertNoThrow(try session.requireLive())
    XCTAssertEqual(session.phase, .walletStart)
    XCTAssertNoThrow(try session.close().get())
  }

  func testWalletStartSelectionValidatesClockAndNormalizesHeight() throws {
    var currentMonth: UInt32 = 202611
    let selection = IOSWalletStartSelection(currentMonth: { currentMonth })
    XCTAssertEqual(try selection.validatedChoice(), .none)

    selection.selectMonth()
    XCTAssertTrue(selection.setMonth(202303))
    XCTAssertEqual(try selection.validatedChoice(), .month(202303))
    currentMonth = 202302
    XCTAssertThrowsError(try selection.validatedChoice()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .invalidInput)
    }

    selection.selectHeight()
    XCTAssertTrue(selection.replaceHeightText("000419200"))
    XCTAssertEqual(try selection.validatedChoice(), .height(419200))
    XCTAssertEqual(selection.normalizedHeightText, "419200")
    XCTAssertFalse(selection.replaceHeightText("419200x"))
    XCTAssertFalse(selection.replaceHeightText("42949672960"))
  }

  func testWalletStartMonthRequiresExplicitConfirmationAndSurvivesModeRoundTrip() throws {
    let selection = IOSWalletStartSelection(currentMonth: { 202611 })

    selection.selectMonth()
    XCTAssertNil(selection.month)
    XCTAssertThrowsError(try selection.validatedChoice()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .invalidInput)
    }

    XCTAssertTrue(selection.setMonth(202303))
    XCTAssertEqual(try selection.validatedChoice(), .month(202303))
    selection.selectHeight()
    selection.selectUnknown()
    selection.selectMonth()
    XCTAssertEqual(try selection.validatedChoice(), .month(202303))
  }

  func testWalletStartMonthFormattingIsGregorianForNonGregorianLocaleCalendar() {
    let locale = Locale(identifier: "th_TH@calendar=buddhist")
    XCTAssertEqual(IOSWalletStartMonthRow.formatted(202611, locale: locale), "พฤศจิกายน 2026")
  }

  func testWalletStartMonthPickerDropsUnconfirmedScrollOnEveryOpen() throws {
    try IOSRecoveryStyle.registerFonts()
    let row = IOSWalletStartMonthRow(
      month: nil, initialMonth: 202611, minimum: 201810, maximum: 202611)
    row.togglePicker()
    XCTAssertEqual(row.picker.selectedMonth, 202611)
    row.picker.select(month: 202303)
    row.togglePicker()
    row.togglePicker()
    XCTAssertEqual(row.picker.selectedMonth, 202611)

    var confirmed: UInt32?
    row.confirmed = { confirmed = $0; row.update(month: $0) }
    row.picker.select(month: 202303)
    row.confirmSelection()
    XCTAssertEqual(confirmed, 202303)
    row.togglePicker()
    row.picker.select(month: 202401)
    row.togglePicker()
    row.togglePicker()
    XCTAssertEqual(row.picker.selectedMonth, 202303)

  }

  func testWalletStartMonthPickerOpenKeepsDoneVisibleAndBlocksContinue() throws {
    let profiles: [UIContentSizeCategory] = [.large, .accessibilityLarge]
    for category in profiles {
      let shown = expectation(description: "restore shown \(category.rawValue)")
      let done = expectation(description: "restore closed \(category.rawValue)")
      let committer = ManualRecoveryCommitter()
      var ui: NativeRecoveryTestUI!
      try onMain {
        let controller = IOSRecoveryViewController(
          testMode: .restore, committer: committer, capture: { .safe }, currentMonth: { 202611 }
        ) { result in
          self.assertFailure(result, .cancelled)
          done.fulfill()
        }
        if #available(iOS 17.0, *) {
          controller.traitOverrides.preferredContentSizeCategory = category
        }
        ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
      }
      wait(for: [shown], timeout: 8)
      try onMain {
        let controller = ui.controller
        controller.view.frame = CGRect(x: 0, y: 0, width: 375, height: 812)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        for _ in 0..<23 { try ui.enter("abandon") }
        try ui.enter("art")
        try ui.click(IOSNativeCopy.restoreWallet)
        try ui.activate(IOSNativeCopy.walletStartMonthAndYear)
        let row = try XCTUnwrap(NativeRecoveryTestUI.descendants(controller.view)
          .compactMap { $0 as? IOSWalletStartMonthRow }.first)
        row.picker.select(month: 202303)
        row.confirmSelection()
        let continueButton = try XCTUnwrap(NativeRecoveryTestUI.descendants(controller.view)
          .compactMap { $0 as? UIButton }
          .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryWalletStartContinue })
        XCTAssertTrue(continueButton.isEnabled)

        row.togglePicker()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        controller.view.layoutIfNeeded()
        XCTAssertFalse(continueButton.isEnabled,
          "Continue must not commit the prior month while the picker shows an unconfirmed value")
        let scroll = try XCTUnwrap(NativeRecoveryTestUI.descendants(controller.view)
          .compactMap { $0 as? UIScrollView }.first)
        let toolbar = try XCTUnwrap(NativeRecoveryTestUI.descendants(row)
          .compactMap { $0 as? UIToolbar }.first)
        let toolbarFrame = toolbar.convert(toolbar.bounds, to: scroll)
        let visibleFrame = CGRect(origin: scroll.contentOffset, size: scroll.bounds.size)
        let clearFrame = visibleFrame.inset(
          by: UIEdgeInsets(top: 0, left: 0, bottom: 32, right: 0))
        XCTAssertTrue(clearFrame.contains(toolbarFrame),
          "Opening Month must keep the whole Done row above the bottom fade at 375x812; "
            + "clear=\(clearFrame) toolbar=\(toolbarFrame)")
        let bottomEdge = try XCTUnwrap(scroll.subviews.filter { $0.layer is CAGradientLayer }
          .max { $0.frame.minY < $1.frame.minY })
        XCTAssertTrue(bottomEdge.isHidden || !toolbarFrame.intersects(bottomEdge.frame),
          "The Done hit row must not intersect the visible bottom fade")

        ui.hide()
      }
      wait(for: [done], timeout: 8)
    }
  }

  func testWalletStartMonthRowReleasesConfirmationOwnerAfterRetirement() throws {
    try IOSRecoveryStyle.registerFonts()
    weak var released: IOSWalletStartMonthRow?
    autoreleasepool {
      let row = IOSWalletStartMonthRow(
        month: nil, initialMonth: 202611, minimum: 201810, maximum: 202611)
      released = row
      row.confirmed = { [row] _ in row.update(month: 202303) }
      row.retire()
    }
    XCTAssertNil(released)
  }

  func testRestoredDraftChoiceSurvivesReadonlyBackButWordEditAbortsItExactly() throws {
    let native = RecoveryFaultNative()
    let session = try IOSRecoverySession(
      mode: .restore, native: native, currentMonth: { 202611 })
    try restoreWords(session)
    try session.beginConfirmation()
    session.walletStartSelection.selectMonth()
    XCTAssertTrue(session.walletStartSelection.setMonth(202303))

    try session.showRestoredWords()
    XCTAssertEqual(session.phase, .reviewingRestoredDraft)
    XCTAssertEqual(try session.walletStartSelection.validatedChoice(), .month(202303))
    XCTAssertEqual(try session.wordIndex(at: 23), 102)
    try session.returnToWalletStart()
    XCTAssertEqual(session.phase, .walletStart)
    XCTAssertEqual(native.aborts, 0)

    try session.showRestoredWords()
    try session.beginEditing(at: 0)
    XCTAssertEqual(session.phase, .entering)
    XCTAssertEqual(session.editingPosition, 0)
    XCTAssertEqual(native.aborts, 1)
    XCTAssertEqual(try session.walletStartSelection.validatedChoice(), .none)
    XCTAssertNoThrow(try session.close().get())
    XCTAssertEqual(native.aborts, 1)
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
    XCTAssertEqual(session.phase, .walletStart)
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
    XCTAssertEqual(session.phase, .walletStart)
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

  func testOldEntryCanCreateAndCommitDraftAfterFormerInputDeadline() throws {
    var time: TimeInterval = 100
    let native = RecoveryFaultNative()
    let session = try IOSRecoverySession(mode: .restore, native: native, now: { time })
    try restoreWords(session)
    time = 400
    XCTAssertNoThrow(try session.beginConfirmation())
    XCTAssertEqual(native.aborts, 0)
    XCTAssertEqual(session.phase, .walletStart)
    var accepted = false
    XCTAssertTrue(try session.commit(confirmed: { _, _ in accepted = true; return true },
                                     restored: { _, choice in
                                       XCTAssertEqual(choice, .none)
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
    }, restored: { token, choice in
      XCTAssertEqual(choice, .none)
      let result = vault_custody_complete_restore(token)
      defer { vault_mobile_free(result.response) }
      XCTAssertEqual(result.status, 0)
      XCTAssertEqual(result.response.len, 80)
      return result.status == 0
    }))
    XCTAssertEqual(session.phase, .committing)
    XCTAssertEqual(session.answerCount, 0)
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
    try session.beginConfirmation()
    try fillPublicConfirmation(session)
    XCTAssertEqual(try session.checkConfirmation(), .matched)
    XCTAssertTrue(try session.commit(confirmed: { token, answers in
      XCTAssertEqual(answers.count, 6)
      XCTAssertEqual(vault_custody_abort(token), 0)
      return true
    }, restored: { _, _ in
      XCTFail("Create must not use the restore admission path")
      return false
    }))
    XCTAssertEqual(session.phase, .committing)
    XCTAssertEqual(session.answerCount, 0)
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
                                      restored: { _, _ in false }))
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
          unsafeCaptureObserved = unsafeCaptureObserved || reads > 1
          return reads == 1 ? .safe : .captured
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
      XCTAssertEqual(announcements, ["VoiceOver can read your Seed Phrase aloud. Use a private space."])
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
        case IOSNativeCopy.writeDownRecoveryWords: initialFocused.fulfill()
        case IOSNativeCopy.confirmBackup: confirmationFocused.fulfill()
        default: break
        }
      }
      ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
    }
    wait(for: [shown, initialFocused], timeout: 8)
    try onMain {
      let header = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .compactMap { $0 as? IOSRecoveryTitleBar }.first)
      let title = header.titleLabel
      let lineHeight = title.font.pointSize * 26 / 18
      let availableWidth = ui!.controller.view.bounds.width - 2 * (12 + 44 + 8)
      let size = title.sizeThatFits(CGSize(width: availableWidth, height: .greatestFiniteMagnitude))
      XCTAssertGreaterThan(availableWidth, 0)
      XCTAssertEqual(size.height, lineHeight, accuracy: 1)
      XCTAssertFalse(header.titleLabel.adjustsFontSizeToFitWidth)
      let cells = NativeRecoveryTestUI.descendants(ui!.controller.view).filter { $0 is IOSSecretWordCell }
      XCTAssertEqual(cells.count, 12)
      XCTAssertEqual((cells.first?.superview?.superview as? IOSSecretWordGrid)?.columns, 2)
      try ui!.click(IOSNativeCopy.wroteAllRecoveryWords)
    }
    wait(for: [confirmationFocused], timeout: 2)
    try onMain {
      let header = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .compactMap { $0 as? IOSRecoveryTitleBar }.first)
      let title = header.titleLabel
      let lineHeight = title.font.pointSize * 26 / 18
      let availableWidth = ui!.controller.view.bounds.width - 2 * (12 + 44 + 8)
      let size = title.sizeThatFits(CGSize(width: availableWidth, height: .greatestFiniteMagnitude))
      XCTAssertGreaterThan(availableWidth, 0)
      XCTAssertEqual(size.height, lineHeight, accuracy: 1)
      suppressFocus = true
      XCTAssertEqual(header.control.accessibilityLabel, IOSNativeCopy.showWordsAgain)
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

  func testDiceCreateUsesFixedNativeControlsThenOrdinaryBackupGrid() throws {
    let shown = expectation(description: "native dice create shown")
    let baseFocused = expectation(description: "recomputation base heading focused")
    let entryFocused = expectation(description: "dice entry heading focused")
    let backupFocused = expectation(description: "ordinary wallet backup heading focused")
    let done = expectation(description: "native dice create cancelled")
    var baseFocusSeen = false
    var announcements: [String] = []
    var ui: NativeRecoveryTestUI?
    try onMain {
      let controller = IOSRecoveryViewController(testMode: .createDice,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { result in
          self.assertFailure(result, .cancelled)
          done.fulfill()
        }
      controller.testVoiceOverNotice.testIsVoiceOverRunning = { true }
      controller.testVoiceOverNotice.testAnnouncement = { announcements.append($0) }
      controller.testScreenFocus = { target in
        let label = target as? UILabel
        XCTAssertTrue(label?.accessibilityTraits.contains(.header) == true)
        XCTAssertNil(target.accessibilityValue)
        switch label?.text {
        case "Words before mixing" where !baseFocusSeen:
          baseFocusSeen = true
          baseFocused.fulfill()
        case "Enter physical dice rolls": entryFocused.fulfill()
        case IOSNativeCopy.writeDownRecoveryWords: backupFocused.fulfill()
        default: break
        }
      }
      ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
    }
    defer { onMain { ui?.window.isHidden = true } }
    wait(for: [shown, baseFocused], timeout: 8)
    try onMain {
      let descendants = NativeRecoveryTestUI.descendants(ui!.controller.view)
      XCTAssertFalse(descendants.contains { $0 is UITextInput })
      XCTAssertEqual(descendants.filter { $0.accessibilityLabel?.hasPrefix("Starting word ") == true }.count, 24)
      try ui!.click("I've written all 24 starting words")
    }
    wait(for: [entryFocused], timeout: 2)
    try onMain {
      let descendants = NativeRecoveryTestUI.descendants(ui!.controller.view)
      XCTAssertFalse(descendants.contains { $0 is UITextInput })
      XCTAssertEqual(descendants.filter { $0.accessibilityLabel?.hasPrefix("Dice face ") == true }.count, 6)
      let undo = try XCTUnwrap(descendants.compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == "Undo last roll" })
      let mix = try XCTUnwrap(descendants.compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == "Mix and show wallet backup" })
      let firstFace = try XCTUnwrap(descendants.first {
        $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryDiceFace(1)
      })
      let firstRow = try XCTUnwrap(firstFace.superview as? UIStackView)
      let grid = try XCTUnwrap(firstRow.superview as? UIStackView)
      XCTAssertEqual(grid.customSpacing(after: firstRow), 8)
      XCTAssertFalse(undo.isEnabled)
      XCTAssertFalse(mix.isEnabled)
      for index in 0..<50 { try ui!.click(String(index % 6 + 1)) }
      XCTAssertTrue(undo.isEnabled)
      XCTAssertTrue(mix.isEnabled)
      let counter = try XCTUnwrap(descendants.compactMap { $0 as? UILabel }.first { $0.text == "50 of at least 50 rolls" })
      XCTAssertEqual(counter.font.fontName, "Geist-SemiBold")
      XCTAssertEqual(counter.font.pointSize, 18)
      XCTAssertEqual(counter.textColor.resolvedColor(with: counter.traitCollection),
        IOSRecoveryStyle.body.resolvedColor(with: counter.traitCollection))
      XCTAssertTrue(descendants.compactMap { ($0 as? UILabel)?.text }.contains("50 of at least 50 rolls"))
      try ui!.click("Mix and show wallet backup")
    }
    wait(for: [backupFocused], timeout: 2)
    try onMain {
      let texts = NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { ($0 as? UILabel)?.text }
      XCTAssertEqual(NativeRecoveryTestUI.descendants(ui!.controller.view).filter { $0 is IOSSecretWordCell }.count, 12)
      XCTAssertFalse(texts.contains { $0.contains("recomputation base") })
      XCTAssertEqual(announcements, [IOSNativeCopy.phraseVoiceOverWarning])
      ui!.hide()
    }
    wait(for: [done], timeout: 8)
  }

  func testBiasedMaximumDiceUILeavesOnlyCancelEnabled() throws {
    let shown = expectation(description: "native dice create shown")
    let done = expectation(description: "native dice create cancelled")
    var ui: NativeRecoveryTestUI?
    try onMain {
      let controller = IOSRecoveryViewController(testMode: .createDice,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { result in
          self.assertFailure(result, .cancelled)
          done.fulfill()
        }
      ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
    }
    defer { onMain { ui?.window.isHidden = true } }
    wait(for: [shown], timeout: 8)
    try onMain {
      try ui!.click("I've written all 24 starting words")
      for _ in 0..<IOSRecoverySession.maximumDiceRolls { try ui!.click("1") }
      try ui!.click("Mix and show wallet backup")
      let descendants = NativeRecoveryTestUI.descendants(ui!.controller.view)
      XCTAssertTrue(descendants.compactMap { ($0 as? UILabel)?.text }
        .contains("The 256-roll sequence is still too uneven. Cancel and restart with new rolls."))
      for face in 1...6 {
        let control = try XCTUnwrap(descendants.compactMap { $0 as? UIButton }
          .first { $0.accessibilityLabel == "Dice face \(face)" })
        XCTAssertFalse(control.isEnabled)
      }
      let undo = try XCTUnwrap(descendants.compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == "Undo last roll" })
      let mix = try XCTUnwrap(descendants.compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == "Mix and show wallet backup" })
      let cancel = try XCTUnwrap(descendants.compactMap { $0 as? UIButton }
        .first { $0.accessibilityLabel == "Cancel" })
      XCTAssertFalse(undo.isEnabled)
      XCTAssertFalse(mix.isEnabled)
      XCTAssertTrue(cancel.isEnabled)
      ui!.hide()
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
      XCTAssertNil(input.inputAccessoryView)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui!.controller.view).allSatisfy { !($0 is IOSSecretWordCell) })
      XCTAssertTrue(input.isSecureTextEntry)
      XCTAssertEqual(input.textContentType, .oneTimeCode)
      XCTAssertEqual(input.autocorrectionType, .no)
      XCTAssertEqual(input.spellCheckingType, .no)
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
      XCTAssertEqual(words.count, 24)
      XCTAssertNil(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == "Confirm recovery words" })
      XCTAssertNotNil(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == "Restore wallet" })
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == "Restore wallet" }?.isEnabled == true)
      ui!.controller.testApplyKeyboardFrame(nil)
      XCTAssertFalse(ui!.controller.testRecoveryInputIsFirstResponder)
      XCTAssertNil(ui!.controller.testKeyboardTop)
      XCTAssertFalse(NativeRecoveryTestUI.descendants(ui!.controller.view).contains { $0 is UITextField })
      XCTAssertLessThanOrEqual(try XCTUnwrap(ui!.controller.testRestoreActionFrame).maxY,
        ui!.controller.view.bounds.height - ui!.controller.view.safeAreaInsets.bottom)
      try ui!.activate("Word 2")
      ui!.controller.testApplyKeyboardFrame(keyboardFrame)
      XCTAssertTrue(ui!.controller.testRecoveryInputIsFirstResponder)
      XCTAssertLessThanOrEqual(try XCTUnwrap(ui!.controller.testRecoveryInputFrame).maxY, keyboardTop)
      try ui!.click("Keep current word")
      try ui!.activate("Word 1")
      try ui!.enter("abandon")
      XCTAssertEqual(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .first { $0.accessibilityLabel == "Word 24" }?.accessibilityValue, "art")
      XCTAssertEqual(announcements, [IOSNativeCopy.phraseVoiceOverWarning])
      ui!.hide()
    }
    wait(for: [done], timeout: 8)
  }

  func testRestoreUniquePrefixNeedsReturnOrSpaceAndChecksumErrorStaysEditable() throws {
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
      func nextState(_ chips: [String], progress: String, title: String, enabled: Bool) throws {
        let views = NativeRecoveryTestUI.descendants(ui!.controller.view)
        let positions = try XCTUnwrap(views.compactMap { $0 as? IOSRecoveryPositionChips }.first)
        XCTAssertEqual(positions.arrangedSubviews.compactMap { ($0 as? UILabel)?.text }, chips)
        XCTAssertTrue(positions.accessibilityElementsHidden)
        XCTAssertTrue(views.allSatisfy { !($0 is IOSSecretWordCell) })
        XCTAssertTrue(views.compactMap { ($0 as? UILabel)?.text }.contains(progress))
        let next = try XCTUnwrap(views.compactMap { $0 as? UIButton }
          .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryConfirm })
        XCTAssertEqual(next.configuration?.title, title)
        XCTAssertEqual(next.isEnabled, enabled)
      }
      var input = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? UITextField }.first)
      try nextState(["01", "02", "03"], progress: "0 of 24 words entered · Word 1", title: "Next word — 02", enabled: false)
      input.text = "aban"; input.sendActions(for: .editingChanged)
      XCTAssertEqual(input.text, "aban", "A unique prefix must not auto-advance")
      try nextState(["01", "02", "03"], progress: "0 of 24 words entered · Word 1", title: "Next word — 02", enabled: true)
      try ui!.click("Next word — 02")
      input.text = "ab"; input.sendActions(for: .editingChanged)
      try nextState(["01", "02", "03"], progress: "1 of 24 words entered · Word 2", title: "Next word — 03", enabled: false)
      XCTAssertFalse(input.delegate?.textFieldShouldReturn?(input) ?? true)
      input.text = "aban"; input.sendActions(for: .editingChanged)
      XCTAssertFalse(input.delegate?.textField?(input, shouldChangeCharactersIn: NSRange(location: 4, length: 0), replacementString: " ") ?? true)
      input.text = "zzzz"; input.sendActions(for: .editingChanged)
      XCTAssertFalse(input.delegate?.textFieldShouldReturn?(input) ?? true)
      try nextState(["02", "03", "04"], progress: "2 of 24 words entered · Word 3", title: "Next word — 04", enabled: false)
      let inputError = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .compactMap { $0 as? IOSRecoveryInputErrorView }.first)
      XCTAssertFalse(inputError.isHidden)
      XCTAssertEqual(inputError.accessibilityLabel, IOSRecoveryInputErrorView.message)
      XCTAssertFalse(inputError.accessibilityLabel?.contains("zzzz") == true)
      XCTAssertEqual(inputError.messageLabel.textColor.resolvedColor(with: ui!.controller.traitCollection),
        IOSRecoveryStyle.error.resolvedColor(with: ui!.controller.traitCollection))
      XCTAssertEqual(inputError.iconView.tintColor.resolvedColor(with: ui!.controller.traitCollection),
        IOSRecoveryStyle.error.resolvedColor(with: ui!.controller.traitCollection))
      ui!.controller.view.layoutIfNeeded()
      XCTAssertEqual(inputError.iconView.bounds.size, CGSize(width: 16, height: 16))
      XCTAssertFalse(try XCTUnwrap(inputError.iconView.image).isSymbolImage)
      XCTAssertGreaterThanOrEqual(inputError.convert(inputError.bounds, to: ui!.controller.view).minY,
        input.convert(input.bounds, to: ui!.controller.view).maxY)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { ($0 as? UILabel)?.text }
        .contains("2 of 24 words entered · Word 3"), "The progress guidance stays distinct from the error")
      input.text = "aban"; input.sendActions(for: .editingChanged)
      XCTAssertTrue(inputError.isHidden, "Changing the entry clears the stale validation error")
      XCTAssertFalse(input.delegate?.textFieldShouldReturn?(input) ?? true)
      for _ in 0..<20 { try ui!.typeAndSubmit("abandon") }
      try nextState(["22", "23", "24"], progress: "23 of 24 words entered · Word 24", title: "Check your 24 words", enabled: false)
      input.text = "abandon"; input.sendActions(for: .editingChanged)
      try ui!.click("Check your 24 words")
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { ($0 as? UILabel)?.text }
        .contains("Check your 24 words"))
      try ui!.click("Restore wallet")
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { ($0 as? UILabel)?.text }
        .contains { $0.contains("don't form a valid Seed Phrase") })
      let blocked = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == "Fix a word to continue" })
      XCTAssertFalse(blocked.isEnabled)
      try ui!.activate("Word 24")
      input = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? UITextField }.first)
      XCTAssertTrue(input.isSecureTextEntry)
      try ui!.typeAndSubmit("art")
      XCTAssertEqual(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .first { $0.accessibilityLabel == "Word 24" }?.accessibilityValue, "art")
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == "Restore wallet" }?.isEnabled == true)
      XCTAssertFalse(NativeRecoveryTestUI.descendants(ui!.controller.view).contains { $0 is UITextField })
    }
    onMain { ui?.hide() }
    wait(for: [done], timeout: 8)
  }

  func testRestoreWalletStartScreenUsesApprovedCopyAndKeepsDraftAcrossReadonlyBack() throws {
    let shown = expectation(description: "wallet start shown")
    let done = expectation(description: "wallet start cancelled")
    let committer = ManualRecoveryCommitter()
    var ui: NativeRecoveryTestUI?
    try onMain {
      let controller = IOSRecoveryViewController(testMode: .restore,
        committer: committer, capture: { .safe }) { result in
          self.assertFailure(result, .cancelled); done.fulfill()
        }
      ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
    }
    defer { onMain { ui?.hide() } }
    wait(for: [shown], timeout: 8)
    try onMain {
      for _ in 0..<23 { try ui!.enter("abandon") }
      try ui!.enter("art")
      try ui!.click(IOSNativeCopy.restoreWallet)
      let labels = NativeRecoveryTestUI.descendants(ui!.controller.view).compactMap { ($0 as? UILabel)?.text }
      XCTAssertTrue(labels.contains(IOSNativeCopy.restoreWallet))
      XCTAssertTrue(labels.contains(IOSNativeCopy.walletStartTitle))
      XCTAssertTrue(labels.contains(IOSNativeCopy.walletStartBody))
      let unknown = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .compactMap { $0 as? IOSWalletStartChoiceControl }
        .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryWalletStartUnknown })
      XCTAssertTrue(unknown.isSelected)
      XCTAssertEqual(unknown.accessibilityValue, IOSNativeCopy.checked)
      try ui!.activate(IOSNativeCopy.walletStartMonthAndYear)
      let monthRow = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .compactMap { $0 as? IOSWalletStartMonthRow }.first)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(monthRow).compactMap { $0 as? UIImageView }
          .allSatisfy { $0.image?.isSymbolImage == false }, "New native controls use the approved Vault glyphs")
      try ui!.activate(IOSNativeCopy.walletStartUnknown)

      let back = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .compactMap { $0 as? UIButton }
        .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryWalletStartBack })
      back.sendActions(for: .touchUpInside)
      XCTAssertEqual(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .compactMap { $0 as? IOSSecretWordCell }.count, 24)
      try ui!.click(IOSNativeCopy.restoreWallet)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .compactMap { $0 as? UILabel }.contains { $0.text == IOSNativeCopy.walletStartTitle })

      try ui!.activate(IOSNativeCopy.walletStartBlockHeight)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .compactMap { ($0 as? UILabel)?.text }.contains(IOSNativeCopy.walletStartHeightHelp))
      let height = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .compactMap { $0 as? UITextField }.first)
      XCTAssertNil(height.textContentType)
      XCTAssertEqual(height.accessibilityLabel, IOSNativeCopy.walletStartBlockHeight)
      XCTAssertFalse(height.textDragInteraction?.isEnabled == true)
      height.text = "419200"
      height.selectedTextRange = height.textRange(
        from: height.beginningOfDocument, to: height.endOfDocument)
      XCTAssertFalse(height.canPerformAction(#selector(UITextField.copy(_:)), withSender: nil))
      XCTAssertFalse(height.canPerformAction(#selector(UITextField.cut(_:)), withSender: nil))
      XCTAssertFalse(height.canPerformAction(NSSelectorFromString("_share:"), withSender: nil))
      XCTAssertFalse(height.canPerformAction(NSSelectorFromString("_translate:"), withSender: nil))
      RunLoop.main.run(until: Date().addingTimeInterval(0.05))
      XCTAssertTrue(height.isFirstResponder)
      height.text = "419200"; height.sendActions(for: .editingChanged)
      let continueButton = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == IOSNativeCopy.walletStartContinue })
      XCTAssertTrue(continueButton.isEnabled)
      ui!.controller.view.layoutIfNeeded()
      let keyboardTop = ui!.controller.view.bounds.height - 300
      let keyboardFrame = ui!.controller.view.convert(
        CGRect(x: 0, y: keyboardTop, width: ui!.controller.view.bounds.width, height: 300),
        to: nil)
      ui!.controller.testApplyKeyboardFrame(keyboardFrame)
      let actionFrame = try XCTUnwrap(ui!.controller.testRestoreActionFrame)
      XCTAssertLessThanOrEqual(actionFrame.maxY, keyboardTop - 16,
        "The height keyboard must not cover Continue")
      let inputFrame = height.convert(height.bounds, to: ui!.controller.view)
      XCTAssertLessThanOrEqual(inputFrame.maxY, actionFrame.minY - 16,
        "The height field must remain visible above the pinned Continue action")
      ui!.controller.testApplyKeyboardFrame(nil)
      try ui!.activate(IOSNativeCopy.walletStartUnknown)
      try ui!.click(IOSNativeCopy.walletStartContinue)
      XCTAssertTrue(committer.restored)
    }
    onMain {
      ui?.controller.close()
      committer.cleanup?(.success(()))
      ui?.window.isHidden = true
    }
    wait(for: [done], timeout: 8)
  }

  func testRestoreWalletStartDisablesMonthChoiceBeforeSupportedFloor() throws {
    let shown = expectation(description: "wallet start shown")
    let done = expectation(description: "wallet start cancelled")
    let committer = ManualRecoveryCommitter()
    var ui: NativeRecoveryTestUI?
    try onMain {
      let controller = IOSRecoveryViewController(
        testMode: .restore,
        committer: committer,
        capture: { .safe },
        currentMonth: { 201709 }
      ) { result in
        self.assertFailure(result, .cancelled); done.fulfill()
      }
      ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
    }
    defer { onMain { ui?.hide() } }
    wait(for: [shown], timeout: 8)
    try onMain {
      for _ in 0..<23 { try ui!.enter("abandon") }
      try ui!.enter("art")
      try ui!.click(IOSNativeCopy.restoreWallet)
      let month = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui!.controller.view)
        .compactMap { $0 as? IOSWalletStartChoiceControl }
        .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryWalletStartMonth })
      XCTAssertFalse(month.isEnabled)
      XCTAssertFalse(month.isSelected)
      XCTAssertTrue(month.accessibilityTraits.contains(.notEnabled))
      XCTAssertFalse(month.accessibilityActivate())
    }
    onMain { ui?.controller.close() }
    wait(for: [done], timeout: 8)
  }

  func testWalletStartClockRollbackDisablesContinueWithoutDiscardingWords() throws {
    var currentMonth: UInt32 = 202611
    let shown = expectation(description: "restore shown")
    let done = expectation(description: "explicit close drained")
    let committer = ManualRecoveryCommitter()
    var ui: NativeRecoveryTestUI!
    try onMain {
      ui = try NativeRecoveryTestUI(IOSRecoveryViewController(
        testMode: .restore, committer: committer, capture: { .safe },
        currentMonth: { currentMonth }
      ) { result in
        self.assertFailure(result, .cancelled)
        done.fulfill()
      }, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      for _ in 0..<23 { try ui.enter("abandon") }
      try ui.enter("art")
      try ui.click(IOSNativeCopy.restoreWallet)
      try ui.activate(IOSNativeCopy.walletStartMonthAndYear)
      let row = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? IOSWalletStartMonthRow }.first)
      row.picker.select(month: 202303)
      row.confirmSelection()
      currentMonth = 202302
      let button = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? UIButton }
        .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryWalletStartContinue })
      XCTAssertTrue(button.isEnabled)
      button.sendActions(for: .touchUpInside)
      XCTAssertFalse(button.isEnabled)
      XCTAssertFalse(committer.restored)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view)
        .contains { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryScreen })
      let back = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? UIButton }
        .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryWalletStartBack })
      back.sendActions(for: .touchUpInside)
      XCTAssertEqual(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? IOSSecretWordCell }.count, 24)
      ui.controller.close()
    }
    wait(for: [done], timeout: 8)
    onMain { ui.window.isHidden = true }
  }

  func testFirstWalletStartContinueDeliversConfirmedMonthAndHeightToCommitter() throws {
    let cases: [(String, IOSWalletStartChoice)] = [
      ("month", .month(202303)),
      ("height", .height(419200)),
    ]
    for (mode, expected) in cases {
      let shown = expectation(description: "\(mode) restore shown")
      let done = expectation(description: "\(mode) explicit close drained")
      let committer = ManualRecoveryCommitter()
      var ui: NativeRecoveryTestUI!
      try onMain {
        ui = try NativeRecoveryTestUI(IOSRecoveryViewController(
          testMode: .restore, committer: committer, capture: { .safe }, currentMonth: { 202611 }
        ) { result in
          self.assertFailure(result, .cancelled)
          done.fulfill()
        }, shown: { shown.fulfill() })
      }
      wait(for: [shown], timeout: 8)
      try onMain {
        for _ in 0..<23 { try ui.enter("abandon") }
        try ui.enter("art")
        try ui.click(IOSNativeCopy.restoreWallet)
        if mode == "month" {
          try ui.activate(IOSNativeCopy.walletStartMonthAndYear)
          let row = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
            .compactMap { $0 as? IOSWalletStartMonthRow }.first)
          row.picker.select(month: 202303)
          row.confirmSelection()
        } else {
          try ui.activate(IOSNativeCopy.walletStartBlockHeight)
          let field = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
            .compactMap { $0 as? UITextField }.first)
          field.text = "419200"
          field.sendActions(for: .editingChanged)
        }
        try ui.click(IOSNativeCopy.walletStartContinue)
        XCTAssertEqual(committer.restoredWalletStarts, [expected])
        ui.controller.close()
        committer.cleanup?(.success(()))
      }
      wait(for: [done], timeout: 8)
      onMain { ui.window.isHidden = true }
    }
  }

  func testNativeWordGridAdaptsColumnsWithoutShrinkingTheWords() throws {
    XCTAssertEqual(IOSSecretWordGrid.columnCount(width: 342, fontScale: 1), 3)
    XCTAssertEqual(IOSSecretWordGrid.columnCount(width: 272, fontScale: 2), 1)
    XCTAssertEqual(IOSSecretWordGrid.columnCount(width: 342, fontScale: 1.4), 2)
    XCTAssertEqual(IOSSecretWordGrid.columnCount(width: 0, fontScale: 1), 1)
  }

  func testPublicCreateAndDiceGridDesignCaptures() throws {
    let profiles: [(String, CGFloat, CGFloat, UIUserInterfaceStyle, UIContentSizeCategory)] = [
      ("390-light", 390, 844, .light, .large), ("390-dark", 390, 844, .dark, .large),
      ("320-large-light", 320, 740, .light, .accessibilityExtraExtraLarge),
      ("320-large-dark", 320, 740, .dark, .accessibilityExtraExtraLarge),
    ]
    for (profile, width, height, style, category) in profiles {
      for mode in [IOSRecoverySession.Mode.create, .createDice] {
        let shown = expectation(description: profile + " public create adapter shown")
        let done = expectation(description: profile + " public create adapter cancelled")
        var ui: NativeRecoveryTestUI?
        try onMain {
          let native = RecoveryFaultNative(); native.publicDisplay = true
          let controller = IOSRecoveryViewController(testMode: mode, native: native,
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
          func capture(_ name: String) -> Bool {
            controller.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
            controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
            let cells = NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? IOSSecretWordCell }
            let publicWords = Dictionary(uniqueKeysWithValues: (1...24).map {
              (IOSNativeAccessibilityID.recoveryWord($0), $0 == 24 ? "art" : "abandon")
            })
            let roles = cells.compactMap { $0.accessibilityIdentifier }
            let publicRoles = Set(publicWords.keys)
            let allowed: Bool
            switch name {
            case "dice-base-grid":
              allowed = cells.count == 24 && Set(roles) == publicRoles &&
                cells.allSatisfy { cell in
                  guard let role = cell.accessibilityIdentifier, let word = publicWords[role] else { return false }
                  return cell.accessibilityValue == word
                }
            case "create-grid-1-12":
              let expected = Set((1...12).map(IOSNativeAccessibilityID.recoveryWord))
              allowed = cells.count == 12 && Set(roles) == expected &&
                cells.allSatisfy { cell in
                  guard let role = cell.accessibilityIdentifier, let word = publicWords[role] else { return false }
                  return cell.accessibilityValue == word
                }
            case "create-grid-13-24":
              let expected = Set((13...24).map(IOSNativeAccessibilityID.recoveryWord))
              allowed = cells.count == 12 && Set(roles) == expected &&
                cells.allSatisfy { cell in
                  guard let role = cell.accessibilityIdentifier, let word = publicWords[role] else { return false }
                  return cell.accessibilityValue == word
                }
            case "create-backup-challenge":
              let chips = NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? IOSRecoveryPositionChips }.first
              let input = NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UITextField }.first
              allowed = cells.isEmpty && chips?.accessibilityElementsHidden == true &&
                input?.text?.isEmpty == true && input?.inputAccessoryView == nil
            case "dice-entry":
              allowed = cells.isEmpty
            default:
              allowed = false
            }
            guard allowed else {
              controller.close(); XCTFail("Public display fixture did not match \(name); no screenshot retained"); return false
            }
            let attachment = XCTAttachment(data: ui!.captureVerifiedPublicFixture(),
              uniformTypeIdentifier: "public.png")
            attachment.name = "native-\(name)-\(profile).png"; attachment.lifetime = .keepAlways; add(attachment)
            return true
          }
          if mode == .create {
            guard capture("create-grid-1-12") else { return }
            try ui!.click(IOSNativeCopy.nextSeedPhrasePage)
            guard capture("create-grid-13-24") else { return }
            try ui!.click(IOSNativeCopy.wroteAllRecoveryWords)
            guard capture("create-backup-challenge") else { return }
          } else {
            guard capture("dice-base-grid") else { return }
            try ui!.click("I've written all 24 starting words")
            guard capture("dice-entry") else { return }
          }
        }
        wait(for: [done], timeout: 8)
      }
    }
  }

  func testPublicNativeRecoveryDesignCaptures() throws {
    let profiles: [(String, CGFloat, CGFloat, UIUserInterfaceStyle, UIContentSizeCategory)] = [
      ("390-light", 390, 844, .light, .large), ("390-dark", 390, 844, .dark, .large),
      ("320-large-light", 320, 740, .light, .accessibilityExtraExtraLarge),
      ("320-large-dark", 320, 740, .dark, .accessibilityExtraExtraLarge),
    ]
    for (profile, width, height, style, category) in profiles {
      let shown = expectation(description: profile + " restore shown")
      let done = expectation(description: profile + " restore cancelled")
      var ui: NativeRecoveryTestUI?
      try onMain {
        let controller = IOSRecoveryViewController(testMode: .restore,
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
        func capture(_ name: String) throws {
          controller.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
          controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
          let cells = NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? IOSSecretWordCell }
          let typing = ["empty", "invalid-word", "unique-prefix", "three-words", "before-word-24", "edit"].contains(name)
          XCTAssertEqual(cells.count, typing ? 0 : 24)
          for (position, cell) in cells.enumerated() {
            if let word = cell.accessibilityValue {
              XCTAssertEqual(word, position == 23 && name != "checksum-error" ? "art" : "abandon")
            }
          }
          let attachment = XCTAttachment(data: ui!.capture(), uniformTypeIdentifier: "public.png")
          attachment.name = "native-restore-\(profile)-\(name).png"; attachment.lifetime = .keepAlways; add(attachment)
          let grid = NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? IOSSecretWordGrid }.first
          XCTAssertEqual(grid == nil, typing)
          let scroll = try XCTUnwrap(NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UIScrollView }.first)
          let data = try JSONSerialization.data(withJSONObject: [
            "schema": "vault.native-word-grid-design.v1", "syntheticOnly": true,
            "surface": name, "profile": profile, "width": width, "height": height,
            "columns": grid?.columns ?? 0, "cells": cells.count,
            "scrollContentHeight": scroll.contentSize.height, "scrollViewportHeight": scroll.bounds.height,
            "safeTop": controller.view.safeAreaInsets.top, "safeBottom": controller.view.safeAreaInsets.bottom,
            "keyboardIncluded": false, "protectedReadInvoked": false,
          ], options: [.sortedKeys])
          let metrics = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
          metrics.name = "native-restore-\(profile)-\(name).json"; metrics.lifetime = .keepAlways; add(metrics)
        }
        try capture("empty")
        var input = try XCTUnwrap(NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UITextField }.first)
        input.text = "zzzz"; input.sendActions(for: .editingChanged)
        XCTAssertFalse(input.delegate?.textFieldShouldReturn?(input) ?? true)
        let inputError = try XCTUnwrap(NativeRecoveryTestUI.descendants(controller.view)
          .compactMap { $0 as? IOSRecoveryInputErrorView }.first)
        XCTAssertFalse(inputError.isHidden)
        try capture("invalid-word")
        input.text = "aban"; input.sendActions(for: .editingChanged)
        XCTAssertTrue(inputError.isHidden)
        try capture("unique-prefix")
        XCTAssertEqual(input.text, "aban")
        XCTAssertFalse(input.delegate?.textFieldShouldReturn?(input) ?? true)
        try ui!.typeAndSubmit("abandon"); try ui!.typeAndSubmit("abandon")
        try capture("three-words")
        for _ in 0..<20 { try ui!.typeAndSubmit("abandon") }
        try capture("before-word-24")
        try ui!.typeAndSubmit("abandon")
        try ui!.click("Restore wallet")
        try capture("checksum-error")
        try ui!.activate("Word 24")
        try ui!.typeAndSubmit("art")
        try capture("review")
        try ui!.activate("Word 2")
        input = try XCTUnwrap(NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UITextField }.first)
        XCTAssertTrue(input.isSecureTextEntry)
        try capture("edit")
        try ui!.click("Keep current word")
        try capture("review-after-edit")
        ui!.hide()
      }
      wait(for: [done], timeout: 8)
    }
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
      try ui!.activate("Word 2")
      try ui!.enter("abandon")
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
      (.createDice, false), (.createDice, true),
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
        } else if mode == .create && !screenshot {
          try ui.click(IOSNativeCopy.wroteAllRecoveryWords)
        }
        XCTAssertTrue(disabled, "The visible confirmation and restore review keep the same wake owner")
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
  func testInitialWalletStartKeepsWakeThroughWordReviewAndReleasesOnInterruption() throws {
    let shown = expectation(description: "restore shown")
    let done = expectation(description: "background interruption drained")
    var disabled = false
    var ui: NativeRecoveryTestUI!
    try onMain {
      let idle = IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 })
      ui = try NativeRecoveryTestUI(IOSRecoveryViewController(
        testMode: .restore, committer: ManualRecoveryCommitter(), capture: { .safe }, idle: idle
      ) { result in
        self.assertFailure(result, .recoveryInterrupted)
        XCTAssertFalse(disabled, "Terminal recovery delivery must release the wake lease")
        done.fulfill()
      }, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      for _ in 0..<23 { try ui.enter("abandon") }
      try ui.enter("art")
      XCTAssertTrue(disabled)
      try ui.click(IOSNativeCopy.restoreWallet)
      XCTAssertTrue(disabled, "The initial wallet-start choice keeps the recovery wake lease")
      let back = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? UIButton }
        .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryWalletStartBack })
      back.sendActions(for: .touchUpInside)
      XCTAssertTrue(disabled)
      try ui.click(IOSNativeCopy.restoreWallet)
      XCTAssertTrue(disabled, "Returning to wallet start keeps the same recovery wake lease")
      ui.controller.interrupt()
      XCTAssertFalse(disabled, "Interrupting wallet start must release the wake lease")
    }
    wait(for: [done], timeout: 8)
    onMain { ui.window.isHidden = true }
  }

  func testRestorePasscodeBackReturnsToWalletStartChoiceBeforeResumingSameDeadline() throws {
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
        XCTAssertFalse(disabled, "Terminal recovery delivery must release the wake lease")
        done.fulfill()
      }, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      try ui.restoreAndConfirm()
      let exactDeadline = try XCTUnwrap(committer.deadline)
      XCTAssertFalse(disabled, "Passcode entry is outside the recovery wake lease")
      committer.passcodeBackHandler?()
      XCTAssertTrue(disabled, "PIN back to wallet start must reacquire the recovery wake lease")

      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view)
        .contains { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryWalletStartUnknown })
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { ($0 as? UILabel)?.text }.contains(IOSNativeCopy.walletStartTitle))
      XCTAssertTrue(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? IOSSecretWordCell }.isEmpty)

      try ui.activate(IOSNativeCopy.walletStartBlockHeight)
      let height = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? UITextField }.first)
      height.text = "419200"
      height.sendActions(for: .editingChanged)
      try ui.click(IOSNativeCopy.walletStartContinue)
      XCTAssertFalse(disabled, "Resuming passcode entry must release the recovery wake lease")
      XCTAssertEqual(committer.passcodeResumeCount, 1)
      XCTAssertEqual(committer.restoredWalletStarts, [.none, .height(419200)])
      XCTAssertEqual(committer.deadline, exactDeadline,
        "Changing the choice step must not replace or extend the admitted recovery owner")
      ui.controller.close()
      XCTAssertFalse(disabled)
      XCTAssertEqual(committer.cancels, 1)
      committer.cleanup?(.success(()))
    }
    wait(for: [done], timeout: 8)
    onMain { ui.window.isHidden = true }
  }

  func testPasscodeBackShowsAllExactDraftWordsAndResumesSameDeadline() throws {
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
      XCTAssertTrue(disabled, "The wallet-start choice keeps the recovery wake lease")
      let back = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? UIButton }
        .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryWalletStartBack })
      back.sendActions(for: .touchUpInside)
      XCTAssertTrue(disabled, "Back to the exact words must reacquire the secret wake lease")
      XCTAssertFalse(ui.controller.testShieldVisible)
      let cells = NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? IOSSecretWordCell }
      XCTAssertEqual(cells.count, 24)
      let cellsByIdentifier = Dictionary(uniqueKeysWithValues: cells.compactMap { cell in
        cell.accessibilityIdentifier.map { ($0, cell) }
      })
      let values = (1...24).map { position in
        cellsByIdentifier[IOSNativeAccessibilityID.recoveryWord(position)]?.accessibilityValue
      }
      XCTAssertEqual(values.compactMap { $0 }, Array(repeating: "abandon", count: 23) + ["art"])
      try ui.click(IOSNativeCopy.restoreWallet)
      XCTAssertTrue(disabled, "Returning from words to wallet start keeps the wake lease")
      try ui.click(IOSNativeCopy.walletStartContinue)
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
      let back = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? UIButton }
        .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryWalletStartBack })
      back.sendActions(for: .touchUpInside)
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
      let back = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? UIButton }
        .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryWalletStartBack })
      back.sendActions(for: .touchUpInside)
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

  func testDiceEntryScreenshotDoesNotInventExposureOrCancelItsDraft() throws {
    let shown = expectation(description: "dice controls shown"), done = expectation(description: "explicit close")
    let native = RecoveryFaultNative(); native.publicDisplay = true
    var ui: NativeRecoveryTestUI!
    try onMain {
      ui = try NativeRecoveryTestUI(IOSRecoveryViewController(testMode: .createDice, native: native,
        committer: ManualRecoveryCommitter(), capture: { .safe }) { result in
          self.assertFailure(result, .cancelled); done.fulfill()
        }, shown: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    try onMain {
      try ui.click(IOSNativeCopy.wroteAllStartingWords)
      let face = try XCTUnwrap(NativeRecoveryTestUI.descendants(ui.controller.view)
        .compactMap { $0 as? UIButton }
        .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryDiceFace(2) })
      XCTAssertEqual(face.accessibilityLabel, IOSNativeCopy.diceFace(2))
      XCTAssertTrue(face.isEnabled)
      face.sendActions(for: .touchUpInside)
      let labelsBefore = NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { ($0 as? UILabel)?.text }
      ui.controller.testScreenshotTaken()
      XCTAssertFalse(ui.controller.testShieldVisible)
      XCTAssertEqual(native.aborts, 0)
      XCTAssertEqual(NativeRecoveryTestUI.descendants(ui.controller.view).compactMap { ($0 as? UILabel)?.text }, labelsBefore)
      try ui.click(IOSNativeCopy.undoLastRoll)
      ui.controller.close()
    }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(native.aborts, 1)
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
