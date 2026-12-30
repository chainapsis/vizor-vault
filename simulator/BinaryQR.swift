import CoreImage
import CoreMedia
import Vision

/// Both cameras and the optical tests use this path. Never interpret binary
/// protobuf as a String, or pick an arbitrary QR from several observations.
enum BinaryQR {
    static func read(_ pixelBuffer: CVPixelBuffer) throws -> Data? {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:]).perform([request])
        guard let results = request.results, results.count == 1,
              let qr = results[0].barcodeDescriptor as? CIQRCodeDescriptor else { return nil }
        return bytes(qr.errorCorrectedPayload, version: qr.symbolVersion)
    }

    static func bytes(_ payload: Data, version: Int) -> Data? {
        guard (1...40).contains(version), let first = payload.first, first >> 4 == 4 else {
            return nil
        }
        let offset = version < 10 ? 1 : 2
        guard payload.count > offset else { return nil }
        let start = payload.startIndex
        let count = (1...offset).reduce(Int(first & 15)) {
            ($0 << 8) | Int(payload[start + $1])
        } >> 4
        guard (1...1568).contains(count), offset + count < payload.count,
              payload[start + offset + count] & 15 == 0 else { return nil }
        var result = Data(count: count)
        for index in 0..<count {
            let i = start + offset + index
            result[index] = payload[i] << 4 | payload[i + 1] >> 4
        }
        return result
    }
}
