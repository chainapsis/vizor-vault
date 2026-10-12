import Foundation
import CoreGraphics
import Vision

// Host-only software decoder; this does not exercise a camera or iOS runtime.
let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "artifacts/qr-fixture")
let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("frames.json"))) as! [String: Any]
let expected = manifest["frames"] as! [String]
var decoded: [String] = []
for (index, frame) in expected.enumerated() {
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
        let image = CGImage(width: width, height: width, bitsPerComponent: 8, bitsPerPixel: 8,
          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
          provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { fatalError("Invalid raster pixels") }
  let request = VNDetectBarcodesRequest()
  request.symbologies = [.qr]
  try VNImageRequestHandler(cgImage: image).perform([request])
  guard let results = request.results, results.count == 1,
        let payload = results[0].payloadStringValue, payload == frame else {
    fatalError("QR raster did not decode to its exact original fragment")
  }
  decoded.append(payload)
}
let result: [String: Any] = ["synthetic": true, "decoder": "macOS Vision QR software raster", "frames": decoded]
try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
  .write(to: root.appendingPathComponent("decoded-frames.json"))
print("Decoded \(decoded.count) generated QR rasters to exact UR fragments; camera behavior remains unverified.")
