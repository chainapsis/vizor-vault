import Darwin
import Foundation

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
  // Callers can distinguish a known pre-write failure without constructing it.
  static func isPrecommitFailure(_ error: Error) -> Bool {
    if case IOSWalletCommitFailure.noDocumentWrite = error { return true }
    return false
  }

  static let documentBytes = Int(VAULT_LIMIT_WALLET_DOCUMENT_BYTES)
  static let counterBytes = Int(VAULT_LIMIT_WALLET_COUNTER_BYTES)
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
  /// Observation never inspects the attempt checkpoint: an unusable one is
  /// normalized only by an authenticated protected action.
  func validateUnclaimedRootForObservation(_ validate: () throws -> Void) throws { try locked {
    guard !uncertain else { throw IOSVaultFailure.storage }
    let before = try documentSnapshot()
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
    guard try read("wallets.bin", Self.documentBytes) == before.document,
          try journal() == prepared else { throw IOSVaultFailure.storage }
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
    guard try read("wallets.bin",Self.documentBytes)==expected.document,try read("attempts.bin",Self.counterBytes)==expected.counter else{throw IOSVaultFailure.storage}
  }
  func checkpoint(_ expected:Snapshot,bytes:Data,current:()->Bool)throws->Snapshot {try locked{
    guard !uncertain,bytes.count==128,current() else{throw IOSVaultFailure.cancelled};try requireSnapshot(expected)
    try replaceVault(.counter, "attempts.bin", bytes, expected: expected.counter)
    return try snapshot()
  }}
  func commit(_ expected:Snapshot,document:Data,counter:Data,current:()->Bool)throws->CommitReceipt {try locked{
    guard !uncertain,document.count==Self.documentBytes,counter.count==Self.counterBytes,current() else{throw IOSVaultFailure.cancelled};try requireSnapshot(expected)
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
