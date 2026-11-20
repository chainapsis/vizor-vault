import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Vision

// Host-only public fixture input. Neither the camera sensor nor device custody
// is exercised by generating and decoding these plain-address QR rasters.
precondition(CommandLine.arguments.count == 2)
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let destination = URL(fileURLWithPath: CommandLine.arguments[1])
let source = try Data(contentsOf: root.appendingPathComponent("fixtures/native-vault/receive-addresses.json"))
let fixture = try JSONSerialization.jsonObject(with: source) as! [String: Any]
precondition(fixture["schema"] as? String == "seal.native-vault-receive.v1" && fixture["syntheticOnly"] as? Bool == true)
let cases = fixture["cases"] as! [[String: String]]
precondition(cases.count == 6)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
let imageContext = CIContext(options: [.useSoftwareRenderer: true])
var decoded: [[String: String]] = []
for (index, item) in cases.enumerated() {
  let text = item["address"]!
  precondition(text.utf8.count == 110 && text.hasPrefix("utest1"))
  let generator = CIFilter(name: "CIQRCodeGenerator")!
  generator.setValue(Data(text.utf8), forKey: "inputMessage")
  generator.setValue("M", forKey: "inputCorrectionLevel")
  let modules = generator.outputImage!
  let bitmap = imageContext.createCGImage(modules, from: modules.extent)!
  let scale = 8, margin = 4 * scale
  let width = bitmap.width * scale + 2 * margin
  let canvas = CGContext(data: nil, width: width, height: width, bitsPerComponent: 8,
    bytesPerRow: 4 * width, space: CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  canvas.setFillColor(CGColor(gray: 1, alpha: 1))
  canvas.fill(CGRect(x: 0, y: 0, width: width, height: width))
  canvas.interpolationQuality = .none
  canvas.draw(bitmap, in: CGRect(x: margin, y: margin, width: bitmap.width * scale, height: bitmap.height * scale))
  let image = canvas.makeImage()!
  let png = destination.appendingPathComponent(String(format: "frame-%03d.png", index))
  let writer = CGImageDestinationCreateWithURL(png as CFURL, "public.png" as CFString, 1, nil)!
  CGImageDestinationAddImage(writer, image, nil)
  precondition(CGImageDestinationFinalize(writer))
  let request = VNDetectBarcodesRequest()
  request.symbologies = [.qr]
  try VNImageRequestHandler(cgImage: image).perform([request])
  precondition(request.results?.count == 1 && request.results?.first?.payloadStringValue == text)
  decoded.append(["name": item["name"]!, "address": request.results!.first!.payloadStringValue!, "ownership": item["ownership"]!])
}
let manifest: [String: Any] = ["schema": "vault.receive-qr-decoded.v1", "syntheticOnly": true,
  "decoder": "macOS Vision QR software raster", "cases": decoded]
try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
  .write(to: destination.appendingPathComponent("receive-qr-decoded.json"), options: .atomic)
print("Decoded all six public plain-address QR rasters exactly; physical camera behavior remains unverified.")
