// Simulator-only environment probe. No input value or screenshot is recorded.
import UIKit

@main
final class ProbeApp: UIResponder, UIApplicationDelegate {
  func application(
    _ application: UIApplication,
    configurationForConnecting session: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    let configuration = UISceneConfiguration(
      name: "Capture keyboard probe", sessionRole: session.role)
    configuration.delegateClass = ProbeScene.self
    return configuration
  }
}

final class ProbeScene: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?

  func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options: UIScene.ConnectionOptions
  ) {
    guard let scene = scene as? UIWindowScene else { return }
    let window = UIWindow(windowScene: scene)
    window.rootViewController = KeyboardProbe()
    self.window = window
    window.makeKeyAndVisible()
  }
}

final class KeyboardProbe: UIViewController {
  private let field = UITextField()
  private var shows = 0
  private var completed = false

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    field.placeholder = "Public capture environment check"
    field.borderStyle = .roundedRect
    field.autocorrectionType = .no
    field.spellCheckingType = .no
    field.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(field)
    NSLayoutConstraint.activate([
      field.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
      field.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
      field.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 40),
      field.heightAnchor.constraint(equalToConstant: 44),
    ])
    NotificationCenter.default.addObserver(
      self, selector: #selector(keyboardShown(_:)),
      name: UIResponder.keyboardDidShowNotification, object: nil
    )
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    field.becomeFirstResponder()
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
      self?.finish(frame: .zero, local: false)
    }
  }

  @objc private func keyboardShown(_ note: Notification) {
    shows += 1
    guard let window = view.window,
      let screenFrame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
    else { return }
    let frame = window.screen.coordinateSpace.convert(screenFrame, to: window)
      .intersection(window.bounds)
    let local = note.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool ?? false
    finish(frame: frame, local: local)
  }

  private func finish(frame: CGRect, local: Bool) {
    guard !completed else { return }
    completed = true
    let packet: [String: Any] = [
      "nonce": CommandLine.arguments.last ?? "",
      "firstResponder": field.isFirstResponder,
      "keyboardDidShowCount": shows,
      "keyboardFrameInWindow": frame.isNull ? [0.0, 0.0, 0.0, 0.0]
        : [frame.minX, frame.minY, frame.width, frame.height],
      "safeAreaBottom": view.safeAreaInsets.bottom,
      "localKeyboard": local,
      "inputValuesCaptured": false,
    ]
    do {
      let documents = try FileManager.default.url(
        for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      try JSONSerialization.data(withJSONObject: packet, options: [.prettyPrinted, .sortedKeys])
        .write(to: documents.appendingPathComponent("capture-preflight.json"), options: .atomic)
    } catch { exit(1) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { exit(0) }
  }
}
