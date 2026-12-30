import Cocoa
import CoreImage
import FlutterMacOS

/// This class is compiled exclusively in a temporary LSBackgroundOnly app.
/// It cannot become the key window, be ordered on screen or request access
/// to a real camera. The test consumes the Flutter layer's own pixels.
final class OffscreenWindow: MainFlutterWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override var allowsPresentation: Bool {
        !isVisible && !isKeyWindow && !NSApp.isActive && NSApp.activationPolicy() == .prohibited
    }

    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        super.order(.out, relativeTo: 0)
    }

    override func awakeFromNib() {
        _ = NSApp.setActivationPolicy(.prohibited)
        precondition(allowsPresentation)
        super.awakeFromNib()
        setContentSize(NSSize(width: 390, height: 844))
        DispatchQueue.main.async { [self] in
            precondition(allowsPresentation)
            let menu = NSApp.mainMenu?.items.first { $0.submenu?.title == "Camera" }?.submenu
            precondition(menu?.items.map(\.title) == ["Screen", "Webcam"])
            precondition(menu?.items.first?.state == .on)
            menu?.performActionForItem(at: 1)
            precondition(menu?.items.last?.state == .on)
            menu?.performActionForItem(at: 0)
            precondition(menu?.items.first?.state == .on)
            // Start the engine without showing a window.
            contentView?.layoutSubtreeIfNeeded()
            contentViewController?.viewWillAppear()
            contentViewController?.viewDidAppear()
        }
    }
}

/// This test target links this source in place of VideoSource.swift. The
/// real texture registry, Vision decoder, channel and Rust child stay in use.
final class VideoSource {
    enum Failure { case cancelled, unavailable }
    static func permission(_ input: CameraInput, reply: (Bool) -> Void) { reply(input == .screen) }

    private let frame: (CVPixelBuffer, Data?) -> Void
    private let failure: (Failure) -> Void
    private let samples = DispatchQueue(label: "vault.test.samples")
    private var timer: DispatchSourceTimer?
    private var sequence = 0
    private var stopped = false

    init(_ input: CameraInput, frame: @escaping (CVPixelBuffer, Data?) -> Void,
         failure: @escaping (Failure) -> Void) {
        precondition(input == .screen)
        self.frame = frame
        self.failure = failure
    }

    func start() {
        guard let path = ProcessInfo.processInfo.environment["VAULT_QR_TEST_ARTIFACTS"],
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)
                  .appendingPathComponent("base-ordinary-ironwood-video.json")),
              let parts = try? JSONDecoder().decode([[UInt8]].self, from: data),
              !parts.isEmpty else { return failure(.unavailable) }
        let canvas = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1000, height: 720))
        let clock = DispatchSource.makeTimerSource(queue: samples)
        timer = clock
        clock.schedule(deadline: .now(), repeating: .milliseconds(180))
        clock.setEventHandler { [weak self] in
            guard let self else { return }
            let bytes = parts[max(0, (self.sequence - 6) / 2) % parts.count]
            self.sequence += 1
            autoreleasepool {
                let qr = SyntheticFrames.render(bytes).transformed(by: CGAffineTransform(translationX: 224, y: 84))
                guard let pixels = try? SyntheticFrames.pixels(qr.composited(over: canvas)),
                      let decoded = try? BinaryQR.read(pixels), decoded == Data(bytes) else {
                    DispatchQueue.main.async { if !self.stopped { self.failure(.unavailable) } }
                    return
                }
                DispatchQueue.main.async { if !self.stopped { self.frame(pixels, decoded) } }
            }
        }
        clock.resume()
    }

    func stop(_ completion: @escaping (Bool) -> Void) {
        stopped = true
        timer?.cancel()
        timer = nil
        samples.async { DispatchQueue.main.async { completion(true) } }
    }
}
