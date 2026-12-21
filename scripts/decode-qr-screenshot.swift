import Foundation
import CoreGraphics
import ImageIO
import Vision
import CoreImage

// Vision's payloadData includes mode, length and padding codewords.
// Extract the one Byte Mode segment without passing through a string decoder.
private func qrBytes(_ observation: VNBarcodeObservation) -> Data? {
  guard let qr = observation.barcodeDescriptor as? CIQRCodeDescriptor,
        (1...40).contains(qr.symbolVersion) else { return nil }
  let data = qr.errorCorrectedPayload
  let offset = qr.symbolVersion < 10 ? 1 : 2
  guard data.count > offset, data[0] >> 4 == 4 else { return nil }
  let count = (1...offset).reduce(Int(data[0] & 15)) { ($0 << 8) | Int(data[$1]) } >> 4
  guard (1...1568).contains(count), offset + count < data.count,
        data[offset + count] & 15 == 0 else { return nil }
  return Data((offset..<(offset + count)).map { data[$0] << 4 | data[$0 + 1] >> 4 })
}

// Host-only decoding of an actual app screenshot. Sensor acquisition and
// physical camera reliability are separate acceptance gates.
guard CommandLine.arguments.count == 3 else {
  fatalError("Expected a screenshot and a fresh JSON destination")
}
let input = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
let bytes = try Data(contentsOf: input)
guard bytes.count > 0, bytes.count <= 16 * 1024 * 1024,
      !FileManager.default.fileExists(atPath: output.path),
      let source = CGImageSourceCreateWithData(bytes as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
      let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
      let height = properties[kCGImagePropertyPixelHeight as String] as? Int,
      width > 0, height > 0, width <= 4096, height <= 4096,
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      image.width == width, image.height == height else {
  fatalError("Invalid or oversized screenshot")
}
let request = VNDetectBarcodesRequest()
request.symbologies = [.qr]
try VNImageRequestHandler(cgImage: image).perform([request])
guard let results = request.results, results.count == 1,
      let frame = qrBytes(results[0]).map({ "vq:" + $0.map { String(format: "%02x", $0) }.joined() }),
      frame.hasPrefix("vq:080110"), frame.utf8.count <= 4096 else {
  fatalError("Expected exactly one bounded binary QR in the actual screenshot")
}
let report: [String: Any] = [
  "synthetic": true, "decoder": "macOS Vision actual app screenshot",
  "width": width, "height": height, "frames": [frame]
]
try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
  .write(to: output, options: [.withoutOverwriting])
