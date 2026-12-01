import Foundation
import CoreGraphics
import Vision
import ImageIO

// Host-only software decoder; this does not exercise a camera or iOS runtime.
let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "artifacts/qr-fixture")
let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("frames.json"))) as! [String: Any]
let expected = manifest["frames"] as! [String]
var decoded: [String] = []
for (index, frame) in expected.enumerated() {
  let png = root.appendingPathComponent(String(format: "frame-%03d.png", index))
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
        let payload = results[0].payloadStringValue, payload == frame else {
    fatalError("QR raster did not decode to its exact original fragment")
  }
  decoded.append(payload)
}
let result: [String: Any] = ["synthetic": true, "decoder": "macOS Vision QR software raster", "frames": decoded]
try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
  .write(to: root.appendingPathComponent("decoded-frames.json"))
print("Decoded \(decoded.count) generated QR rasters to exact UR fragments; camera behavior remains unverified.")
