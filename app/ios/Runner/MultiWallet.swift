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
  func erase() { _ = memset_s(pointer,max(1,count),0,max(1,count)) }
  deinit { erase(); pointer.deallocate() }
}

/// Borrows the Rust-owned packet. Only ciphertext, a private token and numeric status are copied.
final class IOSWalletReply {
  private var buffer: VaultMobileBuffer
  let outcome: UInt32
  let waitMs: UInt64
  let token: Data
  private let ranges: [Range<Int>]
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
    self.token = Self.ownedTokenData(tokenStorage); self.ranges = ranges
    self.buffer=allocation
    allocation=VaultMobileBuffer(data:nil,len:0)
  }
  private static func ownedTokenData(_ storage: IOSWalletBytes) -> Data {
    // Token aliases share a separate allocation, never a Rust packet subpointer.
    // The last Data owner erases it; IOSWalletBytes then frees its own allocation.
    Data(bytesNoCopy: storage.pointer, count: storage.count,
         deallocator: .custom { _, _ in storage.erase() })
  }
  #if DEBUG
  static func testOwnedTokenData(_ storage: IOSWalletBytes) -> Data {
    ownedTokenData(storage)
  }
  #endif
  var counter: Data { publicBytes(0) }
  var document: Data { publicBytes(1) }
  var hasToken: Bool { token.contains { $0 != 0 } }
  var extraCount: Int { ranges[2].count }
  private func publicBytes(_ field:Int) -> Data {
    guard let p=buffer.data else { return Data() }
    return Data(bytes:p.advanced(by:ranges[field].lowerBound),count:ranges[field].count)
  }
  func withExtra<T>(_ body:(UnsafeBufferPointer<UInt8>) throws -> T) throws -> T {
    guard let p=buffer.data else { throw IOSVaultFailure.cancelled }
    return try body(UnsafeBufferPointer(start:p.advanced(by:ranges[2].lowerBound),count:ranges[2].count))
  }
  func close() { let owned=buffer;buffer=VaultMobileBuffer(data:nil,len:0);vault_mobile_free(owned) }
  deinit { close() }
}

enum IOSWalletStartChoice: Equatable {
  static let minimumHeight: UInt32 = 419_200
  static let minimumMonth: UInt32 = 201_810

  case none
  case month(UInt32)
  case height(UInt32)

  init(kind: UInt8, value: UInt32) throws {
    switch (kind, value) {
    case (0, 0): self = .none
    case (1, let month) where Self.isCanonicalMonth(month): self = .month(month)
    case (2, let height) where height >= Self.minimumHeight: self = .height(height)
    default: throw IOSVaultFailure.corrupt
    }
  }

  var wire: (kind: UInt8, value: UInt32) {
    switch self {
    case .none: return (0, 0)
    case .month(let value): return (1, value)
    case .height(let value): return (2, value)
    }
  }

  static func isCanonicalMonth(_ value: UInt32) -> Bool {
    value >= minimumMonth && value <= 999_912 && (1...12).contains(value % 100)
  }

  static func canonicalMonthValue(_ value: String) -> UInt32? {
    guard IOSVaultSetupMonth.isCanonical(value),
          let year = UInt32(value.prefix(4)),
          let month = UInt32(value.suffix(2)) else { return nil }
    return year * 100 + month
  }
}

struct IOSWalletAdditionMetadata: Equatable {
  let origin: UInt8
  let setupMonth: String
  let walletStart: IOSWalletStartChoice

  init(origin: UInt8, setupMonth: String, walletStart: IOSWalletStartChoice) throws {
    guard [UInt8(1), 2].contains(origin), IOSVaultSetupMonth.isCanonical(setupMonth),
          let setupValue = IOSWalletStartChoice.canonicalMonthValue(setupMonth) else {
      throw IOSVaultFailure.invalidInput
    }
    switch walletStart {
    case .none: break
    case .month(let value):
      guard origin == 2, value <= setupValue else { throw IOSVaultFailure.invalidInput }
    case .height:
      guard origin == 2 else { throw IOSVaultFailure.invalidInput }
    }
    self.origin = origin
    self.setupMonth = setupMonth
    self.walletStart = walletStart
  }

  init(_ bytes: Data) throws {
    guard bytes.count == 13,
          let setupMonth = String(bytes: bytes[1..<8], encoding: .ascii) else {
      throw IOSVaultFailure.invalidInput
    }
    let value = bytes[9..<13].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    let walletStart: IOSWalletStartChoice
    do { walletStart = try IOSWalletStartChoice(kind: bytes[8], value: value) }
    catch { throw IOSVaultFailure.invalidInput }
    try self.init(origin: bytes[0], setupMonth: setupMonth, walletStart: walletStart)
  }

  var bytes: Data {
    let wire = walletStart.wire
    var value = wire.value.bigEndian
    var result = Data([origin]) + Data(setupMonth.utf8) + Data([wire.kind])
    withUnsafeBytes(of: &value) { result.append(contentsOf: $0) }
    return result
  }
}

struct IOSWalletPresentation: Equatable {
  let name: String
  let avatar: UInt8
  let confirmed: Bool
  let origin: UInt8
  let month: String?
  let walletStart: IOSWalletStartChoice
  let session: IOSWalletSelectionSession

  init(_ bytes: UnsafeBufferPointer<UInt8>) throws {
    guard bytes.count == 154 else { throw IOSVaultFailure.corrupt }
    let nameCount = Int(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
    guard nameCount <= IOSVaultAccountName.maxUTF8Bytes,
          bytes[(2 + nameCount)..<130].allSatisfy({ $0 == 0 }),
          let decoded = String(bytes: bytes[2..<(2 + nameCount)], encoding: .utf8),
          IOSVaultAccountName.canonical(decoded) == decoded,
          (0...15).contains(bytes[130]), bytes[131] <= 1,
          bytes[132] <= 2, bytes[133] <= 1 else {
      throw IOSVaultFailure.corrupt
    }
    let decodedMonth: String?
    if bytes[133] == 1 {
      let value = String(bytes: bytes[134..<141], encoding: .ascii)
      guard let value, IOSVaultSetupMonth.isCanonical(value) else {
        throw IOSVaultFailure.corrupt
      }
      decodedMonth = value
    } else {
      guard bytes[134..<141].allSatisfy({ $0 == 0 }) else { throw IOSVaultFailure.corrupt }
      decodedMonth = nil
    }
    name = decoded
    avatar = bytes[130]
    confirmed = bytes[131] == 1
    origin = bytes[132]
    month = decodedMonth
    let startValue = bytes[142..<146].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    walletStart = try IOSWalletStartChoice(kind: bytes[141], value: startValue)
    switch walletStart {
    case .none: break
    case .month(let value):
      guard origin == 2,
            let setupMonth = decodedMonth.flatMap(IOSWalletStartChoice.canonicalMonthValue),
            value <= setupMonth else { throw IOSVaultFailure.corrupt }
    case .height:
      guard origin == 2 else { throw IOSVaultFailure.corrupt }
    }
    session = try IOSWalletSelectionSession(Data(bytes[146..<154]))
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

enum IOSWalletOutcome: UInt32 {
  case ok = 0
  case mismatch = 1
  case duplicate = 2
  case full = 3
  case delayed = 4
  case storage = 5
  case stale = 6
  case pending = 7
  case invalid = 8
}

enum IOSWalletAttemptKind: UInt8 {
  case unlock = 1
  case add = 6
  case oldPasscode = 3
  case newPasscode = 4
  case delete = 5
}

enum IOSSelectedReauthorizationPurpose: UInt8 {
  case ordinarySign = 1
  case sharedSpendFinish = 2
  case signingRoundFinish = 3
  case phrase = 4

  func intent(token: VaultNativeToken) -> Data {
    var value = Data([rawValue])
    withUnsafeBytes(of: token) { value.append(contentsOf: $0) }
    return value
  }
}

enum IOSWalletNative {
  static func call(_ command:UInt32, root:UnsafeBufferPointer<UInt8> = .init(start:nil,count:0),
                   document:Data=Data(),counter:Data=Data(),pin:UnsafeBufferPointer<UInt8> = .init(start:nil,count:0),
                   material:UnsafeBufferPointer<UInt8> = .init(start:nil,count:0), clock:Data=Data(),token:Data=Data(),kind:Data=Data()) throws -> IOSWalletReply {
    try document.withUnsafeBytes { d in try counter.withUnsafeBytes { c in try clock.withUnsafeBytes { t in try token.withUnsafeBytes { h in try kind.withUnsafeBytes { k in
      let fields=[root, d.bindMemory(to:UInt8.self),c.bindMemory(to:UInt8.self),pin,material,t.bindMemory(to:UInt8.self),h.bindMemory(to:UInt8.self),k.bindMemory(to:UInt8.self)]
      let count=32+fields.reduce(0){$0+$1.count}
      guard count <= 4096 else { throw IOSVaultFailure.invalidInput }
      let input=IOSWalletBytes(count:count);var offset=0
      for field in fields {
        let n=UInt32(field.count)
        for shift in [24,16,8,0] { input.pointer[offset]=UInt8(truncatingIfNeeded:n >> shift);offset+=1 }
        if let p=field.baseAddress, field.count>0 { input.pointer.advanced(by:offset).update(from:p,count:field.count) }
        offset+=field.count
      }
      return try input.withBytes { try IOSWalletReply(vault_wallet_call(command,$0.baseAddress,$0.count)) }
    } } } } }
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
  static func lock() -> UInt32 { (try? call(6).outcome) ?? 5 }
}

enum IOSWalletOrphanState: Equatable { case absent,rootOnly,documentOnly,both,prepareOnly }
enum IOSWalletWriteStage { case written,fileSynced,replaced,directorySynced,readBack }
private enum IOSWalletWriteTarget { case journal,document,counter }
private enum IOSWalletWriteDisposition { case untouched,mayHaveReplaced }
private struct IOSWalletWriteFailure: Error {
  let target: IOSWalletWriteTarget
  let disposition: IOSWalletWriteDisposition
  let failure: IOSVaultFailure
}
private enum IOSWalletCommitFailure: Error { case noDocumentWrite }

/// Ciphertext-only single writer. Protected actions authenticate roots outside
/// this lock; unclaimed-root observation holds its explicit inspection fence.
final class IOSWalletFiles {
  static let documentBytes = 1_652
  static let counterBytes = 128
  struct Snapshot: Equatable { let document:Data?;let counter:Data? }
  struct OperationSnapshot {
    let snapshot: Snapshot
    let counterUnreadable: Bool
  }
  struct CommitReceipt {
    let snapshot: Snapshot
    let documentChanged: Bool
  }
  let directory:URL
  private static let lock=NSRecursiveLock()
  private static var uncertainDirectories = Set<String>()
  #if DEBUG
  var testStage:((IOSWalletWriteStage)throws->Void)?
  var testFullSync: ((Int32) -> Int32)?
  private let testProtectionVerification: ((URL) throws -> Void)?
  #endif
  #if DEBUG
  init(
    directory: URL,
    testProtectionVerification: ((URL) throws -> Void)? = nil
  ) {
    self.directory = directory
    self.testProtectionVerification = testProtectionVerification
  }
  #else
  init(directory: URL) { self.directory = directory }
  #endif
  static func forApp() -> IOSWalletFiles {
    IOSWalletFiles(directory:FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("vault-root-v1",isDirectory:true))
  }
  private func locked<T>(_ body:()throws->T) rethrows ->T { Self.lock.lock();defer{Self.lock.unlock()};return try body() }
  private var uncertain: Bool { Self.uncertainDirectories.contains(directory.standardizedFileURL.path) }
  private func latchUncertainty() { Self.uncertainDirectories.insert(directory.standardizedFileURL.path) }
  private func clearUncertainty() { Self.uncertainDirectories.remove(directory.standardizedFileURL.path) }
  private func url(_ name:String)->URL {directory.appendingPathComponent(name)}
  private func verifyProtection(_ location: URL) throws {
    #if DEBUG
    if let testProtectionVerification {
      try testProtectionVerification(location)
      return
    }
    #endif
    let attributes = try FileManager.default.attributesOfItem(atPath: location.path)
    let protection = (attributes[.protectionKey] as? FileProtectionType)?.rawValue
      ?? (attributes[.protectionKey] as? String)
    guard protection == FileProtectionType.complete.rawValue else { throw IOSVaultFailure.corrupt }
    var checked = location
    checked.removeAllCachedResourceValues()
    guard try checked.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    else { throw IOSVaultFailure.corrupt }
  }
  private func read(_ name:String,_ size:Int)throws->Data? {
    let fd=open(url(name).path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
    if fd<0 { if errno==ENOENT{return nil};throw IOSVaultFailure.storage }
    defer{Darwin.close(fd)}
    var st=stat()
    guard fstat(fd,&st)==0,st.st_mode&S_IFMT==S_IFREG,st.st_uid==getuid(),st.st_nlink==1,st.st_mode&0o077==0,st.st_size==size else{throw IOSVaultFailure.corrupt}
    try verifyProtection(url(name))
    var bytes=Data(count:size)
    try bytes.withUnsafeMutableBytes{b in
      var offset=0
      while offset<size { let n=Darwin.read(fd,b.baseAddress!.advanced(by:offset),size-offset);guard n>0 else{throw IOSVaultFailure.storage};offset+=n }
    }
    return bytes
  }
  private func abandonedTemporaryName(_ name: String) -> Bool {
    guard name.hasPrefix(".wallet-"), name.hasSuffix(".tmp"), name.count == 48 else {
      return false
    }
    return UUID(uuidString: String(name.dropFirst(8).dropLast(4))) != nil
  }
  private func validAbandonedTemporary(_ metadata: stat) -> Bool {
    metadata.st_mode&S_IFMT == S_IFREG
      && metadata.st_uid == getuid()
      && metadata.st_nlink == 1
      && metadata.st_mode&0o077 == 0
      && metadata.st_size >= 0
      && metadata.st_size <= Self.documentBytes
  }
  func removeAbandonedTemporaries() throws { try locked {
    var directoryMetadata = stat()
    if lstat(directory.path, &directoryMetadata) != 0 {
      if errno == ENOENT { return }
      throw IOSVaultFailure.storage
    }
    guard directoryMetadata.st_mode&S_IFMT == S_IFDIR,
          directoryMetadata.st_uid == getuid() else { throw IOSVaultFailure.storage }
    let entries: [URL]
    do {
      entries = try FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: nil)
    } catch {
      throw IOSVaultFailure.storage
    }
    var removed = false
    do {
      for location in entries where abandonedTemporaryName(location.lastPathComponent) {
        let fd = open(location.path, O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        guard fd >= 0 else { throw IOSVaultFailure.storage }
        var expected = stat()
        let inspected = fstat(fd, &expected) == 0 && validAbandonedTemporary(expected)
        Darwin.close(fd)
        guard inspected else { throw IOSVaultFailure.storage }
        // A crash can leave this create-only file before protection and backup
        // attributes are applied. Its no-follow descriptor metadata and the
        // matching link/inode checks below are the deletion authority; missing
        // per-file protection must not turn a healthy current document corrupt.
        try? verifyProtection(location)
        var current = stat()
        guard lstat(location.path, &current) == 0,
              validAbandonedTemporary(current),
              current.st_dev == expected.st_dev,
              current.st_ino == expected.st_ino,
              unlink(location.path) == 0 else { throw IOSVaultFailure.storage }
        removed = true
      }
    } catch {
      if removed { try syncDirectory() }
      throw (error as? IOSVaultFailure) ?? .storage
    }
    if removed { try syncDirectory() }
  }}
  func snapshot()throws->Snapshot {try locked{Snapshot(document:try read("wallets.bin",Self.documentBytes),counter:try read("attempts.bin",Self.counterBytes))}}
  func operationSnapshot() throws -> OperationSnapshot { try locked {
    let document = try read("wallets.bin", Self.documentBytes)
    do {
      return OperationSnapshot(
        snapshot: Snapshot(document: document, counter: try read("attempts.bin", Self.counterBytes)),
        counterUnreadable: false)
    } catch {
      return OperationSnapshot(
        snapshot: Snapshot(document: document, counter: nil), counterUnreadable: true)
    }
  }}
  func documentSnapshot() throws -> Snapshot { try locked {
    Snapshot(document: try read("wallets.bin", Self.documentBytes), counter: nil)
  }}
  func classify(rootPresent:Bool)throws->IOSWalletOrphanState {try locked{
    let doc=try read("wallets.bin",Self.documentBytes)
    if rootPresent{return doc==nil ? .rootOnly:.both};if doc != nil{return .documentOnly}
    return try journal()==nil ? .absent:.prepareOnly
  }}
  private func journal()throws->Data? {
    guard let bytes=try read("root.prepare",25) else{return nil}
    guard bytes.prefix(8)==Data("VVMINIT1".utf8),bytes[8]<=1,bytes.suffix(16).contains(where:{$0 != 0}) else{throw IOSVaultFailure.corrupt}
    return bytes
  }
  func prepareRoot(storeId:Data)throws {try locked{
    guard !uncertain,storeId.count==16,storeId.contains(where:{$0 != 0}),try read("wallets.bin",Self.documentBytes)==nil else{throw IOSVaultFailure.storage}
    try replaceVault(
      .journal, "root.prepare", Data("VVMINIT1".utf8)+Data([0])+storeId,
      expected: try journal())
  }}
  func finishRoot(storeId:Data)throws {try locked{
    guard !uncertain,var old=try journal(),old.suffix(16)==storeId else{throw IOSVaultFailure.storage}
    let previous=old;old[8]=1
    try replaceVault(.journal, "root.prepare", old, expected: previous)
  }}
  func finishRootIfPresent(storeId:Data)throws {try locked{
    guard !uncertain,storeId.count==16,storeId.contains(where:{$0 != 0}),
          try read("wallets.bin",Self.documentBytes)==nil else{throw IOSVaultFailure.storage}
    guard var old=try journal() else{return}
    guard old.suffix(16)==storeId else{throw IOSVaultFailure.storage}
    if old[8]==0 {
      let previous=old;old[8]=1
      try replaceVault(.journal, "root.prepare", old, expected: previous)
    }
  }}
  func clearPrepareOnly(rootPresent:Bool)throws {try locked{
    guard !rootPresent,try read("wallets.bin",Self.documentBytes)==nil else{throw IOSVaultFailure.storage}
    if try journal() != nil {guard unlink(url("root.prepare").path)==0 else{throw IOSVaultFailure.storage};try syncDirectory()}
  }}
  /// Validate an unclaimed Root64 before allowing setup. Occupied-wallet
  /// observations stay metadata-only; actual protected actions validate their
  /// fresh root separately. Fence writers through the zero-slot proof and read.
  func validateUnclaimedRootForObservation(_ validate: () throws -> Void) throws { try locked {
    guard !uncertain else { throw IOSVaultFailure.storage }
    let before = try snapshot()
    let prepared = try journal()
    if let document = before.document {
      let hint = try IOSWalletNative.call(7, document: document)
      defer { hint.close() }
      guard hint.outcome == IOSWalletOutcome.ok.rawValue, hint.extraCount == 1 else {
        throw IOSVaultFailure.corrupt
      }
      let occupied = try hint.withExtra { $0[0] }
      guard occupied == 0 || occupied == 1 else { throw IOSVaultFailure.corrupt }
      if occupied == 1 { return }
    }
    try validate()
    try requireSnapshot(before)
    guard try journal() == prepared else { throw IOSVaultFailure.storage }
  }}

  func reconcileEmptySetup(rootPresent: Bool) throws { try locked {
    guard !rootPresent,
          try read("wallets.bin", Self.documentBytes) == nil,
          try read("attempts.bin", Self.counterBytes) == nil else {
      throw IOSVaultFailure.storage
    }
    _ = try journal()
    clearUncertainty()
  }}
  func retryableUnclaimedSetupState(rootPresent: Bool) throws -> IOSWalletOrphanState {
    try locked {
      guard !uncertain,
            try read("wallets.bin", Self.documentBytes) == nil,
            try read("attempts.bin", Self.counterBytes) == nil else {
        throw IOSVaultFailure.storage
      }
      let pending = try journal()
      if rootPresent { return .rootOnly }
      return pending == nil ? .absent : .prepareOnly
    }
  }
  func normalizeUnreadableCounter(
    expectedDocument: Data,
    authenticated: Bool
  ) throws -> Snapshot { try locked {
    guard authenticated,
          try read("wallets.bin", Self.documentBytes) == expectedDocument else {
      throw IOSVaultFailure.storage
    }
    do {
      return Snapshot(
        document: expectedDocument, counter: try read("attempts.bin", Self.counterBytes))
    } catch {
      let path = url("attempts.bin").path
      guard unlink(path) == 0 || errno == ENOENT else { throw IOSVaultFailure.storage }
      try syncDirectory()
      clearUncertainty()
      return Snapshot(document: expectedDocument, counter: nil)
    }
  }}
  func withUnchangedDocumentProof<T>(
    expected: Data,
    authenticated: Bool,
    _ body: (Data) throws -> T
  ) throws -> T { try locked {
    guard authenticated, try read("wallets.bin", Self.documentBytes) == expected else {
      throw IOSVaultFailure.storage
    }
    // Keep the ciphertext writer fence through the native cancellation. The
    // exact readback is not evidence once another writer can replace the file.
    return try body(expected)
  }}
  func createDocument(_ bytes:Data,storeId:Data)throws {try locked{
    guard !uncertain,bytes.count==Self.documentBytes,bytes.subdata(in:12..<28)==storeId else{throw IOSVaultFailure.storage}
    if let pending=try journal(){guard pending[8]==1,pending.suffix(16)==storeId else{throw IOSVaultFailure.storage}}
    try replaceVault(.document, "wallets.bin", bytes, expected: nil)
    if try journal() != nil {guard unlink(url("root.prepare").path)==0 else{latchUncertainty();throw IOSVaultFailure.storage};try syncDirectory()}
  }}
  private func requireSnapshot(_ expected:Snapshot)throws {
    guard try read("wallets.bin",1652)==expected.document,try read("attempts.bin",128)==expected.counter else{throw IOSVaultFailure.storage}
  }
  func checkpoint(_ expected:Snapshot,bytes:Data,current:()->Bool)throws->Snapshot {try locked{
    guard !uncertain,bytes.count==128,current() else{throw IOSVaultFailure.cancelled};try requireSnapshot(expected)
    try replaceVault(.counter, "attempts.bin", bytes, expected: expected.counter)
    return try snapshot()
  }}
  func commit(_ expected:Snapshot,document:Data,counter:Data,current:()->Bool)throws->CommitReceipt {try locked{
    guard !uncertain,document.count==1652,counter.count==128,current() else{throw IOSVaultFailure.cancelled};try requireSnapshot(expected)
    do {
      try replace(.counter, "attempts.bin", counter, expected: expected.counter)
    } catch is IOSWalletWriteFailure {
      throw IOSWalletCommitFailure.noDocumentWrite
    }
    let changesDocument = document != expected.document
    guard current() else {
      // The settled counter is authoritative, but no custody document mutation began.
      // A cancelled mismatch/old-PIN attempt therefore remains a genuine cancellation.
      throw IOSVaultFailure.cancelled
    }
    if changesDocument {
      do {
        do {
          try replace(.document, "wallets.bin", document, expected: expected.document)
        } catch let failure as IOSWalletWriteFailure {
          guard failure.disposition == .untouched else { throw failure.failure }
          throw IOSWalletCommitFailure.noDocumentWrite
        }
        guard current() else { throw IOSVaultFailure.storage }
      } catch {
        if case IOSWalletCommitFailure.noDocumentWrite = error { throw error }
        // Once document replacement starts, no caller may classify the result as a
        // cancellation or mutate again before an authenticated exact reread.
        latchUncertainty()
        throw IOSVaultFailure.storage
      }
    }
    return CommitReceipt(snapshot:try snapshot(),documentChanged:changesDocument)
  }}
  func latchCommittedMutationUncertainty() { locked { latchUncertainty() } }
  func reconcileAuthenticated(_ expected:Snapshot,authenticated:Bool)throws {try locked{
    guard authenticated else{throw IOSVaultFailure.storage};try requireSnapshot(expected);clearUncertainty()
  }}
  func startupHint() throws -> Bool {
    try locked {
      guard let document = try read("wallets.bin", Self.documentBytes) else { return false }
      let reply = try IOSWalletNative.call(7, document: document)
      defer { reply.close() }
      guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 1 else {
        throw IOSVaultFailure.corrupt
      }
      return try reply.withExtra { $0[0] == 1 }
    }
  }
  func capacityReachedHint() throws -> Bool {
    try locked {
      guard let document = try read("wallets.bin", Self.documentBytes) else { return false }
      let reply = try IOSWalletNative.call(16, document: document)
      defer { reply.close() }
      guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 1 else {
        throw IOSVaultFailure.corrupt
      }
      return try reply.withExtra {
        guard $0[0] == 0 || $0[0] == 1 else { throw IOSVaultFailure.corrupt }
        return $0[0] == 1
      }
    }
  }
  private func mark(_ stage:IOSWalletWriteStage)throws {
    #if DEBUG
    try testStage?(stage)
    #endif
  }
  private func protect(_ location:URL)throws {
    try FileManager.default.setAttributes([.protectionKey:FileProtectionType.complete,.posixPermissions:location==directory ? 0o700:0o600],ofItemAtPath:location.path)
    var location=location;var values=URLResourceValues();values.isExcludedFromBackup=true;try location.setResourceValues(values)
    try verifyProtection(location)
  }
  private func syncDirectory()throws {
    let fd=open(directory.path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);guard fd>=0 else{throw IOSVaultFailure.storage};defer{Darwin.close(fd)}
    // The directory contains rename metadata, not custody bytes. iOS documents
    // F_FULLFSYNC for file data; directory metadata keeps the existing fsync
    // barrier after every rename/unlink. A failed directory sync remains fatal.
    var st=stat();guard fstat(fd,&st)==0,st.st_mode&S_IFMT==S_IFDIR,fsync(fd)==0 else{throw IOSVaultFailure.storage}
  }
  private func fullSync(_ fd: Int32) throws {
    #if DEBUG
    if let testFullSync {
      guard testFullSync(fd) == 0 else { throw IOSVaultFailure.storage }
      return
    }
    #endif
    // Custody and attempt records require the strongest iOS persistence request.
    // Unsupported filesystems fail closed; never silently downgrade to fsync.
    guard fcntl(fd, F_FULLFSYNC) == 0 else { throw IOSVaultFailure.storage }
  }
  private func replaceVault(
    _ target: IOSWalletWriteTarget,
    _ name: String,
    _ bytes: Data,
    expected: Data?
  ) throws {
    do { try replace(target, name, bytes, expected: expected) }
    catch let failure as IOSWalletWriteFailure { throw failure.failure }
  }
  private func replace(
    _ target: IOSWalletWriteTarget,
    _ name:String,
    _ bytes:Data,
    expected:Data?
  )throws {
    let temporary=url(".wallet-\(UUID().uuidString).tmp")
    var disposition = IOSWalletWriteDisposition.untouched
    do {
      try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.complete,.posixPermissions:0o700]);try protect(directory)
      guard try read(name,bytes.count)==expected else{throw IOSVaultFailure.storage}
      let fd=open(temporary.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC,0o600)
      guard fd>=0 else{throw IOSVaultFailure.storage};defer{Darwin.close(fd);_ = unlink(temporary.path)}
      try protect(temporary)
      try bytes.withUnsafeBytes{b in var offset=0;while offset<b.count{let n=Darwin.write(fd,b.baseAddress!.advanced(by:offset),b.count-offset);guard n>0 else{throw IOSVaultFailure.storage};offset+=n}}
      try mark(.written);try fullSync(fd);try mark(.fileSynced)
      disposition = .mayHaveReplaced
      guard try read(name,bytes.count)==expected,rename(temporary.path,url(name).path)==0 else{throw IOSVaultFailure.storage};try mark(.replaced)
      try syncDirectory();try mark(.directorySynced)
      guard try read(name,bytes.count)==bytes else{throw IOSVaultFailure.storage};try mark(.readBack)
    } catch {
      if target != .counter, disposition == .mayHaveReplaced { latchUncertainty() }
      throw IOSWalletWriteFailure(
        target: target, disposition: disposition,
        failure: (error as? IOSVaultFailure) ?? .storage)
    }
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
    let (status, object) = keychain.copy(IOSWalletRootQueries.retrieval(returnData: true))
    guard status == errSecSuccess else {
      switch status {
      case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
        // This fixed root never authenticates the user. These statuses are an
        // unusable custody policy, not an OS/PIN cancellation to retry.
        throw IOSVaultFailure.custodyCorrupt
      default: throw IOSVaultFailure.keychain(status).custodyReadFailure
      }
    }
    guard let object, CFGetTypeID(object) == CFDictionaryGetTypeID() else { throw IOSVaultFailure.custodyCorrupt }
    let dictionary = unsafeBitCast(object, to: CFDictionary.self)
    guard let data = try IOSWalletRootQueries.validate(dictionary, requireData: true),
          let pointer = CFDataGetBytePtr(data) else { throw IOSVaultFailure.custodyCorrupt }
    let root = UnsafeBufferPointer(start: pointer, count: IOSWalletRootQueries.recordBytes)
    let checked = try IOSWalletNative.call(8, root: root)
    defer { checked.close() }
    guard checked.outcome == IOSWalletOutcome.ok.rawValue else { throw IOSVaultFailure.custodyCorrupt }
    // The buffer is borrowed from the CFData returned by SecItemCopyMatching.
    // Keep both the returned object and its data explicitly alive through the
    // callback without introducing another secret-bearing Data copy.
    return try withExtendedLifetime(object) {
      try withExtendedLifetime(data) {
        try body(root)
      }
    }
  }

  fileprivate func withFreshRootForObservation<T>(
    _ body: (UnsafeBufferPointer<UInt8>) throws -> T
  ) throws -> T {
    let (status, object) = keychain.copy(IOSWalletRootQueries.retrieval(returnData: true))
    guard status == errSecSuccess else { throw Self.queryObservationError(status) }
    guard let object, CFGetTypeID(object) == CFDictionaryGetTypeID() else {
      throw IOSWalletRootObservationError(
        failure: .custodyCorrupt,
        issue: .keychainCorrupt)
    }
    let dictionary = unsafeBitCast(object, to: CFDictionary.self)
    guard let data = try IOSWalletRootQueries.validateForObservation(
      dictionary,
      requireData: true),
      let pointer = CFDataGetBytePtr(data) else {
      throw IOSWalletRootObservationError(
        failure: .custodyCorrupt,
        issue: .keychainCorrupt)
    }
    let root = UnsafeBufferPointer(start: pointer, count: IOSWalletRootQueries.recordBytes)
    let checked = try IOSWalletNative.call(8, root: root)
    defer { checked.close() }
    guard checked.outcome == IOSWalletOutcome.ok.rawValue else {
      throw IOSWalletRootObservationError(
        failure: .custodyCorrupt,
        issue: .keychainCorrupt)
    }
    return try withExtendedLifetime(object) {
      try withExtendedLifetime(data) {
        try body(root)
      }
    }
  }
}

enum IOSWalletCredentialMethod: UInt8, Equatable {
  case pin = 1
  case password = 2
}

/// Bounded native credential storage. UIKit renders only bullets for PINs and
/// clears the secure password field before this owner is transferred.
final class IOSWalletPIN {
  static let pinCount = 6
  static let count = pinCount
  static let passwordMinimum = 8
  static let passwordMaximum = 64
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

  func setPassword(_ value: String) -> Bool {
    guard method == .password else { return false }
    var candidate = Array(value.utf8)
    defer {
      candidate.withUnsafeMutableBytes {
        _ = memset_s($0.baseAddress, $0.count, 0, $0.count)
      }
    }
    guard candidate.count >= Self.passwordMinimum,
          candidate.count <= Self.passwordMaximum,
          candidate.allSatisfy({ (0x21...0x7e).contains($0) }),
          candidate.contains(where: { (65...90).contains($0) || (97...122).contains($0) }),
          candidate.contains(where: { (48...57).contains($0) }),
          candidate.contains(where: {
            !((48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0))
          }) else { return false }
    erase()
    candidate.withUnsafeBytes { source in
      guard let base = source.baseAddress else { return }
      bytes.pointer.update(from: base.assumingMemoryBound(to: UInt8.self), count: candidate.count)
    }
    length = candidate.count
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

enum IOSWalletDraftAdditionError: Error, Equatable {
  /// The candidate document was not published and an authenticated exact reread
  /// confirmed the pre-commit snapshot, so the original Rust draft remains retryable.
  case retryablePrecommitStorage
}

/// Owns the native reserve -> durable counter -> probe -> durable files -> ACK sequence.
/// It never presents UI and never returns before Rust has accepted the exact readback.
final class IOSMultiWalletStore {
  let files: IOSWalletFiles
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
  private let ackDeadline: TimeInterval = 120
  private let rootInspectionLock = NSRecursiveLock()
  #if DEBUG
  var testAfterSetupDocumentCommit: (() -> Void)?
  #endif

  init(
    files: IOSWalletFiles = .forApp(),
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
    self.files = files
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

  private func acknowledge(
    _ receipt: IOSWalletFiles.CommitReceipt,
    token: Data,
    current: () -> Bool,
    verificationOnly: Bool = false
  ) throws -> IOSWalletAttemptResult {
    let committed = receipt.snapshot
    guard let document = committed.document, let counter = committed.counter else {
      if receipt.documentChanged { files.latchCommittedMutationUncertainty() }
      throw IOSVaultFailure.storage
    }
    let deadline = IOSMonotonicClock.now() + ackDeadline
    do {
      while true {
        guard current() else {
          throw receipt.documentChanged ? IOSVaultFailure.storage : .cancelled
        }
        let acknowledged = try IOSWalletNative.call(
          4, document: document, counter: counter, token: token)
        guard let outcome = IOSWalletOutcome(rawValue: acknowledged.outcome) else {
          acknowledged.close(); throw IOSVaultFailure.storage
        }
        if outcome == .pending {
          acknowledged.close()
          guard IOSMonotonicClock.now() < deadline else { throw IOSVaultFailure.storage }
          Thread.sleep(forTimeInterval: 0.01)
          continue
        }
        if verificationOnly, outcome == .ok {
          guard !acknowledged.hasToken, acknowledged.extraCount == 0,
                acknowledged.counter.isEmpty, acknowledged.document.isEmpty,
                acknowledged.waitMs == 0 else {
            acknowledged.close()
            throw IOSVaultFailure.storage
          }
        }
        let result = IOSWalletAttemptResult(
          outcome: outcome, delayMilliseconds: acknowledged.waitMs,
          continuation: acknowledged.hasToken ? acknowledged.token : Data())
        acknowledged.close()
        if receipt.documentChanged, outcome != .ok { throw IOSVaultFailure.storage }
        return result
      }
    } catch {
      if receipt.documentChanged {
        files.latchCommittedMutationUncertainty()
        throw IOSVaultFailure.storage
      }
      throw error
    }
  }

  private func observationState() throws -> IOSWalletOrphanState {
    rootInspectionLock.lock()
    defer { rootInspectionLock.unlock() }
    // Startup recovery principle: KeystoneHQ/keystone3-firmware 3.2.0,
    // 3690bf1f, src/main.c:83-86 and src/managers/account_manager.c:755-799; no code reused.
    try files.removeAbandonedTemporaries()
    let present = try roots.presentForObservation()
    if present {
      // Empty storage must have a valid noninteractive root before it can
      // admit setup, even when Keychain attributes look current.
      try files.validateUnclaimedRootForObservation {
        try roots.withFreshRootForObservation { _ in () }
      }
    }
    return try files.classify(rootPresent: present)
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
      case .absent: return IOSVaultInventoryObservation(.empty)
      case .both:
        return try files.startupHint()
          ? IOSVaultInventoryObservation(.locked, recoveryEligible: true)
          : IOSVaultInventoryObservation(.empty)
      case .rootOnly: return IOSVaultInventoryObservation(.empty)
      case .documentOnly: return IOSVaultInventoryObservation(.missing, .keychainMissing)
      case .prepareOnly: return IOSVaultInventoryObservation(.empty)
      }
    } catch let failure as IOSWalletRootObservationError {
      return IOSVaultInventoryObservation(.unavailable, failure.issue)
    } catch let failure as IOSVaultFailure {
      return IOSVaultInventoryObservation(failure == .corrupt ? .corrupt : .unavailable)
    } catch {
      return IOSVaultInventoryObservation(.unavailable)
    }
  }

  func capacityReached() throws -> Bool {
    // Capacity uses only the current public document hint.
    try files.capacityReachedHint()
  }

  /// Creates only the root and authenticated empty document. Adding wallet material
  /// remains a separate durable attempt and cannot be published by this method.
  func prepareEmptyStore() throws {
    let orphanState = try state()
    switch orphanState {
    case .both: return
    case .prepareOnly:
      try files.reconcileEmptySetup(rootPresent: false)
      try files.clearPrepareOnly(rootPresent: false)
    case .rootOnly:
      do {
        try finishPreparedRootSetup()
      } catch let failure as IOSWalletRootObservationError {
        throw failure.failure
      }
      return
    case .documentOnly:
      throw IOSVaultFailure.custodyMissing
    case .absent:
      try files.reconcileEmptySetup(rootPresent: false)
    }
    let generated = try IOSWalletNative.call(0)
    defer { generated.close() }
    let storeId = try generated.withExtra { root -> Data in
      guard root.count == IOSWalletRootQueries.recordBytes, let base = root.baseAddress else {
        throw IOSVaultFailure.storage
      }
      return Data(bytes: base.advanced(by: 16), count: 16)
    }
    try files.prepareRoot(storeId: storeId)
    let installed = try roots.add(generated)
    guard installed == storeId else { throw IOSVaultFailure.storage }
    try files.finishRoot(storeId: storeId)
    let empty = try generated.withExtra { root in
      try IOSWalletNative.call(1, root: root)
    }
    defer { empty.close() }
    guard empty.outcome == IOSWalletOutcome.ok.rawValue,
          empty.document.count == IOSWalletFiles.documentBytes else { throw IOSVaultFailure.storage }
    try files.createDocument(empty.document, storeId: storeId)
  }

  /// Recovery entry may be retried only when the writer still proves that no
  /// custody document or auxiliary attempt record exists and no rename is uncertain.
  func prepareEmptyStoreForRecoveryEntry() throws {
    do {
      try prepareEmptyStore()
    } catch let failure as IOSVaultFailure where failure == .storage {
      do {
        _ = try files.retryableUnclaimedSetupState(rootPresent: roots.present())
      } catch {
        throw failure
      }
      throw IOSVaultFailure.unavailable
    }
  }

  /// Finishes setup after Keychain add completed before the document write.
  private func finishPreparedRootSetup() throws {
    guard try observationState() == .rootOnly else { throw IOSVaultFailure.storage }
    let before = try files.snapshot()
    try roots.withFreshRootForObservation { root in
      let checked = try IOSWalletNative.call(
        8, root: root, counter: before.counter ?? Data(),
        clock: before.counter == nil ? Data() : try clock())
      defer { checked.close() }
      guard checked.outcome == IOSWalletOutcome.ok.rawValue else { throw IOSVaultFailure.custodyCorrupt }
      let storeId = Data(bytes: root.baseAddress!.advanced(by: 16), count: 16)
      try files.reconcileAuthenticated(before, authenticated: true)
      try files.finishRootIfPresent(storeId: storeId)
      let empty = try IOSWalletNative.call(1, root: root)
      defer { empty.close() }
      guard empty.outcome == IOSWalletOutcome.ok.rawValue else { throw IOSVaultFailure.storage }
      guard try files.snapshot() == before else { throw IOSVaultFailure.storage }
      try files.createDocument(empty.document, storeId: storeId)
    }
  }

  private func authenticatedOperationSnapshot(
    _ observed: IOSWalletFiles.OperationSnapshot,
    root: UnsafeBufferPointer<UInt8>
  ) throws -> IOSWalletFiles.Snapshot {
    guard let document = observed.snapshot.document else {
      throw IOSVaultFailure.custodyMissing
    }
    let checked = try IOSWalletNative.call(
      8, root: root, document: document,
      counter: observed.snapshot.counter ?? Data(),
      clock: observed.snapshot.counter == nil ? Data() : try clock())
    defer { checked.close() }
    guard checked.outcome == IOSWalletOutcome.ok.rawValue else {
      throw IOSVaultFailure.custodyCorrupt
    }
    if observed.counterUnreadable {
      return try files.normalizeUnreadableCounter(
        expectedDocument: document, authenticated: true)
    }
    try files.reconcileAuthenticated(observed.snapshot, authenticated: true)
    return observed.snapshot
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
    let observed = try files.operationSnapshot()
    guard let document = observed.snapshot.document else { throw IOSVaultFailure.custodyMissing }
    var pendingToken = Data()
    var releaseExpectedDocument: Data?
    var securityLogRetirement: Data?
    do {
      return try roots.withFreshRoot { root in
      guard current() else { throw IOSVaultFailure.cancelled }
      let initial = try authenticatedOperationSnapshot(observed, root: root)
      let reservationClock = try clock()
      let kindField = Data([kind.rawValue])
      let operationDeadline = monotonicNow() + ackDeadline
      let operationCurrent = { current() && self.monotonicNow() < operationDeadline }
      let reserved = try IOSWalletNative.call(
        2, root: root, document: document, counter: initial.counter ?? Data(),
        clock: reservationClock, token: continuation, kind: kindField)
      defer { reserved.close() }
      guard let reserveOutcome = IOSWalletOutcome(rawValue: reserved.outcome) else {
        throw IOSVaultFailure.storage
      }
      if reserveOutcome == .delayed, !reserved.counter.isEmpty {
        // Missing-counter recovery is itself durable before the delay is shown.
        _ = try files.checkpoint(initial, bytes: reserved.counter, current: operationCurrent)
        return IOSWalletAttemptResult(outcome: .delayed,
          delayMilliseconds: reserved.waitMs, continuation: Data())
      }
      guard reserveOutcome == .ok, reserved.hasToken,
            reserved.counter.count == IOSWalletFiles.counterBytes else {
        return IOSWalletAttemptResult(outcome: reserveOutcome,
          delayMilliseconds: reserved.waitMs, continuation: reserved.token)
      }
      pendingToken = reserved.token
      let reservedSnapshot = try files.checkpoint(
        initial, bytes: reserved.counter, current: operationCurrent)
      guard operationCurrent() else { throw IOSVaultFailure.cancelled }
      let prepared = try pin.withBytes { pinBytes in
        try IOSWalletNative.call(
          3, root: root, document: document, counter: reservedSnapshot.counter ?? Data(),
          pin: pinBytes, material: material, clock: try clock(),
          token: reserved.token)
      }
      defer { prepared.close() }
      guard prepared.outcome == IOSWalletOutcome.pending.rawValue,
            prepared.counter.count == IOSWalletFiles.counterBytes,
            prepared.document.count == IOSWalletFiles.documentBytes,
            prepared.hasToken else { throw IOSVaultFailure.storage }
      pendingToken = prepared.token
      if prepared.document != reservedSnapshot.document {
        releaseExpectedDocument = reservedSnapshot.document
      }
      var authenticatedIdentity: IOSWalletCredentialIdentity?
      var biometricEnrollmentRetired = false
      var commitSnapshot = reservedSnapshot
      if kind != .newPasscode, prepared.extraCount != 0 {
        guard prepared.extraCount == 17 else { throw IOSVaultFailure.storage }
        let identity = try prepared.withExtra(IOSWalletCredentialIdentity.init)
        commitSnapshot = try files.checkpoint(
          reservedSnapshot, bytes: prepared.counter, current: operationCurrent)
        if let removalIdentity = biometricRemovalIdentity {
          guard kind == .oldPasscode, identity == removalIdentity else { throw IOSVaultFailure.storage }
        } else {
          biometricEnrollmentRetired = try authenticateBiometricEnrollment(
            identity, operationCurrent, willPromptBiometrics)
        }
        authenticatedIdentity = identity
      }
      if kind == .delete, prepared.document != reservedSnapshot.document,
         authenticatedIdentity == nil {
        throw IOSVaultFailure.storage
      }
      if kind == .delete, prepared.document != reservedSnapshot.document,
         let identity = authenticatedIdentity {
        guard current() else { throw IOSVaultFailure.cancelled }
        securityLogRetirement = identity.walletID
        try IOSWalletSecurityLog.shared.retire(walletID: identity.walletID)
      }
      let committed = try files.commit(
        commitSnapshot, document: prepared.document, counter: prepared.counter,
        current: operationCurrent)
      // Keep the factor until the removal document is durable, but require its
      // exact cleanup before Rust can publish a successful removal ACK.
      if kind == .delete, let authenticatedIdentity {
        do {
          try retireBiometricEnrollment(authenticatedIdentity)
        } catch {
          throw (error as? IOSVaultFailure) ?? IOSVaultFailure.storage
        }
      }
      let result = try acknowledge(
        committed, token: prepared.token, current: operationCurrent)
      pendingToken.removeAll(keepingCapacity: false)
      guard Self.resultHasRequiredCredentialIdentity(
        outcome: result.outcome, identity: authenticatedIdentity,
        identityRequired: kind != .newPasscode
      ) else {
        // A successful ACK has already published native authorization. Revoke it
        // best-effort, while the caller's storage owner blocks every later use.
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
        after: error, token: pendingToken,
        expectedUnchangedDocument: releaseExpectedDocument,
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
    guard intent.count == 33, (1...4).contains(intent[0]),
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
    let observed = try files.operationSnapshot()
    guard let document = observed.snapshot.document else {
      throw IOSVaultFailure.custodyMissing
    }
    var pendingToken = Data()
    do {
      return try roots.withFreshRoot { root in
        guard current(), try selectionSession() == selectedSession else {
          throw IOSVaultFailure.cancelled
        }
        let initial = try authenticatedOperationSnapshot(observed, root: root)
        let operationDeadline = min(monotonicNow() + ackDeadline, deadline)
        let selectedCurrent = {
          current() && self.monotonicNow() < operationDeadline &&
            (try? self.selectionSession()) == selectedSession
        }
        let reserved = try material.withUnsafeBytes { intentBytes in
          try IOSWalletNative.call(
            2, root: root, document: document,
            counter: initial.counter ?? Data(),
            material: intentBytes.bindMemory(to: UInt8.self),
            clock: try clock(), token: selectedSession.bytes, kind: Data([reservationKind]))
        }
        defer { reserved.close() }
        guard let reserveOutcome = IOSWalletOutcome(rawValue: reserved.outcome) else {
          throw IOSVaultFailure.storage
        }
        if reserveOutcome == .delayed, !reserved.counter.isEmpty {
          _ = try files.checkpoint(
            initial, bytes: reserved.counter, current: selectedCurrent)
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
        guard reserved.hasToken,
              reserved.counter.count == IOSWalletFiles.counterBytes else {
          throw IOSVaultFailure.storage
        }
        let reservedSnapshot = try files.checkpoint(
          initial, bytes: reserved.counter, current: selectedCurrent)
        guard selectedCurrent() else { throw IOSVaultFailure.cancelled }
        let prepared = try pin.withBytes { pinBytes in
          try IOSWalletNative.call(
            3, root: root, document: document,
            counter: reservedSnapshot.counter ?? Data(), pin: pinBytes,
            clock: try clock(), token: reserved.token)
        }
        defer { prepared.close() }
        guard prepared.outcome == IOSWalletOutcome.pending.rawValue,
              prepared.counter.count == IOSWalletFiles.counterBytes,
              prepared.document.count == IOSWalletFiles.documentBytes,
              prepared.document == reservedSnapshot.document,
              prepared.hasToken else { throw IOSVaultFailure.storage }
        pendingToken = prepared.token
        let identity: IOSWalletCredentialIdentity?
        var biometricEnrollmentRetired = false
        var commitSnapshot = reservedSnapshot
        if prepared.extraCount == 0 {
          identity = nil
        } else {
          guard prepared.extraCount == 17 else { throw IOSVaultFailure.storage }
          identity = try prepared.withExtra(IOSWalletCredentialIdentity.init)
          guard identity == expectedIdentity else { throw IOSVaultFailure.storage }
          commitSnapshot = try files.checkpoint(
            reservedSnapshot, bytes: prepared.counter, current: selectedCurrent)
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
        let committed = try files.commit(
          commitSnapshot, document: prepared.document,
          counter: prepared.counter, current: selectedCurrent)
        let result = try acknowledge(
          committed, token: prepared.token, current: selectedCurrent,
          verificationOnly: verificationOnly)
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
        after: error, token: pendingToken,
        expectedUnchangedDocument: nil)
    }
  }

  private func classifyDraftPrecommitStorage(
    expected: IOSWalletFiles.Snapshot,
    root: UnsafeBufferPointer<UInt8>
  ) throws -> Never {
    let observed = try files.operationSnapshot()
    guard let expectedDocument = expected.document,
          observed.snapshot.document == expectedDocument else {
      throw IOSVaultFailure.storage
    }
    let checked = try IOSWalletNative.call(
      8, root: root, document: expectedDocument,
      counter: observed.snapshot.counter ?? Data(),
      clock: observed.snapshot.counter == nil ? Data() : try clock())
    defer { checked.close() }
    guard checked.outcome == IOSWalletOutcome.ok.rawValue else {
      throw IOSVaultFailure.storage
    }
    throw IOSWalletDraftAdditionError.retryablePrecommitStorage
  }

  /// Durably settle one duplicate check, returning an exact process-local
  /// continuation. An interactive setup keeps no raw PIN or Root64 after this call.
  func authorizeDraftPIN(
    _ pin: IOSWalletPIN, interactiveSetup: Bool, current: @escaping () -> Bool
  ) throws -> IOSWalletAttemptResult {
    guard pin.isComplete, current() else { throw IOSVaultFailure.invalidInput }
    let observed = try files.operationSnapshot()
    guard let document = observed.snapshot.document else { throw IOSVaultFailure.custodyMissing }
    var pendingToken = Data()
    var releaseExpectedDocument: Data?
    do {
      return try roots.withFreshRoot { root in
        guard current() else { throw IOSVaultFailure.cancelled }
        let initial = try authenticatedOperationSnapshot(observed, root: root)
        let reserved = try IOSWalletNative.call(
          2, root: root, document: document, counter: initial.counter ?? Data(),
          clock: try clock(), kind: Data(interactiveSetup ? [6, 1] : [6]))
        defer { reserved.close() }
        guard let reserveOutcome = IOSWalletOutcome(rawValue: reserved.outcome) else {
          throw IOSVaultFailure.storage
        }
        if reserveOutcome == .delayed, !reserved.counter.isEmpty {
          _ = try files.checkpoint(initial, bytes: reserved.counter, current: current)
          return IOSWalletAttemptResult(
            outcome: .delayed, delayMilliseconds: reserved.waitMs, continuation: Data())
        }
        guard reserveOutcome == .ok, reserved.hasToken,
              reserved.counter.count == IOSWalletFiles.counterBytes else {
          return IOSWalletAttemptResult(
            outcome: reserveOutcome, delayMilliseconds: reserved.waitMs,
            continuation: reserved.hasToken ? reserved.token : Data())
        }
        pendingToken = reserved.token
        let reservedSnapshot: IOSWalletFiles.Snapshot
        do {
          reservedSnapshot = try files.checkpoint(
            initial, bytes: reserved.counter, current: current)
        } catch let failure as IOSVaultFailure where failure == .storage {
          try classifyDraftPrecommitStorage(expected: initial, root: root)
        }
        guard current() else { throw IOSVaultFailure.cancelled }
        let authorized = try pin.withBytes { pinBytes in
          try IOSWalletNative.call(
            3, root: root, document: document,
            counter: reservedSnapshot.counter ?? Data(), pin: pinBytes,
            clock: try clock(), token: reserved.token)
        }
        defer { authorized.close() }
        guard authorized.outcome == IOSWalletOutcome.pending.rawValue,
              authorized.counter.count == IOSWalletFiles.counterBytes,
              authorized.document.count == IOSWalletFiles.documentBytes,
              authorized.hasToken else { throw IOSVaultFailure.storage }
        pendingToken = authorized.token
        if authorized.document != reservedSnapshot.document {
          releaseExpectedDocument = reservedSnapshot.document
        }
        let authorizationReceipt: IOSWalletFiles.CommitReceipt
        do {
          authorizationReceipt = try files.commit(
            reservedSnapshot, document: authorized.document,
            counter: authorized.counter, current: current)
        } catch IOSWalletCommitFailure.noDocumentWrite {
          try classifyDraftPrecommitStorage(expected: reservedSnapshot, root: root)
        }
        let authorization = try acknowledge(
          authorizationReceipt, token: authorized.token, current: current)
        pendingToken.removeAll(keepingCapacity: false)
        return IOSWalletAttemptResult(
          outcome: authorization.outcome,
          delayMilliseconds: authorization.delayMilliseconds,
          continuation: authorization.continuation)
      }
    } catch {
      if !pendingToken.isEmpty {
        try releasePending(pendingToken, expectedUnchangedDocument: releaseExpectedDocument)
      }
      throw error
    }
  }

  func commitAuthorizedDraft(
    authorization: Data, draftToken: VaultNativeToken, answers: IOSVaultAnswers,
    metadata: Data,
    biometricEnrollment: IOSVaultBiometrics.PendingEnrollment? = nil,
    current: @escaping () -> Bool
  ) throws -> IOSWalletAttemptResult {
    guard current() else { throw IOSVaultFailure.cancelled }
    _ = try IOSWalletAdditionMetadata(metadata)
    let draftToken = withUnsafeBytes(of: draftToken) { Data($0) }
    guard draftToken.count == 32, draftToken.contains(where: { $0 != 0 }),
          authorization.count == 32, authorization.contains(where: { $0 != 0 }) else {
      throw IOSVaultFailure.invalidInput
    }
    let observed = try files.operationSnapshot()
    var pendingToken = authorization
    var releaseExpectedDocument: Data?
    var boundBiometricIdentity: IOSWalletCredentialIdentity?
    var documentMayHavePublished = false
    do {
      return try roots.withFreshRoot { root in
        guard current() else { throw IOSVaultFailure.cancelled }
        let authorizedSnapshot = try authenticatedOperationSnapshot(observed, root: root)
        guard let authorizedDocument = authorizedSnapshot.document,
              let authorizedCounter = authorizedSnapshot.counter else {
          throw IOSVaultFailure.storage
        }
        let staged = try answers.withDraftAnswers { answerBytes in
          try draftToken.withUnsafeBytes { draftBytes in
            try IOSWalletNative.call(
              14, root: root, document: authorizedDocument, counter: authorizedCounter,
              pin: answerBytes, material: draftBytes.bindMemory(to: UInt8.self),
              token: authorization, kind: metadata)
          }
        }
        defer { staged.close() }
        guard staged.outcome == IOSWalletOutcome.pending.rawValue, staged.hasToken,
              staged.counter.count == IOSWalletFiles.counterBytes,
              staged.document.count == IOSWalletFiles.documentBytes else {
          throw IOSVaultFailure.storage
        }
        pendingToken = staged.token
        if staged.document != authorizedDocument {
          releaseExpectedDocument = authorizedDocument
        }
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
        let committed: IOSWalletFiles.CommitReceipt
        do {
          committed = try files.commit(
            authorizedSnapshot, document: staged.document, counter: staged.counter,
            current: current)
        } catch IOSWalletCommitFailure.noDocumentWrite {
          if let identity = boundBiometricIdentity {
            try retireBiometricEnrollment(identity)
            boundBiometricIdentity = nil
          }
          try classifyDraftPrecommitStorage(expected: authorizedSnapshot, root: root)
        } catch {
          // A non-noDocumentWrite failure cannot prove that the occupied
          // document was not published. Preserve its already-bound factor.
          documentMayHavePublished = true
          throw error
        }
        documentMayHavePublished = true
        releaseExpectedDocument = nil
        #if DEBUG
        testAfterSetupDocumentCommit?()
        #endif
        let result = try acknowledge(committed, token: staged.token, current: current)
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
      if let boundBiometricIdentity, !documentMayHavePublished {
        do { try retireBiometricEnrollment(boundBiometricIdentity) }
        catch { cleanupFailed = true }
      }
      if !pendingToken.isEmpty {
        do {
          try releasePending(
            pendingToken, expectedUnchangedDocument: releaseExpectedDocument)
        } catch {
          cleanupFailed = true
        }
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

  /// Releases only the exact pending reservation. A busy native worker is
  /// drained before cleanup is reported as complete.
  func releasePending(
    _ token: Data,
    expectedUnchangedDocument: Data? = nil
  ) throws {
    guard token.count == 32, token.contains(where: { $0 != 0 }) else {
      throw IOSVaultFailure.invalidInput
    }
    let cancel: (Data) throws -> Void = { proof in
      let deadline = IOSMonotonicClock.now() + self.ackDeadline
      while true {
        let released = try IOSWalletNative.call(
          10, document: proof, token: token)
        guard let outcome = IOSWalletOutcome(rawValue: released.outcome) else {
          released.close(); throw IOSVaultFailure.storage
        }
        released.close()
        if outcome == .ok { return }
        if outcome == .stale { throw IOSVaultFailure.cancelled }
        guard outcome == .pending else { throw IOSVaultFailure.storage }
        guard IOSMonotonicClock.now() < deadline else { throw IOSVaultFailure.busy }
        Thread.sleep(forTimeInterval: 0.01)
      }
    }
    if let expectedUnchangedDocument {
      try files.withUnchangedDocumentProof(
        expected: expectedUnchangedDocument, authenticated: true, cancel)
    } else {
      try cancel(Data())
    }
  }

  /// A failed non-recovery commit remains retryable only when the writer proves
  /// that no custody document replacement began and exact pending cleanup succeeds.
  private func releaseNonRecoveryPending(
    after failure: Error,
    token: Data,
    expectedUnchangedDocument: Data?,
    onExactUnchanged: (() -> Void)? = nil
  ) throws -> Never {
    guard !token.isEmpty else { throw failure }
    do {
      try releasePending(token, expectedUnchangedDocument: expectedUnchangedDocument)
      if expectedUnchangedDocument != nil { onExactUnchanged?() }
    } catch {
      // Once the exact unchanged-document proof is unavailable, cancellation
      // cannot establish which custody document is durable. Invalidate the
      // selected plaintext before returning the storage uncertainty.
      lockAfterUncertainMutation()
      throw IOSVaultFailure.storage
    }
    if case IOSWalletCommitFailure.noDocumentWrite = failure {
      throw IOSVaultFailure.unavailable
    }
    throw failure
  }

  func selectedPresentation() throws -> IOSWalletPresentation {
    let reply = try IOSWalletNative.call(11)
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 154 else {
      throw reply.outcome == IOSWalletOutcome.stale.rawValue ? IOSVaultFailure.cancelled : .storage
    }
    return try reply.withExtra(IOSWalletPresentation.init)
  }

  func selectionSession() throws -> IOSWalletSelectionSession {
    let reply = try IOSWalletNative.call(15)
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 8 else {
      throw reply.outcome == IOSWalletOutcome.stale.rawValue ? IOSVaultFailure.cancelled : .storage
    }
    return try reply.withExtra { try IOSWalletSelectionSession(Data($0)) }
  }

  func selectedCredentialIdentity() throws -> IOSWalletCredentialIdentity {
    let reply = try IOSWalletNative.call(22)
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 17 else {
      throw reply.outcome == IOSWalletOutcome.stale.rawValue ? IOSVaultFailure.cancelled : .storage
    }
    return try reply.withExtra(IOSWalletCredentialIdentity.init)
  }

  func selectedWalletSummary(session: IOSWalletSelectionSession) throws -> (number: Int, count: Int) {
    let reply = try IOSWalletNative.call(21, token: session.bytes)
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

  /// Resolves the public selected wallet's effective Mainnet start height in
  /// Rust. The exact selection session prevents a metadata value from being
  /// combined with a replacement selection or hidden context.
  func selectedEffectiveHeight(session: IOSWalletSelectionSession) throws -> UInt32? {
    let reply = try IOSWalletNative.call(19, token: session.bytes)
    defer { reply.close() }
    return try reply.withExtra { bytes in
      try Self.decodeSelectedEffectiveHeightReply(
        outcome: reply.outcome,
        token: reply.token,
        counter: reply.counter,
        document: reply.document,
        extra: Data(bytes))
    }
  }

  static func decodeSelectedEffectiveHeightReply(
    outcome: UInt32,
    token: Data,
    counter: Data,
    document: Data,
    extra: Data
  ) throws -> UInt32? {
    guard token.count == 32, !token.contains(where: { $0 != 0 }),
          counter.isEmpty, document.isEmpty else {
      throw IOSVaultFailure.storage
    }
    guard outcome == IOSWalletOutcome.ok.rawValue else {
      throw outcome == IOSWalletOutcome.stale.rawValue ? IOSVaultFailure.cancelled : .storage
    }
    guard extra.isEmpty || extra.count == 4 else { throw IOSVaultFailure.storage }
    guard extra.count == 4 else { return nil }
    let value = extra.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    guard value >= IOSWalletStartChoice.minimumHeight else { throw IOSVaultFailure.storage }
    return value
  }

  func updateSelectedPresentation(
    name: String,
    avatar: UInt8,
    expectedSession: IOSWalletSelectionSession,
    current: @escaping () -> Bool
  ) throws -> IOSWalletPresentation {
    guard IOSVaultAccountName.canonical(name) == name, (0...15).contains(avatar), current() else {
      throw IOSVaultFailure.invalidInput
    }
    guard try selectionSession() == expectedSession else { throw IOSVaultFailure.cancelled }
    let nameBytes = Array(name.utf8)
    let observed = try files.operationSnapshot()
    guard let document = observed.snapshot.document else {
      throw IOSVaultFailure.custodyMissing
    }
    var pendingToken = Data()
    var releaseExpectedDocument: Data?
    do {
      return try roots.withFreshRoot { root in
        guard current(), try selectionSession() == expectedSession else {
          throw IOSVaultFailure.cancelled
        }
        let initial = try authenticatedOperationSnapshot(observed, root: root)
        let sessionCurrent = {
          current() && (try? self.selectionSession()) == expectedSession
        }
        let prepared = try nameBytes.withUnsafeBufferPointer { nameBuffer in
          var avatar = avatar
          return try withUnsafeBytes(of: &avatar) { avatarBytes in
            try IOSWalletNative.call(
              12, root: root, document: document,
              counter: initial.counter ?? Data(),
              material: nameBuffer,
              clock: initial.counter == nil ? try clock() : Data(),
              token: expectedSession.bytes,
              kind: Data(avatarBytes))
          }
        }
        defer { prepared.close() }
        guard prepared.outcome == IOSWalletOutcome.pending.rawValue, prepared.hasToken,
              prepared.counter.count == IOSWalletFiles.counterBytes,
              prepared.document.count == IOSWalletFiles.documentBytes else {
          throw IOSVaultFailure.storage
        }
        pendingToken = prepared.token
        if prepared.document != initial.document {
          releaseExpectedDocument = initial.document
        }
        let committed = try files.commit(
          initial, document: prepared.document, counter: prepared.counter, current: sessionCurrent)
        let acknowledged = try acknowledge(
          committed, token: prepared.token, current: sessionCurrent)
        guard acknowledged.outcome == .ok else { throw IOSVaultFailure.storage }
        pendingToken.removeAll(keepingCapacity: false)
        return try selectedPresentation()
      }
    } catch {
      try releaseNonRecoveryPending(
        after: error, token: pendingToken,
        expectedUnchangedDocument: releaseExpectedDocument)
    }
  }

  func selectedBinding(networkToken: Data = Data()) throws -> IOSWalletBytes {
    let reply = try IOSWalletNative.call(13, token: networkToken)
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
      (1...4).contains(authorizationIntent[0]) &&
      authorizationGrant.count == 32 &&
      authorizationGrant.contains(where: { $0 != 0 })
    guard (readIntent.isEmpty && authorized) ||
            (authorizationIntent.isEmpty && authorizationGrant.isEmpty) else {
      throw IOSVaultFailure.invalidInput
    }
    let observed = try files.operationSnapshot()
    guard let document = observed.snapshot.document else { throw IOSVaultFailure.custodyMissing }
    return try roots.withFreshRoot { root in
      guard current() else { throw IOSVaultFailure.cancelled }
      let snapshot = try authenticatedOperationSnapshot(observed, root: root)
      guard let authenticatedDocument = snapshot.document else {
        throw IOSVaultFailure.custodyMissing
      }
      let selected = try authorizationIntent.withUnsafeBytes { intentBytes in
        try IOSWalletNative.call(
          5, root: root, document: authenticatedDocument,
          material: intentBytes.bindMemory(to: UInt8.self), token: readIntent,
          kind: authorizationGrant)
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
    let reply = try IOSWalletNative.call(6)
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
    let deadline = IOSMonotonicClock.now() + ackDeadline
    while true {
      guard current() else { throw IOSVaultFailure.cancelled }
      let reply = try IOSWalletNative.call(17)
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
    let reply = try IOSWalletNative.call(18)
    defer { reply.close() }
    guard let outcome = IOSWalletOutcome(rawValue: reply.outcome) else {
      throw IOSVaultFailure.storage
    }
    guard outcome == .ok else { throw Self.failure(for: outcome) }
    guard reply.extraCount == 8 else { throw IOSVaultFailure.storage }
    return try reply.withExtra { Data($0) }
  }

  func renewAdditionRecovery(_ attempt: Data) throws {
    guard attempt.count == 8, let document = try files.operationSnapshot().snapshot.document else {
      throw IOSVaultFailure.storage
    }
    let reply = try IOSWalletNative.call(26, document: document, token: attempt)
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue else { throw IOSVaultFailure.storage }
  }

  private func lockAfterUncertainMutation() {
    let deadline = IOSMonotonicClock.now() + ackDeadline
    while true {
      guard let reply = try? IOSWalletNative.call(6) else { return }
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
