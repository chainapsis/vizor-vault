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
    fixture.notifications.post(name: UIResponder.keyboardDidShowNotification, object: nil)
    XCTAssertEqual(input.textContentType, .oneTimeCode)
    XCTAssertTrue(input.isSecureTextEntry)
    XCTAssertNil(fixture.button)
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

  func testReplacementClientIsPreparedWhileOutgoingResponderIsStillPresent() {
    let fixture = KeyboardToolbarFixture()
    let primary = KeyboardToolbarSecretInput(), confirmation = KeyboardToolbarSecretInput()
    primary.isSecureTextEntry = true
    confirmation.isSecureTextEntry = true
    fixture.view.addSubview(primary)
    fixture.messenger.prepareSecretInput()
    primary.simulatesFirstResponder = true
    XCTAssertEqual(primary.textContentType, .oneTimeCode)
    XCTAssertNotEqual(confirmation.textContentType, .oneTimeCode)
    fixture.view.addSubview(confirmation)
    fixture.messenger.prepareSecretInput()
    XCTAssertEqual(confirmation.textContentType, .oneTimeCode)
    XCTAssertFalse(confirmation.isFirstResponder)
    XCTAssertTrue(primary.isFirstResponder)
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

  func testKeyboardMethodsRejectArgumentsWithoutPreparingOrReporting() async {
    let fixture = KeyboardToolbarFixture()
    let input = KeyboardToolbarSecretInput()
    input.isSecureTextEntry = true; input.textContentType = .password
    fixture.view.addSubview(input)
    for method in ["prepareSecretInput", "attachKeyboardFrame"] {
      fixture.messenger.invoke(method, arguments: ["unexpected": true])
    }
    await fixture.drain()
    XCTAssertEqual(input.textContentType, .password)
    XCTAssertEqual(input.reloads, 0)
    XCTAssertTrue(fixture.messenger.outgoingCalls.isEmpty)
  }

  func testSuspendedNativeParentAllowsOnlyTheActiveFlutterHost() async throws {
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
    XCTAssertNil(VaultKeyboardToolbarHandler.flutterHostView(root))
    parent.view.isHidden = true; parent.view.isUserInteractionEnabled = false
    container.isHidden = true; container.isUserInteractionEnabled = false
    container.accessibilityElementsHidden = true
    XCTAssertTrue(VaultKeyboardToolbarHandler.flutterHostView(root) === root.view)
    parent.view.isHidden = false
    XCTAssertNil(VaultKeyboardToolbarHandler.flutterHostView(root))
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

  func testFlutterTextInputViewBlocksCopyCutAndSelectAllMenuExport() throws {
    XCTAssertTrue(VaultTextExportGuard.installed)
    let cls: AnyClass = try XCTUnwrap(NSClassFromString("FlutterTextInputView"))
    let initSelector = NSSelectorFromString("initWithOwner:")
    let method = try XCTUnwrap(class_getInstanceMethod(cls, initSelector))
    typealias InitWithOwner = @convention(c) (AnyObject, Selector, AnyObject?) -> Unmanaged<UIView>?
    let initFn = unsafeBitCast(method_getImplementation(method), to: InitWithOwner.self)
    let raw = try XCTUnwrap((cls as? NSObject.Type)?.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue())
    let input = try XCTUnwrap(initFn(raw, initSelector, nil)?.takeRetainedValue())
    let textInput = try XCTUnwrap(input as? (UIView & UITextInput))
    textInput.configureIfSupported()
    textInput.insertText("한글패스프레이즈")
    if let range = textInput.textRange(from: textInput.beginningOfDocument, to: textInput.endOfDocument) {
      textInput.selectedTextRange = range
    }
    let previous = UIPasteboard.general.string
    defer { UIPasteboard.general.string = previous }
    UIPasteboard.general.string = "sentinel"
    XCTAssertFalse(input.canPerformAction(#selector(UIResponderStandardEditActions.copy(_:)), withSender: nil))
    XCTAssertFalse(input.canPerformAction(#selector(UIResponderStandardEditActions.cut(_:)), withSender: nil))
    XCTAssertFalse(input.canPerformAction(#selector(UIResponderStandardEditActions.selectAll(_:)), withSender: nil))
    input.perform(#selector(UIResponderStandardEditActions.copy(_:)), with: nil)
    input.perform(#selector(UIResponderStandardEditActions.cut(_:)), with: nil)
    XCTAssertEqual(UIPasteboard.general.string, "sentinel")
  }
}

private extension UITextInput {
  func configureIfSupported() {
    let selector = NSSelectorFromString("configureWithDictionary:")
    guard let object = self as? NSObject, object.responds(to: selector) else { return }
    let config: NSDictionary = [
      "inputType": ["name": "TextInputType.text"],
      "inputAction": "TextInputAction.done",
      "obscureText": false,
      "enableDeltaModel": false,
      "enableInteractiveSelection": true,
      "textCapitalization": "TextCapitalization.none",
      "keyboardAppearance": "Brightness.light",
    ]
    _ = object.perform(selector, with: config)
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

  func invoke(_ method: String, arguments: Any) {
    handler?(codec.encode(FlutterMethodCall(methodName: method, arguments: arguments)), { _ in })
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
