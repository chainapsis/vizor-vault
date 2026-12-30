import CoreImage
import CoreMedia

/// Only the optical test executable and background-only test runner link
/// this generator. It has no camera or window access.
enum SyntheticFrames {
    enum Error: Swift.Error { case allocation }
    static let context = CIContext(options: [.useSoftwareRenderer: true])
    static let colors = CGColorSpaceCreateDeviceRGB()
    static func pixels(_ image: CIImage) throws -> CVPixelBuffer {
        let size = image.extent.size
        var pixels: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, Int(size.width), Int(size.height),
                                         kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &pixels)
        guard status == kCVReturnSuccess, let pixels else { throw Error.allocation }
        context.render(image, to: pixels, bounds: image.extent, colorSpace: colors)
        return pixels
    }

    static func render(_ data: [UInt8]) -> CIImage {
        // CIQRCodeGenerator optimizes some payloads into mixed segments.
        // Encode one byte segment as Wallet does. Version 11-M has 254
        // data codewords and accommodates every public request fragment.
        precondition((1...251).contains(data.count))
        var words = Data([0x40, UInt8(data.count >> 4), UInt8((data.count & 15) << 4)])
        for byte in data {
            words[words.count - 1] |= byte >> 4
            words.append(byte << 4)
        }
        var pad: UInt8 = 0xec
        while words.count < 254 {
            words.append(pad)
            pad ^= 0xfd
        }
        let descriptor = CIQRCodeDescriptor(payload: words, symbolVersion: 11,
                                            maskPattern: 2, errorCorrectionLevel: .levelM)!
        let qr = CIFilter(name: "CIBarcodeGenerator", parameters: [
            "inputBarcodeDescriptor": descriptor,
        ])!.outputImage!
        return qr.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
    }
}
