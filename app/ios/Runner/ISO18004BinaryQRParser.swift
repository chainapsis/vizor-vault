import CoreImage
import Foundation

/// Fail-closed ISO 18004-2015 §7.4 bitstream parser for extracting raw Byte-mode
/// payloads from `CIQRCodeDescriptor.errorCorrectedPayload`.
///
/// Apple's `AVMetadataMachineReadableCodeObject.stringValue` decodes Byte-mode QR
/// codes via text heuristics (UTF-8 / ISO-8859-1 / Shift-JIS), corrupting arbitrary
/// binary bytes. Reading `errorCorrectedPayload` directly recovers the exact
/// Reed-Solomon-corrected data codewords losslessly.
enum ISO18004BinaryQRParser {
  /// Maximum Byte-mode payload accepted from a single QR frame (matches Rust
  /// `MAX_BINARY_QR_FRAME_BYTES` with headroom for non-Vault QRs).
  static let maxPayloadBytes = 4096

  /// Returns `true` if `data` starts with the canonical Mode B Protobuf v1
  /// `QRFrame` prefix (`0x08 0x01 0x10`).
  static func isBinaryQRFramePrefix(_ data: Data) -> Bool {
    data.count >= 4 && data[0] == 0x08 && data[1] == 0x01 && data[2] == 0x10
  }

  /// Extracts raw Byte-mode payload bytes from a `CIQRCodeDescriptor`.
  /// Returns `nil` if the descriptor version is out of range (1...40) or the
  /// bitstream is malformed, truncated, or contains non-Byte/non-ECI segments.
  static func extractRawBytes(from descriptor: CIQRCodeDescriptor) -> Data? {
    extractRawBytes(
      errorCorrectedPayload: descriptor.errorCorrectedPayload,
      symbolVersion: descriptor.symbolVersion
    )
  }

  /// Pure bitstream entry point (testable without CoreImage hardware descriptors).
  static func extractRawBytes(errorCorrectedPayload: Data, symbolVersion: Int) -> Data? {
    guard (1...40).contains(symbolVersion), !errorCorrectedPayload.isEmpty else {
      return nil
    }
    let cciBits = symbolVersion <= 9 ? 8 : 16
    var reader = BitReader(data: errorCorrectedPayload)
    var output = Data()
    var sawByteSegment = false

    while reader.remainingBits >= 4 {
      guard let mode = reader.readBits(4) else { return nil }
      switch mode {
      case 0b0000:
        // Terminator: end of data segments.
        return sawByteSegment ? output : nil

      case 0b0111:
        // ECI header (ISO 18004-2015 §7.4.2):
        // - 0xxxxxxx -> 1-byte assignment (0..127)
        // - 10xxxxxx xxxxxxxx -> 2-byte assignment (128..16383)
        // - 110xxxxx xxxxxxxx xxxxxxxx -> 3-byte assignment (16384..999999)
        guard let first = reader.readBits(8) else { return nil }
        if (first & 0x80) == 0 {
          // 1 byte total
        } else if (first & 0xC0) == 0x80 {
          guard reader.readBits(8) != nil else { return nil }
        } else if (first & 0xE0) == 0xC0 {
          guard reader.readBits(16) != nil else { return nil }
        } else {
          // Invalid ECI prefix (111xxxxx)
          return nil
        }

      case 0b0100:
        // Byte mode (ISO 18004-2015 §7.4.5): read CCI then `count` 8-bit bytes.
        guard let count = reader.readBits(cciBits) else { return nil }
        guard output.count + count <= maxPayloadBytes else { return nil }
        guard reader.remainingBits >= count * 8 else { return nil }
        output.reserveCapacity(output.count + count)
        for _ in 0..<count {
          guard let byte = reader.readBits(8) else { return nil }
          output.append(UInt8(truncatingIfNeeded: byte))
        }
        sawByteSegment = true

      default:
        // Fail closed on non-Byte modes (Numeric 0001, Alphanumeric 0010,
        // Structured Append 0011, Kanji 1000, FNC1, etc.).
        return nil
      }
    }

    return sawByteSegment ? output : nil
  }

  private struct BitReader {
    private let bytes: [UInt8]
    private var bitOffset: Int = 0

    init(data: Data) {
      self.bytes = Array(data)
    }

    var remainingBits: Int {
      (bytes.count * 8) - bitOffset
    }

    mutating func readBits(_ count: Int) -> Int? {
      guard count >= 0, count <= 31, remainingBits >= count else {
        return nil
      }
      var result = 0
      var remaining = count
      while remaining > 0 {
        let byteIndex = bitOffset >> 3
        let bitInByte = bitOffset & 7
        let available = 8 - bitInByte
        let take = min(remaining, available)
        let shift = available - take
        let mask = (1 << take) - 1
        let chunk = (Int(bytes[byteIndex]) >> shift) & mask
        result = (result << take) | chunk
        bitOffset += take
        remaining -= take
      }
      return result
    }
  }
}
