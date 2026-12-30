import Cocoa
import FlutterMacOS

/// A portrait device. AppKit owns only camera selection and public desktop
/// preferences. There is no file, socket, URL or command-line QR ingress.
class MainFlutterWindow: NSWindow {
    var allowsPresentation: Bool { isVisible && !isMiniaturized && !NSApp.isHidden }

    private var camera: CameraBridge?
    private var channels: [FlutterMethodChannel] = []
    private var display: (id: String, token: NSObjectProtocol)?
    private var selection: String?
    private var upgrade: String?
    private var theme = "system"
    private var shuffle = true
    private var keyboard = true

    private func endPresentation() {
        if let display { ProcessInfo.processInfo.endActivity(display.token) }
        display = nil
    }

    override func awakeFromNib() {
        super.awakeFromNib()
        let controller = FlutterViewController()
        contentViewController = controller
        RegisterGeneratedPlugins(registry: controller)
        title = "Vizor Vault Simulator"
        isRestorable = false
        let size = NSSize(width: 390, height: 844)
        let available = (screen ?? NSScreen.main)?.visibleFrame.height ?? 900
        let scale = min(1, (available - 48) / size.height)
        contentMinSize = NSSize(width: 260, height: 563)
        contentAspectRatio = size
        setContentSize(NSSize(width: size.width * scale, height: size.height * scale))
        center()

        camera = CameraBridge(window: self, registrar: controller.engine.registrar(forPlugin: "VaultCamera"))
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(conceal), name: NSWindow.willCloseNotification, object: self)
        center.addObserver(self, selector: #selector(conceal), name: NSWindow.willMiniaturizeNotification, object: self)
        center.addObserver(self, selector: #selector(conceal), name: NSApplication.didHideNotification, object: NSApp)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(conceal), name: NSWorkspace.willSleepNotification, object: nil
        )

        func bind(_ name: String, _ handler: @escaping FlutterMethodCallHandler) {
            let channel = FlutterMethodChannel(name: "com.keplr.vizor.vault/" + name,
                                               binaryMessenger: controller.engine.binaryMessenger)
            channel.setMethodCallHandler(handler)
            channels.append(channel)
        }
        bind("native") { [weak self] call, reply in
            guard let self else { return reply(FlutterMethodNotImplemented) }
            self.native(call, reply)
        }
        bind("app_appearance") { [weak self] call, reply in
            guard let self else { return reply(FlutterMethodNotImplemented) }
            self.appearance(call, reply)
        }
        bind("home_presentation") { [weak self] call, reply in
            switch call.method {
            case "prepare": reply(["version": 1, "gyroscope": false])
            case "backgroundHome":
                self?.miniaturize(nil)
                reply(["version": 1])
            case "sound", "stop": reply(["version": 1])
            default: reply(FlutterMethodNotImplemented)
            }
        }
    }

    @objc private func conceal() {
        camera?.conceal()
        endPresentation()
        selection = nil
    }

    private func native(_ call: FlutterMethodCall, _ reply: FlutterResult) {
        let args = call.arguments as? [String: Any]
        switch call.method {
        case "openApplicationSettings":
            camera?.openSettings()
            reply(nil)
        case "networkState":
            // Process configuration only. Unlock independently requires the
            // Rust wallet to have activated and confirmed Testnet.
            reply(["version": 1, "network": 2, "epoch": 2])
        case "desktopSelection":
            selection = args?["session"] as? String
            upgrade = args?["upgrade"] as? String
            reply(nil)
        case "walletSelectionSession":
            guard let selection else { return reply(FlutterMethodNotImplemented) }
            reply(["version": 1, "session": selection])
        case "selectedWalletSummary":
            guard let selection, args?["session"] as? String == selection else {
                return reply(FlutterMethodNotImplemented)
            }
            // This host provisions only one ephemeral base wallet.
            reply(["version": 2, "number": 1, "count": 1])
        case "appVersion":
            let info = Bundle.main.infoDictionary
            guard let upgrade, let version = info?["CFBundleShortVersionString"] as? String,
                  let build = info?["CFBundleVersion"] as? String else { return reply(nil) }
            reply(["version": 1, "name": version, "build": build, "supportedNetworkUpgrade": upgrade])
        case "autoLockRead":
            reply(["version": 1, "delaySeconds": 0])
        case "oneTimeAddressVerificationRead":
            reply(["version": 1, "enabled": false])
        case "beginQrPresentation", "endQrPresentation":
            guard let id = args?["id"] as? String else { return reply(FlutterMethodNotImplemented) }
            var status = "absent"
            if call.method == "beginQrPresentation", allowsPresentation {
                endPresentation()
                display = (id, ProcessInfo.processInfo.beginActivity(
                    options: [.idleDisplaySleepDisabled], reason: "Show Vault QR"
                ))
                status = "active"
            } else if display?.id == id {
                endPresentation()
                status = "ended"
            }
            reply(["version": 1, "id": id, "status": status])
        default: reply(FlutterMethodNotImplemented)
        }
    }

    private func appearance(_ call: FlutterMethodCall, _ reply: FlutterResult) {
        let args = call.arguments as? [String: Any]
        switch call.method {
        case "bootstrapPublicState":
            reply(["version": 1, "theme": theme, "pinShuffle": shuffle,
                   "setupComplete": true, "vaultKeyboard": keyboard])
        case "appAppearanceRead", "appAppearanceWrite":
            if let next = args?["theme"] as? String, ["system", "light", "dark"].contains(next) {
                theme = next
            }
            reply(["version": 1, "theme": theme])
        case "pinShuffleRead", "pinShuffleWrite":
            if let value = args?["enabled"] as? Bool { shuffle = value }
            reply(["version": 1, "enabled": shuffle])
        case "vaultKeyboardRead", "vaultKeyboardWrite":
            if let value = args?["enabled"] as? Bool { keyboard = value }
            reply(["version": 1, "enabled": keyboard])
        default: reply(FlutterMethodNotImplemented)
        }
    }
}
