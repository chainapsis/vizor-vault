import CoreImage
import Foundation

@main
enum RequestFilesTest {
    static func main() throws {
        let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        func file(_ name: String) -> URL { dir.appendingPathComponent(name) }
        func observations(_ urls: [URL]) throws -> [[UInt8]] {
            let data = try RequestFiles.read(urls)
            let result = try JSONDecoder().decode([String: [[UInt8]]].self, from: data)
            return result["frames"] ?? []
        }
        let request = URL(fileURLWithPath: CommandLine.arguments[2])
        let frames = try observations([request])
        precondition(frames.count > 1)
        let context = CIContext(options: [.useSoftwareRenderer: true])
        var captures = [URL]()
        for (index, frame) in frames.enumerated() {
            let qr = CIFilter(name: "CIQRCodeGenerator", parameters: [
                "inputMessage": Data(frame), "inputCorrectionLevel": "M",
            ])!.outputImage!
            let url = file("request-\(index).png")
            let image = qr.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
            try context.writePNGRepresentation(
                of: image, to: url, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB()
            )
            captures.append(url)
        }
        let scanned = try observations(captures)
        precondition(scanned == frames)
        let invalid: [[URL]] = [
            [], [dir], [file("unlock.png")], [request, request], [request, captures[0]],
            Array(repeating: captures[0], count: 33),
        ]
        for urls in invalid {
            precondition((try? observations(urls)) == nil)
        }
        var pq = [[UInt8]]()
        for i in 0..<142 {
            pq += try observations([file("pq-\(i).png")])
        }
        try JSONEncoder().encode(pq).write(to: file("pq.json"), options: .withoutOverwriting)
        let account = try observations([file("account.png"), file("account-next.png")])
        try JSONEncoder().encode(account).write(to: file("account.json"), options: .withoutOverwriting)
        print("Verified binary request PNGs, invalid input, account and rotating response QRs.")
    }
}
