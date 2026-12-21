import Foundation
import CoreGraphics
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
import ImageIO

// Host-only software decoder; this does not exercise a camera or iOS runtime.
let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "artifacts/qr-fixture")
let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("frames.json"))) as! [String: Any]
let expected = manifest["frames"] as! [String]
let mode = CommandLine.arguments.dropFirst(2).first
let indexedAccount = mode == "--indexed-account"
let accountCaptures = mode == "--account-captures" || indexedAccount
let expectedCaptures = expected.map { $0.lowercased() }
let rasters: [URL]
if accountCaptures {
  guard (1...6).contains(expected.count), Set(expected).count == expected.count else {
    fatalError("Invalid expected account QR cycle")
  }
  rasters = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    .filter { $0.lastPathComponent.hasPrefix("capture-") && $0.pathExtension == "png" }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
  guard (1...80).contains(rasters.count) else { fatalError("Invalid account capture count") }
} else {
  rasters = expected.indices.map { root.appendingPathComponent(String(format: "frame-%03d.png", $0)) }
}
var decoded: [String] = []
for (index, png) in rasters.enumerated() {
  let image: CGImage
  if FileManager.default.fileExists(atPath: png.path) {
    guard let source = CGImageSourceCreateWithURL(png as CFURL, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
          let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
          let height = properties[kCGImagePropertyPixelHeight as String] as? Int,
          width > 0, height > 0, width <= 4096, height <= 4096,
          let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil),
          decoded.width == width, decoded.height == height else {
      fatalError("Invalid PNG raster")
    }
    image = decoded
  } else {
    guard !accountCaptures else { fatalError("Missing account capture PNG") }
    let url = root.appendingPathComponent(String(format: "frame-%03d.pgm", index))
    let source = try Data(contentsOf: url)
    var offset = 0
    func line() throws -> String {
      guard let end = source[offset...].firstIndex(of: 10), end - offset < 128 else {
        throw NSError(domain: "InvalidRaster", code: 1)
      }
      defer { offset = end + 1 }
      return String(decoding: source[offset..<end], as: UTF8.self)
    }
    guard try line() == "P5" else { fatalError("Expected PGM") }
    let dimensions = try line().split(separator: " ").compactMap { Int($0) }
    guard dimensions.count == 2, dimensions[0] == dimensions[1], dimensions[0] <= 2048,
          dimensions[0] > 0, try line() == "255" else { fatalError("Invalid raster dimensions") }
    let width = dimensions[0]
    let pixels = Data(source[offset...])
    guard pixels.count == width * width,
          let provider = CGDataProvider(data: pixels as CFData),
          let decoded = CGImage(width: width, height: width, bitsPerComponent: 8, bitsPerPixel: 8,
            bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
      else { fatalError("Invalid raster pixels") }
    image = decoded
  }
  let request = VNDetectBarcodesRequest()
  request.symbologies = [.qr]
  try VNImageRequestHandler(cgImage: image).perform([request])
  guard let results = request.results, results.count == 1,
        let payload = qrBytes(results[0]).map({ "vq:" + $0.map { String(format: "%02x", $0) }.joined() }),
        accountCaptures ? expectedCaptures.contains(payload) : payload == expected[index].lowercased() else {
    fatalError("QR raster did not decode to its exact original fragment")
  }
  decoded.append(payload)
}
if accountCaptures {
  guard Set(decoded) == Set(expectedCaptures) else { fatalError("Account captures omit an expected binary fragment") }
  if indexedAccount && decoded != expectedCaptures {
    fatalError("Creation account QR pixels do not match their frame indices")
  }
  // Every sample matched an exact fragment, including its sequence/total.
  // Supply one ordered cycle to the unchanged canonical-PROTOBUF verifier.
  let samples = decoded
  decoded = expectedCaptures.map { fragment in
    samples.first(where: { $0 == fragment })!.lowercased()
  }
}
let result: [String: Any] = ["synthetic": true, "decoder": "macOS Vision QR software raster", "frames": decoded]
try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
  .write(to: root.appendingPathComponent("decoded-frames.json"))
print("Decoded \(decoded.count) generated QR rasters to exact binary fragments; camera behavior remains unverified.")
