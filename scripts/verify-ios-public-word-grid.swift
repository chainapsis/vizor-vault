import Foundation
import ImageIO
import Vision

// Host only. Bind the existing synthetic screenshot to the position-only
// accessibility frames. Never print recognized text or put it in a receipt.
func matchesPublicGrid(_ png: URL, _ layout: URL) throws -> Bool {
  let cells = try JSONDecoder().decode([[Double]].self, from: Data(contentsOf: layout))
  guard cells.count == 24,
        let source = CGImageSourceCreateWithURL(png as CFURL, nil),
        CGImageSourceGetCount(source) == 1,
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
        let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
        let height = properties[kCGImagePropertyPixelHeight as String] as? Int,
        (1...4096).contains(width), (1...4096).contains(height),
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
        image.width == width, image.height == height else { return false }

  let request = VNRecognizeTextRequest()
  request.recognitionLevel = .accurate
  request.usesLanguageCorrection = false
  try VNImageRequestHandler(cgImage: image).perform([request])
  guard let observations = request.results else { return false }
  var used = Set<Int>()
  var previous: CGRect?
  for (index, cell) in cells.enumerated() {
    guard cell.count == 4, cell.allSatisfy({ (0...1).contains($0) }),
          cell[2] > 0, cell[3] > 0, cell[0] + cell[2] <= 1, cell[1] + cell[3] <= 1
    else { return false }
    let frame = CGRect(x: cell[0], y: cell[1], width: cell[2], height: cell[3])
    if let previous {
      let sameRow = abs(frame.midY - previous.midY) < frame.height / 4
      guard sameRow ? frame.midX > previous.midX : frame.midY > previous.midY else { return false }
    }
    previous = frame
    // Flutter draws the number above the word. Vision uses a bottom-left origin.
    let matches = observations.indices.filter {
      let box = observations[$0].boundingBox
      let center = CGPoint(x: box.midX, y: 1 - box.midY)
      return frame.contains(center) && center.y > frame.midY
    }
    guard matches.count == 1, let match = matches.first, used.insert(match).inserted,
          observations[match].topCandidates(1).first?.string == (index == 23 ? "art" : "abandon")
    else { return false }
  }
  return true
}

guard CommandLine.arguments.count == 3,
      (try? matchesPublicGrid(URL(fileURLWithPath: CommandLine.arguments[1]),
                              URL(fileURLWithPath: CommandLine.arguments[2]))) == true else {
  FileHandle.standardError.write(Data("Public fixture word grid did not match all 24 positions.\n".utf8))
  exit(1)
}
