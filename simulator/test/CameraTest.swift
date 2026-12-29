import CoreImage
import CoreMedia
import Foundation

/// Synthetic video frames enter at the exact CVPixelBuffer boundary used by
/// SCStream and AVCaptureSession. This executable never opens either device.
@main
enum CameraTest {
    static let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    static func file(_ name: String) -> URL { directory.appendingPathComponent(name) }
    enum TestFailure: Error { case invalidSample }

    static func read(_ image: CIImage) throws -> [UInt8]? {
        try BinaryQR.read(SyntheticFrames.pixels(image)).map(Array.init)
    }

    static func requests() throws {
        for truncated: [UInt8] in [[], [0x40], [0x40, 0x10], [0x40, 0x10, 0x01], [0x20, 0x10, 0x00]] {
            precondition(BinaryQR.bytes(Data(truncated), version: 1) == nil)
        }
        precondition(BinaryQR.bytes(Data([0x40, 0x1f, 0xf0]), version: 1) == Data([255]))
        precondition(BinaryQR.bytes(Data([0x40, 0x1f, 0xf0]), version: 10) == nil)
        precondition(BinaryQR.bytes(Data([0x40, 0, 0x1f, 0xf0]), version: 10) == Data([255]))
        precondition(BinaryQR.bytes(Data([0x40, 0, 0x1f, 0xf0]), version: 41) == nil)
        let canvas = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1280, height: 720))
        var count = 0
        for name in CommandLine.arguments.dropFirst(3) {
            let source = file("captures/\(name)/rounds/000-request-frames.json")
            let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: source)) as! [String: Any]
            let expected = raw["frames"] as! [[UInt8]]
            var observations = [[UInt8]]()
            for (index, bytes) in expected.enumerated() {
                try autoreleasepool {
                    let qr = SyntheticFrames.render(bytes)
                    let image = qr.transformed(by: CGAffineTransform(translationX: 364, y: 84))
                        .composited(over: canvas)
                    guard let decoded = try read(image), decoded == bytes else {
                        print("Unexpected optical result for \(name), frame \(index)")
                        throw TestFailure.invalidSample
                    }
                    observations.append(decoded)
                }
            }
            if count == 0 {
                let left = SyntheticFrames.render(expected[0]).transformed(by: CGAffineTransform(translationX: 48, y: 84))
                let right = SyntheticFrames.render(expected[1]).transformed(by: CGAffineTransform(translationX: 672, y: 84))
                let multiple = try read(left.composited(over: right.composited(over: canvas)))
                let empty = try read(canvas)
                precondition(multiple == nil && empty == nil)
            }
            try JSONEncoder().encode(observations).write(to: file("\(name)-video.json"))
            count += observations.count
        }
        print("Vision verified \(count) animated request frames, ambiguous and empty images, and binary boundaries.")
    }

    static func screenshot(_ name: String) throws -> [UInt8] {
        guard let image = CIImage(contentsOf: file("\(name).png")),
              let bytes = try read(image) else { throw TestFailure.invalidSample }
        return bytes
    }

    static func main() {
        do { try exercise() }
        catch {
            print("Could not read camera test image")
            exit(1)
        }
    }

    static func exercise() throws {
        if CommandLine.arguments[1] == "requests" { return try requests() }
        var pq = [[UInt8]]()
        for i in 0..<142 { pq.append(try autoreleasepool { try screenshot("pq-\(i)") }) }
        try JSONEncoder().encode(pq).write(to: file("pq.json"))
        let account = try [screenshot("account"), screenshot("account-next")]
        precondition(account[0] != account[1])
        try JSONEncoder().encode(account).write(to: file("account.json"))
        print("Vision decoded both account frames and all 142 primary response frames.")
    }
}
