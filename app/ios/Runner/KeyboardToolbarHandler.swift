import Flutter
import ObjectiveC.runtime
import UIKit

/// Keeps text typed into Vault off the system pasteboard. Hangul input needs
/// Flutter's text view to accept keyboard replacement ranges, and that view's
/// own `copy:` and `cut:` would otherwise export selected text in the clear.
enum VaultTextExportGuard {
  /// Replaces the engine export actions once; false means the engine changed shape.
  static let installed: Bool = {
    guard let view = NSClassFromString("FlutterTextInputView") else { return false }
    let copy = #selector(UIResponderStandardEditActions.copy(_:))
    let cut = #selector(UIResponderStandardEditActions.cut(_:))
    let selectAll = #selector(UIResponderStandardEditActions.selectAll(_:))
    let canPerform = #selector(UIResponder.canPerformAction(_:withSender:))
    guard let copyMethod = class_getInstanceMethod(view, copy),
          let cutMethod = class_getInstanceMethod(view, cut),
          let canPerformMethod = class_getInstanceMethod(view, canPerform),
          // An inherited method would change UIKit's class instead of Flutter's.
          [(copy, copyMethod), (cut, cutMethod), (canPerform, canPerformMethod)].allSatisfy({
            class_getInstanceMethod(class_getSuperclass(view), $0.0) != $0.1
          }) else { return false }
    let ignore: @convention(block) (AnyObject, AnyObject?) -> Void = { _, _ in }
    method_setImplementation(copyMethod, imp_implementationWithBlock(ignore))
    method_setImplementation(cutMethod, imp_implementationWithBlock(ignore))
    typealias CanPerform = @convention(c) (AnyObject, Selector, Selector, AnyObject?) -> Bool
    let original = unsafeBitCast(method_getImplementation(canPerformMethod), to: CanPerform.self)
    let filtered: @convention(block) (AnyObject, Selector, AnyObject?) -> Bool = { target, action, sender in
      action != copy && action != cut && action != selectAll && original(target, canPerform, action, sender)
    }
    method_setImplementation(canPerformMethod, imp_implementationWithBlock(filtered))
    return true
  }()
}

/// Reports OS keyboard geometry and prepares secure input traits. Flutter
/// owns dismiss-control rendering, layout, accessibility and focus changes.
final class VaultKeyboardToolbarHandler {
  static func flutterHostView(_ controller: UIViewController?) -> UIView? {
    guard let controller, let view = controller.viewIfLoaded,
          view.window?.windowScene?.activationState == .foregroundActive else { return nil }
    if let presented = controller.presentedViewController {
      guard presented is IOSCredentialNativeParent,
            let parent = presented.viewIfLoaded, parent.isHidden,
            !parent.isUserInteractionEnabled,
            let container = presented.presentationController?.containerView,
            container.isHidden, !container.isUserInteractionEnabled,
            container.accessibilityElementsHidden else { return nil }
    }
    return view
  }

  private let channel: FlutterMethodChannel
  private let notificationCenter: NotificationCenter
  private let hostViewProvider: () -> UIView?
  private let keyboardFrame: (UIView) -> CGRect
  private var observers: [NSObjectProtocol] = []
  #if VAULT_APP_E2E
  private var e2ePreparationFailed = false
  #endif

  init(
    messenger: FlutterBinaryMessenger,
    notificationCenter: NotificationCenter = .default,
    hostViewProvider: @escaping () -> UIView?,
    keyboardFrame: @escaping (UIView) -> CGRect = { $0.keyboardLayoutGuide.layoutFrame }
  ) {
    self.notificationCenter = notificationCenter
    self.hostViewProvider = hostViewProvider
    self.keyboardFrame = keyboardFrame
    channel = FlutterMethodChannel(
      name: "com.keplr.vizor.vault/keyboard_toolbar", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      if call.method == "attachKeyboardFrame", call.arguments == nil || call.arguments is NSNull {
        result(nil)
        DispatchQueue.main.async { [weak self] in self?.reportCurrentKeyboardFrame() }
        return
      }
      if call.method == "prepareSecretInput", call.arguments == nil || call.arguments is NSNull {
        #if VAULT_APP_E2E
        if self?.e2ePreparationFailed == false,
           ProcessInfo.processInfo.arguments.contains("--vault-welcome-flow-e2e"),
           ProcessInfo.processInfo.arguments.contains("--vault-keyboard-prepare-fail-once-e2e") {
          self?.e2ePreparationFailed = true
          result(FlutterError(code: "unavailable", message: "Synthetic keyboard preparation failure", details: nil))
          return
        }
        #endif
        guard let view = self?.hostViewProvider(), self?.prepareSecretInputs(in: view) == true else {
          result(FlutterError(code: "unavailable", message: "Secure keyboard input is unavailable", details: nil))
          return
        }
        result(nil)
        return
      }
      result(FlutterMethodNotImplemented)
    }
    observers.append(notificationCenter.addObserver(
      forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main
    ) { [weak self] notification in
      guard let self, self.belongsToHost(notification) else { return }
      self.reportKeyboardFrame(notification)
    })
  }

  deinit { observers.forEach(notificationCenter.removeObserver) }

  private func belongsToHost(_ notification: Notification) -> Bool {
    if let local = notification.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool,
       !local { return false }
    if let screen = notification.object as? UIScreen,
       hostViewProvider()?.window?.screen !== screen { return false }
    return true
  }

  private func prepareSecretInputs(in view: UIView) -> Bool {
    var found = false, ready = true
    func visit(_ view: UIView) {
      if let input = view as? UITextInput, input.isSecureTextEntry == true {
        found = true
        if input.textContentType != UITextContentType.oneTimeCode,
           view.responds(to: #selector(setter: UITextInputTraits.textContentType)) {
          view.perform(#selector(setter: UITextInputTraits.textContentType),
            with: UITextContentType.oneTimeCode.rawValue)
        }
        ready = ready && input.textContentType == UITextContentType.oneTimeCode
      }
      view.subviews.forEach(visit)
    }
    visit(view)
    return found && ready
  }

  private func reportCurrentKeyboardFrame() {
    let view = hostViewProvider()
    let inset = view.flatMap {
      $0.window == nil ? nil : Self.dockedBottomInset(keyboardFrame($0), in: $0)
    } ?? 0
    reportKeyboardFrame(start: inset, end: inset)
  }

  private func reportKeyboardFrame(_ notification: Notification) {
    guard let view = hostViewProvider(), let window = view.window,
          let begin = (notification.userInfo?[UIResponder.keyboardFrameBeginUserInfoKey] as? NSValue)?.cgRectValue,
          let end = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
    let screen = window.screen.coordinateSpace
    reportKeyboardFrame(
      start: Self.dockedBottomInset(screen.convert(begin, to: view), in: view),
      end: Self.dockedBottomInset(screen.convert(end, to: view), in: view))
  }

  private func reportKeyboardFrame(start: CGFloat, end: CGFloat) {
    channel.invokeMethod("keyboardFrame", arguments: ["startInset": Double(start), "endInset": Double(end)])
  }

  static func dockedBottomInset(_ frame: CGRect, in view: UIView) -> CGFloat {
    let bounds = view.bounds
    guard hasDockedKeyboard(frame, bounds: bounds, safeArea: bounds.inset(by: view.safeAreaInsets)),
          frame.minX <= bounds.minX + 0.5, frame.maxX >= bounds.maxX - 0.5 else { return 0 }
    let height = frame.intersection(bounds).height
    return height.isFinite ? max(0, min(bounds.height, height)) : 0
  }

  static func hasDockedKeyboard(_ frame: CGRect, bounds: CGRect, safeArea: CGRect) -> Bool {
    guard [frame.minX, frame.minY, frame.width, frame.height].allSatisfy({ $0.isFinite }),
          !frame.isEmpty, !frame.isInfinite, !bounds.isEmpty else { return false }
    let intersection = frame.intersection(bounds)
    return !intersection.isNull && !intersection.isEmpty
      && intersection.minY < safeArea.maxY - 0.5
      && frame.maxY >= bounds.maxY - 0.5
  }
}
