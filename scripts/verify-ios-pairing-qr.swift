import CoreGraphics
import Foundation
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

private let requiredTest =
  "VaultTests/testViewingAccountRevealExportsSingleAccountMapAndReadsRootOnceForPINCheckNeverSeed()"
private let evidenceName = "native-pairing-qr-evidence.bin"
private let evidenceSchema = "vault.ios-pairing-qr-evidence.v1"
private let maximumEvidenceBytes = 96 * 1024
private let primaryFrames = 2
private let maximumSide = 117
private let quietZone = 4
private let moduleScale = 6

private struct VerificationFailure: Error, CustomStringConvertible {
  let description: String
}

private func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
  guard condition() else { throw VerificationFailure(description: message) }
}

@discardableResult
private func run(_ executable: String, _ arguments: [String], cwd: URL? = nil) throws -> Data {
  let process = Process()
  let stdout = Pipe(), stderr = Pipe()
  process.executableURL = URL(fileURLWithPath: executable)
  process.arguments = arguments
  process.currentDirectoryURL = cwd
  process.standardOutput = stdout
  process.standardError = stderr
  try process.run()
  process.waitUntilExit()
  let output = stdout.fileHandleForReading.readDataToEndOfFile()
  let error = stderr.fileHandleForReading.readDataToEndOfFile()
  guard process.terminationReason == .exit, process.terminationStatus == 0 else {
    let detail = String(decoding: error.isEmpty ? output : error, as: UTF8.self)
    throw VerificationFailure(
      description: "Command failed (\(process.terminationStatus)): \(executable) \(arguments.joined(separator: " "))\n\(detail)"
    )
  }
  return output
}

private func jsonObject(_ data: Data, label: String) throws -> [String: Any] {
  guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
    throw VerificationFailure(description: "\(label) is not a JSON object")
  }
  return value
}

private func integer(_ value: Any?, label: String) throws -> Int {
  guard let number = value as? NSNumber,
        CFGetTypeID(number) != CFBooleanGetTypeID() else {
    throw VerificationFailure(description: "\(label) is not an integer")
  }
  let result = number.intValue
  try require(number.doubleValue == Double(result), "\(label) is not an exact integer")
  return result
}

private func decodeHex(_ value: String) throws -> Data {
  try require(!value.isEmpty && value.utf8.count <= 4096 && value.utf8.count.isMultiple(of: 2),
              "expectedProtobuf has an invalid length")
  try require(value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) },
              "expectedProtobuf must be lowercase hex")
  var bytes = Data(capacity: value.utf8.count / 2)
  var index = value.startIndex
  while index < value.endIndex {
    let next = value.index(index, offsetBy: 2)
    guard let byte = UInt8(value[index..<next], radix: 16) else {
      throw VerificationFailure(description: "expectedProtobuf contains invalid hex")
    }
    bytes.append(byte)
    index = next
  }
  return bytes
}

private func loadEvidence(from bundle: URL) throws -> Data {
  let detailsData = try run("/usr/bin/xcrun", [
    "xcresulttool", "get", "test-results", "test-details", "--path", bundle.path,
    "--test-id", requiredTest, "--compact",
  ])
  let details = try jsonObject(detailsData, label: "pairing test details")
  try require(details["testIdentifier"] as? String == requiredTest,
              "xcresult returned a different pairing test")
  try require(details["testResult"] as? String == "Passed", "pairing test did not pass")
  guard let runs = details["testRuns"] as? [[String: Any]] else {
    throw VerificationFailure(description: "pairing test has no run details")
  }
  try require(runs.count == 1 && runs[0]["result"] as? String == "Passed",
              "pairing test must pass exactly once")

  let temporary = FileManager.default.temporaryDirectory
    .appendingPathComponent("vault-ios-pairing-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: temporary) }
  _ = try run("/usr/bin/xcrun", [
    "xcresulttool", "export", "attachments", "--path", bundle.path,
    "--test-id", requiredTest, "--filter", "*native-pairing-qr-evidence*",
    "--output-path", temporary.path,
  ])
  let manifest = try JSONSerialization.jsonObject(
    with: Data(contentsOf: temporary.appendingPathComponent("manifest.json")))
  guard let entries = manifest as? [[String: Any]], entries.count == 1,
        entries[0]["testIdentifier"] as? String == requiredTest,
        let attachments = entries[0]["attachments"] as? [[String: Any]],
        attachments.count == 1 else {
    throw VerificationFailure(description: "expected exactly one pairing evidence attachment")
  }
  let attachment = attachments[0]
  try require(attachment["isAssociatedWithFailure"] as? Bool == false,
              "pairing evidence is associated with a failure")
  guard let exported = attachment["exportedFileName"] as? String,
        !exported.isEmpty, URL(fileURLWithPath: exported).lastPathComponent == exported else {
    throw VerificationFailure(description: "pairing evidence has an unsafe exported filename")
  }
  let root = temporary.resolvingSymlinksInPath()
  let source = temporary.appendingPathComponent(exported).resolvingSymlinksInPath()
  try require(source.deletingLastPathComponent() == root, "pairing evidence escaped export directory")
  let evidence = try Data(contentsOf: source, options: [.mappedIfSafe])
  try require(!evidence.isEmpty && evidence.count <= maximumEvidenceBytes,
              "pairing evidence exceeds its bound")
  return evidence
}

private func raster(size: Int, modules: Data, index: Int) throws -> CGImage {
  let width = (size + quietZone * 2) * moduleScale
  var pixels = [UInt8](repeating: 255, count: width * width)
  for row in 0..<size {
    for column in 0..<size {
      let bit = row * size + column
      guard modules[bit / 8] & (0x80 >> (bit % 8)) != 0 else { continue }
      let firstY = (row + quietZone) * moduleScale
      let firstX = (column + quietZone) * moduleScale
      for y in firstY..<(firstY + moduleScale) {
        pixels.replaceSubrange(
          (y * width + firstX)..<(y * width + firstX + moduleScale),
          with: repeatElement(0, count: moduleScale)
        )
      }
    }
  }
  let data = Data(pixels)
  guard let provider = CGDataProvider(data: data as CFData),
        let image = CGImage(
          width: width, height: width, bitsPerComponent: 8, bitsPerPixel: 8,
          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
          bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
          decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ) else {
    throw VerificationFailure(description: "could not rasterize pairing frame \(index)")
  }
  return image
}

private func verifyEvidence(_ evidence: Data, root: URL) throws -> (frames: Int, protobufBytes: Int) {
  // The current account frame kind is fixed by the protocol.
  let accountPrefix: [UInt8] = [8, 1, 16, 1]
  try require((5...maximumEvidenceBytes).contains(evidence.count), "invalid pairing packet size")
  var offset = 4 + evidence.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
  try require(offset > 4 && offset < evidence.count, "invalid pairing metadata size")
  let document = try jsonObject(evidence.subdata(in: 4..<offset), label: "pairing evidence")
  try require(Set(document.keys) == ["schema", "syntheticOnly", "expectedProtobuf", "frameSizes"],
              "pairing evidence keys differ")
  try require(document["schema"] as? String == evidenceSchema, "pairing evidence schema differs")
  try require(document["syntheticOnly"] as? Bool == true,
              "pairing evidence is not marked synthetic-only")
  guard let expectedHex = document["expectedProtobuf"] as? String,
        let sizes = document["frameSizes"] as? [Any] else {
    throw VerificationFailure(description: "pairing evidence fields have invalid types")
  }
  let expected = try decodeHex(expectedHex)
  try require(sizes.count == primaryFrames, "pairing frame count differs from the current account profile")
  var decoded = [[UInt8]]()
  decoded.reserveCapacity(sizes.count)
  for (index, value) in sizes.enumerated() {
    let size = try integer(value, label: "pairing frame \(index) size")
    try require((21...maximumSide).contains(size) && size % 4 == 1,
                "pairing frame \(index) size is out of bounds")
    let end = offset + (size * size + 7) / 8
    try require(end <= evidence.count, "truncated pairing frame \(index)")
    try require(evidence[end - 1] & 0x7f == 0, "invalid pairing frame \(index) padding")
    let modules = evidence.subdata(in: offset..<end)
    offset = end
    let request = VNDetectBarcodesRequest()
    request.symbologies = [.qr]
    try VNImageRequestHandler(cgImage: raster(size: size, modules: modules, index: index))
      .perform([request])
    guard let results = request.results, results.count == 1,
          let payload = qrBytes(results[0]) else {
      throw VerificationFailure(description: "macOS Vision did not decode exactly one QR in frame \(index)")
    }
    let fragment = Array(payload)
    try require(fragment.starts(with: accountPrefix),
                "pairing frame \(index) is not a binary account QR")
    decoded.append(fragment)
  }
  try require(offset == evidence.count, "trailing pairing evidence bytes")

  let artifact = root.appendingPathComponent("artifacts/ios-native-pairing", isDirectory: true)
  try FileManager.default.createDirectory(at: artifact, withIntermediateDirectories: true)
  let expectedPath = artifact.appendingPathComponent("expected.pb")
  let framesPath = artifact.appendingPathComponent("decoded-frames.json")
  try expected.write(to: expectedPath, options: .atomic)
  try JSONSerialization.data(withJSONObject: [
    "synthetic": true,
    "decoder": "macOS Vision QR software raster",
    "frames": decoded,
  ], options: [.prettyPrinted, .sortedKeys]).write(to: framesPath, options: .atomic)
  let output = try run("/usr/bin/env", [
    "cargo", "run", "--locked", "-q", "-p", "vizor-vault-test-host", "--",
    "verify-account-export-frames",
    framesPath.path, expectedPath.path,
  ], cwd: root)
  if !output.isEmpty { FileHandle.standardOutput.write(output) }
  let report = try JSONSerialization.data(withJSONObject: [
    "result": "passed",
    "test": requiredTest,
    "attachment": evidenceName,
    "schema": evidenceSchema,
    "frameCount": decoded.count,
    "expectedProtobufBytes": expected.count,
    "decoder": "macOS Vision QR software raster",
    "scope": "synthetic native matrices and software raster decode; no camera or physical-device claim",
  ], options: [.prettyPrinted, .sortedKeys])
  try report.write(to: artifact.appendingPathComponent("report.json"), options: .atomic)
  return (decoded.count, expected.count)
}

guard CommandLine.arguments.count == 2 else {
  throw VerificationFailure(description: "usage: verify-ios-pairing-qr.swift <RunnerTests.xcresult>")
}
let script = URL(fileURLWithPath: #filePath).standardizedFileURL
let root = script.deletingLastPathComponent().deletingLastPathComponent()
let bundle = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
var isDirectory: ObjCBool = false
try require(FileManager.default.fileExists(atPath: bundle.path, isDirectory: &isDirectory)
              && isDirectory.boolValue, "xcresult bundle does not exist")
let evidence = try loadEvidence(from: bundle)
let result = try verifyEvidence(evidence, root: root)
print("Verified \(result.frames) attached native account QR frames against \(result.protobufBytes) exact canonical account-map PROTOBUF bytes on the macOS host.")
