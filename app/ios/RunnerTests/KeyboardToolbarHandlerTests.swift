import Flutter
import XCTest
import UIKit

@testable import Runner

@MainActor
final class VaultKeyboardToolbarHandlerTests: XCTestCase {
  func testSecretInputIsPreparedBeforeBecomingFirstResponder() throws {
    let fixture = KeyboardToolbarFixture()
    let input = KeyboardToolbarSecretInput()
    input.isSecureTextEntry = true
    input.textContentType = .password
    fixture.view.addSubview(input)
    XCTAssertEqual(input.textContentType, .password)
    fixture.messenger.prepareSecretInput()
    XCTAssertEqual(input.textContentType, .oneTimeCode)
    XCTAssertFalse(input.isFirstResponder)
    input.simulatesFirstResponder = true
    fixture.messenger.update(visible: false, hideAccessories: true)
    fixture.notifications.post(name: UIResponder.keyboardDidShowNotification, object: nil)
    XCTAssertEqual(input.textContentType, .oneTimeCode)
    XCTAssertTrue(input.isSecureTextEntry)
    XCTAssertNil(fixture.button)
    fixture.messenger.update(visible: true, hideAccessories: true)
    XCTAssertNil(fixture.button, "A stale show cannot add a control above a focused secure input")
    XCTAssertEqual(input.reloads, 0, "Preparation must not reload an already visible keyboard")
    fixture.messenger.prepareSecretInput()
    fixture.notifications.post(name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
    XCTAssertEqual(input.reloads, 0)
  }

  func testPreparationIncludesUnfocusedSecureInputAndLeavesOrdinaryInputUnchanged() {
    let fixture = KeyboardToolbarFixture()
    let ordinary = KeyboardToolbarSecretInput(), inactive = KeyboardToolbarSecretInput()
    ordinary.simulatesFirstResponder = true
    ordinary.textContentType = .username
    inactive.isSecureTextEntry = true
    inactive.textContentType = .password
    fixture.view.addSubview(ordinary); fixture.view.addSubview(inactive)
    fixture.messenger.prepareSecretInput()
    XCTAssertEqual(ordinary.textContentType, .username)
    XCTAssertEqual(inactive.textContentType, .oneTimeCode)
    XCTAssertEqual(ordinary.reloads + inactive.reloads, 0)
    XCTAssertNil(fixture.button)
  }

  func testDefaultAppPasswordKeepsItsContentTypeAndDismissControl() throws {
    let fixture = KeyboardToolbarFixture()
    let input = KeyboardToolbarSecretInput()
    input.isSecureTextEntry = true
    input.textContentType = .password
    input.simulatesFirstResponder = true
    fixture.view.addSubview(input)
    fixture.messenger.update(visible: true)
    XCTAssertEqual(input.textContentType, .password)
    XCTAssertEqual(input.reloads, 0)
    XCTAssertFalse(try XCTUnwrap(fixture.button).isHidden)
  }

  func testReplacementClientIsPreparedWhileOutgoingResponderIsStillPresent() {
    let fixture = KeyboardToolbarFixture()
    let primary = KeyboardToolbarSecretInput(), confirmation = KeyboardToolbarSecretInput()
    primary.isSecureTextEntry = true
    confirmation.isSecureTextEntry = true
    fixture.view.addSubview(primary)
    fixture.messenger.prepareSecretInput()
    primary.simulatesFirstResponder = true
    fixture.messenger.update(visible: false, hideAccessories: true)
    XCTAssertEqual(primary.textContentType, .oneTimeCode)
    XCTAssertNotEqual(confirmation.textContentType, .oneTimeCode)
    fixture.view.addSubview(confirmation)
    fixture.messenger.prepareSecretInput()
    XCTAssertEqual(confirmation.textContentType, .oneTimeCode)
    XCTAssertFalse(confirmation.isFirstResponder)
    XCTAssertTrue(primary.isFirstResponder)
    fixture.messenger.update(visible: true, hideAccessories: true)
    XCTAssertNil(fixture.button)
  }

  func testPreparationFailsClosedWithoutAHostOrSupportedSecureInput() {
    let unavailable = KeyboardToolbarFixture(hostAvailable: { false })
    XCTAssertFalse(unavailable.messenger.prepareSecretInput())
    let fixture = KeyboardToolbarFixture()
    XCTAssertFalse(fixture.messenger.prepareSecretInput())
    let outgoing = KeyboardToolbarSecretInput(), incoming = KeyboardToolbarSecretInput()
    outgoing.isSecureTextEntry = true; outgoing.textContentType = .oneTimeCode
    incoming.isSecureTextEntry = true; incoming.allowsContentTypeSetter = false
    fixture.view.addSubview(outgoing); fixture.view.addSubview(incoming)
    XCTAssertFalse(fixture.messenger.prepareSecretInput(),
      "An outgoing prepared view must not hide a replacement's failed preparation")
    XCTAssertNotEqual(incoming.textContentType, .oneTimeCode)
  }

  func testRequestWithoutKeyboard() {
    let fixture = KeyboardToolbarFixture(keyboardPresent: false)
    fixture.view.layoutIfNeeded()
    fixture.messenger.update(visible: true)
    XCTAssertTrue(fixture.button?.isHidden != false)
  }

  func testStaleRequestAfterHide() {
    let fixture = KeyboardToolbarFixture()
    fixture.messenger.update(visible: true)
    fixture.notifications.post(name: UIResponder.keyboardWillHideNotification, object: nil)
    fixture.messenger.update(visible: true, dark: true)
    XCTAssertTrue(fixture.button?.isHidden != false)
  }

  func testStaleShowAfterGeometryCollapses() throws {
    let fixture = KeyboardToolbarFixture()
    fixture.messenger.update(visible: true)
    let button = try XCTUnwrap(fixture.button)
    fixture.geometry.frame = .zero
    fixture.notifications.post(name: UIResponder.keyboardDidShowNotification, object: nil)
    fixture.notifications.post(name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
    XCTAssertTrue(button.isHidden)
  }

  func testGuideLayoutChanges() async throws {
    let fixture = KeyboardToolbarFixture()
    fixture.messenger.update(visible: true)
    let button = try XCTUnwrap(fixture.button)
    fixture.geometry.frame = CGRect(x: 0, y: 852, width: 393, height: 0)
    fixture.layout()
    await fixture.drain()
    XCTAssertTrue(button.isHidden)
    fixture.geometry.frame = CGRect(x: 0, y: 552, width: 393, height: 300)
    fixture.layout()
    await fixture.drain()
    XCTAssertTrue(!button.isHidden)
  }

  func testForeignKeyboard() throws {
    let fixture = KeyboardToolbarFixture()
    fixture.messenger.update(visible: true)
    let button = try XCTUnwrap(fixture.button)
    fixture.notifications.post(name: UIResponder.keyboardWillHideNotification, object: nil)
    fixture.notifications.post(name: UIResponder.keyboardDidShowNotification, object: nil,
      userInfo: [UIResponder.keyboardIsLocalUserInfoKey: false])
    XCTAssertTrue(button.isHidden)
    fixture.notifications.post(name: UIResponder.keyboardDidShowNotification, object: nil,
      userInfo: [UIResponder.keyboardIsLocalUserInfoKey: true])
    XCTAssertTrue(!button.isHidden)
  }

  func testGeometryPolicy() {
    let bounds = CGRect(x: 0, y: 0, width: 951, height: 669)
    let safe = CGRect(x: 0, y: 0, width: 867, height: 635)
    XCTAssertTrue(VaultKeyboardToolbarHandler.hasDockedKeyboard(
      CGRect(x: 0, y: 405, width: 951, height: 264), bounds: bounds, safeArea: safe))
    for frame in [CGRect.zero, CGRect(x: 0, y: 635, width: 951, height: 34),
                  CGRect(x: 100, y: 300, width: 300, height: 200),
                  CGRect(x: 0, y: 700, width: 951, height: 200),
                  CGRect(x: 1000, y: 405, width: 300, height: 264), CGRect.infinite] {
      XCTAssertTrue(!VaultKeyboardToolbarHandler.hasDockedKeyboard(frame, bounds: bounds, safeArea: safe))
    }
  }

  func testBottomInsetExcludesFloatingHardwareSafeAreaAndInvalidGeometry() {
    let view = KeyboardInsetTestView(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
    XCTAssertEqual(VaultKeyboardToolbarHandler.dockedBottomInset(
      CGRect(x: 0, y: 552, width: 393, height: 300), in: view), 300)
    XCTAssertEqual(VaultKeyboardToolbarHandler.dockedBottomInset(
      CGRect(x: 0, y: -10, width: 393, height: 862), in: view), 852)
    for frame in [CGRect.zero, CGRect(x: 0, y: 852, width: 393, height: 300),
                  CGRect(x: 0, y: 818, width: 393, height: 34),
                  CGRect(x: 50, y: 552, width: 300, height: 300),
                  CGRect(x: 0, y: 400, width: 393, height: 300),
                  CGRect.infinite, CGRect(x: CGFloat.nan, y: 0, width: 393, height: 300)] {
      XCTAssertEqual(VaultKeyboardToolbarHandler.dockedBottomInset(frame, in: view), 0)
    }
  }

  func testKeyboardFrameConvertsScreenCoordinatesAndReportsHideWithoutToolbarRequest() async throws {
    let fixture = KeyboardToolbarFixture()
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive })
    let previous = scene.windows.first { $0.isKeyWindow }
    let window = UIWindow(windowScene: scene), root = UIViewController()
    window.rootViewController = root; window.makeKeyAndVisible(); root.loadViewIfNeeded()
    fixture.view.frame = CGRect(x: 20, y: 40, width: 300, height: 500)
    root.view.addSubview(fixture.view)
    defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
    let begin = CGRect(x: 0, y: 500, width: 300, height: 200)
    let end = CGRect(x: 0, y: 300, width: 300, height: 200)
    func post(_ start: CGRect, _ finish: CGRect, local: Bool = true) {
      fixture.notifications.post(name: UIResponder.keyboardWillChangeFrameNotification, object: window.screen,
        userInfo: [UIResponder.keyboardFrameBeginUserInfoKey: NSValue(cgRect: fixture.view.convert(start, to: window.screen.coordinateSpace)),
                   UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: fixture.view.convert(finish, to: window.screen.coordinateSpace)),
                   UIResponder.keyboardIsLocalUserInfoKey: local])
    }
    post(begin, end)
    XCTAssertEqual(fixture.messenger.keyboardFrames.last?["startInset"], 0)
    XCTAssertEqual(fixture.messenger.keyboardFrames.last?["endInset"], 200)
    XCTAssertNil(fixture.button)
    post(end, begin)
    XCTAssertEqual(fixture.messenger.keyboardFrames.last?["startInset"], 200)
    XCTAssertEqual(fixture.messenger.keyboardFrames.last?["endInset"], 0)
    let count = fixture.messenger.keyboardFrames.count
    post(begin, end, local: false)
    XCTAssertEqual(fixture.messenger.keyboardFrames.count, count)
    await fixture.drain()
  }

  func testAttachRepliesBeforeAsynchronousCurrentGeometryAndReattachReadsAgain() async throws {
    let fixture = KeyboardToolbarFixture()
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive })
    let previous = scene.windows.first { $0.isKeyWindow }
    let window = UIWindow(windowScene: scene), root = UIViewController()
    root.view = fixture.view; window.rootViewController = root
    window.makeKeyAndVisible(); window.layoutIfNeeded()
    defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
    fixture.geometry.frame = CGRect(x: 0, y: fixture.view.bounds.maxY - 200,
      width: fixture.view.bounds.width, height: 200)
    var replies = 0
    fixture.messenger.attachKeyboardFrame { replies += 1 }
    XCTAssertEqual(replies, 1)
    XCTAssertTrue(fixture.messenger.keyboardFrames.isEmpty)
    await fixture.drain()
    XCTAssertEqual(fixture.messenger.keyboardFrames.last, ["startInset": 200, "endInset": 200])
    fixture.geometry.frame = .zero
    fixture.messenger.attachKeyboardFrame { replies += 1 }
    XCTAssertEqual(replies, 2)
    XCTAssertEqual(fixture.messenger.keyboardFrames.count, 1)
    await fixture.drain()
    XCTAssertEqual(fixture.messenger.keyboardFrames.last, ["startInset": 0, "endInset": 0])
  }

  func testKeyboardReplacement() throws {
    let fixture = KeyboardToolbarFixture()
    fixture.messenger.update(visible: true, dark: true)
    let button = try XCTUnwrap(fixture.button)
    XCTAssertTrue(!button.isHidden)

    fixture.notifications.post(name: UIResponder.keyboardWillHideNotification, object: nil)
    XCTAssertTrue(button.isHidden)
    fixture.notifications.post(name: UIResponder.keyboardDidShowNotification, object: nil)

    XCTAssertTrue(!button.isHidden)
    XCTAssertTrue(button.overrideUserInterfaceStyle == .dark)
    XCTAssertTrue(fixture.button === button)
  }

  func testExplicitHide() throws {
    let fixture = KeyboardToolbarFixture()
    fixture.messenger.update(visible: true)
    let button = try XCTUnwrap(fixture.button)
    fixture.messenger.update(visible: false)
    fixture.notifications.post(name: UIResponder.keyboardWillHideNotification, object: nil)
    fixture.notifications.post(name: UIResponder.keyboardDidShowNotification, object: nil)
    XCTAssertTrue(button.isHidden)
  }

  func testShowBeforeRequest() throws {
    let fixture = KeyboardToolbarFixture()
    fixture.notifications.post(name: UIResponder.keyboardDidShowNotification, object: nil)
    XCTAssertTrue(fixture.button == nil)
    fixture.messenger.update(visible: true)
    let button = try XCTUnwrap(fixture.button)
    XCTAssertTrue(!button.isHidden)
  }

  func testLateShowAfterDismissal() throws {
    let fixture = KeyboardToolbarFixture()
    fixture.messenger.update(visible: true)
    let button = try XCTUnwrap(fixture.button)
    button.sendActions(for: .touchUpInside)
    XCTAssertTrue(button.isHidden)
    fixture.notifications.post(name: UIResponder.keyboardDidShowNotification, object: nil)
    XCTAssertTrue(button.isHidden)
    XCTAssertTrue(fixture.messenger.outgoingMethods.filter { $0 == "dismiss" } == ["dismiss"])
  }

  func testUnavailableHost() throws {
    var hostAvailable = true
    let fixture = KeyboardToolbarFixture(hostAvailable: { hostAvailable })
    fixture.messenger.update(visible: true)
    let button = try XCTUnwrap(fixture.button)
    hostAvailable = false
    fixture.notifications.post(name: UIApplication.willResignActiveNotification, object: nil)
    fixture.notifications.post(name: UIResponder.keyboardDidShowNotification, object: nil)
    XCTAssertTrue(button.isHidden)
    hostAvailable = true
    fixture.notifications.post(name: UIResponder.keyboardDidShowNotification, object: nil)
    XCTAssertTrue(!button.isHidden)
  }
  func testDoneNeverEndsNativeEditingOrSubmitsInput() throws {
    let fixture = KeyboardToolbarFixture()
    fixture.messenger.update(visible: true)
    let button = try XCTUnwrap(fixture.button)
    button.sendActions(for: .touchUpInside)
    XCTAssertTrue(button.isHidden)
    XCTAssertEqual(fixture.view.endEditingCalls, 0)
    XCTAssertEqual(fixture.messenger.outgoingMethods.filter { $0 == "dismiss" }, ["dismiss"])
  }

  func testResignActiveFencesAStaleFlutterRequest() throws {
    let fixture = KeyboardToolbarFixture()
    fixture.messenger.update(visible: true)
    let button = try XCTUnwrap(fixture.button)
    fixture.notifications.post(name: UIApplication.willResignActiveNotification, object: nil)
    fixture.messenger.update(visible: true)
    XCTAssertTrue(button.isHidden)
  }

  func testAccessibilityProjectionUsesOnlyActualVisibleControlGeometry() async throws {
    let fixture = KeyboardToolbarFixture()
    fixture.messenger.update(visible: true)
    let button = try XCTUnwrap(fixture.button)
    XCTAssertFalse(button.isAccessibilityElement)
    XCTAssertEqual((fixture.messenger.outgoingCalls.last?.arguments as? [String: Any])?["visible"] as? Bool,
      false, "A synthetic keyboard hint cannot expose an offscreen control in an unattached host")
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive })
    let previous = scene.windows.first { $0.isKeyWindow }
    let window = UIWindow(windowScene: scene), root = UIViewController()
    root.view = fixture.view; window.rootViewController = root
    window.makeKeyAndVisible(); window.layoutIfNeeded(); fixture.view.layoutIfNeeded()
    defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
    await fixture.drain()
    window.layoutIfNeeded(); fixture.view.layoutIfNeeded()
    // The window sizes its root view to the actual Simulator screen. Keep the
    // synthetic docked keyboard in that host's coordinates after attachment.
    let bounds = fixture.view.bounds, keyboardHeight = fixture.geometry.frame.height
    fixture.geometry.frame = CGRect(
      x: bounds.minX, y: bounds.maxY - keyboardHeight,
      width: bounds.width, height: keyboardHeight)
    fixture.messenger.update(visible: true)
    let fields = try XCTUnwrap(fixture.messenger.outgoingCalls.last?.arguments as? [String: Any])
    XCTAssertEqual(Set(fields.keys), ["visible", "left", "top", "width", "height"])
    XCTAssertEqual(fields["visible"] as? Bool, true)
    XCTAssertEqual(fields["left"] as? Double, Double(button.frame.minX))
    XCTAssertEqual(fields["top"] as? Double, Double(button.frame.minY))
    XCTAssertEqual(fields["width"] as? Double, 48)
    XCTAssertEqual(fields["height"] as? Double, 48)
    let count = fixture.messenger.outgoingCalls.count
    fixture.notifications.post(name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
    XCTAssertEqual(fixture.messenger.outgoingCalls.count, count)
    fixture.notifications.post(name: UIResponder.keyboardWillHideNotification, object: nil)
    let hidden = try XCTUnwrap(fixture.messenger.outgoingCalls.last?.arguments as? [String: Any])
    XCTAssertEqual(Set(hidden.keys), ["visible"])
    XCTAssertEqual(hidden["visible"] as? Bool, false)
  }

  func testSuspendedNativeWordParentAllowsOnlyTheFlutterHostControl() async throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive })
    let previous = scene.windows.first { $0.isKeyWindow }
    let root = UIViewController(), parent = KeyboardToolbarNativeParent()
    let window = UIWindow(windowScene: scene)
    window.rootViewController = root; window.makeKeyAndVisible()
    root.loadViewIfNeeded(); window.layoutIfNeeded()
    defer {
      root.dismiss(animated: false)
      window.isHidden = true; window.rootViewController = nil; previous?.makeKey()
    }
    parent.modalPresentationStyle = .overFullScreen
    await withCheckedContinuation { continuation in
      root.present(parent, animated: false) { continuation.resume() }
    }
    let container = try XCTUnwrap(parent.presentationController?.containerView)
    let notifications = NotificationCenter(), messenger = KeyboardToolbarMessenger()
    let handler = VaultKeyboardToolbarHandler(messenger: messenger, notificationCenter: notifications,
      hostViewProvider: { VaultKeyboardToolbarHandler.flutterHostView(root) },
      keyboardFrame: { view in CGRect(x: 0, y: view.bounds.height - 300,
        width: view.bounds.width, height: 300) })
    defer { withExtendedLifetime(handler) {} }
    messenger.update(visible: true)
    XCTAssertNil(root.view.subviews.compactMap { $0 as? UIButton }.first)
    parent.view.isHidden = true; parent.view.isUserInteractionEnabled = false
    container.isHidden = true; container.isUserInteractionEnabled = false
    container.accessibilityElementsHidden = true
    notifications.post(name: UIResponder.keyboardDidShowNotification, object: nil)
    let button = try XCTUnwrap(root.view.subviews.compactMap { $0 as? UIButton }.first)
    XCTAssertFalse(button.isHidden)
    XCTAssertTrue(root.presentedViewController === parent)
    parent.view.isHidden = false; container.isHidden = false
    notifications.post(name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
    XCTAssertTrue(button.isHidden, "The native word successor never receives a Flutter dismiss control")
  }

}

@MainActor
private final class KeyboardToolbarFixture {
  let messenger = KeyboardToolbarMessenger()
  let notifications = NotificationCenter()
  let view = KeyboardToolbarHostView(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
  private let handler: VaultKeyboardToolbarHandler
  let geometry = KeyboardToolbarTestGeometry()

  init(keyboardPresent: Bool = true, hostAvailable: @escaping () -> Bool = { true }) {
    let view = self.view
    let geometry = self.geometry
    if !keyboardPresent { geometry.frame = .zero }
    handler = VaultKeyboardToolbarHandler(
      messenger: messenger, notificationCenter: notifications,
      hostViewProvider: { hostAvailable() ? view : nil },
      keyboardFrame: { _ in geometry.frame }
    )
  }

  func layout() {
    view.subviews.filter { !($0 is UIButton) }.forEach { $0.setNeedsLayout(); $0.layoutIfNeeded() }
  }
  func drain() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
  }

  var button: UIButton? {
    view.subviews.compactMap { $0 as? UIButton }.first {
      $0.accessibilityIdentifier == "vault.keyboard.dismiss"
    }
  }
}

private final class KeyboardToolbarTestGeometry {
  var frame = CGRect(x: 0, y: 552, width: 393, height: 300)
}

private final class KeyboardToolbarMessenger: NSObject, FlutterBinaryMessenger {
  private var handler: FlutterBinaryMessageHandler?
  private let codec = FlutterStandardMethodCodec.sharedInstance()
  var outgoingMethods: [String] = []
  var outgoingCalls: [FlutterMethodCall] = []

  var keyboardFrames: [[String: Double]] {
    outgoingCalls.filter { $0.method == "keyboardFrame" }.compactMap { $0.arguments as? [String: Double] }
  }

  func attachKeyboardFrame(replied: @escaping () -> Void) {
    handler?(codec.encode(FlutterMethodCall(methodName: "attachKeyboardFrame", arguments: nil)), { _ in replied() })
  }

  @discardableResult
  func prepareSecretInput() -> Bool {
    var accepted = false
    handler?(codec.encode(FlutterMethodCall(methodName: "prepareSecretInput", arguments: nil)), {
      // StandardMethodCodec's success envelope starts with zero.
      accepted = $0?.first == 0
    })
    return accepted
  }

  func update(visible: Bool, dark: Bool = false, hideAccessories: Bool = false) {
    let call = FlutterMethodCall(methodName: "update", arguments: [
      "visible": visible, "dark": dark, "hideAccessories": hideAccessories])
    handler?(codec.encode(call), { _ in })
  }

  func send(onChannel channel: String, message: Data?) {
    if let message { let call = codec.decodeMethodCall(message); outgoingMethods.append(call.method); outgoingCalls.append(call) }
  }

  func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply?) {
    send(onChannel: channel, message: message)
    callback?(nil)
  }

  func setMessageHandlerOnChannel(
    _ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler?
  ) -> FlutterBinaryMessengerConnection {
    self.handler = handler
    return 1
  }

  func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {
    handler = nil
  }
}

@MainActor
private final class KeyboardToolbarSecretInput: UITextField {
  var simulatesFirstResponder = false
  var allowsContentTypeSetter = true
  var reloads = 0
  override func responds(to selector: Selector!) -> Bool {
    if selector == #selector(setter: UITextInputTraits.textContentType), !allowsContentTypeSetter { return false }
    return super.responds(to: selector)
  }
  override var isFirstResponder: Bool { simulatesFirstResponder }
  override func reloadInputViews() { reloads += 1 }
}

private final class KeyboardToolbarHostView: UIView {
  var endEditingCalls = 0
  override func endEditing(_ force: Bool) -> Bool { endEditingCalls += 1; return true }
}

private final class KeyboardInsetTestView: UIView {
  override var safeAreaInsets: UIEdgeInsets { UIEdgeInsets(top: 0, left: 0, bottom: 34, right: 0) }
}

private final class KeyboardToolbarNativeParent: UIViewController, IOSCredentialNativeParent {
  var credentialSuccessorIsCurrent: Bool { true }
  func suspendForCredential() throws {}
  func prepareCredentialSuccessor() -> Bool { true }
  func resumeAfterCredential() {}
}
