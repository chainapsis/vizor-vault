import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Local camera substitute. Return only observations to the scanner. Rust
/// remains the sole authority for fragment admission, review and signing.
enum RequestFiles {
    private static let mib = 1024 * 1024
    private static let invalid = CocoaError(.fileReadCorruptFile)

    static func read(_ urls: [URL]) throws -> Data {
        if urls.count == 1, urls[0].pathExtension.lowercased() == "json" {
            return try regularFile(urls[0], limit: 4 * mib)
        }
        guard (1...32).contains(urls.count) else { throw invalid }
        var remaining = 64 * mib
        var frames = [[UInt8]]()
        for url in urls {
            guard url.pathExtension.lowercased() == "png" else { throw invalid }
            let frame = try autoreleasepool {
                let data = try regularFile(url, limit: min(16 * mib, remaining))
                remaining -= data.count
                return try decode(data)
            }
            frames.append(frame)
        }
        return try JSONSerialization.data(withJSONObject: ["frames": frames])
    }

    private static func regularFile(_ url: URL, limit: Int) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize,
              size > 0, size <= limit else { throw invalid }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: size + 1), data.count == size else {
            throw invalid
        }
        return data
    }

    private static func decode(_ data: Data) throws -> [UInt8] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              CGImageSourceGetCount(source) == 1,
              let meta = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let width = meta[kCGImagePropertyPixelWidth as String] as? Int,
              let height = meta[kCGImagePropertyPixelHeight as String] as? Int,
              (1...4096).contains(width), (1...4096).contains(height),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == width, image.height == height else { throw invalid }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image).perform([request])
        guard let results = request.results, results.count == 1,
              let qr = results[0].barcodeDescriptor as? CIQRCodeDescriptor,
              (1...40).contains(qr.symbolVersion) else { throw invalid }

        // A single QR byte-mode segment, as in scripts/decode-qr-screenshot.swift.
        // A text conversion would corrupt binary Protobuf payloads.
        let bytes = qr.errorCorrectedPayload
        let offset = qr.symbolVersion < 10 ? 1 : 2
        guard bytes.count > offset, bytes[0] >> 4 == 4 else { throw invalid }
        let count = (1...offset).reduce(Int(bytes[0] & 15)) { ($0 << 8) | Int(bytes[$1]) } >> 4
        guard (1...1568).contains(count), offset + count < bytes.count,
              bytes[offset + count] & 15 == 0 else { throw invalid }
        return (offset..<(offset + count)).map { bytes[$0] << 4 | bytes[$0 + 1] >> 4 }
    }
}
