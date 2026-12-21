import XCTest
@testable import Runner

final class ISO18004BinaryQRParserTests: XCTestCase {

  /// Helper to pack arbitrary bit sequences into ISO 18004 MSB-first bytes.
  private struct BitWriter {
    private(set) var bytes: [UInt8] = []
    private var current: UInt8 = 0
    private var usedBits: Int = 0

    mutating func write(_ value: Int, bits: Int) {
      for i in stride(from: bits - 1, through: 0, by: -1) {
        let bit = UInt8((value >> i) & 1)
        current = (current << 1) | bit
        usedBits += 1
        if usedBits == 8 {
          bytes.append(current)
          current = 0
          usedBits = 0
        }
      }
    }

    mutating func finish() -> Data {
      if usedBits > 0 {
        bytes.append(current << (8 - usedBits))
        current = 0
        usedBits = 0
      }
      return Data(bytes)
    }
  }

  private func encodeByteSegment(_ payload: [UInt8], version: Int, eci: [UInt8]? = nil) -> Data {
    var w = BitWriter()
    if let eci {
      w.write(0b0111, bits: 4)
      for b in eci { w.write(Int(b), bits: 8) }
    }
    w.write(0b0100, bits: 4)
    w.write(payload.count, bits: version <= 9 ? 8 : 16)
    for b in payload { w.write(Int(b), bits: 8) }
    w.write(0b0000, bits: 4)
    return w.finish()
  }

  func testExtractsLosslessBinaryPayloadVersion1To9() {
    let payload: [UInt8] = [0x08, 0x01, 0x10, 0x02, 0xFF, 0xFE, 0x00, 0x80, 0xC0, 0x45, 0x00, 0x00, 0x00, 0x00]
    let codewordData = encodeByteSegment(payload, version: 5)
    let decoded = ISO18004BinaryQRParser.extractRawBytes(
      errorCorrectedPayload: codewordData,
      symbolVersion: 5
    )
    XCTAssertEqual(decoded, Data(payload))
    XCTAssertTrue(ISO18004BinaryQRParser.isBinaryQRFramePrefix(decoded!))
  }

  func testExtractsLosslessBinaryPayloadVersion10To26And27To40() {
    let payload = (0..<300).map { UInt8($0 & 0xFF) }
    for version in [10, 24, 25, 27, 40] {
      let codewordData = encodeByteSegment(payload, version: version)
      let decoded = ISO18004BinaryQRParser.extractRawBytes(
        errorCorrectedPayload: codewordData,
        symbolVersion: version
      )
      XCTAssertEqual(decoded, Data(payload), "Failed for QR version \(version)")
    }
  }

  func testSkipsOneTwoAndThreeByteECIHeaders() {
    let payload: [UInt8] = [0x08, 0x01, 0x10, 0x01, 0xDE, 0xAD, 0xBE, 0xEF]
    let eciCases: [[UInt8]] = [
      [0x1A],                   // 1-byte ECI (UTF-8 = 26)
      [0x80, 0x80],             // 2-byte ECI
      [0xC0, 0x01, 0x00],       // 3-byte ECI
    ]
    for eci in eciCases {
      let codewordData = encodeByteSegment(payload, version: 12, eci: eci)
      let decoded = ISO18004BinaryQRParser.extractRawBytes(
        errorCorrectedPayload: codewordData,
        symbolVersion: 12
      )
      XCTAssertEqual(decoded, Data(payload))
    }
  }

  func testConcatenatesMultiSegmentByteModePayloads() {
    let part1: [UInt8] = [0x08, 0x01, 0x10, 0x03]
    let part2: [UInt8] = [0xFE, 0xED, 0xFA, 0xCE]
    var w = BitWriter()
    w.write(0b0100, bits: 4); w.write(part1.count, bits: 16)
    for b in part1 { w.write(Int(b), bits: 8) }
    w.write(0b0100, bits: 4); w.write(part2.count, bits: 16)
    for b in part2 { w.write(Int(b), bits: 8) }
    w.write(0b0000, bits: 4)

    let decoded = ISO18004BinaryQRParser.extractRawBytes(
      errorCorrectedPayload: w.finish(),
      symbolVersion: 15
    )
    XCTAssertEqual(decoded, Data(part1 + part2))
  }

  func testFailsClosedOnInvalidVersionTruncatedPayloadInvalidECIAndNonByteModes() {
    let valid = encodeByteSegment([0x08, 0x01, 0x10, 0x01], version: 5)
    // Out-of-range QR versions
    XCTAssertNil(ISO18004BinaryQRParser.extractRawBytes(errorCorrectedPayload: valid, symbolVersion: 0))
    XCTAssertNil(ISO18004BinaryQRParser.extractRawBytes(errorCorrectedPayload: valid, symbolVersion: 41))
    // Empty buffer
    XCTAssertNil(ISO18004BinaryQRParser.extractRawBytes(errorCorrectedPayload: Data(), symbolVersion: 5))
    // Truncated payload (claims 10 bytes, only 2 present)
    var trunc = BitWriter()
    trunc.write(0b0100, bits: 4); trunc.write(10, bits: 8)
    trunc.write(0xAA, bits: 8); trunc.write(0xBB, bits: 8)
    XCTAssertNil(ISO18004BinaryQRParser.extractRawBytes(errorCorrectedPayload: trunc.finish(), symbolVersion: 5))
    // Invalid ECI prefix (111xxxxx)
    let badEci = encodeByteSegment([0x01], version: 5, eci: [0xE0])
    XCTAssertNil(ISO18004BinaryQRParser.extractRawBytes(errorCorrectedPayload: badEci, symbolVersion: 5))
    // Alphanumeric mode (0010) rejected fail-closed
    var alnum = BitWriter()
    alnum.write(0b0010, bits: 4); alnum.write(2, bits: 9); alnum.write(0, bits: 11); alnum.write(0, bits: 4)
    XCTAssertNil(ISO18004BinaryQRParser.extractRawBytes(errorCorrectedPayload: alnum.finish(), symbolVersion: 5))
  }
}
