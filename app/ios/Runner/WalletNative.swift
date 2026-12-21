import Darwin
import Foundation

/// Borrows the Rust-owned packet. Only ciphertext, a private token and numeric status are copied.
final class IOSWalletReply {
  private struct Synthetic {
    let counter: Data
    let document: Data
    let extra: Data
  }
  private var buffer: VaultMobileBuffer
  let outcome: UInt32
  let waitMs: UInt64
  let token: Data
  private let ranges: [Range<Int>]
  private let synthetic: Synthetic?
  init(_ result: VaultNativeFinishResult) throws {
    var allocation = result.response
    guard result.status == 0, let pointer = allocation.data, (56...4096).contains(allocation.len) else {
      vault_mobile_free(allocation); throw IOSVaultFailure.native
    }
    func u32(_ at:Int) -> UInt32 { (0..<4).reduce(0) { ($0 << 8) | UInt32(pointer[at+$1]) } }
    let outcome = u32(0)
    guard outcome <= 8 else { vault_mobile_free(allocation); throw IOSVaultFailure.native }
    var cursor=44, ranges:[Range<Int>]=[]
    for _ in 0..<3 {
      guard cursor+4 <= allocation.len else { vault_mobile_free(allocation); throw IOSVaultFailure.native }
      let n=Int(u32(cursor));cursor+=4
      guard n <= allocation.len-cursor else { vault_mobile_free(allocation); throw IOSVaultFailure.native }
      ranges.append(cursor..<cursor+n);cursor+=n
    }
    guard cursor == allocation.len else { vault_mobile_free(allocation); throw IOSVaultFailure.native }
    self.outcome=outcome;self.waitMs=(0..<8).reduce(0) { ($0 << 8) | UInt64(pointer[4+$1]) }
    let tokenStorage = IOSWalletBytes(count: 32)
    tokenStorage.pointer.update(from: pointer.advanced(by: 12), count: 32)
    self.token = tokenStorage.erasingData(); self.ranges = ranges
    self.synthetic = nil
    self.buffer=allocation
    allocation=VaultMobileBuffer(data:nil,len:0)
  }
  #if DEBUG
  /// Test-only reply for fault/byte injection. Production replies always own
  /// their Rust buffer; this one carries bounded Swift bytes instead.
  init(outcome: UInt32, waitMs: UInt64 = 0, token: Data = Data(count: 32),
       counter: Data = Data(), document: Data = Data(), extra: Data = Data()) throws {
    guard outcome <= 8, token.count == 32,
          counter.count + document.count + extra.count <= 4096 else {
      throw IOSVaultFailure.native
    }
    self.outcome = outcome; self.waitMs = waitMs
    self.token = token
    self.ranges = []
    self.synthetic = Synthetic(counter: counter, document: document, extra: extra)
    self.buffer = VaultMobileBuffer(data: nil, len: 0)
  }
  #endif
  var counter: Data { synthetic?.counter ?? publicBytes(0) }
  var document: Data { synthetic?.document ?? publicBytes(1) }
  var hasToken: Bool { token.contains { $0 != 0 } }
  var extraCount: Int { synthetic?.extra.count ?? ranges[2].count }
  private func publicBytes(_ field:Int) -> Data {
    guard let p=buffer.data else { return Data() }
    return Data(bytes:p.advanced(by:ranges[field].lowerBound),count:ranges[field].count)
  }
  func withExtra<T>(_ body:(UnsafeBufferPointer<UInt8>) throws -> T) throws -> T {
    if let synthetic {
      return try synthetic.extra.withUnsafeBytes { try body($0.bindMemory(to: UInt8.self)) }
    }
    guard let p=buffer.data else { throw IOSVaultFailure.cancelled }
    return try body(UnsafeBufferPointer(start:p.advanced(by:ranges[2].lowerBound),count:ranges[2].count))
  }
  func close() {
    guard buffer.data != nil else { return }
    let owned=buffer;buffer=VaultMobileBuffer(data:nil,len:0);vault_mobile_free(owned)
  }
  deinit { close() }
}

struct IOSWalletPresentation: Equatable {
  let name: String
  let avatar: UInt8
  let confirmed: Bool
  let origin: UInt8
  let month: String?
  let session: IOSWalletSelectionSession

  init(_ bytes: UnsafeBufferPointer<UInt8>) throws {
    guard bytes.count == 149 else { throw IOSVaultFailure.corrupt }
    // Rust validated every field; native only splits the packet.
    let nameCount = Int(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
    guard nameCount <= IOSVaultAccountName.maxUTF8Bytes,
          let decoded = String(bytes: bytes[2..<(2 + nameCount)], encoding: .utf8) else {
      throw IOSVaultFailure.corrupt
    }
    name = decoded
    avatar = bytes[130]
    confirmed = bytes[131] == 1
    origin = bytes[132]
    month = bytes[133] == 1 ? String(bytes: bytes[134..<141], encoding: .ascii) : nil
    session = try IOSWalletSelectionSession(Data(bytes[141..<149]))
  }
}

/// Process-local freshness for the selected wallet. This is neither a wallet
/// identifier nor authorization; the wire form preserves the eight Rust bytes.
struct IOSWalletSelectionSession: Equatable {
  let bytes: Data

  init(_ bytes: Data) throws {
    guard bytes.count == 8 else { throw IOSVaultFailure.invalidInput }
    self.bytes = bytes
  }

  init?(wire: String) {
    guard wire.utf8.count == 16,
          wire.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
      return nil
    }
    var bytes = Data(); bytes.reserveCapacity(8)
    var index = wire.startIndex
    while index < wire.endIndex {
      let end = wire.index(index, offsetBy: 2)
      guard let byte = UInt8(wire[index..<end], radix: 16) else { return nil }
      bytes.append(byte); index = end
    }
    guard let parsed = try? Self(bytes) else { return nil }
    self = parsed
  }

  var wire: String { bytes.map { String(format: "%02x", $0) }.joined() }
}

enum IOSWalletNative {
  private static let empty = UnsafeBufferPointer<UInt8>(start: nil, count: 0)
  #if DEBUG
  /// XCTest-only reply injection for settlement bytes and worker faults. The
  /// closure receives the command and may call the real native command or
  /// return a bounded synthetic reply.
  static var testReplyHook: ((UInt32, () throws -> IOSWalletReply) throws -> IOSWalletReply)?
  #endif

  /// Every command forwards only its documented fields; fields 1/2 (document
  /// and counter) stay empty because Rust reads the installed vault area.
  private static func invoke(
    _ command: UInt32,
    root: UnsafeBufferPointer<UInt8> = .init(start: nil, count: 0),
    field3: UnsafeBufferPointer<UInt8> = .init(start: nil, count: 0),
    field4: UnsafeBufferPointer<UInt8> = .init(start: nil, count: 0),
    field5: Data = Data(), field6: Data = Data(), field7: Data = Data()
  ) throws -> IOSWalletReply {
    try field5.withUnsafeBytes { f5 in try field6.withUnsafeBytes { f6 in try field7.withUnsafeBytes { f7 in
      let fields = [root, empty, empty, field3, field4,
                    f5.bindMemory(to: UInt8.self), f6.bindMemory(to: UInt8.self), f7.bindMemory(to: UInt8.self)]
      return try withEncodedInput(fields) { input in
        try input.withBytes { bytes in
          let call = { try IOSWalletReply(vault_wallet_call(command, bytes.baseAddress, bytes.count)) }
          #if DEBUG
          if let hook = testReplyHook { return try hook(command, call) }
          #endif
          return try call()
        }
      }
    } } }
  }

  static func generateRoot() throws -> IOSWalletReply { try invoke(0, field7: Data([0])) }
  static func createEmptyDocument(root: UnsafeBufferPointer<UInt8>) throws -> IOSWalletReply {
    try invoke(1, root: root)
  }
  static func reserveAction(root: UnsafeBufferPointer<UInt8>, clock: Data,
                            authorization: Data = Data(), kind: Data) throws -> IOSWalletReply {
    try invoke(2, root: root, field5: clock, field6: authorization, field7: kind)
  }
  static func probe(root: UnsafeBufferPointer<UInt8>, pin: UnsafeBufferPointer<UInt8>,
                    material: UnsafeBufferPointer<UInt8>, clock: Data, token: Data) throws -> IOSWalletReply {
    try invoke(3, root: root, field3: pin, field4: material, field5: clock, field6: token)
  }
  static func acknowledge(token: Data) throws -> IOSWalletReply {
    try invoke(4, field6: token)
  }
  static func selectedRead(root: UnsafeBufferPointer<UInt8>, networkToken: Data) throws -> IOSWalletReply {
    try invoke(5, root: root, field6: networkToken)
  }
  static func authorizedRead(root: UnsafeBufferPointer<UInt8>, intent: UnsafeBufferPointer<UInt8>,
                             grant: Data) throws -> IOSWalletReply {
    try invoke(5, root: root, field4: intent, field7: grant)
  }
  static func lockReply() throws -> IOSWalletReply { try invoke(6) }
  static func lock() -> UInt32 {
    guard let reply = try? lockReply() else { return 5 }
    defer { reply.close() }
    return reply.outcome
  }
  static func documentHint() throws -> IOSWalletReply { try invoke(7) }
  static func validate(root: UnsafeBufferPointer<UInt8>, clock: Data) throws -> IOSWalletReply {
    try invoke(8, root: root, field5: clock)
  }
  static func cancel(token: Data) throws -> IOSWalletReply { try invoke(10, field6: token) }
  static func selectedPresentation() throws -> IOSWalletReply { try invoke(11) }
  static func presentation(root: UnsafeBufferPointer<UInt8>, name: UnsafeBufferPointer<UInt8>,
                           clock: Data, session: Data, avatar: Data) throws -> IOSWalletReply {
    try invoke(12, root: root, field4: name, field5: clock, field6: session, field7: avatar)
  }
  static func selectedBinding(token: Data = Data()) throws -> IOSWalletReply {
    try invoke(13, field6: token)
  }
  static func stageDraft(root: UnsafeBufferPointer<UInt8>, answers: UnsafeBufferPointer<UInt8>,
                         draft: UnsafeBufferPointer<UInt8>, checked: Data, metadata: Data) throws -> IOSWalletReply {
    try invoke(14, root: root, field3: answers, field4: draft, field6: checked, field7: metadata)
  }
  static func selectionSession() throws -> IOSWalletReply { try invoke(15) }
  static func capacityHint() throws -> IOSWalletReply { try invoke(16) }
  #if DEBUG
  static func beginAdditionTransfer() throws -> IOSWalletReply { try invoke(17) }
  #endif

  static func claimAdditionRecovery() throws -> IOSWalletReply { try invoke(18) }
  static func selectedWalletSummary(session: Data) throws -> IOSWalletReply {
    try invoke(21, field6: session)
  }
  static func selectedCredentialIdentity() throws -> IOSWalletReply { try invoke(22) }
  static func selectedDisplayIdentity(session: Data, generation: Data) throws -> IOSWalletReply {
    try invoke(27, field6: session, field7: generation)
  }
  static func commit(token: Data) throws -> IOSWalletReply { try invoke(33, field6: token) }
  static func observe(rootFact: UInt8) throws -> IOSWalletReply {
    try invoke(34, field7: Data([rootFact]))
  }

  // The ABI packet owns the only app-side copy of the borrowed root for this call.
  static func withEncodedInput<T>(
    _ fields: [UnsafeBufferPointer<UInt8>],
    _ body: (IOSWalletBytes) throws -> T
  ) throws -> T {
    let count = 32 + fields.reduce(0) { $0 + $1.count }
    guard fields.count == 8, count <= 4096 else { throw IOSVaultFailure.invalidInput }
    let input = IOSWalletBytes(count: count)
    defer { input.erase() }
    var offset = 0
    for field in fields {
      let n = UInt32(field.count)
      for shift in [24, 16, 8, 0] {
        input.pointer[offset] = UInt8(truncatingIfNeeded: n >> shift)
        offset += 1
      }
      if let p = field.baseAddress, field.count > 0 {
        input.pointer.advanced(by: offset).update(from: p, count: field.count)
      }
      offset += field.count
    }
    return try body(input)
  }

  static func clock() throws -> Data {
    var boot=timeval(), size=MemoryLayout<timeval>.size
    var mib:[Int32]=[CTL_KERN,KERN_BOOTTIME]
    guard sysctl(&mib,2,&boot,&size,nil,0)==0,size==MemoryLayout<timeval>.size,boot.tv_sec>=0,boot.tv_usec>=0 else { throw IOSVaultFailure.unavailable }
    var info=mach_timebase_info_data_t()
    guard mach_timebase_info(&info)==KERN_SUCCESS,info.denom>0 else { throw IOSVaultFailure.unavailable }
    let ticks=mach_continuous_time(),denom=UInt64(info.denom),numer=UInt64(info.numer)
    let (whole,overflow)=(ticks/denom).multipliedReportingOverflow(by:numer)
    let remainder=(ticks%denom)*numer/denom
    let (nanos,addOverflow)=whole.addingReportingOverflow(remainder)
    guard !overflow,!addOverflow else { throw IOSVaultFailure.storage }
    var bytes=Data()
    for value in [UInt64(boot.tv_sec),UInt64(boot.tv_usec),nanos/1_000_000] {
      var big=value.bigEndian;withUnsafeBytes(of:&big){bytes.append(contentsOf:$0)}
    }
    return bytes
  }
}

struct IOSWalletAttemptResult {
  let outcome: IOSWalletOutcome
  let delayMilliseconds: UInt64
  /// Change/read continuations only; account-reveal verification returns none.
  let continuation: Data
  let credentialIdentity: IOSWalletCredentialIdentity?
  let biometricEnrollmentRetired: Bool

  init(
    outcome: IOSWalletOutcome,
    delayMilliseconds: UInt64,
    continuation: Data,
    credentialIdentity: IOSWalletCredentialIdentity? = nil,
    biometricEnrollmentRetired: Bool = false
  ) {
    self.outcome = outcome
    self.delayMilliseconds = delayMilliseconds
    self.continuation = continuation
    self.credentialIdentity = credentialIdentity
    self.biometricEnrollmentRetired = biometricEnrollmentRetired
  }
}

struct IOSWalletCredentialIdentity: Equatable {
  let method: IOSWalletCredentialMethod
  let walletID: Data

  init(_ bytes: UnsafeBufferPointer<UInt8>) throws {
    guard bytes.count == 17,
          let method = IOSWalletCredentialMethod(rawValue: bytes[0]) else {
      throw IOSVaultFailure.storage
    }
    self.method = method
    walletID = Data(bytes: bytes.baseAddress!.advanced(by: 1), count: 16)
  }
}
