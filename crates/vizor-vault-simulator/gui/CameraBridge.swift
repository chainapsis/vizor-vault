import Cocoa
import FlutterMacOS

enum CameraInput: String, CaseIterable {
    case screen = "Screen"
    case webcam = "Webcam"

    var settings: String {
        self == .screen ? "Privacy_ScreenCapture" : "Privacy_Camera"
    }
}

/// The raster thread sees only the latest video buffer. No image crosses a
/// method channel. The QR observation below is the only input to Rust.
private final class PreviewTexture: NSObject, FlutterTexture {
    private let lock = NSLock()
    private var pixelBuffer: CVPixelBuffer?

    func replace(_ buffer: CVPixelBuffer?) {
        lock.lock()
        pixelBuffer = buffer
        lock.unlock()
    }

    func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
        lock.lock()
        defer { lock.unlock() }
        return pixelBuffer.map(Unmanaged.passRetained)
    }
}

final class CameraBridge: NSObject {
    private weak var window: MainFlutterWindow?
    private let channel: FlutterMethodChannel
    private let textures: FlutterTextureRegistry
    private let menu = NSMenu(title: "Camera")
    private var input = CameraInput.screen
    private var owner: String?
    private var source: VideoSource?
    private var preview: PreviewTexture?
    private var texture: Int64 = 0
    private var extent = CGSize.zero
    private var draining = false
    private var waiters: [(Bool) -> Void] = []
    private var pending = false
    private var generation = 0

    init(window: MainFlutterWindow, registrar: FlutterPluginRegistrar) {
        self.window = window
        channel = FlutterMethodChannel(name: "vault.simulator/camera", binaryMessenger: registrar.messenger)
        textures = registrar.textures
        super.init()
        for kind in CameraInput.allCases {
            let item = menu.addItem(withTitle: kind.rawValue, action: #selector(choose), keyEquivalent: "")
            item.state = kind == input ? .on : .off
            item.target = self
        }
        // The main menu and the window share the same nib. Wait until the
        // application has finished wiring its menu before inserting Camera.
        DispatchQueue.main.async { [weak self] in
            guard let self, let bar = NSApp.mainMenu else { return }
            let item = NSMenuItem(title: self.menu.title, action: nil, keyEquivalent: "")
            item.submenu = self.menu
            bar.insertItem(item, at: max(0, bar.items.count - 2))
        }
        channel.setMethodCallHandler { [weak self] call, reply in
            guard let self else { return reply(FlutterMethodNotImplemented) }
            switch call.method {
            case "permission":
                guard self.owner == nil, !self.draining, self.window?.allowsPresentation == true else {
                    return reply(false)
                }
                VideoSource.permission(self.input) { allowed in reply(allowed) }
            case "start":
                guard let id = call.arguments as? String, id.utf8.count == 64,
                      self.owner == nil, !self.draining,
                      self.window?.allowsPresentation == true else { return reply(false) }
                self.owner = id
                self.start(id)
                reply(true)
            case "stop":
                guard let id = call.arguments as? String, id == self.owner else { return reply(false) }
                self.close { success in reply(success) }
            default: reply(FlutterMethodNotImplemented)
            }
        }
    }

    @objc private func choose(_ sender: NSMenuItem) {
        guard let next = CameraInput(rawValue: sender.title), next != input, !draining else { return }
        input = next
        for item in menu.items { item.state = item === sender ? .on : .off }
        guard let id = owner else { return }
        channel.invokeMethod("clear", arguments: id)
        drain { [weak self] success in
            guard let self, self.owner == id else { return }
            if success {
                self.start(id)
            } else {
                self.conceal()
            }
        }
    }

    private func start(_ id: String) {
        let buffer = PreviewTexture()
        texture = textures.register(buffer)
        guard texture != 0 else { return failed(id, .unavailable) }
        preview = buffer
        extent = .zero
        generation += 1
        let current = generation
        let reader = VideoSource(input, frame: { [weak self] pixels, bytes in
            guard let self, self.generation == current, self.owner == id else { return }
            let size = CGSize(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels))
            self.preview?.replace(pixels)
            if size != self.extent {
                self.extent = size
                self.channel.invokeMethod("preview", arguments: [
                    "id": id, "texture": self.texture, "width": Int(size.width),
                    "height": Int(size.height), "screen": self.input == .screen,
                ] as [String: Any])
            }
            self.textures.textureFrameAvailable(self.texture)
            // At most one observation awaits Rust. Repeated frames are legal,
            // and Rust alone decides when the request is complete.
            guard !self.pending, let bytes else { return }
            self.pending = true
            self.channel.invokeMethod("frame", arguments: [
                "id": id, "bytes": FlutterStandardTypedData(bytes: bytes),
            ] as [String: Any]) { [weak self] _ in
                if self?.generation == current { self?.pending = false }
            }
        }, failure: { [weak self] error in
            guard let self, self.generation == current, self.owner == id else { return }
            self.failed(id, error)
        })
        source = reader
        reader.start()
    }

    private func failed(_ id: String, _ error: VideoSource.Failure) {
        channel.invokeMethod("clear", arguments: id)
        drain { [weak self] success in
            guard let self, self.owner == id else { return }
            guard success else { return self.conceal() }
            if error == .cancelled {
                self.channel.invokeMethod("cancelled", arguments: id)
                return
            }
            self.channel.invokeMethod("failed", arguments: id)
            guard let window = self.window, window.isVisible,
                  !window.isMiniaturized, !NSApp.isHidden else { return }
            let alert = NSAlert()
            let screen = self.input == .screen
            alert.messageText = screen ? "Can’t capture this window" : "Can’t use the camera"
            alert.informativeText = screen
                ? "Select the Wallet window in the macOS sharing picker. Check Screen & System Audio Recording in Privacy & Security if capture is restricted."
                : "Connect a camera and allow camera access in System Settings → Privacy & Security → Camera."
            alert.addButton(withTitle: "Open System Settings")
            alert.addButton(withTitle: "Cancel")
            let target = self.input.settings
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn,
                   let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + target) {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }

    func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + input.settings) {
            NSWorkspace.shared.open(url)
        }
    }

    func conceal() {
        channel.invokeMethod("conceal", arguments: nil)
        close()
    }

    private func close(_ completion: @escaping (Bool) -> Void = { _ in }) {
        owner = nil
        drain(completion)
    }

    private func drain(_ completion: @escaping (Bool) -> Void) {
        waiters.append(completion)
        guard !draining else { return }
        draining = true
        generation += 1
        pending = false
        preview?.replace(nil)
        preview = nil
        if texture != 0 { textures.unregisterTexture(texture) }
        texture = 0
        let finished: (Bool) -> Void = { [self] success in
            let callbacks = waiters
            waiters.removeAll()
            draining = false
            callbacks.forEach { $0(success) }
        }
        guard let current = source else { return finished(true) }
        source = nil
        current.stop(finished)
    }
}
