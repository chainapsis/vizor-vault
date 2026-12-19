import Darwin
import Foundation
import LocalAuthentication
import Security

/// Owns native sensitive bytes. Roots and seeds stay off Swift String/Data and Flutter.
final class IOSWalletBytes {
  let pointer: UnsafeMutablePointer<UInt8>
  let count: Int
  init(count: Int) {
    self.count = count; pointer = .allocate(capacity: max(1,count))
    pointer.initialize(repeating: 0, count: max(1,count))
  }
  func withBytes<T>(_ body: (UnsafeBufferPointer<UInt8>) throws -> T) rethrows -> T {
    try body(UnsafeBufferPointer(start:pointer,count:count))
  }
  func erase() {
    IOSSharedSpendBytes.erase(UnsafeMutableRawBufferPointer(start: pointer, count: max(1, count)))
  }

  /// All Data aliases share this allocation until the last consumer releases it.
  func erasingData() -> Data {
    Data(bytesNoCopy: pointer, count: count, deallocator: .custom { [self] _, _ in erase() })
  }

  /// The channel may retain its own copy after the source capability is retired.
  func transportCopy() -> Data {
    let copy = IOSWalletBytes(count: count)
    copy.pointer.update(from: pointer, count: count)
    return copy.erasingData()
  }

  static func tokenData(_ token: VaultNativeToken, prefix: UInt8? = nil) -> Data {
    withUnsafeBytes(of: token) { bytes in
      let offset = prefix == nil ? 0 : 1
      let storage = IOSWalletBytes(count: offset + bytes.count)
      if let prefix { storage.pointer[0] = prefix }
      UnsafeMutableRawBufferPointer(start: storage.pointer + offset, count: bytes.count)
        .copyMemory(from: bytes)
      return storage.erasingData()
    }
  }
  deinit { erase(); pointer.deallocate() }
}

/// Borrows the Rust-owned packet. Only ciphertext, a private token and numeric status are copied.
/// Wrong PIN or password entries reported by successful checks and not yet written. The count
/// lives in process memory only until the standard vault's log is reachable; later reports add
/// to it, saturating at 255.
enum IOSClearedFailureReports {
  private static let gate = NSLock()
  private static var listener: (() -> Void)?
  private static var waiting = 0
  static func install(_ value: (() -> Void)?) { gate.lock(); listener = value; gate.unlock() }
  static func publish(_ count: Int) {
    gate.lock(); waiting = min(255, waiting + count); let current = listener; gate.unlock()
    current?()
  }
  static func pending() -> Int { gate.lock(); defer { gate.unlock() }; return waiting }
  static func take() -> Int { gate.lock(); defer { gate.unlock() }; let count = waiting; waiting = 0; return count }
  /// Puts back a taken count whose write did not happen, without asking for another write.
  static func restore(_ count: Int) { gate.lock(); waiting = min(255, waiting + count); gate.unlock() }
}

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
  static func reserveRead(root: UnsafeBufferPointer<UInt8>, intent: UnsafeBufferPointer<UInt8>,
                          clock: Data, session: Data, kind: Data) throws -> IOSWalletReply {
    try invoke(2, root: root, field4: intent, field5: clock, field6: session, field7: kind)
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
  static func beginAdditionTransfer() throws -> IOSWalletReply { try invoke(17) }
  static func claimAdditionRecovery() throws -> IOSWalletReply { try invoke(18) }
  static func selectedWalletSummary(session: Data) throws -> IOSWalletReply {
    try invoke(21, field6: session)
  }
  static func selectedCredentialIdentity() throws -> IOSWalletReply { try invoke(22) }
  static func securityLog(_ command: UInt32, stored: Data, value: Data,
                          session: Data, walletID: Data) throws -> IOSWalletReply {
    try stored.withUnsafeBytes { storedBytes in
      try invoke(command, field4: storedBytes.bindMemory(to: UInt8.self),
                 field5: value, field6: session, field7: walletID)
    }
  }
  static func renewAddition(attempt: Data) throws -> IOSWalletReply {
    try invoke(26, field6: attempt)
  }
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

struct IOSWalletRootIdentity: Equatable {
  static let bound = IOSWalletRootIdentity()
  let service = "com.keplr.vizor.vault.wallet-root.v1"
  let account = "multi-wallet-root"
  let marker = Data("vizor-vault/multi-wallet-root/v1/64/device-passcode".utf8)
}

enum IOSWalletRootQueries {
  static let recordBytes = 64
  static func identity(_ value: IOSWalletRootIdentity = .bound) -> [String: Any] {
    let context = LAContext()
    context.interactionNotAllowed = true
    return [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: value.service,
      kSecAttrAccount as String: value.account,
      kSecAttrSynchronizable as String: false,
      kSecUseDataProtectionKeychain as String: true,
      kSecUseAuthenticationContext as String: context,
    ]
  }
  static func addition(_ value: CFData) -> CFDictionary {
    var query = identity()
    query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    query[kSecAttrGeneric as String] = IOSWalletRootIdentity.bound.marker
    query[kSecValueData as String] = value
    return query as CFDictionary
  }
  static func retrieval(returnData: Bool) -> CFDictionary {
    var query = identity()
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    query[kSecReturnAttributes as String] = true
    query[kSecReturnData as String] = returnData
    return query as CFDictionary
  }
  #if DEBUG
  // Isolated test fixtures clear their own root item.
  static func removal() -> CFDictionary { identity() as CFDictionary }
  #endif
  private static func validate(
    _ attributes: CFDictionary,
    requireData: Bool,
    mismatch: (IOSVaultInspectionIssue) -> Error
  ) throws -> CFData? {
    func value(_ key: CFString) -> CFTypeRef? {
      guard let raw = CFDictionaryGetValue(attributes, Unmanaged.passUnretained(key).toOpaque()) else { return nil }
      return unsafeBitCast(raw, to: CFTypeRef.self)
    }
    func equals(_ actual: CFTypeRef?, _ expected: CFTypeRef, _ type: CFTypeID) -> Bool {
      guard let actual, CFGetTypeID(actual) == type else { return false }
      return CFEqual(actual, expected)
    }
    let identity = IOSWalletRootIdentity.bound
    guard equals(value(kSecAttrService), identity.service as CFString, CFStringGetTypeID())
    else { throw mismatch(.serviceMismatch) }
    guard equals(value(kSecAttrAccount), identity.account as CFString, CFStringGetTypeID())
    else { throw mismatch(.accountMismatch) }
    guard equals(
      value(kSecAttrAccessible), kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      CFStringGetTypeID())
    else { throw mismatch(.accessibilityMismatch) }
    guard equals(value(kSecAttrGeneric), identity.marker as CFData, CFDataGetTypeID())
    else { throw mismatch(.policyMismatch) }
    // Security.framework materializes an opaque accessibility-only access
    // control even when addition specified no ACL. Its presence/CFEqual cannot
    // establish auth flags. The former WhenPasscodeSet class is rejected above;
    // every lookup independently forbids UI, including the actual data read.
    if let access = value(kSecAttrAccessControl) {
      guard CFGetTypeID(access) == SecAccessControlGetTypeID() else {
        throw mismatch(.accessControlMismatch)
      }
    }
    if let synchronizable = value(kSecAttrSynchronizable) {
      let type = CFGetTypeID(synchronizable)
      if type == CFBooleanGetTypeID() {
        guard !CFBooleanGetValue(unsafeBitCast(synchronizable, to: CFBoolean.self))
        else { throw mismatch(.synchronizationMismatch) }
      } else if type == CFNumberGetTypeID() {
        var number = 0.0
        guard CFNumberGetValue(
          unsafeBitCast(synchronizable, to: CFNumber.self), .doubleType, &number), number == 0
        else { throw mismatch(.synchronizationMismatch) }
      } else { throw mismatch(.synchronizationMismatch) }
    }
    guard requireData else {
      guard value(kSecValueData) == nil else { throw mismatch(.unexpectedData) }
      return nil
    }
    guard let raw = value(kSecValueData), CFGetTypeID(raw) == CFDataGetTypeID() else {
      throw mismatch(.unexpectedData)
    }
    let data = unsafeBitCast(raw, to: CFData.self)
    guard CFDataGetLength(data) == recordBytes else { throw mismatch(.keychainCorrupt) }
    return data
  }

  static func validate(_ attributes: CFDictionary, requireData: Bool) throws -> CFData? {
    try validate(attributes, requireData: requireData) { _ in IOSVaultFailure.custodyCorrupt }
  }

  static func validateForObservation(
    _ attributes: CFDictionary,
    requireData: Bool
  ) throws -> CFData? {
    try validate(attributes, requireData: requireData) { issue in
      IOSWalletRootObservationError(
        failure: .custodyCorrupt,
        issue: issue)
    }
  }
}

private struct IOSWalletRootObservationError: Error {
  let failure: IOSVaultFailure
  let issue: IOSVaultInspectionIssue
}

final class IOSWalletRootStore {
  let keychain: IOSVaultKeychain
  init(keychain: IOSVaultKeychain = IOSSystemVaultKeychain()) {
    self.keychain = keychain
  }

  func present() throws -> Bool {
    let (status, object) = keychain.copy(IOSWalletRootQueries.retrieval(returnData: false))
    switch status {
    case errSecItemNotFound: return false
    case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
      throw IOSVaultFailure.custodyCorrupt
    case errSecSuccess:
      guard let object, CFGetTypeID(object) == CFDictionaryGetTypeID() else { throw IOSVaultFailure.custodyCorrupt }
      _ = try IOSWalletRootQueries.validate(unsafeBitCast(object, to: CFDictionary.self), requireData: false)
      return true
    default: throw IOSVaultFailure.keychain(status).custodyReadFailure
    }
  }

  private static func queryObservationError(_ status: OSStatus) -> IOSWalletRootObservationError {
    let issue: IOSVaultInspectionIssue
    switch status {
    case errSecInteractionNotAllowed: issue = .interactionRequired
    case errSecNotAvailable: issue = .keychainUnavailable
    case errSecDecode: issue = .keychainCorrupt
    default: issue = .keychainFailure
    }
    let failure: IOSVaultFailure
    switch status {
    case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
      failure = .custodyCorrupt
    default:
      failure = IOSVaultFailure.keychain(status).custodyReadFailure
    }
    return IOSWalletRootObservationError(
      failure: failure,
      issue: issue)
  }

  fileprivate func presentForObservation() throws -> Bool {
    let (status, object) = keychain.copy(IOSWalletRootQueries.retrieval(returnData: false))
    switch status {
    case errSecItemNotFound: return false
    case errSecSuccess:
      guard let object, CFGetTypeID(object) == CFDictionaryGetTypeID() else {
        throw IOSWalletRootObservationError(
          failure: .custodyCorrupt,
          issue: .keychainCorrupt)
      }
      _ = try IOSWalletRootQueries.validateForObservation(
        unsafeBitCast(object, to: CFDictionary.self),
        requireData: false)
      return true
    default:
      throw Self.queryObservationError(status)
    }
  }

  func add(_ reply: IOSWalletReply) throws -> Data {
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == IOSWalletRootQueries.recordBytes else {
      throw IOSVaultFailure.storage
    }
    return try reply.withExtra { root in
      guard root.count == IOSWalletRootQueries.recordBytes,
            let pointer = root.baseAddress,
            let value = CFDataCreateWithBytesNoCopy(nil, pointer, root.count, kCFAllocatorNull)
      else { throw IOSVaultFailure.storage }
      let storeId = Data(bytes: pointer.advanced(by: 16), count: 16)
      let status = keychain.add(IOSWalletRootQueries.addition(value))
      guard status == errSecSuccess else { throw IOSVaultFailure.keychain(status) }
      return storeId
    }
  }

  func withFreshRoot<T>(
    _ body: (UnsafeBufferPointer<UInt8>) throws -> T
  ) throws -> T {
    try withBorrowedRoot(observing: false, body)
  }

  fileprivate func withFreshRootForObservation<T>(
    _ body: (UnsafeBufferPointer<UInt8>) throws -> T
  ) throws -> T {
    try withBorrowedRoot(observing: true, body)
  }

  private func withBorrowedRoot<T>(
    observing: Bool, _ body: (UnsafeBufferPointer<UInt8>) throws -> T
  ) throws -> T {
    // Security returns read-only CFData. Drain temporary framework references
    // on every exit and borrow the bytes directly through validation and use.
    try autoreleasepool {
      let (status, object) = keychain.copy(IOSWalletRootQueries.retrieval(returnData: true))
      guard status == errSecSuccess else {
        let error = Self.queryObservationError(status)
        if observing { throw error }
        throw error.failure
      }
      func corrupt() -> Error {
        if observing {
          return IOSWalletRootObservationError(failure: .custodyCorrupt, issue: .keychainCorrupt)
        }
        return IOSVaultFailure.custodyCorrupt
      }
      guard let object, CFGetTypeID(object) == CFDictionaryGetTypeID() else { throw corrupt() }
      let dictionary = unsafeBitCast(object, to: CFDictionary.self)
      let value = try observing
        ? IOSWalletRootQueries.validateForObservation(dictionary, requireData: true)
        : IOSWalletRootQueries.validate(dictionary, requireData: true)
      guard let data = value, let pointer = CFDataGetBytePtr(data) else { throw corrupt() }
      return try withExtendedLifetime((object, data)) {
        let root = UnsafeBufferPointer(start: pointer, count: IOSWalletRootQueries.recordBytes)
        return try body(root)
      }
    }
  }
}

/// Bounded native credential storage. UIKit renders only bullets for PINs and
/// clears the secure password field before this owner is transferred.
final class IOSWalletPIN {
  static let pinCount = Int(VAULT_LIMIT_PIN_DIGITS)
  static let count = pinCount
  static let passwordMinimum = Int(VAULT_LIMIT_PASSWORD_MIN_BYTES)
  static let passwordMaximum = Int(VAULT_LIMIT_PASSWORD_MAX_BYTES)
  let method: IOSWalletCredentialMethod
  private let bytes = IOSWalletBytes(count: passwordMaximum)
  private(set) var length = 0
  var isComplete: Bool {
    switch method {
    case .pin: return length == Self.pinCount
    case .password: return length >= Self.passwordMinimum && length <= Self.passwordMaximum
    }
  }

  init(method: IOSWalletCredentialMethod = .pin) { self.method = method }

  /// Adopts a complete bounded channel submission without constructing a String
  /// or retaining a codec view. Only this native owner reaches the worker.
  static func adoptingASCII(
    _ input: UnsafeBufferPointer<UInt8>, method: IOSWalletCredentialMethod
  ) -> IOSWalletPIN? {
    switch method {
    case .pin:
      guard input.count == pinCount, input.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
    case .password:
      guard (passwordMinimum...passwordMaximum).contains(input.count),
            input.allSatisfy({ (0x21...0x7e).contains($0) }),
            input.contains(where: { (0x41...0x5a).contains($0) || (0x61...0x7a).contains($0) }),
            input.contains(where: { (0x30...0x39).contains($0) }),
            input.contains(where: {
              !((0x30...0x39).contains($0) || (0x41...0x5a).contains($0) || (0x61...0x7a).contains($0))
            }) else { return nil }
    }
    guard let source = input.baseAddress else { return nil }
    let owned = IOSWalletPIN(method: method)
    owned.bytes.pointer.update(from: source, count: input.count)
    owned.length = input.count
    return owned
  }

  func append(_ digit: UInt8) -> Bool {
    guard method == .pin, length < Self.pinCount, digit < 10 else { return false }
    bytes.pointer[length] = 48 + digit
    length += 1
    return true
  }

  func removeLast() {
    guard length > 0 else { return }
    length -= 1
    bytes.pointer[length] = 0
  }
  func matches(_ other: IOSWalletPIN) -> Bool {
    guard method == other.method, isComplete, other.isComplete, length == other.length else { return false }
    var difference: UInt8 = 0
    for index in 0..<length { difference |= bytes.pointer[index] ^ other.bytes.pointer[index] }
    return difference == 0
  }
  func withBytes<T>(_ body: (UnsafeBufferPointer<UInt8>) throws -> T) rethrows -> T {
    precondition(isComplete)
    return try body(UnsafeBufferPointer(start: bytes.pointer, count: length))
  }
  func erase() { bytes.erase(); length = 0 }
  deinit { erase() }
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

enum IOSWalletOrphanState: Equatable {
  case absent, rootOnly, documentOnly, both, prepareOnly
  case custodyMissing, interruptedSetup, corrupt, unavailable, uncertain
}

enum IOSWalletSettlement: UInt8, Equatable {
  case unchanged = 0, committedChanged = 1, uncertain = 2, unknown = 3
}

enum IOSWalletDraftAdditionError: Error, Equatable {
  /// The candidate document was not published and an authenticated exact reread
  /// confirmed the pre-commit snapshot, so the original Rust draft remains retryable.
  case retryablePrecommitStorage
}

private enum IOSWalletPrecommitFailure: Error {
  case noDocumentWrite
}

/// Owns the native reserve -> durable counter -> probe -> durable files -> ACK sequence.
/// It never presents UI and never returns before Rust has accepted the exact readback.
final class IOSMultiWalletStore {
  let roots: IOSWalletRootStore
  private let clock: () throws -> Data
  private let monotonicNow: () -> TimeInterval
  private let authenticateBiometricEnrollment:
    (IOSWalletCredentialIdentity, @escaping () -> Bool,
     ((IOSVaultBiometrics.Presentation) throws -> Void)?) throws -> Bool
  private let signingPolicyReader:
    (IOSWalletCredentialIdentity) throws -> IOSSigningAuthorizationPolicy
  private let bindBiometricEnrollment: (
    IOSVaultBiometrics.PendingEnrollment, IOSWalletCredentialIdentity, () -> Bool
  ) throws -> Void
  private let retireBiometricEnrollment: (IOSWalletCredentialIdentity) throws -> Void

  static func resultHasRequiredCredentialIdentity(
    outcome: IOSWalletOutcome,
    identity: IOSWalletCredentialIdentity?,
    identityRequired: Bool
  ) -> Bool {
    outcome != .ok || !identityRequired || identity != nil
  }
  private let ackDeadline = IOSProtectedAction.seconds
  private let rootInspectionLock = NSRecursiveLock()
  #if DEBUG
  var testAfterSetupDocumentCommit: (() -> Void)?
  /// Counts native command 5 (selected payload/seed derivation) calls for tests.
  private(set) var testSelectedPayloadReads = 0
  #endif

  init(
    roots: IOSWalletRootStore = IOSWalletRootStore(),
    clock: @escaping () throws -> Data = IOSWalletNative.clock,
    monotonicNow: @escaping () -> TimeInterval = IOSMonotonicClock.now,
    authenticateBiometricEnrollment: ((
      IOSWalletCredentialIdentity, @escaping () -> Bool
    ) throws -> Bool)? = nil,
    signingPolicyReader: @escaping (IOSWalletCredentialIdentity) throws -> IOSSigningAuthorizationPolicy = {
      try IOSVaultBiometrics.shared.signingPolicy($0)
    },
    bindBiometricEnrollment: @escaping (
      IOSVaultBiometrics.PendingEnrollment, IOSWalletCredentialIdentity, () -> Bool
    ) throws -> Void = {
      try IOSVaultBiometrics.shared.bind($0, to: $1, current: $2)
    },
    retireBiometricEnrollment: @escaping (IOSWalletCredentialIdentity) throws -> Void = {
      try IOSVaultBiometrics.shared.retire($0)
    }
  ) {
    self.roots = roots
    self.clock = clock
    self.monotonicNow = monotonicNow
    if let authenticateBiometricEnrollment {
      self.authenticateBiometricEnrollment = { identity, current, _ in
        try authenticateBiometricEnrollment(identity, current)
      }
    } else {
      self.authenticateBiometricEnrollment = { identity, current, willPrompt in
        try IOSVaultBiometrics.shared.authenticateIfEnabled(
          identity, current: current, willPrompt: willPrompt)
      }
    }
    self.signingPolicyReader = signingPolicyReader
    self.bindBiometricEnrollment = bindBiometricEnrollment
    self.retireBiometricEnrollment = retireBiometricEnrollment
  }

  private struct CommitReply {
    let outcome: IOSWalletOutcome
    let settlement: IOSWalletSettlement?
  }

  private func requireStorage() throws {
    guard IOSWalletStorage.shared.ensureInstalled() else { throw IOSVaultFailure.unavailable }
  }

  private func observe(_ rootFact: UInt8) throws -> (state: IOSWalletOrphanState, flags: UInt8) {
    try requireStorage()
    let reply = try IOSWalletNative.observe(rootFact: rootFact)
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 2 else {
      throw reply.outcome == IOSWalletOutcome.stale.rawValue ? IOSVaultFailure.cancelled : .storage
    }
    return try reply.withExtra { bytes in
      let state: IOSWalletOrphanState
      switch bytes[0] {
      case 0: state = .absent
      case 1: state = .prepareOnly
      case 2: state = .rootOnly
      case 3: state = .documentOnly
      case 4: state = .both
      case 5: state = .custodyMissing
      case 6: state = .interruptedSetup
      case 7: state = .corrupt
      case 8: state = .unavailable
      case 9: state = .uncertain
      default: state = .unavailable
      }
      return (state, bytes[1])
    }
  }

  private func documentOccupied() throws -> Bool {
    let reply = try IOSWalletNative.documentHint()
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 1 else {
      if reply.outcome == IOSWalletOutcome.storage.rawValue { throw IOSVaultFailure.storage }
      if reply.outcome == IOSWalletOutcome.stale.rawValue { throw IOSVaultFailure.cancelled }
      throw IOSVaultFailure.corrupt
    }
    return try reply.withExtra { bytes in
      guard bytes[0] <= 1 else { throw IOSVaultFailure.corrupt }
      return bytes[0] == 1
    }
  }

  private func validateStoredRoot(
    _ root: UnsafeBufferPointer<UInt8>, clockValue: Data = Data()
  ) throws {
    let checked = try IOSWalletNative.validate(root: root, clock: clockValue)
    defer { checked.close() }
    guard checked.outcome == IOSWalletOutcome.ok.rawValue else {
      throw IOSVaultFailure.custodyCorrupt
    }
  }

  private func requireDocument() throws {
    let observed = try observe(1)
    if observed.flags & 0x02 != 0 { return }
    switch observed.state {
    case .custodyMissing, .documentOnly: throw IOSVaultFailure.custodyMissing
    case .corrupt: throw IOSVaultFailure.custodyCorrupt
    default: throw IOSVaultFailure.storage
    }
  }

  private func authenticateStoredDocument(root: UnsafeBufferPointer<UInt8>) throws {
    let validationClock = try clock()
    let checked = try IOSWalletNative.validate(root: root, clock: validationClock)
    defer { checked.close() }
    guard checked.outcome == IOSWalletOutcome.ok.rawValue else {
      switch IOSWalletOutcome(rawValue: checked.outcome) {
      case .pending?: throw IOSVaultFailure.busy
      case .storage?: throw IOSVaultFailure.storage
      default: throw IOSVaultFailure.custodyCorrupt
      }
    }
  }

  private func acknowledge(
    token: Data,
    current: () -> Bool,
    documentChanged: Bool = false,
    verificationOnly: Bool = false
  ) throws -> IOSWalletAttemptResult {
    let deadline = IOSMonotonicClock.now() + ackDeadline
    do {
      while true {
        guard current() else {
          throw documentChanged ? IOSVaultFailure.storage : .cancelled
        }
        let acknowledged = try IOSWalletNative.acknowledge(token: token)
        guard let outcome = IOSWalletOutcome(rawValue: acknowledged.outcome) else {
          acknowledged.close(); throw IOSVaultFailure.storage
        }
        if outcome == .pending {
          acknowledged.close()
          guard IOSMonotonicClock.now() < deadline else { throw IOSVaultFailure.storage }
          Thread.sleep(forTimeInterval: 0.01)
          continue
        }
        // A successful check reports how many wrong entries it cleared in one extra byte.
        var cleared = 0
        if outcome == .ok, acknowledged.extraCount == 1 { cleared = try acknowledged.withExtra { Int($0[0]) } }
        if verificationOnly, outcome == .ok {
          guard !acknowledged.hasToken, acknowledged.extraCount == (cleared > 0 ? 1 : 0),
                acknowledged.waitMs == 0 else {
            acknowledged.close()
            throw IOSVaultFailure.storage
          }
        }
        let result = IOSWalletAttemptResult(
          outcome: outcome, delayMilliseconds: acknowledged.waitMs,
          continuation: acknowledged.hasToken ? acknowledged.token : Data())
        acknowledged.close()
        if documentChanged, outcome != .ok { throw IOSVaultFailure.storage }
        if cleared > 0 { IOSClearedFailureReports.publish(cleared) }
        return result
      }
    } catch {
      if documentChanged { lockAfterUncertainMutation() }
      throw IOSVaultFailure.storage
    }
  }

  private func observationState() throws -> IOSWalletOrphanState {
    rootInspectionLock.lock()
    defer { rootInspectionLock.unlock() }
    let present = try roots.presentForObservation()
    let observed = try observe(present ? 1 : 0)
    if present {
      // Keep the unclaimed-root read check: an occupied document stays
      // metadata-only; empty/document-less states validate the fresh root and
      // any stored document with command 8 before admitting setup.
      if observed.state == .both {
        if try documentOccupied() { return .both }
      }
      let validationClock = observed.flags & 0x02 != 0 ? try clock() : Data()
      try roots.withFreshRootForObservation { root in
        let checked = try IOSWalletNative.validate(root: root, clock: validationClock)
        defer { checked.close() }
        guard checked.outcome == IOSWalletOutcome.ok.rawValue else {
          throw IOSWalletRootObservationError(failure: .custodyCorrupt, issue: .keychainCorrupt)
        }
      }
    }
    return observed.state
  }

  func state() throws -> IOSWalletOrphanState {
    do {
      return try observationState()
    } catch let failure as IOSWalletRootObservationError {
      throw failure.failure
    }
  }

  func observation() -> IOSVaultInventoryObservation {
    do {
      switch try observationState() {
      case .absent, .prepareOnly, .rootOnly:
        return IOSVaultInventoryObservation(.empty)
      case .both:
        return try documentOccupied()
          ? IOSVaultInventoryObservation(.locked, recoveryEligible: true)
          : IOSVaultInventoryObservation(.empty)
      case .documentOnly, .custodyMissing:
        return IOSVaultInventoryObservation(.missing, .keychainMissing)
      case .corrupt:
        return IOSVaultInventoryObservation(.corrupt)
      case .interruptedSetup, .unavailable, .uncertain:
        return IOSVaultInventoryObservation(.unavailable)
      }
    } catch let failure as IOSWalletRootObservationError {
      return IOSVaultInventoryObservation(.unavailable, failure.issue)
    } catch let failure as IOSVaultFailure {
      return IOSVaultInventoryObservation(
        failure == .corrupt || failure == .custodyCorrupt ? .corrupt : .unavailable)
    } catch {
      return IOSVaultInventoryObservation(.unavailable)
    }
  }

  func capacityReached() throws -> Bool {
    try requireStorage()
    // Ask the Keychain only whether the root metadata exists; capacity never
    // reads root bytes and never assumes an absent root.
    let present: Bool
    do {
      present = try roots.presentForObservation()
    } catch let failure as IOSWalletRootObservationError {
      throw failure.failure
    }
    let observed = try observe(present ? 1 : 0)
    if observed.flags & 0x02 == 0 {
      switch observed.state {
      case .absent, .prepareOnly, .rootOnly: return false
      case .corrupt: throw IOSVaultFailure.custodyCorrupt
      case .documentOnly, .custodyMissing: throw IOSVaultFailure.custodyMissing
      case .unavailable, .uncertain, .interruptedSetup: throw IOSVaultFailure.unavailable
      case .both: throw IOSVaultFailure.custodyCorrupt
      }
    }
    let reply = try IOSWalletNative.capacityHint()
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 1 else {
      throw IOSVaultFailure.corrupt
    }
    return try reply.withExtra {
      guard $0[0] <= 1 else { throw IOSVaultFailure.corrupt }
      return $0[0] == 1
    }
  }

  /// Creates only the root and authenticated empty document. Adding wallet material
  /// remains a separate durable attempt and cannot be published by this method.
  func prepareEmptyStore() throws {
    let orphanState = try state()
    switch orphanState {
    case .both: return
    case .prepareOnly, .absent:
      let generated = try IOSWalletNative.generateRoot()
      defer { generated.close() }
      guard generated.outcome == IOSWalletOutcome.ok.rawValue,
            generated.extraCount == IOSWalletRootQueries.recordBytes else {
        throw IOSVaultFailure.storage
      }
      let installed = try roots.add(generated)
      let storeId = try generated.withExtra { root -> Data in
        guard root.count == IOSWalletRootQueries.recordBytes, let base = root.baseAddress else {
          throw IOSVaultFailure.storage
        }
        return Data(bytes: base.advanced(by: 16), count: 16)
      }
      guard installed == storeId else { throw IOSVaultFailure.storage }
      let created = try generated.withExtra { try IOSWalletNative.createEmptyDocument(root: $0) }
      defer { created.close() }
      guard created.outcome == IOSWalletOutcome.ok.rawValue else { throw IOSVaultFailure.storage }
      return
    case .rootOnly:
      try finishPreparedRootSetup()
      return
    case .documentOnly, .custodyMissing:
      throw IOSVaultFailure.custodyMissing
    case .interruptedSetup, .corrupt:
      throw IOSVaultFailure.corrupt
    case .unavailable, .uncertain:
      throw IOSVaultFailure.unavailable
    }
  }

  /// Recovery entry may be retried only when the writer still proves that no
  /// custody document or auxiliary attempt record exists and no rename is uncertain.
  func prepareEmptyStoreForRecoveryEntry() throws {
    do {
      try prepareEmptyStore()
    } catch let failure as IOSVaultFailure where failure == .storage {
      if let observed = try? state(),
         [.absent, .prepareOnly, .rootOnly].contains(observed) {
        throw IOSVaultFailure.unavailable
      }
      throw failure
    }
  }

  /// Finishes setup after Keychain add completed before the document write.
  private func finishPreparedRootSetup() throws {
    guard try observationState() == .rootOnly else { throw IOSVaultFailure.storage }
    try roots.withFreshRootForObservation { root in
      let checked = try IOSWalletNative.validate(root: root, clock: Data())
      defer { checked.close() }
      guard checked.outcome == IOSWalletOutcome.ok.rawValue else { throw IOSVaultFailure.custodyCorrupt }
      let empty = try IOSWalletNative.createEmptyDocument(root: root)
      defer { empty.close() }
      guard empty.outcome == IOSWalletOutcome.ok.rawValue else { throw IOSVaultFailure.storage }
    }
  }

  private func parseSettlement(_ reply: IOSWalletReply) throws -> IOSWalletSettlement? {
    if reply.extraCount == 0 { return nil }
    guard reply.extraCount == 1 else { throw IOSVaultFailure.storage }
    return try reply.withExtra { IOSWalletSettlement(rawValue: $0[0]) }
  }

  private func commitStaged(token: Data, current: () -> Bool) throws -> CommitReply {
    guard current() else { throw IOSVaultFailure.cancelled }
    let deadline = IOSMonotonicClock.now() + ackDeadline
    while true {
      guard current() else { throw IOSVaultFailure.cancelled }
      let reply = try IOSWalletNative.commit(token: token)
      guard let outcome = IOSWalletOutcome(rawValue: reply.outcome) else {
        reply.close(); throw IOSVaultFailure.storage
      }
      if outcome == .pending {
        reply.close()
        guard IOSMonotonicClock.now() < deadline else { throw IOSVaultFailure.storage }
        Thread.sleep(forTimeInterval: 0.01)
        continue
      }
      let settlement = try parseSettlement(reply)
      reply.close()
      return CommitReply(outcome: outcome, settlement: settlement)
    }
  }

  private func commitFailure(_ committed: CommitReply) -> IOSVaultFailure {
    switch committed.settlement {
    case .unchanged?:
      return committed.outcome == .stale ? .cancelled : .storage
    default:
      return .storage
    }
  }

  private func cancelSettlement(_ token: Data) -> IOSWalletSettlement? {
    guard token.count == 32, token.contains(where: { $0 != 0 }) else { return nil }
    let deadline = IOSMonotonicClock.now() + ackDeadline
    while true {
      do {
        let reply = try IOSWalletNative.cancel(token: token)
        guard let outcome = IOSWalletOutcome(rawValue: reply.outcome) else {
          reply.close(); return nil
        }
        if outcome == .pending {
          reply.close()
          guard IOSMonotonicClock.now() < deadline else { return nil }
          Thread.sleep(forTimeInterval: 0.01)
          continue
        }
        let settlement = try parseSettlement(reply)
        reply.close()
        // The settlement byte is read before outcome classification; any
        // non-ok outcome remains nil to every caller, never proof.
        return outcome == .ok ? settlement : nil
      } catch { return nil }
    }
  }

  /// Reports the cancel settlement without hiding an uncertain/missing byte.
  func cancelChange(_ token: Data) -> IOSWalletSettlement? {
    guard token.count == 32, token.contains(where: { $0 != 0 }) else { return nil }
    return cancelSettlement(token)
  }

  /// Releases only tokens that cannot have written a document. An empty
  /// or all-zero handle is already released.
  func release(_ token: Data) throws {
    if token.isEmpty || token.allSatisfy({ $0 == 0 }) { return }
    guard token.count == 32 else { throw IOSVaultFailure.invalidInput }
    let deadline = IOSMonotonicClock.now() + ackDeadline
    while true {
      let reply = try IOSWalletNative.cancel(token: token)
      guard let outcome = IOSWalletOutcome(rawValue: reply.outcome) else {
        reply.close(); throw IOSVaultFailure.storage
      }
      if outcome == .pending {
        reply.close()
        guard IOSMonotonicClock.now() < deadline else { throw IOSVaultFailure.busy }
        Thread.sleep(forTimeInterval: 0.01)
        continue
      }
      let settlement = try parseSettlement(reply)
      reply.close()
      if outcome == .ok {
        switch settlement {
        case .unchanged?, .committedChanged?, .unknown?: return
        default:
          lockAfterUncertainMutation(); throw IOSVaultFailure.storage
        }
      }
      if outcome == .stale { throw IOSVaultFailure.cancelled }
      lockAfterUncertainMutation(); throw IOSVaultFailure.storage
    }
  }

  private func releaseNonRecoveryPending(
    after failure: Error,
    token: Data,
    commitAttempted: Bool,
    onExactUnchanged: (() -> Void)? = nil
  ) throws -> Never {
    guard !token.isEmpty else { throw failure }
    let settlement = cancelSettlement(token)
    if settlement == .unchanged || (settlement == .unknown && !commitAttempted) {
      if settlement == .unchanged { onExactUnchanged?() }
      if failure is IOSWalletDraftAdditionError || failure is IOSWalletPrecommitFailure {
        throw IOSVaultFailure.unavailable
      }
      throw failure
    }
    lockAfterUncertainMutation()
    throw IOSVaultFailure.storage
  }

  func perform(
    kind: IOSWalletAttemptKind,
    pin: IOSWalletPIN,
    material: UnsafeBufferPointer<UInt8> = .init(start: nil, count: 0),
    continuation: Data = Data(),
    willPromptBiometrics: ((IOSVaultBiometrics.Presentation) throws -> Void)? = nil,
    current: @escaping () -> Bool
  ) throws -> IOSWalletAttemptResult {
    try performCredentialAttempt(kind: kind, pin: pin, material: material,
      continuation: continuation, willPromptBiometrics: willPromptBiometrics,
      biometricRemovalIdentity: nil, current: current)
  }

  /// Credential-only fallback for an explicit unavailable-factor removal.
  /// It retains Rust's selected-vault comparison and durable attempt budget;
  /// the continuation permits no signing/read/export and must be released.
  func authorizeBiometricRemoval(
    pin: IOSWalletPIN, identity: IOSWalletCredentialIdentity,
    selectedSession: IOSWalletSelectionSession, current: @escaping () -> Bool
  ) throws -> IOSWalletAttemptResult {
    let selectedCurrent = {
      current() && (try? self.selectionSession()) == selectedSession &&
        (try? self.selectedCredentialIdentity()) == identity
    }
    guard selectedCurrent() else { throw IOSVaultFailure.cancelled }
    return try performCredentialAttempt(kind: .oldPasscode, pin: pin,
      material: .init(start: nil, count: 0), continuation: Data(),
      willPromptBiometrics: nil, biometricRemovalIdentity: identity, current: selectedCurrent)
  }

  private func performCredentialAttempt(
    kind: IOSWalletAttemptKind, pin: IOSWalletPIN, material: UnsafeBufferPointer<UInt8>,
    continuation: Data, willPromptBiometrics: ((IOSVaultBiometrics.Presentation) throws -> Void)?,
    biometricRemovalIdentity: IOSWalletCredentialIdentity?, current: @escaping () -> Bool
  ) throws -> IOSWalletAttemptResult {
    guard pin.isComplete, current() else { throw IOSVaultFailure.cancelled }
    try requireDocument()
    var pendingToken = Data()
    var commitAttempted = false
    var securityLogRetirement: Data?
    do {
      return try roots.withFreshRoot { root in
        guard current() else { throw IOSVaultFailure.cancelled }
        try authenticateStoredDocument(root: root)
        let reservationClock = try clock()
        let kindField = Data([kind.rawValue])
        let operationDeadline = monotonicNow() + ackDeadline
        let operationCurrent = { current() && self.monotonicNow() < operationDeadline }
        let reserved = try IOSWalletNative.reserveAction(
          root: root, clock: reservationClock, authorization: continuation, kind: kindField)
        defer { reserved.close() }
        guard let reserveOutcome = IOSWalletOutcome(rawValue: reserved.outcome) else {
          throw IOSVaultFailure.storage
        }
        if reserveOutcome == .delayed, !reserved.counter.isEmpty {
          return IOSWalletAttemptResult(outcome: .delayed,
            delayMilliseconds: reserved.waitMs, continuation: Data())
        }
        guard reserveOutcome == .ok, reserved.hasToken else {
          return IOSWalletAttemptResult(outcome: reserveOutcome,
            delayMilliseconds: reserved.waitMs, continuation: reserved.token)
        }
        pendingToken = reserved.token
        guard operationCurrent() else { throw IOSVaultFailure.cancelled }
        let prepared = try pin.withBytes { pinBytes in
          try IOSWalletNative.probe(
            root: root, pin: pinBytes, material: material, clock: try clock(),
            token: reserved.token)
        }
        defer { prepared.close() }
        guard prepared.outcome == IOSWalletOutcome.pending.rawValue,
              prepared.hasToken else { throw IOSVaultFailure.storage }
        pendingToken = prepared.token
        var authenticatedIdentity: IOSWalletCredentialIdentity?
        var biometricEnrollmentRetired = false
        if kind != .newPasscode, prepared.extraCount != 0 {
          guard prepared.extraCount == 17 else { throw IOSVaultFailure.storage }
          let identity = try prepared.withExtra(IOSWalletCredentialIdentity.init)
          if let removalIdentity = biometricRemovalIdentity {
            guard kind == .oldPasscode, identity == removalIdentity else { throw IOSVaultFailure.storage }
          } else {
            biometricEnrollmentRetired = try authenticateBiometricEnrollment(
              identity, operationCurrent, willPromptBiometrics)
          }
          authenticatedIdentity = identity
        }
        if kind == .delete, let identity = authenticatedIdentity {
          guard current() else { throw IOSVaultFailure.cancelled }
          securityLogRetirement = identity.walletID
          try IOSWalletSecurityLog.shared.retire(walletID: identity.walletID)
        }
        commitAttempted = true
        let committed = try commitStaged(token: prepared.token, current: operationCurrent)
        let settlement = committed.settlement
        let changed = settlement == .committedChanged
        // The settlement byte is authoritative before the outcome code: byte 1
        // proves the removal document is durable even if Lock already retired
        // the handle and returned a nonzero code. Retire only that exact proof.
        if kind == .delete, let identity = authenticatedIdentity, changed {
          do { try retireBiometricEnrollment(identity) }
          catch { throw (error as? IOSVaultFailure) ?? IOSVaultFailure.storage }
        }
        if committed.outcome != .ok {
          guard settlement == .unchanged else {
            pendingToken.removeAll(keepingCapacity: false)
            lockAfterUncertainMutation()
            throw IOSVaultFailure.storage
          }
          if committed.outcome == .storage { throw IOSWalletPrecommitFailure.noDocumentWrite }
          throw commitFailure(committed)
        }
        guard settlement == .unchanged || settlement == .committedChanged else {
          pendingToken.removeAll(keepingCapacity: false)
          lockAfterUncertainMutation()
          throw IOSVaultFailure.storage
        }
        let result = try acknowledge(
          token: prepared.token, current: operationCurrent, documentChanged: changed)
        pendingToken.removeAll(keepingCapacity: false)
        if let walletID = securityLogRetirement, !changed {
          IOSWalletSecurityLog.shared.releaseRetirement(walletID: walletID)
        }
        securityLogRetirement = nil
        guard Self.resultHasRequiredCredentialIdentity(
          outcome: result.outcome, identity: authenticatedIdentity,
          identityRequired: kind != .newPasscode
        ) else {
          try? lockUntilSettled()
          throw IOSVaultFailure.storage
        }
        return IOSWalletAttemptResult(
          outcome: result.outcome, delayMilliseconds: result.delayMilliseconds,
          continuation: result.continuation,
          biometricEnrollmentRetired: biometricEnrollmentRetired)
      }
    } catch {
      try releaseNonRecoveryPending(
        after: error, token: pendingToken, commitAttempted: commitAttempted,
        onExactUnchanged: {
          if let walletID = securityLogRetirement { IOSWalletSecurityLog.shared.releaseRetirement(walletID: walletID) }
        })
    }
  }

  func signingPolicy(
    for identity: IOSWalletCredentialIdentity,
    selectedSession: IOSWalletSelectionSession
  ) throws -> IOSSigningAuthorizationPolicy {
    guard try selectionSession() == selectedSession,
          try selectedCredentialIdentity() == identity else {
      throw IOSVaultFailure.cancelled
    }
    let policy = try signingPolicyReader(identity)
    guard try selectionSession() == selectedSession,
          try selectedCredentialIdentity() == identity else {
      throw IOSVaultFailure.cancelled
    }
    return policy
  }

  /// Success returns one one-use grant scoped to the exact protected intent.
  func reauthorizeSelected(
    pin: IOSWalletPIN,
    intent: Data,
    selectedSession: IOSWalletSelectionSession,
    policy: IOSSigningAuthorizationPolicy,
    deadline: TimeInterval,
    willPromptBiometrics: ((IOSVaultBiometrics.Presentation) throws -> Void)? = nil,
    current: @escaping () -> Bool
  ) throws -> IOSWalletAttemptResult {
    guard intent.count == 33, IOSSelectedReauthorizationPurpose(rawValue: intent[0]) != nil,
          intent.dropFirst().contains(where: { $0 != 0 }) else {
      throw IOSVaultFailure.cancelled
    }
    return try authorizeSelectedCredential(
      pin: pin, material: intent, reservationKind: 7,
      selectedSession: selectedSession, deadline: deadline,
      requiresBiometrics: intent[0] == IOSSelectedReauthorizationPurpose.phrase.rawValue ||
        policy == .credentialThenBiometrics,
      rejectRetiredEnrollment: intent[0] != IOSSelectedReauthorizationPurpose.phrase.rawValue &&
        policy == .credentialThenBiometrics,
      verificationOnly: false, willPromptBiometrics: willPromptBiometrics, current: current)
  }

  /// Verifies the exact protected operation without returning a read grant.
  func verifySelectedOperation(
    pin: IOSWalletPIN,
    lease: Data,
    purpose: IOSSelectedWalletVerificationPurpose = .account,
    selectedSession: IOSWalletSelectionSession,
    policy: IOSSigningAuthorizationPolicy,
    deadline: TimeInterval,
    willPromptBiometrics: ((IOSVaultBiometrics.Presentation) throws -> Void)? = nil,
    current: @escaping () -> Bool
  ) throws -> IOSWalletAttemptResult {
    guard lease.count == 32, lease.contains(where: { $0 != 0 }) else {
      throw IOSVaultFailure.cancelled
    }
    return try authorizeSelectedCredential(
      pin: pin, material: lease, reservationKind: purpose.rawValue,
      selectedSession: selectedSession, deadline: deadline,
      requiresBiometrics: policy == .credentialThenBiometrics,
      rejectRetiredEnrollment: policy == .credentialThenBiometrics,
      verificationOnly: true, willPromptBiometrics: willPromptBiometrics, current: current)
  }

  private func authorizeSelectedCredential(
    pin: IOSWalletPIN,
    material: Data,
    reservationKind: UInt8,
    selectedSession: IOSWalletSelectionSession,
    deadline: TimeInterval,
    requiresBiometrics: Bool,
    rejectRetiredEnrollment: Bool,
    verificationOnly: Bool,
    willPromptBiometrics: ((IOSVaultBiometrics.Presentation) throws -> Void)?,
    current: @escaping () -> Bool
  ) throws -> IOSWalletAttemptResult {
    guard pin.isComplete, current(), monotonicNow() < deadline,
          try selectionSession() == selectedSession else {
      throw IOSVaultFailure.cancelled
    }
    let expectedIdentity = try selectedCredentialIdentity()
    try requireDocument()
    var pendingToken = Data()
    var commitAttempted = false
    do {
      return try roots.withFreshRoot { root in
        guard current(), try selectionSession() == selectedSession else {
          throw IOSVaultFailure.cancelled
        }
        try authenticateStoredDocument(root: root)
        let operationDeadline = min(monotonicNow() + ackDeadline, deadline)
        let selectedCurrent = {
          current() && self.monotonicNow() < operationDeadline &&
            (try? self.selectionSession()) == selectedSession
        }
        let reserved = try material.withUnsafeBytes { intentBytes in
          try IOSWalletNative.reserveRead(
            root: root, intent: intentBytes.bindMemory(to: UInt8.self),
            clock: try clock(), session: selectedSession.bytes,
            kind: Data([reservationKind]))
        }
        defer { reserved.close() }
        guard let reserveOutcome = IOSWalletOutcome(rawValue: reserved.outcome) else {
          throw IOSVaultFailure.storage
        }
        if reserveOutcome == .delayed, !reserved.counter.isEmpty {
          return IOSWalletAttemptResult(
            outcome: .delayed, delayMilliseconds: reserved.waitMs,
            continuation: Data())
        }
        guard reserveOutcome == .ok else {
          return IOSWalletAttemptResult(
            outcome: reserveOutcome, delayMilliseconds: reserved.waitMs,
            continuation: reserved.hasToken ? reserved.token : Data())
        }
        if reserved.hasToken { pendingToken = reserved.token }
        guard reserved.hasToken else { throw IOSVaultFailure.storage }
        guard selectedCurrent() else { throw IOSVaultFailure.cancelled }
        let prepared = try pin.withBytes { pinBytes in
          try IOSWalletNative.probe(
            root: root, pin: pinBytes, material: .init(start: nil, count: 0),
            clock: try clock(), token: reserved.token)
        }
        defer { prepared.close() }
        guard prepared.outcome == IOSWalletOutcome.pending.rawValue,
              prepared.hasToken else { throw IOSVaultFailure.storage }
        pendingToken = prepared.token
        let identity: IOSWalletCredentialIdentity?
        var biometricEnrollmentRetired = false
        if prepared.extraCount == 0 {
          identity = nil
        } else {
          guard prepared.extraCount == 17 else { throw IOSVaultFailure.storage }
          identity = try prepared.withExtra(IOSWalletCredentialIdentity.init)
          guard identity == expectedIdentity else { throw IOSVaultFailure.storage }
          if requiresBiometrics {
            if rejectRetiredEnrollment,
               try signingPolicyReader(expectedIdentity) != .credentialThenBiometrics {
              throw IOSVaultFailure.unavailable
            }
            biometricEnrollmentRetired = try authenticateBiometricEnrollment(
              identity!, selectedCurrent, willPromptBiometrics)
            if rejectRetiredEnrollment {
              if biometricEnrollmentRetired { throw IOSVaultBiometrics.policyChangedFailure() }
              guard try signingPolicyReader(expectedIdentity) == .credentialThenBiometrics else {
                throw IOSVaultFailure.unavailable
              }
            }
          }
        }
        commitAttempted = true
        let committed = try commitStaged(token: prepared.token, current: selectedCurrent)
        let settlement = committed.settlement
        if committed.outcome != .ok {
          guard settlement == .unchanged else {
            pendingToken.removeAll(keepingCapacity: false)
            lockAfterUncertainMutation()
            throw IOSVaultFailure.storage
          }
          if committed.outcome == .storage { throw IOSWalletPrecommitFailure.noDocumentWrite }
          throw commitFailure(committed)
        }
        guard settlement == .unchanged || settlement == .committedChanged else {
          pendingToken.removeAll(keepingCapacity: false)
          lockAfterUncertainMutation()
          throw IOSVaultFailure.storage
        }
        let changed = settlement == .committedChanged
        let result = try acknowledge(
          token: prepared.token, current: selectedCurrent,
          documentChanged: changed, verificationOnly: verificationOnly)
        pendingToken.removeAll(keepingCapacity: false)
        guard Self.resultHasRequiredCredentialIdentity(
          outcome: result.outcome, identity: identity, identityRequired: true
        ) else {
          try? lockUntilSettled()
          throw IOSVaultFailure.storage
        }
        let validSuccess = verificationOnly ? result.continuation.isEmpty :
          (result.continuation.count == 32 && result.continuation.contains(where: { $0 != 0 }))
        guard result.outcome != .ok || validSuccess else {
          throw IOSVaultFailure.storage
        }
        return IOSWalletAttemptResult(
          outcome: result.outcome, delayMilliseconds: result.delayMilliseconds,
          continuation: result.continuation, credentialIdentity: identity,
          biometricEnrollmentRetired: biometricEnrollmentRetired)
      }
    } catch {
      try releaseNonRecoveryPending(
        after: error, token: pendingToken, commitAttempted: commitAttempted)
    }
  }

  /// Durably settle one duplicate check, returning an exact process-local
  /// continuation. An interactive setup keeps no raw PIN or Root64 after this call.
  func authorizeDraftPIN(
    _ pin: IOSWalletPIN, interactiveSetup: Bool, current: @escaping () -> Bool
  ) throws -> IOSWalletAttemptResult {
    guard pin.isComplete, current() else { throw IOSVaultFailure.invalidInput }
    try requireDocument()
    var pendingToken = Data()
    var commitAttempted = false
    var committedSettlement: IOSWalletSettlement?
    do {
      return try roots.withFreshRoot { root in
        guard current() else { throw IOSVaultFailure.cancelled }
        try authenticateStoredDocument(root: root)
        let reserved = try IOSWalletNative.reserveAction(
          root: root, clock: try clock(), kind: Data(interactiveSetup ? [6, 1] : [6]))
        defer { reserved.close() }
        guard let reserveOutcome = IOSWalletOutcome(rawValue: reserved.outcome) else {
          throw IOSVaultFailure.storage
        }
        if reserveOutcome == .delayed, !reserved.counter.isEmpty {
          return IOSWalletAttemptResult(
            outcome: .delayed, delayMilliseconds: reserved.waitMs, continuation: Data())
        }
        guard reserveOutcome == .ok, reserved.hasToken else {
          return IOSWalletAttemptResult(
            outcome: reserveOutcome, delayMilliseconds: reserved.waitMs,
            continuation: reserved.hasToken ? reserved.token : Data())
        }
        pendingToken = reserved.token
        guard current() else { throw IOSVaultFailure.cancelled }
        let authorized = try pin.withBytes { pinBytes in
          try IOSWalletNative.probe(
            root: root, pin: pinBytes, material: .init(start: nil, count: 0),
            clock: try clock(), token: reserved.token)
        }
        defer { authorized.close() }
        guard authorized.outcome == IOSWalletOutcome.pending.rawValue,
              authorized.hasToken else { throw IOSVaultFailure.storage }
        pendingToken = authorized.token
        commitAttempted = true
        let committed = try commitStaged(token: authorized.token, current: current)
        committedSettlement = committed.settlement
        if committed.outcome != .ok {
          guard committed.settlement == .unchanged else {
            pendingToken.removeAll(keepingCapacity: false)
            lockAfterUncertainMutation()
            throw IOSVaultFailure.storage
          }
          if committed.outcome == .storage {
            throw IOSWalletDraftAdditionError.retryablePrecommitStorage
          }
          throw commitFailure(committed)
        }
        guard committed.settlement == .unchanged || committed.settlement == .committedChanged else {
          pendingToken.removeAll(keepingCapacity: false)
          lockAfterUncertainMutation()
          throw IOSVaultFailure.storage
        }
        let authorization = try acknowledge(
          token: authorized.token, current: current, documentChanged: false)
        pendingToken.removeAll(keepingCapacity: false)
        return IOSWalletAttemptResult(
          outcome: authorization.outcome,
          delayMilliseconds: authorization.delayMilliseconds,
          continuation: authorization.continuation)
      }
    } catch {
      let primaryFailure = error
      if !pendingToken.isEmpty {
        let settlement = cancelSettlement(pendingToken)
        let unknownSafe = settlement == .unknown && !commitAttempted
        if settlement != .unchanged && !unknownSafe {
          lockAfterUncertainMutation()
          throw IOSVaultFailure.storage
        }
      }
      throw primaryFailure
    }
  }

  func commitAuthorizedDraft(
    authorization: Data, draftToken: VaultNativeToken, answers: IOSVaultAnswers,
    metadata: Data,
    biometricEnrollment: IOSVaultBiometrics.PendingEnrollment? = nil,
    current: @escaping () -> Bool
  ) throws -> IOSWalletAttemptResult {
    guard current() else { throw IOSVaultFailure.cancelled }
    guard withUnsafeBytes(of: draftToken, { $0.count == 32 && $0.contains { $0 != 0 } }),
          authorization.count == 32, authorization.contains(where: { $0 != 0 }) else {
      throw IOSVaultFailure.invalidInput
    }
    try requireDocument()
    var pendingToken = authorization
    var boundBiometricIdentity: IOSWalletCredentialIdentity?
    var commitAttempted = false
    var committedSettlement: IOSWalletSettlement?
    do {
      return try roots.withFreshRoot { root in
        guard current() else { throw IOSVaultFailure.cancelled }
        try authenticateStoredDocument(root: root)
        let staged = try answers.withDraftAnswers { answerBytes in
          try withUnsafeBytes(of: draftToken) { draftBytes in
            try IOSWalletNative.stageDraft(
              root: root, answers: answerBytes,
              draft: draftBytes.bindMemory(to: UInt8.self),
              checked: authorization, metadata: metadata)
          }
        }
        defer { staged.close() }
        guard staged.outcome == IOSWalletOutcome.pending.rawValue, staged.hasToken else {
          throw IOSVaultFailure.storage
        }
        pendingToken = staged.token
        let identity: IOSWalletCredentialIdentity?
        if staged.extraCount == 0 {
          identity = nil
        } else {
          guard staged.extraCount == 17 else { throw IOSVaultFailure.storage }
          identity = try staged.withExtra(IOSWalletCredentialIdentity.init)
        }
        if let biometricEnrollment {
          guard let identity else { throw IOSVaultFailure.storage }
          do {
            try bindBiometricEnrollment(biometricEnrollment, identity, current)
            boundBiometricIdentity = identity
          } catch {
            do { try retireBiometricEnrollment(identity) }
            catch { throw IOSVaultFailure.storage }
            throw (error as? IOSVaultFailure) ?? IOSVaultFailure.storage
          }
        }
        guard current() else {
          if let identity = boundBiometricIdentity {
            try retireBiometricEnrollment(identity)
            boundBiometricIdentity = nil
          }
          throw IOSVaultFailure.cancelled
        }
        commitAttempted = true
        let committed = try commitStaged(token: staged.token, current: current)
        committedSettlement = committed.settlement
        if committed.outcome != .ok {
          guard committed.settlement == .unchanged else {
            pendingToken.removeAll(keepingCapacity: false)
            lockAfterUncertainMutation()
            throw IOSVaultFailure.storage
          }
          if committed.outcome == .storage {
            throw IOSWalletDraftAdditionError.retryablePrecommitStorage
          }
          throw commitFailure(committed)
        }
        guard committed.settlement == .unchanged || committed.settlement == .committedChanged else {
          pendingToken.removeAll(keepingCapacity: false)
          lockAfterUncertainMutation()
          throw IOSVaultFailure.storage
        }
        let changed = committed.settlement == .committedChanged
        #if DEBUG
        testAfterSetupDocumentCommit?()
        #endif
        let result = try acknowledge(
          token: staged.token, current: current, documentChanged: changed)
        pendingToken.removeAll(keepingCapacity: false)
        // The occupied document is already durable. Every terminal ACK result
        // transfers the factor; only a proved no-write path may retire it.
        boundBiometricIdentity = nil
        return IOSWalletAttemptResult(
          outcome: result.outcome, delayMilliseconds: result.delayMilliseconds,
          continuation: result.continuation, credentialIdentity: identity)
      }
    } catch {
      let primaryFailure = error
      var cleanupFailed = false
      let settlement = pendingToken.isEmpty ? .unchanged : cancelSettlement(pendingToken)
      let unknownSafe = settlement == .unknown && !commitAttempted
      let exactNoWrite = settlement == .unchanged &&
        (committedSettlement == .unchanged || !commitAttempted)
      if let identity = boundBiometricIdentity, exactNoWrite {
        do { try retireBiometricEnrollment(identity); boundBiometricIdentity = nil }
        catch { cleanupFailed = true }
      }
      if !pendingToken.isEmpty && settlement != .unchanged && !unknownSafe {
        lockAfterUncertainMutation()
        cleanupFailed = true
      }
      if cleanupFailed { throw IOSVaultFailure.storage }
      throw primaryFailure
    }
  }

  #if DEBUG
  /// Exercise the same reservation/ACK and staging path with a bounded fixture.
  func addDraft(
    pin: IOSWalletPIN, draftToken: VaultNativeToken, answers: IOSVaultAnswers,
    metadata: Data, current: @escaping () -> Bool
  ) throws -> IOSWalletAttemptResult {
    let checked = try authorizeDraftPIN(pin, interactiveSetup: false, current: current)
    guard checked.outcome == .ok else { return checked }
    return try commitAuthorizedDraft(
      authorization: checked.continuation, draftToken: draftToken, answers: answers,
      metadata: metadata, current: current)
  }
  #endif

  func selectedPresentation() throws -> IOSWalletPresentation {
    try requireStorage()
    let reply = try IOSWalletNative.selectedPresentation()
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 149 else {
      throw reply.outcome == IOSWalletOutcome.stale.rawValue ? IOSVaultFailure.cancelled : .storage
    }
    return try reply.withExtra(IOSWalletPresentation.init)
  }

  func selectionSession() throws -> IOSWalletSelectionSession {
    try requireStorage()
    let reply = try IOSWalletNative.selectionSession()
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 8 else {
      throw reply.outcome == IOSWalletOutcome.stale.rawValue ? IOSVaultFailure.cancelled : .storage
    }
    return try reply.withExtra { try IOSWalletSelectionSession(Data($0)) }
  }

  func selectedCredentialIdentity() throws -> IOSWalletCredentialIdentity {
    try requireStorage()
    let reply = try IOSWalletNative.selectedCredentialIdentity()
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 17 else {
      throw reply.outcome == IOSWalletOutcome.stale.rawValue ? IOSVaultFailure.cancelled : .storage
    }
    return try reply.withExtra(IOSWalletCredentialIdentity.init)
  }

  static func decodeDisplayIdentity(_ bytes: UnsafeBufferPointer<UInt8>) throws -> (shortId: String, avatar: Int, name: String) {
    guard bytes.count > 10, let name = String(bytes: bytes.dropFirst(10), encoding: .utf8) else { throw IOSVaultFailure.corrupt }
    return (String(decoding: bytes.prefix(9), as: UTF8.self), Int(bytes[9]), name)
  }

  func selectedDisplayIdentity(session: IOSWalletSelectionSession, generation: UInt64) throws -> (shortId: String, avatar: Int, name: String) {
    guard generation > 0 else { throw IOSVaultFailure.invalidInput }
    try requireStorage()
    var little = generation.littleEndian
    let bytes = withUnsafeBytes(of: &little) { Data($0) }
    let reply = try IOSWalletNative.selectedDisplayIdentity(session: session.bytes, generation: bytes)
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue else { throw IOSVaultFailure.cancelled }
    return try reply.withExtra(Self.decodeDisplayIdentity)
  }

  func selectedWalletSummary(session: IOSWalletSelectionSession) throws -> (number: Int, count: Int) {
    try requireStorage()
    let reply = try IOSWalletNative.selectedWalletSummary(session: session.bytes)
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 2 else {
      throw IOSVaultFailure.cancelled
    }
    return try reply.withExtra { bytes in
      guard (1...5).contains(bytes[0]), (1...5).contains(bytes[1]) else {
        throw IOSVaultFailure.corrupt
      }
      return (Int(bytes[0]), Int(bytes[1]))
    }
  }

  func updateSelectedPresentation(
    name: String,
    avatar: UInt8,
    expectedSession: IOSWalletSelectionSession,
    current: @escaping () -> Bool
  ) throws -> IOSWalletPresentation {
    guard IOSVaultAccountName.withinTransportBounds(name) != nil, current() else {
      throw IOSVaultFailure.invalidInput
    }
    try requireDocument()
    guard try selectionSession() == expectedSession else { throw IOSVaultFailure.cancelled }
    let nameBytes = Array(name.utf8)
    var pendingToken = Data()
    var commitAttempted = false
    do {
      return try roots.withFreshRoot { root in
        guard current(), try selectionSession() == expectedSession else {
          throw IOSVaultFailure.cancelled
        }
        try authenticateStoredDocument(root: root)
        let sessionCurrent = {
          current() && (try? self.selectionSession()) == expectedSession
        }
        let prepared = try nameBytes.withUnsafeBufferPointer { nameBuffer in
          var avatar = avatar
          return try withUnsafeBytes(of: &avatar) { avatarBytes in
            try IOSWalletNative.presentation(
              root: root, name: nameBuffer, clock: try clock(),
              session: expectedSession.bytes, avatar: Data(avatarBytes))
          }
        }
        defer { prepared.close() }
        // Rust owns the vault-name rule; its refusal is input, not storage.
        if prepared.outcome == IOSWalletOutcome.invalid.rawValue { throw IOSVaultFailure.invalidInput }
        guard prepared.outcome == IOSWalletOutcome.pending.rawValue,
              prepared.hasToken else {
          throw IOSVaultFailure.storage
        }
        pendingToken = prepared.token
        commitAttempted = true
        let committed = try commitStaged(token: prepared.token, current: sessionCurrent)
        let settlement = committed.settlement
        if committed.outcome != .ok {
          guard settlement == .unchanged else {
            pendingToken.removeAll(keepingCapacity: false)
            lockAfterUncertainMutation()
            throw IOSVaultFailure.storage
          }
          if committed.outcome == .storage { throw IOSWalletPrecommitFailure.noDocumentWrite }
          throw commitFailure(committed)
        }
        guard settlement == .unchanged || settlement == .committedChanged else {
          pendingToken.removeAll(keepingCapacity: false)
          lockAfterUncertainMutation()
          throw IOSVaultFailure.storage
        }
        let changed = settlement == .committedChanged
        let acknowledged = try acknowledge(
          token: prepared.token, current: sessionCurrent, documentChanged: changed)
        guard acknowledged.outcome == .ok else { throw IOSVaultFailure.storage }
        pendingToken.removeAll(keepingCapacity: false)
        return try selectedPresentation()
      }
    } catch {
      try releaseNonRecoveryPending(
        after: error, token: pendingToken, commitAttempted: commitAttempted)
    }
  }

  func selectedBinding(networkToken: Data = Data()) throws -> IOSWalletBytes {
    try requireStorage()
    let reply = try IOSWalletNative.selectedBinding(token: networkToken)
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 32 else {
      throw reply.outcome == IOSWalletOutcome.stale.rawValue ? IOSVaultFailure.cancelled : .storage
    }
    return try reply.withExtra { source in
      guard let pointer = source.baseAddress else { throw IOSVaultFailure.storage }
      let binding = IOSWalletBytes(count: source.count)
      binding.pointer.update(from: pointer, count: source.count)
      return binding
    }
  }

  /// A fresh root read produces one ephemeral canonical 80-byte payload for the
  /// existing signing/phrase primitives. The root itself is never validated as seed.
  func withSelectedPayload<T>(
    current: @escaping () -> Bool,
    readIntent: Data = Data(),
    authorizationIntent: Data = Data(),
    authorizationGrant: Data = Data(),
    _ body: (UnsafeBufferPointer<UInt8>) throws -> T
  ) throws -> T {
    let authorized = authorizationIntent.count == 33 &&
      IOSSelectedReauthorizationPurpose(rawValue: authorizationIntent[0]) != nil &&
      authorizationGrant.count == 32 &&
      authorizationGrant.contains(where: { $0 != 0 })
    guard (readIntent.isEmpty && authorized) ||
            (authorizationIntent.isEmpty && authorizationGrant.isEmpty) else {
      throw IOSVaultFailure.invalidInput
    }
    try requireDocument()
    return try roots.withFreshRoot { root in
      guard current() else { throw IOSVaultFailure.cancelled }
      try authenticateStoredDocument(root: root)
      #if DEBUG
      testSelectedPayloadReads += 1
      #endif
      let selected: IOSWalletReply
      if authorized {
        selected = try authorizationIntent.withUnsafeBytes { intentBytes in
          try IOSWalletNative.authorizedRead(
            root: root, intent: intentBytes.bindMemory(to: UInt8.self),
            grant: authorizationGrant)
        }
      } else {
        selected = try IOSWalletNative.selectedRead(root: root, networkToken: readIntent)
      }
      defer { selected.close() }
      // Revoked selection authority is not evidence of damaged custody on disk.
      guard let outcome = IOSWalletOutcome(rawValue: selected.outcome) else {
        throw IOSVaultFailure.native
      }
      guard outcome == .ok else { throw Self.failure(for: outcome) }
      guard selected.extraCount == IOSVaultQueries.payloadBytes else {
        throw IOSVaultFailure.custodyCorrupt
      }
      return try selected.withExtra { payload in
        guard current() else { throw IOSVaultFailure.cancelled }
        let result = try body(payload)
        guard current() else { throw IOSVaultFailure.cancelled }
        return result
      }
    }
  }

  func lock() throws {
    try requireStorage()
    let reply = try IOSWalletNative.lockReply()
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue else {
      throw reply.outcome == IOSWalletOutcome.pending.rawValue ? IOSVaultFailure.busy : .storage
    }
  }

  func lockUntilSettled(current: () -> Bool = { true }) throws {
    let deadline = IOSMonotonicClock.now() + ackDeadline
    while true {
      guard current() else { throw IOSVaultFailure.cancelled }
      do {
        try lock()
        return
      } catch IOSVaultFailure.busy where IOSMonotonicClock.now() < deadline {
        Thread.sleep(forTimeInterval: 0.01)
      } catch {
        throw error
      }
    }
  }

  /// Transfers the exact selected-wallet action into Rust's post-lock setup
  /// permission. A pending reply only polls the switch started by this call;
  /// every other refusal is terminal and cannot begin a replacement intent.
  func beginAdditionTransfer(current: () -> Bool) throws {
    try requireStorage()
    let deadline = IOSMonotonicClock.now() + ackDeadline
    while true {
      guard current() else { throw IOSVaultFailure.cancelled }
      let reply = try IOSWalletNative.beginAdditionTransfer()
      let outcome = IOSWalletOutcome(rawValue: reply.outcome)
      reply.close()
      guard let outcome else { throw IOSVaultFailure.storage }
      switch outcome {
      case .ok: return
      case .pending where IOSMonotonicClock.now() < deadline:
        Thread.sleep(forTimeInterval: 0.01)
      case .pending:
        throw IOSVaultFailure.storage
      default:
        throw Self.failure(for: outcome)
      }
    }
  }

  /// Claims the one pending Rust setup permission for this occupied-store
  /// recovery entry. Rust remains the authority for later kind-6 reservation.
  func claimAdditionRecovery() throws -> Data {
    try requireStorage()
    let reply = try IOSWalletNative.claimAdditionRecovery()
    defer { reply.close() }
    guard let outcome = IOSWalletOutcome(rawValue: reply.outcome) else {
      throw IOSVaultFailure.storage
    }
    guard outcome == .ok else { throw Self.failure(for: outcome) }
    guard reply.extraCount == 8 else { throw IOSVaultFailure.storage }
    return try reply.withExtra { Data($0) }
  }

  func renewAdditionRecovery(_ attempt: Data) throws {
    guard attempt.count == 8 else { throw IOSVaultFailure.storage }
    try requireStorage()
    let reply = try IOSWalletNative.renewAddition(attempt: attempt)
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue else { throw IOSVaultFailure.storage }
  }

  private func lockAfterUncertainMutation() {
    let deadline = IOSMonotonicClock.now() + ackDeadline
    while true {
      guard let reply = try? IOSWalletNative.lockReply() else { return }
      let outcome = IOSWalletOutcome(rawValue: reply.outcome)
      reply.close()
      if outcome == .ok { return }
      guard outcome == .pending, IOSMonotonicClock.now() < deadline else { return }
      Thread.sleep(forTimeInterval: 0.01)
    }
  }

  static func failure(for outcome: IOSWalletOutcome) -> IOSVaultFailure {
    switch outcome {
    case .mismatch: return .denied
    case .duplicate: return .alreadyExists
    case .full: return .resourceLimit
    case .delayed: return .busy
    case .storage: return .storage
    case .stale: return .cancelled
    case .pending: return .busy
    case .invalid: return .invalidInput
    case .ok: return .native
    }
  }
}
