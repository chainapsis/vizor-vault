import Flutter
import UIKit

/// A UIKit control above the system keyboard; Flutter owns editable-field focus.
final class VaultKeyboardToolbarHandler {
  static func flutterHostView(_ controller: UIViewController?) -> UIView? {
    guard let controller, let view = controller.viewIfLoaded,
          view.window?.windowScene?.activationState == .foregroundActive else { return nil }
    if let presented = controller.presentedViewController {
      // Word owners retain their exact UIKit presentation while Flutter owns
      // credential input. Both private surfaces must already be suspended.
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
  private weak var host: UIView?
  private var button: UIButton?
  private var layoutProbe: VaultKeyboardToolbarLayoutProbe?
  private let keyboardFrame: (UIView) -> CGRect
  private var keyboardHiding = false
  private var layoutUpdateScheduled = false
  private var observers: [NSObjectProtocol] = []
  private var requestedVisible = false
  private var requestedDark = false
  private var requestedHideAccessories = false
  private var reportedFrame: CGRect?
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
    self.keyboardFrame = keyboardFrame
    self.hostViewProvider = hostViewProvider
    channel = FlutterMethodChannel(
      name: "com.keplr.vizor.vault/keyboard_toolbar", binaryMessenger: messenger
    )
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
        self?.button?.isHidden = true
        result(nil)
        return
      }
      guard call.method == "update",
        let arguments = call.arguments as? [String: Any]
      else {
        result(FlutterMethodNotImplemented)
        return
      }
      self?.update(
        visible: arguments["visible"] as? Bool ?? false,
        dark: arguments["dark"] as? Bool ?? false,
        hideAccessories: arguments["hideAccessories"] as? Bool ?? false
      )
      result(nil)
    }
    for name in [UIResponder.keyboardWillHideNotification,
                 UIResponder.keyboardDidHideNotification,
                 UIApplication.willResignActiveNotification] {
      observe(name) { handler, _ in
        handler.keyboardHiding = true
        handler.button?.isHidden = true
        handler.reportVisibility()
      }
    }
    for name in [UIResponder.keyboardWillShowNotification,
                 UIResponder.keyboardDidShowNotification,
                 UIResponder.keyboardDidChangeFrameNotification] {
      observe(name) { handler, notification in
        guard handler.belongsToHost(notification) else { return }
        handler.keyboardHiding = false
        handler.applyRequestedState()
      }
    }
    observe(UIResponder.keyboardWillChangeFrameNotification) { handler, notification in
      guard handler.belongsToHost(notification) else { return }
      handler.reportKeyboardFrame(notification)
      handler.scheduleLayoutUpdate()
    }
    observe(UIApplication.didBecomeActiveNotification) { handler, _ in
      handler.keyboardHiding = false
      handler.applyRequestedState()
    }
  }

  private func observe(_ name: Notification.Name,
                       action: @escaping (VaultKeyboardToolbarHandler, Notification) -> Void) {
    observers.append(notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
      [weak self] notification in
      guard let self else { return }
      action(self, notification)
    })
  }

  private func belongsToHost(_ notification: Notification) -> Bool {
    if let local = notification.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool,
       !local { return false }
    if let screen = notification.object as? UIScreen,
       hostViewProvider()?.window?.screen !== screen { return false }
    return true
  }

  private func scheduleLayoutUpdate() {
    guard !layoutUpdateScheduled else { return }
    layoutUpdateScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.layoutUpdateScheduled = false
      self.applyRequestedState()
    }
  }

  deinit {
    observers.forEach(notificationCenter.removeObserver)
    button?.removeFromSuperview()
    layoutProbe?.removeFromSuperview()
  }

  private func update(visible: Bool, dark: Bool, hideAccessories: Bool) {
    requestedVisible = visible
    requestedDark = dark
    requestedHideAccessories = hideAccessories
    applyRequestedState(forceReport: true)
  }

  private func prepareSecretInputs(in view: UIView) -> Bool {
    var found = false, ready = true
    func visit(_ view: UIView) {
      if let input = view as? UITextInput, input.isSecureTextEntry == true {
        found = true
        // Flutter's disabled autofill leaves the native content type empty.
        // Match the native secret editor before the new client takes focus.
        if input.textContentType != UITextContentType.oneTimeCode,
           view.responds(to: #selector(setter: UITextInputTraits.textContentType)) {
          // The public optional setter is not writable through UITextInput's
          // Swift existential and Flutter's input view is not KVC-compliant.
          view.perform(#selector(setter: UITextInputTraits.textContentType),
            with: UITextContentType.oneTimeCode.rawValue)
        }
        ready = ready && input.textContentType == UITextContentType.oneTimeCode
      }
      view.subviews.forEach(visit)
    }
    // Disabled Flutter autofill can briefly retain an outgoing input while a
    // new client is attached. Prepare every secure view without reading text.
    visit(view)
    return found && ready
  }

  private func reportCurrentKeyboardFrame() {
    let view = hostViewProvider()
    let inset = view.flatMap { $0.window == nil ? nil : Self.dockedBottomInset(keyboardFrame($0), in: $0) } ?? 0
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

  private func applyRequestedState(forceReport: Bool = false) {
    let currentHost = hostViewProvider()
    guard requestedVisible, !requestedHideAccessories, let view = currentHost else {
      button?.isHidden = true
      reportVisibility(force: forceReport)
      return
    }

    if host !== view {
      button?.removeFromSuperview()
      layoutProbe?.removeFromSuperview()
      // Its height follows the keyboard edge, so keyboard movement and window
      // resizing both re-evaluate visibility even without a Flutter update.
      let probe = VaultKeyboardToolbarLayoutProbe()
      probe.onLayout = { [weak self] in self?.scheduleLayoutUpdate() }
      probe.translatesAutoresizingMaskIntoConstraints = false
      probe.isUserInteractionEnabled = false
      probe.accessibilityElementsHidden = true
      probe.isHidden = true
      view.addSubview(probe)
      NSLayoutConstraint.activate([
        probe.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        probe.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        probe.topAnchor.constraint(equalTo: view.topAnchor),
        probe.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
      ])
      layoutProbe = probe
      let control = UIButton(type: .system)
      var configuration: UIButton.Configuration
      if #available(iOS 26.0, *) {
        configuration = .glass()
      } else {
        configuration = .plain()
        configuration.background.visualEffect = UIBlurEffect(style: .systemMaterial)
      }
      configuration.cornerStyle = .capsule
      // Glass renders template symbols monochromatically, even with a
      // foreground transformer. Preserve the reference blue in the image itself.
      let checkColor = UIColor(red: 0, green: 136.0 / 255.0, blue: 1, alpha: 1)
      configuration.image = UIImage(
        systemName: "checkmark",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
      )?.withTintColor(checkColor, renderingMode: .alwaysOriginal)
      control.configuration = configuration
      control.accessibilityLabel = "Done"
      control.accessibilityIdentifier = "vault.keyboard.dismiss"
      // Flutter owns its host's accessibility tree. Its value-free proxy uses
      // this control's reported geometry; native touch handling stays here.
      control.isAccessibilityElement = false
      control.translatesAutoresizingMaskIntoConstraints = false
      control.addTarget(self, action: #selector(dismissKeyboard), for: .touchUpInside)
      view.addSubview(control)
      NSLayoutConstraint.activate([
        control.widthAnchor.constraint(equalToConstant: 48),
        control.heightAnchor.constraint(equalToConstant: 48),
        control.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -11),
        control.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -16),
      ])
      host = view
      button = control
      view.layoutIfNeeded()
    }
    button?.overrideUserInterfaceStyle = requestedDark ? .dark : .light
    // The guide collapses to the bottom safe area when the keyboard is absent
    // or undocked. A cached Flutter inset/show request must not resurrect it.
    button?.isHidden = keyboardHiding || !Self.hasDockedKeyboard(
      keyboardFrame(view), bounds: view.bounds, safeArea: view.bounds.inset(by: view.safeAreaInsets)
    )
    if let button { view.bringSubviewToFront(button) }
    reportVisibility(force: forceReport)
  }

  private func reportVisibility(force: Bool = false) {
    let frame: CGRect?
    if let button, !button.isHidden, let host,
       button.superview === host, host.bounds.contains(button.frame) {
      frame = button.frame
    } else { frame = nil }
    guard force || reportedFrame != frame else { return }
    reportedFrame = frame
    if let frame {
      channel.invokeMethod("visibility", arguments: ["visible": true,
        "left": frame.minX, "top": frame.minY,
        "width": frame.width, "height": frame.height])
    } else { channel.invokeMethod("visibility", arguments: ["visible": false]) }
  }

  static func hasDockedKeyboard(_ frame: CGRect, bounds: CGRect, safeArea: CGRect) -> Bool {
    guard [frame.minX, frame.minY, frame.width, frame.height].allSatisfy({ $0.isFinite }),
      !frame.isEmpty, !frame.isInfinite, !bounds.isEmpty else { return false }
    let intersection = frame.intersection(bounds)
    return !intersection.isNull && !intersection.isEmpty
      && intersection.minY < safeArea.maxY - 0.5
      && frame.maxY >= bounds.maxY - 0.5
  }

  @objc private func dismissKeyboard() {
    keyboardHiding = true
    requestedVisible = false
    button?.isHidden = true
    reportVisibility()
    // Flutter closes its own input connection before native editing ends.
    // Ending native editing first would terminally retire Vault password input.
    channel.invokeMethod("dismiss", arguments: nil)
  }


}

/// A zero-input layout observer, kept in the same host as the control.
private final class VaultKeyboardToolbarLayoutProbe: UIView {
  var onLayout: (() -> Void)?
  override func layoutSubviews() { super.layoutSubviews(); onLayout?() }
  override func didMoveToWindow() { super.didMoveToWindow(); onLayout?() }
}
