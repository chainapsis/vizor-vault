import Cocoa
import FlutterMacOS

/// Local device window. The only input from the filesystem is a request
/// explicitly picked by the user. The sandbox grants no network access.
final class MainFlutterWindow: NSWindow {
    private var requests: FlutterMethodChannel?
    private var display: (id: String, token: NSObjectProtocol)?

    private func endPresentation() {
        if let display = display { ProcessInfo.processInfo.endActivity(display.token) }
        display = nil
    }

    override func resignKey() {
        endPresentation()
        super.resignKey()
    }

    override func awakeFromNib() {
        super.awakeFromNib()
        let controller = FlutterViewController()
        contentViewController = controller
        RegisterGeneratedPlugins(registry: controller)
        title = "Vizor Vault Simulator"
        isRestorable = false
        contentMinSize = NSSize(width: 360, height: 600)
        contentMaxSize = NSSize(width: 520, height: 1200)
        let available = (screen ?? NSScreen.main)?.visibleFrame.height ?? 860
        setContentSize(NSSize(width: 412, height: min(816, available - 52)))
        center()

        let channel = FlutterMethodChannel(
            name: "vault.simulator/request",
            binaryMessenger: controller.engine.binaryMessenger
        )
        requests = channel
        channel.setMethodCallHandler { [weak self] call, reply in
            guard let window = self else { return reply(FlutterMethodNotImplemented) }
            if let id = call.arguments as? String, call.method == "begin" || call.method == "end" {
                if call.method == "begin" && window.isKeyWindow {
                    window.endPresentation()
                    let token = ProcessInfo.processInfo.beginActivity(
                        options: [.idleDisplaySleepDisabled],
                        reason: "Show the Vault response QR"
                    )
                    window.display = (id, token)
                } else if window.display?.id == id {
                    window.endPresentation()
                }
                return reply(nil)
            }
            guard call.method == "pick" else { return reply(FlutterMethodNotImplemented) }
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.json, .png]
            panel.allowsMultipleSelection = true
            panel.prompt = "Scan"
            panel.message = "Choose one Testnet request JSON file or up to 32 QR screenshots"
            panel.beginSheetModal(for: window) { result in
                guard result == .OK else { return reply(nil) }
                let urls = panel.urls
                DispatchQueue.global(qos: .userInitiated).async {
                    let bytes = try? RequestFiles.read(urls)
                    DispatchQueue.main.async {
                        guard let bytes = bytes else {
                            return reply(FlutterError(code: "invalid_request", message: nil, details: nil))
                        }
                        reply(FlutterStandardTypedData(bytes: bytes))
                    }
                }
            }
        }
    }
}
