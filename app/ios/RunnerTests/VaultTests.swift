import AVFoundation
import Darwin
import CryptoKit
import Flutter
import Foundation
import LocalAuthentication
import Security
import XCTest
import UIKit
@testable import Runner

// This test-only Keychain implements no OS authentication guarantee. Its only
// secret is the checked-in public synthetic BIP39 account, never a user vault.
private final class SyntheticVaultKeychain: IOSVaultKeychain {
  private let lock = NSLock()
  private var record: Data?
  private var recordIdentity: String?
  private(set) var additionMetadata: [[String: Any]] = []
  private(set) var metadataPolicies: [(context: LAContext, noninteractive: Bool, reuse: TimeInterval)] = []
  private(set) var contexts: [LAContext] = []
  private(set) var creationPolicies: [(noninteractive: Bool, reuse: TimeInterval)] = []
  private(set) var readPolicies: [(context: ObjectIdentifier, noninteractive: Bool, reuse: TimeInterval, reason: String)] = []
  private(set) var protectedQueryFlags: [(attributes: Bool, data: Bool, reference: Bool, persistentReference: Bool)] = []
  var copyFailure: OSStatus?
  var inventoryFailure: OSStatus?
  var protectedResult: (([String: Any], Data) -> CFTypeRef)?
  var onCopy: (() -> Void)?

  var recordSnapshot: Data? {
    lock.lock(); defer { lock.unlock() }
    return record
  }

  private func identity(_ values: [String: Any]) -> String {
    "\(values[kSecAttrService as String] as! String)|\(values[kSecAttrAccount as String] as! String)"
  }

  func add(_ query: CFDictionary) -> OSStatus {
    lock.lock()
    defer { lock.unlock() }
    var metadata = query as! [String: Any]
    guard let value = metadata.removeValue(forKey: kSecValueData as String) else {
      return errSecParam
    }
    additionMetadata.append(metadata)
    let context = metadata[kSecUseAuthenticationContext as String] as! LAContext
    creationPolicies.append((context.interactionNotAllowed,
                             context.touchIDAuthenticationAllowableReuseDuration))
    guard record == nil else { return errSecDuplicateItem }
    let data = value as! CFData
    record = Data(bytes: CFDataGetBytePtr(data)!, count: CFDataGetLength(data))
    recordIdentity = identity(metadata)
    return errSecSuccess
  }

  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    let values = query as! [String: Any]
    lock.lock()
    let context = values[kSecUseAuthenticationContext as String] as! LAContext
    let snapshot = record
    let matches = recordIdentity == identity(values)
    let returnsAttributes = values[kSecReturnAttributes as String] as? Bool == true
    let returnsData = values[kSecReturnData as String] as? Bool == true
    if returnsAttributes && !returnsData {
      let policy = (context, context.interactionNotAllowed,
                    context.touchIDAuthenticationAllowableReuseDuration)
      metadataPolicies.append(policy)
      var attributes = additionMetadata.last
      attributes?.removeValue(forKey: kSecUseAuthenticationContext as String)
      attributes?[kSecAttrAccessible as String] = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
      let failure = inventoryFailure
      lock.unlock()
      XCTAssertTrue(policy.1)
      XCTAssertEqual(policy.2, 0)
      guard matches, let attributes else { return (errSecItemNotFound, nil) }
      if let failure { return (failure, nil) }
      return (errSecSuccess, attributes as CFDictionary)
    }
    contexts.append(context)
    readPolicies.append((ObjectIdentifier(context), context.interactionNotAllowed,
                         context.touchIDAuthenticationAllowableReuseDuration,
                         context.localizedReason))
    protectedQueryFlags.append((
      returnsAttributes, returnsData,
      values[kSecReturnRef as String] as? Bool == true,
      values[kSecReturnPersistentRef as String] as? Bool == true))
    let failure = copyFailure
    let hook = onCopy
    let resultOverride = protectedResult
    var attributes = additionMetadata.last
    attributes?.removeValue(forKey: kSecUseAuthenticationContext as String)
    attributes?[kSecAttrAccessible as String] = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
    lock.unlock()
    XCTAssertTrue(returnsData)
    XCTAssertTrue(returnsAttributes)
    hook?()
    if !matches { return (errSecItemNotFound, nil) }
    if let failure { return (failure, nil) }
    guard let snapshot, var attributes else { return (errSecItemNotFound, nil) }
    if let resultOverride { return (errSecSuccess, resultOverride(attributes, snapshot)) }
    attributes[kSecValueData as String] = snapshot as CFData
    return (errSecSuccess, attributes as CFDictionary)
  }

  func replaceSyntheticRecord(_ record: Data?) {
    lock.lock()
    self.record = record
    lock.unlock()
  }

  func delete(_ query: CFDictionary) -> OSStatus {
    lock.lock(); defer { lock.unlock() }
    let values = query as! [String: Any]
    guard record != nil, recordIdentity == identity(values) else { return errSecItemNotFound }
    record = nil
    recordIdentity = nil
    return errSecSuccess
  }
}

/// Test-only Root64 Keychain for exercising the production multi-wallet read
/// path. Root64 is a WhenUnlocked item with no ACL or authentication context.
private final class SyntheticWalletRootKeychain: IOSVaultKeychain {
  private let lock = NSLock()
  private var record: Data?
  private var metadata: [String: Any]?
  private(set) var readPolicies: [(
    hasAuthenticationContext: Bool, hasAccessControl: Bool, noninteractive: Bool
  )] = []
  var onCopy: (() -> Void)?
  var protectedCopyFailure: OSStatus?
  var metadataCopyFailure: OSStatus?
  var protectedResult: (([String: Any], Data) -> CFTypeRef)?
  private(set) var protectedQueryFlags: [(
    attributes: Bool, data: Bool, reference: Bool, persistentReference: Bool
  )] = []

  func add(_ query: CFDictionary) -> OSStatus {
    var values = query as! [String: Any]
    guard let context = values.removeValue(forKey: kSecUseAuthenticationContext as String) as? LAContext,
          context.interactionNotAllowed else { return errSecInteractionNotAllowed }
    guard let raw = values.removeValue(forKey: kSecValueData as String) else {
      return errSecParam
    }
    let value = raw as! CFData
    guard CFDataGetLength(value) == IOSWalletRootQueries.recordBytes,
          let pointer = CFDataGetBytePtr(value) else { return errSecParam }
    lock.lock()
    defer { lock.unlock() }
    guard record == nil else { return errSecDuplicateItem }
    guard values[kSecAttrAccessible as String] as? String ==
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,
          values[kSecAttrAccessControl as String] == nil else {
      return errSecParam
    }
    record = Data(bytes: pointer, count: CFDataGetLength(value))
    metadata = values
    return errSecSuccess
  }

  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    let values = query as! [String: Any]
    guard let context = values[kSecUseAuthenticationContext as String] as? LAContext,
          context.interactionNotAllowed else { return (errSecInteractionNotAllowed, nil) }
    lock.lock()
    let returnsData = values[kSecReturnData as String] as? Bool == true
    if returnsData {
      readPolicies.append((
        values[kSecUseAuthenticationContext as String] != nil,
        values[kSecAttrAccessControl as String] != nil,
        context.interactionNotAllowed))
      protectedQueryFlags.append((
        values[kSecReturnAttributes as String] as? Bool == true,
        true,
        values[kSecReturnRef as String] as? Bool == true,
        values[kSecReturnPersistentRef as String] as? Bool == true))
    }
    guard let record, var metadata,
          values[kSecAttrService as String] as? String == metadata[kSecAttrService as String] as? String,
          values[kSecAttrAccount as String] as? String == metadata[kSecAttrAccount as String] as? String else {
      lock.unlock()
      return (errSecItemNotFound, nil)
    }
    if returnsData {
      metadata[kSecValueData as String] = record as CFData
    }
    let hook = returnsData ? onCopy : nil
    let failure = returnsData ? protectedCopyFailure : metadataCopyFailure
    let resultOverride = returnsData ? protectedResult : nil
    lock.unlock()
    hook?()
    if let failure { return (failure, nil) }
    if let resultOverride { return (errSecSuccess, resultOverride(metadata, record)) }
    return (errSecSuccess, metadata as CFDictionary)
  }

  func replaceSyntheticRecord(_ value: Data?) {
    lock.lock(); record = value; lock.unlock()
  }

  func syntheticRecord() -> Data? {
    lock.lock(); defer { lock.unlock() }; return record
  }

  func mutateMetadata(_ mutation: (inout [String: Any]) -> Void) {
    lock.lock()
    if var value = metadata { mutation(&value); metadata = value }
    lock.unlock()
  }

  func delete(_ query: CFDictionary) -> OSStatus {
    lock.lock()
    defer { lock.unlock() }
    guard record != nil else { return errSecItemNotFound }
    record = nil
    metadata = nil
    return errSecSuccess
  }
}

private final class SyntheticVaultExpectations: IOSVaultExpectations {
  var present: Bool
  var readFailure: IOSVaultFailure?
  var commitFailure = false
  var failAfterWrite = false
  var removalFailure = false
  var failAfterRemoval = false
  var onRemoval: (() -> Void)?
  var onRead: (() -> Void)?
  var pending: IOSVaultPendingCreation?
  var pendingFailure: IOSVaultFailure?
  var explicitForm: IOSVaultExpectationForm?
  private var nextTransaction: UInt8 = 1
  init(present: Bool = false) { self.present = present }
  func read() throws -> Bool {
    onRead?()
    if let readFailure { throw readFailure }
    return present
  }
  func readForm() throws -> IOSVaultExpectationForm? {
    if let explicitForm { return explicitForm }
    return try read() ? .bound(.mainnet) : nil
  }
  func commitNew() throws {
    guard !present, !commitFailure else { throw IOSVaultFailure.storage }
    present = true
    if failAfterWrite { throw IOSVaultFailure.storage }
  }
  func readPendingCreation() throws -> IOSVaultPendingCreation? {
    if let pendingFailure { throw pendingFailure }
    return pending
  }
  func prepareCreation(_ network: IOSVaultNetwork) throws -> IOSVaultPendingCreation {
    guard pending == nil else { throw IOSVaultFailure.storage }
    var id = Data(repeating: 0, count: IOSVaultPendingCreation.transactionBytes)
    id[id.startIndex] = nextTransaction
    nextTransaction &+= 1
    let value = try IOSVaultPendingCreation(state: .prepared, network: network, transactionId: id)
    pending = value
    return value
  }
  func authorizeCreation(_ prepared: IOSVaultPendingCreation) throws -> IOSVaultPendingCreation {
    guard pending == prepared, prepared.state == .prepared else { throw IOSVaultFailure.storage }
    let value = try IOSVaultPendingCreation(state: .authorized, network: prepared.network,
      transactionId: prepared.transactionId)
    pending = value
    return value
  }
  func deleteCreation(_ value: IOSVaultPendingCreation) throws {
    guard pending == value else { throw IOSVaultFailure.storage }
    pending = nil
  }
  func removeVerified() throws {
    onRemoval?()
    guard present, !removalFailure else { throw IOSVaultFailure.storage }
    present = false
    if failAfterRemoval { throw IOSVaultFailure.storage }
  }
  func prepareRemoval() throws -> IOSPreparedVaultExpectationRemoval {
    guard try recoverCreationJournal() == nil else { throw IOSVaultFailure.storage }
    return Prepared(self, present: try read())
  }
  private final class Prepared: IOSPreparedVaultExpectationRemoval {
    private let owner: SyntheticVaultExpectations
    private let present: Bool
    private var closed = false
    var form: IOSVaultExpectationForm? { present ? .bound(.mainnet) : nil }
    init(_ owner: SyntheticVaultExpectations, present: Bool) { self.owner = owner; self.present = present }
    func requireCurrent() throws {
      guard !closed, try owner.read() == present, try owner.readPendingCreation() == nil else { throw IOSVaultFailure.storage }
    }
    func removeVerified() throws { try requireCurrent(); if present { try owner.removeVerified() } }
    func requireAbsent() throws {
      guard !closed, try !owner.read() else { throw IOSVaultFailure.storage }
    }
    func close() throws { closed = true }
  }
}

// Simulator file protection observations are synthetic; syscalls, backup
// exclusion and the system protection setter still execute on actual files.
private final class SyntheticVaultFileProtection: IOSVaultExpectationTestProtection {
  private struct Identity: Hashable { let device: Int32; let inode: UInt64 }
  private var protected: Set<Identity> = []
  var onVerify: ((URL) throws -> Void)?
  private func identity(_ url: URL) throws -> Identity {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { throw IOSVaultFailure.unavailable }
    return Identity(device: info.st_dev, inode: info.st_ino)
  }
  func apply(_ url: URL) throws {
    try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
    protected.insert(try identity(url))
  }
  func verify(_ url: URL) throws {
    guard protected.contains(try identity(url)) else { throw IOSVaultFailure.corrupt }
    try onVerify?(url)
  }
  func remove(_ url: URL) throws { protected.remove(try identity(url)) }
}

private final class InventoryKeychain: IOSVaultKeychain {
  struct CopyTrace: Equatable {
    let identity: IOSVaultIdentity
    let status: OSStatus
    let returnsAttributes: Bool
    let hasReturnData: Bool
    let hasReturnReference: Bool
    let hasReturnPersistentReference: Bool
    let hasAuthenticationUI: Bool
    let interactionNotAllowed: Bool
    let context: ObjectIdentifier
  }
  var status: OSStatus = errSecSuccess
  var result: CFTypeRef?
  var copies = 0
  var contexts: [LAContext] = []
  private(set) var copyTrace: [CopyTrace] = []
  var permitsAuthentication = false
  var onCopy: (() -> Void)?
  var onProtectedCopy: (() -> Void)?
  var protectedResult: CFTypeRef?
  func add(_ query: CFDictionary) -> OSStatus { XCTFail("Inventory cannot mutate Keychain"); return errSecParam }
  func delete(_ query: CFDictionary) -> OSStatus { XCTFail("Inventory cannot remove custody"); return errSecParam }
  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    copies += 1
    let query = query as! [String: Any]
    let returnsData = query[kSecReturnData as String] as? Bool == true
    XCTAssertEqual(query[kSecReturnAttributes as String] as? Bool, true)
    for key in [kSecReturnRef, kSecReturnPersistentRef, kSecUseAuthenticationUI] {
      XCTAssertNil(query[key as String])
    }
    XCTAssertEqual(query[kSecMatchLimit as String] as? String, kSecMatchLimitOne as String)
    XCTAssertEqual(query[kSecAttrSynchronizable as String] as? Bool, false)
    let context = query[kSecUseAuthenticationContext as String] as! LAContext
    XCTAssertEqual(context.interactionNotAllowed, !returnsData)
    let invalidatedAuthentication = returnsData && permitsAuthentication && context.localizedReason.isEmpty
    XCTAssertEqual(context.touchIDAuthenticationAllowableReuseDuration, 0)
    contexts.append(context)
    let selected = NetworkVaultKeychain.key(.bound)
    let requested = "\(query[kSecAttrService as String] as! String)|\(query[kSecAttrAccount as String] as! String)"
    let represented: String? = (result as? [String: Any]).flatMap {
      guard let service = $0[kSecAttrService as String] as? String,
            let account = $0[kSecAttrAccount as String] as? String else { return nil }
      return "\(service)|\(account)"
    }
    let known = Set(IOSVaultIdentity.known.map(NetworkVaultKeychain.key))
    let item = represented.flatMap { known.contains($0) ? $0 : nil } ?? selected
    guard let identity = IOSVaultIdentity.known.first(where: { NetworkVaultKeychain.key($0) == requested }) else {
      XCTFail("Inventory requested an unknown identity")
      return (errSecParam, nil)
    }
    let operationStatus: OSStatus = permitsAuthentication && !returnsData ? errSecSuccess : status
    let returnedStatus: OSStatus = requested != item
      ? errSecItemNotFound
      : (invalidatedAuthentication ? errSecUserCanceled : operationStatus)
    copyTrace.append(CopyTrace(
      identity: identity,
      status: returnedStatus,
      returnsAttributes: query[kSecReturnAttributes as String] as? Bool == true,
      hasReturnData: query[kSecReturnData as String] != nil,
      hasReturnReference: query[kSecReturnRef as String] != nil,
      hasReturnPersistentReference: query[kSecReturnPersistentRef as String] != nil,
      hasAuthenticationUI: query[kSecUseAuthenticationUI as String] != nil,
      interactionNotAllowed: context.interactionNotAllowed,
      context: ObjectIdentifier(context)))
    guard requested == item else { return (returnedStatus, nil) }
    if invalidatedAuthentication { return (returnedStatus, nil) }
    if returnsData && permitsAuthentication { XCTAssertFalse(context.localizedReason.isEmpty) }
    if returnsData {
      let hook = onProtectedCopy
      onProtectedCopy = nil
      hook?()
    }
    let hook = onCopy
    onCopy = nil
    hook?()
    guard returnedStatus == errSecSuccess else { return (returnedStatus, nil) }
    return (returnedStatus, returnsData ? (protectedResult ?? result) : result)
  }
}

private func protectedInventoryAttributes() -> CFDictionary {
  let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .devicePasscode, nil)!
  return [
    kSecAttrService as String: IOSVaultIdentity.bound.service,
    kSecAttrAccount as String: IOSVaultIdentity.bound.account,
    kSecAttrSynchronizable as String: false,
    kSecAttrAccessible as String: kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
    kSecAttrAccessControl as String: access,
    kSecAttrGeneric as String: IOSVaultQueries.policyMarker,
  ] as CFDictionary
}

private func protectedInventoryResult() -> CFDictionary {
  let words = Data(repeating: 0, count: 47) + Data([102])
  let draft = words.withUnsafeBytes { vault_custody_restore($0.baseAddress, $0.count) }
  XCTAssertEqual(draft.status, 0)
  let confirmed = vault_custody_complete_restore(draft.lease)
  defer { vault_mobile_free(confirmed.response) }
  XCTAssertEqual(confirmed.status, 0)
  XCTAssertEqual(confirmed.response.len, IOSVaultQueries.payloadBytes)
  var attributes = protectedInventoryAttributes() as! [String: Any]
  if let data = confirmed.response.data {
    attributes[kSecValueData as String] = Data(bytes: data, count: confirmed.response.len)
  }
  return attributes as CFDictionary
}

private final class RemovalKeychain: IOSVaultKeychain {
  var present = true
  var deleteStatus: OSStatus = errSecSuccess
  var deleteNoop = false
  var initialObservationStatus: OSStatus?
  var observationStatuses: [OSStatus] = []
  var observationResult: CFTypeRef?
  var events: [String] = []
  private(set) var metadataQueries: [IOSVaultIdentity] = []
  var contexts: [LAContext] = []
  var onDelete: (() throws -> Void)?
  let neighbor = Data("public-neighbor-fixture".utf8)
  private let presentIdentity = IOSVaultIdentity.bound
  private var deletionAttempted = false

  func add(_ query: CFDictionary) -> OSStatus { XCTFail("Removal cannot create custody"); return errSecParam }
  private func check(_ query: CFDictionary, observing: Bool) -> IOSVaultIdentity {
    let values = query as! [String: Any]
    let identity = IOSVaultIdentity.known.first {
      values[kSecAttrService as String] as? String == $0.service &&
        values[kSecAttrAccount as String] as? String == $0.account
    }!
    var keys = Set(IOSVaultQueries.identity(identity).keys).union([kSecUseAuthenticationContext as String])
    if observing { keys.formUnion([kSecMatchLimit as String, kSecReturnAttributes as String]) }
    XCTAssertEqual(Set(values.keys), keys)
    for (key, value) in IOSVaultQueries.identity(identity) { XCTAssertEqual(values[key] as? NSObject, value as? NSObject) }
    for key in [kSecReturnData, kSecReturnRef, kSecReturnPersistentRef, kSecValueData, kSecUseAuthenticationUI] {
      XCTAssertNil(values[key as String])
    }
    let context = values[kSecUseAuthenticationContext as String] as! LAContext
    XCTAssertTrue(context.interactionNotAllowed)
    XCTAssertEqual(context.touchIDAuthenticationAllowableReuseDuration, 0)
    XCTAssertFalse(contexts.contains { $0 === context })
    contexts.append(context)
    return identity
  }
  func delete(_ query: CFDictionary) -> OSStatus {
    let identity = check(query, observing: false)
    guard identity == presentIdentity, present else { return errSecItemNotFound }
    deletionAttempted = true
    events.append("key-delete")
    if deleteStatus == errSecSuccess && !deleteNoop { present = false }
    do { try onDelete?() } catch { XCTFail("Removal fixture failed: \(error)") }
    return deleteStatus
  }
  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    let identity = check(query, observing: true)
    metadataQueries.append(identity)
    guard identity == presentIdentity else { return (errSecItemNotFound, nil) }
    guard deletionAttempted else {
      if let initialObservationStatus { return (initialObservationStatus, nil) }
      return present ? (errSecSuccess, [:] as CFDictionary) : (errSecItemNotFound, nil)
    }
    events.append("key-absence")
    if !observationStatuses.isEmpty { return (observationStatuses.removeFirst(), observationResult) }
    return present ? (errSecSuccess, [:] as CFDictionary) : (errSecItemNotFound, nil)
  }
}

/// Isolates scripted terminal close failures from Rust's process-sticky fault.
/// Ordinary integration cases below still invoke the real shared Rust owner.
private final class ScriptedCloseTransitions {
  private let lock = NSLock()
  private let closeStatus: UInt32
  private var pending = false
  private var faulted = false
  init(status: UInt32) { closeStatus = status }
  func call(_ command: UInt32, _ nowMs: UInt64, _ ticket: UInt64) -> VaultSessionTransitionResult {
    lock.lock(); defer { lock.unlock() }
    var status: UInt32 = 0, resultTicket: UInt64 = 0
    switch command {
    case 6: pending = true; resultTicket = 71
    case 7:
      status = ticket == 71 ? closeStatus : 15
      pending = status == 4
      resultTicket = ticket
    case 8: break
    case 11: pending = false; faulted = true; status = 9
    default: status = 1
    }
    return VaultSessionTransitionResult(status: status,
      flags: (pending ? 8 : 0) | (faulted ? 32 : 0), ticket: resultTicket,
      revision: 1, generation: 1, wallet_epoch: 1, changed: 1, reserved: 0)
  }
}

private final class FaultVaultSessions: IOSVaultNativeSessions {
  var abortStatus: UInt32?
  var resetSucceeds = true
  var resets = 0
  var cancelStatus: UInt32?
  var cancellations = 0
  var cancellationResults: [UInt32] = []
  var roundReviews = 0
  var roundRollbackOverride: ((VaultNativeToken) -> UInt32)?
  func rollbackRound(_ lease: VaultNativeToken) -> UInt32 {
    roundRollbackOverride?(lease) ?? vault_round_rollback(lease)
  }
  var roundApprovalOverride: ((VaultNativeToken, UnsafeBufferPointer<UInt8>) -> VaultRoundLeaseResult)?
  func approveRound(_ review: VaultNativeToken, _ binding: UnsafeBufferPointer<UInt8>) -> VaultRoundLeaseResult {
    roundApprovalOverride?(review, binding) ?? vault_round_approve(review, binding.baseAddress, binding.count)
  }
  var roundReviewOverride: ((VaultNativeToken) -> VaultRoundReviewResult)?
  var preparedRoundReviews = 0
  var preparedRoundReviewOverride: ((VaultNativeToken) -> VaultRoundReviewResult)?
  var phraseBeginOverride: (() -> VaultPhraseBeginResult)?
  var phraseWriteOverride: ((UnsafeMutableBufferPointer<UInt8>) -> UInt32)?
  var beforePhraseWrite: (() -> Void)?
  var afterPhraseWrite: (() -> Void)?
  var onCancel: (() -> Void)?
  var phraseBegins = 0
  var phraseWrites = 0
  var viewingPrepareStatus: UInt32?
  var viewingCommitStatus: UInt32?
  var viewingCommits = 0
  var viewingCancels = 0
  var pairingExports = 0
  var pairingExportBegins: [(UInt32, Data)] = []
  var pairingExportCancels = 0
  var pairingExportLeases: [Data] = []
  var pairingCancelledLeases: [Data] = []
  var pairingRenders = 0
  var renderedPairings: [Data] = []
  var beforePairingFinish: (() -> Void)?
  var afterPairingFinish: (() -> Void)?
  var beforePairingRender: (() -> Void)?
  var afterPairingRender: (() -> Void)?
  var pairingExportOverride: (() -> VaultNativeFinishResult)?
  var pairingExportBeginOverride: (() -> VaultNativeLeaseResult)?
  var pairingRenderOverride: (() -> VaultNativeDisplayResult)?
  var passphraseBegins = 0
  var passphraseSubmits = 0
  var passphraseSubmitOverride: (() -> UInt32)?
  var observePublicPassphraseSubmit: ((UnsafeBufferPointer<UInt8>, UnsafeBufferPointer<UInt8>) -> Void)?
  var passphrasePrepares = 0
  var passphrasePrepareStatus: UInt32?
  var passphraseCommits = 0
  var passphraseCancels = 0
  var passphraseCancelOverride: ((VaultNativeToken) -> UInt32)?
  var passphraseCloseBegins = 0
  var passphraseCloseSteps = 0
  var passphraseCloseStepOverride: ((UInt64, UInt64) -> VaultSessionTransitionResult)?
  var sessionTransitionOverride: IOSSessionTransitions.Report?
  var passphraseStatusOverride: (() -> VaultPassphraseContextStateResult)?
  var viewingInvalidations = 0
  var pqAccountQrCalls = 0
  var pqAccountQrValidRecords = 0
  var pqAccountQrOverride: (() -> VaultNativeFinishResult)?
  func pqAccountQr(_ protected: UnsafeBufferPointer<UInt8>) -> VaultNativeFinishResult {
    pqAccountQrCalls += 1
    // Only the exact canonical record of the selected vault reaches Rust.
    if protected.count == IOSVaultQueries.payloadBytes,
       vault_custody_validate(protected.baseAddress, protected.count) == 0 {
      pqAccountQrValidRecords += 1
    }
    return pqAccountQrOverride?()
      ?? vault_custody_pq_account_qr(protected.baseAddress, protected.count)
  }
  func viewingInvalidate() -> UInt32 {
    viewingInvalidations += 1
    return vault_viewing_invalidate()
  }
  func beginAccountExport(_ kind: IOSAccountExportKind, _ intent: UnsafeBufferPointer<UInt8>) -> VaultNativeLeaseResult {
    pairingExportBegins.append((kind.rawValue, Data(buffer: intent)))
    var result = pairingExportBeginOverride?()
      ?? vault_custody_export_begin(kind.rawValue, intent.baseAddress, intent.count)

    if result.status == 0 {
      pairingExportLeases.append(withUnsafeBytes(of: result.lease) { Data($0) })
    }
    return result
  }
  func finishAccountExport(_ lease: VaultNativeToken) -> VaultNativeFinishResult {
    pairingExports += 1
    beforePairingFinish?()
    let result = pairingExportOverride?()
      ?? vault_custody_export_finish(lease)
    afterPairingFinish?()
    return result
  }
  func cancelAccountExport(_ lease: VaultNativeToken) -> UInt32 {
    pairingExportCancels += 1
    pairingCancelledLeases.append(withUnsafeBytes(of: lease) { Data($0) })
    return vault_custody_export_cancel(lease)
  }
  func renderAccount(_ pairing: UnsafeBufferPointer<UInt8>) -> VaultNativeDisplayResult {
    pairingRenders += 1
    renderedPairings.append(Data(buffer: pairing))
    beforePairingRender?()
    let result = pairingRenderOverride?()
      ?? vault_custody_render_account(pairing.baseAddress, pairing.count)
    afterPairingRender?()
    return result
  }
  func beginPassphraseContext() -> VaultPassphraseContextBeginResult {
    passphraseBegins += 1
    return vault_passphrase_context_begin()
  }
  func submitPassphraseContext(
    _ context: VaultNativeToken, _ first: UnsafeBufferPointer<UInt8>,
    _ confirmation: UnsafeBufferPointer<UInt8>
  ) -> UInt32 {
    passphraseSubmits += 1
    observePublicPassphraseSubmit?(first, confirmation)
    if let passphraseSubmitOverride { return passphraseSubmitOverride() }
    return vault_passphrase_context_submit(
      context, first.baseAddress, first.count, confirmation.baseAddress, confirmation.count)
  }
  func preparePassphraseContext(
    _ context: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>
  ) -> UInt32 {
    passphrasePrepares += 1
    if let passphrasePrepareStatus { return passphrasePrepareStatus }
    return vault_custody_passphrase_context_prepare(context, protected.baseAddress, protected.count)
  }
  func commitPassphraseContext(_ context: VaultNativeToken) -> UInt32 {
    passphraseCommits += 1
    return vault_passphrase_context_commit(context)
  }
  func cancelPassphraseContext(_ context: VaultNativeToken) -> UInt32 {
    passphraseCancels += 1
    return passphraseCancelOverride?(context) ?? vault_passphrase_context_cancel(context)
  }
  func sessionTransition(_ command: UInt32, nowMs: UInt64, ticket: UInt64) -> VaultSessionTransitionResult {
    if command == 6 { passphraseCloseBegins += 1 }
    if command == 7 { passphraseCloseSteps += 1 }
    if let sessionTransitionOverride { return sessionTransitionOverride(command, nowMs, ticket) }
    if command == 7, let passphraseCloseStepOverride { return passphraseCloseStepOverride(ticket, nowMs) }
    return vault_session_transition(command, nowMs, ticket)
  }
  func passphraseContextStatus() -> VaultPassphraseContextStateResult {
    passphraseStatusOverride?() ?? vault_passphrase_context_status()
  }
  func beginPhrase() -> VaultPhraseBeginResult { phraseBegins += 1; return phraseBeginOverride?() ?? vault_phrase_reveal_begin() }
  func reviewRound(_ review: VaultNativeToken) -> VaultRoundReviewResult {
    roundReviews += 1
    return roundReviewOverride?(review) ?? vault_custody_round_review(review)
  }
  func preparedReviewRound(_ candidate: VaultNativeToken) -> VaultRoundReviewResult {
    preparedRoundReviews += 1
    return preparedRoundReviewOverride?(candidate) ?? vault_round_prepared_review(candidate)
  }
  func viewingInstallPrepare(_ install: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> UInt32 {
    viewingPrepareStatus ?? vault_custody_viewing_install_prepare(install, protected.baseAddress, protected.count)
  }
  func viewingInstallCommit(_ install: VaultNativeToken) -> UInt32 {
    viewingCommits += 1
    return viewingCommitStatus ?? vault_viewing_install_commit(install)
  }
  func viewingInstallCancel(_ install: VaultNativeToken) -> UInt32 {
    viewingCancels += 1
    return vault_viewing_install_cancel(install)
  }
  func revealPhrase(_ handle: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>, _ output: UnsafeMutableBufferPointer<UInt8>) -> UInt32 {
    phraseWrites += 1
    beforePhraseWrite?()
    let status = phraseWriteOverride?(output) ?? vault_custody_reveal_phrase(handle, protected.baseAddress, protected.count, output.baseAddress, output.count)
    afterPhraseWrite?()
    return status
  }
  func abortDraft(_ token: VaultNativeToken) -> UInt32 { abortStatus ?? vault_custody_abort(token) }
  func cancelHandle(_ handle: VaultNativeToken) -> UInt32 {
    cancellations += 1
    onCancel?()
    let result = cancelStatus ?? vault_native_cancel_handle(handle)
    cancellationResults.append(result)
    return result
  }
  func reset() -> Bool { resets += 1; return resetSucceeds && IOSNativeOwner.reset() }
}

private final class VaultTestClock {
  private let lock = NSLock()
  private var value: TimeInterval = 100
  func now() -> TimeInterval { lock.lock(); defer { lock.unlock() }; return value }
  func set(_ value: TimeInterval) { lock.lock(); self.value = value; lock.unlock() }
}

/// Drives the current operation codec without a Flutter engine or private data.
final class NativeBridgeTestMessenger: NSObject, FlutterBinaryMessenger {
  private static let bridges = NSHashTable<NativeBridge>.weakObjects()
  static var backgroundLockObservers: [NativeBridge] {
    var observers = bridges.allObjects
    let shared = NativeBridge.shared
    if !observers.contains(where: { $0 === shared }) { observers.append(shared) }
    return observers
  }
  static var backgroundWorkersDrained: Bool {
    backgroundLockObservers.allSatisfy { $0.testBackgroundLockWorkersDrained }
  }
  private static let roots = NSMapTable<UIViewController, NativeBridgeTestMessenger>(
    keyOptions: .weakMemory, valueOptions: .weakMemory)
  private(set) weak var bridge: NativeBridge?
  private(set) var credentialChallenge: [String: Any]?
  private var localMethod = "pin"
  private var pending: [String: (method: String, parentID: String?, completion: (Any?) -> Void)] = [:]
  private var handlers: [String: FlutterBinaryMessageHandler] = [:]
  private var connections: [Int64: String] = [:]
  private var nextConnection: Int64 = 1
  var outbound: ((FlutterMethodCall) -> Void)?
  var startReply: ((Any?) -> Void)?
  var outboundReply: ((FlutterMethodCall, @escaping (Any?) -> Void) -> Void)?
  var automaticPrivacyReady = true
  private(set) var privacyTuple: [String: Any]?
  private(set) var sessionState: [String: Any]?
  var hasCredentialHandler: Bool { handlers[IOSCredentialChannel.name] != nil }

  func configure(_ bridge: NativeBridge, presenter: UIViewController?) {
    self.bridge = bridge
    Self.bridges.add(bridge)
    if let presenter { Self.roots.setObject(self, forKey: presenter) }
    bridge.configure(messenger: self, presenter: { [weak presenter] in presenter })
    secretCall("privacyAttach", arguments: ["version": 1])
  }
  static func forPresenter(_ presenter: UIViewController) -> NativeBridgeTestMessenger? { roots.object(forKey: presenter) }
  static func forPrompt(_ prompt: IOSCredentialPrompt) -> NativeBridgeTestMessenger? {
    let values = roots.objectEnumerator()
    while let peer = values?.nextObject() as? NativeBridgeTestMessenger {
      if peer.bridge?.testCredentialPrompt === prompt { return peer }
    }
    return nil
  }
  static func resumeReadiness(for bridge: NativeBridge, waitForRelease: Bool = true) {
    let values = roots.objectEnumerator()
    while let peer = values?.nextObject() as? NativeBridgeTestMessenger {
      if peer.bridge === bridge, peer.automaticPrivacyReady, let tuple = peer.privacyTuple {
        if waitForRelease { _ = peer.privacyReady(tuple) }
        else { peer.secretCall("privacyReady", arguments: tuple) }
      }
    }
  }

  @discardableResult
  func secretCall(_ method: String, arguments: [String: Any]) -> CredentialProtocolTestClient.Submission {
    let codec = FlutterStandardMethodCodec.sharedInstance()
    var immediate: [String: Any]?
    handlers[IOSCredentialChannel.name]?(codec.encode(FlutterMethodCall(methodName: method, arguments: arguments))) { [weak self] reply in
      guard let reply else { return }
      let value = codec.decodeEnvelope(reply)
      immediate = value as? [String: Any]
      self?.receiveStep(value)
    }
    guard let code = immediate?["code"] as? String else { return .accepted }
    switch code {
    case "invalidRequest": return .invalidRequest
    case "staleOperation": return .staleRoute
    case "busy": return .busy
    case "inactive": return .inactive
    case "expired": return .expired
    default: return .unavailable
    }
  }
  func privacyReady(_ tuple: [String: Any]) -> [String: Any]? {
    let codec = FlutterStandardMethodCodec.sharedInstance()
    var value: [String: Any]?
    let replied = XCTestExpectation(description: "privacyReady joins actual native cover removal")
    handlers[IOSCredentialChannel.name]?(codec.encode(
      FlutterMethodCall(methodName: "privacyReady", arguments: tuple))) { reply in
      value = reply.flatMap { codec.decodeEnvelope($0) as? [String: Any] }
      replied.fulfill()
    }
    // Release now replies after the UIKit fade actually detaches its cover.
    // Keep the main run loop moving rather than assuming a synchronous reply.
    XCTAssertEqual(XCTWaiter.wait(for: [replied], timeout: 3), .completed)
    return value
  }
  func wordCall(_ method: String, arguments: [String: Any], reply: @escaping (Any?) -> Void) {
    let codec = FlutterStandardMethodCodec.sharedInstance()
    handlers[IOSCredentialChannel.name]?(codec.encode(FlutterMethodCall(methodName: method, arguments: arguments))) {
      reply($0.flatMap { codec.decodeEnvelope($0) })
    }
  }
  @discardableResult
  func submitCredential(_ bytes: [UInt8], confirmation: [UInt8]? = nil) -> CredentialProtocolTestClient.Submission {
    guard let challenge = credentialChallenge, let token = challenge["token"],
          let operation = challenge["operation"] else { return .busy }
    credentialChallenge = nil
    return secretCall(["set", "confirm"].contains(challenge["purpose"] as? String ?? "") ? "commit" : "verify",
      arguments: ["version": 1, "operation": operation, "token": token, "method": localMethod,
        "primary": FlutterStandardTypedData(bytes: Data(bytes)),
        "confirmation": confirmation.map { FlutterStandardTypedData(bytes: Data($0)) } ?? NSNull()])
  }
  @discardableResult
  func credentialAction(_ action: CredentialProtocolTestClient.Action) -> CredentialProtocolTestClient.Submission {
    guard let challenge = credentialChallenge, let operation = challenge["operation"] else { return .busy }
    if action == .switchToPin || action == .switchToPassword {
      guard challenge["purpose"] as? String == "unlock" else { return .denied }
      localMethod = action == .switchToPin ? "pin" : "password"
      return .accepted
    }
    return secretCall("revoke", arguments: ["version": 1, "operation": operation])
  }

  private func receiveStep(_ value: Any?) {
    guard let step = value as? [String: Any], let operation = step["operation"] as? String,
          let current = pending[operation] else { return }
    switch step["next"] as? String {
    case "needCredential":
      credentialChallenge = step
      localMethod = step["method"] as? String ?? "pin"
    case "done":
      pending[operation] = nil
      credentialChallenge = nil
      let result = step["result"] as? [String: Any]
      if let payload = result?["value"], !(payload is NSNull) { current.completion(payload) }
      else if ["revealAccount", "revealReceiveAddress", "revealQuantumSafeAddress",
                "revealQuantumSafeAccount"].contains(current.method),
              result?["outcome"] as? String == "completed", let parentID = current.parentID {
        call("readAccountReveal", arguments: ["version": 1, "id": parentID], completion: current.completion)
      } else {
        var payload: [String: Any] = ["version": current.method == "vaultInspect" ? 2 : 1,
          "status": result?["outcome"] as? String == "cancelled" ? "cancelled" : "closed"]
        if let id = current.parentID { payload["id"] = id }
        current.completion(payload)
      }
    case "failed":
      pending[operation] = nil
      credentialChallenge = nil
      let codes = ["invalidRequest": "invalid_argument", "staleOperation": "vault_cancelled",
        "cleanupUncertain": "vault_storage", "busy": "vault_busy", "inactive": "vault_inactive",
        "expired": "vault_expired", "unavailable": "vault_unavailable", "denied": "vault_unavailable"]
      current.completion(FlutterError(code: codes[step["code"] as? String ?? ""] ?? "vault_unavailable",
        message: nil, details: nil))
    default: break
    }
  }

  func send(onChannel channel: String, message: Data?) { send(onChannel: channel, message: message, binaryReply: nil) }
  func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply?) {
    let codec = FlutterStandardMethodCodec.sharedInstance()
    guard let message else { callback?(codec.encodeSuccessEnvelope(nil)); return }
    let call = codec.decodeMethodCall(message)
    outbound?(call)
    if channel == IOSCredentialChannel.name {
      if call.method == "sessionState", let fields = call.arguments as? [String: Any] {
        sessionState = fields
      } else if call.method == "privacyCover", let tuple = call.arguments as? [String: Any] {
        privacyTuple = tuple
        if automaticPrivacyReady {
          DispatchQueue.main.async { [weak self] in
            guard let self, self.automaticPrivacyReady else { return }
            self.secretCall("privacyReady", arguments: tuple)
          }
        }
      } else if call.method == "operationRevoked",
                let fields = call.arguments as? [String: Any],
                let operation = fields["operation"] as? String, pending[operation] != nil {
        credentialChallenge = nil
        // Revocation is an event; the peer still joins actual native settlement.
        secretCall("revoke", arguments: ["version": 1, "operation": operation])
      }
      callback?(codec.encodeSuccessEnvelope(nil))
    } else if let outboundReply {
      outboundReply(call) { callback?(codec.encodeSuccessEnvelope($0)) }
    } else { callback?(codec.encodeSuccessEnvelope(nil)) }
  }
  func setMessageHandlerOnChannel(_ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler?) -> Int64 {
    handlers[channel] = handler
    let connection = nextConnection; nextConnection += 1
    connections[connection] = channel
    return connection
  }
  func cleanUpConnection(_ connection: Int64) {
    if let channel = connections.removeValue(forKey: connection) { handlers[channel] = nil }
  }

  func call(_ method: String, arguments: Any?, completion: @escaping (Any?) -> Void) {
    let contextMethods: Set<String> = ["revealAccount", "revealReceiveAddress", "revealQuantumSafeAddress", "revealQuantumSafeAccount", "readAccountReveal", "startUnifiedScan", "adoptUnifiedScan", "readSelectedScanState", "consumeSelectedScanState", "startSigningScan", "acknowledgeSigningScanHidden", "finishSharedSpend", "sharedSpendResponseFrame", "redisplaySharedSpendResponse", "startVaultAddressScan", "verifyVaultAddress"]
    var arguments = arguments
    if contextMethods.contains(method), var fields = arguments as? [String: Any],
       fields["contextKind"] == nil, let context = sessionState?["context"] as? [String: Any] {
      fields["contextKind"] = context["kind"]
      fields["contextGeneration"] = context["generation"]
      arguments = fields
    }
    let originalCompletion = completion
    let completion: (Any?) -> Void = { value in
      if var fields = value as? [String: Any] { fields.removeValue(forKey: "context"); originalCompletion(fields) }
      else { originalCompletion(value) }
    }
    let starts: Set<String> = ["vaultInspect", "configureVaultBiometrics", "configureVaultSigningSettings",
      "launchVaultPasscodeChange", "launchVaultRetirement", "launchPhraseView", "revealAccount",
      "revealReceiveAddress", "revealQuantumSafeAddress", "revealQuantumSafeAccount", "finishSharedSpend",
      "continueSetupFlow", "networkSwitch"]
    var operation: String?
    if starts.contains(method), arguments == nil || arguments is [String: Any] {
      var fields = arguments as? [String: Any] ?? ["version": 1]
      if fields["operation"] == nil {
        fields["operation"] = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() +
          UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
      }
      operation = fields["operation"] as? String
      if let operation { pending[operation] = (method, fields["id"] as? String, completion) }
      arguments = fields
    }
    let codec = FlutterStandardMethodCodec.sharedInstance()
    guard let handler = handlers[NativeBridge.channelName] else { XCTFail("Native channel was not configured"); return }
    handler(codec.encode(FlutterMethodCall(methodName: method, arguments: arguments))) { [weak self] reply in
      let value = reply.flatMap { codec.decodeEnvelope($0) }
      self?.startReply?(value)
      if let step = value as? [String: Any], step["next"] != nil { self?.receiveStep(step) }
      else {
        if let operation { self?.pending[operation] = nil }
        completion(value)
      }
    }
  }
}

/// Per-test stand-in for the Rust registry, whose latch is process-sticky.
final class IOSTestPrivateWork: IOSPrivateWork {
  private var last: UInt64 = 0
  private(set) var pending: Set<UInt64> = []
  var failEnd = false
  var refuseBegin = false
  var failPhase = false
  private(set) var faulted = false
  func begin() -> UInt64? {
    guard !faulted, !refuseBegin else { return nil }
    last += 1; pending.insert(last); return last
  }
  private(set) var phases: [UInt64: IOSPrivateWorkPhase] = [:]
  var retirements: [UInt64: IOSPrivateWorkRetirement] = [:]
  func phase(_ ticket: UInt64, _ phase: IOSPrivateWorkPhase) -> Bool {
    guard !failPhase, pending.contains(ticket), retirement(ticket) == .live else { return false }
    phases[ticket] = phase
    return true
  }
  func retirement(_ ticket: UInt64) -> IOSPrivateWorkRetirement {
    pending.contains(ticket) ? retirements[ticket] ?? .live : .unknown
  }
  func end(_ ticket: UInt64) { if pending.remove(ticket) == nil || failEnd { faulted = true } }
  func fault() { faulted = true }
}

func testSetupPrivateWork() -> IOSPrivateWorkRegistration {
  IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }.begin(VAULT_WORK_SETUP, retire: { _ in })!
}

final class VaultTests: XCTestCase {
  func testApprovalExpiringBeforeProtectedAdmissionDoesNotFaultCustody() {
    checkApprovalActionBoundary(actionRemainingMs: 1, expected: .expired, faulted: false)
  }

  func testMalformedSuccessfulApprovalStillFaultsBeforeProtectedRead() {
    checkApprovalActionBoundary(actionRemainingMs: 0, expected: .storage, faulted: true)
  }

  private func checkApprovalActionBoundary(actionRemainingMs: UInt32, expected: IOSVaultFailure, faulted: Bool) {
    onMain {
      let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
      var approvalReturned = false, clockReads = 0, rollbacks = 0
      sessions.roundRollbackOverride = { lease in
        XCTAssertTrue(withUnsafeBytes(of: lease) { $0.allSatisfy { $0 == 0x34 } })
        rollbacks += 1
        return 0
      }
      let coordinator = IOSVaultCoordinator(testKeychain: keychain,
        testExpectations: SyntheticVaultExpectations(), now: {
          guard approvalReturned else { return 100 }
          clockReads += 1
          return clockReads == 1 ? 100 : 101
        }, sessions: sessions)
      sessions.roundApprovalOverride = { _, binding in
        XCTAssertEqual(binding.count, 32)
        var result = VaultRoundLeaseResult()
        result.status = 0
        result.action_remaining_ms = actionRemainingMs
        withUnsafeMutableBytes(of: &result.lease) { $0.initializeMemory(as: UInt8.self, repeating: 0x34) }
        approvalReturned = true
        return result
      }
      coordinator.didBecomeActive()
      var review = VaultNativeToken()
      withUnsafeMutableBytes(of: &review) { $0.initializeMemory(as: UInt8.self, repeating: 0x23) }
      var failure: IOSVaultFailure?
      var admissions = 0
      coordinator.finishSigningRound(review: review, binding: [UInt8](repeating: 7, count: 32),
        pinDisplayDetail: nil, admitted: { admissions += 1 },
        diagnostics: IOSPhraseDiagnosticTrace(signing: true)) {
          if case .failure(let value) = $0 { failure = value }
          else if case .approvalLeaseExpired = $0 { failure = .expired }
          else { XCTFail("An expired or malformed approval cannot sign") }
        }
      XCTAssertEqual(failure, expected)
      XCTAssertEqual(rollbacks, actionRemainingMs == 0 ? 0 : 1)
      XCTAssertEqual(admissions, 0)
      XCTAssertEqual(coordinator.hasCleanupFault, faulted)
      XCTAssertEqual(sessions.viewingInvalidations, faulted ? 1 : 0)
      XCTAssertTrue(keychain.readPolicies.isEmpty, "No protected Keychain read or prompt may start")
    }
  }
  static func syntheticSessionSnapshot() -> IOSSessionSnapshot {
    var revision: UInt64 = 0
    var faulted = false
    return IOSSessionSnapshot(read: { nativeFault in
      // Synthetic owners keep the same process-sticky fault contract, scoped to this fixture.
      faulted = faulted || nativeFault != 0
      revision += 1
      return VaultSessionSnapshotResult(status: 0, selection: 2, hidden: 0, fault: faulted ? 1 : 0,
        revision: revision, generation: faulted ? 0 : 9, kind: faulted ? 0 : 1, flags: 0)
    }, check: { _, bytes in
      let fields = (try? JSONSerialization.jsonObject(with: Data(bytes))) as? [String: Any]
      guard let kind = fields?["contextKind"] as? String,
            let generation = fields?["contextGeneration"] as? String else {
        return VaultWalletContextCheckResult(status: 0, required: 0, kind: 0, reserved: 0, generation: 0)
      }
      return VaultWalletContextCheckResult(status: faulted ? 9 : kind == "base" && generation == "9" ? 0 : 15,
        required: 1, kind: !faulted && kind == "base" && generation == "9" ? 1 : 0,
        reserved: 0, generation: !faulted && kind == "base" && generation == "9" ? 9 : 0)
    })
  }

  static func signingBridgeFixture(_ rounds: IOSSigningRoundCoordinator, ownerID: String,
                                   storageGate: IOSVaultStorageGate = IOSVaultStorageGate()) -> NativeBridge {
    let admission = IOSRustAdmission()
    let sessions = FaultVaultSessions()
    sessions.passphraseStatusOverride = { VaultPassphraseContextStateResult(status: 0, kind: 1, generation: 9) }
    let vault = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, storageGate: storageGate, sessions: sessions)
    return NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: vault, admission: admission,
      testPresentationSafe: { true }, testSigningRounds: rounds,
      testSessionSnapshot: syntheticSessionSnapshot())
  }

  /// Runs the real approval/deadline mapping while keeping custody synthetic.
  static func signingApprovalFixture(status: UInt32) -> (IOSVaultCoordinator, () -> Void) {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
    var returned = false, clockReads = 0, rollbacks = 0
    sessions.roundRollbackOverride = { lease in
      XCTAssertTrue(withUnsafeBytes(of: lease) { $0.allSatisfy { $0 == 0x34 } })
      rollbacks += 1
      return 0
    }
    let vault = IOSVaultCoordinator(testKeychain: keychain,
      testExpectations: SyntheticVaultExpectations(), now: {
        guard returned else { return 100 }
        clockReads += 1
        return clockReads == 1 ? 100 : 101
      }, sessions: sessions)
    sessions.roundApprovalOverride = { _, _ in
      var result = VaultRoundLeaseResult()
      result.status = status
      if status == 0 {
        result.action_remaining_ms = 1
        withUnsafeMutableBytes(of: &result.lease) { $0.initializeMemory(as: UInt8.self, repeating: 0x34) }
      }
      returned = true
      return result
    }
    vault.didBecomeActive()
    return (vault, {
      XCTAssertFalse(vault.hasCleanupFault)
      XCTAssertEqual(rollbacks, status == 0 ? 1 : 0)
      XCTAssertTrue(keychain.readPolicies.isEmpty, "Approval refusal/elapsed lease cannot read custody")
    })
  }

  func testSessionProjectionPrecedesMainChannelReply() {
    let admission = IOSRustAdmission()
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission), admission: admission,
      testSessionSnapshot: Self.syntheticSessionSnapshot())
    let peer = NativeBridgeTestMessenger()
    var trace: [String] = []
    onMain {
      peer.configure(bridge, presenter: nil)
      peer.outbound = { trace.append($0.method) }
      peer.call("vaultInventory", arguments: nil) { _ in trace.append("reply") }
    }
    XCTAssertEqual(Array(trace.suffix(2)), ["sessionState", "reply"])
  }

  func testFailedSessionPublicationUsesBoundedExistingCleanupPath() {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission)
    var reads = 0
    let snapshot = IOSSessionSnapshot(read: { _ in
      reads += 1
      return VaultSessionSnapshotResult(status: 9, selection: 1, hidden: 0, fault: 1,
        revision: 0, generation: 0, kind: 0, flags: 1)
    })
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testSessionSnapshot: snapshot)
    let peer = NativeBridgeTestMessenger()
    let finished = expectation(description: "failed-delivery lock drained")
    bridge.testMultiWalletBackgroundLock = {}
    bridge.testMultiWalletBackgroundLockDidFinish = { finished.fulfill() }
    onMain {
      peer.configure(bridge, presenter: nil)
      XCTAssertTrue(bridge.testRecoveryAdmissionHasFault)
      XCTAssertNil(peer.sessionState, "No synthetic successful projection on ABI failure")
      XCTAssertTrue(bridge.requiresPrivacyCover)
      XCTAssertEqual(reads, 1, "Cleanup publication reentry is bounded")
    }
    wait(for: [finished], timeout: 3)
  }

  func testNativeCleanupFaultIsFoldedBeforeTheSuccessfulCompletionCheck() throws {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission)
    let root = try coordinator.storageGate.reserveOwner()
    defer { root.close() }
    var folded = false
    var checkedFault: Bool?
    var revision: UInt64 = 0
    let snapshot = IOSSessionSnapshot(read: { nativeFault in
      folded = folded || nativeFault != 0
      revision += 1
      return VaultSessionSnapshotResult(status: 0, selection: 1, hidden: 0,
        fault: folded ? 1 : 0, revision: revision, generation: 0, kind: 0, flags: 0)
    }, check: { stage, _ in
      if stage == 1 { root.block() }
      else { checkedFault = folded }
      return VaultWalletContextCheckResult(status: stage == 2 && folded ? 9 : 0,
        required: 0, kind: 0, reserved: 0, generation: 0)
    })
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testSessionSnapshot: snapshot)
    let peer = NativeBridgeTestMessenger()
    let finished = expectation(description: "completion cleanup fault retired")
    bridge.testMultiWalletBackgroundLock = {}
    bridge.testMultiWalletBackgroundLockDidFinish = { finished.fulfill() }
    onMain { peer.configure(bridge, presenter: nil) }
    let result = bridgeCall(peer, "readScreenLockAdvice", ["version": 1]) as? FlutterError
    XCTAssertEqual(checkedFault, true)
    XCTAssertEqual(result?.code, "vault_storage")
    wait(for: [finished], timeout: 3)
  }

  func testMalformedContextAbiRetiresBeforeAdmissionOrSuccessfulReply() {
    for failedStage: UInt32 in [1, 2] {
      let admission = IOSRustAdmission()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
        testExpectations: SyntheticVaultExpectations(), admission: admission)
      var checks = 0
      let snapshot = IOSSessionSnapshot(read: { _ in
        VaultSessionSnapshotResult(status: 0, selection: 1, hidden: 0, fault: 0,
          revision: 1, generation: 0, kind: 0, flags: 0)
      }, check: { stage, _ in
        checks += 1
        return VaultWalletContextCheckResult(status: 0, required: stage == failedStage ? 2 : 0,
          kind: 0, reserved: 0, generation: 0)
      })
      let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
        testSessionSnapshot: snapshot)
      let peer = NativeBridgeTestMessenger()
      let finished = expectation(description: "context ABI failure Lock stage \(failedStage)")
      bridge.testMultiWalletBackgroundLock = {}
      bridge.testMultiWalletBackgroundLockDidFinish = { finished.fulfill() }
      onMain { peer.configure(bridge, presenter: nil) }
      let result = bridgeCall(peer, "readScreenLockAdvice", ["version": 1]) as? FlutterError
      XCTAssertEqual(result?.code, "vault_storage")
      XCTAssertEqual(checks, Int(failedStage), "The selected ABI stage was actually reached")
      let checksAfterFailure = checks
      XCTAssertEqual((bridgeCall(peer, "readScreenLockAdvice", ["version": 1]) as? FlutterError)?.code, "vault_storage")
      XCTAssertEqual(checks, checksAfterFailure, "A failed transport cannot admit another call")
      onMain {
        XCTAssertTrue(bridge.testRecoveryAdmissionHasFault)
        XCTAssertTrue(bridge.requiresPrivacyCover)
      }
      wait(for: [finished], timeout: 3)
    }
  }

  func testWalletDataContextMismatchRejectsBeforeCredentialOrPrivateOwnerAdmission() throws {
    let sessions = FaultVaultSessions()
    sessions.passphraseStatusOverride = { VaultPassphraseContextStateResult(status: 0, kind: 1, generation: 9) }
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, sessions: sessions)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission, testPresentationSafe: { true }, testSessionSnapshot: Self.syntheticSessionSnapshot())
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive() }
    let id = String(repeating: "ab", count: 32)
    let contexts: [[String: Any]] = [["kind": "passphrase", "generation": "9"], ["kind": "base", "generation": "8"]]
    for context in contexts {
      for method in ["revealAccount", "revealReceiveAddress", "startUnifiedScan", "startVaultAddressScan", "verifyVaultAddress", "finishSharedSpend", "sharedSpendResponseFrame"] {
        let result = bridgeCall(messenger, method, ["version": 1, "id": id, "contextKind": context["kind"]!, "contextGeneration": context["generation"]!]) as? FlutterError
        XCTAssertEqual(result?.code, "vault_cancelled", method)
        XCTAssertNil(messenger.credentialChallenge)
      }
    }
    let accepted = bridgeCall(messenger, "startUnifiedScan", ["version": 1, "id": id,
      "contextKind": "base", "contextGeneration": "9", "purpose": "invalid"]) as? FlutterError
    XCTAssertEqual(accepted?.code, "invalid_argument", "An exact context reaches the purpose decoder")
    onMain {
      XCTAssertEqual(coordinator.walletContext(), IOSWalletContext(kind: .base, generation: 9))
      XCTAssertFalse(coordinator.isBusy)
      XCTAssertFalse(coordinator.hasCleanupFault)
    }
    XCTAssertEqual((bridgeCall(messenger, "cancelAccountReveal", ["version": 1, "id": id]) as? [String: Any])?["status"] as? String, "absent")
  }

  func testWalletContextObservationIsExactAndDoesNotCarryAnAuthorization() throws {
    var raw = VaultSessionSnapshotResult(status: 0, selection: 2, hidden: 2, fault: 0,
      revision: 1, generation: UInt64.max, kind: 2, flags: 0)
    let fields = try XCTUnwrap(IOSSessionSnapshot.decode(raw))
    let context = try XCTUnwrap(fields["context"] as? [String: Any])
    XCTAssertEqual(context["generation"] as? String, "18446744073709551615")
    XCTAssertEqual(context["kind"] as? String, "passphrase")
    XCTAssertEqual(Set(context.keys), ["kind", "generation"])
    raw.kind = 0
    XCTAssertNil(IOSSessionSnapshot.decode(raw))
    raw.generation = 0
    XCTAssertEqual((IOSSessionSnapshot.decode(raw)?["context"] as? [String: Any])?["kind"] as? String, "unavailable")
  }

  func testNativeSigningOutcomesTransferOnlyTheirValidatedOwnerContext() throws {
    let id = String(repeating: "ab", count: 32), replacement = String(repeating: "cd", count: 32)
    // Rust validates and transfers owners. Swift forwards only raw scalar metadata.
    for outcome in ["reviewed", "replaced", "replay", "unknown"] {
      let payload: [String: Any] = ["version": 1, "id": id, "ownerId": replacement,
        "outcome": outcome, "phase": "reviewing", "response": Data([1, 2, 3])]
      let bytes = try XCTUnwrap(IOSSessionSnapshot.metadata(method: "acknowledgeSigningScanHidden",
        arguments: ["id": id, "contextKind": "passphrase", "contextGeneration": "2"], reply: payload))
      let fields = try XCTUnwrap(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
      let reply = try XCTUnwrap(fields["reply"] as? [String: Any])
      XCTAssertEqual(Set(reply.keys), ["version", "id", "ownerId", "outcome", "phase"])
      XCTAssertEqual(reply["outcome"] as? String, outcome)
      XCTAssertEqual(reply["ownerId"] as? String, replacement)
    }
  }

  func testSetupBiometricAvailabilityDoesNotReuseAuthorizationFailurePolicy() {
    func error(_ code: LAError.Code, domain: String = LAError.errorDomain) -> NSError {
      NSError(domain: domain, code: code.rawValue)
    }
    XCTAssertEqual(IOSVaultBiometrics.setupAvailability(
      type: .faceID, canEvaluate: true, error: nil), .available)
    XCTAssertEqual(IOSVaultBiometrics.setupAvailability(
      type: .faceID, canEvaluate: false, error: error(.biometryNotEnrolled)), .notEnrolled)
    XCTAssertEqual(IOSVaultBiometrics.setupAvailability(
      type: .touchID, canEvaluate: false, error: error(.biometryLockout)), .lockedOut)
    XCTAssertEqual(IOSVaultBiometrics.setupAvailability(
      type: .none, canEvaluate: false, error: error(.biometryNotAvailable)), .noHardware)
    // Unavailable on known hardware must keep an explanatory, disabled control.
    XCTAssertEqual(IOSVaultBiometrics.setupAvailability(
      type: .faceID, canEvaluate: false, error: error(.biometryNotAvailable)), .unavailable)
    for unknown in [nil, error(.invalidContext), error(.biometryNotAvailable, domain: "unexpected")] {
      XCTAssertEqual(IOSVaultBiometrics.setupAvailability(
        type: .none, canEvaluate: false, error: unknown), .unavailable)
    }
    XCTAssertEqual(IOSVaultBiometrics.policyAvailabilityDisposition(
      error(.biometryNotAvailable), current: true), .unavailable,
      "Unavailable biometrics must retain enrollment without blocking storage")
  }

  func testBiometricPolicyAvailabilityClassifiesOnlyKnownNonStorageFailures() {
    func error(_ code: LAError.Code, domain: String = LAError.errorDomain) -> NSError {
      NSError(domain: domain, code: code.rawValue)
    }

    for code: LAError.Code in [.biometryNotEnrolled, .passcodeNotSet] {
      XCTAssertEqual(IOSVaultBiometrics.policyAvailabilityDisposition(
        error(code), current: true), .retireEnrollment)
    }
    for code: LAError.Code in [.appCancel, .systemCancel, .userCancel, .authenticationFailed] {
      XCTAssertEqual(IOSVaultBiometrics.policyAvailabilityDisposition(
        error(code), current: true), .cancelled)
    }
    for code: LAError.Code in [.biometryNotAvailable, .biometryLockout, .notInteractive] {
      XCTAssertEqual(IOSVaultBiometrics.policyAvailabilityDisposition(
        error(code), current: true), .unavailable)
    }
    XCTAssertEqual(IOSVaultBiometrics.policyAvailabilityDisposition(
      error(.invalidContext), current: true), .storage)
    XCTAssertEqual(IOSVaultBiometrics.policyAvailabilityDisposition(
      error(.biometryNotEnrolled, domain: "unexpected"), current: true), .storage)
    XCTAssertEqual(IOSVaultBiometrics.policyAvailabilityDisposition(nil, current: true), .storage)
    XCTAssertEqual(IOSVaultBiometrics.policyAvailabilityDisposition(
      error(.invalidContext), current: false), .cancelled)

    for code: LAError.Code in [.appCancel, .systemCancel, .userCancel, .authenticationFailed] {
      XCTAssertEqual(IOSVaultBiometrics.enrollmentPolicyDisposition(
        error(code), current: true), .cancelled)
    }
    for code: LAError.Code in [
      .biometryNotEnrolled, .biometryNotAvailable, .passcodeNotSet,
      .biometryLockout, .notInteractive,
    ] {
      XCTAssertEqual(IOSVaultBiometrics.enrollmentPolicyDisposition(
        error(code), current: true), .unavailable)
    }
    XCTAssertEqual(IOSVaultBiometrics.enrollmentPolicyDisposition(
      error(.invalidContext), current: true), .storage)
    XCTAssertEqual(IOSVaultBiometrics.enrollmentPolicyDisposition(
      error(.biometryNotEnrolled, domain: "unexpected"), current: true), .storage)
    XCTAssertEqual(IOSVaultBiometrics.enrollmentPolicyDisposition(
      nil, current: true), .storage)
    XCTAssertEqual(IOSVaultBiometrics.enrollmentPolicyDisposition(
      error(.invalidContext), current: false), .cancelled)
  }

  func testMissingBiometricPolicyDomainStateBlocksTheExactStorageOwner() throws {
    let failure: IOSVaultFailure
    do {
      _ = try IOSVaultBiometrics.validatedPolicyDomainState(nil)
      XCTFail("Missing policy domain state was accepted")
      return
    } catch {
      failure = try XCTUnwrap(error as? IOSVaultFailure)
    }
    XCTAssertEqual(failure, .storage)
    XCTAssertThrowsError(try IOSVaultBiometrics.validatedPolicyDomainState(Data())) {
      XCTAssertEqual($0 as? IOSVaultFailure, .storage)
    }

    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    let use = try owner.acquireUse()
    XCTAssertNil(NativeBridge.settleWalletAttemptOwnership(
      .failure(failure), owner: owner, use: use, retainOwnershipWhen: nil))
    XCTAssertTrue(gate.hasCleanupFault)
    XCTAssertThrowsError(try gate.reserveOwner()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .storage)
    }
  }

  private func walletAdditionMetadata(origin: UInt8) throws -> Data {
    try IOSWalletAdditionMetadata(origin: origin, setupMonth: "2026-11").bytes
  }

  private func actualMultiWalletStore(
    installWallet: Bool = true,
    authenticateBiometricEnrollment: @escaping (
      IOSWalletCredentialIdentity, @escaping () -> Bool
    ) throws -> Bool = {
      try IOSVaultBiometrics.shared.authenticateIfEnabled($0, current: $1)
    },
    signingPolicyReader: @escaping (IOSWalletCredentialIdentity) throws -> IOSSigningAuthorizationPolicy = {
      try IOSVaultBiometrics.shared.signingPolicy($0)
    },
    now: @escaping () -> TimeInterval = IOSMonotonicClock.now
  )
    throws -> (IOSMultiWalletStore, SyntheticWalletRootKeychain, URL) {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("vault-tests-multi-wallet-\(UUID().uuidString)", isDirectory: true)
    let files = IOSWalletFiles(directory: directory, testProtectionVerification: { location in
      let attributes = try FileManager.default.attributesOfItem(atPath: location.path)
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: location.path, isDirectory: &isDirectory),
            (attributes[.posixPermissions] as? NSNumber)?.intValue ==
              (isDirectory.boolValue ? 0o700 : 0o600),
            try location.resourceValues(forKeys: [.isExcludedFromBackupKey])
              .isExcludedFromBackup == true else {
        throw IOSVaultFailure.corrupt
      }
    })
    files.testFullSync = { _ in 0 }
    let rootKeychain = SyntheticWalletRootKeychain()
    let store = IOSMultiWalletStore(
      files: files, roots: IOSWalletRootStore(keychain: rootKeychain), monotonicNow: now,
      authenticateBiometricEnrollment: authenticateBiometricEnrollment,
      signingPolicyReader: signingPolicyReader)
    try store.prepareEmptyStore()
    guard installWallet else { return (store, rootKeychain, directory) }

    let pin = IOSWalletPIN()
    [UInt8(1), 2, 3, 4, 5, 6].forEach { XCTAssertTrue(pin.append($0)) }

    var indices = Data(repeating: 0, count: 48)
    indices[47] = 102
    let draft = indices.withUnsafeBytes { vault_custody_restore($0.baseAddress, $0.count) }
    XCTAssertEqual(draft.status, 0)
    let added = try store.addDraft(
      pin: pin, draftToken: draft.lease, answers: .restoredDraft(),
      metadata: try walletAdditionMetadata(origin: 2), current: { true })
    XCTAssertEqual(added.outcome, .ok)

    return (store, rootKeychain, directory)
  }

  private func actualMultiWalletCoordinator(
    sessions: IOSVaultNativeSessions,
    admission: IOSRustAdmission = IOSRustAdmission(),
    now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
    capturePassphraseAttemptDelivery: ((@escaping () -> Void) -> Void)? = nil,
    testLegacyKeychain: SyntheticVaultKeychain = SyntheticVaultKeychain(),
    storageGate: IOSVaultStorageGate = IOSVaultStorageGate()
  ) throws -> (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL) {
    let (coordinator, rootKeychain, _, directory) = try actualMultiWalletCoordinatorWithStore(
      sessions: sessions, admission: admission, now: now,
      capturePassphraseAttemptDelivery: capturePassphraseAttemptDelivery,
      testLegacyKeychain: testLegacyKeychain, storageGate: storageGate)
    return (coordinator, rootKeychain, directory)
  }

  private func actualMultiWalletCoordinatorWithStore(
    sessions: IOSVaultNativeSessions,
    admission: IOSRustAdmission = IOSRustAdmission(),
    now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
    capturePassphraseAttemptDelivery: ((@escaping () -> Void) -> Void)? = nil,
    testLegacyKeychain: SyntheticVaultKeychain = SyntheticVaultKeychain(),
    storageGate: IOSVaultStorageGate = IOSVaultStorageGate()
  ) throws -> (IOSVaultCoordinator, SyntheticWalletRootKeychain, IOSMultiWalletStore, URL) {
    let (store, rootKeychain, directory) = try actualMultiWalletStore(now: now)

    let coordinator = IOSVaultCoordinator(
      testKeychain: testLegacyKeychain,
      testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: storageGate, now: now, sessions: sessions,
      capturePassphraseAttemptDelivery: capturePassphraseAttemptDelivery,
      testMultiWallet: store)
    installFixedSelectedReauthorization(on: coordinator, store: store)
    return (coordinator, rootKeychain, store, directory)
  }

  private func unlockFixedSelectedWallet(_ store: IOSMultiWalletStore) throws {
    let pin = IOSWalletPIN()
    defer { pin.erase() }
    [UInt8(1), 2, 3, 4, 5, 6].forEach { _ = pin.append($0) }
    XCTAssertEqual(try store.perform(kind: .unlock, pin: pin, current: { true }).outcome, .ok)
  }

  private func installFixedSelectedReauthorization(
    on coordinator: IOSVaultCoordinator,
    store: IOSMultiWalletStore
  ) {
    let worker = DispatchQueue(label: "vault-tests-selected-reauthorization")
    onMain {
      coordinator.installSelectedVerification { request, completion in
        worker.async {
          let outcome: Result<Void, IOSVaultFailure>
          do {
            let pin = IOSWalletPIN()
            defer { pin.erase() }
            [UInt8(1), 2, 3, 4, 5, 6].forEach { _ = pin.append($0) }
            let session = try store.selectionSession()
            let policy = try store.signingPolicy(
              for: store.selectedCredentialIdentity(), selectedSession: session)
            let result = try store.verifySelectedOperation(
              pin: pin, lease: request.lease, purpose: request.purpose, selectedSession: session,
              policy: policy, deadline: request.deadline, current: request.isCurrent)
            guard result.outcome == .ok else {
              throw IOSMultiWalletStore.failure(for: result.outcome)
            }
            guard result.continuation.isEmpty else { throw IOSVaultFailure.storage }
            outcome = .success(())
          } catch {
            outcome = .failure((error as? IOSVaultFailure) ?? .storage)
          }
          DispatchQueue.main.async { completion(outcome) }
        }
      }
      coordinator.installSelectedReauthorization { request, completion in
        worker.async {
          let outcome: Result<Data, IOSVaultFailure>
          do {
            let pin = IOSWalletPIN()
            [UInt8(1), 2, 3, 4, 5, 6].forEach { _ = pin.append($0) }
            let result = try store.reauthorizeSelected(
              pin: pin, intent: request.intent,
              selectedSession: try store.selectionSession(), policy: .credential,
              deadline: try XCTUnwrap(request.deadline), current: { true })
            outcome = result.outcome == .ok
              ? .success(result.continuation)
              : .failure(IOSMultiWalletStore.failure(for: result.outcome))
          } catch {
            outcome = .failure((error as? IOSVaultFailure) ?? .storage)
          }
          DispatchQueue.main.async { completion(outcome) }
        }
      }
    }
  }

  func testTorchUsesConfirmedHardwareStateAndTurnsOffOnPauseAndClose() throws {
    var available = true, enabled = true
    var writes: [Bool] = []
    let control = IOSQrTorchSwitch()
    control.bind(IOSQrTorchDevice(available: { available }, enabled: { enabled }, write: {
      writes.append($0); enabled = $0
    }))
    XCTAssertEqual(writes, [false])
    XCTAssertEqual(control.state?.enabled, false)
    try control.setEnabled(true, current: { true })
    XCTAssertEqual(control.state?.enabled, true)
    control.turnOff()
    XCTAssertEqual(control.state?.enabled, false)
    XCTAssertThrowsError(try control.setEnabled(true, current: { false }))
    XCTAssertEqual(writes, [false, true, false])
    available = false
    XCTAssertThrowsError(try control.setEnabled(true, current: { true }))
    control.close()
    XCTAssertEqual(writes.last, false)
    XCTAssertNil(control.state)
    XCTAssertThrowsError(try control.setEnabled(true, current: { true }))
  }

  private final class TorchObservationWitness: NSObject {
    @objc dynamic var revision = 0
  }

  func testTorchObservationTokensRetireWithTheSessionOwnedSwitch() {
    let witness = TorchObservationWitness(), control = IOSQrTorchSwitch()
    var observed = 0
    let token = witness.observe(\.revision, options: [.new]) { _, _ in observed += 1 }
    control.installObservations([token])
    witness.revision = 1
    XCTAssertEqual(observed, 1)
    control.close()
    witness.revision = 2
    XCTAssertEqual(observed, 1, "Session close must invalidate owned observation tokens")
    XCTAssertNil(control.state)
  }

  func testTorchFailureDoesNotPublishAnOptimisticEnabledState() {
    let control = IOSQrTorchSwitch()
    control.bind(IOSQrTorchDevice(available: { true }, enabled: { false }, write: { _ in
      throw IOSQrTorchSwitch.Failure.unavailable
    }))
    XCTAssertThrowsError(try control.setEnabled(true, current: { true }))
    XCTAssertEqual(control.state?.enabled, false)
    control.close()
    XCTAssertNil(control.state)
  }

  private final class FirstFramePreviewLayer: AVCaptureVideoPreviewLayer {
    private var rendering = false
    override var isPreviewing: Bool { rendering }
    // AVFoundation's KVC backing getter does not use the Swift readonly override.
    // Keep the synthetic KVO new-value packet consistent with the public test flag.
    override func value(forKey key: String) -> Any? {
      if key == #keyPath(AVCaptureVideoPreviewLayer.isPreviewing) { return NSNumber(value: rendering) }
      return super.value(forKey: key)
    }
    func setRendering(_ value: Bool) {
      let key = #keyPath(AVCaptureVideoPreviewLayer.isPreviewing)
      willChangeValue(forKey: key); rendering = value; didChangeValue(forKey: key)
    }
  }

  func testNativeFirstVideoFramePublishesOnlyOnceForCurrentViewOnMainWithoutProtectedRead() throws {
    let admission = IOSRustAdmission(), keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain,
      testExpectations: SyntheticVaultExpectations(), admission: admission, sessions: FaultVaultSessions())
    var presentationSafe = true
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testPresentationSafe: { presentationSafe }, testCameraAuthorized: { true }, testAddressWork: IOSTestPrivateWork())
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    create(coordinator)
    _ = bridgeCall(messenger, "readScreenLockAdvice", ["version": 1])
    let arguments: [String: Any] = ["version": 1, "id": String(repeating: "cd", count: 32)]
    let started = try XCTUnwrap(bridgeCall(messenger, "startVaultAddressScan", arguments) as? [String: Any])
    let handle = try XCTUnwrap(started["handle"] as? String)
    var preview: IOSQrPreviewView!, platform: IOSQrCameraPlatformView!, layer: FirstFramePreviewLayer!
    var events = 0
    onMain {
      layer = FirstFramePreviewLayer(); preview = IOSQrPreviewView(testPreviewLayer: layer)
      messenger.outbound = { call in
        guard call.method == "firstVideoFrame" else { return }
        XCTAssertTrue(Thread.isMainThread)
        let value = call.arguments as! [String: Any]
        XCTAssertEqual(Set(value.keys), ["version", "viewId"])
        XCTAssertEqual(value["version"] as? Int, 1)
        XCTAssertEqual(value["viewId"] as? Int64, 91)
        events += 1
      }
      platform = IOSQrCameraPlatformView(testPreview: preview, viewId: 91,
        arguments: ["handle": handle], messenger: messenger, bridge: bridge)
      XCTAssertTrue(platform.view() === preview)
      XCTAssertEqual(events, 0)
      presentationSafe = false
      layer.setRendering(true)
      XCTAssertEqual(events, 0)
      presentationSafe = true
      layer.setRendering(false); layer.setRendering(true)
      XCTAssertEqual(events, 1)
      layer.setRendering(false); layer.setRendering(true)
      XCTAssertEqual(events, 1)
      XCTAssertEqual(preview.alpha, 1)
      XCTAssertTrue(preview.isOpaque)
    }
    XCTAssertTrue(keychain.readPolicies.isEmpty)
    _ = bridgeCall(messenger, "cancelVaultAddressScan", arguments)
    let detached = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in preview.testSession == nil }, object: nil)
    wait(for: [detached], timeout: 8)
    onMain { layer.setRendering(false); layer.setRendering(true); XCTAssertEqual(events, 1); platform = nil }
    _ = bridgeCall(messenger, "acknowledgeVaultAddressScanHidden", arguments)
  }

  func testNativeCameraCloseRetiresFlashlightWithoutAnAppLifecycleChange() throws {
    let admission = IOSRustAdmission(), keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain,
      testExpectations: SyntheticVaultExpectations(), admission: admission, sessions: FaultVaultSessions())
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true }, testAddressWork: IOSTestPrivateWork())
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    create(coordinator)
    _ = bridgeCall(messenger, "readScreenLockAdvice", ["version": 1])
    let arguments: [String: Any] = ["version": 1, "id": String(repeating: "ce", count: 32)]
    let started = try XCTUnwrap(bridgeCall(messenger, "startVaultAddressScan", arguments) as? [String: Any])
    let handle = try XCTUnwrap(started["handle"] as? String)
    let bound = expectation(description: "Torch bound to exact camera")
    let available = expectation(description: "Native capability published")
    let retired = expectation(description: "Native close clears toggle without lifecycle/dispose")
    var enabled = false
    var preview: IOSQrPreviewView!, platform: IOSQrCameraPlatformView!, layer: FirstFramePreviewLayer!
    onMain {
      layer = FirstFramePreviewLayer(); preview = IOSQrPreviewView(testPreviewLayer: layer)
      messenger.outbound = { call in
        guard call.method == "torchState", let value = call.arguments as? [String: Any] else { return }
        XCTAssertEqual(value["viewId"] as? Int64, 92)
        if value["available"] as? Bool == true { available.fulfill() }
        else {
          XCTAssertEqual(value["enabled"] as? Bool, false)
          retired.fulfill()
        }
      }
      platform = IOSQrCameraPlatformView(testPreview: preview, viewId: 92,
        arguments: ["handle": handle], messenger: messenger, bridge: bridge)
      platform.testBindTorchDevice(IOSQrTorchDevice(available: { true }, enabled: { enabled },
        write: { enabled = $0 }), completion: { bound.fulfill() })
    }
    wait(for: [bound], timeout: 5)
    onMain { layer.setRendering(true) }
    wait(for: [available], timeout: 5)
    // Native custody admission closes this camera without a Flutter lifecycle event.
    onMain { NotificationCenter.default.post(name: NativeBridge.custodyAdmission, object: nil) }
    wait(for: [retired], timeout: 5)
    let detached = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in preview.testSession == nil }, object: nil)
    wait(for: [detached], timeout: 8)
    XCTAssertFalse(enabled)
    onMain { platform = nil }
    _ = bridgeCall(messenger, "cancelVaultAddressScan", arguments)
    _ = bridgeCall(messenger, "acknowledgeVaultAddressScanHidden", arguments)
  }

  func testNativeEntryAnimationCanBeConcealedSynchronouslyWithoutWaitingForCompletion() {
    onMain {
      let content = UIView()
      let ground = UIView()
      let appearance = IOSNativeEntryAppearance()
      appearance.prepare([content], over: ground, reduceMotion: false)
      XCTAssertEqual(content.alpha, 0)
      XCTAssertEqual(content.transform.ty, IOSNativeEntryAppearance.rise)
      appearance.reveal([content], reduceMotion: false)
      XCTAssertEqual(content.alpha, 0, "Entry must wait for the covered draw boundary")
      XCTAssertEqual(ground.subviews.count, 1)
      appearance.conceal()
      XCTAssertEqual(content.alpha, 1)
      XCTAssertEqual(content.transform, .identity)
      XCTAssertTrue(ground.subviews.isEmpty)
      XCTAssertTrue(content.layer.animationKeys()?.isEmpty ?? true)
      let reduced = IOSNativeEntryAppearance()
      reduced.prepare([content], over: ground, reduceMotion: true)
      reduced.reveal([content], reduceMotion: true)
      XCTAssertEqual(content.alpha, 1)
      XCTAssertTrue(content.layer.animationKeys()?.isEmpty ?? true)
    }
  }

  func testApplicationSettingsRejectsMalformedArgumentsWithoutOpening() {
    let invalid: [Any?] = [nil, NSNull(), [:], ["version": 2], ["version": true],
      ["version": 1.0], ["version": "1"], ["version": 1, "url": "https://example.invalid"],
      ["version": 1, "package": "another.app"], ["version": 1, "id": "unexpected"]]
    for arguments in invalid {
      var replies = 0
      onMain {
        XCTAssertTrue(IOSApplicationSettingsLauncher.route(
          FlutterMethodCall(methodName: "openApplicationSettings", arguments: arguments),
          open: { _, _ in XCTFail("Malformed input must not open a URL") }, result: { value in
            replies += 1
            XCTAssertEqual((value as? FlutterError)?.code, "application_settings_unavailable")
          }))
      }
      XCTAssertEqual(replies, 1)
    }
  }

  func testApplicationSettingsOpensOnlyOwnTargetAndCompletesWithNull() {
    var completion: ((Bool) -> Void)?
    var replies: [Any?] = []
    onMain {
      XCTAssertTrue(IOSApplicationSettingsLauncher.route(
        FlutterMethodCall(methodName: "openApplicationSettings", arguments: ["version": 1]),
        open: { url, done in
          XCTAssertEqual(url.absoluteString, UIApplication.openSettingsURLString)
          completion = done
        }, result: { replies.append($0) }))
      XCTAssertTrue(replies.isEmpty)
      completion?(true)
    }
    XCTAssertEqual(replies.count, 1); XCTAssertNil(replies[0])
  }

  func testApplicationSettingsFailureIsLocalAndOtherMethodsAreUntouched() {
    var replies: [Any?] = []
    onMain {
      XCTAssertTrue(IOSApplicationSettingsLauncher.route(
        FlutterMethodCall(methodName: "openApplicationSettings", arguments: ["version": 1]),
        open: { _, done in done(false) }, result: { replies.append($0) }))
      XCTAssertFalse(IOSApplicationSettingsLauncher.route(
        FlutterMethodCall(methodName: "nativeCall", arguments: ["version": 1]),
        open: { _, _ in XCTFail("Other methods cannot open settings") },
        result: { _ in XCTFail("Other methods must not be consumed") }))
    }
    XCTAssertEqual(replies.count, 1)
    XCTAssertEqual((replies[0] as? FlutterError)?.code, "application_settings_unavailable")
  }


  private static let accountRevealId = String(repeating: "ab", count: 32)
  override func setUp() {
    super.setUp()
    _ = nativeJSON(["op": "reset"])
    XCTAssertEqual(vault_viewing_invalidate(), 0)
    XCTAssertTrue(IOSNativeOwner.reset())
    #if targetEnvironment(simulator) && DEBUG
    // Deliberately faulted cases must not retain Rust's process latch in the next case.
    XCTAssertEqual(vault_test_reset_session_state(), 0)
    #endif
    Self.foregroundSharedAutoLock()
  }

  /// Every bridge in this process reports to one Rust Auto-lock owner. A clock
  /// of zero precedes any real deadline, so this never answers lock.
  static func foregroundSharedAutoLock() {
    _ = vault_auto_lock_event(UInt32(VAULT_AUTO_LOCK_ACTIVE), 0, 1, 0, 0)
  }

  #if targetEnvironment(simulator) && DEBUG
  func testNativeTestIsolationRefusesAnOutstandingAdmission() {
    let admission = vault_session_transition(UInt32(VAULT_SESSION_ADMISSION_BEGIN), 0, 0)
    XCTAssertEqual(admission.status, 0)
    XCTAssertNotEqual(admission.ticket, 0)
    XCTAssertEqual(vault_test_reset_session_state(), 4, "Isolation cannot erase a live borrow")
    XCTAssertEqual(vault_session_transition(UInt32(VAULT_SESSION_ADMISSION_END), 0, admission.ticket).status, 0)
    XCTAssertEqual(vault_test_reset_session_state(), 0)
    let successor = vault_session_transition(UInt32(VAULT_SESSION_ADMISSION_BEGIN), 0, 0)
    XCTAssertEqual(successor.status, 0)
    XCTAssertGreaterThan(successor.ticket, admission.ticket, "A previous test's late callback cannot reuse a fresh ticket")
    XCTAssertEqual(vault_session_transition(UInt32(VAULT_SESSION_ADMISSION_END), 0, successor.ticket).status, 0)
  }
  #endif

  override func tearDown() {
    if let allowed = paymentResetAllowed {
      // Only the isolated payment case installs this guard. A failed prerequisite
      // must not fall through to another process-wide reset.
      defer { super.tearDown() }
      guard allowed() else {
        XCTFail("Isolate this process after an uncertain network transition")
        return
      }
      func drained() -> Bool { onMainValue { NativeBridgeTestMessenger.backgroundWorkersDrained } }
      if !drained() {
        let predicate = NSPredicate { _, _ in drained() }
        let completion = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        guard XCTWaiter.wait(for: [completion], timeout: 8) == .completed else {
          XCTFail("Payment teardown drain did not complete")
          return
        }
      }
      guard allowed(), drained(), vault_viewing_invalidate() == 0 else {
        XCTFail("Payment teardown stopped before owner reset")
        return
      }
      guard allowed(), drained(), IOSNativeOwner.reset() else {
        XCTFail("Payment teardown stopped before session reset")
        return
      }
      #if targetEnvironment(simulator) && DEBUG
      guard allowed(), drained(), vault_test_reset_session_state() == 0 else {
        XCTFail("Payment teardown could not reset session state")
        return
      }
      #endif
      guard allowed(), drained() else { XCTFail("Payment teardown lost isolation"); return }
      let active = vault_auto_lock_event(UInt32(VAULT_AUTO_LOCK_ACTIVE), 0, 1, 0, 0)
      guard active.status == 0, active.lock == 0, active.background == 0, allowed(), drained() else {
        XCTFail("Payment teardown could not restore foreground state")
        return
      }
      guard nativeJSON(["op": "reset"])["ok"] as? Bool == true else {
        XCTFail("Payment teardown final reset failed")
        return
      }
      return
    }
    // A fixture's queued background Lock must not race the next test's Rust reset.
    if !onMainValue({ NativeBridgeTestMessenger.backgroundWorkersDrained }) {
      let drained = expectation(for: NSPredicate { _, _ in
        self.onMainValue { NativeBridgeTestMessenger.backgroundWorkersDrained }
      }, evaluatedWith: nil)
      wait(for: [drained], timeout: 8)
    }
    XCTAssertEqual(vault_viewing_invalidate(), 0)
    XCTAssertTrue(IOSNativeOwner.reset())
    #if targetEnvironment(simulator) && DEBUG
    XCTAssertEqual(vault_test_reset_session_state(), 0)
    #endif
    Self.foregroundSharedAutoLock()
    _ = nativeJSON(["op": "reset"])
    super.tearDown()
  }

  func testRetirementChannelRejectsExpandedIntentAndReturnsAbsentWithoutPINAttempt() {
    let expected = SyntheticVaultExpectations(present: true), id = String(repeating: "a", count: 64)
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: expected)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: IOSRustAdmission())
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil) }
    for method in ["launchVaultRetirement", "cancelVaultRetirement"] {
      let result = bridgeCall(messenger, method, ["version": 1, "id": id])
      if method == "cancelVaultRetirement" {
        let reply = result as? [String: Any]
        XCTAssertEqual(Set(reply?.keys.map { $0 } ?? []), ["version", "id", "status"])
        XCTAssertEqual(reply?["id"] as? String, id)
        XCTAssertEqual(reply?["status"] as? String, "absent")
      } else {
        XCTAssertEqual((result as? FlutterError)?.code, "vault_busy")
      }
      for invalid in [["version": true, "id": id], ["version": 1.0, "id": id],
                      ["version": 1, "id": id, "approved": true], ["version": 1, "id": "bad"]] as [[String: Any]] {
        XCTAssertEqual((bridgeCall(messenger, method, invalid) as? FlutterError)?.code, "invalid_argument")
      }
    }
    let stale = bridgeCall(messenger, "cancelVaultRetirement", ["version": 1, "id": String(repeating: "b", count: 64)]) as? [String: Any]
    XCTAssertEqual(stale?["status"] as? String, "absent")
    XCTAssertTrue(expected.present); XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testMultiWalletCancellationRequiresExactLaunchIdAndLockRequiresIdle() {
    let currentId = String(repeating: "a", count: 64)
    let staleId = String(repeating: "b", count: 64)

    do {
      let coordinator = IOSVaultCoordinator(
        testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations())
      let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: IOSRustAdmission())
      let messenger = NativeBridgeTestMessenger()
      let terminal = expectation(description: "exact delete flow cancelled")
      var completed = false
      var flow: IOSWalletPINAttemptFlow!
      onMain {
        messenger.configure(bridge, presenter: nil)
        bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
        flow = IOSWalletPINAttemptFlow(
          purpose: .delete,
          worker: DispatchQueue(label: "multi-wallet-delete-id-test"),
          presenter: { _ in },
          attempt: { _, _ in XCTFail("Cancellation before input cannot run a worker"); throw IOSVaultFailure.storage })
        flow.start { result in
          if case .failure(.cancelled) = result { completed = true; terminal.fulfill() }
          else { XCTFail("Expected exact delete cancellation") }
        }
        bridge.testInstallWalletAttempt(flow, kind: .delete, requestId: currentId)
      }

      let stale = bridgeCall(
        messenger, "cancelVaultRetirement", ["version": 1, "id": staleId]) as? [String: Any]
      XCTAssertEqual(stale?["status"] as? String, "absent")
      onMain { XCTAssertFalse(completed) }
      XCTAssertEqual(
        (bridgeCall(messenger, "lockVaultWallet", ["version": 1]) as? FlutterError)?.code,
        "vault_busy")
      let cancelled = bridgeCall(
        messenger, "cancelVaultRetirement", ["version": 1, "id": currentId]) as? [String: Any]
      XCTAssertEqual(cancelled?["status"] as? String, "cancelled")
      wait(for: [terminal], timeout: 2)
    }

    do {
      let coordinator = IOSVaultCoordinator(
        testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations())
      let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: IOSRustAdmission())
      let messenger = NativeBridgeTestMessenger()
      let terminal = expectation(description: "exact passcode flow cancelled")
      var completed = false
      var flow: IOSWalletPasscodeChangeFlow!
      onMain {
        messenger.configure(bridge, presenter: nil)
        bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
        flow = IOSWalletPasscodeChangeFlow(
          worker: DispatchQueue(label: "multi-wallet-passcode-id-test"),
          presenter: { _ in },
          oldAttempt: { _, _, _ in XCTFail("Cancellation before input cannot run a worker"); throw IOSVaultFailure.storage },
          newAttempt: { _, _, _ in XCTFail("Cancellation before input cannot run a worker"); throw IOSVaultFailure.storage },
          release: { _ in })
        flow.start { result in
          if case .failure(.cancelled) = result { completed = true; terminal.fulfill() }
          else { XCTFail("Expected exact passcode-change cancellation") }
        }
        bridge.testInstallWalletPasscodeChange(flow, requestId: currentId)
      }

      let stale = bridgeCall(
        messenger, "cancelVaultPasscodeChange", ["version": 1, "id": staleId]) as? [String: Any]
      XCTAssertEqual(stale?["status"] as? String, "cancelled")
      onMain { XCTAssertFalse(completed) }
      let cancelled = bridgeCall(
        messenger, "cancelVaultPasscodeChange", ["version": 1, "id": currentId]) as? [String: Any]
      XCTAssertEqual(cancelled?["status"] as? String, "cancelled")
      wait(for: [terminal], timeout: 2)
    }
  }

  private func genericCall(_ messenger: NativeBridgeTestMessenger, _ command: [String: Any]) -> Any? {
    bridgeCall(messenger, "nativeCall", FlutterStandardTypedData(bytes: try! JSONSerialization.data(withJSONObject: command)))
  }

  func testRetirementCredentialBackReturnsExactCancelledReceiptWithoutRemovingVault() throws {
    try checkRetirementCredentialCancellation(background: false)
  }

  func testRetirementCredentialBackgroundCancelsWithoutRemovingVault() throws {
    try checkRetirementCredentialCancellation(background: true)
  }

  private func checkRetirementCredentialCancellation(background: Bool) throws {
    let (store, keychain, directory) = try actualMultiWalletStore()
    defer {
      try? store.lockUntilSettled()
      try? FileManager.default.removeItem(at: directory)
    }
    let rootBefore = keychain.syntheticRecord()
    let documentBefore = try store.files.snapshot().document
    let identityBefore = try store.selectedCredentialIdentity()
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      presenter = UIViewController()
      window = UIWindow(windowScene: scene)
      window.rootViewController = presenter
      window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer { onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() } }
    let id = String(repeating: "e", count: 64)
    let terminal = expectation(description: "credential exit settles exact removal cancellation")
    var reply: Any?
    onMain {
      messenger.call("launchVaultRetirement", arguments: ["version": 1, "id": id]) {
        reply = $0
        terminal.fulfill()
      }
    }
    let shown = expectation(for: NSPredicate { _, _ in
      var visible = false
      self.onMain { visible = NativeBridgeTestMessenger.forPresenter(presenter)?.bridge?.testCredentialPrompt != nil }
      return visible
    }, evaluatedWith: nil)
    wait(for: [shown], timeout: 3)
    try onMain {
      let controller = try XCTUnwrap(NativeBridgeTestMessenger.forPresenter(presenter)?.bridge?.testCredentialPrompt)
      XCTAssertTrue(presenter.view.window === window)
      XCTAssertTrue(bridge.testCredentialPrompt === controller)
      XCTAssertNil(presenter.presentedViewController, "Shared removal adds no UIKit credential child")
      XCTAssertFalse(coordinator.hasCleanupFault)
      if background { bridge.resetSensitiveState() }
      else { requestCredentialBack(controller) }
    }
    wait(for: [terminal], timeout: 3)
    let cancelled = try XCTUnwrap(reply as? [String: Any])
    XCTAssertEqual(Set(cancelled.keys), ["version", "id", "status"])
    XCTAssertEqual(cancelled["id"] as? String, id)
    XCTAssertEqual(cancelled["status"] as? String, "cancelled")
    let absent = try XCTUnwrap(bridgeCall(messenger, "cancelVaultRetirement",
      ["version": 1, "id": id]) as? [String: Any])
    XCTAssertEqual(absent["status"] as? String, "absent")
    XCTAssertTrue(rootBefore == keychain.syntheticRecord())
    XCTAssertTrue(documentBefore == (try store.files.snapshot().document))
    if !background { XCTAssertTrue(identityBefore == (try store.selectedCredentialIdentity())) }
    let detached = expectation(for: NSPredicate { _, _ in
      var detached = false
      self.onMain { detached = presenter.presentedViewController == nil }
      return detached
    }, evaluatedWith: presenter)
    wait(for: [detached], timeout: 3)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testRetirementChannelRefusesLiveTypedReviewWithoutClearingIt() throws {
    let (store, keychain, directory) = try actualMultiWalletStore()
    defer {
      try? store.lockUntilSettled()
      try? FileManager.default.removeItem(at: directory)
    }
    let rootBefore = keychain.syntheticRecord().map { Data(SHA256.hash(data: $0)) }
    let filesBefore = try FileManager.default.contentsOfDirectory(at: directory,
      includingPropertiesForKeys: [.isRegularFileKey]).sorted { $0.path < $1.path }
      .filter { try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true }
      .map { ($0.lastPathComponent, Data(SHA256.hash(data: try Data(contentsOf: $0)))) }
    XCTAssertNotNil(rootBefore)
    XCTAssertFalse(filesBefore.isEmpty)
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true }, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    let id = String(repeating: "c", count: 64)
    let started = try XCTUnwrap(bridgeCall(messenger, "startSigningScan",
      ["version": 1, "id": id]) as? [String: Any])
    XCTAssertEqual(started["id"] as? String, id)
    XCTAssertEqual(started["signingRound"] as? Bool, true)
    let handle = try XCTUnwrap(started["handle"] as? String)
    let refused = try XCTUnwrap(bridgeCall(messenger, "launchVaultRetirement",
      ["version": 1, "id": String(repeating: "d", count: 64)]) as? FlutterError)
    XCTAssertEqual(refused.code, "vault_busy")
    let closed = try XCTUnwrap(bridgeCall(messenger, "cancelSigningScan",
      ["version": 1, "id": id, "handle": handle]) as? [String: Any])
    XCTAssertEqual(closed["id"] as? String, id)
    XCTAssertEqual(closed["status"] as? String, "revoked")
    XCTAssertFalse(coordinator.hasCleanupFault)
    XCTAssertTrue(rootBefore == keychain.syntheticRecord().map { Data(SHA256.hash(data: $0)) },
      "A refused removal must preserve the stored root")
    let filesAfter = try FileManager.default.contentsOfDirectory(at: directory,
      includingPropertiesForKeys: [.isRegularFileKey]).sorted { $0.path < $1.path }
      .filter { try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true }
      .map { ($0.lastPathComponent, Data(SHA256.hash(data: try Data(contentsOf: $0)))) }
    XCTAssertTrue(filesBefore.elementsEqual(filesAfter, by: { $0.0 == $1.0 && $0.1 == $1.1 }),
      "A refused removal must preserve every stored document")
  }
  private func genericValue(_ reply: Any?) -> [String: Any]? {
    guard let typed = reply as? FlutterStandardTypedData else { return nil }
    return try? JSONSerialization.jsonObject(with: typed.data) as? [String: Any]
  }

  func testRetiredFlatBridgeCommandsCannotAcquireAResetOwner() {
    let gate = IOSVaultStorageGate(), admission = IOSRustAdmission()
    let keys = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keys,
      testExpectations: SyntheticVaultExpectations(), admission: admission, storageGate: gate)
    var nativeCalls = 0
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testBeforeGenericDispatch: { nativeCalls += 1 })
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    for command: [String: Any] in [
      ["op": "open"], ["op": "scanbegin"], ["op": "scanframe"],
      ["op": "review"], ["op": "cancel"], ["op": "displayaccount"],
      ["op": "reset", "handle": String(repeating: "a", count: 64)],
    ] {
      let reply = genericValue(genericCall(messenger, command))
      XCTAssertEqual(reply?["ok"] as? Bool, false)
      XCTAssertEqual(reply?["error"] as? String, "invalid_json")
      XCTAssertFalse(gate.hasForeignOwner(nil))
    }
    XCTAssertEqual(nativeCalls, 0)
    XCTAssertTrue(keys.readPolicies.isEmpty)
  }

  func testPrivateHiddenAckWaitersRetainExclusionUntilReplyReturns() throws {
    for purpose in ["Address"] {
      let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
        admission: admission, storageGate: gate)
      let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
        testPresentationSafe: { true }, testCameraAuthorized: { true })
      let messenger = NativeBridgeTestMessenger()
      onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
      create(coordinator)
      let arguments: [String: Any] = ["version": 1, "id": String(repeating: "a", count: 64)]
      // Creation bypasses this bridge; observe its native context before wallet data admission.
      _ = bridgeCall(messenger, "readScreenLockAdvice", ["version": 1])
      XCTAssertNotNil((bridgeCall(messenger, "startVault\(purpose)Scan", arguments) as? [String: Any])?["handle"])
      _ = bridgeCall(messenger, "cancelVault\(purpose)Scan", arguments)
      let replied = expectation(description: "\(purpose) hidden ACK reply")
      onMain { messenger.call("acknowledgeVault\(purpose)ScanHidden", arguments: arguments) { reply in
        XCTAssertEqual((reply as? [String: Any])?["status"] as? String, "closed")
        self.expectRemovalBlocked(gate, by: .busy); replied.fulfill()
      } }
      wait(for: [replied], timeout: 8)
      let removal = try gate.reserveRemoval(); removal.close()
    }
  }

  func testGenericBridgeRejectsQueuedResetUntilResetReplyFinalizes() throws {
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate)
    let entered = expectation(description: "queued reset admitted"), replied = expectation(description: "reset finalized")
    let release = DispatchSemaphore(value: 0)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission,
      testBeforeGenericDispatch: { entered.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 8), .success) })
    let messenger = NativeBridgeTestMessenger()
    var resetReply: [String: Any]?
    let input = FlutterStandardTypedData(bytes: try JSONSerialization.data(withJSONObject: ["op": "reset"]))
    onMain {
      messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      messenger.call("nativeCall", arguments: input) { reply in
        resetReply = self.genericValue(reply)
        self.expectRemovalBlocked(gate, by: .busy)
        replied.fulfill()
      }
    }
    wait(for: [entered], timeout: 8)
    XCTAssertEqual((genericCall(messenger, ["op": "reset"]) as? FlutterError)?.code, "session_pending")
    expectRemovalBlocked(gate, by: .busy)
    release.signal()
    wait(for: [replied], timeout: 8)
    XCTAssertEqual(resetReply?.count, 1)
    XCTAssertEqual(resetReply?["ok"] as? Bool, true)
    // The barrier belongs only to this first call. Lifecycle reset does not
    // dispatch another test-hooked generic call.
    onMain { bridge.resetSensitiveState() }
    let removal = try gate.reserveRemoval(); removal.close()
  }

  func testGenericBridgeInterruptedQueuedWorkCannotReopenBeforeDrain() throws {
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate)
    let entered = expectation(description: "queued native work"), replied = expectation(description: "stale work drained")
    let release = DispatchSemaphore(value: 0)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission,
      testBeforeGenericDispatch: { entered.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 8), .success) })
    let messenger = NativeBridgeTestMessenger()
    let input = FlutterStandardTypedData(bytes: try JSONSerialization.data(withJSONObject: ["op": "reset"]))
    onMain {
      messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      messenger.call("nativeCall", arguments: input) {
        XCTAssertEqual(($0 as? FlutterError)?.code, "app_inactive")
        self.expectRemovalBlocked(gate, by: .busy); replied.fulfill()
      }
    }
    wait(for: [entered], timeout: 8)
    onMain { bridge.resetSensitiveState(); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    expectRemovalBlocked(gate, by: .busy)
    release.signal(); wait(for: [replied], timeout: 8)
    let removal = try gate.reserveRemoval(); removal.close()
    XCTAssertEqual(vault_custody_create().status, 0)
    _ = nativeJSON(["op": "reset"])
  }

  func testGenericBridgeMalformedMutatingReplyResetsOrPoisonsSharedGate() throws {
    for verified in [false, true] {
      let admission = IOSRustAdmission(), gate = IOSVaultStorageGate(), keychain = SyntheticVaultKeychain()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(),
        admission: admission, storageGate: gate)
      let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
        testGenericResult: { _ in nil }, testGenericReset: { verified && IOSNativeOwner.reset() },
        testSessionSnapshot: Self.syntheticSessionSnapshot())
      let messenger = NativeBridgeTestMessenger()
      onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
      let reply = genericCall(messenger, ["op": "reset"])
      XCTAssertEqual((reply as? FlutterError)?.code, "native_failure")
      XCTAssertEqual(gate.hasCleanupFault, !verified)
      if verified { let removal = try gate.reserveRemoval(); removal.close() }
      else {
        onMain { coordinator.exportAccount(id: Self.accountRevealId) { XCTAssertEqual($0.failure, .storage) } }
        expectRemovalBlocked(gate, by: .storage)
      }
      XCTAssertTrue(keychain.contexts.isEmpty)
      _ = nativeJSON(["op": "reset"])
    }
  }

  func testMetadataObservationHoldsExclusionThroughReplyAndDropsStaleResult() throws {
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate, sessions: sessions)
    let entered = expectation(description: "metadata inspection admitted"), replied = expectation(description: "metadata stale reply")
    let release = DispatchSemaphore(value: 0)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission, testInventory: {
      entered.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 8), .success); return .empty
    })
    let messenger = NativeBridgeTestMessenger()
    onMain {
      messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      messenger.call("vaultInventory", arguments: nil) {
        XCTAssertEqual(($0 as? FlutterError)?.code, "vault_inactive")
        self.expectRemovalBlocked(gate, by: .busy); replied.fulfill()
      }
    }
    wait(for: [entered], timeout: 8)
    expectRemovalBlocked(gate, by: .busy)
    onMain { bridge.resetSensitiveState(); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    XCTAssertEqual(sessions.resets, 0)
    release.signal(); wait(for: [replied], timeout: 8)
    let removal = try gate.reserveRemoval(); removal.close()
  }

  func testInventoryCleanupFaultWinsBeforeDispatchWithoutInspectingStorage() throws {
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate)
    var inspections = 0
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission, testInventory: {
      inspections += 1
      return .empty
    })
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }

    let owner = try gate.reserveOwner()
    owner.block()
    owner.close()
    let reply = bridgeCall(messenger, "vaultInventory", nil) as? FlutterError

    XCTAssertEqual(reply?.code, "vault_storage")
    XCTAssertEqual(reply?.message, "Custody cleanup was not confirmed.")
    XCTAssertNil(reply?.details)
    XCTAssertEqual(inspections, 0)
  }

  func testNumericRefusalKeepsDistinctFlutterAndSigningEnvelopes() throws {
    let failure = try XCTUnwrap(IOSVaultFailure.requestRefusal(33))
    let diagnostic = ["stage": "review"]
    let error = NativeBridge.flutterError(failure: failure, message: "Rejected", diagnostic: diagnostic)
    XCTAssertEqual(error.code, "vault_native_status")
    XCTAssertEqual(error.message, "Rejected")
    let details = try XCTUnwrap(error.details as? [String: Any])
    XCTAssertEqual(Set(details.keys), ["nativeStatus", "diagnostic"])
    XCTAssertEqual(details["nativeStatus"] as? UInt32, 33)
    XCTAssertEqual(details["diagnostic"] as? [String: String], diagnostic)

    let reply = NativeBridge.sharedSpendError(id: "fixture", failure: failure, diagnostic: diagnostic)
    XCTAssertEqual(Set(reply.keys), ["version", "kind", "id", "phase", "result"])
    XCTAssertEqual(reply["version"] as? Int, 1)
    XCTAssertEqual(reply["kind"] as? String, "sharedSpend")
    XCTAssertEqual(reply["id"] as? String, "fixture")
    XCTAssertEqual(reply["phase"] as? String, "error")
    let result = try XCTUnwrap(reply["result"] as? [String: Any])
    XCTAssertEqual(Set(result.keys), ["nativeStatus", "diagnostic"])
    XCTAssertEqual(result["nativeStatus"] as? UInt32, 33)
    XCTAssertEqual(result["diagnostic"] as? [String: String], diagnostic)
  }

  func testLocalFailureCodesKeepOperationSpecificMeaning() throws {
    XCTAssertNil(IOSVaultFailure.requestRefusal(9))
    XCTAssertEqual(IOSVaultFailure.ownerFailure(9), .storage)
    XCTAssertEqual(IOSVaultFailure.keychain(errSecItemNotFound).custodyReadFailure, .custodyMissing)
    XCTAssertEqual(IOSVaultFailure.keychain(errSecDecode).custodyReadFailure, .custodyCorrupt)
    XCTAssertEqual(NativeBridge.multiWalletChannelCode(.resourceLimit), "vault_wallet_full")
    let generic = NativeBridge.flutterError(failure: .resourceLimit, message: "Limit")
    XCTAssertEqual(generic.code, "vault_resource_limit")
    XCTAssertNil(generic.details)
    let cases: [(IOSVaultFailure, String)] = [
      (.resourceLimit, "resource_limit"), (.storage, "storage"),
      (.oneTimeAddressVerificationDisabled, "one_time_address_verification_disabled"),
    ]
    for (failure, expected) in cases {
      let reply = NativeBridge.sharedSpendError(id: "fixture", failure: failure)
      XCTAssertEqual(reply["result"] as? [String: String], ["code": expected])
    }
    XCTAssertEqual(NativeBridge.inactiveFlutterError().code, "app_inactive")
  }

  func testSettingsAndDisplayResponsesKeepDistinctFallbacks() throws {
    let setting = IOSExperimentalPreference.oneTimeAddressVerification
    let enabled = try XCTUnwrap(NativeBridge.experimentalResponse(.success(false), setting) as? [String: Any])
    XCTAssertEqual(enabled["version"] as? Int, 1)
    XCTAssertEqual(enabled["enabled"] as? Bool, false)
    let busy = NativeBridge.experimentalResponse(.failure(.busy), setting) as? FlutterError
    let failed = NativeBridge.experimentalResponse(.failure(.storage), setting) as? FlutterError
    XCTAssertEqual(busy?.code, "vault_busy")
    XCTAssertEqual(failed?.code, "one_time_address_verification_setting_unavailable")
    XCTAssertEqual(NativeBridge.wordDisplayFailure("exposure"), .recoveryScreenshotExposure)
    XCTAssertEqual(NativeBridge.wordDisplayFailure("capture"), .screenCaptureActive)
    XCTAssertEqual(NativeBridge.wordDisplayFailure("expired"), .expired)
    XCTAssertEqual(NativeBridge.wordDisplayFailure("cancelled"), .cancelled)
    XCTAssertEqual(NativeBridge.wordDisplayFailure("unknown"), .recoveryInterrupted)
  }

  func testBiometricSettingsFailureMappingLatchesOnlyStorageCleanupFailure() throws {
    func response(
      _ configured: Result<Void, IOSVaultFailure>
    ) throws -> (Any, IOSVaultStorageGate) {
      let gate = IOSVaultStorageGate()
      let owner = try gate.reserveOwner()
      let use = try owner.acquireUse()
      let value = NativeBridge.biometricSettingsResponse(configured, settingsUse: use)
      use.close()
      owner.close()
      return (value, gate)
    }

    let (cancelled, cancelledGate) = try response(.failure(.cancelled))
    XCTAssertEqual((cancelled as? [String: Any])?["status"] as? String, "cancelled")
    XCTAssertFalse(cancelledGate.hasCleanupFault)
    let cancelledRemoval = try cancelledGate.reserveRemoval()
    cancelledRemoval.close()

    let (unavailable, unavailableGate) = try response(.failure(.unavailable))
    XCTAssertEqual((unavailable as? FlutterError)?.code, "vault_unavailable")
    XCTAssertFalse(unavailableGate.hasCleanupFault)
    let unavailableRemoval = try unavailableGate.reserveRemoval()
    unavailableRemoval.close()

    XCTAssertEqual(
      (NativeBridge.biometricSettingsResponse(.failure(.storage)) as? FlutterError)?.code,
      "vault_storage",
      "The first-factor owner already latches its storage failure before this reply")

    let (storage, storageGate) = try response(.failure(.storage))
    XCTAssertEqual((storage as? FlutterError)?.code, "vault_storage")
    XCTAssertTrue(storageGate.hasCleanupFault)
    XCTAssertThrowsError(try storageGate.reserveRemoval()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .storage)
    }
  }

  func testBiometricSettingsKeepsTheSuccessfulCredentialAttemptsOriginalDeadline() throws {
    var now: TimeInterval = 10
    let lifetime = NativeBridge.WalletAuthorizationDeadline(now: { now })

    lifetime.beginCredentialAttempt()
    XCTAssertEqual(lifetime.successfulAttemptDeadline, 130)

    // A mismatch may be retried; only the attempt that eventually succeeds is
    // carried forward to confirmation and LocalAuthentication.
    now = 40
    lifetime.beginCredentialAttempt()
    let successful = lifetime.successfulAttemptDeadline
    XCTAssertEqual(successful, 160)

    now = 159.999
    XCTAssertTrue(lifetime.isCurrent(try XCTUnwrap(successful)))
    now = 160
    XCTAssertFalse(lifetime.isCurrent(try XCTUnwrap(successful)))
  }

  func testBiometricSettingsCloseRevokesTheOriginalAuthorization() throws {
    let now: TimeInterval = 20
    let lifetime = NativeBridge.WalletAuthorizationDeadline(now: { now })
    lifetime.beginCredentialAttempt()
    let deadline = try XCTUnwrap(lifetime.successfulAttemptDeadline)
    XCTAssertTrue(lifetime.isCurrent(deadline))
    lifetime.close()
    XCTAssertFalse(lifetime.isCurrent(deadline))
    XCTAssertNil(lifetime.successfulAttemptDeadline)
  }

  func testExpiredBiometricEnableRetiresExactIdentityBeforeReply() throws {
    var bytes = Data([IOSWalletCredentialMethod.password.rawValue])
    bytes.append(contentsOf: (48..<64).map(UInt8.init))
    let identity = try bytes.withUnsafeBytes {
      try IOSWalletCredentialIdentity($0.bindMemory(to: UInt8.self))
    }
    var retired: [IOSWalletCredentialIdentity] = []

    let current = NativeBridge.settleExpiredBiometricEnable(
      .success(()), identity: identity, current: true,
      retire: { retired.append($0) })
    XCTAssertNil(current.failure)
    XCTAssertTrue(retired.isEmpty)

    let expired = NativeBridge.settleExpiredBiometricEnable(
      .success(()), identity: identity, current: false,
      retire: { retired.append($0) })
    XCTAssertEqual(expired.failure, .cancelled)
    XCTAssertEqual(retired, [identity])

    let cleanupFailed = NativeBridge.settleExpiredBiometricEnable(
      .success(()), identity: identity, current: false,
      retire: { _ in throw IOSVaultFailure.storage })
    XCTAssertEqual(cleanupFailed.failure, .storage)
  }

  func testWalletAttemptOwnershipTransferClosesOrFaultsTheExactLease() throws {
    func scope() throws -> (
      IOSVaultStorageGate, IOSVaultStorageGate.Owner, IOSVaultStorageGate.Use
    ) {
      let gate = IOSVaultStorageGate()
      let owner = try gate.reserveOwner()
      return (gate, owner, try owner.acquireUse())
    }
    let success = IOSWalletAttemptResult(
      outcome: .ok, delayMilliseconds: 0, continuation: Data())

    var (gate, owner, use) = try scope()
    XCTAssertNil(NativeBridge.settleWalletAttemptOwnership(
      .failure(.cancelled), owner: owner, use: use, retainOwnershipWhen: nil))
    XCTAssertFalse(gate.hasCleanupFault)
    try gate.reserveRemoval().close()

    (gate, owner, use) = try scope()
    XCTAssertNil(NativeBridge.settleWalletAttemptOwnership(
      .success(success), owner: owner, use: use, retainOwnershipWhen: nil))
    XCTAssertFalse(gate.hasCleanupFault)
    try gate.reserveRemoval().close()

    (gate, owner, use) = try scope()
    XCTAssertNil(NativeBridge.settleWalletAttemptOwnership(
      .failure(.storage), owner: owner, use: use, retainOwnershipWhen: nil))
    XCTAssertTrue(gate.hasCleanupFault)
    XCTAssertThrowsError(try gate.reserveRemoval()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .storage)
    }

    (gate, owner, use) = try scope()
    let retained = try XCTUnwrap(NativeBridge.settleWalletAttemptOwnership(
      .success(success), owner: owner, use: use, retainOwnershipWhen: { _ in true }))
    XCTAssertTrue(retained.0 === owner)
    XCTAssertTrue(retained.1 === use)
    XCTAssertThrowsError(try gate.reserveRemoval()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .busy)
    }
    retained.1.close()
    retained.0.close()
    try gate.reserveRemoval().close()
  }

  func testCancelledSetupReleasesSuccessfulPINResultBeforeRenewingAddition() throws {
    try checkCancelledSetupPINWorker(returnedBeforeCancel: true)
  }

  func testCancelledSetupWaitsForQueuedPINWorkerBeforeRenewingAddition() throws {
    try checkCancelledSetupPINWorker(returnedBeforeCancel: false)
  }

  private func checkCancelledSetupPINWorker(returnedBeforeCancel: Bool) throws {
    let (store, _, directory) = try actualMultiWalletStore()
    defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
    try store.beginAdditionTransfer(current: { true })
    let attempt = try store.claimAdditionRecovery()
    let gate = IOSVaultStorageGate(), owner = try gate.reserveOwner()
    defer { owner.close() }
    let worker = DispatchQueue(label: "cancelled-setup-pin-worker")
    let release = DispatchSemaphore(value: 0)
    if !returnedBeforeCancel {
      worker.async { XCTAssertEqual(release.wait(timeout: .now() + 8), .success) }
    }
    let shown = expectation(description: "set credential")
    let confirmed = expectation(description: "confirm credential")
    let terminal = expectation(description: "setup worker drained")
    let cancelled = expectation(description: "exact cancellation cleanup")
    var pad: IOSCredentialPrompt!
    var replies = 0
    let committer = IOSMultiWalletRecoveryCommitter(store: store, storageOwner: owner,
      worker: worker, preserveLockedAddition: true, presentPIN: { purpose, feedback, method, completion in
        pad = IOSCredentialPrompt(purpose: purpose, feedback: feedback,
          credentialMethod: method, completion: completion)
        pad.testPhaseChanged = { phase, _ in if phase == .confirm { confirmed.fulfill() } }
        _ = try CredentialProtocolTestClient.forPrompt(pad)
        shown.fulfill()
        return pad
      })
    onMain {
      committer.beginSetup { result in
        XCTAssertEqual(result.failure, .cancelled)
        replies += 1; terminal.fulfill()
      }
    }
    wait(for: [shown], timeout: 2)
    onMain { enterProtocolPIN([6, 5, 4, 3, 2, 1], in: pad) }
    wait(for: [confirmed], timeout: 2)
    onMain {
      enterProtocolPIN([6, 5, 4, 3, 2, 1], in: pad)
      // Hold the main queue until authorization has returned and queued delivery.
      if returnedBeforeCancel { worker.sync {} }
      committer.cancelSetup { result in
        XCTAssertNil(result.failure)
        replies += 1; cancelled.fulfill()
      }
      XCTAssertEqual(replies, 0, "Cancellation must join the actual worker")
      self.expectRemovalBlocked(gate, by: .busy)
    }
    if !returnedBeforeCancel { release.signal() }
    wait(for: [terminal, cancelled], timeout: 8)
    XCTAssertEqual(replies, 2)
    XCTAssertFalse(gate.hasCleanupFault)
    owner.close()
    try gate.reserveRemoval().close()
    try store.renewAdditionRecovery(attempt)
    XCTAssertThrowsError(try store.selectedPresentation())
    XCTAssertEqual(try store.claimAdditionRecovery().count, 8)
  }

  func testCancelledSetupWaitsForFailingPINWorkerAndKeepsItsFailure() throws {
    let gate = IOSVaultStorageGate(), owner = try gate.reserveOwner()
    defer { owner.close() }
    let worker = DispatchQueue(label: "cancelled-failing-setup-pin")
    let release = DispatchSemaphore(value: 0)
    let entered = expectation(description: "PIN worker running")
    let shown = expectation(description: "set credential")
    let confirmed = expectation(description: "confirm credential")
    let terminal = expectation(description: "actual worker failure")
    let cancelled = expectation(description: "cleanup after worker")
    var pad: IOSCredentialPrompt!, cleanups = 0, replies = 0
    let committer = IOSMultiWalletRecoveryCommitter(storageOwner: owner, worker: worker,
      presentPIN: { purpose, feedback, method, completion in
        pad = IOSCredentialPrompt(purpose: purpose, feedback: feedback,
          credentialMethod: method, completion: completion)
        pad.testPhaseChanged = { phase, _ in if phase == .confirm { confirmed.fulfill() } }
        _ = try CredentialProtocolTestClient.forPrompt(pad)
        shown.fulfill(); return pad
      }, authorizePIN: { _, _ in
        entered.fulfill()
        XCTAssertEqual(release.wait(timeout: .now() + 8), .success)
        throw IOSVaultFailure.unavailable
      }, prepareStore: {}, commitAuthorized: { _, _, _, _, _ in
        XCTFail("A failed PIN check cannot publish"); throw IOSVaultFailure.storage
      }, cleanupLock: { cleanups += 1 })
    onMain {
      committer.beginSetup { result in
        XCTAssertEqual(result.failure, .unavailable)
        replies += 1; terminal.fulfill()
      }
    }
    wait(for: [shown], timeout: 2)
    onMain { enterProtocolPIN([6, 5, 4, 3, 2, 1], in: pad) }
    wait(for: [confirmed], timeout: 2)
    onMain { enterProtocolPIN([6, 5, 4, 3, 2, 1], in: pad) }
    wait(for: [entered], timeout: 2)
    onMain {
      committer.cancelSetup { result in
        XCTAssertNil(result.failure); replies += 1; cancelled.fulfill()
      }
      XCTAssertEqual(replies, 0); XCTAssertEqual(cleanups, 0)
      self.expectRemovalBlocked(gate, by: .busy)
    }
    release.signal()
    wait(for: [terminal, cancelled], timeout: 8)
    XCTAssertEqual(replies, 2); XCTAssertEqual(cleanups, 1)
    XCTAssertFalse(gate.hasCleanupFault)
    owner.close(); try gate.reserveRemoval().close()
  }

  func testRecoveryCancelBiometricRetirementFailureFaultsOwnerAndEveryReply() throws {
    var identityBytes = Data([IOSWalletCredentialMethod.pin.rawValue])
    identityBytes.append(contentsOf: (32..<48).map(UInt8.init))
    let identity = try identityBytes.withUnsafeBytes {
      try IOSWalletCredentialIdentity($0.bindMemory(to: UInt8.self))
    }
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    let worker = DispatchQueue(label: "recovery-biometric-cleanup-failure")
    let entered = expectation(description: "draft addition entered")
    let shown = expectation(description: "credential-first Set presented")
    let confirmed = expectation(description: "credential-first Confirm presented")
    let release = DispatchSemaphore(value: 0)
    let terminal = expectation(description: "terminal storage failure")
    let cancelled = expectation(description: "cancel cleanup storage failure")
    var retirements: [IOSWalletCredentialIdentity] = []
    var pad: IOSCredentialPrompt!
    var window: UIWindow!
    var previous: UIWindow?
    let presenter = UIViewController()
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      window = UIWindow(windowScene: scene)
      window.rootViewController = presenter
      window.makeKeyAndVisible()
    }
    defer { onMain { window.isHidden = true; previous?.makeKey() } }
    let committer = IOSMultiWalletRecoveryCommitter(
      storageOwner: owner,
      worker: worker,
      presentPIN: { purpose, feedback, method, completion in
        pad = IOSCredentialPrompt(purpose: purpose, feedback: feedback,
          credentialMethod: method, completion: completion)
        pad.testPhaseChanged = { phase, _ in if phase == .confirm { confirmed.fulfill() } }
        _ = try CredentialProtocolTestClient.forPrompt(pad)
        shown.fulfill()
        return pad
      },
      authorizePIN: { pin, current in
        XCTAssertTrue(current())
        try pin.withBytes { XCTAssertEqual($0.count, 6) }
        return IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0,
          continuation: Data(repeating: 7, count: 32))
      },
      prepareStore: {},
      commitAuthorized: { authorization, _, _, _, current in
        XCTAssertEqual(authorization, Data(repeating: 7, count: 32))
        entered.fulfill()
        XCTAssertEqual(release.wait(timeout: .now() + 8), .success)
        XCTAssertFalse(current())
        throw IOSVaultFailure.cancelled
      },
      cleanupLock: {},
      stagedBiometricIdentity: identity,
      retireBiometricEnrollment: {
        retirements.append($0)
        throw IOSVaultFailure.storage
      })
    var token = VaultNativeToken()
    withUnsafeMutableBytes(of: &token) { $0[0] = 1 }

    onMain {
      committer.beginSetup { result in
        if case .failure(let failure) = result { XCTFail("Unexpected setup failure: \(failure)"); return }
        XCTAssertEqual(pad.testPurpose, .confirm)
        XCTAssertTrue(committer.completeRestoredDraft(
          token: token, deadline: IOSMonotonicClock.now() + 30
        ) { result in
          XCTAssertEqual(result.failure, .storage)
          terminal.fulfill()
        })
      }
    }
    wait(for: [shown], timeout: 2)
    onMain { enterProtocolPIN([1, 2, 3, 4, 5, 6], in: pad) }
    wait(for: [confirmed], timeout: 2)
    onMain { enterProtocolPIN([1, 2, 3, 4, 5, 6], in: pad) }
    wait(for: [entered], timeout: 8)
    onMain {
      committer.cancelRecovery { result in
        XCTAssertEqual(result.failure, .storage)
        cancelled.fulfill()
      }
    }
    release.signal()
    wait(for: [terminal, cancelled], timeout: 8)
    let repeatedCancel = expectation(description: "closed cleanup remains storage failure")
    onMain {
      committer.cancelRecovery { result in
        XCTAssertEqual(result.failure, .storage)
        repeatedCancel.fulfill()
      }
    }
    wait(for: [repeatedCancel], timeout: 2)
    XCTAssertEqual(retirements, [identity])
    XCTAssertTrue(gate.hasCleanupFault)
    XCTAssertThrowsError(try gate.reserveRemoval()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .storage)
    }
    owner.close()
  }

  func testInventoryCleanupFaultWinsAtDeliveryAfterObservationAdmission() throws {
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate)
    let entered = expectation(description: "inventory observation admitted")
    let replied = expectation(description: "cleanup fault delivered")
    let release = DispatchSemaphore(value: 0)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission, testInventory: {
      entered.fulfill()
      XCTAssertEqual(release.wait(timeout: .now() + 8), .success)
      return .empty
    })
    let messenger = NativeBridgeTestMessenger()
    let faultSource = try gate.acquireObservation()
    onMain {
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      messenger.call("vaultInventory", arguments: nil) { value in
        let error = value as? FlutterError
        XCTAssertEqual(error?.code, "vault_storage")
        XCTAssertEqual(error?.message, "Custody cleanup was not confirmed.")
        XCTAssertNil(error?.details)
        XCTAssertFalse(value is [String: Any], "Cleanup fault published an inventory map")
        replied.fulfill()
      }
    }

    wait(for: [entered], timeout: 8)
    faultSource.block()
    faultSource.close()
    release.signal()
    wait(for: [replied], timeout: 8)
    XCTAssertTrue(coordinator.hasCleanupFault)
  }

  func testSetupFlowSetBackRetainsAdmissionUntilExactCancellation() throws {
    try checkSetupFlowPublicOwner(background: false)
  }

  func testSetupFlowPasswordSetBackRetainsAdmissionUntilExactCancellation() throws {
    try checkSetupFlowPublicOwner(background: false, initialMethod: .password)
  }

  func testSetupFlowActualBackgroundRetiresPublicOwner() throws {
    try checkSetupFlowPublicOwner(background: true)
  }

  func testSetupIdleBackupBackgroundDeliversExactTermination() throws {
    try checkSetupCreatePublicIntroduction(interruptBackup: true)
  }

  func testSetupCreateCredentialsReturnDetachedPublicIntroductionBeforeWordReveal() throws {
    try checkSetupCreatePublicIntroduction(interruptBackup: false)
  }
  func testTransientCoverResumesCreatedWordsWithFreshOneUseDisplayAndSameParent() throws {
    try checkSetupCreatePublicIntroduction(interruptBackup: false, transientResume: "words")
  }
  func testResumedWordsReadBeforeReadyReproducesCoverHeldRejection() throws {
    try checkSetupCreatePublicIntroduction(interruptBackup: false, transientResume: "wordsHeld")
  }
  func testResumedQuizReadBeforeReadyReproducesCoverHeldRejection() throws {
    try checkSetupCreatePublicIntroduction(interruptBackup: false, transientResume: "quizHeld")
  }
  func testTransientCoverDuringBackupIntroductionKeepsCreatedWordsUntilReveal() throws {
    try checkSetupCreatePublicIntroduction(interruptBackup: false, transientResume: "introduction")
  }
  func testTransientCoverResumesQuizAfterAcceptedAnswerWithoutReplayingIt() throws {
    try checkSetupCreatePublicIntroduction(interruptBackup: false, transientResume: "quizAnswer")
  }
  func testQueuedQuizActionsAfterTransientCoverRejectOnlyExactSuspendedFrameAsInactive() throws {
    try checkSetupCreatePublicIntroduction(interruptBackup: false, transientResume: "quizUnanswered")
  }

  func testGlobalCoverCaptureRetiresCreatedWordBorrowAndExactSetupParentWithoutQuiz() throws {
    try checkSetupCreatePublicIntroduction(interruptBackup: false, captureWords: true)
  }
  func testQuizCoverInWordsReleaseGapCancelsExactParentWithoutNativeMount() throws {
    try checkSetupCreatePublicIntroduction(interruptBackup: false, quizInterruption: "captureGap")
  }
  func testQuizTransientInactiveCoverCancelsOpenReadWithFlutterStalled() throws {
    try checkSetupCreatePublicIntroduction(interruptBackup: false, quizInterruption: "inactiveRead")
  }
  func testScreenshotKeepsSetupAndPINEntryWithConfirmedShieldAndOtherwiseNamesScreenshot() throws {
    let (store, _, directory) = try actualMultiWalletStore(installWallet: false)
    defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      window = UIWindow(windowScene: scene); presenter = UIViewController()
      window.rootViewController = presenter; window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer { onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() } }
    let id = String(repeating: "e", count: 64)
    let begun = try XCTUnwrap(bridgeCall(messenger, "beginSetupFlow", ["version": 1, "id": id,
      "mode": "create", "profile": "ios-keychain-device-passcode"]) as? [String: Any])
    let owner: [String: Any] = ["version": 1, "id": id, "generation": try XCTUnwrap(begun["generation"])]
    let sceneDelegate = onMainValue { SceneDelegate() }
    var confirmed = true
    var blocked = 0
    var receipt: [String: Any]?
    let terminated = expectation(description: "Unconfirmed shield retires setup PIN entry")
    onMain {
      sceneDelegate.testNativeBridge = bridge
      sceneDelegate.testScreenshotShieldConfirmed = { confirmed }
      bridge.screenshotShieldConfirmed = { confirmed }
      bridge.testScreenshotBlocked = { blocked += 1 }
      messenger.call("awaitSetupTermination", arguments: owner) {
        receipt = $0 as? [String: Any]; terminated.fulfill()
      }
      XCTAssertTrue(bridge.hasPrivatePresentation)
      sceneDelegate.testScreenshotTaken()
      XCTAssertEqual(blocked, 1)
    }
    onMain { XCTAssertNil(receipt, "A confirmed shield keeps the public setup step") }
    onMain {
      messenger.call("continueSetupFlow", arguments: owner.merging([
        "revision": 1, "method": "pin", "useBiometrics": false
      ]) { _, new in new }) { _ in }
    }
    waitForWalletPIN(in: presenter)
    onMain {
      let prompt = bridge.testCredentialPrompt
      XCTAssertNotNil(prompt)
      sceneDelegate.testScreenshotTaken()
      XCTAssertEqual(blocked, 2)
      XCTAssertTrue(prompt?.isCurrent == true, "A confirmed shield keeps PIN entry")
      XCTAssertTrue(bridge.testCredentialPrompt === prompt)
    }
    onMain { XCTAssertNil(receipt, "A confirmed shield keeps setup during PIN entry") }
    onMain {
      confirmed = false
      sceneDelegate.testScreenshotTaken()
    }
    wait(for: [terminated], timeout: 8)
    XCTAssertEqual(blocked, 2)
    XCTAssertEqual(receipt?["phase"] as? String, "failed")
    XCTAssertEqual(receipt?["code"] as? String, "vault_screenshot_taken")
  }

  func testQuizScreenshotExposureDuringFeedbackPreservesCauseThroughNativeDrain() throws {
    try checkSetupCreatePublicIntroduction(interruptBackup: false, quizInterruption: "exposureFeedback")
  }

  func testQuizReadUnavailablePreservesParentCauseThroughNativeDrain() throws {
    try checkSetupCreatePublicIntroduction(interruptBackup: false, quizReadFailure: .unavailable)
  }

  func testQuizReadNativeFailurePreservesParentCauseThroughNativeDrain() throws {
    try checkSetupCreatePublicIntroduction(interruptBackup: false, quizReadFailure: .native)
  }

  func testGraceBackgroundTaskWaitsForBlockedSetupRecoveryCleanupReceipt() throws {
    let (store, _, directory) = try actualMultiWalletStore(installWallet: false)
    defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    let context = try privacyWindow(bridge, messenger)
    defer { onMain { context.close() } }
    let presenter = context.root
    let preferences = FileManager.default.temporaryDirectory
      .appendingPathComponent("grace-recovery-task-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: preferences) }
    let id = String(repeating: "d", count: 64)
    let begun = try XCTUnwrap(bridgeCall(messenger, "beginSetupFlow", ["version": 1, "id": id,
      "mode": "create", "profile": "ios-keychain-device-passcode"]) as? [String: Any])
    let owner: [String: Any] = ["version": 1, "id": id, "generation": try XCTUnwrap(begun["generation"])]
    let introduction = expectation(description: "setup reaches its retained recovery owner")
    onMain {
      messenger.call("continueSetupFlow", arguments: owner.merging([
        "revision": 1, "method": "pin", "useBiometrics": false,
      ]) { _, new in new }) { _ in introduction.fulfill() }
    }
    waitForWalletPIN(in: presenter)
    onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: presenter) }
    let confirming = expectation(for: NSPredicate { _, _ in
      self.onMainValue { self.presentedWalletPIN(in: presenter)?.testPurpose == .confirm }
    }, evaluatedWith: presenter)
    wait(for: [confirming], timeout: 8)
    onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: presenter) }
    wait(for: [introduction], timeout: 12)
    XCTAssertTrue(onMainValue { bridge.testRecoveryAdmissionIsBusy })

    var ends = 0
    var recoveryBusyAtEnd: Bool?
    let taskEnded = expectation(description: "background task ends after the recovery receipt")
    let workerHeld = expectation(description: "recovery cleanup worker is blocked")
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    try onMain {
      let store = IOSVaultPresentationStore(directory: preferences)
      try store.writeAutoLockDelay(30)
      bridge.testAutoLockStore = store
      bridge.testProtectedDataAvailable = { true }
      bridge.testAllScenesBackground = { true }
      bridge.testBeginBackgroundTask = { _ in UIBackgroundTaskIdentifier(rawValue: 43) }
      bridge.testEndBackgroundTask = { _ in
        ends += 1
        recoveryBusyAtEnd = bridge.testRecoveryAdmissionIsBusy
        taskEnded.fulfill()
      }
      // Hold the shared Rust worker so recovery cleanup queues behind it.
      bridge.testEnqueueRustWork { workerHeld.fulfill(); _ = release.wait(timeout: .now() + 8) }
      bridge.didEnterBackground()
    }
    wait(for: [workerHeld], timeout: 2)
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    XCTAssertEqual(ends, 0, "Grace has no Lock in flight; the blocked recovery cleanup holds the task")
    release.signal()
    wait(for: [taskEnded], timeout: 8)
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    XCTAssertEqual(ends, 1)
    XCTAssertEqual(recoveryBusyAtEnd, false, "The task ends only after the recovery owner's receipt")
    onMain { bridge.didBecomeActive() }
  }

  private func checkSetupCreatePublicIntroduction(interruptBackup: Bool, captureWords: Bool = false,
                                                quizInterruption: String? = nil,
                                                quizReadFailure: IOSVaultFailure? = nil,
                                                transientResume: String? = nil) throws {
    // Like preparedBridgePhrase, join the real test host before binding the
    // process-global Rust privacy owner; a cold attach supersedes this fixture.
    let attached = expectation(for: NSPredicate { _, _ in
      self.onMainValue { NativeBridge.shared.testPrivacyPeerAttached }
    }, evaluatedWith: nil)
    wait(for: [attached], timeout: 8)
    guard onMainValue({ NativeBridge.shared.testPrivacyPeerAttached }) else { throw IOSVaultFailure.inactive }
    let bound = expectation(description: "setup fixture joins application privacyAttach main turn")
    DispatchQueue.main.async { bound.fulfill() }
    wait(for: [bound], timeout: 8)
    let (store, _, directory) = try actualMultiWalletStore(installWallet: false)
    defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      window = UIWindow(windowScene: scene); presenter = UIViewController()
      window.rootViewController = presenter; window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer { onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() } }
    let id = String(repeating: "d", count: 64)
    let begun = try XCTUnwrap(bridgeCall(messenger, "beginSetupFlow", ["version": 1, "id": id,
      "mode": "create", "profile": "ios-keychain-device-passcode"]) as? [String: Any])
    let owner: [String: Any] = ["version": 1, "id": id, "generation": try XCTUnwrap(begun["generation"])]
    let first = owner.merging(["revision": 1]) { _, new in new }
    let introduction = expectation(description: "Native credentials return a detached word-free introduction")
    var snapshot: [String: Any]?
    onMain {
      messenger.call("continueSetupFlow", arguments: first.merging([
        "method": "pin", "useBiometrics": false
      ]) { _, new in new }) { snapshot = $0 as? [String: Any]; introduction.fulfill() }
    }
    waitForWalletPIN(in: presenter)
    let recovery = try XCTUnwrap(onMainValue { bridge.testRecoveryOwner })
    onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: presenter) }
    let confirming = expectation(for: NSPredicate { _, _ in
      self.onMainValue { self.presentedWalletPIN(in: presenter)?.testPurpose == .confirm }
    }, evaluatedWith: presenter)
    wait(for: [confirming], timeout: 8)
    onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: presenter) }
    wait(for: [introduction], timeout: 12)
    XCTAssertEqual(snapshot?["phase"] as? String, "backupIntroduction")
    XCTAssertEqual(Set(snapshot?.keys.map { $0 } ?? []),
      ["version", "id", "generation", "revision", "phase"])
    XCTAssertEqual((snapshot?["revision"] as? NSNumber)?.int64Value, 3)
    onMain {
      XCTAssertNil(presenter.presentedViewController); XCTAssertTrue(recovery.testPublicBackupDetached)
      XCTAssertFalse(presenter.view.accessibilityElementsHidden)
      XCTAssertFalse(window.subviews.contains { $0.accessibilityIdentifier == "vault.native.setup_frame_cover" })
    }
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    let released = expectation(for: NSPredicate { _, _ in
      self.onMainValue { bridge.testCredentialPrompt == nil }
    }, evaluatedWith: nil)
    wait(for: [released], timeout: 2)
    onMain { XCTAssertFalse(presenter.view.accessibilityElementsHidden) }
    if transientResume == "introduction" {
      onMain {
        messenger.automaticPrivacyReady = false
        bridge.willResignActive()
        XCTAssertTrue(bridge.requiresPrivacyCover)
        bridge.didBecomeActive()
        messenger.automaticPrivacyReady = true
        NativeBridgeTestMessenger.resumeReadiness(for: bridge)
        XCTAssertFalse(bridge.requiresPrivacyCover)
      }
    }
    if interruptBackup {
      let terminated = expectation(description: "Idle acknowledged Backup receives exact terminal delivery")
      var receipt: [String: Any]?
      onMain {
        messenger.call("awaitSetupTermination", arguments: owner) {
          receipt = $0 as? [String: Any]; terminated.fulfill()
        }
        bridge.resetSensitiveState()
      }
      wait(for: [terminated], timeout: 8)
      XCTAssertEqual(receipt?["id"] as? String, id)
      XCTAssertEqual((receipt?["generation"] as? NSNumber)?.int64Value,
        (begun["generation"] as? NSNumber)?.int64Value)
      XCTAssertEqual((receipt?["revision"] as? NSNumber)?.int64Value, 4)
      XCTAssertEqual(receipt?["phase"] as? String, "failed")
      XCTAssertEqual(receipt?["code"] as? String, "vault_recovery_interrupted")
      XCTAssertFalse(coordinator.hasCleanupFault)
      let removal = try coordinator.storageGate.reserveRemoval(); removal.close()
      return
    }
    let publicFrame = owner.merging(["revision": 3]) { _, new in new }
    let wordsReady = expectation(description: "Same draft permits a bounded Dart word read")
    var wordSnapshot: [String: Any]?
    onMain {
      messenger.call("continueSetupFlow", arguments: publicFrame.merging(["action": "revealWords"]) { _, new in new }) {
        wordSnapshot = $0 as? [String: Any]; wordsReady.fulfill()
      }
    }
    wait(for: [wordsReady], timeout: 8)
    XCTAssertEqual(wordSnapshot?["phase"] as? String, "wordsReady")
    let wordFields = owner.merging(["revision": 4]) { _, new in new }
    let read = expectation(description: "Created draft returns 24 bounded words")
    let observed = expectation(description: "W retires before explicit native Q")
    onMain {
      XCTAssertNil(presenter.presentedViewController)
      XCTAssertTrue(recovery.testPublicBackupDetached)
      messenger.wordCall("wordDisplay.setup.awaitTerminal", arguments: wordFields) { value in
        XCTAssertEqual((value as? [String: Any])?["reason"] as? String,
          captureWords ? "capture" : ["words", "wordsHeld"].contains(transientResume) ? "suspended" : "continued")
        XCTAssertEqual((value as? [String: Any])?["cleanup"] as? String, "settled")
        observed.fulfill()
      }
      messenger.wordCall("wordDisplay.setup.consume", arguments: wordFields) { value in
        var result = value as? [String: Any]
        XCTAssertEqual(result?["status"] as? String, "words")
        XCTAssertEqual((result?["words"] as? [String])?.count, 24)
        result?.removeAll(); read.fulfill()
      }
    }
    wait(for: [read], timeout: 8)
    if transientResume == "words" || transientResume == "wordsHeld" {
      let ended = expectation(description: "Resumed setup still needs exact cancellation cleanup")
      let freshEnded = expectation(description: "Fresh one-use words borrow closes")
      var parentTerminal = false
      let ticket = try XCTUnwrap(coordinator.storageGate.currentOwner?.privateWork?.ticket)
      onMain {
        messenger.call("awaitSetupTermination", arguments: owner) { _ in parentTerminal = true; ended.fulfill() }
        messenger.automaticPrivacyReady = false
        bridge.willResignActive()
        XCTAssertEqual(vault_work_retirement(ticket), 0)
        XCTAssertTrue(bridge.requiresPrivacyCover)
        bridge.didBecomeActive()
      }
      wait(for: [observed], timeout: 8)
      XCTAssertFalse(parentTerminal)
      let fresh = try XCTUnwrap(bridgeCall(messenger, "continueSetupFlow",
        wordFields.merging(["action": "resumeDisplay"]) { _, new in new }) as? [String: Any])
      XCTAssertEqual(fresh["phase"] as? String, "wordsReady")
      XCTAssertEqual((fresh["generation"] as? NSNumber)?.int64Value, (begun["generation"] as? NSNumber)?.int64Value)
      XCTAssertGreaterThan((fresh["revision"] as? NSNumber)?.int64Value ?? 0, 4)
      let fields = owner.merging(["revision": try XCTUnwrap(fresh["revision"])]) { _, new in new }
      let freshRead = expectation(description: "Fresh native word borrow follows visual release")
      onMain {
        if transientResume == "wordsHeld" {
          XCTAssertTrue(bridge.requiresPrivacyCover)
          messenger.wordCall("wordDisplay.setup.consume", arguments: fields) { value in
            XCTAssertEqual((value as? [String: Any])?["code"] as? String, "inactive")
            XCTAssertNil((value as? [String: Any])?["words"])
          }
        }
        messenger.automaticPrivacyReady = true
        if transientResume == "wordsHeld", let tuple = messenger.privacyTuple {
          XCTAssertEqual(messenger.privacyReady(tuple)?["status"] as? String, "released")
        } else { NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
        XCTAssertFalse(bridge.requiresPrivacyCover)
        messenger.wordCall("wordDisplay.setup.consume", arguments: wordFields) { value in
          XCTAssertEqual((value as? [String: Any])?["code"] as? String, "staleRead")
        }
        messenger.wordCall("wordDisplay.setup.awaitTerminal", arguments: fields) { value in
          XCTAssertEqual((value as? [String: Any])?["cleanup"] as? String, "settled")
          freshEnded.fulfill()
        }
        messenger.wordCall("wordDisplay.setup.consume", arguments: fields) { value in
          var result = value as? [String: Any]
          XCTAssertEqual(result?["status"] as? String, "words")
          XCTAssertEqual((result?["words"] as? [String])?.count, 24)
          result?.removeAll(); freshRead.fulfill()
        }
      }
      wait(for: [freshRead], timeout: 8)
      _ = bridgeCall(messenger, "cancelSetupFlow", owner)
      wait(for: [ended, freshEnded], timeout: 8)
      XCTAssertFalse(coordinator.hasCleanupFault)
      XCTAssertNoThrow(try coordinator.storageGate.reserveRemoval().close())
      return
    }
    if captureWords {
      let terminated = expectation(description: "Captured W drains its exact Setup draft")
      var terminal: [String: Any]?
      onMain {
        messenger.call("awaitSetupTermination", arguments: owner) {
          terminal = $0 as? [String: Any]; terminated.fulfill()
        }
        messenger.automaticPrivacyReady = false
        bridge.wordDisplayWillCover(reason: "capture")
        IOSScanPreviewHost.installPrivacyCover(in: window)
        bridge.wordDisplayDidCover()
        XCTAssertTrue(bridge.requiresPrivacyCover)
        XCTAssertNil(presenter.presentedViewController)
      }
      wait(for: [observed, terminated], timeout: 8)
      XCTAssertEqual(terminal?["phase"] as? String, "failed")
      XCTAssertEqual(terminal?["code"] as? String, "vault_screen_capture_active")
      XCTAssertFalse(bridge.hasDeliveredWordDisplay)
      XCTAssertFalse(coordinator.hasCleanupFault)
      XCTAssertNoThrow(try coordinator.storageGate.reserveRemoval().close())
      onMain {
        XCTAssertFalse(bridge.testCredentialInputIsActive)
        XCTAssertNil(presenter.presentedViewController)
        XCTAssertTrue(bridge.requiresPrivacyCover)
      }
      return
    }
    let parentEnded = expectation(description: "Q parent waits for actual cancellation cleanup")
    var parentResult: [String: Any]?
    onMain {
      messenger.call("awaitSetupTermination", arguments: owner) {
        parentResult = $0 as? [String: Any]; parentEnded.fulfill()
      }
    }
    let retired = expectation(description: "Explicit W advance starts no Q")
    onMain {
      messenger.wordCall("wordDisplay.setup.advance", arguments: wordFields) {
        let value = $0 as? [String: Any]
        XCTAssertEqual(value?["status"] as? String, "retired")
        XCTAssertEqual(value?["cleanup"] as? String, "settled")
        retired.fulfill()
      }
    }
    wait(for: [observed, retired], timeout: 8)
    XCTAssertTrue(onMainValue { bridge.hasDeliveredWordDisplay }, "The parent scope covers the W-to-Q gap")
    func interruptQuiz(_ reason: String) {
      onMain {
        messenger.automaticPrivacyReady = false
        bridge.wordDisplayWillCover(reason: reason)
        IOSScanPreviewHost.installPrivacyCover(in: window)
        bridge.wordDisplayDidCover()
      }
      wait(for: [parentEnded], timeout: 8)
      let cause = reason == "interrupted" ? "interrupted" : reason
      XCTAssertEqual(parentResult?["quizEnd"] as? String, cause)
      XCTAssertEqual(parentResult?["cleanup"] as? String, "settled")
      XCTAssertEqual(parentResult?["code"] as? String, reason == "capture" ? "vault_screen_capture_active" :
        reason == "exposure" ? "vault_recovery_screenshot_exposure" : "vault_recovery_interrupted")
      XCTAssertFalse(coordinator.hasCleanupFault)
      XCTAssertNoThrow(try coordinator.storageGate.reserveRemoval().close())
      onMain {
        XCTAssertNil(presenter.presentedViewController); XCTAssertTrue(recovery.testPublicBackupDetached)
        XCTAssertTrue(bridge.requiresPrivacyCover)
        XCTAssertFalse(bridge.hasDeliveredWordDisplay)
      }
    }
    if quizInterruption == "captureGap" { interruptQuiz("capture"); return }
    let quizReady = expectation(description: "Explicit beginQuiz promptly returns a public quizReady frame")
    var quizResult: [String: Any]?
    onMain {
      messenger.call("continueSetupFlow", arguments: wordFields.merging(["action": "beginQuiz"]) { _, new in new }) {
        quizResult = $0 as? [String: Any]; quizReady.fulfill()
      }
    }
    wait(for: [quizReady], timeout: 8)
    let frame = try XCTUnwrap(quizResult)
    XCTAssertEqual(frame["phase"] as? String, "quizReady")
    XCTAssertEqual(frame["round"] as? Int, 1)
    XCTAssertEqual(frame["triesLeft"] as? Int, 3)
    XCTAssertEqual(Set(frame.keys), ["version", "id", "generation", "revision", "phase", "round", "triesLeft"])
    onMain {
      XCTAssertNil(presenter.presentedViewController); XCTAssertTrue(recovery.testPublicBackupDetached)
    }
    let readFields = owner.merging(["revision": try XCTUnwrap(frame["revision"]), "round": 1]) { _, new in new }
    func quizCall(_ name: String, _ fields: [String: Any]) -> [String: Any]? {
      let done = expectation(description: "Bounded quiz exchange")
      var response: [String: Any]?
      onMain { messenger.wordCall(name, arguments: fields) { response = $0 as? [String: Any]; done.fulfill() } }
      wait(for: [done], timeout: 8)
      return response
    }
    if let quizReadFailure {
      onMain { recovery.testQuizDisplayFailure = quizReadFailure }
      let failed = try XCTUnwrap(quizCall("wordDisplay.setup.advance", readFields))
      XCTAssertEqual(failed["status"] as? String, "failed")
      XCTAssertEqual(failed["code"] as? String, "unavailable")
      wait(for: [parentEnded], timeout: 8)
      XCTAssertEqual(parentResult?["quizEnd"] as? String, "unavailable")
      XCTAssertEqual(parentResult?["code"] as? String, "vault_unavailable")
      XCTAssertEqual(parentResult?["cleanup"] as? String, "settled")
      XCTAssertFalse(coordinator.hasCleanupFault)
      XCTAssertNoThrow(try coordinator.storageGate.reserveRemoval().close())
      return
    }
    var choices = try XCTUnwrap(quizCall("wordDisplay.setup.advance", readFields))
    XCTAssertEqual(choices["status"] as? String, "choices")
    XCTAssertEqual((choices["choices"] as? [String])?.count, 5)
    if transientResume == "quizAnswer" || transientResume == "quizUnanswered" || transientResume == "quizHeld" {
      let priorOptions = Set((choices["choices"] as? [String]) ?? [])
      choices.removeAll()
      var expectedRound = 1, tries = 3
      if transientResume == "quizAnswer" {
        let answered = try XCTUnwrap(quizCall("quizDisplay.setup.choose",
          readFields.merging(["slot": 1]) { _, new in new }))
        expectedRound = answered["feedback"] as? String == "correct" ? 2 : 1
        tries = try XCTUnwrap(answered["triesLeft"] as? Int)
      }
      let ticket = try XCTUnwrap(coordinator.storageGate.currentOwner?.privateWork?.ticket)
      onMain {
        messenger.automaticPrivacyReady = false
        bridge.willResignActive()
        XCTAssertEqual(vault_work_retirement(ticket), 0)
        XCTAssertTrue(bridge.requiresPrivacyCover)
        bridge.didBecomeActive()
      }
      XCTAssertNil(parentResult)
      for method in ["quizDisplay.setup.choose", "wordDisplay.setup.advance"] {
        let fields = method == "quizDisplay.setup.choose" ? readFields.merging(["slot": 1]) { _, new in new } : readFields
        XCTAssertEqual(quizCall(method, fields)?["code"] as? String, "inactive")
        for foreign: [String: Any] in [
          fields.merging(["id": String(repeating: "b", count: 64)]) { _, new in new },
          fields.merging(["generation": (try XCTUnwrap(fields["generation"] as? NSNumber)).int64Value + 1]) { _, new in new },
          fields.merging(["revision": (try XCTUnwrap(fields["revision"] as? NSNumber)).int64Value - 1]) { _, new in new },
          fields.merging(["round": 2]) { _, new in new }
        ] {
          XCTAssertEqual(quizCall(method, foreign)?["code"] as? String, "staleRead")
        }
      }
      let fresh = try XCTUnwrap(bridgeCall(messenger, "continueSetupFlow",
        owner.merging(["revision": try XCTUnwrap(frame["revision"]), "action": "resumeDisplay"]) { _, new in new }) as? [String: Any])
      XCTAssertEqual(fresh["phase"] as? String, "quizReady")
      XCTAssertEqual(fresh["round"] as? Int, expectedRound)
      XCTAssertEqual(fresh["triesLeft"] as? Int, tries)
      XCTAssertGreaterThan((fresh["revision"] as? NSNumber)?.int64Value ?? 0,
        (frame["revision"] as? NSNumber)?.int64Value ?? 0)
      let fields = owner.merging(["revision": try XCTUnwrap(fresh["revision"]), "round": expectedRound]) { _, new in new }
      if transientResume == "quizHeld" {
        XCTAssertTrue(onMainValue { bridge.requiresPrivacyCover })
        let early = quizCall("wordDisplay.setup.advance", fields)
        XCTAssertEqual(early?["code"] as? String, "inactive")
        XCTAssertNil(early?["choices"])
      }
      onMain {
        messenger.automaticPrivacyReady = true
        if transientResume == "quizHeld", let tuple = messenger.privacyTuple {
          XCTAssertEqual(messenger.privacyReady(tuple)?["status"] as? String, "released")
        } else { NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
        XCTAssertFalse(bridge.requiresPrivacyCover)
      }
      XCTAssertEqual(quizCall("quizDisplay.setup.choose", readFields.merging(["slot": 1]) { _, new in new })?["code"] as? String, "staleRead")
      var next = try XCTUnwrap(quizCall("wordDisplay.setup.advance", fields))
      XCTAssertEqual(next["status"] as? String, "choices")
      if expectedRound == 1 {
        XCTAssertTrue(Set((next["choices"] as? [String]) ?? []) == priorOptions)
      }
      next.removeAll()
      _ = bridgeCall(messenger, "cancelSetupFlow", owner)
      wait(for: [parentEnded], timeout: 8)
      XCTAssertFalse(coordinator.hasCleanupFault)
      XCTAssertNoThrow(try coordinator.storageGate.reserveRemoval().close())
      return
    }
    choices.removeAll()
    let malformed = quizCall("wordDisplay.setup.advance", readFields.merging(["unknown": true]) { _, new in new })
    XCTAssertEqual(malformed?["code"] as? String, "invalidRequest")
    XCTAssertEqual(malformed?["revision"] as? Int, readFields["revision"] as? Int)
    XCTAssertEqual(malformed?["round"] as? Int, 1)
    XCTAssertEqual(quizCall("wordDisplay.setup.advance", readFields.filter { $0.key != "round" })?["code"] as? String, "invalidRequest")
    if quizInterruption == "inactiveRead" { interruptQuiz("interrupted"); return }
    XCTAssertEqual(quizCall("wordDisplay.setup.advance", readFields)?["code"] as? String, "staleRead")
    XCTAssertEqual(quizCall("quizDisplay.setup.choose", readFields.merging(["slot": 0]) { _, new in new })?["code"] as? String, "invalidRequest")
    let answerFields = readFields.merging(["slot": 1]) { _, new in new }
    let answered = try XCTUnwrap(quizCall("quizDisplay.setup.choose", answerFields))
    XCTAssertEqual(answered["status"] as? String, "answered")
    XCTAssertTrue(["correct", "wrong"].contains(answered["feedback"] as? String ?? ""))
    XCTAssertEqual(answered["revision"] as? Int, frame["revision"] as? Int)
    XCTAssertEqual(quizCall("quizDisplay.setup.choose", answerFields)?["code"] as? String, "staleRead")
    XCTAssertEqual((bridgeCall(messenger, "readSetupFlow", owner) as? FlutterError)?.code, "vault_busy")
    XCTAssertNil(parentResult)
    if quizInterruption == "exposureFeedback" { interruptQuiz("exposure"); return }
    var successor = try XCTUnwrap(quizCall("wordDisplay.setup.advance", readFields))
    XCTAssertEqual(successor["status"] as? String, "choices")
    XCTAssertEqual((successor["choices"] as? [String])?.count, 5, "Retiring the old read must preserve the next native challenge")
    XCTAssertEqual(successor["revision"] as? Int, (frame["revision"] as? Int).map { $0 + 1 })
    XCTAssertEqual(successor["round"] as? Int, answered["feedback"] as? String == "correct" ? 2 : 1)
    XCTAssertEqual(successor["triesLeft"] as? Int, answered["triesLeft"] as? Int)
    successor.removeAll()
    XCTAssertEqual(quizCall("quizDisplay.setup.choose", answerFields)?["code"] as? String, "staleRead")
    let terminal = try XCTUnwrap(bridgeCall(messenger, "cancelSetupFlow", owner) as? [String: Any])
    wait(for: [parentEnded], timeout: 8)
    XCTAssertEqual(terminal["phase"] as? String, "cancelled")
    XCTAssertEqual(parentResult?["quizEnd"] as? String, "cancelled")
    XCTAssertEqual(parentResult?["cleanup"] as? String, "settled")
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  private func checkSetupFlowPublicOwner(background: Bool,
                                        initialMethod: IOSWalletCredentialMethod = .pin) throws {
    let (store, keychain, directory) = try actualMultiWalletStore(installWallet: false)
    defer {
      try? store.lockUntilSettled()
      try? FileManager.default.removeItem(at: directory)
    }
    let rootBefore = keychain.syntheticRecord()
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      window = UIWindow(windowScene: scene)
      presenter = UIViewController(); window.rootViewController = presenter; window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer { onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() } }
    let id = String(repeating: "9", count: 64)
    let begun = try XCTUnwrap(bridgeCall(messenger, "beginSetupFlow", ["version": 1, "id": id,
      "mode": "restore", "profile": "ios-keychain-device-passcode"]) as? [String: Any])
    let generation = try XCTUnwrap((begun["generation"] as? NSNumber)?.int64Value)
    let owner: [String: Any] = ["version": 1, "id": id, "generation": generation]
    XCTAssertEqual(begun["phase"] as? String, "lockChoice")
    XCTAssertEqual((begun["revision"] as? NSNumber)?.int64Value, 1)
    let setupTicket = try XCTUnwrap(coordinator.storageGate.currentOwner?.privateWork?.ticket)
    XCTAssertEqual(vault_work_retirement(setupTicket), 0,
      "Empty-store bootstrap Lock must precede real Rust setup admission")
    XCTAssertNotEqual(vault_work_pending() & (UInt32(1) << UInt32(VAULT_WORK_SETUP)), 0)
    onMain { XCTAssertNil(presenter.presentedViewController); XCTAssertTrue(bridge.hasPrivatePresentation) }
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    let terminated = expectation(description: "Exact setup termination is delivered without a pending Continue")
    var termination: [String: Any]?
    onMain {
      messenger.call("awaitSetupTermination", arguments: owner) {
        termination = $0 as? [String: Any]; terminated.fulfill()
      }
    }
    if background {
      let ack = owner.merging(["revision": Int64(1)]) { _, new in new }
      onMain { bridge.resetSensitiveState() }
      wait(for: [terminated], timeout: 8)
      XCTAssertEqual(termination?["id"] as? String, id)
      XCTAssertEqual((termination?["generation"] as? NSNumber)?.int64Value, generation)
      XCTAssertEqual(termination?["code"] as? String, "vault_recovery_interrupted")
      let terminal = try XCTUnwrap(bridgeCall(messenger, "cancelSetupFlow", owner) as? [String: Any])
      XCTAssertEqual(terminal["phase"] as? String, "failed")
      XCTAssertEqual(terminal["code"] as? String, "vault_recovery_interrupted")
    } else {
      let otherMethod: IOSWalletCredentialMethod = initialMethod == .pin ? .password : .pin
      var revision: Int64 = 1
      var recovery: IOSRecoveryOwner?
      for method in [initialMethod, otherMethod, initialMethod, otherMethod] {
        let returned = expectation(description: "The exact setup owner returns after credential retirement")
        var choice: [String: Any]?
        onMain {
          messenger.call("continueSetupFlow", arguments: owner.merging([
            "revision": revision, "method": method == .pin ? "pin" : "password", "useBiometrics": false
          ]) { _, new in new }) { choice = $0 as? [String: Any]; returned.fulfill() }
        }
        waitForWalletPIN(in: presenter)
        try onMain {
          let pin = try XCTUnwrap(presentedWalletPIN(in: presenter))
          XCTAssertEqual(pin.testMethod, method)
          XCTAssertTrue(bridge.testCredentialInputIsActive)
          XCTAssertEqual(messenger.credentialChallenge?["purpose"] as? String, "set")
          XCTAssertEqual(messenger.credentialChallenge?["method"] as? String, method == .pin ? "pin" : "password")
          let current = try XCTUnwrap(bridge.testRecoveryOwner)
          if let recovery { XCTAssertTrue(current === recovery) } else { recovery = current }
          XCTAssertFalse(current.testHasRecoverySession)
          if revision < 7 { XCTAssertEqual(requestCredentialBack(pin), .accepted) }
        }
        expectRemovalBlocked(coordinator.storageGate, by: .busy)
        XCTAssertTrue(rootBefore == keychain.syntheticRecord())
        if revision == 7 {
          let operation = try XCTUnwrap(messenger.credentialChallenge?["operation"] as? String)
          let terminal = try XCTUnwrap(bridgeCall(messenger, "cancelSetupFlow", owner) as? [String: Any])
          XCTAssertEqual(terminal["phase"] as? String, "cancelled")
          // Match PlatformRecoveryClient._joinChild after public parent cancellation.
          onMain { messenger.secretCall("revoke", arguments: ["version": 1, "operation": operation]) }
          wait(for: [returned], timeout: 8)
          XCTAssertEqual(choice?["phase"] as? String, "cancelled")
          break
        }
        wait(for: [returned], timeout: 5)
        revision += 2
        XCTAssertEqual(choice?["phase"] as? String, "lockChoice")
        XCTAssertEqual((choice?["generation"] as? NSNumber)?.int64Value, generation)
        XCTAssertEqual((choice?["revision"] as? NSNumber)?.int64Value, revision)
        onMain { XCTAssertNil(presenter.presentedViewController) }
      }
      let terminal = try XCTUnwrap(bridgeCall(messenger, "cancelSetupFlow", owner) as? [String: Any])
      XCTAssertEqual(terminal["phase"] as? String, "cancelled")
      wait(for: [terminated], timeout: 8)
      XCTAssertEqual(termination?["phase"] as? String, "cancelled")
      let nextID = String(repeating: "8", count: 64)
      let successor = try XCTUnwrap(bridgeCall(messenger, "beginSetupFlow", ["version": 1, "id": nextID,
        "mode": "create", "profile": "ios-keychain-device-passcode"]) as? [String: Any])
      let nextGeneration = try XCTUnwrap((successor["generation"] as? NSNumber)?.int64Value)
      XCTAssertGreaterThan(nextGeneration, generation)
      let nextTicket = try XCTUnwrap(coordinator.storageGate.currentOwner?.privateWork?.ticket)
      XCTAssertGreaterThan(nextTicket, setupTicket)
      XCTAssertEqual(vault_work_retirement(nextTicket), 0,
        "Successor create must receive fresh live work after its own bootstrap")
      XCTAssertEqual((bridgeCall(messenger, "cancelSetupFlow", owner) as? [String: Any])?["phase"] as? String, "absent")
      let next: [String: Any] = ["version": 1, "id": nextID, "generation": nextGeneration]
      XCTAssertEqual((bridgeCall(messenger, "readSetupFlow", next) as? [String: Any])?["phase"] as? String, "lockChoice")
      expectRemovalBlocked(coordinator.storageGate, by: .busy)
      XCTAssertEqual((bridgeCall(messenger, "cancelSetupFlow", next) as? [String: Any])?["phase"] as? String, "cancelled")
    }
    XCTAssertTrue(rootBefore == keychain.syntheticRecord())
    XCTAssertEqual(store.observation().state, .empty)
    XCTAssertFalse(coordinator.hasCleanupFault)
    onMain { XCTAssertFalse(bridge.hasPrivatePresentation) }
    XCTAssertEqual(vault_work_pending() & (UInt32(1) << UInt32(VAULT_WORK_SETUP)), 0)
  }

  func testRecoveryPreflightRetainsRootThroughRefusedPresentationReply() throws {
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate(), keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate)
    let entered = expectation(description: "recovery preflight admitted"), replied = expectation(description: "no presenter reply")
    let release = DispatchSemaphore(value: 0)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission, testPresentationSafe: { true }, testInventory: {
      entered.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 8), .success); return .empty
    })
    let messenger = NativeBridgeTestMessenger()
    onMain {
      messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      messenger.call("beginSetupFlow", arguments: ["version": 1, "id": String(repeating: "b", count: 64), "mode": "restore", "profile": "ios-keychain-device-passcode"]) {
        XCTAssertEqual(($0 as? FlutterError)?.code, "vault_inactive")
        self.expectRemovalBlocked(gate, by: .busy); replied.fulfill()
      }
    }
    wait(for: [entered], timeout: 8)
    expectRemovalBlocked(gate, by: .busy)
    onMain { coordinator.exportAccount(id: Self.accountRevealId) { XCTAssertEqual($0.failure, .busy) } }
    release.signal(); wait(for: [replied], timeout: 8)
    XCTAssertTrue(keychain.contexts.isEmpty)
    let removal = try gate.reserveRemoval(); removal.close()
  }

  func testPrivateAddressRootExcludesRemovalBeforeReadAndUntilHiddenAck() throws {
    let admission = IOSRustAdmission(), keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true }, testAddressWork: IOSTestPrivateWork())
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    create(coordinator)
    _ = bridgeCall(messenger, "readScreenLockAdvice", ["version": 1])
    let arguments: [String: Any] = ["version": 1, "id": String(repeating: "b", count: 64)]
    XCTAssertNotNil((bridgeCall(messenger, "startVaultAddressScan", arguments) as? [String: Any])?["handle"])
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    _ = bridgeCall(messenger, "cancelVaultAddressScan", arguments)
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    _ = bridgeCall(messenger, "acknowledgeVaultAddressScanHidden", arguments)
    XCTAssertTrue(keychain.contexts.isEmpty)
    let removal = try coordinator.storageGate.reserveRemoval(); removal.close()
  }

  func testPrivateAccountRootOutlivesProtectedReadUntilExactHiddenClosure() throws {
    let admission = IOSRustAdmission()
    let (coordinator, _, store, directory) = try actualMultiWalletCoordinatorWithStore(
      sessions: FaultVaultSessions(), admission: admission)
    defer { try? FileManager.default.removeItem(at: directory) }
    let work = IOSTestPrivateWork(), effects = IOSPrivateWorkEffects { _ in work }
    let bridge = NativeBridge(testPrivateWorkEffects: effects, testVault: coordinator, admission: admission, testPresentationSafe: { true }, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    let context = try privacyWindow(bridge, messenger)
    defer { onMain { context.close() } }
    awaitPrivacyTuple(messenger)
    installFixedSelectedReauthorization(on: coordinator, store: store)
    let arguments: [String: Any] = ["version": 1, "id": String(repeating: "a", count: 64)]
    XCTAssertNotNil((bridgeCall(messenger, "revealAccount", arguments) as? [String: Any])?["display"])
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertEqual(work.pending.count, 1)
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    let stale: [String: Any] = ["version": 1, "id": String(repeating: "b", count: 64)]
    XCTAssertEqual((bridgeCall(messenger, "cancelAccountReveal", stale) as? [String: Any])?["status"] as? String, "absent")
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    onMain {
      let ticket = work.pending.first!
      work.retirements[ticket] = .inactive
      effects.applyRetirements()
    }
    XCTAssertEqual(work.pending.count, 1, "Concealment still awaits exact Flutter closure")
    XCTAssertEqual((bridgeCall(messenger, "readAccountReveal", arguments) as? FlutterError)?.code, "vault_cancelled")
    _ = bridgeCall(messenger, "cancelAccountReveal", arguments)
    XCTAssertTrue(work.pending.isEmpty)
    let removal = try coordinator.storageGate.reserveRemoval(); removal.close()
  }

  func testBusyExplicitLockJoinsExactResourceRootAndSharesTheRustExecutorReceipt() throws {
    let admission = IOSRustAdmission(), sessions = FaultVaultSessions(), gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, storageGate: gate, sessions: sessions)
    let work = IOSTestPrivateWork(), effects = IOSPrivateWorkEffects { _ in work }
    let bridge = NativeBridge(testPrivateWorkEffects: effects, testVault: coordinator, admission: admission,
      testPresentationSafe: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    let root = try gate.reserveOwner(), child = try root.acquireUse()
    let registration = try XCTUnwrap(effects.bind(VAULT_WORK_CREDENTIAL, root: root,
      protect: { XCTFail("Exact clean root") }, retire: { _ in root.close() }))
    work.retirements[registration.ticket] = .lock
    let mutex = NSLock()
    var steps = 0
    sessions.sessionTransitionOverride = { command, now, ticket in
      if command == 3 { mutex.lock(); steps += 1; mutex.unlock() }
      return vault_session_transition(command, now, ticket)
    }
    let firstDone = expectation(description: "first Lock joins actual native drain")
    let secondDone = expectation(description: "second Lock shares the same exact receipt")
    var first: Any?, second: Any?
    onMain {
      messenger.call("lockVaultWallet", arguments: ["version": 1]) { first = $0; firstDone.fulfill() }
    }
    let rustFinished = expectation(for: NSPredicate { _, _ in
      vault_session_transition(8, 0, 0).flags & 2 == 0
    }, evaluatedWith: nil)
    wait(for: [rustFinished], timeout: 8)
    onMain {
      XCTAssertNil(first)
      XCTAssertEqual(work.pending, [registration.ticket])
      messenger.call("lockVaultWallet", arguments: ["version": 1]) { second = $0; secondDone.fulfill() }
      XCTAssertNil(second)
      child.close()
    }
    wait(for: [firstDone, secondDone], timeout: 8)
    XCTAssertEqual((first as? [String: Any])?["status"] as? String, "locked")
    XCTAssertEqual((second as? [String: Any])?["status"] as? String, "locked")
    mutex.lock(); let actualSteps = steps; mutex.unlock()
    XCTAssertEqual(actualSteps, 1)
    XCTAssertTrue(work.pending.isEmpty)
  }

  func testFaultedExplicitLockStillErasesRealSelectedWalletAndViewingState() throws {
    let admission = IOSRustAdmission(), sessions = FaultVaultSessions()
    let (coordinator, _, store, directory) = try actualMultiWalletCoordinatorWithStore(
      sessions: sessions, admission: admission)
    defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) },
      testVault: coordinator, admission: admission, testPresentationSafe: { true }, testMultiWallet: store)
    let peer = NativeBridgeTestMessenger()
    peer.automaticPrivacyReady = false
    onMain { peer.configure(bridge, presenter: nil); bridge.didBecomeActive() }
    XCTAssertEqual(vault_viewing_status(), 0)
    XCTAssertNoThrow(try store.selectionSession())
    XCTAssertEqual(vault_session_snapshot(0).selection, 2)
    XCTAssertEqual(vault_work_fault(UInt32(VAULT_WORK_CREDENTIAL)), 0)
    XCTAssertNotEqual(vault_work_faults(), 0)

    let reply = bridgeCall(peer, "lockVaultWallet", ["version": 1])
    XCTAssertEqual((reply as? FlutterError)?.code, "vault_storage")
    let locked = vault_session_snapshot(0)
    XCTAssertEqual(locked.selection, 1, "Failure reporting must not skip Rust viewing erasure")
    XCTAssertEqual(locked.hidden, 0)
    XCTAssertEqual(locked.flags & 2, 0, "Lock must revoke wallet-addition authority")
    XCTAssertEqual(locked.fault, 1, "Erasure must not repair a sticky fault")
    XCTAssertNotEqual(vault_work_faults(), 0)
    #if targetEnvironment(simulator) && DEBUG
    // This test-only reset refuses any retained wallet, viewing or hidden state.
    // Invoke it only after observing the production fault and cleanup results.
    XCTAssertEqual(vault_test_reset_session_state(), 0)
    let selection = try IOSWalletNative.call(15)
    defer { selection.close() }
    XCTAssertEqual(selection.outcome, IOSWalletOutcome.stale.rawValue,
      "The selected-wallet capability in Gate must also be erased")
    #endif
  }

  func testRustFirstLockExpiryRetainsAndFaultsPendingNativeDebt() throws {
    try checkExplicitLockExpiry(nativeFirst: false, pendingDebt: true)
  }

  func testNativeFirstLockExpiryRetainsAndFaultsPendingNativeDebt() throws {
    try checkExplicitLockExpiry(nativeFirst: true, pendingDebt: true)
  }

  func testRustFirstLockExpiryWithoutNativeDebtReportsBusy() throws {
    try checkExplicitLockExpiry(nativeFirst: false, pendingDebt: false)
  }

  func testNativeFirstLockExpiryWithoutNativeDebtReportsBusy() throws {
    try checkExplicitLockExpiry(nativeFirst: true, pendingDebt: false)
  }

  private func checkExplicitLockExpiry(nativeFirst: Bool, pendingDebt: Bool) throws {
    let admission = IOSRustAdmission(), sessions = FaultVaultSessions(), gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, storageGate: gate, sessions: sessions)
    let work = IOSTestPrivateWork(), effects = IOSPrivateWorkEffects { _ in work }
    let bridge = NativeBridge(testPrivateWorkEffects: effects, testVault: coordinator,
      admission: admission, testPresentationSafe: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    var child: IOSVaultStorageGate.Use?
    if pendingDebt {
      let root = try gate.reserveOwner()
      child = try root.acquireUse()
      let registration = try XCTUnwrap(effects.bind(VAULT_WORK_CREDENTIAL, root: root,
        protect: { root.block() }, retire: { _ in root.close() }))
      work.retirements[registration.ticket] = .lock
    }
    let entered = expectation(description: "Rust executor reached its exact step")
    let release = DispatchSemaphore(value: 0)
    defer { release.signal(); onMain { child?.close() } }
    sessions.sessionTransitionOverride = { command, now, ticket in
      if command == 3 {
        entered.fulfill()
        if nativeFirst { _ = release.wait(timeout: .now() + 8) }
        return vault_session_transition(command, now + 120_000, ticket)
      }
      return vault_session_transition(command, now, ticket)
    }
    var deadline: DispatchWorkItem?
    let replied = expectation(description: "one exact deadline reply")
    var values: [Any?] = []
    onMain {
      bridge.testExplicitLockDeadlineCreated = { deadline = $0 }
      messenger.call("lockVaultWallet", arguments: ["version": 1]) { values.append($0); replied.fulfill() }
    }
    wait(for: [entered], timeout: 3)
    if nativeFirst { onMain { deadline?.perform() }; release.signal() }
    wait(for: [replied], timeout: 3)
    onMain {
      XCTAssertEqual((values.first! as? FlutterError)?.code, pendingDebt ? "vault_storage" : "vault_busy")
      XCTAssertEqual(work.faulted, pendingDebt)
      XCTAssertEqual(work.pending.count, pendingDebt ? 1 : 0, "Expiry is not a cleanup receipt")
      deadline?.perform()
      child?.close(); child = nil
    }
    let drained = expectation(description: "late worker settled")
    onMain { bridge.testEnqueueRustWork { DispatchQueue.main.async { drained.fulfill() } } }
    wait(for: [drained], timeout: 3)
    onMain {
      XCTAssertEqual(values.count, 1)
      XCTAssertTrue(work.pending.isEmpty)
      XCTAssertEqual(work.faulted, pendingDebt, "Late cleanup cannot clear a sticky fault")
    }
  }

  func testInterruptedExplicitLockDoesNotReplayItsRetiredExecutorToTheNextCaller() throws {
    let admission = IOSRustAdmission(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, sessions: sessions)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() },
      testVault: coordinator, admission: admission, testPresentationSafe: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    let mutex = NSLock()
    var claims: [UInt64] = []
    var interrupt = true
    sessions.sessionTransitionOverride = { command, now, ticket in
      var value = vault_session_transition(command, now, ticket)
      mutex.lock(); defer { mutex.unlock() }
      if command == 2, value.status == 0 { claims.append(value.ticket) }
      if command == 3, value.status == 0, interrupt { interrupt = false; value.status = 15 }
      return value
    }
    let first = bridgeCall(messenger, "lockVaultWallet", ["version": 1])
    XCTAssertEqual((first as? FlutterError)?.code, "vault_inactive")
    let second = bridgeCall(messenger, "lockVaultWallet", ["version": 1])
    XCTAssertEqual((second as? [String: Any])?["status"] as? String, "locked")
    mutex.lock(); let tickets = claims; mutex.unlock()
    XCTAssertEqual(tickets.count, 2)
    XCTAssertNotEqual(tickets.first, tickets.last)
  }

  func testRetiredMetadataRootRejectsQueuedPublicationAndReportsItsExactEndFailure() throws {
    for failEnd in [false, true] {
      let (store, _, directory) = try actualMultiWalletStore()
      defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
      let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
        testExpectations: SyntheticVaultExpectations(), admission: admission, storageGate: gate,
        testMultiWallet: store)
      let work = IOSTestPrivateWork(), effects = IOSPrivateWorkEffects { _ in work }
      let bridge = NativeBridge(testPrivateWorkEffects: effects, testVault: coordinator,
        admission: admission, testMultiWallet: store)
      let held = expectation(description: "metadata worker held before dispatch")
      let release = DispatchSemaphore(value: 0)
      onMain {
        bridge.didBecomeActive()
        bridge.testEnqueueRustWork { held.fulfill(); _ = release.wait(timeout: .now() + 8) }
      }
      wait(for: [held], timeout: 2)
      let settled = expectation(description: "exact retired metadata root drains")
      var failure: IOSVaultFailure?
      try onMain {
        bridge.testUpdateSelectedWalletPresentation(name: "Public replacement", avatar: nil) {
          failure = $0.failure; settled.fulfill()
        }
        let root = try XCTUnwrap(gate.currentOwner)
        let ticket = try XCTUnwrap(root.privateWork?.ticket)
        work.failEnd = failEnd
        work.retirements[ticket] = .lock
        effects.applyRetirements()
        XCTAssertEqual(work.pending, [ticket])
      }
      release.signal()
      wait(for: [settled], timeout: 8)
      XCTAssertEqual(failure, failEnd ? .storage : .cancelled)
      XCTAssertTrue(work.pending.isEmpty)
      XCTAssertNil(gate.currentOwner)
      XCTAssertNotEqual(try store.selectedPresentation().name, "Public replacement")
    }
  }

  func testAccountObservationCannotReplayOrRetainStorageAfterEngineReplacement() throws {
    let admission = IOSRustAdmission(), sessions = FaultVaultSessions()
    let (coordinator, _, store, directory) = try actualMultiWalletCoordinatorWithStore(
      sessions: sessions, admission: admission)
    defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testMultiWallet: store)
    let peer = NativeBridgeTestMessenger(), successor = NativeBridgeTestMessenger()
    let context = try privacyWindow(bridge, peer)
    defer { onMain { context.close() } }
    installFixedSelectedReauthorization(on: coordinator, store: store)
    let args: [String: Any] = ["version": 1, "id": String(repeating: "a", count: 64)]
    XCTAssertNotNil((bridgeCall(peer, "revealAccount", args) as? [String: Any])?["display"])
    XCTAssertNotNil((bridgeCall(peer, "readAccountReveal", args) as? [String: Any])?["display"])
    XCTAssertEqual(sessions.pairingExports, 1, "Reading the current display does not reauthorize or regenerate it")
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    onMain { successor.configure(bridge, presenter: context.root) }
    XCTAssertEqual((bridgeCall(successor, "readAccountReveal", args) as? FlutterError)?.code, "vault_cancelled")
    onMain { XCTAssertFalse(bridge.hasAccountReveal) }
    XCTAssertNoThrow(try coordinator.storageGate.reserveRemoval().close())
    XCTAssertEqual(sessions.pairingExports, 1)
  }

  private func expectRemovalBlocked(_ gate: IOSVaultStorageGate, by expected: IOSVaultFailure,
                                    file: StaticString = #filePath, line: UInt = #line) {
    do {
      let removal = try gate.reserveRemoval()
      removal.close()
      XCTFail("Unexpected removal admission", file: file, line: line)
    } catch { XCTAssertEqual(error as? IOSVaultFailure, expected, file: file, line: line) }
  }

  func testActualPqRefusalsPreserveExistingCodesWithoutPublishingReview() throws {
    for corpus in try PqReviewAdapterContract.load() {
      for item in corpus.cases where ["status_32", "status_33"].contains(item["id"] as? String ?? "") {
        let status = try XCTUnwrap(item["status"] as? UInt32)
        let expected: IOSVaultFailure = status == 32 ? .native : .rustStatus(status)
        let sessions = FaultVaultSessions()
        sessions.roundReviewOverride = { _ in
          var refused = VaultRoundReviewResult()
          refused.status = status
          return refused
        }
        let gate = IOSVaultStorageGate()
        let coordinator = IOSVaultCoordinator(
          testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
          storageGate: gate, sessions: sessions)
        let delivered = expectation(description: "PQ refused before review publication")
        var token = VaultNativeToken()
        withUnsafeMutableBytes(of: &token) { $0[0] = 0x42 }
        onMain {
          coordinator.didBecomeActive()
          coordinator.reviewSigningRound(token: token, deadline: IOSMonotonicClock.now() + 120) {
            XCTAssertEqual($0.failure, expected)
            XCTAssertEqual($0.failure?.nativeStatus, expected.nativeStatus)
            XCTAssertEqual($0.failure?.signingErrorResult["nativeStatus"] as? UInt32, expected.nativeStatus)
            XCTAssertEqual($0.failure?.signingErrorResult["code"] as? String, status == 32 ? "native" : nil)
            delivered.fulfill()
          }
        }
        wait(for: [delivered], timeout: 8)
        XCTAssertEqual(sessions.roundReviews, 1)
        try gate.reserveRemoval().close()
      }
    }
  }

  func testActualVotingStatus30KeepsItsExistingRefusalWithoutPublishingReview() throws {
    for corpus in try VotingReviewAdapterContract.load() {
      let item = try XCTUnwrap(corpus.cases.first { $0["id"] as? String == "status_30" })
      let status = try XCTUnwrap(item["status"] as? UInt32)
      XCTAssertEqual(status, 30)
      let sessions = FaultVaultSessions()
      sessions.roundReviewOverride = { _ in
        var refused = VaultRoundReviewResult()
        refused.status = status
        return refused
      }
      let gate = IOSVaultStorageGate()
      let coordinator = IOSVaultCoordinator(
        testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
        storageGate: gate, sessions: sessions)
      let delivered = expectation(description: "voting refused before review publication")
      var token = VaultNativeToken()
      withUnsafeMutableBytes(of: &token) { $0[0] = 0x42 }
      onMain {
        coordinator.didBecomeActive()
        coordinator.reviewSigningRound(token: token, deadline: IOSMonotonicClock.now() + 120) {
          XCTAssertEqual($0.failure, .rustStatus(30))
          delivered.fulfill()
        }
      }
      wait(for: [delivered], timeout: 8)
      XCTAssertEqual(sessions.roundReviews, 1)
      try gate.reserveRemoval().close()
    }
  }

  func testActualBatchStatus26KeepsItsExistingRefusalWithoutPublishingReview() throws {
    let corpus = try BatchReviewAdapterContract.load()
    // Independent batch reviews carry no continuation status. Exercise the
    // surviving ABI refusal directly at the native review boundary.
    XCTAssertFalse(corpus.cases.contains { $0["id"] as? String == "status_26" })
    let status = UInt32(VAULT_STATUS_ROUND_CONTINUATION_UNAVAILABLE)
    XCTAssertEqual(status, 26)
    let sessions = FaultVaultSessions()
    sessions.roundReviewOverride = { _ in
      var refused = VaultRoundReviewResult()
      refused.status = status
      return refused
    }
    let gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      storageGate: gate, sessions: sessions)
    let delivered = expectation(description: "batch refused before review publication")
    var token = VaultNativeToken()
    withUnsafeMutableBytes(of: &token) { $0[0] = 0x42 }
    onMain {
      coordinator.didBecomeActive()
      coordinator.reviewSigningRound(token: token, deadline: IOSMonotonicClock.now() + 120) {
        XCTAssertEqual($0.failure, .rustStatus(26))
        delivered.fulfill()
      }
    }
    wait(for: [delivered], timeout: 8)
    XCTAssertEqual(sessions.roundReviews, 1)
    try gate.reserveRemoval().close()
  }

  func testLiveOrdinarySendStatus33PreservesRefusalWithoutPublishingReview() throws {
    let corpus = try OrdinarySendAdapterContract.load()
    let item = try XCTUnwrap(corpus.cases.first { $0["id"] as? String == "status_33" })
    let status = try XCTUnwrap(item["status"] as? UInt32)
    XCTAssertEqual(status, 33)
    let sessions = FaultVaultSessions()
    sessions.roundReviewOverride = { _ in
      // The actual ABI refusal has zero binding/handle and no Rust JSON allocation.
      var refused = VaultRoundReviewResult()
      refused.status = status
      return refused
    }
    let gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      storageGate: gate, sessions: sessions)
    let delivered = expectation(description: "ordinary send refused before review publication")
    var token = VaultNativeToken()
    withUnsafeMutableBytes(of: &token) { $0[0] = 0x42 }
    onMain {
      coordinator.didBecomeActive()
      coordinator.reviewSigningRound(token: token, deadline: IOSMonotonicClock.now() + 120) {
        XCTAssertEqual($0.failure, .rustStatus(33))
        delivered.fulfill()
      }
    }
    wait(for: [delivered], timeout: 8)
    XCTAssertEqual(sessions.roundReviews, 1)
    try gate.reserveRemoval().close()
  }

  func testRetiringReviewErasesTheIntentBeforeWorkerDelivery() {
    let sessions = FaultVaultSessions()
    sessions.roundReviewOverride = { _ in
      var refused = VaultRoundReviewResult()
      refused.status = 2
      return refused
    }
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      storageGate: IOSVaultStorageGate(), sessions: sessions)
    let drained = expectation(description: "review drained")
    var token = VaultNativeToken()
    withUnsafeMutableBytes(of: &token) { $0[0] = 0x42 }
    onMain {
      coordinator.didBecomeActive()
      coordinator.reviewSigningRound(token: token, deadline: IOSMonotonicClock.now() + 120) {
        XCTAssertEqual($0.failure, .cancelled)
      }
      let wipes = observedWipes { coordinator.cancel { _ in drained.fulfill() } }
      XCTAssertTrue(wipes.contains(MemoryLayout<VaultNativeToken>.size))
    }
    wait(for: [drained], timeout: 8)
  }

  func testPreparedDecodeAbortKeepsTheActualRustSuccessorResponseRedisplayable() throws {
    try assertActualPreparedDecodeRollback(replacement: false)
  }

  func testPreparedDecodeAbortKeepsTheActualRustReplacementResponseRedisplayable() throws {
    try assertActualPreparedDecodeRollback(replacement: true)
  }

  func testActualTerminalRetirementBeforePreparedDecodeDoesNotRestoreEitherOwner() throws {
    try assertActualPreparedDecodeRollback(replacement: true, retireBeforeRead: true)
  }

  func testActualPreparedReviewAliasRefusalKeepsTheRustSuccessorResponse() throws {
    try assertActualPreparedDecodeRollback(replacement: false, rejectAliasOffset: 1)
  }

  func testActualPreparedOwnerAliasRefusalKeepsTheRustReplacementResponse() throws {
    try assertActualPreparedDecodeRollback(replacement: true, rejectAliasOffset: 2)
  }

  func testPreparedCommitResumesAfterCoverBeforeWorkerEntry() throws {
    try assertActualPreparedDecodeRollback(replacement: true, coverBeforeCommit: true)
  }

  func testPreparedCommitReceiptUnderCoverPublishesOnceOnResume() throws {
    try assertActualPreparedDecodeRollback(replacement: true, coverAfterCommit: true)
  }

  private func assertActualPreparedDecodeRollback(
    replacement: Bool, retireBeforeRead: Bool = false, rejectAliasOffset: Int? = nil,
    coverBeforeCommit: Bool = false, coverAfterCommit: Bool = false
  ) throws {
    let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "prepared-round-frames", withExtension: "json"))
    let corpus = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [String: Any])
    XCTAssertEqual(corpus["schema"] as? String, "vault.prepared-review-ios-fixture.v1")
    XCTAssertEqual(corpus["public_fixture"] as? Bool, true)
    let fixtures = try XCTUnwrap(corpus["frames"] as? [String: [String]])
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate(), sessions = FaultVaultSessions()
    let (vault, keychain, store, directory) = try actualMultiWalletCoordinatorWithStore(
      sessions: sessions, admission: admission, storageGate: gate)
    defer { try? FileManager.default.removeItem(at: directory) }
    onMain { vault.didBecomeActive() }
    let workEffects = IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }
    var bridge: NativeBridge!
    var covered = false
    let root = try gate.reserveOwner()
    var aliases = 0, finishes = 0, commits = 0, aborts = 0
    var rejectAliasAt: Int?
    var corruptCopy = false
    var predecessorPair: VaultRoundResponseHandle?
    var candidate: VaultNativeToken?
    var terminal: VaultNativeToken?
    var rounds: IOSSigningRoundCoordinator!
    var nativeHandoff: IOSSigningRoundCoordinator.PreparedHandoff!
    sessions.preparedRoundReviewOverride = { token in
      let result = vault_round_prepared_review(token)
      if corruptCopy {
        XCTAssertEqual(result.status, 0)
        XCTAssertNotNil(result.review_json.data)
        XCTAssertGreaterThan(result.review_json.len, 0)
        if retireBeforeRead {
          self.onMain { rounds.interrupt() }
          XCTAssertEqual(vault_round_terminal_cancel(terminal!), 0)
        } else if rejectAliasOffset == nil && !coverBeforeCommit && !coverAfterCommit {
          result.review_json.data?[0] = 0xff
        }
      }
      return result
    }
    let handoff = IOSSigningRoundCoordinator.PreparedHandoff(
      prepare: { token, done in nativeHandoff.prepare(token) { value in
        if corruptCopy { candidate = value.candidate }
        done(value)
      } }, review: { value, deadline, owner, done in nativeHandoff.review(value, deadline, owner, done) },
      commit: { token, binding, deadline, owner, done in
        commits += 1
        let release = DispatchSemaphore(value: 0)
        if commits == 2 && coverBeforeCommit {
          bridge.testEnqueueRustWork { XCTAssertEqual(release.wait(timeout: .now() + 8), .success) }
        }
        nativeHandoff.commit(token, binding, deadline, owner) { receipt in
          if commits == 1 { terminal = receipt?.terminal_cancel }
          if commits == 2 && coverAfterCommit {
            covered = true; bridge.willResignActive()
          }
          if commits == 2 && coverBeforeCommit {
            XCTAssertNil(receipt, "The inactive worker must not enter Rust commit")
            XCTAssertEqual(vault_round_prepared_state(token).state, 1)
          }
          done(receipt)
          if covered {
            XCTAssertTrue(rounds.hasOwner)
            XCTAssertEqual(aborts, 0)
            covered = false
            bridge.didBecomeActive()
          }
        }
        if commits == 2 && coverBeforeCommit {
          covered = true; bridge.willResignActive(); release.signal()
        }
      }, state: { token, deadline, done in nativeHandoff.state(token, deadline, done) },
      abort: { token, deadline, done in
        aborts += 1
        XCTAssertTrue(candidate.map { IOSSharedSpendBytes.sameToken($0, token) } == true)
        nativeHandoff.abort(token, deadline, done)
      }, retire: { token, previous, deadline, done in nativeHandoff.retire(token, previous, deadline, done) })
    onMain {
      rounds = IOSSigningRoundCoordinator(
        workEffects: workEffects, retireRoot: { _ in },
        foreground: { !covered },
        acknowledge: { _, _ in XCTFail("Use prepared hidden acknowledgement") },
        review: { _, _, _, _ in XCTFail("Use the read-only candidate snapshot") },
        finish: { token, binding, detail, owner, diagnostics, admitted, done in
          finishes += 1
          vault.withStorageOwner(owner) {
            vault.finishSigningRound(review: token, binding: binding, pinDisplayDetail: detail,
              admitted: admitted, diagnostics: diagnostics) { outcome in
                if case .success(let pair) = outcome { predecessorPair = pair }
                done(outcome)
              }
          }
        },
        redisplay: { pair, deadline, owner, diagnostics, done in
          vault.withStorageOwner(owner) {
            vault.redisplaySigningRound(response: pair, deadline: deadline, diagnostics: diagnostics, completion: done)
          }
        },
        frame: { _, _, _, _, _, _, done in done(.failure(.unavailable)) },
        cancelIntake: { vault_round_cancel_intake($0) },
        concealRequest: { vault_round_conceal_request($0) },
        terminalCancel: { vault_round_terminal_cancel($0) }, clearCamera: { _ in },
        makeAlias: {
          aliases += 1
          return aliases == rejectAliasAt ? nil : String(format: "%064llx", UInt64(aliases))
        },
        event: { _ in }, preparedHandoff: handoff)
      bridge = NativeBridge(testPrivateWorkEffects: workEffects,
        testVault: vault, admission: admission, testPresentationSafe: { true },
        testSigningRounds: rounds, testMultiWallet: store)
      nativeHandoff = bridge.testPreparedSigningRoundHandoff
      bridge.didBecomeActive()
    }
    defer {
      onMain {
        sessions.preparedRoundReviewOverride = nil
        rounds.interrupt(); vault.didEnterBackground()
      }
      awaitCleanup(vault)
      withExtendedLifetime(bridge) {}
      onMain { nativeHandoff = nil; bridge = nil; rounds = nil }
    }
    let id = String(repeating: "a", count: 64)
    func scan(_ name: String) throws -> String {
      let frames = try XCTUnwrap(fixtures[name])
      let begin = vault_custody_round_scan_begin()
      XCTAssertEqual(begin.status, 0)
      var adoption: Result<IOSSigningRoundCoordinator.Adoption, IOSVaultFailure>!
      onMain { adoption = rounds.adopt(id: id, begin: begin, storageOwner: root) }
      let accepted = try adoption.get()
      onMain {
        for frame in frames {
          let result = Array(frame.utf8).withUnsafeBufferPointer {
            vault_round_scan_frame(begin.scan, $0.baseAddress, $0.count)
          }
          XCTAssertTrue([UInt32(0), 4].contains(result.status))
          _ = rounds.acceptFrame(result, handle: accepted.handle)
        }
        XCTAssertTrue(rounds.cameraStopped(handle: accepted.handle,
          result: vault_round_camera_stopped(begin.scan), completeCamera: { true }))
      }
      return accepted.handle
    }
    let first = try scan(replacement ? "ordinary" : "successor0")
    let reviewed = expectation(description: "actual prepared review committed")
    var review: [String: Any]?
    onMain { rounds.acknowledgeHidden(id: id, handle: first) {
      if case .failure(let failure) = $0 { XCTFail("Initial prepare: \(failure)") }
      review = try? $0.get(); reviewed.fulfill()
    } }
    wait(for: [reviewed], timeout: 15)
    let ready = try XCTUnwrap(review)
    let signed = expectation(description: "actual protected finish and response")
    var response: [String: Any]?
    onMain { rounds.finish(id: id, reviewId: ready["reviewId"] as! String, binding: ready["binding"] as! String) {
      if case .failure(let failure) = $0 { XCTFail("Initial finish: \(failure)") }
      response = try? $0.get(); signed.fulfill()
    } }
    wait(for: [signed], timeout: 15)
    let displayed = try XCTUnwrap(response)
    let pair = try XCTUnwrap(predecessorPair)
    onMain {
      XCTAssertEqual(try? rounds.concealResponse(id: id, displayId: displayed["displayId"] as! String).get()["status"] as? String, "hidden")
    }
    let reads = keychain.protectedQueryFlags.count
    corruptCopy = true
    let second = try scan(replacement ? "successor0" : "successor1")
    rejectAliasAt = rejectAliasOffset.map { aliases + $0 }
    if coverBeforeCommit || coverAfterCommit {
      let resumed = expectation(description: "publish the exact replacement after resume")
      onMain { rounds.acknowledgeHidden(id: id, handle: second) {
        XCTAssertFalse(covered)
        XCTAssertEqual((try? $0.get())?["outcome"] as? String, "replaced")
        resumed.fulfill()
      } }
      wait(for: [resumed], timeout: 15)
      XCTAssertEqual(commits, coverBeforeCommit ? 3 : 2)
      XCTAssertEqual(aborts, 0)
      XCTAssertEqual(finishes, 1)
      XCTAssertEqual(keychain.protectedQueryFlags.count, reads)
      onMain { XCTAssertTrue(rounds.hasOwner); XCTAssertTrue(root.isCurrent); XCTAssertFalse(rounds.hasCleanupFault) }
      return
    }
    let rejected = expectation(description: "actual candidate abort drained")
    onMain { rounds.acknowledgeHidden(id: id, handle: second) {
      XCTAssertEqual($0.failure, rejectAliasOffset == nil ? .cancelled : .native); rejected.fulfill()
    } }
    wait(for: [rejected], timeout: 15)
    XCTAssertEqual(commits, 1)
    XCTAssertEqual(aborts, 1); XCTAssertEqual(finishes, 1)
    XCTAssertEqual(sessions.preparedRoundReviews, 2); XCTAssertEqual(sessions.roundReviews, 0)
    XCTAssertEqual(keychain.protectedQueryFlags.count, reads)
    if retireBeforeRead {
      onMain {
        XCTAssertFalse(rounds.hasOwner)
        XCTAssertFalse(root.isCurrent)
        XCTAssertFalse(rounds.hasCleanupFault)
      }
      let actual = vault_round_redisplay(pair)
      XCTAssertNotEqual(actual.status, 0)
      XCTAssertNil(actual.metadata_json.data)
      vault_mobile_free(actual.metadata_json)
      return
    }
    let aborted = vault_round_prepared_state(try XCTUnwrap(candidate))
    XCTAssertEqual(aborted.status, 0); XCTAssertEqual(aborted.state, 4)
    let actual = vault_round_redisplay(pair)
    XCTAssertEqual(actual.status, 0)
    if let bytes = actual.metadata_json.data {
      let metadata = IOSSigningRoundMetadata(bytes: UnsafeBufferPointer(start: bytes, count: actual.metadata_json.len))
      XCTAssertEqual(metadata?.operationId, (ready["review"] as? [String: Any])?["operation_id"] as? String)
      XCTAssertEqual(metadata?.identity.aggregateReviewHash, ready["binding"] as? String)
      metadata?.close()
    } else { XCTFail("Original response metadata was lost") }
    vault_mobile_free(actual.metadata_json)
    let redisplayed = expectation(description: "same response redisplayed through iOS")
    onMain { rounds.redisplayResponse(id: id) {
      XCTAssertEqual((try? $0.get())?["id"] as? String, id)
      redisplayed.fulfill()
    } }
    wait(for: [redisplayed], timeout: 15)
    XCTAssertEqual(keychain.protectedQueryFlags.count, reads)
    onMain { XCTAssertTrue(rounds.hasOwner); XCTAssertTrue(root.isCurrent); XCTAssertFalse(rounds.hasCleanupFault) }
  }

  func testStoragePreparationRequiresExplicitSuccessForEachOperation() {
    XCTAssertNil(IOSVaultReadStatus.networkEntry(0))
    XCTAssertNil(IOSVaultReadStatus.viewingInstall(0))
    XCTAssertNil(IOSVaultReadStatus.passphrase(0))
    XCTAssertEqual(IOSVaultReadStatus.viewingInstall(nil), .native)
    XCTAssertEqual(IOSVaultReadStatus.passphrase(nil), .native)
    XCTAssertEqual(IOSVaultReadStatus.networkEntry(15), .cancelled)
    XCTAssertEqual(IOSVaultReadStatus.viewingInstall(15), .unavailable)
    XCTAssertEqual(IOSVaultReadStatus.passphrase(15), .unavailable)
    XCTAssertEqual(IOSVaultReadStatus.viewingInstall(9), .storage)
    XCTAssertEqual(IOSVaultReadStatus.passphrase(9), .storage)
    XCTAssertEqual(IOSVaultReadStatus.networkEntry(.max), .native)
  }

  func testSigningAndAccountDisplayPreserveRequestRefusals() {
    XCTAssertEqual(IOSVaultReadStatus.signingFailure(3), .rustStatus(3))
    XCTAssertEqual(IOSVaultReadStatus.accountDisplayFailure(3), .rustStatus(3))
    XCTAssertEqual(IOSVaultReadStatus.signingFailure(21), .rustStatus(21))
    XCTAssertEqual(IOSVaultReadStatus.accountDisplayFailure(21), .rustStatus(21))
    for failure in [IOSVaultReadStatus.signingFailure, IOSVaultReadStatus.accountDisplayFailure] {
      XCTAssertEqual(failure(9), .storage)
      XCTAssertEqual(failure(33), .rustStatus(33))
      XCTAssertEqual(failure(34), .rustStatus(34))
      for status: UInt32 in [12, 17, 18, 32] { XCTAssertEqual(failure(status), .native) }
      XCTAssertEqual(failure(.max), .native)
    }
  }

  func testViewingReviewRejectsStaleAdmissionBeforeSessionAccess() {
    let sessions = FaultVaultSessions(), admission = IOSRustAdmission()
    let ticket = admission.ticket()
    admission.transition {}
    let result = IOSVaultViewingReads.reviewSigningRound(
      sessions: sessions, token: VaultNativeToken(), admission: admission,
      admissionTicket: ticket, isCurrent: { XCTFail("Stale ticket"); return true })
    XCTAssertEqual(result.failure, .cancelled)
    XCTAssertEqual(sessions.roundReviews, 0)
    XCTAssertEqual(sessions.preparedRoundReviews, 0)
  }

  func testViewingReviewRejectsBindingOnPreparedRefusal() {
    let sessions = FaultVaultSessions(), admission = IOSRustAdmission()
    sessions.roundReviewOverride = { _ in
      var value = VaultRoundReviewResult()
      value.status = 33
      return value
    }
    sessions.preparedRoundReviewOverride = { _ in
      var value = VaultRoundReviewResult()
      value.status = 33
      withUnsafeMutableBytes(of: &value.review_binding) { $0[0] = 1 }
      return value
    }
    func review(_ prepared: IOSPreparedRoundSnapshot?) -> IOSVaultFailure? {
      IOSVaultViewingReads.reviewSigningRound(
        sessions: sessions, token: VaultNativeToken(), admission: admission,
        admissionTicket: admission.ticket(), isCurrent: { true }, prepared: prepared).failure
    }
    XCTAssertEqual(review(nil), .rustStatus(33))
    XCTAssertEqual(review(IOSPreparedRoundSnapshot(
      binding: [UInt8](repeating: 1, count: 32), byteCount: 1)), .storage)
    XCTAssertEqual(sessions.roundReviews, 1)
    XCTAssertEqual(sessions.preparedRoundReviews, 1)
  }

  func testSigningRoundReviewHonorsExactStorageOwnerAndExclusiveAdmission() throws {
    var token = VaultNativeToken()
    withUnsafeMutableBytes(of: &token) { $0[0] = 1 }

    let gate = IOSVaultStorageGate(), other = IOSVaultStorageGate()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(),
      storageGate: gate, sessions: sessions)
    let foreign = try other.reserveOwner(), stale = try gate.reserveOwner()
    stale.close()
    onMain {
      coordinator.didBecomeActive()
      for owner in [foreign, stale] {
        coordinator.withStorageOwner(owner) {
          coordinator.reviewSigningRound(
            token: token, deadline: IOSMonotonicClock.now() + 120
          ) { XCTAssertEqual($0.failure, .cancelled) }
        }
      }
    }
    XCTAssertEqual(sessions.roundReviews, 0)
    foreign.close()

    for kind in ["root", "observation", "removal"] {
      let blockedGate = IOSVaultStorageGate(), blockedSessions = FaultVaultSessions()
      let blocked = IOSVaultCoordinator(
        testKeychain: SyntheticVaultKeychain(),
        testExpectations: SyntheticVaultExpectations(),
        storageGate: blockedGate, sessions: blockedSessions)
      let root = kind == "root" ? try blockedGate.reserveOwner() : nil
      let observation = kind == "observation" ? try blockedGate.acquireObservation() : nil
      let removal = kind == "removal" ? try blockedGate.reserveRemoval() : nil
      onMain {
        blocked.didBecomeActive()
        blocked.reviewSigningRound(
          token: token, deadline: IOSMonotonicClock.now() + 120
        ) { XCTAssertEqual($0.failure, .busy) }
        blocked.didEnterBackground()
      }
      XCTAssertEqual(blockedSessions.roundReviews, 0)
      XCTAssertEqual(blockedSessions.resets, 0)
      root?.close(); observation?.close(); removal?.close()
      let next = try blockedGate.reserveRemoval(); next.close()
    }
  }

  func testCoordinatorBorrowedRootCancellationWaitsForActualViewingWorkerDrain() throws {
    let gate = IOSVaultStorageGate(), sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(
      sessions: sessions, storageGate: gate)
    defer { try? FileManager.default.removeItem(at: directory) }
    onMain { coordinator.didBecomeActive() }
    let root = try gate.reserveOwner()
    let entered = expectation(description: "protected read entered with exact root")
    let terminal = expectation(description: "cancelled protected result")
    let drained = expectation(description: "actual worker drain")
    let release = DispatchSemaphore(value: 0)
    sessions.beforePairingFinish = {
      XCTAssertTrue(root.isCurrent)
      XCTAssertTrue(gate.hasForeignOwner(nil))
      entered.fulfill()
      XCTAssertEqual(release.wait(timeout: .now() + 8), .success)
    }
    onMain {
      coordinator.withStorageOwner(root) {
        coordinator.exportAccount(id: Self.accountRevealId) { result in
          XCTAssertEqual(result.failure, .cancelled); terminal.fulfill()
        }
      }
    }
    wait(for: [entered], timeout: 8)
    onMain {
      coordinator.cancel { result in XCTAssertNil(result.failure); drained.fulfill() }
      root.close()
      XCTAssertTrue(coordinator.isBusy)
      expectRemovalBlocked(gate, by: .busy)
    }
    release.signal()
    wait(for: [terminal, drained], timeout: 8)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertFalse(gate.hasCleanupFault)
    let removal = try gate.reserveRemoval(); removal.close()
  }

  func testCoordinatorBorrowedRootOutlivesResponseCleanupAndCannotBeJoinedImplicitly() throws {
    let gate = IOSVaultStorageGate()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(
      sessions: FaultVaultSessions(), storageGate: gate)
    defer { try? FileManager.default.removeItem(at: directory) }
    onMain { coordinator.didBecomeActive() }
    let root = try gate.reserveOwner()
    let delivered = expectation(description: "borrowed account display delivered")
    onMain {
      coordinator.withStorageOwner(root) {
        coordinator.exportAccount(id: Self.accountRevealId) { result in
          XCTAssertNil(result.failure)
          XCTAssertNotNil(try? result.get())
          delivered.fulfill()
        }
      }
    }
    wait(for: [delivered], timeout: 8)
    expectRemovalBlocked(gate, by: .busy)
    awaitCleanup(coordinator)
    XCTAssertTrue(root.isCurrent)
    expectRemovalBlocked(gate, by: .busy)
    onMain { coordinator.exportAccount(id: Self.accountRevealId) { XCTAssertEqual($0.failure, .busy) } }
    root.close()
    let removal = try gate.reserveRemoval(); removal.close()
  }

  func testAcceptedViewingExportRejectsPublicationAndDrainsBorrowedRootAfterCallerClosesIt() throws {
    let gate = IOSVaultStorageGate(), sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(
      sessions: sessions, storageGate: gate)
    defer { try? FileManager.default.removeItem(at: directory) }
    onMain { coordinator.didBecomeActive() }
    let root = try gate.reserveOwner()
    let entered = expectation(description: "accepted viewing export entered native finish")
    let finished = expectation(description: "closed root rejects publication after worker drain")
    let release = DispatchSemaphore(value: 0)
    sessions.beforePairingFinish = {
      XCTAssertTrue(root.isCurrent)
      entered.fulfill()
      XCTAssertEqual(release.wait(timeout: .now() + 8), .success)
    }
    onMain {
      coordinator.withStorageOwner(root) {
        coordinator.exportAccount(id: Self.accountRevealId) { result in
          XCTAssertEqual(result.failure, .cancelled)
          finished.fulfill()
        }
      }
    }
    wait(for: [entered], timeout: 8)
    onMain {
      root.close()
      XCTAssertFalse(root.isCurrent)
      XCTAssertTrue(coordinator.isBusy)
      expectRemovalBlocked(gate, by: .busy)
    }
    release.signal()
    wait(for: [finished], timeout: 8)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertEqual(sessions.pairingExports, 1)
    XCTAssertEqual(sessions.pairingExportCancels, 0)
    XCTAssertEqual(sessions.pairingRenders, 0)
    XCTAssertFalse(gate.hasCleanupFault)
    let removal = try gate.reserveRemoval(); removal.close()
  }

  func testCoordinatorRemovalRetainsExclusionThroughTerminalReply() throws {
    let gate = IOSVaultStorageGate(), keychain = RemovalKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(present: true), storageGate: gate)
    let finished = expectation(description: "removal terminal reply")
    onMain {
      coordinator.didBecomeActive()
      coordinator.removeConfirmedVault { result in
        XCTAssertNil(result.failure)
        XCTAssertTrue(gate.removalPending)
        coordinator.exportAccount(id: Self.accountRevealId) { XCTAssertEqual($0.failure, .busy) }
        coordinator.removeConfirmedVault { XCTAssertEqual($0.failure, .busy) }
        finished.fulfill()
      }
    }
    wait(for: [finished], timeout: 8)
    onMain { XCTAssertFalse(gate.removalPending) }
    let root = try gate.reserveOwner(); root.close()
  }

  func testRemovalUsesExactNoninteractiveIdentityAndVerifiesCustodyBeforeMarker() {
    let keychain = RemovalKeychain()
    let marker = SyntheticVaultExpectations(present: true)
    marker.onRemoval = { keychain.events.append("marker-delete"); XCTAssertFalse(keychain.present) }
    XCTAssertNil(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure)
    XCTAssertEqual(keychain.events, ["key-delete", "key-absence", "key-absence", "marker-delete", "key-absence"])
    XCTAssertEqual(keychain.contexts.count, 5)
    XCTAssertEqual(keychain.metadataQueries,
                   IOSVaultIdentity.known + [.bound] + IOSVaultIdentity.known + IOSVaultIdentity.known)
    XCTAssertFalse(marker.present)
    XCTAssertEqual(keychain.neighbor, Data("public-neighbor-fixture".utf8))
    keychain.events.removeAll()
    XCTAssertNil(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure)
    XCTAssertFalse(keychain.events.contains("key-delete"))
  }

  func testRemovalPreservesExpectationForEveryKeychainDeleteOrAbsenceFailure() {
    for status in [errSecAuthFailed, errSecInteractionNotAllowed, errSecNotAvailable, errSecUserCanceled, errSecDecode, errSecParam] {
      let keychain = RemovalKeychain()
      let marker = SyntheticVaultExpectations(present: true)
      keychain.deleteStatus = status
      XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure, .storage)
      XCTAssertEqual(keychain.events, ["key-delete"])
      XCTAssertTrue(marker.present)
    }
    for status in [errSecSuccess, errSecAuthFailed, errSecInteractionNotAllowed, errSecNotAvailable, errSecDecode, errSecParam] {
      let keychain = RemovalKeychain()
      let marker = SyntheticVaultExpectations(present: true)
      keychain.observationStatuses = [status]
      XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure, .storage)
      XCTAssertEqual(keychain.events, ["key-delete", "key-absence"])
      XCTAssertTrue(marker.present)
    }
    let keychain = RemovalKeychain()
    let marker = SyntheticVaultExpectations(present: true)
    keychain.observationStatuses = [errSecItemNotFound]
    keychain.observationResult = [:] as CFDictionary
    XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure, .storage)
    XCTAssertTrue(marker.present)
  }

  func testRemovalDiagnosticPreservesRawKeychainFailureWithoutChangingPolicy() throws {
    for status in [errSecAuthFailed, errSecInteractionNotAllowed, errSecNotAvailable, errSecUserCanceled, errSecParam] {
      for deleting in [false, true] {
        let keychain = RemovalKeychain(), marker = SyntheticVaultExpectations(present: true)
        let trace = IOSRetirementDiagnosticTrace(), prepared = try marker.prepareRemoval()
        if deleting { keychain.deleteStatus = status } else { keychain.observationStatuses = [status] }
        XCTAssertThrowsError(try IOSVaultRemoval.mutateHeld(keychain: keychain, prepared: prepared, diagnostics: trace))
        XCTAssertEqual(trace.wire?["phase"] as? String,
          deleting ? "retirement-keychain-delete" : "retirement-keychain-absence")
        XCTAssertEqual(trace.wire?["osStatus"] as? Int32, status)
        XCTAssertEqual(Set(trace.wire!.keys), ["version", "phase", "osStatus"])
        XCTAssertTrue(marker.present)
        try prepared.close()
      }
    }
    let unknown = RemovalKeychain(), existing = SyntheticVaultExpectations(present: true)
    unknown.initialObservationStatus = errSecNotAvailable
    let failed = IOSRetirementDiagnosticTrace(), held = try existing.prepareRemoval()
    XCTAssertThrowsError(try IOSVaultRemoval.mutateHeld(keychain: unknown, prepared: held, diagnostics: failed))
    XCTAssertEqual(failed.wire?["phase"] as? String, "retirement-keychain-presence")
    XCTAssertEqual(failed.wire?["osStatus"] as? Int32, errSecNotAvailable)
    XCTAssertTrue(unknown.present); XCTAssertTrue(existing.present)
    try held.close()
    let keychain = RemovalKeychain(), marker = SyntheticVaultExpectations(present: true)
    let trace = IOSRetirementDiagnosticTrace(), prepared = try marker.prepareRemoval()
    try IOSVaultRemoval.mutateHeld(keychain: keychain, prepared: prepared, diagnostics: trace)
    try prepared.close()
    XCTAssertNil(trace.wire)
  }

  func testRemovalFinalInventoryDiagnosticObservesExistingQueryWithoutAddingOne() {
    for status in [errSecSuccess, errSecInteractionNotAllowed, errSecNotAvailable] {
      let keychain = RemovalKeychain(), trace = IOSRetirementDiagnosticTrace()
      keychain.initialObservationStatus = status
      let observed = IOSVaultInventory.observe(keychain: keychain,
        expectations: SyntheticVaultExpectations(present: false), retirementDiagnostics: trace)
      XCTAssertNotEqual(observed.state, .empty)
      XCTAssertEqual(trace.wire?["phase"] as? String, "retirement-final-inventory")
      XCTAssertEqual(trace.wire?["osStatus"] as? Int32, status)
      XCTAssertEqual(keychain.metadataQueries.count, 1)
    }
    let absent = RemovalKeychain(), trace = IOSRetirementDiagnosticTrace()
    absent.present = false
    XCTAssertEqual(IOSVaultInventory.observe(keychain: absent,
      expectations: SyntheticVaultExpectations(present: false), retirementDiagnostics: trace).state, .empty)
    XCTAssertNil(trace.wire)
    XCTAssertEqual(absent.metadataQueries.count, 1)
  }

  func testRemovalRefusesMalformedExpectationAndUnconfirmedDeletionWithoutReadingSecrets() {
    for failure in [IOSVaultFailure.corrupt, .unavailable, .storage] {
      let keychain = RemovalKeychain()
      let marker = SyntheticVaultExpectations(present: true)
      marker.readFailure = failure
      XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure, .storage)
      XCTAssertTrue(keychain.events.isEmpty)
      XCTAssertTrue(marker.present)
    }
    let keychain = RemovalKeychain()
    let marker = SyntheticVaultExpectations(present: true)
    keychain.deleteNoop = true
    XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure, .storage)
    XCTAssertTrue(keychain.present)
    XCTAssertTrue(marker.present)
  }

  func testExplicitRemovalCanFinishMissingCustodyOrMarkerWithoutRepair() {
    let keychain = RemovalKeychain()
    let marker = SyntheticVaultExpectations(present: true)
    keychain.present = false
    keychain.deleteStatus = errSecItemNotFound
    XCTAssertNil(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure)
    XCTAssertFalse(marker.present)
    let orphan = RemovalKeychain()
    XCTAssertNil(IOSVaultRemoval.perform(keychain: orphan, expectations: marker).failure)
    XCTAssertFalse(orphan.present)
    XCTAssertFalse(marker.present)
    XCTAssertEqual(orphan.events, ["key-delete", "key-absence", "key-absence", "key-absence"])
  }

  func testRemovalCannotReportSuccessAfterMarkerOrFinalAbsenceFailure() {
    for afterUnlink in [false, true] {
      let keychain = RemovalKeychain()
      let marker = SyntheticVaultExpectations(present: true)
      marker.removalFailure = !afterUnlink
      marker.failAfterRemoval = afterUnlink
      XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure, .storage)
      XCTAssertFalse(keychain.present)
      XCTAssertEqual(marker.present, !afterUnlink)
      XCTAssertEqual(keychain.events, ["key-delete", "key-absence", "key-absence"])
    }
    let keychain = RemovalKeychain()
    let marker = SyntheticVaultExpectations(present: true)
    keychain.observationStatuses = [errSecItemNotFound, errSecItemNotFound, errSecNotAvailable]
    XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure, .storage)
    XCTAssertFalse(marker.present)
    XCTAssertEqual(keychain.events, ["key-delete", "key-absence", "key-absence", "key-absence"])
  }

  func testFileRemovalDeletesOnlyTheValidFixedMarkerAndNeverCreatesStorage() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("vault", isDirectory: true)
    let protection = SyntheticVaultFileProtection()
    let marker = IOSFileVaultExpectations(testDirectory: directory, testProtection: protection)
    XCTAssertNoThrow(try marker.removeVerified())
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    try marker.commitNew()
    let neighbor = directory.appendingPathComponent("neighbor")
    try Data("neighbor-fixture".utf8).write(to: neighbor)
    try marker.removeVerified()
    XCTAssertFalse(try marker.read())
    XCTAssertEqual(try Data(contentsOf: neighbor), Data("neighbor-fixture".utf8))
    XCTAssertNoThrow(try marker.removeVerified())
  }

  func testFileRemovalFailureCutsNeverClaimSuccessAndPreserveNeighbors() throws {
    for stage in ["open", "unlink", "sync", "absence", "directory", "close"] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let protection = SyntheticVaultFileProtection()
      let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"), testProtection: protection)
      try marker.commitNew()
      let neighbor = marker.directory.appendingPathComponent("neighbor")
      try Data("neighbor-fixture".utf8).write(to: neighbor)
      var reached = false
      marker.testBeforeRemoval = { step in
        if step == stage { reached = true; throw IOSVaultFailure.storage }
      }
      XCTAssertThrowsError(try marker.removeVerified())
      XCTAssertTrue(reached)
      XCTAssertEqual(try marker.read(), ["open", "unlink"].contains(stage))
      XCTAssertEqual(try Data(contentsOf: neighbor), Data("neighbor-fixture".utf8))
    }
  }

  func testReinstalledVaultRemovalRetiresOnlyCurrentKeychainWithoutCreatingMarker() throws {
    for existingDirectory in [false, true] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"),
        testProtection: SyntheticVaultFileProtection())
      let neighbor = marker.directory.appendingPathComponent("neighbor")
      if existingDirectory {
        try marker.commitNew()
        try FileManager.default.removeItem(at: marker.directory.appendingPathComponent("vault.expected"))
        try Data("public-neighbor-fixture".utf8).write(to: neighbor)
      }
      let keychain = RemovalKeychain()
      let prepared = try marker.prepareRemoval()
      XCTAssertNil(prepared.form)
      // Preparation and cancelling its confirmation leave the item untouched.
      try prepared.requireCurrent(); try prepared.close()
      XCTAssertTrue(keychain.present)
      XCTAssertTrue(keychain.events.isEmpty)
      XCTAssertNil(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure)
      XCTAssertFalse(keychain.present)
      XCTAssertEqual(keychain.events, ["key-delete", "key-absence", "key-absence", "key-absence"])
      XCTAssertNil(try marker.readForm())
      XCTAssertNil(try marker.readPendingCreation())
      if existingDirectory {
        XCTAssertEqual(try Data(contentsOf: neighbor), Data("public-neighbor-fixture".utf8))
      } else { XCTAssertFalse(FileManager.default.fileExists(atPath: root.path)) }
    }
  }

  func testMarkerlessRemovalRefusesNewMarkerJournalOrDirectoryBeforeDeletion() throws {
    for variant in ["new-directory", "replacement-directory", "marker", "journal", "temporary"] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"),
        testProtection: SyntheticVaultFileProtection())
      if variant != "new-directory" {
        try marker.commitNew()
        try FileManager.default.removeItem(at: marker.directory.appendingPathComponent("vault.expected"))
      }
      let prepared = try marker.prepareRemoval()
      switch variant {
      case "replacement-directory":
        try FileManager.default.moveItem(at: marker.directory, to: root.appendingPathComponent("retained"))
        try marker.commitNew()
      case "journal": _ = try marker.prepareCreation(.mainnet)
      case "temporary":
        try Data().write(to: marker.directory.appendingPathComponent(".creation-foreign.prepare.tmp"))
      default: try marker.commitNew()
      }
      let keychain = RemovalKeychain()
      XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, prepared: prepared).failure, .storage, variant)
      XCTAssertTrue(keychain.present, variant)
      XCTAssertTrue(keychain.events.isEmpty, variant)
    }
  }

  func testMarkerlessRemovalPreservesPreexistingCreationArtifacts() throws {
    for variant in ["journal", "prepare-temporary", "marker-temporary"] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"),
        testProtection: SyntheticVaultFileProtection())
      try marker.commitNew()
      try FileManager.default.removeItem(at: marker.directory.appendingPathComponent("vault.expected"))
      let artifact: URL
      if variant == "journal" {
        _ = try marker.prepareCreation(.mainnet)
        artifact = marker.directory.appendingPathComponent("vault.creation.pending")
      } else {
        let name = variant == "prepare-temporary"
          ? ".creation-" + String(repeating: "a", count: 64) + ".prepare.tmp"
          : ".creation-marker-" + UUID().uuidString + ".tmp"
        artifact = marker.directory.appendingPathComponent(name)
        try Data().write(to: artifact)
        XCTAssertEqual(chmod(artifact.path, 0o600), 0)
      }
      let before = try Data(contentsOf: artifact)
      let keychain = RemovalKeychain()
      XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure, .storage)
      XCTAssertTrue(keychain.present)
      XCTAssertTrue(keychain.events.isEmpty)
      XCTAssertEqual(try Data(contentsOf: artifact), before)
      XCTAssertNil(try marker.readForm())
    }
  }

  func testMarkerlessRemovalPreservesCustodyWhenDeleteOrAbsenceCannotBeConfirmed() throws {
    for variant in ["delete", "noop", "absence"] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"),
        testProtection: SyntheticVaultFileProtection())
      let keychain = RemovalKeychain()
      if variant == "delete" { keychain.deleteStatus = errSecInteractionNotAllowed }
      if variant == "noop" { keychain.deleteNoop = true }
      if variant == "absence" { keychain.observationStatuses = [errSecNotAvailable] }
      XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure, .storage)
      XCTAssertEqual(keychain.present, variant != "absence")
      XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
  }

  func testMarkerlessRemovalNeverDeletesAReplacementMarkerAfterKeychainDeletion() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"),
      testProtection: SyntheticVaultFileProtection())
    let prepared = try marker.prepareRemoval()
    let keychain = RemovalKeychain()
    keychain.onDelete = { try marker.commitNew() }
    XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, prepared: prepared).failure, .storage)
    XCTAssertFalse(keychain.present)
    XCTAssertTrue(try marker.read())
  }

  func testPreparedFileRemovalHoldsReadOnlyIdentityUntilExplicitClose() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let protection = SyntheticVaultFileProtection()
    let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"), testProtection: protection)
    try marker.commitNew()
    let path = marker.directory.appendingPathComponent("vault.expected")
    let before = try Data(contentsOf: path)
    let prepared = try marker.prepareRemoval()
    try prepared.requireCurrent()
    try prepared.close(); try prepared.close()
    XCTAssertEqual(try Data(contentsOf: path), before)
    XCTAssertTrue(try marker.read())
    let keychain = RemovalKeychain()
    XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, prepared: prepared).failure, .storage)
    XCTAssertTrue(keychain.events.isEmpty)
    XCTAssertTrue(keychain.present)
  }

  func testPreparedFileRemovalRefusesReplacementBeforeAnyKeychainMutation() throws {
    for directorySwap in [false, true] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let protection = SyntheticVaultFileProtection()
      let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"), testProtection: protection)
      try marker.commitNew()
      let prepared = try marker.prepareRemoval()
      let original = directorySwap ? marker.directory : marker.directory.appendingPathComponent("vault.expected")
      let retained = root.appendingPathComponent("retained")
      try FileManager.default.moveItem(at: original, to: retained)
      try marker.commitNew()
      let keychain = RemovalKeychain()
      XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, prepared: prepared).failure, .storage)
      XCTAssertTrue(keychain.events.isEmpty)
      XCTAssertTrue(keychain.present)
      XCTAssertTrue(try marker.read())
      XCTAssertTrue(FileManager.default.fileExists(atPath: retained.path))
    }
  }

  func testPreparedFileRemovalRefusesAlteredMarkerBeforeAnyKeychainMutation() throws {
    for variant in ["bytes", "mode", "hardlink", "protection", "backup"] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let protection = SyntheticVaultFileProtection()
      let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"), testProtection: protection)
      try marker.commitNew()
      let prepared = try marker.prepareRemoval()
      let path = marker.directory.appendingPathComponent("vault.expected")
      switch variant {
      case "bytes":
        let descriptor = open(path.path, O_WRONLY | O_NOFOLLOW)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        let bytes = Data(repeating: 0, count: 16)
        let count = bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        XCTAssertEqual(count, 16); XCTAssertEqual(Darwin.close(descriptor), 0)
      case "mode": XCTAssertEqual(chmod(path.path, 0o644), 0)
      case "hardlink": XCTAssertEqual(link(path.path, marker.directory.appendingPathComponent("alias").path), 0)
      case "protection": try protection.remove(path)
      default:
        var url = path; var attributes = URLResourceValues(); attributes.isExcludedFromBackup = false
        try url.setResourceValues(attributes)
      }
      let keychain = RemovalKeychain()
      XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, prepared: prepared).failure, .storage)
      XCTAssertTrue(keychain.events.isEmpty)
      XCTAssertTrue(keychain.present)
      XCTAssertTrue(FileManager.default.fileExists(atPath: path.path))
    }
  }

  func testPreparedFileRemovalRechecksIdentityAfterPathBasedAttributeLookup() throws {
    for directorySwap in [false, true] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let protection = SyntheticVaultFileProtection()
      let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"), testProtection: protection)
      try marker.commitNew()
      let prepared = try marker.prepareRemoval()
      let original = directorySwap ? marker.directory : marker.directory.appendingPathComponent("vault.expected")
      var reached = false
      protection.onVerify = { url in
        guard url == original else { return }
        protection.onVerify = nil; reached = true
        try FileManager.default.moveItem(at: original, to: root.appendingPathComponent("retained"))
        try marker.commitNew()
      }
      let keychain = RemovalKeychain()
      XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, prepared: prepared).failure, .storage)
      XCTAssertTrue(reached)
      XCTAssertTrue(keychain.events.isEmpty)
      XCTAssertTrue(try marker.read())
    }
  }

  func testPreparedFileRemovalPreservesReplacementAfterKeychainDeletion() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let protection = SyntheticVaultFileProtection()
    let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"), testProtection: protection)
    try marker.commitNew()
    let prepared = try marker.prepareRemoval()
    let keychain = RemovalKeychain()
    keychain.onDelete = {
      let path = marker.directory.appendingPathComponent("vault.expected")
      try FileManager.default.moveItem(at: path, to: root.appendingPathComponent("retained"))
      try marker.commitNew()
    }
    XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, prepared: prepared).failure, .storage)
    XCTAssertFalse(keychain.present)
    XCTAssertEqual(keychain.events, ["key-delete", "key-absence", "key-absence"])
    XCTAssertTrue(try marker.read())
  }

  func testPreparedFileRemovalCannotAcceptDirectoryReplacementAtFinalCheck() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let protection = SyntheticVaultFileProtection()
    let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"), testProtection: protection)
    try marker.commitNew()
    let prepared = try marker.prepareRemoval()
    var reached = false
    marker.testBeforeRemoval = { step in
      guard step == "directory" else { return }
      reached = true
      try FileManager.default.moveItem(at: marker.directory, to: root.appendingPathComponent("retained"))
      try marker.commitNew()
    }
    let keychain = RemovalKeychain()
    XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, prepared: prepared).failure, .storage)
    XCTAssertTrue(reached)
    XCTAssertFalse(keychain.present)
    XCTAssertEqual(keychain.events, ["key-delete", "key-absence", "key-absence"])
    XCTAssertTrue(try marker.read())
  }

  func testPreparedFileRemovalCloseFailureCannotPublishSuccessOrRetryConsumedDescriptors() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let protection = SyntheticVaultFileProtection()
    let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"), testProtection: protection)
    try marker.commitNew()
    let prepared = try marker.prepareRemoval()
    var closeAttempts = 0
    marker.testBeforeRemoval = { step in
      if step == "close" { closeAttempts += 1; throw IOSVaultFailure.storage }
    }
    let keychain = RemovalKeychain()
    XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, prepared: prepared).failure, .storage)
    XCTAssertEqual(closeAttempts, 1)
    XCTAssertFalse(try marker.read())
    XCTAssertFalse(keychain.present)
    try prepared.close()
    XCTAssertEqual(closeAttempts, 1)
    XCTAssertThrowsError(try prepared.requireAbsent())
  }

  func testFileRemovalRefusesCorruptRelaxedLinkedOrSpecialMarkers() throws {
    for variant in ["corrupt", "mode", "hardlink", "symlink", "fifo", "directory", "protection", "backup"] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let protection = SyntheticVaultFileProtection()
      let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"), testProtection: protection)
      try marker.commitNew()
      let path = marker.directory.appendingPathComponent("vault.expected")
      let neighbor = marker.directory.appendingPathComponent("neighbor")
      try Data("neighbor-fixture".utf8).write(to: neighbor)
      switch variant {
      case "corrupt": try Data(repeating: 0, count: 16).write(to: path)
      case "mode": XCTAssertEqual(chmod(path.path, 0o644), 0)
      case "hardlink": XCTAssertEqual(link(path.path, marker.directory.appendingPathComponent("alias").path), 0)
      case "symlink": XCTAssertEqual(unlink(path.path), 0); XCTAssertEqual(symlink(neighbor.path, path.path), 0)
      case "fifo": XCTAssertEqual(unlink(path.path), 0); XCTAssertEqual(mkfifo(path.path, 0o600), 0)
      case "directory": XCTAssertEqual(unlink(path.path), 0); XCTAssertEqual(mkdir(path.path, 0o700), 0)
      case "protection": try protection.remove(path)
      default:
        var url = path; var values = URLResourceValues(); values.isExcludedFromBackup = false
        try url.setResourceValues(values)
      }
      XCTAssertThrowsError(try marker.removeVerified())
      var info = stat()
      XCTAssertEqual(lstat(path.path, &info), 0)
      XCTAssertEqual(try Data(contentsOf: neighbor), Data("neighbor-fixture".utf8))
    }
  }

  func testConfirmedRemovalDrainsAcrossBackgroundAndRejectsReentrantUse() {
    let keychain = RemovalKeychain()
    let marker = SyntheticVaultExpectations(present: true)
    let entered = expectation(description: "removal entered")
    let finished = expectation(description: "removal finished")
    let cancelled = expectation(description: "cancel joined removal drain")
    let drain = DispatchSemaphore(value: 0)
    marker.onRemoval = { entered.fulfill(); _ = drain.wait(timeout: .now() + 8) }
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
    onMain {
      coordinator.installSelectedReauthorization { _, completion in
        completion(.failure(.custodyMissing))
      }
    }
    onMain {
      coordinator.didBecomeActive()
      coordinator.removeConfirmedVault { result in
        XCTAssertNil(result.failure); finished.fulfill()
      }
    }
    wait(for: [entered], timeout: 8)
    onMain {
      XCTAssertTrue(coordinator.isBusy)
      coordinator.removeConfirmedVault { XCTAssertEqual($0.failure, .busy) }
      coordinator.exportAccount(id: Self.accountRevealId) { XCTAssertEqual($0.failure, .busy) }
      coordinator.didEnterBackground()
      coordinator.cancel { XCTAssertNil($0.failure); cancelled.fulfill() }
      XCTAssertTrue(coordinator.isBusy)
    }
    drain.signal()
    wait(for: [finished, cancelled], timeout: 8)
    let idle = expectation(for: NSPredicate { _, _ in
      self.onMainValue { !coordinator.isBusy }
    }, evaluatedWith: nil)
    wait(for: [idle], timeout: 8)
    onMain { XCTAssertFalse(coordinator.isBusy) }
    XCTAssertFalse(marker.present)
    XCTAssertEqual(keychain.events, ["key-delete", "key-absence", "key-absence", "key-absence"])
    onMain { coordinator.didBecomeActive() }
    XCTAssertNil(revealPhrase(coordinator, expected: .custodyMissing))
  }

  func testRemovalFailureLatchesCoordinatorClosedEvenIfPublicStorageAppearsEmpty() {
    let keychain = RemovalKeychain()
    let marker = SyntheticVaultExpectations(present: true)
    marker.failAfterRemoval = true
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
    let finished = expectation(description: "failed removal drained")
    onMain {
      coordinator.didBecomeActive()
      coordinator.removeConfirmedVault { result in
        XCTAssertEqual(result.failure, .storage); XCTAssertTrue(coordinator.hasCleanupFault); finished.fulfill()
      }
    }
    wait(for: [finished], timeout: 8)
    XCTAssertFalse(keychain.present)
    XCTAssertFalse(marker.present)
    let events = keychain.events
    onMain {
      coordinator.didEnterBackground(); coordinator.didBecomeActive()
      coordinator.removeConfirmedVault { XCTAssertEqual($0.failure, .storage) }
      coordinator.exportAccount(id: Self.accountRevealId) { XCTAssertEqual($0.failure, .storage) }
    }
    XCTAssertEqual(keychain.events, events)
  }

  func testAcceptedRemovalWithoutExpectationRetiresAuthenticatedCustody() {
    let keychain = RemovalKeychain()
    let marker = SyntheticVaultExpectations()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
    let finished = expectation(description: "missing expectation removal completed")
    onMain {
      coordinator.didBecomeActive()
      coordinator.removeConfirmedVault { result in
        XCTAssertNil(result.failure)
        XCTAssertFalse(coordinator.hasCleanupFault)
        finished.fulfill()
      }
    }
    wait(for: [finished], timeout: 8)
    XCTAssertEqual(keychain.events, ["key-delete", "key-absence", "key-absence", "key-absence"])
    XCTAssertFalse(keychain.present)
    XCTAssertFalse(marker.present)
  }

  private func receiveCases() -> [[String: Any]] {
    let document = try! JSONSerialization.jsonObject(with: fixture("receive-addresses", "json")) as! [String: Any]
    let cases = document["cases"] as! [[String: Any]]
    XCTAssertEqual(cases.count, 6)
    return cases
  }

  private func addressOwner(_ coordinator: IOSVaultCoordinator, registry: IOSCameraAdmissionRegistry,
                            clock: VaultTestClock, foreground: @escaping () -> Bool = { true },
                            begin: @escaping () -> VaultNativeLeaseResult = vault_address_scan_begin,
                            cancelNative: @escaping (VaultNativeToken) -> UInt32 = vault_native_cancel_handle,
                            revoke: @escaping (String) -> Void = { _ in },
                            protect: @escaping () -> Void = {},
                            work: IOSPrivateWork = IOSTestPrivateWork()) -> IOSVaultAddressScan {
    IOSVaultAddressScan(coordinator: coordinator, now: clock.now, foreground: foreground,
      cameraOccupied: { registry.hasOwner }, beginNative: begin,
      registerCamera: { registry.beginScan($0, purpose: .receiveAddress) },
      clearCamera: { registry.clearHandle($0)?() }, cancelNative: cancelNative,
      revoke: revoke, protect: protect, work: work, workEffects: IOSPrivateWorkEffects { _ in work })
  }

  private func acceptAddress(_ owner: IOSVaultAddressScan, registry: IOSCameraAdmissionRegistry,
                             address: String, id: String = "address") -> String {
    var handle = ""
    onMain {
      owner.start(id: id) { handle = try! $0.get().handle }
      let camera = registry.reserve(viewId: 80, handle: handle)!
      XCTAssertEqual(camera.purpose, .receiveAddress)
      XCTAssertTrue(registry.attach(camera) {})
      XCTAssertFalse(owner.acceptCandidate(handle, text: "zcash:" + address) { XCTFail("A URI cannot complete address capture"); return true })
      XCTAssertTrue(owner.allowsCamera(handle))
      XCTAssertTrue(owner.acceptCandidate(handle, text: address) { registry.complete(camera) })
      XCTAssertFalse(registry.hasOwner)
      owner.verify(id: id) { XCTAssertEqual($0.failure, .busy) }
      XCTAssertTrue(owner.cameraStopped(handle))
    }
    return handle
  }

  private func acknowledgeAddress(_ owner: IOSVaultAddressScan, id: String = "address", expected: IOSVaultFailure? = nil) {
    let done = expectation(description: "address cleanup joined by exact hidden ACK")
    onMain { owner.acknowledgeHidden(id: id) { XCTAssertEqual($0.failure, expected); done.fulfill() } }
    wait(for: [done], timeout: 8)
  }

  private func revealPhrase(_ coordinator: IOSVaultCoordinator, id: String = "phrase",
                            expected: IOSVaultFailure? = nil,
                            conceal: @escaping (IOSVaultFailure) -> Void = { _ in },
                            diagnostics: IOSPhraseDiagnosticTrace? = nil) -> IOSPhraseWords? {
    let done = expectation(description: "protected native phrase read")
    var words: IOSPhraseWords?
    onMain { coordinator.revealTestPhrase(
      id: id, conceal: conceal, diagnostics: diagnostics
    ) { result in
      XCTAssertEqual(result.failure, expected); words = try? result.get(); done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    return words
  }
  private func closePhrase(_ coordinator: IOSVaultCoordinator, id: String = "phrase", expected: IOSVaultFailure? = nil) {
    let done = expectation(description: "exact phrase cleanup and worker drain")
    onMain { coordinator.closePhrase(id: id) { XCTAssertEqual($0.failure, expected); done.fulfill() } }
    wait(for: [done], timeout: 8)
  }

  private func beginPassphrase(
    _ coordinator: IOSVaultCoordinator, id: String = "passphrase",
    terminal: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    onMain {
      XCTAssertNil(coordinator.beginPassphrase(
        id: id, completion: terminal))
    }
  }

  private func submitPassphrase(
    _ coordinator: IOSVaultCoordinator, first: String, confirmation: String,
    id: String = "passphrase", completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    let firstBytes = Array(first.utf8).withUnsafeBufferPointer { IOSPassphraseUTF8($0)! }
    let confirmationBytes = Array(confirmation.utf8).withUnsafeBufferPointer { IOSPassphraseUTF8($0)! }
    onMain {
      coordinator.submitPassphrase(
        id: id, first: firstBytes, confirmation: confirmationBytes, completion: completion)
    }
    firstBytes.close(); confirmationBytes.close()
  }

  private func submitFlutterExtraWord(
    _ owner: IOSExtraWordInputOwner, id: String, token: [UInt8],
    primary: String = " public café ", confirmation: String = " public café ",
    reply: @escaping ([String: Any]) -> Void
  ) throws {
    let fields: [String: Any] = ["version": 1, "id": id,
      "token": FlutterStandardTypedData(bytes: Data(token)),
      "primary": FlutterStandardTypedData(bytes: Data(primary.utf8)),
      "confirmation": FlutterStandardTypedData(bytes: Data(confirmation.utf8))]
    let packet = try XCTUnwrap(IOSCredentialWirePacket(FlutterStandardMethodCodec.sharedInstance()
      .encode(FlutterMethodCall(methodName: "extraWord.submit", arguments: fields))))
    defer { packet.finish() }
    let (_, decoded) = try XCTUnwrap(packet.methodCall())
    owner.submit(fields: decoded, packet: packet, reply: reply)
  }

  func testFlutterExtraWordRetriesUseFreshCapabilityAndRejectReplayBeforeRust() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let done = expectation(description: "extra word owner drained")
    let retried = expectation(description: "mismatched Rust attempt retired")
    let id = String(repeating: "ab", count: 32)
    var owner: IOSExtraWordInputOwner!, root: IOSVaultStorageGate.Owner!
    var token: [UInt8] = [], retryToken: [UInt8] = []
    sessions.passphraseSubmitOverride = { 16 }
    try onMain {
      root = try coordinator.storageGate.reserveOwner()
      owner = IOSExtraWordInputOwner(id: id, coordinator: coordinator, storageOwner: root) { _ in
        root.close(); done.fulfill()
      }
      owner.begin { token = Array(($0["token"] as! FlutterStandardTypedData).data) }
      XCTAssertEqual(token.count, 32)
      XCTAssertEqual(sessions.passphraseBegins, 0)
      try submitFlutterExtraWord(owner, id: id, token: token, confirmation: "public") { fields in
        XCTAssertEqual(fields["feedback"] as? String, "mismatch")
        retryToken = Array((fields["token"] as! FlutterStandardTypedData).data)
        retried.fulfill()
      }
    }
    wait(for: [retried], timeout: 8)
    try onMain {
      XCTAssertEqual(sessions.passphraseSubmits, 1)
      XCTAssertEqual(sessions.passphraseCancels, 1)
      XCTAssertTrue(!token.elementsEqual(retryToken))
      try submitFlutterExtraWord(owner, id: id, token: token) {
        XCTAssertEqual($0["status"] as? String, "failed")
      }
      XCTAssertEqual(sessions.passphraseSubmits, 1)
      owner.close()
    }
    wait(for: [done], timeout: 8)
    onMain {
      owner.awaitOpened { XCTAssertEqual($0["status"] as? String, "cancelled") }
      XCTAssertFalse(owner.hasWork)
      XCTAssertFalse(coordinator.hasCleanupFault)
    }
    _ = token.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
    _ = retryToken.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
    XCTAssertEqual(sessions.passphraseCancels, 1)
  }

  private func assertFlutterExtraWordFailureDrains(
    status: UInt32, expected: IOSVaultFailure, cleanupFails: Bool = false
  ) throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    let cancelling = expectation(description: "accepted attempt requests exact cleanup")
    let finished = expectation(description: "owner finishes after cleanup")
    let awaited = expectation(description: "accepted submission await settles")
    let allowCleanup = DispatchSemaphore(value: 0)
    defer { allowCleanup.signal() }
    sessions.passphrasePrepareStatus = status
    sessions.passphraseCancelOverride = { token in
      if sessions.passphraseCancels == 1 {
        cancelling.fulfill()
        _ = allowCleanup.wait(timeout: .now() + 8)
      }
      return cleanupFails ? 9 : vault_passphrase_context_cancel(token)
    }
    defer { sessions.passphraseCancelOverride = nil }
    let id = String(repeating: "ad", count: 32)
    var owner: IOSExtraWordInputOwner!, root: IOSVaultStorageGate.Owner!
    var token: [UInt8] = []
    var replies = 0, completions = 0, awaitedReplies = 0
    try onMain {
      coordinator.didBecomeActive()
      root = try coordinator.storageGate.reserveOwner()
      owner = IOSExtraWordInputOwner(id: id, coordinator: coordinator, storageOwner: root) { result in
        completions += 1
        XCTAssertEqual(result.failure, expected)
        root.close(); finished.fulfill()
      }
      owner.begin { token = Array(($0["token"] as! FlutterStandardTypedData).data) }
      try submitFlutterExtraWord(owner, id: id, token: token) {
        replies += 1
        XCTAssertEqual($0["status"] as? String, "accepted")
      }
      owner.awaitOpened {
        awaitedReplies += 1
        XCTAssertEqual($0["status"] as? String, expected == .cancelled ? "cancelled" : "failed")
        if expected != .cancelled { XCTAssertEqual($0["code"] as? String, expected.channelCode) }
        awaited.fulfill()
      }
    }
    wait(for: [cancelling], timeout: 8)
    onMain {
      XCTAssertEqual(replies, 1)
      XCTAssertEqual(completions, 0)
      XCTAssertEqual(awaitedReplies, 0)
      XCTAssertTrue(owner.hasWork)
    }
    allowCleanup.signal()
    wait(for: [finished, awaited], timeout: 8)
    onMain {
      XCTAssertEqual(replies, 1)
      XCTAssertEqual(completions, 1)
      XCTAssertEqual(awaitedReplies, 1)
      XCTAssertFalse(owner.hasWork)
      XCTAssertFalse(coordinator.isBusy)
      XCTAssertEqual(coordinator.hasCleanupFault, cleanupFails)
      if !cleanupFails { XCTAssertEqual(coordinator.passphraseContextKind(), .base) }
    }
    _ = token.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
  }

  func testFlutterExtraWordCancelledAcceptedAttemptSettlesAfterDrain() throws {
    try assertFlutterExtraWordFailureDrains(status: 2, expected: .cancelled)
  }

  func testFlutterExtraWordUnavailableAcceptedAttemptSettlesAfterDrain() throws {
    try assertFlutterExtraWordFailureDrains(status: 14, expected: .unavailable)
  }

  func testFlutterExtraWordAcceptedFailureCannotHideCleanupFault() throws {
    try assertFlutterExtraWordFailureDrains(status: 14, expected: .storage, cleanupFails: true)
  }

  func testFlutterExtraWordLongInputStartsRustOnlyOnSubmit() throws {
    let sessions = FaultVaultSessions(), clock = VaultTestClock()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(
      sessions: sessions, now: clock.now)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    let done = expectation(description: "long input opens")
    let id = String(repeating: "ca", count: 32)
    var owner: IOSExtraWordInputOwner!, root: IOSVaultStorageGate.Owner!
    var token: [UInt8] = []
    var replies = 0
    let reads = keychain.readPolicies.count
    try onMain {
      coordinator.didBecomeActive()
      root = try coordinator.storageGate.reserveOwner()
      owner = IOSExtraWordInputOwner(id: id, coordinator: coordinator, storageOwner: root) { result in
        XCTAssertNil(result.failure); root.close(); done.fulfill()
      }
      owner.begin { token = Array(($0["token"] as! FlutterStandardTypedData).data) }
      clock.set(1000)
      XCTAssertEqual(sessions.passphraseBegins, 0)
      try submitFlutterExtraWord(owner, id: id, token: token) {
        replies += 1
        XCTAssertEqual($0["status"] as? String, "accepted")
      }
      XCTAssertEqual(replies, 1)
    }
    wait(for: [done], timeout: 8)
    onMain {
      XCTAssertEqual(coordinator.passphraseContextKind(), .passphrase)
      XCTAssertEqual(sessions.passphraseBegins, 1)
      XCTAssertEqual(replies, 1)
      XCTAssertEqual(keychain.readPolicies.count - reads, 1)
    }
    _ = token.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
  }

  func testFlutterExtraWordSubmittedWorkStillExpiresAndDrains() throws {
    let sessions = FaultVaultSessions(), clock = VaultTestClock()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(
      sessions: sessions, now: clock.now)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    let reading = expectation(description: "submitted protected read")
    let done = expectation(description: "submitted action expires")
    let resume = DispatchSemaphore(value: 0)
    keychain.onCopy = { reading.fulfill(); _ = resume.wait(timeout: .now() + 8) }
    let id = String(repeating: "da", count: 32)
    var owner: IOSExtraWordInputOwner!, root: IOSVaultStorageGate.Owner!
    var token: [UInt8] = []
    var replies = 0
    try onMain {
      coordinator.didBecomeActive()
      root = try coordinator.storageGate.reserveOwner()
      owner = IOSExtraWordInputOwner(id: id, coordinator: coordinator, storageOwner: root) { result in
        XCTAssertEqual(result.failure, .expired); root.close(); done.fulfill()
      }
      owner.begin { token = Array(($0["token"] as! FlutterStandardTypedData).data) }
      try submitFlutterExtraWord(owner, id: id, token: token) {
        replies += 1
        XCTAssertEqual($0["status"] as? String, "accepted")
      }
    }
    wait(for: [reading], timeout: 8)
    clock.set(1000); resume.signal()
    wait(for: [done], timeout: 8)
    onMain {
      XCTAssertEqual(replies, 1)
      XCTAssertEqual(sessions.passphraseCancels, 1)
      XCTAssertFalse(coordinator.isBusy)
      XCTAssertFalse(coordinator.hasCleanupFault)
    }
    _ = token.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
  }

  func testPassphraseOpenUsesOneFreshReadAndGlobalCloseRestoresBase() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let baselineReads = keychain.readPolicies.count
    let opened = expectation(description: "selected passphrase context opens")
    beginPassphrase(coordinator) { result in XCTAssertNil(result.failure); opened.fulfill() }
    submitPassphrase(coordinator, first: "秘密 e\u{301}", confirmation: "秘密 é") { result in
      XCTFail("successful submit has no attempt-level terminal callback: \(result)")
    }
    wait(for: [opened], timeout: 8)
    onMain { XCTAssertEqual(coordinator.passphraseContextKind(), .passphrase) }
    XCTAssertEqual(keychain.readPolicies.count - baselineReads, 1)
    XCTAssertEqual(sessions.passphraseBegins, 1)
    XCTAssertEqual(sessions.passphraseSubmits, 1)
    XCTAssertEqual(sessions.passphrasePrepares, 1)
    XCTAssertEqual(sessions.passphraseCommits, 1)
    let closed = expectation(description: "selected context drains")
    onMain { coordinator.closePassphraseContext { result in
      XCTAssertEqual(try? result.get(), true); closed.fulfill()
    } }
    wait(for: [closed], timeout: 8)
    onMain { XCTAssertEqual(coordinator.passphraseContextKind(), .base) }
    XCTAssertEqual(sessions.passphraseCloseBegins, 1)
    XCTAssertGreaterThanOrEqual(sessions.passphraseCloseSteps, 2)
  }

  func testConfirmedWalletLockBeforeHiddenCloseDoesNotLatchAStorageFault() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let opened = expectation(description: "hidden context opens")
    beginPassphrase(coordinator) { result in XCTAssertNil(result.failure); opened.fulfill() }
    submitPassphrase(coordinator, first: "public lock fixture", confirmation: "public lock fixture") { _ in }
    wait(for: [opened], timeout: 8)
    onMain { XCTAssertEqual(coordinator.passphraseContextKind(), .passphrase) }
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    let closed = expectation(description: "confirmed Lock releases hidden metadata")
    onMain { coordinator.closePassphraseContext { result in
      XCTAssertNil(result.failure)
      closed.fulfill()
    } }
    wait(for: [closed], timeout: 8)
    onMain { XCTAssertFalse(coordinator.hasCleanupFault) }
  }

  func testDeviceLockNotificationJoinsAnInFlightHiddenCloseThroughTheRealAdapter() throws {
    let sessions = FaultVaultSessions(), admission = IOSRustAdmission()
    let (coordinator, _, store, directory) = try actualMultiWalletCoordinatorWithStore(
      sessions: sessions, admission: admission)
    let releaseCommit = DispatchSemaphore(value: 0)
    defer {
      releaseCommit.signal()
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    let competing = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) },
      testVault: coordinator, admission: admission, testPresentationSafe: { true }, testMultiWallet: store)
    let competingMessenger = NativeBridgeTestMessenger()
    onMain {
      competing.testProtectedDataAvailable = { true }
      competingMessenger.configure(competing, presenter: nil)
      competing.didBecomeActive()
      bridge.testAllScenesBackground = { true }
      bridge.testProtectedDataAvailable = { true }
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive(); coordinator.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    let opened = expectation(description: "actual hidden context before screen-off callbacks")
    beginPassphrase(coordinator) { result in XCTAssertNil(result.failure); opened.fulfill() }
    submitPassphrase(coordinator, first: "public lock fixture", confirmation: "public lock fixture") { _ in }
    wait(for: [opened], timeout: 8)

    let entered = expectation(description: "accepted close waits before its real native commit")
    let observationLock = NSLock()
    var claims: [UInt64] = []
    var steps: [VaultSessionTransitionResult] = []
    var order: [String] = []
    var closeReleased = false
    sessions.passphraseCloseStepOverride = { ticket, nowMs in
      let heldFirstClose = sessions.passphraseCloseSteps == 1
      if heldFirstClose {
        observationLock.lock(); order.append("closeHeld"); observationLock.unlock()
        entered.fulfill()
        XCTAssertEqual(releaseCommit.wait(timeout: .now() + 8), .success)
        observationLock.lock()
        XCTAssertEqual(steps.count, 1, "The held close must follow the actual Rust Lock receipt")
        observationLock.unlock()
      }
      let result = vault_session_transition(7, nowMs, ticket)
      // Only the deliberately held call must join this exact Lock. Later
      // callbacks can be stale after the fresh selection below; the real
      // adapter still validates and fences those callbacks.
      if heldFirstClose {
        XCTAssertEqual(result.status, 0)
        observationLock.lock(); order.append("closeJoined"); observationLock.unlock()
      }
      return result
    }
    let closed = expectation(description: "close joins the completed device Lock")
    onMain { coordinator.closePassphraseContext { result in
      XCTAssertEqual(try? result.get(), true)
      closed.fulfill()
    } }
    wait(for: [entered], timeout: 8)
    let locked = expectation(description: "a live bridge completes the real Rust Lock")
    var competingWon = false
    var notificationFences: Set<ObjectIdentifier> = []
    let observers = onMainValue { NativeBridgeTestMessenger.backgroundLockObservers }
    let originalHooks = onMainValue {
      observers.map { ($0, $0.testSessionLockDidClaim, $0.testSessionLockDidStep,
        $0.testMultiWalletBackgroundLock, $0.testDeferSessionLockStep, $0.testLifecycleLockDidFence) }
    }
    defer {
      onMain {
        for (observer, claimed, stepped, beforeStep, deferredStep, didFence) in originalHooks {
          observer.testSessionLockDidClaim = claimed
          observer.testSessionLockDidStep = stepped
          observer.testMultiWalletBackgroundLock = beforeStep
          observer.testDeferSessionLockStep = deferredStep
          observer.testLifecycleLockDidFence = didFence
        }
      }
    }
    onMain {
      for observer in observers {
        let isCompeting = observer === competing
        observer.testSessionLockDidClaim = { ticket in
          observationLock.lock(); defer { observationLock.unlock() }
          claims.append(ticket); order.append("claim")
          if isCompeting { competingWon = true }
        }
        observer.testMultiWalletBackgroundLock = {}
        observer.testDeferSessionLockStep = nil
        observer.testSessionLockDidStep = { result in
          observationLock.lock()
          XCTAssertFalse(closeReleased, "Lock must complete while the accepted close is still held")
          steps.append(result); order.append("step")
          let first = steps.count == 1
          observationLock.unlock()
          if first { locked.fulfill() }
        }
      }
      bridge.willResignActive()
      competing.testDeferSessionLockStep = { resumeStep in
        // The third fixture already owns the real lease. Join every device
        // notification fence before scheduling its step, without parking workers.
        for observer in observers {
          let identity = ObjectIdentifier(observer)
          observer.testLifecycleLockDidFence = {
            observationLock.lock(); defer { observationLock.unlock() }
            notificationFences.insert(identity)
          }
        }
        NotificationCenter.default.post(name: UIApplication.protectedDataWillBecomeUnavailableNotification,
                                        object: nil)
        let fenced = DispatchGroup()
        for observer in observers {
          fenced.enter()
          observer.testEnqueueRustWork { fenced.leave() }
        }
        fenced.notify(queue: .main) {
          observationLock.lock()
          XCTAssertTrue(notificationFences.contains(ObjectIdentifier(bridge)))
          XCTAssertTrue(notificationFences.contains(ObjectIdentifier(competing)))
          observationLock.unlock()
          bridge.didEnterBackground()
          resumeStep()
        }
      }
      competing.testRequestLifecycleLock()
    }
    wait(for: [locked], timeout: 8)
    let allLocksFinished = expectation(for: NSPredicate { _, _ in
      self.onMainValue { observers.allSatisfy {
        !$0.testMultiWalletBackgroundLockIsPending && $0.testBackgroundLockWorkersDrained
      } }
    }, evaluatedWith: nil)
    wait(for: [allLocksFinished], timeout: 8)
    observationLock.lock()
    XCTAssertTrue(competingWon)
    XCTAssertEqual(claims.count, 1)
    XCTAssertEqual(steps.count, 1)
    XCTAssertEqual(steps.first?.ticket, claims.first)
    XCTAssertEqual(steps.first?.status, 0)
    XCTAssertEqual(steps.first?.flags, 0)
    XCTAssertEqual(order, ["closeHeld", "claim", "step"])
    closeReleased = true
    observationLock.unlock()
    XCTAssertEqual(vault_passphrase_context_status().kind, 0)
    releaseCommit.signal()
    wait(for: [closed], timeout: 8)
    observationLock.lock()
    XCTAssertEqual(order, ["closeHeld", "claim", "step", "closeJoined"])
    observationLock.unlock()
    onMain {
      XCTAssertFalse(coordinator.hasCleanupFault)
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockHasCleanupFault)
      bridge.didBecomeActive(); coordinator.didBecomeActive()
    }
    try unlockFixedSelectedWallet(store)
    let reopened = expectation(description: "actual hidden context reopens after device-lock callbacks")
    beginPassphrase(coordinator) { result in XCTAssertNil(result.failure); reopened.fulfill() }
    submitPassphrase(coordinator, first: "public lock fixture", confirmation: "public lock fixture") { _ in }
    wait(for: [reopened], timeout: 8)
    onMain { XCTAssertEqual(coordinator.passphraseContextKind(), .passphrase) }
  }

  func testUnconfirmedHiddenCloseFailuresStillLatchStorageFault() throws {
    for status: UInt32 in [8, 9] {
      let sessions = FaultVaultSessions()
      let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
      let opened = expectation(description: "hidden context before unconfirmed close")
      beginPassphrase(coordinator) { result in XCTAssertNil(result.failure); opened.fulfill() }
      submitPassphrase(coordinator, first: "public failure fixture", confirmation: "public failure fixture") { _ in }
      wait(for: [opened], timeout: 8)
      let driver = ScriptedCloseTransitions(status: status)
      sessions.sessionTransitionOverride = driver.call
      let closed = expectation(description: "unconfirmed close fails closed")
      onMain { coordinator.closePassphraseContext { result in
        XCTAssertEqual(result.failure, .storage)
        closed.fulfill()
      } }
      wait(for: [closed], timeout: 8)
      onMain { XCTAssertTrue(coordinator.hasCleanupFault) }
    }
  }

  func testPassphrasePendingStatusNeverPublishesBaseOrPassphrase() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      sessions: sessions)
    sessions.passphraseStatusOverride = {
      VaultPassphraseContextStateResult(status: 4, kind: 1, generation: 0)
    }
    onMain { XCTAssertEqual(coordinator.passphraseContextKind(), .unavailable) }
  }

  func testKnownStaleHiddenCloseCancelsCallerWithoutFaultingCurrentSelection() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let opened = expectation(description: "current hidden selection")
    beginPassphrase(coordinator) { result in XCTAssertNil(result.failure); opened.fulfill() }
    submitPassphrase(coordinator, first: "public stale fixture", confirmation: "public stale fixture") { _ in }
    wait(for: [opened], timeout: 8)
    let driver = ScriptedCloseTransitions(status: 15)
    sessions.sessionTransitionOverride = driver.call
    let closed = expectation(description: "stale close caller is cancelled")
    onMain { coordinator.closePassphraseContext { result in
      XCTAssertEqual(result.failure, .cancelled)
      closed.fulfill()
    } }
    wait(for: [closed], timeout: 8)
    onMain {
      XCTAssertFalse(coordinator.hasCleanupFault)
      XCTAssertFalse(coordinator.isBusy)
      XCTAssertEqual(coordinator.passphraseContextKind(), .passphrase)
    }
  }

  func testSessionTransitionAdapterConvertsClockAndRejectsMalformedResults() {
    let unknownStatuses: [UInt32] = [3, 6, 7, 8, 10, UInt32.max]
    for malformed in 0..<(4 + unknownStatuses.count) {
      var commands: [(UInt32, UInt64, UInt64)] = []
      let transitions = IOSSessionTransitions(report: { command, now, ticket in
        commands.append((command, now, ticket))
        var result = VaultSessionTransitionResult(status: 0, flags: 0, ticket: 0,
          revision: 1, generation: 1, wallet_epoch: 1, changed: 0, reserved: 0)
        if command == 8 {
          switch malformed {
          case 0: result.flags = 64
          case 1: result.changed = 2
          case 2: result.reserved = 1
          case 3: result.ticket = UInt64.max
          default: result.status = unknownStatuses[malformed - 4]
          }
        }
        return result
      }, now: { 501.25 })
      let result = transitions.state()
      XCTAssertEqual(result.status, 9)
      XCTAssertNotEqual(result.flags & IOSSessionTransitions.Flag.cleanupFault, 0)
      XCTAssertEqual(commands.map { $0.0 }, [8, 11])
      XCTAssertTrue(commands.allSatisfy { $0.1 == 501_250 && $0.2 == 0 })
    }
  }

  func testSessionTransitionClaimNeverUsesPendingOrZeroTicketAsAnExecutor() throws {
    var cleanupFailures = 0
    var claimStatus: UInt32 = 4
    let transitions = IOSSessionTransitions(report: { command, _, _ in
      if command == 11 { cleanupFailures += 1 }
      return VaultSessionTransitionResult(status: command == 2 ? claimStatus : 0,
        flags: 1, ticket: 0, revision: 1, generation: 1, wallet_epoch: 1, changed: 0, reserved: 0)
    })
    XCTAssertNil(try transitions.claim())
    XCTAssertEqual(cleanupFailures, 0)
    claimStatus = 0
    XCTAssertThrowsError(try transitions.claim())
    XCTAssertEqual(cleanupFailures, 1)
    let grants: [IOSSessionTransitions.Command] = [.claim, .closeRequest, .admissionBegin]
    let exact: [IOSSessionTransitions.Command] = [.step, .closeStep, .receipt]
    for command in grants + exact {
      var failures: [UInt64] = []
      var responseTicket: UInt64 = grants.contains(command) ? 0 : 72
      let driver = IOSSessionTransitions(report: { event, _, ticket in
        if event == 11 { failures.append(ticket) }
        return VaultSessionTransitionResult(status: 0, flags: 0,
          ticket: event == command.rawValue ? responseTicket : 0,
          revision: 1, generation: 1, wallet_epoch: 1, changed: 0, reserved: 0)
      })
      let requested: UInt64 = exact.contains(command) ? 71 : 0
      XCTAssertEqual(driver.call(command, ticket: requested).status, 9)
      XCTAssertEqual(failures, [0])
      responseTicket = 71
      XCTAssertEqual(driver.call(command, ticket: requested).status, 0)
      XCTAssertEqual(failures, [0])
    }
  }

  func testPassphraseGlobalCloseUsesCurrentSelectionAndStalePendingCancelCannotCloseReplacement() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let opened = expectation(description: "first selection opens")
    beginPassphrase(coordinator, id: "open-a") { result in
      XCTAssertNil(result.failure); opened.fulfill()
    }
    submitPassphrase(coordinator, first: "same", confirmation: "same", id: "open-a") { _ in }
    wait(for: [opened], timeout: 8)
    let globallyClosed = expectation(description: "fresh close correlation closes current selection")
    onMain { coordinator.closePassphraseContext { result in
      XCTAssertEqual(try? result.get(), true); globallyClosed.fulfill()
    } }
    wait(for: [globallyClosed], timeout: 8)
    onMain { XCTAssertEqual(coordinator.passphraseContextKind(), .base) }

    let replacementCancelled = expectation(description: "replacement eventually cancelled")
    beginPassphrase(coordinator, id: "open-b") { result in
      XCTAssertEqual(result.failure, .cancelled); replacementCancelled.fulfill()
    }
    onMain {
      coordinator.cancelPassphrase(id: "open-a") { result in
        XCTAssertEqual(try? result.get(), false)
      }
      XCTAssertTrue(coordinator.isBusy)
      coordinator.cancelPassphrase(id: "open-b") { result in
        XCTAssertEqual(try? result.get(), true)
      }
    }
    wait(for: [replacementCancelled], timeout: 8)
    XCTAssertFalse(coordinator.isBusy)
  }

  func testPassphraseCloseKeepsExactOpaqueIdAndSelectionUntilPendingClaimsDrain() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let opened = expectation(description: "selection opens before bounded close")
    beginPassphrase(coordinator) { result in XCTAssertNil(result.failure); opened.fulfill() }
    submitPassphrase(coordinator, first: "same", confirmation: "same") { _ in }
    wait(for: [opened], timeout: 8)

    let terminalAttempt = expectation(description: "close reaches terminal attempt")
    let allowTerminal = DispatchSemaphore(value: 0)
    var closeIDs: [UInt64] = []
    sessions.passphraseCloseStepOverride = { ticket, nowMs in
      closeIDs.append(ticket)
      if sessions.passphraseCloseSteps < 3 {
        var result = vault_session_transition(8, nowMs, 0)
        result.status = 4; result.ticket = ticket
        return result
      }
      if sessions.passphraseCloseSteps == 3 {
        terminalAttempt.fulfill()
        _ = allowTerminal.wait(timeout: .now() + 8)
      }
      return vault_session_transition(7, nowMs, ticket)
    }
    let closed = expectation(description: "close publishes only after terminal result")
    var callbacks = 0
    onMain {
      coordinator.closePassphraseContext { result in
        callbacks += 1
        XCTAssertEqual(try? result.get(), true)
        closed.fulfill()
      }
    }
    wait(for: [terminalAttempt], timeout: 8)
    XCTAssertEqual(callbacks, 0)
    XCTAssertTrue(coordinator.isBusy)
    XCTAssertEqual(sessions.passphraseCloseBegins, 1)
    XCTAssertEqual(sessions.passphraseCloseSteps, 3)
    allowTerminal.signal()
    wait(for: [closed], timeout: 8)
    onMain { XCTAssertEqual(coordinator.passphraseContextKind(), .base) }
    XCTAssertEqual(callbacks, 1)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertEqual(Set(closeIDs).count, 1)
    XCTAssertTrue(closeIDs.allSatisfy { $0 != 0 })
  }

  func testPassphraseMismatchNeverReadsCustodyAndExactCancelDrainsToken() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let baselineReads = keychain.readPolicies.count
    let terminal = expectation(description: "pending owner cancellation")
    beginPassphrase(coordinator) { result in
      XCTAssertEqual(result.failure, .cancelled); terminal.fulfill()
    }
    let mismatch = expectation(description: "Rust decides mismatch")
    submitPassphrase(coordinator, first: "first", confirmation: "second") { result in
      XCTAssertEqual(result.failure, .passphraseMismatch); mismatch.fulfill()
    }
    wait(for: [mismatch], timeout: 8)
    XCTAssertEqual(keychain.readPolicies.count, baselineReads)
    let drained = expectation(description: "exact pending token drain")
    onMain { coordinator.cancelPassphrase(id: "passphrase") { result in
      XCTAssertEqual(try? result.get(), true); drained.fulfill()
    } }
    wait(for: [terminal, drained], timeout: 8)
    XCTAssertEqual(sessions.passphraseCancels, 1)
    XCTAssertFalse(coordinator.isBusy)
  }

  func testPassphraseCancelKeepsExactTokenAcrossExpiredAndPendingUntilTerminalDrain() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator)
    let terminal = expectation(description: "pending passphrase retires after exact drain")
    beginPassphrase(coordinator) { result in
      XCTAssertEqual(result.failure, .cancelled); terminal.fulfill()
    }
    var exactToken: VaultNativeToken?
    let statuses: [UInt32] = [5, 4, 0]
    sessions.passphraseCancelOverride = { token in
      if let exactToken {
        XCTAssertEqual(withUnsafeBytes(of: token) { Array($0) },
                       withUnsafeBytes(of: exactToken) { Array($0) })
      } else {
        exactToken = token
      }
      return statuses[sessions.passphraseCancels - 1]
    }
    let drained = expectation(description: "expired claim remains owned until terminal cancel")
    onMain { coordinator.cancelPassphrase(id: "passphrase") { result in
      XCTAssertEqual(try? result.get(), true); drained.fulfill()
    } }
    wait(for: [terminal, drained], timeout: 8)
    XCTAssertEqual(sessions.passphraseCancels, 3)
    XCTAssertFalse(coordinator.isBusy)
    sessions.passphraseCancelOverride = nil
  }

  func testPassphraseCancelKeepsExactTokenAcrossRepeatedPendingUntilTerminalDrain() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator)
    let terminal = expectation(description: "pending passphrase retires")
    beginPassphrase(coordinator) { result in
      XCTAssertEqual(result.failure, .cancelled); terminal.fulfill()
    }
    var exactToken: VaultNativeToken?
    let statuses: [UInt32] = [4, 4, 0]
    sessions.passphraseCancelOverride = { token in
      if let exactToken {
        XCTAssertEqual(withUnsafeBytes(of: token) { Array($0) },
                       withUnsafeBytes(of: exactToken) { Array($0) })
      } else {
        exactToken = token
      }
      return statuses[sessions.passphraseCancels - 1]
    }
    let drained = expectation(description: "pending claims drain before success")
    onMain { coordinator.cancelPassphrase(id: "passphrase") { result in
      XCTAssertEqual(try? result.get(), true); drained.fulfill()
    } }
    wait(for: [terminal, drained], timeout: 8)
    XCTAssertEqual(sessions.passphraseCancels, 3)
    XCTAssertFalse(coordinator.isBusy)
    sessions.passphraseCancelOverride = nil
  }

  func testPassphraseConcurrentTerminalCancelsAreIdempotentForTheExactOwner() {
    var token = VaultNativeToken()
    withUnsafeMutableBytes(of: &token.bytes) { $0[0] = 0xa5 }
    let stateLock = NSLock()
    var calls = 0
    let firstNativeEntered = DispatchSemaphore(value: 0)
    let secondEntered = DispatchSemaphore(value: 0)
    let allowFirstTerminal = DispatchSemaphore(value: 0)
    let firstCompleted = DispatchSemaphore(value: 0)
    let owner = IOSPassphraseContextOwner(
      id: "concurrent-cancel", token: &token
    ) { _ in
      stateLock.lock()
      calls += 1
      let call = calls
      stateLock.unlock()
      if call == 1 {
        firstNativeEntered.signal()
        XCTAssertEqual(allowFirstTerminal.wait(timeout: .now() + 8), .success)
        return 0
      }
      secondEntered.signal()
      XCTAssertEqual(firstCompleted.wait(timeout: .now() + 8), .success)
      return 15
    }

    let first = expectation(description: "first terminal cancel closes owner")
    let second = expectation(description: "stale terminal cancel observes closed owner")
    var results = [Bool]()
    let resultsLock = NSLock()
    DispatchQueue.global().async {
      let result = owner.cancel()
      resultsLock.lock(); results.append(result); resultsLock.unlock()
      firstCompleted.signal()
      first.fulfill()
    }
    XCTAssertEqual(firstNativeEntered.wait(timeout: .now() + 8), .success)
    DispatchQueue.global().async {
      let result = owner.cancel()
      resultsLock.lock(); results.append(result); resultsLock.unlock()
      second.fulfill()
    }
    XCTAssertEqual(secondEntered.wait(timeout: .now() + 8), .success)
    allowFirstTerminal.signal()
    wait(for: [first, second], timeout: 8)
    XCTAssertEqual(calls, 2)
    XCTAssertEqual(results, [true, true])
  }

  func testPassphraseCancelPollingNeverBlocksMainRetirement() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator)
    let terminal = expectation(description: "pending passphrase retires")
    beginPassphrase(coordinator) { result in
      XCTAssertEqual(result.failure, .cancelled); terminal.fulfill()
    }
    let workerEntered = expectation(description: "serial cleanup worker owns native cancel")
    let mainReturned = expectation(description: "main retirement remains responsive")
    let allowWorker = DispatchSemaphore(value: 0)
    sessions.passphraseCancelOverride = { _ in
      if sessions.passphraseCancels == 1 {
        workerEntered.fulfill()
        _ = allowWorker.wait(timeout: .now() + 8)
        return 4
      }
      return 0
    }
    let drained = expectation(description: "worker publishes terminal cleanup once")
    var callbacks = 0
    onMain {
      coordinator.cancelPassphrase(id: "passphrase") { result in
        callbacks += 1
        XCTAssertEqual(try? result.get(), true)
        drained.fulfill()
      }
      mainReturned.fulfill()
    }
    wait(for: [mainReturned, workerEntered], timeout: 8)
    XCTAssertEqual(callbacks, 0)
    XCTAssertTrue(coordinator.isBusy)
    allowWorker.signal()
    wait(for: [terminal, drained], timeout: 8)
    XCTAssertEqual(sessions.passphraseCancels, 2)
    XCTAssertEqual(callbacks, 1)
    XCTAssertFalse(coordinator.isBusy)
    sessions.passphraseCancelOverride = nil
  }

  func testPassphraseRootFailureIsTerminalAfterProviderRecoveryAndClockAdvance() throws {
    let sessions = FaultVaultSessions(), clock = VaultTestClock()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(
      sessions: sessions, now: clock.now)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let baselineReads = keychain.readPolicies.count
    let terminal = expectation(description: "Root64 failure drains the exact passphrase owner")
    beginPassphrase(coordinator) { result in
      XCTAssertEqual(result.failure, .custodyCorrupt); terminal.fulfill()
    }
    keychain.protectedCopyFailure = errSecAuthFailed
    submitPassphrase(coordinator, first: "same", confirmation: "same") { result in
      XCTFail("A corrupt Root64 read is terminal, not attempt-level: \(result)")
    }
    wait(for: [terminal], timeout: 8)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertFalse(coordinator.hasCleanupFault)
    XCTAssertEqual(sessions.passphraseBegins, 1)
    XCTAssertEqual(sessions.passphraseSubmits, 1)
    XCTAssertEqual(sessions.passphrasePrepares, 0)
    XCTAssertEqual(sessions.passphraseCommits, 0)
    XCTAssertEqual(sessions.passphraseCancels, 1)
    XCTAssertEqual(keychain.readPolicies.count - baselineReads, 1)
    clock.set(10_000)
    keychain.protectedCopyFailure = nil
    let rejectedRetry = expectation(description: "terminal owner rejects explicit retry")
    onMain {
      coordinator.retryPassphraseAuthentication(id: "passphrase") { result in
        XCTAssertEqual(result.failure, .cancelled)
        rejectedRetry.fulfill()
      }
    }
    wait(for: [rejectedRetry], timeout: 8)
    XCTAssertEqual(keychain.readPolicies.count - baselineReads, 1,
      "Provider recovery and a later clock must not trigger a Root64 retry")
    XCTAssertEqual(sessions.passphraseBegins, 1)
    XCTAssertEqual(sessions.passphraseSubmits, 1)
    XCTAssertEqual(sessions.passphrasePrepares, 0)
    XCTAssertEqual(sessions.passphraseCommits, 0)
    XCTAssertEqual(sessions.passphraseCancels, 1)
  }

  func testPassphraseStaleAttemptDeliveryCannotPublishOrCancelAfterTerminalRootFailure() throws {
    let sessions = FaultVaultSessions()
    var attemptDeliveries = [() -> Void]()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(
      sessions: sessions,
      capturePassphraseAttemptDelivery: { attemptDeliveries.append($0) })
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let baselineReads = keychain.readPolicies.count

    keychain.protectedCopyFailure = errSecAuthFailed
    let terminal = expectation(description: "Root64 failure retires the passphrase owner")
    beginPassphrase(coordinator) { result in
      XCTAssertEqual(result.failure, .custodyCorrupt); terminal.fulfill()
    }
    submitPassphrase(coordinator, first: "same", confirmation: "same") { result in
      XCTFail("A corrupt Root64 read is terminal, not retry-ready: \(result)")
    }
    wait(for: [terminal], timeout: 8)
    XCTAssertEqual(attemptDeliveries.count, 1)
    let staleDelivery = attemptDeliveries[0]

    onMain {
      staleDelivery()
      XCTAssertFalse(coordinator.isBusy)
    }
    XCTAssertEqual(sessions.passphraseBegins, 1)
    XCTAssertEqual(sessions.passphraseSubmits, 1)
    XCTAssertEqual(sessions.passphrasePrepares, 0)
    XCTAssertEqual(sessions.passphraseCommits, 0)
    XCTAssertEqual(sessions.passphraseCancels, 1)
    XCTAssertEqual(keychain.readPolicies.count - baselineReads, 1)
    keychain.protectedCopyFailure = nil
    let rejectedRetry = expectation(description: "retired owner rejects retry")
    onMain {
      coordinator.retryPassphraseAuthentication(id: "passphrase") { result in
        XCTAssertEqual(result.failure, .cancelled)
        rejectedRetry.fulfill()
      }
    }
    wait(for: [rejectedRetry], timeout: 8)
    XCTAssertEqual(attemptDeliveries.count, 1)
    XCTAssertEqual(keychain.readPolicies.count - baselineReads, 1)
    XCTAssertEqual(sessions.passphraseCancels, 1)
    attemptDeliveries.removeAll()
  }

  func testPassphraseInputRemainsUntimedUntilExplicitSubmitStartsProtectedRead() throws {
    let sessions = FaultVaultSessions(), clock = VaultTestClock()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(
      sessions: sessions, now: clock.now)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let baselineReads = keychain.readPolicies.count
    let terminal = expectation(description: "old input still opens")
    onMain {
      XCTAssertNil(coordinator.beginPassphrase(id: "passphrase") { result in
        XCTAssertNil(result.failure); terminal.fulfill()
      })
    }
    clock.set(220)
    submitPassphrase(coordinator, first: "same", confirmation: "same") { result in
      XCTFail("successful submit has no attempt-level terminal callback: \(result)")
    }
    wait(for: [terminal], timeout: 8)
    XCTAssertEqual(sessions.passphraseBegins, 1)
    XCTAssertEqual(sessions.passphraseSubmits, 1)
    XCTAssertEqual(keychain.readPolicies.count - baselineReads, 1)
    XCTAssertEqual(sessions.passphraseCancels, 0)
  }

  func testPassphraseExpiredExactActionRejectsLateProtectedReadAndDrainsOwner() throws {
    let sessions = FaultVaultSessions(), clock = VaultTestClock()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(
      sessions: sessions, now: clock.now)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let baselineReads = keychain.readPolicies.count
    let reading = expectation(description: "protected read started")
    let resume = DispatchSemaphore(value: 0)
    let terminal = expectation(description: "expired action drains exact owner")
    keychain.onCopy = { reading.fulfill(); _ = resume.wait(timeout: .now() + 8) }
    beginPassphrase(coordinator) { result in
      XCTAssertEqual(result.failure, .expired)
      terminal.fulfill()
    }
    submitPassphrase(coordinator, first: "same", confirmation: "same") { result in
      XCTFail("expired action is terminal, not retry-only: \(result)")
    }
    wait(for: [reading], timeout: 8)
    clock.set(220)
    resume.signal()
    wait(for: [terminal], timeout: 8)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertFalse(coordinator.hasCleanupFault)
    XCTAssertEqual(sessions.passphraseBegins, 1)
    XCTAssertEqual(sessions.passphraseSubmits, 1)
    XCTAssertEqual(keychain.readPolicies.count - baselineReads, 1)
    XCTAssertEqual(sessions.passphrasePrepares, 0)
    XCTAssertEqual(sessions.passphraseCommits, 0)
    XCTAssertEqual(sessions.passphraseCancels, 1)
  }

  func testPassphraseNativeExpiryRetiresOriginalTokenWithoutProtectedRead() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let baselineReads = keychain.readPolicies.count
    sessions.passphraseSubmitOverride = { 5 }
    let terminal = expectation(description: "native deadline retires original token")
    beginPassphrase(coordinator) { result in
      XCTAssertEqual(result.failure, .expired); terminal.fulfill()
    }
    submitPassphrase(coordinator, first: "same", confirmation: "same") { _ in
      XCTFail("native expiry is terminal")
    }
    wait(for: [terminal], timeout: 8)
    XCTAssertEqual(sessions.passphraseBegins, 1)
    XCTAssertEqual(sessions.passphraseSubmits, 1)
    XCTAssertEqual(keychain.readPolicies.count, baselineReads)
    XCTAssertEqual(sessions.passphraseCancels, 1)
    XCTAssertFalse(coordinator.isBusy)
  }

  func testPassphraseBackgroundDuringCredentialReadCancelsAndDrainsBeforeReplacement() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let reading = expectation(description: "fresh protected read")
    let terminal = expectation(description: "late protected result rejected")
    let drained = expectation(description: "exact pending owner drained")
    let resume = DispatchSemaphore(value: 0)
    keychain.onCopy = { reading.fulfill(); _ = resume.wait(timeout: .now() + 8) }
    beginPassphrase(coordinator) { result in
      XCTAssertEqual(result.failure, .cancelled); terminal.fulfill()
    }
    submitPassphrase(coordinator, first: "same", confirmation: "same") { _ in }
    wait(for: [reading], timeout: 8)
    onMain {
      coordinator.willResignActive(allowIdleReset: false, preserveAdmittedOperation: false)
      coordinator.didEnterBackground(allowIdleReset: false)
      coordinator.cancelPassphrase(id: "passphrase") { result in
        XCTAssertEqual(try? result.get(), true)
        drained.fulfill()
      }
      coordinator.didBecomeActive()
      XCTAssertNotNil(coordinator.beginPassphrase(
        id: "replacement") { _ in })
    }
    resume.signal()
    wait(for: [terminal, drained], timeout: 8)
    XCTAssertEqual(sessions.passphrasePrepares, 0)
    XCTAssertEqual(sessions.passphraseCancels, 1)
    XCTAssertFalse(coordinator.isBusy)
  }

  func testPassphraseSelectedContextClosesOnBackgroundAndReturnsToBaseWithoutBootstrap() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let baselineReads = keychain.readPolicies.count
    let opened = expectation(description: "selected context opens")
    beginPassphrase(coordinator) { result in XCTAssertNil(result.failure); opened.fulfill() }
    submitPassphrase(coordinator, first: "same", confirmation: "same") { _ in }
    wait(for: [opened], timeout: 8)
    let closed = expectation(description: "background close drain")
    onMain {
      coordinator.didEnterBackground(allowIdleReset: false)
      func observe() {
        if !coordinator.isBusy && coordinator.passphraseContextKind() == .base { closed.fulfill(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01, execute: observe)
      }
      observe()
    }
    wait(for: [closed], timeout: 8)
    XCTAssertEqual(sessions.passphraseCloseBegins, 1)
    XCTAssertGreaterThanOrEqual(sessions.passphraseCloseSteps, 2)
    XCTAssertEqual(keychain.readPolicies.count - baselineReads, 1)
  }

  func testPassphraseSelectionSurvivesInactivityAndStillClosesOnBackground() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let baselineReads = keychain.readPolicies.count
    let opened = expectation(description: "selected context opens")
    beginPassphrase(coordinator) { result in XCTAssertNil(result.failure); opened.fulfill() }
    submitPassphrase(coordinator, first: "same", confirmation: "same") { _ in }
    wait(for: [opened], timeout: 8)
    onMain { coordinator.willResignActive(allowIdleReset: false, preserveAdmittedOperation: false) }
    awaitCleanup(coordinator)
    onMain {
      XCTAssertEqual(coordinator.passphraseContextKind(), .passphrase)
      XCTAssertEqual(sessions.passphraseCloseBegins, 0)
      XCTAssertEqual(sessions.passphraseCloseSteps, 0)
    }
    let closed = expectation(description: "actual background closes the selected context")
    onMain {
      coordinator.didEnterBackground(allowIdleReset: false)
      coordinator.didEnterBackground(allowIdleReset: false)
      func observe() {
        if !coordinator.isBusy && coordinator.passphraseContextKind() == .base {
          closed.fulfill(); return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01, execute: observe)
      }
      observe()
    }
    wait(for: [closed], timeout: 8)
    XCTAssertEqual(sessions.passphraseCloseBegins, 1)
    XCTAssertGreaterThanOrEqual(sessions.passphraseCloseSteps, 2)
    XCTAssertEqual(keychain.readPolicies.count - baselineReads, 1)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testPassphraseBackgroundCloseUsesNativeOwnerWhenPublicStatusIsUnavailable() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let opened = expectation(description: "selection opens before unavailable status")
    beginPassphrase(coordinator) { result in XCTAssertNil(result.failure); opened.fulfill() }
    submitPassphrase(coordinator, first: "same", confirmation: "same") { _ in }
    wait(for: [opened], timeout: 8)
    sessions.passphraseStatusOverride = {
      VaultPassphraseContextStateResult(status: 14, kind: 0, generation: 0)
    }
    let closed = expectation(description: "native owner closes despite unavailable public status")
    onMain {
      coordinator.didEnterBackground(allowIdleReset: false)
      func observe() {
        if sessions.passphraseCloseSteps > 0, !coordinator.isBusy {
          closed.fulfill()
          return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01, execute: observe)
      }
      observe()
    }
    wait(for: [closed], timeout: 8)
    sessions.passphraseStatusOverride = nil
    onMain { XCTAssertEqual(coordinator.passphraseContextKind(), .base) }
    XCTAssertEqual(sessions.passphraseCloseBegins, 1)
    XCTAssertGreaterThanOrEqual(sessions.passphraseCloseSteps, 2)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testProtectedPhraseReadUsesFreshContextsExactOwnerAndOnlyIndividualIndices() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let setupReads = keychain.readPolicies.count
    for _ in 0..<2 {
      let words = try XCTUnwrap(revealPhrase(coordinator))
      XCTAssertTrue(coordinator.isBusy)
      for position in 0..<24 { XCTAssertEqual(words.wordIndex(at: position), position == 23 ? 102 : 0) }
      XCTAssertNil(words.wordIndex(at: -1)); XCTAssertNil(words.wordIndex(at: 24))
      XCTAssertEqual(vault_phrase_reveal_begin().status, 4)
      XCTAssertEqual(vault_custody_create().status, 4)
      closePhrase(coordinator)
      XCTAssertNil(words.wordIndex(at: 0)); XCTAssertFalse(coordinator.isBusy)
    }
    let phraseReads = keychain.readPolicies.dropFirst(setupReads)
    XCTAssertTrue(phraseReads.allSatisfy {
      $0.hasAuthenticationContext && $0.noninteractive && !$0.hasAccessControl
    })
    XCTAssertEqual(sessions.phraseBegins, 2); XCTAssertEqual(sessions.phraseWrites, 2)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testRestoredPhraseCloseKeepsViewingReadyThroughLockedReclassification() throws {
    let (store, _, directory) = try actualMultiWalletStore()
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(),
      sessions: sessions, testMultiWallet: store)
    installFixedSelectedReauthorization(on: coordinator, store: store)
    onMain { coordinator.didBecomeActive() }

    XCTAssertEqual(vault_viewing_status(), 0)
    let words = try XCTUnwrap(revealPhrase(coordinator))
    XCTAssertEqual(words.wordIndex(at: 0), 0)
    XCTAssertEqual(words.wordIndex(at: 23), 102)
    XCTAssertEqual(vault_viewing_status(), 0)

    closePhrase(coordinator)
    XCTAssertNil(words.wordIndex(at: 0))
    XCTAssertEqual(vault_viewing_status(), 0)
    let observation = store.observation()
    XCTAssertEqual(observation.state, .locked)
    onMain {
      XCTAssertEqual(try? coordinator.classifyInventory(observation).get().state, .locked)
    }
    XCTAssertEqual(vault_viewing_status(), 0)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertFalse(coordinator.hasCleanupFault)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testColdBootstrapPhraseCloseKeepsViewingReadyThroughLockedReclassification() throws {
    let (store, keychain, directory) = try actualMultiWalletStore()
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    try store.lock()
    let observation = store.observation()
    XCTAssertEqual(observation.state, .locked)
    XCTAssertThrowsError(try store.selectedPresentation())

    let sessions = FaultVaultSessions(), admission = IOSRustAdmission()
    XCTAssertEqual(sessions.viewingInvalidate(), 0)
    XCTAssertNotEqual(vault_viewing_status(), 0)

    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(),
      admission: admission, sessions: sessions, testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    try onMain {
      let scene = try XCTUnwrap(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          .first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      presenter = UIViewController()
      window = UIWindow(windowScene: scene)
      window.rootViewController = presenter
      window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer {
      onMain {
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
      }
    }

    let bootstrapped = expectation(
      description: "vaultInspect unlock installs viewing before phrase reveal")
    var response: Any?
    onMain {
      messenger.call("vaultInspect", arguments: ["version": 2]) {
        response = $0
        bootstrapped.fulfill()
      }
    }
    let shown = expectation(for: NSPredicate { _, _ in
      var visible = false
      self.onMain {
        visible = NativeBridgeTestMessenger.forPresenter(presenter)?.bridge?.testCredentialPrompt != nil
      }
      return visible
    }, evaluatedWith: presenter)
    wait(for: [shown], timeout: 2)
    let readsBeforeUnlock = keychain.readPolicies.count
    onMain {
      let controller = (NativeBridgeTestMessenger.forPresenter(presenter)?.bridge?.testCredentialPrompt)!
      enterWalletPIN([1, 2, 3, 4, 5, 6], in: presenter)
    }
    wait(for: [bootstrapped], timeout: 8)

    let opened = response as? [String: Any]
    XCTAssertEqual(opened?["status"] as? String, "opened")
    XCTAssertEqual(
      (opened?["inventory"] as? [String: Any])?["state"] as? String,
      "locked")
    XCTAssertNoThrow(try store.selectedPresentation())
    XCTAssertEqual(vault_viewing_status(), 0)
    XCTAssertEqual(keychain.readPolicies.count, readsBeforeUnlock + 1)

    let unlockPINReturned = expectation(for: NSPredicate { _, _ in
      self.onMainValue { presenter.presentedViewController == nil }
    }, evaluatedWith: presenter)
    wait(for: [unlockPINReturned], timeout: 2)

    let phraseID = String(repeating: "f", count: 64)
    let authorized = expectation(description: "actual phrase purpose authorization")
    onMain {
      messenger.call("launchPhraseView", arguments: ["version": 1, "id": phraseID]) { result in
        XCTAssertEqual((result as? [String: Any])?["status"] as? String, "readAuthorized")
        authorized.fulfill()
      }
    }
    waitForWalletPIN(in: presenter)
    onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: presenter) }
    wait(for: [authorized], timeout: 8)
    let closed = expectation(description: "actual phrase terminal cleanup")
    readWordDisplay(messenger, id: phraseID) { _ in closed.fulfill() }
    XCTAssertEqual((bridgeCall(messenger, "cancelPhraseView",
      ["version": 1, "id": phraseID]) as? [String: Any])?["status"] as? String, "closed")
    wait(for: [closed], timeout: 8)
    XCTAssertEqual(vault_viewing_status(), 0)
    XCTAssertEqual(store.observation().state, .locked)
    XCTAssertEqual(vault_viewing_status(), 0)
    XCTAssertEqual(keychain.readPolicies.count, readsBeforeUnlock + 3)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertFalse(coordinator.hasCleanupFault)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testSimulatorKeychainReturnedAttributesValidateExactFalseSynchronization() throws {
#if targetEnvironment(simulator)
    let suffix = UUID().uuidString.lowercased()
    let identity = IOSVaultIdentity(
      service: "com.keplr.vizor.vault.tests.vault.\(suffix)",
      account: "public-synthetic-\(suffix)",
      marker: Data("vault-tests/attribute-measurement/\(suffix)".utf8))
    XCTAssertFalse(IOSVaultIdentity.known.contains(identity))

    let record = CurrentCustodyFixture.mainnetRecord
    XCTAssertEqual(record.count, IOSVaultQueries.payloadBytes)
    let access = try XCTUnwrap(SecAccessControlCreateWithFlags(
      nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [], nil))
    let addition: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: identity.service,
      kSecAttrAccount as String: identity.account,
      kSecAttrSynchronizable as String: false,
      kSecUseDataProtectionKeychain as String: true,
      kSecAttrAccessControl as String: access,
      kSecAttrGeneric as String: identity.marker,
      kSecValueData as String: record,
    ]
    XCTAssertEqual(addition[kSecAttrSynchronizable as String] as? Bool, false)
    let addStatus = SecItemAdd(addition as CFDictionary, nil)
    XCTAssertEqual(addStatus, errSecSuccess)
    guard addStatus == errSecSuccess else { return }

    let exactIdentity: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: identity.service,
      kSecAttrAccount as String: identity.account,
      kSecAttrSynchronizable as String: false,
      kSecUseDataProtectionKeychain as String: true,
    ]
    defer {
      let deleted = SecItemDelete(exactIdentity as CFDictionary)
      XCTAssertEqual(deleted, errSecSuccess)
      let absent = SecItemCopyMatching(exactIdentity as CFDictionary, nil)
      XCTAssertEqual(absent, errSecItemNotFound)
      print("KEYCHAIN_ATTRIBUTE_MEASUREMENT cleanup_deleted=\(deleted == errSecSuccess) cleanup_absent=\(absent == errSecItemNotFound)")
    }

    var retrieval = exactIdentity
    retrieval[kSecMatchLimit as String] = kSecMatchLimitOne
    retrieval[kSecReturnData as String] = true
    retrieval[kSecReturnAttributes as String] = true
    var raw: CFTypeRef?
    let copyStatus = SecItemCopyMatching(retrieval as CFDictionary, &raw)
    XCTAssertEqual(copyStatus, errSecSuccess)
    guard copyStatus == errSecSuccess, let raw else { return }
    XCTAssertEqual(CFGetTypeID(raw), CFDictionaryGetTypeID())
    guard CFGetTypeID(raw) == CFDictionaryGetTypeID() else { return }
    let attributes = unsafeBitCast(raw, to: CFDictionary.self)
    func value(_ key: CFString) -> CFTypeRef? {
      guard let pointer = CFDictionaryGetValue(
        attributes, Unmanaged.passUnretained(key).toOpaque())
      else { return nil }
      return unsafeBitCast(pointer, to: CFTypeRef.self)
    }
    if let synchronizable = value(kSecAttrSynchronizable) {
      XCTAssertTrue([
        CFBooleanGetTypeID(), CFNumberGetTypeID(),
      ].contains(CFGetTypeID(synchronizable)))
    }
    XCTAssertEqual(value(kSecAttrAccessible).map { CFGetTypeID($0) }, CFStringGetTypeID())
    XCTAssertEqual(value(kSecAttrGeneric).map { CFGetTypeID($0) }, CFDataGetTypeID())
    XCTAssertEqual(value(kSecAttrAccessControl).map { CFGetTypeID($0) }, SecAccessControlGetTypeID())
    XCTAssertEqual(IOSVaultInventory.validateAttributes(
      attributes, identity: identity, requireData: true).failure, .accessibilityMismatch)

    let validated = IOSVaultInventory.validateSimulatorMeasurementAttributes(
      attributes, identity: identity, requireData: true)
    XCTAssertNil(validated.failure)
    let returned = try XCTUnwrap(validated.data)
    XCTAssertEqual(CFDataGetLength(returned), IOSVaultQueries.payloadBytes)
    XCTAssertTrue(CFEqual(returned, record as CFData))
    func typeName(_ value: CFTypeRef?) -> String {
      guard let value else { return "absent" }
      switch CFGetTypeID(value) {
      case CFBooleanGetTypeID(): return "CFBoolean"
      case CFNumberGetTypeID(): return "CFNumber"
      case CFStringGetTypeID(): return "CFString"
      case CFDataGetTypeID(): return "CFData"
      case SecAccessControlGetTypeID(): return "SecAccessControl"
      default: return "unexpected"
      }
    }
    let accessibilityMatches = value(kSecAttrAccessible).map {
      CFEqual($0, kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
    } ?? false
    let markerMatches = value(kSecAttrGeneric).map {
      CFEqual($0, identity.marker as CFData)
    } ?? false
    print("KEYCHAIN_ATTRIBUTE_MEASUREMENT sync=\(typeName(value(kSecAttrSynchronizable))) false_or_zero=\(validated.failure == nil) pdmn=\(typeName(value(kSecAttrAccessible))) class=WhenUnlockedThisDeviceOnly class_match=\(accessibilityMatches) gena=\(typeName(value(kSecAttrGeneric))) marker_match=\(markerMatches) accc=\(typeName(value(kSecAttrAccessControl))) payload_bytes=\(CFDataGetLength(returned)) product_policy_rejected=A04")
#else
    XCTFail("The real-Keychain measurement must run on Simulator.")
#endif
  }

  func testPhraseRootFailureRetiresExactOwnerWithoutReadingWordsOrReset() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    keychain.protectedCopyFailure = errSecAuthFailed
    XCTAssertNil(revealPhrase(coordinator, expected: .custodyCorrupt))
    XCTAssertFalse(coordinator.isBusy); XCTAssertFalse(coordinator.hasCleanupFault)
    XCTAssertEqual(sessions.phraseWrites, 0); XCTAssertEqual(sessions.cancellations, 1); XCTAssertEqual(sessions.resets, 0)
    keychain.protectedCopyFailure = nil
    XCTAssertNil(revealPhrase(coordinator, expected: .cancelled),
      "A terminal Root64 failure must not permit an in-process phrase retry")
    XCTAssertEqual(sessions.phraseWrites, 0)
  }

  func testPhraseConcealPrecedesErasureAndExactCancellation() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    var words: IOSPhraseWords?, events: [String] = []
    words = try XCTUnwrap(revealPhrase(coordinator, conceal: { _ in
      XCTAssertEqual(words?.wordIndex(at: 23), 102); events.append("conceal")
    }))
    sessions.onCancel = { XCTAssertNil(words?.wordIndex(at: 23)); events.append("cancel") }
    let cleanup = expectation(description: "background phrase cleanup joined")
    onMain {
      coordinator.didEnterBackground(allowIdleReset: false)
      coordinator.closePhrase(id: "phrase") { result in
        XCTAssertEqual(try? result.get(), true); cleanup.fulfill()
      }
    }
    wait(for: [cleanup], timeout: 8)
    XCTAssertEqual(events, ["conceal", "cancel"])
    XCTAssertEqual(sessions.cancellations, 1); XCTAssertEqual(sessions.resets, 0)
  }

  func testPhraseInactiveDuringRootReadPreservesSelectedAuthorizationUntilReactivation() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let reading = expectation(description: "selected authorization key access")
    let resume = DispatchSemaphore(value: 0)
    let delivered = expectation(description: "phrase delivers after reactivation")
    let premature = expectation(description: "phrase must not deliver while inactive")
    premature.isInverted = true
    var reads = 0
    keychain.onCopy = {
      reads += 1
      if reads == 1 {
        reading.fulfill()
        _ = resume.wait(timeout: .now() + 8)
      }
    }
    var deliveries = 0
    var inactive = false
    var words: IOSPhraseWords?
    onMain { coordinator.revealTestPhrase(id: "phrase", conceal: { _ in }) { result in
      XCTAssertNil(result.failure)
      words = try? result.get()
      deliveries += 1
      if inactive { premature.fulfill() }
      delivered.fulfill()
    } }
    wait(for: [reading], timeout: 8)
    onMain {
      inactive = true
      coordinator.willResignActive(allowIdleReset: false, preserveAdmittedOperation: true)
      coordinator.willResignActive(allowIdleReset: false, preserveAdmittedOperation: true)
    }
    resume.signal()
    wait(for: [premature], timeout: 0.2)
    onMain {
      inactive = false
      coordinator.didBecomeActive()
      coordinator.didBecomeActive()
    }
    wait(for: [delivered], timeout: 8)
    XCTAssertEqual(deliveries, 1)
    XCTAssertEqual(words?.wordIndex(at: 23), 102)
    XCTAssertEqual(sessions.phraseWrites, 1)
    closePhrase(coordinator)
    XCTAssertEqual(sessions.cancellations, 1)
    XCTAssertFalse(coordinator.hasCleanupFault)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testPhraseActualBackgroundDuringRootReadCancelsOnceAndDrains() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keychain, store, directory) = try actualMultiWalletCoordinatorWithStore(
      sessions: sessions)
    defer {
      // The independent test reauthorization queue can still own a Rust claim
      // after phrase cancellation. Require the normal bounded lock drain.
      XCTAssertNoThrow(try store.lockUntilSettled())
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }

    let reading = expectation(description: "selected authorization key access")
    let cancelled = expectation(description: "background cancels phrase once")
    let resume = DispatchSemaphore(value: 0)
    let diagnostics = IOSPhraseDiagnosticTrace()
    var reads = 0
    keychain.onCopy = {
      reads += 1
      if reads == 1 {
        reading.fulfill()
        _ = resume.wait(timeout: .now() + 8)
      }
    }
    var deliveries = 0
    onMain {
      coordinator.revealTestPhrase(
        id: "phrase", conceal: { _ in },
        diagnostics: diagnostics
      ) { result in
        XCTAssertEqual(result.failure, .phraseInterrupted)
        deliveries += 1
        cancelled.fulfill()
      }
    }

    wait(for: [reading], timeout: 8)
    onMain {
      coordinator.willResignActive(allowIdleReset: false, preserveAdmittedOperation: false)
      coordinator.didEnterBackground(allowIdleReset: false)
      coordinator.didEnterBackground(allowIdleReset: false)
    }
    resume.signal()
    wait(for: [cancelled], timeout: 8)
    awaitCleanup(coordinator)
    onMain { coordinator.didBecomeActive() }
    XCTAssertEqual(deliveries, 1)
    XCTAssertNotNil(diagnostics.wire)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertFalse(coordinator.hasCleanupFault)
    XCTAssertEqual(sessions.phraseWrites, 0)
    XCTAssertEqual(sessions.cancellations, 1)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertEqual(vault_viewing_status(), 0)
  }

  func testPhraseDiagnosticPreservesAttributeOriginAndSeparatesInventoryFailure() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    keychain.protectedResult = { attributes, data in
      var altered = attributes
      altered[kSecAttrService as String] = "unexpected-service"
      altered[kSecValueData as String] = data as CFData
      return altered as CFDictionary
    }

    let protectedTrace = IOSPhraseDiagnosticTrace()
    XCTAssertNil(revealPhrase(
      coordinator, expected: .custodyCorrupt, diagnostics: protectedTrace))
    XCTAssertEqual(protectedTrace.wire?["reason"] as? String, "corrupt")
    XCTAssertEqual(protectedTrace.wire?["version"] as? Int, 1)
    XCTAssertNil(protectedTrace.wire?["osStatus"])
    XCTAssertNil(protectedTrace.wire?["nativeStatus"])
    XCTAssertTrue(keychain.readPolicies.suffix(1).allSatisfy {
      $0.hasAuthenticationContext && $0.noninteractive && !$0.hasAccessControl
    })
    XCTAssertEqual(sessions.phraseWrites, 0,
      "Malformed Root64 attributes must fail before purpose-specific native use")

    XCTAssertNotEqual(vault_viewing_status(), 0)
    let inventoryTrace = IOSPhraseDiagnosticTrace()
    onMain {
      XCTAssertEqual(
        coordinator.classifyInventory(
          IOSVaultInventoryObservation(.locked), diagnostics: inventoryTrace).failure,
        .unavailable)
    }
    XCTAssertEqual(inventoryTrace.wire?["phase"] as? String, "inventory")
    XCTAssertEqual(inventoryTrace.wire?["reason"] as? String, "viewing-absent")
    XCTAssertEqual(protectedTrace.wire?["reason"] as? String, "corrupt")
  }

  func testProtectedRootReadMapsAuthenticationFailureToTerminalCorruption() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(
      sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    keychain.protectedCopyFailure = errSecAuthFailed
    let diagnostics = IOSPhraseDiagnosticTrace()

    XCTAssertNil(revealPhrase(
      coordinator, expected: .custodyCorrupt, diagnostics: diagnostics))
    XCTAssertEqual(diagnostics.wire?["version"] as? Int, 1)
    XCTAssertEqual(diagnostics.wire?["reason"] as? String, "corrupt")
    XCTAssertNil(diagnostics.wire?["osStatus"])
    XCTAssertNil(diagnostics.wire?["nativeStatus"])
    XCTAssertTrue(keychain.readPolicies.suffix(1).allSatisfy {
      $0.hasAuthenticationContext && $0.noninteractive && !$0.hasAccessControl
    })
    XCTAssertEqual(sessions.phraseWrites, 0,
      "Root64 authentication failure must precede purpose-specific native use")
  }

  func testSigningDiagnosticKeepsFirstFixedStageAndBoundedNumericStatus() {
    let native = IOSPhraseDiagnosticTrace(signing: true)
    native.mark("signing-round-finish")
    native.fail("native", nativeStatus: 10)
    native.mark("signing-round-redisplay")
    native.fail("storage", nativeStatus: 9)
    XCTAssertEqual(native.wire?["version"] as? Int, 1)
    XCTAssertEqual(native.wire?["phase"] as? String, "signing-round-finish")
    XCTAssertEqual(native.wire?["reason"] as? String, "native")
    XCTAssertEqual(native.wire?["nativeStatus"] as? UInt32, 10)
    XCTAssertNil(native.wire?["osStatus"])

    let keychain = IOSPhraseDiagnosticTrace(signing: true)
    keychain.mark("protected-read")
    keychain.failKeychain(errSecAuthFailed)
    XCTAssertEqual(keychain.wire?["phase"] as? String, "signing-protected-read")
    XCTAssertEqual(keychain.wire?["reason"] as? String, "auth-failed")
    XCTAssertEqual(keychain.wire?["osStatus"] as? OSStatus, errSecAuthFailed)
    XCTAssertNil(keychain.wire?["nativeStatus"])

    let beforeCallGuard = IOSPhraseDiagnosticTrace(signing: true)
    beforeCallGuard.mark("signing-admission")
    beforeCallGuard.fail("cancelled")
    XCTAssertNil(beforeCallGuard.wire?["nativeStatus"])

    let attributeFailure = IOSPhraseDiagnosticTrace(signing: true)
    attributeFailure.mark("protected-attributes")
    attributeFailure.fail("IOS-A03")
    XCTAssertEqual(attributeFailure.wire?["phase"] as? String, "signing-admission")
    XCTAssertEqual(attributeFailure.wire?["reason"] as? String, "IOS-A03")
    XCTAssertNil(attributeFailure.wire?["osStatus"])
    XCTAssertNil(attributeFailure.wire?["nativeStatus"])

    let observedZero = IOSPhraseDiagnosticTrace(signing: true)
    observedZero.mark("signing-response-handle")
    observedZero.fail("native", nativeStatus: 0)
    XCTAssertEqual(observedZero.wire?["nativeStatus"] as? UInt32, 0)
  }

  func testPhraseBackgroundDuringAuthBlocksReplacementUntilWorkerDrainAndRejectsLateRead() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let reading = expectation(description: "blocked Keychain"), cancelled = expectation(description: "late read rejected")
    let resume = DispatchSemaphore(value: 0), drained = expectation(description: "exact close acknowledged")
    keychain.onCopy = { reading.fulfill(); _ = resume.wait(timeout: .now() + 8) }
    var acknowledged = false
    onMain { coordinator.revealTestPhrase(id: "phrase", conceal: { _ in }) {
      XCTAssertEqual($0.failure, .phraseInterrupted); cancelled.fulfill()
    } }
    wait(for: [reading], timeout: 8)
    onMain {
      coordinator.didEnterBackground(allowIdleReset: false)
      coordinator.closePhrase(id: "phrase") { XCTAssertNil($0.failure); acknowledged = true; drained.fulfill() }
      coordinator.didBecomeActive()
      coordinator.revealTestPhrase(id: "replacement", conceal: { _ in }) { XCTAssertEqual($0.failure, .busy) }
      XCTAssertFalse(acknowledged); XCTAssertTrue(coordinator.isBusy)
    }
    resume.signal(); wait(for: [cancelled, drained], timeout: 8)
    XCTAssertEqual(sessions.phraseWrites, 0); XCTAssertEqual(sessions.resets, 0)
    // Background also queues a distinct hidden-context close after phrase cleanup.
    let idle = expectation(for: NSPredicate { _, _ in
      self.onMainValue { !coordinator.isBusy }
    }, evaluatedWith: nil)
    wait(for: [idle], timeout: 8)
    onMain { XCTAssertFalse(coordinator.isBusy) }
  }

  func testPhraseCancellationDuringNativeWriteErasesLateBufferBeforeDrain() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let writing = expectation(description: "native output borrowed"), cancelled = expectation(description: "late result rejected")
    let resume = DispatchSemaphore(value: 0), drained = expectation(description: "serial drain")
    sessions.beforePhraseWrite = { writing.fulfill(); _ = resume.wait(timeout: .now() + 8) }
    var acknowledged = false
    onMain { coordinator.revealTestPhrase(id: "phrase", conceal: { _ in }) {
      XCTAssertEqual($0.failure, .cancelled); cancelled.fulfill()
    } }
    wait(for: [writing], timeout: 8)
    onMain {
      coordinator.closePhrase(id: "phrase") { XCTAssertNil($0.failure); acknowledged = true; drained.fulfill() }
      XCTAssertFalse(acknowledged); XCTAssertTrue(coordinator.isBusy)
    }
    resume.signal(); wait(for: [cancelled, drained], timeout: 8)
    XCTAssertFalse(coordinator.isBusy); XCTAssertEqual(sessions.resets, 0)
  }

  func testPhraseActionDeadlineDoesNotExpireTransferredDisplay() throws {
    for phase in 0..<3 {
      let sessions = FaultVaultSessions(), clock = VaultTestClock()
      let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(
        sessions: sessions, now: clock.now)
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
      let setupReads = keychain.readPolicies.count
      var reads = 0
      if phase == 0 {
        keychain.onCopy = {
          reads += 1
          if reads == 2 { clock.set(220) }
        }
      }
      if phase == 1 { sessions.afterPhraseWrite = { clock.set(220) } }
      let words = revealPhrase(coordinator, expected: phase < 2 ? .expired : nil)
      XCTAssertEqual(keychain.readPolicies.count, setupReads + 2)
      if phase == 2 {
        XCTAssertEqual(try XCTUnwrap(words).wordIndex(at: 23), 102)
        clock.set(220); XCTAssertEqual(words?.wordIndex(at: 23), 102); closePhrase(coordinator)
      }
      XCTAssertFalse(coordinator.isBusy); XCTAssertEqual(sessions.resets, 0)
    }
  }

  func testPhraseKnownBeginRejectionDoesNotAccessKeychainOrResetAnotherOwner() throws {
    for status: UInt32 in [4, 7] {
      let sessions = FaultVaultSessions()
      let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
      let setupReads = keychain.readPolicies.count
      sessions.phraseBeginOverride = { VaultPhraseBeginResult(status: status, handle: VaultNativeToken()) }
      XCTAssertNil(revealPhrase(coordinator, expected: status == 4 ? .busy : .unavailable))
      XCTAssertEqual(keychain.readPolicies.count, setupReads); XCTAssertFalse(coordinator.isBusy)
      XCTAssertFalse(coordinator.hasCleanupFault); XCTAssertEqual(sessions.resets, 0)
    }
  }

  func testPhraseAmbiguousBeginLatchesFaultWithoutGlobalResetOrKeyAccess() throws {
    for (status, nonzero): (UInt32, Bool) in [(0, false), (4, true), (9, false), (99, false)] {
      let sessions = FaultVaultSessions()
      let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
      let setupReads = keychain.readPolicies.count
      sessions.phraseBeginOverride = {
        var token = VaultNativeToken(); if nonzero { withUnsafeMutableBytes(of: &token) { $0[0] = 1 } }
        return VaultPhraseBeginResult(status: status, handle: token)
      }
      XCTAssertNil(revealPhrase(coordinator, expected: .storage))
      XCTAssertTrue(coordinator.hasCleanupFault)
      XCTAssertEqual(keychain.readPolicies.count, setupReads)
      XCTAssertEqual(sessions.resets, 0)
    }
  }

  func testPhraseMalformedOutputAndUnknownCancellationBlockFurtherCustody() throws {
    for fault in 0..<3 {
      let sessions = FaultVaultSessions()
      let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
      if fault < 2 { sessions.phraseWriteOverride = { output in output[0] = 255; return fault == 0 ? 0 : 5 } }
      if fault == 2 { sessions.cancelStatus = 99 }
      _ = revealPhrase(coordinator, expected: fault < 2 ? .storage : nil)
      if fault == 2 { closePhrase(coordinator, expected: .storage) }
      XCTAssertTrue(coordinator.hasCleanupFault); XCTAssertEqual(sessions.resets, 0)
      // Test teardown owns the fixture process owner, never a product reset fallback.
      XCTAssertTrue(IOSNativeOwner.reset())
    }
  }

  func testStalePhraseCloseDoesNotCancelOrJoinReplacementOrAccountOwner() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    _ = revealPhrase(coordinator, id: "first"); closePhrase(coordinator, id: "first")
    let words = revealPhrase(coordinator, id: "second")
    onMain { coordinator.closePhrase(id: "first") { XCTAssertEqual(try? $0.get(), false) } }
    XCTAssertEqual(words?.wordIndex(at: 23), 102); XCTAssertTrue(coordinator.isBusy)
    closePhrase(coordinator, id: "second")
    let exported = expectation(description: "account owner retained")
    onMain { coordinator.exportAccount(id: Self.accountRevealId) { XCTAssertNil($0.failure); exported.fulfill() } }
    wait(for: [exported], timeout: 8)
    onMain { coordinator.closePhrase(id: "second") { XCTAssertEqual(try? $0.get(), false) } }
    XCTAssertTrue(coordinator.isBusy); discard(coordinator)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testPhraseNativeAllocationIsUntimedAndZeroedOnExplicitCloseOrMalformedWriter() throws {
    let clock = VaultTestClock()
    for mode in 0..<3 {
      var pointer: UnsafeMutablePointer<UInt8>?
      let result = IOSPhraseWords.reveal(deadline: 220, now: clock.now) { output in
        pointer = output.baseAddress; output[47] = mode == 2 ? 255 : 102
        if mode == 2 { output[46] = 255 }
        return 0
      }
      if mode == 2 { XCTAssertEqual(result.failure, .storage); continue }
      let words = try result.get()
      XCTAssertEqual(words.wordIndex(at: 23), 102)
      if mode == 1 {
        clock.set(220)
        XCTAssertEqual(words.wordIndex(at: 23), 102)
        XCTAssertEqual(pointer![47], 102)
      }
      words.close()
      XCTAssertTrue((0..<48).allSatisfy { pointer![$0] == 0 })
      XCTAssertNil(words.wordIndex(at: 23))
    }
  }

  func testOnlyReviewedRequestRefusalsKeepTheirNativeStatus() {
    // Independent of the generated switch. Owner faults retain separate handling.
    let expected: Set<UInt32> = [1, 3, 8, 11, 13, 19, 20, 21, 22, 23, 26, 27, 28, 29, 30, 31, 33, 34]
    for status in Array(UInt32(0)...34) + [UInt32.max] {
      let refusal: IOSVaultFailure? = expected.contains(status) ? .rustStatus(status) : nil
      XCTAssertEqual(IOSVaultFailure.requestRefusal(status), refusal)
      XCTAssertEqual(IOSVaultFailure.ownerFailure(status), status == 9 ? .storage : refusal)
    }
  }

  func testRoundContinuationRefusalHasAnExactLocalStatusAndChannelCode() {
    XCTAssertEqual(IOSVaultFailure.requestRefusal(30), .rustStatus(30))
    XCTAssertEqual(IOSVaultFailure.ownerFailure(30), .rustStatus(30))
    XCTAssertEqual(IOSVaultFailure.mixedPurpose.channelCode, "vault_mixed_purpose")
    XCTAssertEqual(IOSVaultFailure.requestRefusal(29), .rustStatus(29))
    XCTAssertEqual(IOSVaultFailure.ownerFailure(29), .rustStatus(29))
    XCTAssertEqual(IOSVaultFailure.saplingNewFunds.channelCode, "vault_sapling_new_funds")
    XCTAssertEqual(IOSVaultFailure.requestRefusal(31), .rustStatus(31))
    XCTAssertEqual(IOSVaultFailure.ownerFailure(31), .rustStatus(31))
    XCTAssertEqual(IOSVaultFailure.expiryOutOfRange.channelCode, "vault_expiry_out_of_range")
    XCTAssertNil(IOSVaultFailure.requestRefusal(32))
    XCTAssertNil(IOSVaultFailure.ownerFailure(32))
    XCTAssertEqual(IOSVaultFailure.requestRefusal(33), .rustStatus(33))
    XCTAssertEqual(IOSVaultFailure.ownerFailure(33), .rustStatus(33))
    XCTAssertEqual(IOSVaultFailure.pqTransparentNotOwned.channelCode, "vault_pq_transparent_not_owned")
    XCTAssertEqual(IOSVaultFailure.requestRefusal(28), .rustStatus(28))
    XCTAssertEqual(IOSVaultFailure.ownerFailure(28), .rustStatus(28))
    XCTAssertEqual(IOSVaultFailure.orchardInflow.channelCode, "vault_orchard_inflow")
    XCTAssertEqual(IOSVaultFailure.requestRefusal(27), .rustStatus(27))
    XCTAssertEqual(IOSVaultFailure.ownerFailure(27), .rustStatus(27))
    XCTAssertEqual(IOSVaultFailure.externalSaplingRecipient.channelCode, "vault_external_sapling_recipient")
    XCTAssertEqual(IOSVaultFailure.requestRefusal(26), .rustStatus(26))
    XCTAssertEqual(IOSVaultFailure.ownerFailure(26), .rustStatus(26))
    XCTAssertEqual(IOSVaultFailure.roundContinuationUnavailable.channelCode,
                   "vault_round_continuation_unavailable")
    for status: UInt32 in [24, 25, 35] {
      XCTAssertNil(IOSVaultFailure.requestRefusal(status))
    }
  }

  func testPhraseDiagnosticTraceRetainsFirstAllowlistedFailure() {
    let diagnostics = IOSPhraseDiagnosticTrace()
    diagnostics.mark("protected-read")
    diagnostics.fail("IOS-A03")
    diagnostics.mark("inventory")
    diagnostics.fail("cancelled")
    XCTAssertEqual(
      diagnostics.wire as NSDictionary?,
      ["version": 1, "phase": "protected-read", "reason": "IOS-A03"] as NSDictionary)
  }

  func testPhraseScreenshotDiagnosticPreservesOnlyTheFixedExposureReason() {
    let diagnostics = IOSPhraseDiagnosticTrace()
    diagnostics.mark("phrase-presentation")
    diagnostics.fail(IOSVaultFailure.recoveryScreenshotExposure.diagnosticReason)
    diagnostics.fail("cancelled")
    XCTAssertEqual(diagnostics.wire as NSDictionary?, [
      "version": 1, "phase": "phrase-presentation", "reason": "recovery-screenshot-exposure",
    ] as NSDictionary)

    let unknown = IOSPhraseDiagnosticTrace()
    unknown.fail("untrusted-provider-text")
    XCTAssertEqual(unknown.wire?["reason"] as? String, "native")
  }

  func testAddressScanAliasHidesLeaseAndStaysBoundUntilHiddenCleanup() {
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations())
    let registry = IOSCameraAdmissionRegistry(), clock = VaultTestClock()
    var lease = VaultNativeToken()
    withUnsafeMutableBytes(of: &lease) { $0.initializeMemory(as: UInt8.self, repeating: 0x42) }
    let leaseHex = String(repeating: "42", count: 32)
    var cancelled = 0
    let owner = addressOwner(coordinator, registry: registry, clock: clock,
      begin: { VaultNativeLeaseResult(status: 0, lease: lease) },
      cancelNative: { observed in
        XCTAssertEqual(withUnsafeBytes(of: observed) { Array($0) }, [UInt8](repeating: 0x42, count: 32))
        cancelled += 1; return 0
      })
    var alias = ""
    onMain {
      coordinator.didBecomeActive()
      owner.start(id: "address") { alias = try! $0.get().handle }
      XCTAssertNotEqual(alias, leaseHex)
      XCTAssertTrue(IOSSharedSpendBytes.isDigest(alias))
      XCTAssertFalse(owner.ownsHandle(leaseHex))
      owner.cancelHandle(leaseHex)
      XCTAssertTrue(owner.allowsCamera(alias))
      owner.cancelHandle(alias)
      XCTAssertTrue(owner.ownsHandle(alias))
      XCTAssertFalse(owner.allowsCamera(alias))
    }
    acknowledgeAddress(owner)
    XCTAssertEqual(cancelled, 1)
    XCTAssertFalse(owner.ownsHandle(alias))
    let retired = alias
    onMain {
      owner.start(id: "address") { alias = try! $0.get().handle }
      XCTAssertNotEqual(alias, retired)
      owner.cancelHandle(retired)
      XCTAssertTrue(owner.allowsCamera(alias))
      owner.cancelHandle(alias)
    }
    acknowledgeAddress(owner)
    XCTAssertEqual(cancelled, 2)
  }

  func testAdoptedAddressAliasDiffersFromLeaseAndNeutralOwner() throws {
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations())
    let work = IOSTestPrivateWork()
    let root = try coordinator.storageGate.reserveOwner()
    defer { root.close() }
    var lease = VaultNativeToken()
    withUnsafeMutableBytes(of: &lease) { $0.initializeMemory(as: UInt8.self, repeating: 0x42) }
    let frame = IOSUnifiedFrozenFrame(Array((receiveCases()[1]["address"] as! String).utf8))
    defer { frame.close() }
    let owner = IOSVaultAddressScan(coordinator: coordinator, foreground: { true }, cameraOccupied: { false },
      beginNative: { XCTFail("Adoption must keep its native lease"); return VaultNativeLeaseResult() },
      registerCamera: { _ in false }, clearCamera: { _ in }, cancelNative: { _ in 0 },
      revoke: { _ in }, protect: {}, work: work, workEffects: IOSPrivateWorkEffects { _ in work })
    let neutral = String(repeating: "1", count: 64)
    let admission = IOSCameraAdmission(token: 1, viewId: 1, handle: neutral, generation: 1, purpose: .unified)
    let stopped = IOSUnifiedCaptureStop(handle: neutral, admission: admission)
    var alias = "", bound = ""
    onMain {
      _ = IOSPrivateWorkEffects { _ in work }.bind(VAULT_WORK_UNIFIED_SCAN, root: root, protect: {}, retire: { _ in })
      let reply = try! owner.adoptUnified(id: "address",
        native: VaultNativeLeaseResult(status: 0, lease: lease),
        storageOwner: root, candidate: frame, stopped: stopped, network: .selected,
        bindCapture: { bound = $0; return true }).get()
      alias = reply["handle"] as! String
      XCTAssertNotEqual(alias, String(repeating: "42", count: 32))
      XCTAssertNotEqual(alias, neutral)
      XCTAssertEqual(alias, bound)
      owner.cancelHandle(alias)
      XCTAssertTrue(owner.ownsHandle(alias))
    }
    acknowledgeAddress(owner)
    XCTAssertFalse(owner.ownsHandle(alias))
  }

  func testAddressCheckUsesProcessViewAndVerifiesAllSixOriginalVaultCases() {
    for entry in receiveCases() {
      let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions(), clock = VaultTestClock()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions)
      onMain { coordinator.didBecomeActive() }; create(coordinator, deadline: clock.now() + 300)
      let registry = IOSCameraAdmissionRegistry()
      let owner = addressOwner(coordinator, registry: registry, clock: clock)
      let address = entry["address"] as! String
      let handle = acceptAddress(owner, registry: registry, address: address)
      XCTAssertTrue(keychain.readPolicies.isEmpty)
      let done = expectation(description: "viewing-context address derivation and exact cleanup")
      onMain { owner.verify(id: "address") { result in
        let value = try! result.get()
        XCTAssertEqual(Set(value.keys), ["handle", "accountIndex", "verdict", "addressKind",
          "activeNetwork", "detectedNetwork", "receiverMask", "orchardState",
          "saplingState", "transparentState", "unsupportedMask", "searchLimit", "address"])
        XCTAssertEqual(value["handle"] as? String, handle)
        XCTAssertEqual(value["activeNetwork"] as? String, IOSVaultNetwork.selected.label)
        XCTAssertEqual(value["address"] as? String, address)
        let expected = entry["ownership"] as! String
        XCTAssertEqual(value["verdict"] as? String,
          expected == "not_owned" ? "foreign" : (expected == "internal" ? "ownedChange" : "ownedReceive"))
        done.fulfill()
      } }
      wait(for: [done], timeout: 8)
      XCTAssertTrue(keychain.readPolicies.isEmpty)
      XCTAssertEqual(sessions.resets, 0)
      XCTAssertFalse(coordinator.isBusy)
      onMain {
        XCTAssertTrue(owner.hasOwner)
        owner.acknowledgeHidden(id: "address") { XCTAssertEqual($0.failure, .busy) }
        owner.cancel(id: "address")
      }
      acknowledgeAddress(owner)
      XCTAssertFalse(owner.hasOwner)
    }
  }

  func testUnavailableViewingContextRejectsAddressWithoutProtectedReadOrReset() {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions(), clock = VaultTestClock()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator, deadline: 400)
    let registry = IOSCameraAdmissionRegistry(), work = IOSTestPrivateWork()
    let current = addressOwner(coordinator, registry: registry, clock: clock, work: work)
    _ = acceptAddress(current, registry: registry, address: receiveCases()[1]["address"] as! String)
    XCTAssertEqual(work.pending.count, 1)
    XCTAssertEqual(vault_viewing_invalidate(), 0)
    let denied = expectation(description: "address process view unavailable")
    onMain { current.verify(id: "address") { XCTAssertEqual($0.failure, .native); denied.fulfill() } }
    wait(for: [denied], timeout: 8)
    XCTAssertTrue(keychain.readPolicies.isEmpty)
    XCTAssertFalse(work.pending.isEmpty, "The registration includes exact hidden cleanup")
    acknowledgeAddress(current)
    XCTAssertTrue(work.pending.isEmpty)
    XCTAssertFalse(work.faulted)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testAddressRegistrationEndFailureReachesExactHiddenCleanupReceipt() {
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations())
    onMain { coordinator.didBecomeActive() }
    let registry = IOSCameraAdmissionRegistry(), work = IOSTestPrivateWork(), clock = VaultTestClock()
    let current = addressOwner(coordinator, registry: registry, clock: clock, work: work)
    onMain {
      current.start(id: "address") { XCTAssertNil($0.failure) }
      XCTAssertEqual(work.pending.count, 1)
      work.failEnd = true
      current.cancel(id: "address")
    }
    acknowledgeAddress(current, expected: .storage)
    XCTAssertTrue(work.pending.isEmpty)
    XCTAssertTrue(current.hasCleanupFault)
    XCTAssertTrue(coordinator.storageGate.hasCleanupFault)
  }

  func testAddressHiddenReceiptWaitsForRootChildAndReportsLateEndFault() throws {
    for failEnd in [false, true] {
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations())
      onMain { coordinator.didBecomeActive() }
      let work = IOSTestPrivateWork(), registry = IOSCameraAdmissionRegistry(), clock = VaultTestClock()
      let current = addressOwner(coordinator, registry: registry, clock: clock, work: work)
      let settled = expectation(description: "root child and work end joined")
      var receipt: Result<Bool, IOSVaultFailure>?
      onMain {
        var handle: String?
        current.start(id: "address") { handle = try? $0.get().handle }
        let root = current.storageOwner(for: handle!)!
        let child = try! root.acquireUse()
        work.failEnd = failEnd
        XCTAssertTrue(current.cancel(id: "address"))
        current.acknowledgeHidden(id: "address") { receipt = $0; settled.fulfill() }
        XCTAssertNil(receipt)
        XCTAssertEqual(work.pending.count, 1)
        child.close()
      }
      wait(for: [settled], timeout: 8)
      XCTAssertTrue(work.pending.isEmpty)
      if failEnd { XCTAssertEqual(receipt?.failure, .storage) }
      else { XCTAssertEqual(try? receipt?.get(), true) }
    }
  }

  func testUnifiedAddressRegistrationOrBindingRefusalCancelsExactLeaseWithoutRetainedWork() throws {
    for (refuse, cancelled) in [(true, UInt32(0)), (true, 9), (false, 0), (false, 9)] {
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations())
      let work = IOSTestPrivateWork(); work.refuseBegin = refuse
      let root = try coordinator.storageGate.reserveOwner()
      defer { root.close() }
      var token = VaultNativeToken()
      withUnsafeMutableBytes(of: &token) { $0.initializeMemory(as: UInt8.self, repeating: 0x42) }
      let frame = IOSUnifiedFrozenFrame(Array((receiveCases()[1]["address"] as! String).utf8))
      defer { frame.close() }
      var cancellations = 0, bindings = 0
      let owner = IOSVaultAddressScan(coordinator: coordinator, now: { 0 }, foreground: { true },
        cameraOccupied: { false }, beginNative: { XCTFail("Adoption never starts a fresh lease"); return VaultNativeLeaseResult() },
        registerCamera: { _ in XCTFail("Refused registration cannot admit a camera"); return false }, clearCamera: { _ in },
        cancelNative: { observed in
          XCTAssertEqual(withUnsafeBytes(of: observed) { Array($0) }, [UInt8](repeating: 0x42, count: 32))
          cancellations += 1; return cancelled
        }, revoke: { _ in }, protect: {}, work: work, workEffects: IOSPrivateWorkEffects { _ in work })
      let admission = IOSCameraAdmission(token: 1, viewId: 1, handle: String(repeating: "1", count: 64), generation: 1, purpose: .unified)
      let stopped = IOSUnifiedCaptureStop(handle: admission.handle, admission: admission)
      onMain {
        if !refuse {
          _ = IOSPrivateWorkEffects { _ in work }.bind(VAULT_WORK_UNIFIED_SCAN, root: root, protect: {}, retire: { _ in })
        }
        let result = owner.adoptUnified(id: "address", native: VaultNativeLeaseResult(status: 0, lease: token), storageOwner: root, candidate: frame, stopped: stopped, network: .selected, bindCapture: { _ in bindings += 1; return false })
        XCTAssertEqual(result.failure, cancelled == 0 ? (refuse ? .busy : .cancelled) : .storage)
      }
      XCTAssertEqual(cancellations, 1)
      XCTAssertEqual(bindings, refuse ? 0 : 1)
      XCTAssertFalse(owner.hasOwner)
      root.close()
      XCTAssertTrue(work.pending.isEmpty)
      XCTAssertEqual(work.faulted, cancelled != 0)
      XCTAssertEqual(coordinator.storageGate.hasCleanupFault, cancelled != 0)
    }
  }

  func testAddressOriginalDeadlineRejectsAfterNativeDerivationBeforePublication() {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions(), clock = VaultTestClock()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions,
      beforeAddressDelivery: { clock.set(220) })
    onMain { coordinator.didBecomeActive() }; create(coordinator, deadline: 400)
    let registry = IOSCameraAdmissionRegistry()
    let current = addressOwner(coordinator, registry: registry, clock: clock)
    _ = acceptAddress(current, registry: registry, address: receiveCases()[1]["address"] as! String)
    let expired = expectation(description: "original address deadline reached after compute")
    onMain { current.verify(id: "address") { XCTAssertEqual($0.failure, .expired); expired.fulfill() } }
    wait(for: [expired], timeout: 8); acknowledgeAddress(current)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testAddressBackgroundDuringViewingDerivationDrainsBeforeHiddenAckAndNeverPublishes() {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions(), clock = VaultTestClock()
    let reading = expectation(description: "address viewing derivation pending"), resume = DispatchSemaphore(value: 0)
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions,
      beforeAddressDelivery: { reading.fulfill(); _ = resume.wait(timeout: .now() + 8) })
    onMain { coordinator.didBecomeActive() }; create(coordinator, deadline: 400)
    let registry = IOSCameraAdmissionRegistry()
    var active = true
    let owner = addressOwner(coordinator, registry: registry, clock: clock, foreground: { active })
    _ = acceptAddress(owner, registry: registry, address: receiveCases()[1]["address"] as! String)
    let cancelled = expectation(description: "late address read rejected"), hidden = expectation(description: "address drain ACK")
    var acknowledged = false
    onMain { owner.verify(id: "address") { XCTAssertEqual($0.failure, .cancelled); cancelled.fulfill() } }
    wait(for: [reading], timeout: 8)
    onMain {
      active = false; owner.interrupt(); coordinator.didEnterBackground(allowIdleReset: false)
      owner.acknowledgeHidden(id: "address") { result in XCTAssertNil(result.failure); acknowledged = true; hidden.fulfill() }
      XCTAssertFalse(acknowledged)
      XCTAssertTrue(owner.hasOwner)
    }
    resume.signal(); wait(for: [cancelled, hidden], timeout: 8)
    XCTAssertFalse(owner.hasOwner); XCTAssertEqual(sessions.resets, 0)
  }

  func testAddressResignActiveCancelsViewingOperation() {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions(), clock = VaultTestClock()
    let processed = expectation(description: "address native derivation paused before delivery")
    let resume = DispatchSemaphore(value: 0)
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions,
      beforeAddressDelivery: { processed.fulfill(); _ = resume.wait(timeout: .now() + 8) })
    onMain { coordinator.didBecomeActive() }; create(coordinator, deadline: 400)
    let registry = IOSCameraAdmissionRegistry()
    var active = true
    let owner = addressOwner(coordinator, registry: registry, clock: clock, foreground: { active })
    _ = acceptAddress(owner, registry: registry, address: receiveCases()[1]["address"] as! String)
    let delivered = expectation(description: "address result cancelled after resign")
    var deliveries = 0
    onMain { owner.verify(id: "address") { XCTAssertEqual($0.failure, .cancelled); deliveries += 1; delivered.fulfill() } }
    wait(for: [processed], timeout: 8)
    onMain {
      active = false
      coordinator.willResignActive(allowIdleReset: false, preserveAdmittedOperation: false)
      owner.interrupt()
    }
    resume.signal(); wait(for: [delivered], timeout: 8)
    acknowledgeAddress(owner)
    XCTAssertEqual(deliveries, 1); XCTAssertEqual(sessions.resets, 0)
  }

  func testAddressUnknownExactCleanupSuppressesResultAndLatchesCustodyFault() {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions(), clock = VaultTestClock()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator, deadline: 400)
    let registry = IOSCameraAdmissionRegistry(), work = IOSTestPrivateWork()
    let current = addressOwner(coordinator, registry: registry, clock: clock, work: work)
    _ = acceptAddress(current, registry: registry, address: receiveCases()[1]["address"] as! String)
    sessions.cancelStatus = 9
    let failed = expectation(description: "unknown address cleanup blocks publication")
    onMain { current.verify(id: "address") { XCTAssertEqual($0.failure, .storage); failed.fulfill() } }
    wait(for: [failed], timeout: 8); acknowledgeAddress(current, expected: .storage)
    XCTAssertTrue(current.hasCleanupFault); XCTAssertTrue(coordinator.hasCleanupFault)
    XCTAssertTrue(work.faulted); XCTAssertTrue(work.pending.isEmpty)
    // A new owner on the same registry stays refused after the hidden ACK.
    let next = addressOwner(coordinator, registry: registry, clock: clock, work: work)
    onMain { next.start(id: "next") { XCTAssertEqual($0.failure, .storage) } }
    XCTAssertTrue(next.hasCleanupFault)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testAddressCompletionIsReservedBeforeReentryAndStopAcknowledgementCannotReviveCancellation() {
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations())
    onMain { coordinator.didBecomeActive() }
    let registry = IOSCameraAdmissionRegistry(), clock = VaultTestClock()
    let owner = addressOwner(coordinator, registry: registry, clock: clock)
    onMain {
      var handle = ""; owner.start(id: "address") { handle = try! $0.get().handle }
      XCTAssertFalse(owner.acceptCandidate(handle, text: receiveCases()[1]["address"] as! String) {
        XCTAssertFalse(owner.acceptCandidate(handle, text: receiveCases()[1]["address"] as! String) { true })
        owner.cancel(id: "address"); return true
      })
      XCTAssertFalse(owner.cameraStopped(handle))
    }
    acknowledgeAddress(owner)
  }

  func testAddressUserCancelOmitsOnlyTheScenePlateWhileOtherExitsProtect() {
    enum Exit { case user, inactive, cleanupFault, workFault, interrupt }
    for exit in [Exit.user, .inactive, .interrupt, .cleanupFault, .workFault] {
      let clock = VaultTestClock()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
        now: clock.now, sessions: FaultVaultSessions())
      onMain { coordinator.didBecomeActive() }; create(coordinator, deadline: 400)
      let registry = IOSCameraAdmissionRegistry()
      let work = IOSTestPrivateWork(); work.failEnd = exit == .workFault
      var active = true, revocations = 0, protections = 0
      let owner = addressOwner(coordinator, registry: registry, clock: clock, foreground: { active },
        cancelNative: { let status = vault_native_cancel_handle($0); return exit == .cleanupFault ? 9 : status },
        revoke: { _ in revocations += 1 }, protect: { protections += 1 }, work: work)
      onMain {
        owner.start(id: "address") { XCTAssertNil($0.failure) }
        switch exit {
        case .user, .cleanupFault, .workFault: XCTAssertTrue(owner.cancel(id: "address", userCancelled: true))
        case .inactive: active = false; XCTAssertTrue(owner.cancel(id: "address", userCancelled: true))
        case .interrupt: owner.interrupt()
        }
        XCTAssertEqual(revocations, 1, "Flutter revocation is never skipped")
      }
      acknowledgeAddress(owner, expected: exit == .cleanupFault || exit == .workFault ? .storage : nil)
      onMain {
        if exit == .user {
          XCTAssertEqual(protections, 0, "A healthy foreground user cancel adds no scene plate")
        } else {
          XCTAssertEqual(protections, 1, "\(exit) must request the scene plate exactly once")
        }
      }
    }
  }

  func testAddressUserCancelProtectsWhenCleanupFaultFollowsTheSkippedPlate() {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions(), clock = VaultTestClock()
    let reading = expectation(description: "address viewing derivation pending"), resume = DispatchSemaphore(value: 0)
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions,
      beforeAddressDelivery: { reading.fulfill(); _ = resume.wait(timeout: .now() + 8) })
    onMain { coordinator.didBecomeActive() }; create(coordinator, deadline: 400)
    let registry = IOSCameraAdmissionRegistry()
    var protections = 0
    let owner = addressOwner(coordinator, registry: registry, clock: clock, protect: { protections += 1 })
    _ = acceptAddress(owner, registry: registry, address: receiveCases()[1]["address"] as! String)
    let failed = expectation(description: "user-cancelled derivation reports the cleanup fault")
    onMain { owner.verify(id: "address") { XCTAssertEqual($0.failure, .storage); failed.fulfill() } }
    wait(for: [reading], timeout: 8)
    sessions.cancelStatus = 9
    onMain { XCTAssertTrue(owner.cancel(id: "address", userCancelled: true)) }
    resume.signal(); wait(for: [failed], timeout: 8)
    acknowledgeAddress(owner, expected: .storage)
    onMain { XCTAssertEqual(protections, 1, "A cleanup fault after a skipped plate must protect once") }
    XCTAssertTrue(owner.hasCleanupFault)
  }

  func testNativeAddressChannelUserCancelPostsNoSceneCoverButUnsafeCancelDoes() {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions(), admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), admission: admission, sessions: sessions)
    var safe = true
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission, testPresentationSafe: { safe }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    create(coordinator)
    // This fixture creates custody outside the bridge. Observe its current
    // session before the messenger echoes context on the first wallet-data call.
    XCTAssertFalse(bridgeCall(messenger, "readScreenLockAdvice", ["version": 1]) is FlutterError)
    var covers = 0
    let observer = NotificationCenter.default.addObserver(forName: NativeBridge.accountDisplayRevoked,
      object: nil, queue: .main) { _ in covers += 1 }
    defer { NotificationCenter.default.removeObserver(observer) }
    for unsafeCancel in [false, true] {
      let arguments: [String: Any] = ["version": 1, "id": String(repeating: unsafeCancel ? "ef" : "cd", count: 32)]
      let started = bridgeCall(messenger, "startVaultAddressScan", arguments)
      XCTAssertNotNil((started as? [String: Any])?["handle"], "Scan admission: \((started as? FlutterError)?.code ?? "success")")
      if unsafeCancel { onMain { safe = false } }
      XCTAssertEqual((bridgeCall(messenger, "cancelVaultAddressScan", arguments) as? [String: Any])?["status"] as? String, "revoked")
      XCTAssertEqual((bridgeCall(messenger, "acknowledgeVaultAddressScanHidden", arguments) as? [String: Any])?["status"] as? String, "closed")
      onMain {
        XCTAssertEqual(covers, unsafeCancel ? 1 : 0)
        safe = true
      }
    }
    XCTAssertEqual(sessions.resets, 0)
  }

  func testNativeAddressChannelOwnsPurposeStopsBeforeReadAndRejectsRawCandidateArguments() throws {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions(), admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), admission: admission, sessions: sessions)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission, testPresentationSafe: { true }, testCameraAuthorized: { true },
      testAddressWork: IOSTestPrivateWork())
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    create(coordinator)
    _ = bridgeCall(messenger, "readScreenLockAdvice", ["version": 1])
    let id = String(repeating: "cd", count: 32), arguments: [String: Any] = ["version": 1, "id": String(repeating: "cd", count: 32)]
    let start = try XCTUnwrap(bridgeCall(messenger, "startVaultAddressScan", arguments) as? [String: Any])
    let handle = try XCTUnwrap(start["handle"] as? String)
    XCTAssertTrue(keychain.readPolicies.isEmpty)
    XCTAssertEqual((bridgeCall(messenger, "verifyVaultAddress", ["version": 1, "id": id, "address": "forbidden"]) as? FlutterError)?.code, "invalid_argument")
    var camera: IOSCameraAdmission!
    onMain { camera = bridge.reserveCamera(viewId: 90, handle: handle); XCTAssertEqual(camera.purpose, .receiveAddress); XCTAssertTrue(bridge.attachCamera(camera) {}) }
    let accepted = expectation(description: "native canonical address accepted without camera payload export")
    onMain { bridge.submitScanFrame(admission: camera, fragment: receiveCases()[1]["address"] as! String) { data in
      let value = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
      XCTAssertEqual(Set(value.keys), ["ok", "handle", "status"])
      XCTAssertEqual(value["status"] as? String, "addressAccepted"); accepted.fulfill()
    } }
    wait(for: [accepted], timeout: 8)
    XCTAssertEqual((bridgeCall(messenger, "verifyVaultAddress", arguments) as? FlutterError)?.code, "vault_busy")
    XCTAssertTrue(keychain.readPolicies.isEmpty)
    onMain { XCTAssertTrue(bridge.confirmAddressCameraStopped(camera)) }
    let value = bridgeCall(messenger, "verifyVaultAddress", arguments) as! [String: Any]
    XCTAssertEqual(Set(value.keys), ["version", "id", "verification"])
    XCTAssertEqual(value["version"] as? Int, 2)
    XCTAssertEqual((value["verification"] as? [String: Any])?["verdict"] as? String, "ownedReceive")
    let reset = FlutterStandardTypedData(bytes: try! JSONSerialization.data(withJSONObject: ["op": "reset"]))
    XCTAssertEqual((bridgeCall(messenger, "nativeCall", reset) as? FlutterError)?.code, "session_pending")
    let wrong: [String: Any] = ["version": 1, "id": String(repeating: "ab", count: 32)]
    XCTAssertEqual((bridgeCall(messenger, "cancelVaultAddressScan", wrong) as? [String: Any])?["status"] as? String, "absent")
    XCTAssertEqual((bridgeCall(messenger, "acknowledgeVaultAddressScanHidden", wrong) as? [String: Any])?["status"] as? String, "absent")
    XCTAssertEqual((bridgeCall(messenger, "cancelVaultAddressScan", arguments) as? [String: Any])?["status"] as? String, "revoked")
    XCTAssertEqual((bridgeCall(messenger, "acknowledgeVaultAddressScanHidden", arguments) as? [String: Any])?["status"] as? String, "closed")
    XCTAssertEqual(sessions.resets, 0)
  }

  func testLivePreviewWorkResumesActualSceneCoverWhileClosingWorkStaysCovered() throws {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission)
    let lease = try XCTUnwrap(Mirror(reflecting: bridge).children
      .first { $0.label == "scanPreviewPresentation" }?.value as? IOSScanPreviewPresentation)
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive })
    let prior = scene.windows.first { $0.isKeyWindow }
    let window = UIWindow(windowScene: scene); window.rootViewController = UIViewController()
    window.makeKeyAndVisible()
    defer { window.isHidden = true; prior?.makeKey() }
    let messenger = NativeBridgeTestMessenger()
    messenger.configure(bridge, presenter: window.rootViewController!)
    awaitPrivacyTuple(messenger)
    let camera = IOSCameraAdmission(token: 1, viewId: 9, handle: String(repeating: "b", count: 64),
      generation: 1, purpose: .unified)
    XCTAssertTrue(lease.registerCameraWork(id: String(repeating: "a", count: 64), admission: camera))
    bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    IOSScanPreviewHost.installPrivacyCover(in: window)
    bridge.willResignActive()
    XCTAssertNotNil(window.viewWithTag(IOSScanPreviewHost.privacyCoverTag))
    bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    XCTAssertTrue(lease.hasWork)
    XCTAssertFalse(bridge.requiresPrivacyCover, "A resumed live camera is not cleanup debt")
    IOSScanPreviewHost.removePrivacyCoverIfSafe(in: window, captureSafe: true,
      cleanupRequiresCover: bridge.requiresPrivacyCover)
    let removal = expectation(for: NSPredicate { _, _ in
      window.viewWithTag(IOSScanPreviewHost.privacyCoverTag) == nil
    }, evaluatedWith: nil, handler: nil)
    wait(for: [removal], timeout: 2)
    lease.cameraClosing(camera)
    IOSScanPreviewHost.installPrivacyCover(in: window)
    IOSScanPreviewHost.removePrivacyCoverIfSafe(in: window, captureSafe: true,
      cleanupRequiresCover: bridge.requiresPrivacyCover)
    XCTAssertNotNil(window.viewWithTag(IOSScanPreviewHost.privacyCoverTag))
    lease.cameraDrained(camera)
    IOSScanPreviewHost.removePrivacyCoverIfSafe(in: window, captureSafe: false,
      cleanupRequiresCover: bridge.requiresPrivacyCover)
    XCTAssertNotNil(window.viewWithTag(IOSScanPreviewHost.privacyCoverTag), "Capture protection remains enforced")
    IOSScanPreviewHost.removePrivacyCoverIfSafe(in: window, captureSafe: true,
      cleanupRequiresCover: bridge.requiresPrivacyCover)
    let drainedRemoval = expectation(for: NSPredicate { _, _ in
      window.viewWithTag(IOSScanPreviewHost.privacyCoverTag) == nil
    }, evaluatedWith: nil, handler: nil)
    wait(for: [drainedRemoval], timeout: 2)
  }

  func testSelectedAddressCancelConcealsImmediatelyAndJoinsExactImageWorkBeforeReply() throws {
    let admission = IOSRustAdmission(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, sessions: sessions)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true }, testAddressWork: IOSTestPrivateWork())
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    create(coordinator)
    _ = bridgeCall(messenger, "readScreenLockAdvice", ["version": 1])
    let id = String(repeating: "cd", count: 32), args: [String: Any] = ["version": 1, "id": String(repeating: "cd", count: 32)]
    let start = try XCTUnwrap(bridgeCall(messenger, "startVaultAddressScan", args) as? [String: Any])
    let alias = try XCTUnwrap(start["handle"] as? String)
    let lazy = try XCTUnwrap(Mirror(reflecting: bridge).children.first { $0.label?.contains("addressScans") == true })
    let address = try XCTUnwrap((lazy.value as? IOSVaultAddressScan)
      ?? (Mirror(reflecting: lazy.value).children.first?.value as? IOSVaultAddressScan))
    let root = try XCTUnwrap(address.storageOwner(for: alias))
    let lease = try XCTUnwrap(Mirror(reflecting: bridge).children
      .first { $0.label == "scanPreviewPresentation" }?.value as? IOSScanPreviewPresentation)
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive })
    let prior = scene.windows.first { $0.isKeyWindow }
    let window = UIWindow(windowScene: scene); let host = UIViewController()
    window.rootViewController = host; window.makeKeyAndVisible(); host.view.frame = window.bounds
    let preview = UIView(frame: CGRect(x: 20, y: 80, width: 120, height: 120)); host.view.addSubview(preview)
    defer { window.isHidden = true; prior?.makeKey() }
    let source = try XCTUnwrap(lease.begin(id: id,
      admission: IOSCameraAdmission(token: 10, viewId: 12, handle: String(repeating: "e", count: 64), generation: 1, purpose: .unified),
      view: preview, root: root, cancelWork: {}, expired: { _, _ in }))
    let format = UIGraphicsImageRendererFormat(); format.scale = 1
    let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8), format: format).image { context in
      UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    }.cgImage!
    XCTAssertTrue(lease.install(image, source: source, preview: preview)); lease.finishedWork(source)
    XCTAssertTrue(lease.associate(id: id, sourceHandle: source.admission.handle,
      selectedHandle: alias, selection: "address"))
    let work = IOSCameraAdmission(token: 11, viewId: 13, handle: alias, generation: 2, purpose: .receiveAddress)
    XCTAssertTrue(lease.registerCameraWork(id: id, admission: work))
    var reply: [String: Any]?
    onMain { messenger.call("cancelVaultAddressScan", arguments: args) { reply = $0 as? [String: Any] } }
    XCTAssertFalse(lease.hasPresentation, "Cancel conceals before publishing a cleanup reply")
    XCTAssertNil(reply, "Pending exact native image work must drain first")
    lease.cameraDrained(work)
    XCTAssertEqual(reply?["status"] as? String, "revoked")
    XCTAssertTrue(lease.isAbsent(id: id))
    XCTAssertTrue(coordinator.storageGate.hasForeignOwner(nil), "Hidden acknowledgement still owns final root release")
    _ = bridgeCall(messenger, "acknowledgeVaultAddressScanHidden", args)
    XCTAssertFalse(coordinator.storageGate.hasForeignOwner(nil))
    XCTAssertEqual(sessions.roundReviews, 0)
  }

  func testSelectedCameraFailureAfterFirstPresentationAllowsFreshNeutralFreeze() throws {
    try reproduceSelectedCameraFailure(firstFramePresented: true)
  }

  func testActualUnifiedCameraShowsUnsupportedGuidanceForNonASCIIFrameAndKeepsScanning() throws {
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    create(coordinator)
    // Custody was created outside the bridge; observe it before echoing context.
    XCTAssertFalse(bridgeCall(messenger, "readScreenLockAdvice", ["version": 1]) is FlutterError)
    let id = String(repeating: "c", count: 64)
    let started = try XCTUnwrap(bridgeCall(messenger, "startUnifiedScan",
      ["version": 2, "id": id, "purpose": "any"]) as? [String: Any])
    let handle = try XCTUnwrap(started["handle"] as? String)
    var platform: IOSQrCameraPlatformView!
    onMain {
      platform = IOSQrCameraPlatformView(
        frame: CGRect(x: 0, y: 0, width: 160, height: 160), viewId: 4192,
        arguments: ["handle": handle], messenger: messenger, bridge: bridge)
      platform.view().layoutIfNeeded()
    }
    let record = try XCTUnwrap(platform.testCaptureRecord)
    let guidance = expectation(description: "unsupported-QR guidance")
    var cameraResults: [FlutterMethodCall] = []
    onMain {
      messenger.outbound = { call in
        if call.method == "result" { cameraResults.append(call) }
        guard call.method == "unifiedScanEvent",
              let value = call.arguments as? [String: Any], value["id"] as? String == id,
              value["phase"] as? String == "unsupported",
              (value["result"] as? [String: Any])?["code"] as? String == "unsupported_qr" else { return }
        guidance.fulfill()
      }
      platform.testReceiveDecodedFragment("한글 QR 코드")
    }
    wait(for: [guidance], timeout: 8)
    onMain {
      messenger.outbound = nil
      XCTAssertTrue(cameraResults.isEmpty, "A non-ASCII frame must not end the unified camera")
      XCTAssertFalse(record.isClosing)
    }
    let command: [String: Any] = ["version": 1, "id": id, "handle": handle,
      "generation": try XCTUnwrap(started["generation"])]
    _ = bridgeCall(messenger, "cancelUnifiedScan", command)
    _ = bridgeCall(messenger, "acknowledgeUnifiedScanCancelledHidden", command)
    XCTAssertFalse(gate.hasCleanupFault)
  }

  func testScanChannelRejectsMalformedRequestsBeforeTakingOwnership() {
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
    let keys = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(
      testKeychain: keys, testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate)
    let bridge = NativeBridge(
      testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() },
      testVault: coordinator, admission: admission, testPresentationSafe: { true },
      testCameraAuthorized: { true }, testAddressWork: IOSTestPrivateWork(),
      testSessionSnapshot: Self.syntheticSessionSnapshot())
    let messenger = NativeBridgeTestMessenger()
    onMain {
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    let reads = keys.readPolicies.count
    for method in [
      "startUnifiedScan", "adoptUnifiedScan", "readSelectedScanState", "consumeSelectedScanState",
      "acknowledgeUnifiedScanSelection", "acknowledgeScanPresentation", "cancelUnifiedScan",
      "acknowledgeUnifiedScanCancelledHidden", "startVaultAddressScan", "verifyVaultAddress",
      "cancelVaultAddressScan", "acknowledgeVaultAddressScanHidden", "startSigningScan",
      "acknowledgeSigningScanHidden", "finishSharedSpend", "sharedSpendResponseFrame",
      "cancelSigningScan", "cancelSharedSpendReview", "concealSharedSpendResponse",
      "redisplaySharedSpendResponse", "terminateSigningOperation",
    ] {
      let result = bridgeCall(messenger, method, ["version": -1])
      XCTAssertEqual((result as? FlutterError)?.code, "invalid_argument", method)
      XCTAssertFalse(gate.hasForeignOwner(nil), method)
      XCTAssertFalse(bridge.cameraAdmissions.hasOwner, method)
      XCTAssertEqual(keys.readPolicies.count, reads, method)
    }
    XCTAssertNil(bridgeCall(messenger, "unknownScanMethod", nil))
  }

  func testActualUnifiedCameraTerminationWaitsForMetadataQueueBeforeSelectionAck() throws {
    // Public RoundRequest first-fragment setup, not an optical/sensor test.
    // Cleanup uses the actual platform view, capture record, storage child and
    // session/metadata queues. Never send the camera channel's start command.
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
    let keys = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(
      testKeychain: keys, testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true }, testAddressWork: IOSTestPrivateWork())
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    create(coordinator)
    _ = bridgeCall(messenger, "readScreenLockAdvice", ["version": 1])
    let reads = keys.readPolicies.count
    let id = String(repeating: "d", count: 64)
    for invalid: [String: Any] in [
      ["version": 1, "id": id],
      ["version": 1, "id": id, "purpose": "any"],
      ["version": 2, "id": id],
      ["version": 2, "id": id, "purpose": "request"],
    ] {
      XCTAssertEqual((bridgeCall(messenger, "startUnifiedScan", invalid) as? FlutterError)?.code,
        "invalid_argument")
      XCTAssertFalse(gate.hasForeignOwner(nil))
      XCTAssertEqual(keys.readPolicies.count, reads)
    }
    let started = try XCTUnwrap(bridgeCall(messenger, "startUnifiedScan",
      ["version": 2, "id": id, "purpose": "any"]) as? [String: Any])
    let sourceHandle = try XCTUnwrap(started["handle"] as? String)
    let generation = try XCTUnwrap(started["generation"])
    var platform: IOSQrCameraPlatformView!
    onMain {
      platform = IOSQrCameraPlatformView(
        frame: CGRect(x: 0, y: 0, width: 160, height: 160), viewId: 4191,
        arguments: ["handle": sourceHandle], messenger: messenger, bridge: bridge)
      platform.view().layoutIfNeeded()
      XCTAssertFalse(platform.testCaptureSessionRunning)
    }
    let record = try XCTUnwrap(platform.testCaptureRecord)
    XCTAssertEqual(record.source.handle, sourceHandle)
    XCTAssertFalse(record.isClosing)
    // First fragment of package_signing_round_app_e2e's public
    // base-ordinary-ironwood/round 0. This test cancels before completing the
    // message; it exercises the actual source-queue fence and selected owner.
    let first = "ur:vv-round-request/1-9/lpadascfamplcysrbzrdhehdrnpdaohdcxsskikihydwmylnprmystvtdmoygwjshgdytdswimhljebypmrssnwzpdrdykolaaaxaoaahdcxsbgybegddyhpcerhrdfsaekgntmuwsiovofdwtlnpkfliebgoxtpztwfoxtntolaahhdcxuojkwtzsbncwchmeeslnwzaakkkgimzckicarssrsbtsvwjtzmlejotkmwlrhkdtamhdmulnhdcxsskikihydwmylnprmystvtdmoygwjshgdytdswimhljebypmrssnwzpdrdykolaaaohdcxsbgybegddyhpcerhrdfsaekgntmuwsiovofdwtlnpkfliebgoxtpztwfoxtntolalylsaehdcxrlwdteisoxksnlwm"
    let candidate = expectation(description: "actual source queue fence publishes candidate")
    var observedCandidate = false
    onMain {
      messenger.outbound = { call in
        guard call.method == "unifiedScanEvent",
              let value = call.arguments as? [String: Any],
              value["id"] as? String == id,
              value["phase"] as? String == "candidate", !observedCandidate else { return }
        observedCandidate = true
        candidate.fulfill()
      }
      platform.testReceiveDecodedFragment(first)
    }
    wait(for: [candidate], timeout: 8)
    onMain { messenger.outbound = nil }
    let command: [String: Any] = [
      "version": 1, "id": id, "handle": sourceHandle, "generation": generation,
    ]
    let adopted = try XCTUnwrap(bridgeCall(messenger, "adoptUnifiedScan", command) as? [String: Any])
    XCTAssertEqual(adopted["requestState"] as? String, "scanning")
    let session = try XCTUnwrap(adopted["session"] as? [String: Any])
    let selectedHandle = try XCTUnwrap(session["handle"] as? String)
    XCTAssertNotEqual(selectedHandle, sourceHandle)
    // Cancel after native selection but before its presentation ACK. A live
    // selection ACK requires an acquired sensor session, which this test must
    // not fake. The real selected cleanup binding and camera child already exist.
    XCTAssertEqual(record.currentConsumer.handle, selectedHandle)
    XCTAssertFalse(record.captureClosedAppDrained)

    let entered = expectation(description: "actual metadata queue is held before the production close sentinel")
    let released = expectation(description: "actual metadata queue barrier released")
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    platform.testEnqueueMetadataWork {
      entered.fulfill()
      XCTAssertEqual(release.wait(timeout: .now() + 8), .success)
      released.fulfill()
    }
    wait(for: [entered], timeout: 8)
    let terminated = expectation(description: "public termination joins actual camera cleanup")
    var reply: Any?
    onMain {
      messenger.call("terminateSigningOperation", arguments: ["version": 1, "id": id]) {
        reply = $0; terminated.fulfill()
      }
    }
    let closing = expectation(description: "production capture close is waiting for metadata drain")
    func observeClosing(_ remaining: Int) {
      guard record.isClosing else {
        guard remaining > 0 else {
          XCTFail("Public termination never started actual capture cleanup")
          closing.fulfill(); return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { observeClosing(remaining - 1) }
        return
      }
      XCTAssertNil(reply, "The actual metadata queue must drain before the cleanup reply")
      XCTAssertFalse(record.captureClosedAppDrained)
      XCTAssertFalse(record.hasFault)
      XCTAssertTrue(gate.hasForeignOwner(nil))
      closing.fulfill()
    }
    onMain { observeClosing(200) }
    wait(for: [closing], timeout: 4)
    release.signal()
    wait(for: [released, terminated], timeout: 8)
    XCTAssertNil(reply as? FlutterError)
    // Preserve the first cleanup failure rather than cascading into new-owner errors.
    if reply is FlutterError { return }
    let closed = try XCTUnwrap(reply as? [String: Any])
    XCTAssertEqual(closed["status"] as? String, "closed")
    XCTAssertTrue(record.captureClosedAppDrained)
    XCTAssertFalse(record.hasFault)
    XCTAssertFalse(gate.hasCleanupFault)
    onMain { XCTAssertFalse(platform.testCaptureSessionRunning) }
    let hidden = try XCTUnwrap(bridgeCall(messenger, "acknowledgeScanPresentation", [
      "version": 1, "id": id, "handle": selectedHandle, "selection": "request",
    ]) as? [String: Any])
    XCTAssertEqual(hidden["status"] as? String, "hidden")
    XCTAssertTrue(record.hiddenAndRootReleased)
    XCTAssertFalse(gate.hasForeignOwner(nil))
    XCTAssertEqual(keys.readPolicies.count, reads)

    let freshId = String(repeating: "e", count: 64)
    let fresh = try XCTUnwrap(bridgeCall(messenger, "startUnifiedScan",
      ["version": 2, "id": freshId, "purpose": "any"]) as? [String: Any])
    let freshHandle = try XCTUnwrap(fresh["handle"] as? String)
    XCTAssertNotEqual(freshHandle, sourceHandle)
    let freshCommand: [String: Any] = ["version": 1, "id": freshId,
      "handle": freshHandle, "generation": try XCTUnwrap(fresh["generation"])]
    _ = bridgeCall(messenger, "cancelUnifiedScan", freshCommand)
    _ = bridgeCall(messenger, "acknowledgeUnifiedScanCancelledHidden", freshCommand)
    XCTAssertFalse(gate.hasForeignOwner(nil))
    XCTAssertFalse(gate.hasCleanupFault)
    XCTAssertEqual(keys.readPolicies.count, reads)
  }

  func testSelectedCameraFailureBeforeFirstPresentationClearsPendingFreeze() throws {
    try reproduceSelectedCameraFailure(firstFramePresented: false)
  }

  func testSelectedCameraFailureCleanupWaitsForExactCameraDrain() throws {
    try reproduceSelectedCameraFailure(firstFramePresented: false, drainBeforeCleanup: false)
  }

  private func reproduceSelectedCameraFailure(
    firstFramePresented: Bool, drainBeforeCleanup: Bool = true
  ) throws {
    // Public synthetic coordinator state; no private request, camera or device.
    let admission = IOSRustAdmission(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, sessions: sessions)
    var nativeCancels = 0
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true },
      testSigningRoundCancelIntake: { _ in nativeCancels += 1; return 0 })
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    create(coordinator)
    _ = bridgeCall(messenger, "readScreenLockAdvice", ["version": 1])
    let id = String(repeating: "d", count: 64)
    _ = bridgeCall(messenger, "terminateSigningOperation", ["version": 1, "id": id])
    let lazy = try XCTUnwrap(Mirror(reflecting: bridge).children
      .first { $0.label?.contains("signingRounds") == true })
    let rounds = try XCTUnwrap((lazy.value as? IOSSigningRoundCoordinator)
      ?? Mirror(reflecting: lazy.value).children.first?.value as? IOSSigningRoundCoordinator)
    let registry = try XCTUnwrap(Mirror(reflecting: bridge).children
      .first { $0.label == "cameraAdmissions" }?.value as? IOSCameraAdmissionRegistry)
    let presentation = try XCTUnwrap(Mirror(reflecting: bridge).children
      .first { $0.label == "scanPreviewPresentation" }?.value as? IOSScanPreviewPresentation)
    let root = try coordinator.storageGate.reserveOwner()
    var native = VaultRoundScanResult()
    native.status = 0; native.frame_state = 0
    _ = withUnsafeMutableBytes(of: &native.scan) { $0.initializeMemory(as: UInt8.self, repeating: 0x72) }
    let selected = try rounds.adopt(id: id, begin: native, storageOwner: root).get().handle
    XCTAssertTrue(registry.beginScan(selected, purpose: .requestReview))
    let camera = try XCTUnwrap(bridge.reserveCamera(viewId: 190, handle: selected))
    XCTAssertTrue(bridge.attachCamera(camera) {})
    XCTAssertTrue(bridge.registerScanPreviewCameraWork(camera))

    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive })
    let prior = scene.windows.first { $0.isKeyWindow }
    let window = UIWindow(windowScene: scene), host = UIViewController()
    window.rootViewController = host; window.makeKeyAndVisible(); host.view.frame = window.bounds
    let preview = UIView(frame: CGRect(x: 20, y: 80, width: 120, height: 120))
    host.view.addSubview(preview)
    var nextRoot: IOSVaultStorageGate.Owner?
    defer {
      presentation.clearAll(); root.close(); nextRoot?.close()
      window.isHidden = true; prior?.makeKey()
    }
    let neutral = IOSCameraAdmission(token: 1, viewId: 189,
      handle: String(repeating: "e", count: 64), generation: 1, purpose: .unified)
    let source = try XCTUnwrap(presentation.begin(id: id, admission: neutral,
      view: preview, root: root, cancelWork: {}, expired: { _, _ in }))
    let format = UIGraphicsImageRendererFormat(); format.scale = 1
    let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8), format: format).image { context in
      UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    }.cgImage!
    XCTAssertTrue(presentation.install(image, source: source, preview: preview))
    presentation.finishedWork(source)
    XCTAssertTrue(presentation.associate(id: id, sourceHandle: neutral.handle,
      selectedHandle: selected, selection: "request"))
    if firstFramePresented {
      presentation.clear(id: id, handle: selected, retainAssociation: true) {}
    }
    XCTAssertEqual(presentation.hasPresentation, !firstFramePresented)
    XCTAssertTrue(presentation.matches(id: id, handle: selected, selection: "request"))

    // Stale callers cannot consume another id or another selected handle.
    for stale in [
      ["version": 1, "id": String(repeating: "b", count: 64), "handle": selected],
      ["version": 1, "id": id, "handle": String(repeating: "c", count: 64)],
    ] as [[String: Any]] {
      XCTAssertEqual((bridgeCall(messenger, "cancelSigningScan", stale) as? [String: Any])?["status"] as? String, "absent")
      XCTAssertTrue(rounds.hasOwner)
      XCTAssertTrue(presentation.matches(id: id, handle: selected, selection: "request"))
    }
    XCTAssertEqual(nativeCancels, 0)

    // The actual error/stop path releases the camera before Dart asks to cancel.
    bridge.scanPreviewCameraClosing(camera)
    bridge.releaseCamera(camera)
    if drainBeforeCleanup { bridge.scanPreviewCameraDrained(camera) }
    XCTAssertFalse(rounds.hasOwner)
    XCTAssertEqual(nativeCancels, 1, "Immediate native status 0 removes the stage before Dart cleanup")
    let args: [String: Any] = ["version": 1, "id": id, "handle": selected]
    let cancelled: [String: Any]
    if drainBeforeCleanup {
      cancelled = try XCTUnwrap(bridgeCall(messenger, "cancelSigningScan", args) as? [String: Any])
    } else {
      var reply: [String: Any]?
      onMain { messenger.call("cancelSigningScan", arguments: args) { reply = $0 as? [String: Any] } }
      XCTAssertFalse(presentation.hasPresentation, "Pixels hide before the camera drain barrier")
      XCTAssertNil(reply)
      let stale = IOSCameraAdmission(token: camera.token, viewId: camera.viewId,
        handle: camera.handle, generation: camera.generation &+ 1, purpose: camera.purpose)
      bridge.scanPreviewCameraDrained(stale)
      XCTAssertNil(reply, "A stale camera drain cannot finish exact cleanup")
      bridge.scanPreviewCameraDrained(camera)
      cancelled = try XCTUnwrap(reply)
    }
    XCTAssertEqual(cancelled["status"] as? String, "absent")
    XCTAssertEqual((bridgeCall(messenger, "cancelSigningScan",
      ["version": 1, "id": id, "handle": selected]) as? [String: Any])?["status"] as? String, "absent")
    XCTAssertEqual(nativeCancels, 1)
    XCTAssertFalse(presentation.hasWork)
    // Preserve the first failure and avoid secondary owner-reservation errors.
    if presentation.hasWork { return }
    XCTAssertTrue(presentation.isAbsent(id: id))
    XCTAssertFalse(coordinator.storageGate.hasForeignOwner(nil))
    nextRoot = try coordinator.storageGate.reserveOwner()
    let fresh = IOSCameraAdmission(token: 2, viewId: 191,
      handle: String(repeating: "f", count: 64), generation: 2, purpose: .unified)
    let next = presentation.begin(id: String(repeating: "a", count: 64), admission: fresh,
      view: preview, root: nextRoot!, cancelWork: {}, expired: { _, _ in })
    XCTAssertNotNil(next, "Acknowledged camera-error cleanup must not leave a completed association that rejects the next neutral freeze")
    if let next {
      _ = bridgeCall(messenger, "cancelSigningScan", ["version": 1, "id": id, "handle": selected])
      XCTAssertTrue(presentation.isCurrent(next), "Duplicate old cleanup must not clear a fresh presentation")
      presentation.clear(id: next.id) {}; presentation.finishedWork(next)
    }
  }

  func testRequestCancellationPreservesOtherPurposeWorkAndAddressAssociation() throws {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    let presentation = try XCTUnwrap(Mirror(reflecting: bridge).children
      .first { $0.label == "scanPreviewPresentation" }?.value as? IOSScanPreviewPresentation)
    let id = String(repeating: "a", count: 64), selected = String(repeating: "b", count: 64)
    let args: [String: Any] = ["version": 1, "id": id, "handle": selected]
    for purpose in [IOSCameraPurpose.receiveAddress, .unified] {
      let work = IOSCameraAdmission(token: 10, viewId: 50, handle: selected, generation: 1, purpose: purpose)
      XCTAssertTrue(presentation.registerCameraWork(id: id, admission: work))
      XCTAssertFalse(presentation.ownsRequestAssociation(id: id, selectedHandle: selected))
      XCTAssertEqual((bridgeCall(messenger, "cancelSigningScan", args) as? [String: Any])?["status"] as? String, "absent")
      XCTAssertFalse(presentation.isAbsent(id: id), "Request cleanup cannot consume another purpose's work")
      presentation.cameraDrained(work)
    }
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive })
    let prior = scene.windows.first { $0.isKeyWindow }
    let window = UIWindow(windowScene: scene), host = UIViewController()
    window.rootViewController = host; window.makeKeyAndVisible(); host.view.frame = window.bounds
    let preview = UIView(frame: CGRect(x: 20, y: 80, width: 120, height: 120)); host.view.addSubview(preview)
    let root = try coordinator.storageGate.reserveOwner()
    let sourceAdmission = IOSCameraAdmission(token: 11, viewId: 51,
      handle: String(repeating: "c", count: 64), generation: 1, purpose: .unified)
    let source = try XCTUnwrap(presentation.begin(id: id, admission: sourceAdmission,
      view: preview, root: root, cancelWork: {}, expired: { _, _ in }))
    defer { presentation.clearAll(); root.close(); window.isHidden = true; prior?.makeKey() }
    let format = UIGraphicsImageRendererFormat(); format.scale = 1
    let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8), format: format).image { context in
      UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    }.cgImage!
    XCTAssertTrue(presentation.install(image, source: source, preview: preview)); presentation.finishedWork(source)
    _ = bridgeCall(messenger, "cancelSigningScan", ["version": 1, "id": id, "handle": sourceAdmission.handle])
    XCTAssertTrue(presentation.isCurrent(source), "A neutral source handle grants no request cleanup authority")
    XCTAssertTrue(presentation.hasPresentation)
    XCTAssertTrue(presentation.associate(id: id, sourceHandle: sourceAdmission.handle,
      selectedHandle: selected, selection: "address"))
    for completed in [false, true] {
      if completed { presentation.clear(id: id, handle: selected, retainAssociation: true) {} }
      XCTAssertFalse(presentation.ownsRequestAssociation(id: id, selectedHandle: selected))
      XCTAssertEqual((bridgeCall(messenger, "cancelSigningScan", args) as? [String: Any])?["status"] as? String, "absent")
      XCTAssertTrue(presentation.matches(id: id, handle: selected, selection: "address"))
      XCTAssertEqual(presentation.hasPresentation, !completed)
    }
  }

  func testAbsentSelectedCleanupBridgeReturnsAbsentWithoutRecordCleanup() {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission)
    let messenger = NativeBridgeTestMessenger()
    let id = String(repeating: "e", count: 64)
    var observations: [(IOSUnifiedScanCommand.Selection, String, Bool)] = []
    bridge.testUnifiedSelectedCleanupObserver = { observations.append(($0, $1, $2)) }
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }

    let cancelled = bridgeCall(
      messenger, "cancelVaultAddressScan", ["version": 1, "id": id]) as! [String: Any]
    XCTAssertEqual(Set(cancelled.keys), ["version", "status"])
    XCTAssertEqual(cancelled["status"] as? String, "absent")

    let address = bridgeCall(
      messenger, "acknowledgeVaultAddressScanHidden", ["version": 1, "id": id]) as! [String: Any]
    XCTAssertEqual(Set(address.keys), ["version", "status"])
    XCTAssertEqual(address["status"] as? String, "absent")

    let request = bridgeCall(
      messenger, "terminateSigningOperation", ["version": 1, "id": id]) as! [String: Any]
    XCTAssertEqual(Set(request.keys), ["version", "id", "status"])
    XCTAssertEqual(request["status"] as? String, "absent")
    XCTAssertTrue(
      observations.isEmpty,
      "Absent public routes have no unified selected record to clean up"
    )
  }

  func testQueuedGenericAdmissionAndResultAreInvalidatedByCustodyTransition() {
    let admission = IOSRustAdmission()
    let queued = admission.ticket()
    XCTAssertEqual(admission.dispatch(queued) { 1 }, 1)
    admission.transition {}
    XCTAssertFalse(admission.isCurrent(queued))
    var called = false
    XCTAssertNil(admission.dispatch(queued) { called = true })
    XCTAssertFalse(called)
    let current = admission.ticket()
    XCTAssertEqual(admission.dispatch(current) { 2 }, 2)
  }

  func testAccountRevealAcceptsOnlyExactVersionAndOpaqueLowercaseIdentity() {
    let id = String(repeating: "a", count: 64)
    XCTAssertEqual(IOSAccountReveal.parse(["version": 1, "id": id]), id)
    XCTAssertEqual(IOSAccountReveal.intentBytes(id), [UInt8](repeating: 0xaa, count: 32))
    let invalid: [[String: Any]] = [
      ["version": true, "id": id], ["version": 1.0, "id": id],
      ["version": 2, "id": id], ["version": 1, "id": id.uppercased()],
      ["version": 1, "id": id + "\n"], ["version": 1, "id": "a"],
      ["version": 1, "id": id, "secret": "forbidden"],
    ]
    for value in invalid { XCTAssertNil(IOSAccountReveal.parse(value)) }
    XCTAssertNil(IOSAccountReveal.intentBytes(id.uppercased()))
    XCTAssertNil(IOSAccountReveal.intentBytes(id + "0"))
    XCTAssertNil(IOSAccountReveal.intentBytes(String(repeating: "0", count: 64)))
  }

  func testCapturedAccountBiometricRetirementEndsOriginalActionAndOnlyFreshActionUsesCredential() throws {
    var policy = IOSSigningAuthorizationPolicy.credentialThenBiometrics
    var factorCalls = 0
    let (store, _, directory) = try actualMultiWalletStore(
      authenticateBiometricEnrollment: { _, current in
        XCTAssertTrue(current())
        factorCalls += 1
        policy = .credential
        return true
      }, signingPolicyReader: { _ in policy })
    defer { try? FileManager.default.removeItem(at: directory) }
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      sessions: sessions, testMultiWallet: store)
    installFixedSelectedReauthorization(on: coordinator, store: store)
    onMain { coordinator.didBecomeActive() }
    XCTAssertNil(export(coordinator, expected: IOSVaultBiometrics.policyChangedFailure()))
    awaitCleanup(coordinator)
    XCTAssertEqual(factorCalls, 1)
    XCTAssertEqual(sessions.pairingExports, 0)
    XCTAssertEqual(sessions.pairingRenders, 0)
    XCTAssertEqual(sessions.pairingCancelledLeases, sessions.pairingExportLeases)
    XCTAssertNotNil(export(coordinator))
    XCTAssertEqual(factorCalls, 1, "Only a fresh credential-only owner may continue after confirmed retirement")
    XCTAssertEqual(sessions.pairingExports, 1)
    XCTAssertEqual(sessions.pairingRenders, 1)
  }

  func testCapturedSigningBiometricRetirementCannotPublishReadGrantBeforeFreshAdmission() throws {
    var policy = IOSSigningAuthorizationPolicy.credentialThenBiometrics
    var factorCalls = 0
    let (store, _, directory) = try actualMultiWalletStore(
      authenticateBiometricEnrollment: { _, current in
        XCTAssertTrue(current())
        factorCalls += 1
        policy = .credential
        return true
      }, signingPolicyReader: { _ in policy })
    defer { try? FileManager.default.removeItem(at: directory) }
    var token = VaultNativeToken()
    withUnsafeMutableBytes(of: &token) { _ = $0.initializeMemory(as: UInt8.self, repeating: 0x73) }
    let intent = IOSSelectedReauthorizationPurpose.ordinarySign.intent(token: token)
    let pin = IOSWalletPIN()
    defer { pin.erase() }
    [UInt8(1), 2, 3, 4, 5, 6].forEach { _ = pin.append($0) }
    XCTAssertThrowsError(try store.reauthorizeSelected(
      pin: pin, intent: intent, selectedSession: store.selectionSession(),
      policy: .credentialThenBiometrics, deadline: IOSMonotonicClock.now() + 120, current: { true })) {
      XCTAssertEqual($0 as? IOSVaultFailure, IOSVaultBiometrics.policyChangedFailure())
    }
    var secretReads = 0
    XCTAssertThrowsError(try store.withSelectedPayload(current: { true }) { _ in secretReads += 1 })
    XCTAssertEqual(secretReads, 0)
    let fresh = try store.reauthorizeSelected(
      pin: pin, intent: intent, selectedSession: store.selectionSession(),
      policy: .credential, deadline: IOSMonotonicClock.now() + 120, current: { true })
    XCTAssertEqual(fresh.outcome, .ok)
    XCTAssertEqual(fresh.continuation.count, 32)
    XCTAssertEqual(factorCalls, 1)
    try store.releasePending(fresh.continuation)
  }

  func testActualAccountRevealRequiresInstalledAuthorizationHandler() throws {
    let sessions = FaultVaultSessions()
    let (store, _, directory) = try actualMultiWalletStore()
    defer { try? FileManager.default.removeItem(at: directory) }
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      sessions: sessions, testMultiWallet: store)
    onMain { coordinator.didBecomeActive() }
    XCTAssertNil(export(coordinator, expected: .unavailable))
    XCTAssertEqual(sessions.pairingExportBegins.count, 1)
    XCTAssertEqual(sessions.pairingExports, 0)
    XCTAssertEqual(sessions.pairingRenders, 0)
    awaitCleanup(coordinator)
    XCTAssertEqual(sessions.pairingCancelledLeases, sessions.pairingExportLeases)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testActualAccountRevealWaitsForFreshCredentialAndPreservesAuthenticationInactivity() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, store, directory) = try actualMultiWalletCoordinatorWithStore(sessions: sessions)
    defer { try? FileManager.default.removeItem(at: directory) }
    var request: IOSSelectedWalletVerificationRequest?
    var complete: ((Result<Void, IOSVaultFailure>) -> Void)?
    let handlerEntered = expectation(description: "account handler reentered exact parent admission on main")
    handlerEntered.assertForOverFulfill = true
    let authorized = expectation(description: "fresh account authorization delivered")
    var handle: IOSVaultDisplayBuffer?
    onMain {
      coordinator.installSelectedVerification { capturedRequest, completion in
        XCTAssertTrue(Thread.isMainThread)
        XCTAssertTrue(capturedRequest.isCurrent(),
          "The handler must synchronously inspect its parent outside the admission transition mutex")
        request = capturedRequest
        complete = completion
        handlerEntered.fulfill()
      }
      coordinator.didBecomeActive()
      coordinator.exportAccount(id: Self.accountRevealId) { result in
        XCTAssertNil(result.failure)
        handle = try? result.get()
        authorized.fulfill()
      }
    }
    wait(for: [handlerEntered], timeout: 8)
    let captured = try XCTUnwrap(request)
    XCTAssertEqual(captured.lease.count, 32)
    XCTAssertTrue(captured.deadline.isFinite)
    XCTAssertTrue(captured.isCurrent())
    XCTAssertEqual(sessions.pairingExports, 0)
    XCTAssertEqual(sessions.pairingRenders, 0)
    XCTAssertNil(handle)
    onMain { coordinator.willResignActive(preserveAdmittedOperation: true) }
    XCTAssertTrue(captured.isCurrent(), "Authentication-owned inactivity preserves the exact admitted parent")
    onMain { coordinator.didBecomeActive() }
    let pin = IOSWalletPIN()
    defer { pin.erase() }
    [UInt8(1), 2, 3, 4, 5, 6].forEach { _ = pin.append($0) }
    let verified = try store.verifySelectedOperation(
      pin: pin, lease: captured.lease, selectedSession: store.selectionSession(),
      policy: .credential, deadline: captured.deadline, current: captured.isCurrent)
    XCTAssertEqual(verified.outcome, .ok)
    XCTAssertTrue(verified.continuation.isEmpty)
    onMain { complete?(.success(())) }
    wait(for: [authorized], timeout: 8)
    XCTAssertNotNil(handle?.withBytes { $0.count })
    XCTAssertEqual(sessions.pairingExports, 1)
    XCTAssertEqual(sessions.pairingRenders, 1)
    discard(coordinator)
    XCTAssertNil(handle?.withBytes { $0.count })
  }

  func testActualAccountRevealCancellationProducesNoQRAndRetiresExactLease() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer { try? FileManager.default.removeItem(at: directory) }
    onMain {
      coordinator.installSelectedVerification { _, completion in completion(.failure(.cancelled)) }
      coordinator.didBecomeActive()
    }
    XCTAssertNil(export(coordinator, expected: .cancelled))
    awaitCleanup(coordinator)
    XCTAssertEqual(sessions.pairingExports, 0)
    XCTAssertEqual(sessions.pairingRenders, 0)
    XCTAssertEqual(sessions.pairingCancelledLeases, sessions.pairingExportLeases)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testActualAccountBackgroundWaitsForLateAuthorizationThenRetiresOnlyOriginalLease() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer { try? FileManager.default.removeItem(at: directory) }
    var request: IOSSelectedWalletVerificationRequest?
    var complete: ((Result<Void, IOSVaultFailure>) -> Void)?
    let handlerEntered = expectation(description: "account handler reentered exact parent admission on main")
    handlerEntered.assertForOverFulfill = true
    let terminal = expectation(description: "background account owner drains authorization")
    var callbacks = 0
    onMain {
      coordinator.installSelectedVerification { capturedRequest, completion in
        XCTAssertTrue(Thread.isMainThread)
        XCTAssertTrue(capturedRequest.isCurrent(),
          "The handler must synchronously inspect its parent outside the admission transition mutex")
        request = capturedRequest
        complete = completion
        handlerEntered.fulfill()
      }
      coordinator.didBecomeActive()
      coordinator.exportAccount(id: Self.accountRevealId) { result in
        XCTAssertEqual(result.failure, .cancelled)
        XCTAssertNil(try? result.get())
        callbacks += 1
        terminal.fulfill()
      }
    }
    wait(for: [handlerEntered], timeout: 8)
    let captured = try XCTUnwrap(request)
    XCTAssertTrue(captured.isCurrent())
    onMain { coordinator.didEnterBackground() }
    XCTAssertFalse(captured.isCurrent())
    XCTAssertEqual(callbacks, 0, "Cancellation must retain custody until pending native authentication drains")
    XCTAssertEqual(sessions.pairingExportCancels, 0)
    onMain { complete?(.success(())) }
    wait(for: [terminal], timeout: 8)
    awaitCleanup(coordinator)
    XCTAssertEqual(callbacks, 1)
    XCTAssertEqual(sessions.pairingExports, 0)
    XCTAssertEqual(sessions.pairingRenders, 0)
    XCTAssertEqual(sessions.pairingCancelledLeases, [captured.lease])
    onMain { complete?(.success(())) }
    // A second callback queues onto main; a main-queue barrier observes it.
    let drained = expectation(description: "duplicate authorization callback drained")
    DispatchQueue.main.async { drained.fulfill() }
    wait(for: [drained], timeout: 8)
    XCTAssertEqual(callbacks, 1)
    XCTAssertEqual(sessions.pairingCancelledLeases, [captured.lease])
  }

  func testInvalidRevealIdsNeverBeginOrFaultAndEachExportCanRetry() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, store, directory) = try actualMultiWalletCoordinatorWithStore(sessions: sessions)
    defer {
      if IOSVaultNetwork.selected != .mainnet { switchSelectedNetwork(coordinator, store, to: .mainnet) }
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    switchSelectedNetwork(coordinator, store, to: .testnet)
    let malformed = [String(Self.accountRevealId.dropLast()), Self.accountRevealId.uppercased(),
      String(repeating: "g", count: 64), String(repeating: "0", count: 64)]
    for kind in [IOSAccountExportKind.account, .receiveAddress, .pqReceiveAddress] {
      func reveal(_ id: String, completion: @escaping IOSVaultCoordinator.AccountExportCompletion) {
        if kind == .pqReceiveAddress {
          coordinator.revealQuantumSafeAddress(id: id, completion: completion)
        } else {
          coordinator.exportAccount(id: id, kind: kind, completion: completion)
        }
      }
      let begins = sessions.pairingExportBegins.count
      let invalidations = sessions.viewingInvalidations
      onMain {
        for id in malformed {
          var failure: IOSVaultFailure?
          reveal(id) { failure = $0.failure }
          XCTAssertEqual(failure, .native)
          XCTAssertEqual(sessions.pairingExportBegins.count, begins)
          XCTAssertEqual(sessions.viewingInvalidations, invalidations)
          XCTAssertFalse(coordinator.hasCleanupFault)
          XCTAssertFalse(coordinator.isBusy)
        }
      }
      let ready = expectation(description: "valid reveal after rejected IDs")
      onMain {
        reveal(String(repeating: "0", count: 63) + "1") { result in
          XCTAssertNil(result.failure)
          XCTAssertNotNil((try? result.get())?.withBytes { $0.count })
          ready.fulfill()
        }
      }
      wait(for: [ready], timeout: 8)
      XCTAssertEqual(sessions.pairingExportBegins.count, begins + 1)
      XCTAssertEqual(sessions.pairingExportBegins.last?.0, kind.rawValue)
      discard(coordinator)
    }
  }

  func testUnexpectedInvalidInputAfterExportBeginStillFaultsCustody() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer { try? FileManager.default.removeItem(at: directory) }
    onMain { coordinator.didBecomeActive() }
    sessions.pairingExportBeginOverride = {
      VaultNativeLeaseResult(status: 1, lease: VaultNativeToken())
    }
    XCTAssertNil(export(coordinator, expected: .storage))
    XCTAssertEqual(sessions.pairingExportBegins.count, 1)
    XCTAssertTrue(coordinator.hasCleanupFault)
    XCTAssertNil(export(coordinator, expected: .storage))
    XCTAssertEqual(sessions.pairingExportBegins.count, 1)
  }

  func testActualReceiveAddressNeverRequestsAccountAuthorization() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer { try? FileManager.default.removeItem(at: directory) }
    let ready = expectation(description: "receive address without account authorization")
    onMain {
      coordinator.installSelectedVerification { _, _ in XCTFail("RECEIVE must not request account authorization") }
      coordinator.didBecomeActive()
      coordinator.exportAccount(id: Self.accountRevealId, kind: .receiveAddress) { result in
        XCTAssertNil(result.failure)
        XCTAssertNotNil((try? result.get())?.withBytes { $0.count })
        ready.fulfill()
      }
    }
    wait(for: [ready], timeout: 8)
    XCTAssertEqual(sessions.pairingExportBegins.first?.0, IOSAccountExportKind.receiveAddress.rawValue)
    XCTAssertEqual(sessions.pairingExports, 1)
    XCTAssertEqual(sessions.pairingRenders, 0)
    discard(coordinator)
  }

  func testQuantumSafeAddressUsesViewingExportWithoutAnotherCredentialOrRead() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keys, store, directory) = try actualMultiWalletCoordinatorWithStore(sessions: sessions)
    defer {
      if IOSVaultNetwork.selected != .mainnet {
        switchSelectedNetwork(coordinator, store, to: .mainnet)
      }
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    switchSelectedNetwork(coordinator, store, to: .testnet)
    let reads = keys.readPolicies.count
    var credentials = 0
    onMain {
      coordinator.installSelectedReauthorization { _, completion in
        credentials += 1
        completion(.failure(.cancelled))
      }
    }
    let bytes = try XCTUnwrap(revealQuantumSafe(coordinator))
    let display = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    XCTAssertEqual(display["kind"] as? String, "pqReceiveAddress")
    XCTAssertEqual(display["address"] as? String, try publicQuantumSafeAddress())
    XCTAssertEqual(revealQuantumSafe(coordinator, id: String(repeating: "cd", count: 32)), bytes)
    XCTAssertEqual(credentials, 0)
    XCTAssertEqual(keys.readPolicies.count, reads)
    XCTAssertEqual(sessions.pairingExportBegins.last?.0, 3)
    XCTAssertEqual(sessions.pairingExportBegins.map(\.0), [3, 3])
  }

  func testQuantumSafeAddressRefusalsKeepTheViewingExportContract() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, store, directory) = try actualMultiWalletCoordinatorWithStore(sessions: sessions)
    defer {
      if IOSVaultNetwork.selected != .mainnet { switchSelectedNetwork(coordinator, store, to: .mainnet) }
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    switchSelectedNetwork(coordinator, store, to: .testnet)
    sessions.pairingExportBeginOverride = {
      var begun = VaultNativeLeaseResult(); begun.status = 0
      withUnsafeMutableBytes(of: &begun.lease) { $0[0] = 0x42 }
      return begun
    }
    for (status, failure): (UInt32, IOSVaultFailure) in [
      (3, .bindingMismatch), (5, .expired), (11, .networkMismatch), (32, .native),
    ] {
      sessions.pairingExportOverride = {
        VaultNativeFinishResult(status: status, response: VaultMobileBuffer(data: nil, len: 0))
      }
      XCTAssertNil(revealQuantumSafe(coordinator, expected: failure))
    }
    XCTAssertEqual(sessions.viewingInvalidations, 0, "An export refusal reads no custody record")
    XCTAssertEqual(sessions.viewingStatus(), 0)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testQuantumSafeBaseAndHiddenKeepBothAccountChoicesAndTheirPreparedAddress() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keys, store, directory) = try actualMultiWalletCoordinatorWithStore(sessions: sessions)
    defer {
      if IOSVaultNetwork.selected != .mainnet { switchSelectedNetwork(coordinator, store, to: .mainnet) }
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let mainnet = try XCTUnwrap(export(coordinator))
    let mainnetDisplay = try XCTUnwrap(JSONSerialization.jsonObject(with: mainnet) as? [String: Any])
    XCTAssertEqual(mainnetDisplay["network"] as? String, "mainnet")
    XCTAssertNil(mainnetDisplay["quantumStorage"])
    switchSelectedNetwork(coordinator, store, to: .testnet)
    let baseAddress = try XCTUnwrap(revealQuantumSafe(coordinator))
    let basePlain = try XCTUnwrap(export(coordinator))
    let baseAccount = try TestAccountExport(XCTUnwrap(sessions.renderedPairings.last))
    let basePq = try XCTUnwrap(revealQuantumSafe(coordinator, account: true))
    XCTAssertEqual(sessions.pqAccountQrCalls, 1)

    let opened = expectation(description: "hidden viewing and prepared address ready")
    beginPassphrase(coordinator) { XCTAssertNil($0.failure); opened.fulfill() }
    submitPassphrase(coordinator, first: "public café", confirmation: "public café") {
      XCTAssertNil($0.failure)
    }
    wait(for: [opened], timeout: 8)
    let reads = keys.readPolicies.count
    let hiddenAddress = try XCTUnwrap(revealQuantumSafe(coordinator))
    XCTAssertNotEqual(hiddenAddress, baseAddress)
    XCTAssertEqual(revealQuantumSafe(coordinator), hiddenAddress)
    XCTAssertEqual(keys.readPolicies.count, reads, "Hidden receive uses no extra protected read")
    let hiddenPlain = try XCTUnwrap(export(coordinator))
    let hiddenAccount = try TestAccountExport(XCTUnwrap(sessions.renderedPairings.last))
    XCTAssertEqual(hiddenAccount.fieldCount, 6, "Plain hidden export has key21 and no key23")
    XCTAssertNotEqual(hiddenAccount.seedFingerprint, baseAccount.seedFingerprint)
    XCTAssertNotEqual(hiddenAccount.accountCommitment, baseAccount.accountCommitment)
    XCTAssertNotEqual(hiddenAccount.displayName, baseAccount.displayName)
    let hiddenPq = try XCTUnwrap(revealQuantumSafe(coordinator, account: true))
    XCTAssertEqual(sessions.pqAccountQrCalls, 2)
    XCTAssertEqual(revealQuantumSafe(coordinator, account: true), hiddenPq)
    XCTAssertEqual(sessions.pqAccountQrCalls, 3, "Each hidden PQ export uses a fresh purpose6 read")
    XCTAssertNotEqual(hiddenPq, basePq)
    for (plain, quantum) in [(basePlain, basePq), (hiddenPlain, hiddenPq)] {
      let plainDisplay = try XCTUnwrap(JSONSerialization.jsonObject(with: plain) as? [String: Any])
      let pqDisplay = try XCTUnwrap(JSONSerialization.jsonObject(with: quantum) as? [String: Any])
      XCTAssertNil(plainDisplay["quantumStorage"])
      XCTAssertEqual(pqDisplay["quantumStorage"] as? Bool, true)
      XCTAssertEqual(pqDisplay["network"] as? String, "testnet")
    }
    let closed = expectation(description: "hidden close restores base pair")
    onMain { coordinator.closePassphraseContext {
      XCTAssertEqual(try? $0.get(), true); closed.fulfill()
    } }
    wait(for: [closed], timeout: 8)
    XCTAssertEqual(revealQuantumSafe(coordinator), baseAddress)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testQuantumSafeAddressCancelledDuringFinishCannotPublish() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keys, store, directory) = try actualMultiWalletCoordinatorWithStore(sessions: sessions)
    defer {
      if IOSVaultNetwork.selected != .mainnet { switchSelectedNetwork(coordinator, store, to: .mainnet) }
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    switchSelectedNetwork(coordinator, store, to: .testnet)
    let reads = keys.readPolicies.count
    let entered = expectation(description: "prepared address finish entered")
    let released = DispatchSemaphore(value: 0)
    sessions.beforePairingFinish = { entered.fulfill(); released.wait() }
    let settled = expectation(description: "cancelled prepared address")
    onMain { coordinator.revealQuantumSafeAddress(id: Self.accountRevealId) {
      XCTAssertEqual($0.failure, .cancelled); settled.fulfill()
    } }
    wait(for: [entered], timeout: 8)
    onMain { coordinator.willResignActive(allowIdleReset: false, preserveAdmittedOperation: false) }
    released.signal()
    wait(for: [settled], timeout: 8)
    awaitCleanup(coordinator)
    sessions.beforePairingFinish = nil
    onMain { coordinator.didBecomeActive() }
    XCTAssertEqual(keys.readPolicies.count, reads)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  // A failed or unfinished network transition must never race the shared native resets.
  private var paymentResetAllowed: (() -> Bool)?

  private final class PaymentTransition {
    private let lock = NSLock()
    private var open = true
    private var confirmed = false
    private var count = 0
    private var outcome: Result<Void, IOSVaultFailure>?

    var current: Bool {
      lock.lock(); defer { lock.unlock() }
      return open && count == 0
    }

    func record(_ result: Result<Void, IOSVaultFailure>) -> Bool {
      lock.lock(); defer { lock.unlock() }
      count += 1
      guard open, count == 1 else { return false }
      outcome = result
      return true
    }

    func finish(_ wait: XCTWaiter.Result) -> Bool {
      lock.lock(); defer { lock.unlock() }
      guard open else { return false }
      open = false
      guard wait == .completed, count == 1, case .success? = outcome else { return false }
      confirmed = true
      return true
    }

    var settled: Bool {
      lock.lock(); defer { lock.unlock() }
      return confirmed && count == 1
    }
  }

  func testPinDetailsRequireTheSelectedNetworkForEveryReviewKind() throws {
    let (coordinator, _, store, directory) = try actualMultiWalletCoordinatorWithStore(sessions: FaultVaultSessions())
    defer {
      if IOSVaultNetwork.selected != .mainnet { switchSelectedNetwork(coordinator, store, to: .mainnet) }
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let ordinary = try OrdinarySendAdapterContract.load()
    let families = [("ordinary", ordinary.cases, ordinary.binding)] +
      (try PqReviewAdapterContract.load()) + (try VotingReviewAdapterContract.load())
    // A transparent-funded send to another wallet's Quantum-Safe address shows its
    // total leaving, the fee included.
    let amounts = ["ordinary": "0.0003", "send": "0.015", "move_in": "0.025",
                   "move_out": "0.0005", "shielding": "0.0006",
                   "transparent_send": "0.03", "transparent_mixed_send": "0.03"]
    for selected in [IOSVaultNetwork.mainnet, .testnet] {
      if selected == .testnet { switchSelectedNetwork(coordinator, store, to: selected) }
      XCTAssertEqual(IOSVaultNetwork.selected, selected)
      for (name, cases, binding) in families {
        let valid = try XCTUnwrap(cases.first { $0["id"] as? String == "valid" })
        let raw = try XCTUnwrap(valid["review"] as? [String: Any])
        // Vary only network labels in the adapter projection, never the source fixture.
        for network in ["mainnet", "testnet", "unknown"] {
          var review = raw
          review["network"] = network
          var content = try XCTUnwrap(raw["content"] as? [String: Any])
          if var members = content["members"] as? [[String: Any]] {
            for index in members.indices {
              var member = try XCTUnwrap(members[index]["review"] as? [String: Any])
              member["network"] = network
              members[index]["review"] = member
            }
            content["members"] = members
          } else {
            content["network"] = network
          }
          review["content"] = content
          let bytes = try JSONSerialization.data(withJSONObject: review)
          let parsed = bytes.withUnsafeBytes {
            IOSSigningRoundReview(bytes: $0.bindMemory(to: UInt8.self), binding: binding)
          }
          let context = "\(name) on \(network), selected \(selected.label)"
          guard network == selected.label else {
            XCTAssertNil(parsed, context)
            continue
          }
          let accepted = try XCTUnwrap(parsed, context)
          let unit = selected == .mainnet ? "ZEC" : "TAZ"
          let expected = amounts[name].map { ["kind": "amount", "display": "\($0) \(unit)"] } ?? ["kind": "vote"]
          XCTAssertEqual(accepted.pinSigningDetail as? [String: String], expected, context)
          try onMain { try assertPreparedReviewCommits(accepted, byteCount: bytes.count) }
        }
      }
    }
  }

  private func assertPreparedReviewCommits(_ review: IOSSigningRoundReview, byteCount: Int) throws {
    func token(_ seed: UInt8) -> VaultNativeToken {
      var token = VaultNativeToken()
      _ = withUnsafeMutableBytes(of: &token) { $0.initializeMemory(as: UInt8.self, repeating: seed) }
      return token
    }
    var prepared = VaultRoundPreparedResult()
    prepared.outcome = 1
    prepared.candidate = token(3)
    prepared.request_retire = token(4)
    prepared.terminal_cancel = token(5)
    prepared.review_bytes = UInt32(byteCount)
    withUnsafeMutableBytes(of: &prepared.review_binding) { $0.copyBytes(from: review.binding) }
    let handoff = IOSSigningRoundCoordinator.PreparedHandoff(
      prepare: { _, done in done(prepared) },
      review: { _, _, _, done in done(.success(review)) },
      commit: { candidate, binding, _, _, done in
        XCTAssertEqual(binding, review.binding)
        var receipt = VaultRoundCommitResult()
        receipt.state = 2
        receipt.review = candidate
        receipt.request_retire = prepared.request_retire
        receipt.terminal_cancel = prepared.terminal_cancel
        done(receipt)
      },
      state: { _, _, _ in XCTFail("Unexpected receipt query") },
      abort: { _, _, done in XCTFail("Unexpected review rollback"); done(VaultRoundAbortResult()) },
      retire: { _, _, _, done in done(0) })
    let rounds = IOSSigningRoundCoordinator(
      workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
      foreground: { true }, acknowledge: { _, _ in XCTFail() }, review: { _, _, _, _ in XCTFail() },
      finish: { _, _, _, _, _, _, _ in XCTFail() }, redisplay: { _, _, _, _, _ in XCTFail() },
      frame: { _, _, _, _, _, _, _ in XCTFail() }, cancelIntake: { _ in 0 },
      concealRequest: { _ in 0 }, terminalCancel: { _ in 0 }, clearCamera: { _ in },
      event: { _ in }, preparedHandoff: handoff)
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    let id = String(repeating: "ab", count: 32)
    var scan = VaultRoundScanResult()
    scan.scan = token(1)
    let handle = try rounds.adopt(id: id, begin: scan, storageOwner: owner).get().handle
    scan.frame_state = 3
    scan.unique_fragments = 1
    scan.expected_fragments = 1
    _ = rounds.acceptFrame(scan, handle: handle)
    var hidden = VaultRoundHiddenResult()
    hidden.hidden = token(2)
    XCTAssertTrue(rounds.cameraStopped(handle: handle, result: hidden, completeCamera: { true }))
    var reply: [String: Any]?
    rounds.acknowledgeHidden(id: id, handle: handle) { reply = try? $0.get() }
    XCTAssertEqual(reply?["phase"] as? String, "reviewing")
    XCTAssertEqual(reply?["binding"] as? String, review.bindingHex)
    rounds.terminate(id: id) { _ in }
    XCTAssertFalse(rounds.hasOwner)
  }

  func testIndependentNativePaymentsOnSelectedTestnet() throws {
    typealias Failure = NativePaymentFixtures.Failure
    paymentResetAllowed = { false }
    #if !targetEnvironment(simulator) || !DEBUG || VAULT_APP_E2E
    throw Failure.network
    #else
    guard testRun?.failureCount == 0, IOSVaultNetwork.selected == .mainnet else { throw Failure.network }

    func accepted(_ completed: Bool, selected: IOSVaultNetwork, target: IOSVaultNetwork,
                  ready: Bool) -> Bool {
      completed && selected == target && ready
    }

    func dispatchWithSession<Session>(_ session: Session?, _ dispatch: (Session) -> Void) -> Bool {
      guard let session else { return false }
      dispatch(session)
      return true
    }

    // Exercise the decision without changing the native selection.
    var dispatched = false
    let unavailable: IOSWalletSelectionSession? = nil
    guard !dispatchWithSession(unavailable, { _ in dispatched = true }), !dispatched else {
      throw Failure.control
    }
    for wait in [XCTWaiter.Result.timedOut, .interrupted] {
      let attempt = PaymentTransition()
      guard attempt.record(.success(())), !attempt.finish(wait), !attempt.settled,
            !attempt.current else { throw Failure.control }
    }
    let timedOut = PaymentTransition()
    let failed = PaymentTransition()
    let repeated = PaymentTransition()
    guard !timedOut.finish(.timedOut), !timedOut.record(.success(())), !timedOut.settled,
          failed.record(.failure(.cancelled)), !failed.finish(.completed),
          repeated.record(.success(())), !repeated.record(.success(())), !repeated.finish(.completed),
          !accepted(false, selected: .testnet, target: .testnet, ready: true),
          !accepted(true, selected: .mainnet, target: .testnet, ready: true),
          !accepted(true, selected: .testnet, target: .testnet, ready: false)
    else { throw Failure.control }

    let sessions = FaultVaultSessions()
    let (coordinator, _, store, directory) = try actualMultiWalletCoordinatorWithStore(sessions: sessions)
    onMain { coordinator.didBecomeActive() }

    func idle() -> Bool {
      onMainValue {
        !coordinator.isBusy && !coordinator.hasCleanupFault &&
          NativeBridgeTestMessenger.backgroundWorkersDrained
      }
    }

    func ready(_ network: IOSVaultNetwork) -> Bool {
      idle() && sessions.viewingStatus() == 0 && IOSVaultNetwork.selected == network
    }

    let entry = PaymentTransition()
    let restoration = PaymentTransition()
    func transition(_ attempt: PaymentTransition, from source: IOSVaultNetwork,
                    to target: IOSVaultNetwork, prior: PaymentTransition? = nil) throws {
      guard prior?.settled != false, ready(source) else { throw Failure.network }
      let done = XCTestExpectation(description: "selected network transition")
      let started = dispatchWithSession(try? store.selectionSession()) { session in
        onMain {
          coordinator.switchNetwork(target, expectedSelectionSession: session,
            current: { attempt.current && prior?.settled != false }) { result in
              guard attempt.record(result) else {
                XCTFail("Unexpected network transition completion")
                return
              }
              done.fulfill()
            }
        }
      }
      guard started else { throw Failure.network }
      let wait = XCTWaiter.wait(for: [done], timeout: 8)
      let completed = attempt.finish(wait)
      guard completed, prior?.settled != false, attempt.settled,
            accepted(completed, selected: IOSVaultNetwork.selected, target: target,
                     ready: idle() && sessions.viewingStatus() == 0)
      else { throw Failure.network }
    }

    var entered = false
    defer {
      if entered {
        do {
          try transition(restoration, from: .testnet, to: .mainnet, prior: entry)
          guard entry.settled, restoration.settled, ready(.mainnet),
                IOSWalletNative.lock() == IOSWalletOutcome.ok.rawValue,
                entry.settled, restoration.settled, idle(), IOSVaultNetwork.selected == .mainnet
          else { throw Failure.network }
          try FileManager.default.removeItem(at: directory)
          paymentResetAllowed = {
            entry.settled && restoration.settled && IOSVaultNetwork.selected == .mainnet
          }
        } catch {
          XCTFail("Mainnet restoration or isolated wallet cleanup failed")
        }
      }
    }
    guard testRun?.failureCount == 0 else { throw Failure.network }
    try transition(entry, from: .mainnet, to: .testnet)
    entered = true
    // The reader records a path and stage before this scope restores Mainnet.
    try NativePaymentFixtures.checkPayments(on: .testnet) {
      entry.settled && ready(.testnet)
    }
    #endif
  }

  func testActualQuantumSafeAddressShowsPreparedKeyZeroOnBothNetworks() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, store, directory) = try actualMultiWalletCoordinatorWithStore(sessions: sessions)
    func switchNetwork(_ target: IOSVaultNetwork) { switchSelectedNetwork(coordinator, store, to: target) }
    defer {
      if IOSVaultNetwork.selected != .mainnet { switchNetwork(.mainnet) }
      XCTAssertEqual(IOSVaultNetwork.selected, .mainnet)
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    XCTAssertEqual(IOSVaultNetwork.selected, .mainnet)
    let mainBytes = try XCTUnwrap(revealQuantumSafe(coordinator))
    let main = try XCTUnwrap(JSONSerialization.jsonObject(with: mainBytes) as? [String: Any])
    XCTAssertEqual(main["network"] as? String, "mainnet")
    XCTAssertEqual(main["kind"] as? String, "pqReceiveAddress")
    XCTAssertTrue(try XCTUnwrap(main["address"] as? String).hasPrefix("tu1"))
    XCTAssertEqual(sessions.viewingInvalidations, 0)
    XCTAssertEqual(sessions.viewingStatus(), 0)

    switchNetwork(.testnet)
    XCTAssertEqual(IOSVaultNetwork.selected, .testnet)
    let bytes = try XCTUnwrap(revealQuantumSafe(coordinator))
    let display = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    XCTAssertEqual(Set(display.keys), ["ok", "kind", "network", "address", "frame"])
    XCTAssertEqual(display["ok"] as? Bool, true)
    XCTAssertEqual(display["kind"] as? String, "pqReceiveAddress")
    XCTAssertEqual(display["network"] as? String, "testnet")
    // Key 0 of the public test seed, as the core Bonsai tests pin it.
    XCTAssertEqual(display["address"] as? String,
      try publicQuantumSafeAddress())
    let frame = try XCTUnwrap(display["frame"] as? [String: Any])
    let size = try XCTUnwrap(frame["size"] as? Int)
    XCTAssertEqual((frame["modules"] as? String)?.count, size * size)
    XCTAssertEqual(revealQuantumSafe(coordinator), bytes, "Every reveal displays the same prepared address")
    XCTAssertEqual(sessions.pairingExports, 3)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testQuantumSafeRevealsHandOffOpaqueRustBuffersAndRejectMalformedResults() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    sessions.pairingExportBeginOverride = {
      var begun = VaultNativeLeaseResult(); begun.status = 0
      withUnsafeMutableBytes(of: &begun.lease) { $0[0] = 0x42 }
      return begun
    }
    for account in [false, true] {
      func stub(_ result: @escaping () -> VaultNativeFinishResult) {
        if account { sessions.pqAccountQrOverride = result }
        else { sessions.pairingExportOverride = result }
      }
      stub { VaultNativeFinishResult(status: 0, response: VaultMobileBuffer(data: nil, len: 0)) }
      XCTAssertNil(revealQuantumSafe(coordinator, account: account, expected: .native))
      // A refusal must have no payload. Use a real Rust allocation for the release path.
      stub { VaultNativeFinishResult(status: 32, response: vault_custody_dictionary().response) }
      XCTAssertNil(revealQuantumSafe(coordinator, account: account, expected: .native))
      // The public dictionary stands in for opaque bytes owned and freed by Rust.
      stub { vault_custody_dictionary() }
      XCTAssertNotNil(revealQuantumSafe(coordinator, account: account))
    }
    XCTAssertEqual(sessions.pairingExports, 3)
    XCTAssertEqual(sessions.pqAccountQrCalls, 3)
    XCTAssertEqual(sessions.viewingInvalidations, 0)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testQuantumSafeAccountAsksPurposeSixBoundToEachRevealIdAndReadsOnlyAfterIt() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, store, directory) = try actualMultiWalletCoordinatorWithStore(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    let worker = DispatchQueue(label: "vault-tests-quantum-safe-account-reauthorization")
    var requests: [IOSSelectedReauthorizationRequest] = []
    var readsBeforeGrant: [Int] = []
    var verifications = 0
    onMain {
      coordinator.installSelectedVerification { _, completion in
        verifications += 1
        completion(.failure(.cancelled))
      }
      coordinator.installSelectedReauthorization { request, completion in
        requests.append(request)
        readsBeforeGrant.append(sessions.pqAccountQrCalls)
        worker.async {
          let outcome: Result<Data, IOSVaultFailure>
          do {
            let pin = IOSWalletPIN()
            defer { pin.erase() }
            [UInt8(1), 2, 3, 4, 5, 6].forEach { _ = pin.append($0) }
            let result = try store.reauthorizeSelected(
              pin: pin, intent: request.intent, selectedSession: try store.selectionSession(),
              policy: .credential, deadline: try XCTUnwrap(request.deadline), current: { true })
            outcome = result.outcome == .ok
              ? .success(result.continuation)
              : .failure(IOSMultiWalletStore.failure(for: result.outcome))
          } catch {
            outcome = .failure((error as? IOSVaultFailure) ?? .storage)
          }
          DispatchQueue.main.async { completion(outcome) }
        }
      }
      coordinator.didBecomeActive()
    }
    // The display itself is covered on Testnet below; any Rust reply proves the read ran.
    sessions.pqAccountQrOverride = {
      VaultNativeFinishResult(status: 33, response: VaultMobileBuffer(data: nil, len: 0))
    }
    XCTAssertNil(revealQuantumSafe(coordinator, account: true, expected: .rustStatus(33)))
    let second = String(repeating: "cd", count: 32)
    XCTAssertNil(revealQuantumSafe(
      coordinator, id: second, account: true, expected: .rustStatus(33)))

    XCTAssertEqual(requests.count, 2, "Every reveal asks for the credential again")
    XCTAssertEqual(readsBeforeGrant, [0, 1], "The seed is read only after each credential")
    XCTAssertEqual(requests.map(\.purpose), [.pqAccountQr, .pqAccountQr])
    XCTAssertEqual(IOSSelectedReauthorizationPurpose.pqAccountQr.rawValue, 6)
    XCTAssertEqual(requests[0].intent, Data([6]) + Data(repeating: 0xab, count: 32))
    XCTAssertEqual(requests[1].intent, Data([6]) + Data(repeating: 0xcd, count: 32))
    for request in requests {
      XCTAssertNil(request.displayDetail)
      XCTAssertTrue(try XCTUnwrap(request.deadline).isFinite)
    }
    XCTAssertEqual(sessions.pqAccountQrCalls, 2)
    XCTAssertEqual(sessions.pqAccountQrValidRecords, 2)
    XCTAssertEqual(verifications, 0, "It is a protected read, not the account verification")
    XCTAssertTrue(sessions.pairingExportBegins.isEmpty, "No account export lease is involved")
    XCTAssertEqual(sessions.pairingRenders, 0)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testQuantumSafeAccountCredentialCancelReadsNoSeed() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain {
      coordinator.installSelectedReauthorization { _, completion in completion(.failure(.cancelled)) }
      coordinator.didBecomeActive()
    }
    XCTAssertNil(revealQuantumSafe(coordinator, account: true, expected: .cancelled))
    awaitCleanup(coordinator)
    XCTAssertEqual(sessions.pqAccountQrCalls, 0)
    XCTAssertEqual(sessions.viewingInvalidations, 0)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testQuantumSafeAccountRefusalsKeepTheirCodesAndOnlyCustodySignalsEndViewing() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let cases: [(UInt32, IOSVaultFailure, String)] = [
      (32, .native, "vault_native"),
      (3, .rustStatus(3), "vault_native_status"),
      (15, .unavailable, "vault_unavailable"),
      (14, .unavailable, "vault_unavailable"),
      (7, .unavailable, "vault_unavailable"),
      (1, .rustStatus(1), "vault_native_status"),
      (4, .busy, "vault_busy"),
      (8, .rustStatus(8), "vault_native_status"),
      (10, .native, "vault_native"),
    ]
    for (status, failure, code) in cases {
      sessions.pqAccountQrOverride = {
        VaultNativeFinishResult(status: status, response: VaultMobileBuffer(data: nil, len: 0))
      }
      XCTAssertNil(revealQuantumSafe(coordinator, account: true, expected: failure), "status \(status)")
      XCTAssertEqual(failure.channelCode, code)
    }
    XCTAssertEqual(sessions.pqAccountQrCalls, cases.count)
    XCTAssertEqual(sessions.pqAccountQrValidRecords, cases.count)
    XCTAssertEqual(sessions.viewingInvalidations, 0,
      "A Quantum-Safe keys refusal is not a custody fault and must not end viewing")
    XCTAssertEqual(sessions.viewingStatus(), 0)
    // Like any fresh read, a record bound to another network ends viewing. Rust
    // reports Mainnet selected as unavailable instead.
    sessions.pqAccountQrOverride = {
      VaultNativeFinishResult(status: 11, response: VaultMobileBuffer(data: nil, len: 0))
    }
    XCTAssertNil(revealQuantumSafe(coordinator, account: true, expected: .networkMismatch))
    XCTAssertEqual(IOSVaultFailure.networkMismatch.channelCode, "vault_network_mismatch")
    XCTAssertEqual(sessions.viewingInvalidations, 1)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testActualQuantumSafeAccountShowsKeysOnBothNetworks() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, store, directory) = try actualMultiWalletCoordinatorWithStore(sessions: sessions)
    func switchNetwork(_ target: IOSVaultNetwork) { switchSelectedNetwork(coordinator, store, to: target) }
    defer {
      if IOSVaultNetwork.selected != .mainnet { switchNetwork(.mainnet) }
      XCTAssertEqual(IOSVaultNetwork.selected, .mainnet)
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    XCTAssertEqual(IOSVaultNetwork.selected, .mainnet)
    let mainBytes = try XCTUnwrap(revealQuantumSafe(coordinator, account: true))
    let main = try XCTUnwrap(JSONSerialization.jsonObject(with: mainBytes) as? [String: Any])
    XCTAssertEqual(main["network"] as? String, "mainnet")
    XCTAssertEqual(main["quantumStorage"] as? Bool, true)
    XCTAssertEqual(sessions.viewingInvalidations, 0)
    XCTAssertEqual(sessions.viewingStatus(), 0)

    switchNetwork(.testnet)
    XCTAssertEqual(IOSVaultNetwork.selected, .testnet)
    let shieldedBytes = try XCTUnwrap(export(coordinator))
    let shielded = try XCTUnwrap(JSONSerialization.jsonObject(with: shieldedBytes) as? [String: Any])
    let bytes = try XCTUnwrap(revealQuantumSafe(coordinator, account: true))
    let display = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    XCTAssertEqual(Set(display.keys), Set(shielded.keys).union(["quantumStorage"]))
    XCTAssertEqual(Set(shielded.keys), [
      "ok", "kind", "protocolVersion", "network", "accountIndex", "frames", "coarserFrames",
    ])
    XCTAssertEqual(display["ok"] as? Bool, true)
    XCTAssertEqual(display["kind"] as? String, "account")
    XCTAssertEqual(display["quantumStorage"] as? Bool, true)
    XCTAssertEqual(display["protocolVersion"] as? Int, 1)
    XCTAssertEqual(display["network"] as? String, "testnet")
    XCTAssertEqual(display["accountIndex"] as? Int, 0)
    let frames = try XCTUnwrap(display["frames"] as? [[String: Any]])
    XCTAssertEqual(frames.count, 2)
    for (index, frame) in frames.enumerated() { try TestPairingQr.validateFrame(frame, index: index) }
    let coarse = try XCTUnwrap(display["coarserFrames"] as? [[[String: Any]]])
    XCTAssertEqual(coarse.map(\.count), [4, 8])
    for cycle in coarse {
      for (index, frame) in cycle.enumerated() { try TestPairingQr.validateFrame(frame, index: index) }
    }
    // Two keys make each frame of the same two-frame cycle larger.
    let shieldedFrames = try XCTUnwrap(shielded["frames"] as? [[String: Any]])
    XCTAssertGreaterThan(try XCTUnwrap(frames[0]["size"] as? Int),
      try XCTUnwrap(shieldedFrames[0]["size"] as? Int))
    XCTAssertEqual(revealQuantumSafe(coordinator, account: true), bytes,
      "Every reveal derives the same keys again")
    XCTAssertEqual(sessions.pqAccountQrCalls, 3)
    XCTAssertEqual(sessions.pqAccountQrValidRecords, 3)
    XCTAssertEqual(sessions.pairingExports, 1, "Only the shielded account QR used the export lease")
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  /// "Shielded only" is the account QR as it was: the viewing export, no
  /// protected read, alongside the separate Quantum-Safe keys choice.
  func testShieldedAccountQrIsUnchangedAndReadsNoSeedAlongsideQuantumStorage() throws {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let (coordinator, _, store, directory) = try actualMultiWalletCoordinatorWithStore(
      sessions: sessions, testLegacyKeychain: keychain)
    defer {
      if IOSVaultNetwork.selected != .mainnet { switchSelectedNetwork(coordinator, store, to: .mainnet) }
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    switchSelectedNetwork(coordinator, store, to: .testnet)
    XCTAssertEqual(IOSVaultNetwork.selected, .testnet)
    var protectedReads = 0
    onMain {
      coordinator.installSelectedReauthorization { _, completion in
        protectedReads += 1
        completion(.failure(.cancelled))
      }
    }
    let readsBefore = keychain.readPolicies.count
    let off = try XCTUnwrap(export(coordinator))
    let on = try XCTUnwrap(export(coordinator))
    XCTAssertEqual(on, off, "The shielded account QR display is byte-identical")
    XCTAssertEqual(sessions.renderedPairings.count, 2)
    XCTAssertEqual(sessions.renderedPairings[0], sessions.renderedPairings[1])
    let plainAccount = try TestAccountExport(sessions.renderedPairings[1])
    XCTAssertEqual(sessions.renderedPairings[1].first, 0xa6, "Six keys: 2–6 and 21; no 22/23")
    XCTAssertEqual(plainAccount.displayName, try store.selectedPresentation().name)
    XCTAssertEqual(plainAccount.fieldCount, 6)
    let display = try XCTUnwrap(JSONSerialization.jsonObject(with: on) as? [String: Any])
    XCTAssertNil(display["quantumStorage"])
    XCTAssertEqual(protectedReads, 0, "No protected read is requested")
    XCTAssertEqual(keychain.readPolicies.count, readsBefore)
    XCTAssertEqual(sessions.pqAccountQrCalls, 0)
    XCTAssertEqual(sessions.pairingExportBegins.map(\.0),
      [IOSAccountExportKind.account.rawValue, IOSAccountExportKind.account.rawValue])
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testViewingAccountRevealExportsSingleAccountMapWithoutProtectedRead() throws {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let (coordinator, _, store, directory) = try actualMultiWalletCoordinatorWithStore(
      sessions: sessions, testLegacyKeychain: keychain)
    defer { try? FileManager.default.removeItem(at: directory) }
    onMain { coordinator.didBecomeActive() }

    let readsBefore = keychain.readPolicies.count
    let displayBytes = try XCTUnwrap(export(coordinator))
    XCTAssertEqual(sessions.pairingExportBegins.count, 1)
    XCTAssertEqual(sessions.pairingExportBegins[0].0, IOSAccountExportKind.account.rawValue)
    XCTAssertEqual(sessions.pairingExportBegins[0].1, Data(repeating: 0xab, count: 32))
    XCTAssertEqual(sessions.pairingExports, 1)
    XCTAssertEqual(sessions.pairingRenders, 1)
    XCTAssertEqual(keychain.readPolicies.count, readsBefore)
    let pairingBytes = try XCTUnwrap(sessions.renderedPairings.first)

    let account = try TestAccountExport(pairingBytes)
    XCTAssertEqual(account.network, Int(IOSVaultNetwork.selected.rawValue))
    XCTAssertEqual(account.seedFingerprint.count, 32)
    XCTAssertEqual(account.accountCommitment.count, 32)

    XCTAssertEqual(pairingBytes.first, 0xa6)
    XCTAssertEqual(account.fieldCount, 6)
    XCTAssertEqual(account.displayName, try store.selectedPresentation().name)
    // Preserve a separate five-key receiver fixture. Every mutation declares
    // its actual entry count and keeps canonical key order except the duplicate.
    XCTAssertNoThrow(try TestAccountExport(account.identityBytes))
    let nameField = pairingBytes.dropFirst(account.identityBytes.count)
    var removedVersion = Data([0xa7, 1, 1])
    removedVersion.append(pairingBytes.dropFirst())
    XCTAssertThrowsError(try TestAccountExport(removedVersion))
    var removedSoftware = Data([0xa7])
    removedSoftware.append(account.identityBytes.dropFirst())
    removedSoftware.append(contentsOf: [20, 0x83, 1, 0, 0])
    removedSoftware.append(nameField)
    XCTAssertThrowsError(try TestAccountExport(removedSoftware))
    var duplicateName = Data([0xa7])
    duplicateName.append(pairingBytes.dropFirst())
    duplicateName.append(nameField)
    XCTAssertThrowsError(try TestAccountExport(duplicateName))
    for field in [UInt8(22), UInt8(23)] {
      var forbiddenCapability = Data([0xa7])
      forbiddenCapability.append(pairingBytes.dropFirst())
      forbiddenCapability.append(contentsOf: [field, 0])
      XCTAssertThrowsError(try TestAccountExport(forbiddenCapability))
    }

    let display = try XCTUnwrap(
      JSONSerialization.jsonObject(with: displayBytes) as? [String: Any]
    )
    XCTAssertEqual(Set(display.keys), [
      "ok", "kind", "protocolVersion", "network", "accountIndex", "frames",
      "coarserFrames",
    ])
    XCTAssertEqual(display["ok"] as? Bool, true)
    XCTAssertEqual(display["kind"] as? String, "account")
    XCTAssertEqual(display["protocolVersion"] as? Int, 1)
    XCTAssertEqual(display["network"] as? String, IOSVaultNetwork.selected.label)
    XCTAssertEqual(display["accountIndex"] as? Int, 0)
    XCTAssertNil(display["accountCommitment"])
    XCTAssertNil(display["seedFingerprint"])
    let frames = try XCTUnwrap(display["frames"] as? [[String: Any]])
    XCTAssertEqual(frames.count, 2)
    let coarse = try XCTUnwrap(display["coarserFrames"] as? [[[String: Any]]])
    XCTAssertEqual(coarse.map(\.count), [4, 8])
    for cycle in coarse {
      for (index, frame) in cycle.enumerated() {
        try TestPairingQr.validateFrame(frame, index: index)
      }
    }
    let evidence = try TestPairingQr.evidence(frames: frames, expected: pairingBytes)
    let attachment = XCTAttachment(data: evidence, uniformTypeIdentifier: "public.json")
    attachment.name = "native-pairing-qr-evidence.json"
    attachment.lifetime = .keepAlways
    add(attachment)
    // Account presentation is the typed viewing-context export above. The JSON
    // command path cannot obtain an account or start an unsigned request owner.
    for retired in [
      ["op": "displayaccount", "account": pairingBytes.hex],
      ["op": "scanbegin", "account": pairingBytes.hex],
      ["op": "open", "account": pairingBytes.hex, "request": fixture("request", "cbor").hex],
    ] {
      XCTAssertEqual(nativeJSON(retired)["ok"] as? Bool, false)
    }
    XCTAssertEqual(keychain.readPolicies.count, readsBefore)
    XCTAssertEqual(sessions.pairingExports, 1)
  }

  func testAccountPairingUsesViewingIdentityWithoutReadingDeniedKeychain() throws {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(
      sessions: sessions, testLegacyKeychain: keychain)
    defer { try? FileManager.default.removeItem(at: directory) }
    onMain { coordinator.didBecomeActive() }
    let readsBefore = keychain.readPolicies.count
    keychain.copyFailure = errSecAuthFailed
    XCTAssertNotNil(export(coordinator))
    XCTAssertEqual(sessions.pairingExportBegins.count, 1)
    XCTAssertEqual(sessions.pairingExports, 1)
    XCTAssertEqual(sessions.pairingRenders, 1)
    XCTAssertEqual(keychain.readPolicies.count, readsBefore)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testAccountPairingBeginFailureNeverStartsProtectedRead() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions
    )
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let readsBefore = keychain.readPolicies.count
    sessions.pairingExportBeginOverride = {
      VaultNativeLeaseResult(status: 4, lease: VaultNativeToken())
    }
    XCTAssertNil(export(coordinator, expected: .busy))
    XCTAssertEqual(sessions.pairingExportBegins.count, 1)
    XCTAssertEqual(sessions.pairingExports, 0)
    XCTAssertEqual(sessions.pairingExportCancels, 0)
    XCTAssertEqual(keychain.readPolicies.count, readsBefore)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testAccountPairingStatusThreeIsABindingMismatchThatKeepsViewing() throws {
    // Export finish and render read no protected record, so Rust's 3 there never means a
    // record that fails to derive the authorized identity: it is no custody fault.
    for render in [false, true] {
      let keychain = SyntheticVaultKeychain()
      let sessions = FaultVaultSessions()
      let (coordinator, _, directory) = try actualMultiWalletCoordinator(
        sessions: sessions, testLegacyKeychain: keychain)
      defer { try? FileManager.default.removeItem(at: directory) }
      onMain { coordinator.didBecomeActive() }
      if render {
        sessions.pairingRenderOverride = {
          VaultNativeDisplayResult(
            status: 3, display: VaultMobileBuffer(data: nil, len: 0))
        }
      } else {
        sessions.pairingExportOverride = {
          VaultNativeFinishResult(status: 3, response: VaultMobileBuffer(data: nil, len: 0))
        }
      }
      XCTAssertNil(export(coordinator, expected: .bindingMismatch), "render \(render)")
      XCTAssertEqual(sessions.viewingStatus(), 0, "render \(render): viewing stays installed")
      XCTAssertFalse(coordinator.hasCleanupFault, "render \(render)")
    }
  }

  func testProtectedAccountPairingWorkKeepsItsOriginalDeadline() throws {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions(), clock = VaultTestClock()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(
      sessions: sessions, now: clock.now, testLegacyKeychain: keychain)
    defer { try? FileManager.default.removeItem(at: directory) }
    onMain { coordinator.didBecomeActive() }
    let reading = expectation(description: "viewing-only account finish entered")
    let terminal = expectation(description: "expired account owner retired")
    let release = DispatchSemaphore(value: 0)
    sessions.beforePairingFinish = {
      reading.fulfill()
      _ = release.wait(timeout: .now() + 8)
    }
    onMain {
      coordinator.exportAccount(id: Self.accountRevealId) { result in
        XCTAssertEqual(result.failure, .expired)
        terminal.fulfill()
      }
    }
    wait(for: [reading], timeout: 8)
    clock.set(221)
    release.signal()
    wait(for: [terminal], timeout: 8)
    XCTAssertEqual(sessions.pairingExportBegins.count, 1)
    XCTAssertEqual(sessions.pairingExports, 1)
    XCTAssertEqual(sessions.pairingExportCancels, 0)
    XCTAssertEqual(sessions.pairingRenders, 0)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testCancelledInFlightAccountExportSuppressesPublicationAndWaitsForCleanup() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, selectedStore, directory) = try actualMultiWalletCoordinatorWithStore(
      sessions: sessions)
    defer { try? FileManager.default.removeItem(at: directory) }
    onMain { coordinator.didBecomeActive() }
    let finishing = expectation(description: "selected export entered native finish")
    let terminal = expectation(description: "cancelled selected export retired")
    let release = DispatchSemaphore(value: 0)
    sessions.beforePairingFinish = {
      finishing.fulfill()
      _ = release.wait(timeout: .now() + 8)
    }
    var callbacks = 0
    onMain {
      coordinator.exportAccount(
        id: Self.accountRevealId
      ) { result in
        XCTAssertEqual(result.failure, .cancelled)
        callbacks += 1
        terminal.fulfill()
      }
    }
    wait(for: [finishing], timeout: 8)
    onMain { coordinator.didEnterBackground() }
    release.signal()
    wait(for: [terminal], timeout: 8)
    awaitCleanup(coordinator)
    XCTAssertEqual(callbacks, 1)
    XCTAssertEqual(sessions.pairingExportBegins.count, 1)
    XCTAssertEqual(sessions.pairingExports, 1)
    XCTAssertEqual(sessions.pairingExportCancels, 0)
    XCTAssertEqual(sessions.pairingRenders, 0)
    XCTAssertFalse(coordinator.hasCleanupFault)

    sessions.beforePairingFinish = nil
    // NativeBridge locks selection separately from coordinator background cleanup.
    try selectedStore.lockUntilSettled()
    try unlockFixedSelectedWallet(selectedStore)
    onMain { coordinator.didBecomeActive() }
    XCTAssertNotNil(export(coordinator))
    XCTAssertEqual(sessions.pairingExportBegins.count, 2)
    XCTAssertEqual(sessions.pairingExports, 2)
    XCTAssertEqual(sessions.pairingRenders, 1)
    XCTAssertEqual(callbacks, 1)
  }

  func testCancelledLatePairingRenderCannotPublishOrRetireAReplacement() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, selectedStore, directory) = try actualMultiWalletCoordinatorWithStore(
      sessions: sessions)
    defer { try? FileManager.default.removeItem(at: directory) }
    onMain { coordinator.didBecomeActive() }
    let rendering = expectation(description: "pairing renderer entered")
    let terminal = expectation(description: "cancelled pairing owner retired")
    let release = DispatchSemaphore(value: 0)
    sessions.beforePairingRender = {
      rendering.fulfill()
      _ = release.wait(timeout: .now() + 8)
    }
    var callbacks = 0
    onMain { coordinator.exportAccount(id: Self.accountRevealId) { result in
      XCTAssertEqual(result.failure, .cancelled)
      callbacks += 1
      terminal.fulfill()
    } }
    wait(for: [rendering], timeout: 8)
    onMain { coordinator.didEnterBackground() }
    release.signal()
    wait(for: [terminal], timeout: 8)
    awaitCleanup(coordinator)
    XCTAssertEqual(callbacks, 1)
    XCTAssertEqual(sessions.pairingExports, 1)
    XCTAssertEqual(sessions.pairingRenders, 1)
    XCTAssertFalse(coordinator.hasCleanupFault)

    sessions.beforePairingRender = nil
    // NativeBridge locks selection separately from coordinator background cleanup.
    try selectedStore.lockUntilSettled()
    try unlockFixedSelectedWallet(selectedStore)
    onMain { coordinator.didBecomeActive() }
    XCTAssertNotNil(export(coordinator))
    XCTAssertEqual(sessions.pairingExports, 2)
    XCTAssertEqual(sessions.pairingRenders, 2)
    XCTAssertEqual(callbacks, 1)
  }

  func testCancelledAccountAcknowledgementJoinsCleanupAndPreservesFailure() {
    let owner = IOSAccountCleanup()
    owner.reserve("first")
    var observed: IOSVaultFailure?
    var callbacks = 0
    XCTAssertFalse(owner.join("stale") { _ in XCTFail("Different id joined cleanup") })
    XCTAssertTrue(owner.join("first") { result in
      callbacks += 1
      if case .failure(let failure) = result { observed = failure }
    })
    XCTAssertEqual(callbacks, 0)
    XCTAssertTrue(owner.isBusy)
    owner.finish("first", .failure(.storage))
    XCTAssertEqual(callbacks, 1)
    XCTAssertEqual(observed, .storage)
    XCTAssertFalse(owner.isBusy)
    owner.reserve("replacement")
    owner.finish("first", .success(()))
    XCTAssertTrue(owner.isBusy)
    XCTAssertFalse(owner.join("first") { _ in XCTFail("Stale id consumed replacement") })
  }

  func testCompletedCleanupWaitsForExactHiddenFrameAcknowledgement() {
    let owner = IOSAccountCleanup()
    owner.reserve("first")
    owner.finish("first", .failure(.storage))
    XCTAssertTrue(owner.isBusy)
    XCTAssertFalse(owner.join("wrong") { _ in XCTFail("Different id acknowledged display") })
    var observed: IOSVaultFailure?
    XCTAssertTrue(owner.join("first") { if case .failure(let failure) = $0 { observed = failure } })
    XCTAssertEqual(observed, .storage)
    XCTAssertFalse(owner.isBusy)
  }

  func testTransientInactivePreservesOnlyExplicitlyAdmittedSecretWork() {
    let lifetime = IOSVaultLifetime()
    lifetime.didBecomeActive()
    let first = lifetime.reserve()!
    lifetime.willResignActive(preserveAdmittedOperation: true)
    XCTAssertTrue(lifetime.isCurrent(first))
    XCTAssertFalse(lifetime.finishIfActive(first))
    lifetime.didBecomeActive()
    XCTAssertTrue(lifetime.finishIfActive(first))
    let second = lifetime.reserve()!
    lifetime.didEnterBackground()
    XCTAssertFalse(lifetime.isCurrent(second))
    lifetime.didBecomeActive()
    let replacement = lifetime.reserve()!
    lifetime.cancel(second)
    XCTAssertTrue(lifetime.isCurrent(replacement))
    XCTAssertTrue(lifetime.finishIfActive(replacement))
  }

  func testTransientInactiveDefaultsToInvalidatingPendingWork() {
    let lifetime = IOSVaultLifetime()
    lifetime.didBecomeActive()
    let old = lifetime.reserve()!
    lifetime.willResignActive()
    var commits = 0
    XCTAssertNil(lifetime.commitIfActive(old) { commits += 1 })
    lifetime.didBecomeActive()
    XCTAssertNil(lifetime.commitIfActive(old) { commits += 1; return commits })
    XCTAssertFalse(lifetime.finishIfActive(old))
    let replacement = lifetime.reserve()!
    XCTAssertEqual(lifetime.commitIfActive(replacement) { commits += 1; return commits }, 1)
    XCTAssertTrue(lifetime.finishIfActive(replacement))
  }

  func testActualDuplicateCredentialPreservesSelectedVaultAndAccountQR() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, rootKeychain, store, directory) = try actualMultiWalletCoordinatorWithStore(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let identity = try store.selectedCredentialIdentity()
    let root = try XCTUnwrap(rootKeychain.syntheticRecord())
    let document = try XCTUnwrap(store.files.snapshot().document)
    let before = try XCTUnwrap(export(coordinator))
    let pin = IOSWalletPIN()
    defer { pin.erase() }
    [UInt8(1), 2, 3, 4, 5, 6].forEach { _ = pin.append($0) }
    // Occupied-store duplicate admission uses the real post-lock setup transfer.
    // It requires no new draft and must not replace the existing document.
    try store.beginAdditionTransfer(current: { true })
    try store.claimAdditionRecovery()
    let duplicate = try store.authorizeDraftPIN(pin, interactiveSetup: false, current: { true })
    XCTAssertEqual(duplicate.outcome, .duplicate)
    XCTAssertTrue(duplicate.continuation.isEmpty)
    XCTAssertTrue(rootKeychain.syntheticRecord() == root)
    XCTAssertTrue(try store.files.snapshot().document == document)
    try store.lockUntilSettled()
    try unlockFixedSelectedWallet(store)
    XCTAssertTrue(try store.selectedCredentialIdentity() == identity)
    XCTAssertTrue(rootKeychain.syntheticRecord() == root)
    XCTAssertTrue(try store.files.snapshot().document == document)
    let after = try XCTUnwrap(export(coordinator))
    XCTAssertTrue(after == before, "Duplicate credential refusal must preserve the complete account QR display")
    XCTAssertEqual(sessions.pairingExports, 2)
    XCTAssertEqual(sessions.pairingRenders, 2)
  }

  func testCreateAndDuplicateCreationPreserveFirstProtectedRecord() throws {
    let keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations())
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    XCTAssertEqual(keychain.additionMetadata.count, 1)
    let metadata = keychain.additionMetadata[0]
    XCTAssertEqual(metadata[kSecAttrSynchronizable as String] as? Bool, false)
    XCTAssertEqual(metadata[kSecUseDataProtectionKeychain as String] as? Bool, true)
    // Fresh custody uses only the identity bound to the build network.
    XCTAssertEqual(metadata[kSecAttrService as String] as? String, "com.keplr.vizor.vault.vault.v3")
    XCTAssertEqual(metadata[kSecAttrAccount as String] as? String,
                   "bip39-english-24-\(IOSVaultNetwork.selected.label)-0")
    XCTAssertNotNil(metadata[kSecAttrAccessControl as String])
    XCTAssertEqual(metadata[kSecAttrGeneric as String] as? Data, IOSVaultQueries.policyMarker)
    XCTAssertTrue(keychain.creationPolicies[0].noninteractive)
    XCTAssertEqual(keychain.creationPolicies[0].reuse, 0)
    let firstRecord = try XCTUnwrap(keychain.recordSnapshot)
    XCTAssertEqual(firstRecord.count, IOSVaultQueries.payloadBytes)
    create(coordinator, expected: .alreadyExists)
    XCTAssertTrue(keychain.recordSnapshot == firstRecord,
      "Duplicate creation must preserve the complete original protected record")
    XCTAssertEqual(keychain.additionMetadata.count, 1)
    XCTAssertTrue(keychain.contexts.isEmpty)
    XCTAssertTrue(keychain.readPolicies.isEmpty)
  }

  func testBackupQuizRetriesOnTheSamePositionAndCompletionIsOneUse() throws {
    let (token, _) = draft(verified: false)
    defer { _ = vault_custody_abort(token) }
    var state = try checkedCreatedQuiz(token, vault_custody_quiz_begin(token))
    for remaining: UInt8 in [2, 1] {
      let previous = state
      let incorrect = (try XCTUnwrap(previous.correct) + 1) % 5
      state = try checkedCreatedQuiz(token,
        vault_custody_quiz_choose(token, previous.generation, incorrect))
      XCTAssertEqual(state.outcome, 2)
      XCTAssertEqual(state.index, previous.index)
      XCTAssertEqual(state.attempts, remaining)
      XCTAssertGreaterThan(state.generation, previous.generation)
      let replay = vault_custody_quiz_choose(token, previous.generation, incorrect)
      XCTAssertEqual(replay.status, 3)
      XCTAssertEqual(replay.response.len, 0)
      vault_mobile_free(replay.response)
    }
    try finishCreatedQuiz(token, from: state)
    let first = vault_custody_complete_creation(token)
    defer { vault_mobile_free(first.response) }
    XCTAssertEqual(first.status, 0)
    XCTAssertEqual(first.response.len, IOSVaultQueries.payloadBytes)
    let duplicate = vault_custody_complete_creation(token)
    defer { vault_mobile_free(duplicate.response) }
    XCTAssertEqual(duplicate.status, 6)
    XCTAssertEqual(duplicate.response.len, 0)
  }

  func testBackupQuizExhaustionRequiresExactDraftReturnAndNewAcknowledgement() throws {
    let (token, _) = draft(verified: false)
    defer { _ = vault_custody_abort(token) }
    var state = try checkedCreatedQuiz(token, vault_custody_quiz_begin(token))
    for remaining: UInt8 in [2, 1, 0] {
      let incorrect = (try XCTUnwrap(state.correct) + 1) % 5
      state = try checkedCreatedQuiz(token,
        vault_custody_quiz_choose(token, state.generation, incorrect))
      XCTAssertEqual(state.outcome, remaining == 0 ? 3 : 2)
      XCTAssertEqual(state.index, 0)
      XCTAssertEqual(state.attempts, remaining)
    }
    let unverified = vault_custody_complete_creation(token)
    XCTAssertEqual(unverified.status, 3)
    XCTAssertEqual(unverified.response.len, 0)
    vault_mobile_free(unverified.response)
    let earlyRestart = vault_custody_quiz_begin(token)
    XCTAssertEqual(earlyRestart.status, 3)
    vault_mobile_free(earlyRestart.response)
    XCTAssertEqual(vault_custody_quiz_return(token), 0)
    let restarted = try checkedCreatedQuiz(token, vault_custody_quiz_begin(token))
    XCTAssertEqual(restarted.index, 0)
    XCTAssertEqual(restarted.attempts, 3)
    XCTAssertGreaterThan(restarted.generation, state.generation)
  }

  func testIncompleteQuizAndMalformedChoiceDoNotConsumePendingDraft() throws {
    let (token, _) = draft(verified: false)
    defer { XCTAssertEqual(vault_custody_abort(token), 0) }
    let rejected = vault_custody_complete_creation(token)
    XCTAssertEqual(rejected.status, 3)
    XCTAssertEqual(rejected.response.len, 0)
    vault_mobile_free(rejected.response)
    let state = try checkedCreatedQuiz(token, vault_custody_quiz_begin(token))
    let malformed = vault_custody_quiz_choose(token, state.generation, 5)
    XCTAssertEqual(malformed.status, 3)
    XCTAssertEqual(malformed.response.len, 0)
    vault_mobile_free(malformed.response)
    let advanced = try checkedCreatedQuiz(token,
      vault_custody_quiz_choose(token, state.generation, try XCTUnwrap(state.correct)))
    XCTAssertEqual(advanced.outcome, 1)
    XCTAssertEqual(advanced.index, 1)
    XCTAssertEqual(advanced.attempts, 3)
  }

  func testVerifiedQuizCannotTransferToAnotherDraft() {
    let (token, _) = draft()
    XCTAssertEqual(vault_custody_abort(token), 0)
    let replacement = vault_custody_create()
    XCTAssertEqual(replacement.status, 0)
    defer { XCTAssertEqual(vault_custody_abort(replacement.lease), 0) }
    for (id, code): (VaultNativeToken, UInt32) in [(token, 6), (replacement.lease, 3)] {
      let rejected = vault_custody_complete_creation(id)
      XCTAssertEqual(rejected.status, code)
      XCTAssertEqual(rejected.response.len, 0)
      vault_mobile_free(rejected.response)
    }
  }

  func testInventoryUsesOnlyNoninteractiveAttributesAndNeverReturnsSecretData() {
    let expectations = SyntheticVaultExpectations(present: true)
    let keychain = InventoryKeychain()
    let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .devicePasscode, nil)!
    let attributes: [String: Any] = [
      kSecAttrService as String: IOSVaultIdentity.bound.service,
      kSecAttrAccount as String: IOSVaultIdentity.bound.account,
      kSecAttrSynchronizable as String: false,
      kSecAttrAccessible as String: kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
      kSecAttrAccessControl as String: access,
      kSecAttrGeneric as String: IOSVaultQueries.policyMarker,
    ]
    keychain.result = attributes as CFDictionary
    let healthy = IOSVaultInventory.observe(keychain: keychain, expectations: expectations)
    XCTAssertEqual(healthy.state, .locked)
    XCTAssertNil(healthy.issue)
    XCTAssertTrue(healthy.recoveryEligible)
    XCTAssertEqual(Set(healthy.wire.keys), ["version", "state", "profile", "recoveryEligible"])
    expectations.present = false
    let unmarked = IOSVaultInventory.observe(keychain: keychain, expectations: expectations)
    XCTAssertEqual(unmarked.state, .inconsistent)
    XCTAssertEqual(unmarked.issue, .markerMissing)
    expectations.present = true
    XCTAssertEqual(IOSVaultInventory.locked.wire["profile"] as? String, "ios-keychain-device-passcode")
    XCTAssertEqual(Set(IOSVaultInventory.locked.wire.keys), ["version", "state", "profile"])
    for (key, value, issue) in [
      (kSecAttrService as String, "wrong" as Any, IOSVaultInspectionIssue.serviceMismatch),
      (kSecAttrAccount as String, "wrong" as Any, .accountMismatch),
      (kSecAttrSynchronizable as String, true as Any, .synchronizationMismatch),
      (kSecAttrAccessible as String, kSecAttrAccessibleAfterFirstUnlock as Any, .accessibilityMismatch),
      (kSecAttrAccessControl as String, "invalid" as Any, .accessControlMismatch),
      (kSecAttrGeneric as String, Data() as Any, .policyMismatch),
      (kSecValueData as String, Data([0]) as Any, .unexpectedData),
    ] {
      var altered = attributes; altered[key] = value
      keychain.result = altered as CFDictionary
      let observed = IOSVaultInventory.observe(keychain: keychain, expectations: expectations)
      XCTAssertEqual(observed.state, .inconsistent)
      XCTAssertEqual(observed.issue, issue)
      XCTAssertEqual(observed.wire["inspectionCode"] as? String, issue.rawValue)
      XCTAssertFalse(observed.recoveryEligible)
      XCTAssertEqual(Set(observed.wire.keys), ["version", "state", "inspectionCode", "recoveryEligible"])
    }
    for key in attributes.keys where key != kSecAttrSynchronizable as String {
      var altered = attributes; altered.removeValue(forKey: key)
      keychain.result = altered as CFDictionary
      XCTAssertEqual(IOSVaultInventory.inspect(keychain: keychain, expectations: expectations), .inconsistent)
    }
    keychain.result = Data([0]) as CFData
    let invalid = IOSVaultInventory.observe(keychain: keychain, expectations: expectations)
    XCTAssertEqual(invalid.state, .inconsistent)
    XCTAssertEqual(invalid.issue, .attributesInvalid)
    XCTAssertEqual(keychain.copies, 15 * IOSVaultIdentity.known.count + 14)
    for context in keychain.contexts {
      var error: NSError?
      XCTAssertFalse(context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error))
      XCTAssertEqual(error?.code, LAError.invalidContext.rawValue)
    }
  }

  func testSynchronizationAttributeAcceptsOnlyAbsentOrExactFalseRepresentations() {
    let access = SecAccessControlCreateWithFlags(
      nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .devicePasscode, nil)!
    let identity = IOSVaultIdentity.bound
    let base: [String: Any] = [
      kSecAttrService as String: identity.service,
      kSecAttrAccount as String: identity.account,
      kSecAttrAccessible as String: kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
      kSecAttrAccessControl as String: access,
      kSecAttrGeneric as String: identity.marker,
    ]

    for representation: Any? in [nil, false, NSNumber(value: Int64(0)), NSNumber(value: 0.0)] {
      var attributes = base
      if let representation { attributes[kSecAttrSynchronizable as String] = representation }
      XCTAssertNil(IOSVaultInventory.validateAttributes(
        attributes as CFDictionary, identity: identity, requireData: false).failure)
    }
    for representation: Any in [
      true, NSNumber(value: Int64(1)), NSNumber(value: Int64(-1)), NSNumber(value: 0.5),
      "0", Data(),
    ] {
      var attributes = base
      attributes[kSecAttrSynchronizable as String] = representation
      XCTAssertEqual(IOSVaultInventory.validateAttributes(
        attributes as CFDictionary, identity: identity, requireData: false).failure,
        .synchronizationMismatch)
    }

    var altered = base
    altered[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    XCTAssertEqual(IOSVaultInventory.validateAttributes(
      altered as CFDictionary, identity: identity, requireData: false).failure,
      .accessibilityMismatch)
    altered = base; altered[kSecAttrGeneric as String] = Data()
    XCTAssertEqual(IOSVaultInventory.validateAttributes(
      altered as CFDictionary, identity: identity, requireData: false).failure,
      .policyMismatch)
    altered = base; altered[kSecAttrAccessControl as String] = "invalid"
    XCTAssertEqual(IOSVaultInventory.validateAttributes(
      altered as CFDictionary, identity: identity, requireData: false).failure,
      .accessControlMismatch)
  }

  func testObsoleteCustodyIsOutsideInventoryAndDoesNotBlockRestoration() throws {
    let legacyKeychain = NetworkVaultKeychain()
    let current = IOSVaultIdentity.bound
    let obsolete = IOSVaultIdentity(service: "com.keplr.vizor.vault.vault.v2",
      account: current.account, marker: Data("obsolete-user-presence".utf8))
    let previous = Data(repeating: 9, count: 80)
    legacyKeychain.seed(obsolete, previous)
    let (store, rootKeychain, directory) = try actualMultiWalletStore()
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: legacyKeychain, testExpectations: SyntheticVaultExpectations(),
      sessions: sessions, testMultiWallet: store)
    installFixedSelectedReauthorization(on: coordinator, store: store)
    onMain { coordinator.didBecomeActive() }
    XCTAssertEqual(store.observation().state, .locked)
    let readsBeforeReveal = rootKeychain.readPolicies.count
    let words = try XCTUnwrap(revealPhrase(coordinator))
    XCTAssertEqual(words.wordIndex(at: 23), 102)
    closePhrase(coordinator)
    XCTAssertEqual(rootKeychain.readPolicies.count, readsBeforeReveal + 2)
    XCTAssertNotNil(export(coordinator))
    XCTAssertEqual(legacyKeychain.data(obsolete), previous)
    XCTAssertTrue(legacyKeychain.queriedIdentities.isEmpty,
      "Current multi-wallet restoration must not discover obsolete single-record identities")
  }

  func testOneCustodyIdentityIsIndependentOfTheSelectedTransactionNetwork() {
    let keychain = NetworkVaultKeychain()
    keychain.seed(.bound, CurrentCustodyFixture.mainnetRecord)
    let marker = SyntheticVaultExpectations(present: true)
    marker.explicitForm = .bound(.mainnet)
    let observed = IOSVaultInventory.observe(keychain: keychain, expectations: marker)
    XCTAssertEqual(observed.state, .locked)
    XCTAssertNil(observed.issue)
    XCTAssertTrue(keychain.queriedIdentities.allSatisfy { $0 == NetworkVaultKeychain.key(.bound) })
    XCTAssertEqual(IOSVaultIdentity.known, [.bound])
    XCTAssertTrue(keychain.reads.isEmpty)
    XCTAssertTrue(keychain.events.isEmpty)
  }

  func testRestoreViewingPreparationFailureLeavesNoDurableRecord() {
    let keychain = SyntheticVaultKeychain()
    let marker = SyntheticVaultExpectations()
    let sessions = FaultVaultSessions()
    sessions.viewingPrepareStatus = 9
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator, expected: .storage)
    XCTAssertTrue(keychain.additionMetadata.isEmpty)
    XCTAssertFalse(marker.present)
    XCTAssertNil(marker.pending)
  }

  func testLockedInventoryRequiresColdBootstrapUntilViewingContextIsReady() throws {
    let sessions = FaultVaultSessions()
    let (store, keychain, directory) = try actualMultiWalletStore()
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    try store.lock()
    XCTAssertEqual(sessions.viewingInvalidate(), 0)
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), sessions: sessions,
      testMultiWallet: store)
    let observation = store.observation()
    let protectedReads = keychain.readPolicies.count
    XCTAssertEqual(observation.state, .locked)
    onMain {
      XCTAssertEqual(
        coordinator.classifyInventory(observation).failure,
        .unavailable)
    }
    XCTAssertEqual(keychain.readPolicies.count, protectedReads,
      "Cold classification must not start a Root64 protected read")
  }

  func testReadyViewingContextRejectsInteractionRequiredRootMetadataWithoutAnotherRead() throws {
    let sessions = FaultVaultSessions()
    let (store, keychain, directory) = try actualMultiWalletStore()
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), sessions: sessions,
      testMultiWallet: store)
    onMain { coordinator.didBecomeActive() }
    keychain.metadataCopyFailure = errSecInteractionNotAllowed
    let protectedReads = keychain.readPolicies.count
    let observation = store.observation()
    XCTAssertEqual(observation.state, .unavailable)
    XCTAssertEqual(observation.issue, .interactionRequired)
    onMain {
      XCTAssertEqual(try? coordinator.classifyInventory(observation).get().state, .unavailable)
    }
    XCTAssertEqual(keychain.readPolicies.count, protectedReads,
      "Unavailable Root64 metadata must not start another protected read")
  }

  func testColdBootstrapAuthenticatesOneCombinedResultBeforeReadyAndPassiveK03Reuse() throws {
    let (store, keychain, directory) = try actualMultiWalletStore()
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    try store.lock()
    let sessions = FaultVaultSessions(), admission = IOSRustAdmission()
    XCTAssertEqual(sessions.viewingInvalidate(), 0)
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(),
      admission: admission, sessions: sessions, testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    try onMain {
      let scene = try XCTUnwrap(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          .first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      presenter = UIViewController()
      window = UIWindow(windowScene: scene)
      window.rootViewController = presenter
      window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer {
      onMain {
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
      }
    }

    let unlocked = expectation(description: "vaultInspect authenticated one Root64")
    var response: Any?
    onMain {
      messenger.call("vaultInspect", arguments: ["version": 2]) {
        response = $0
        unlocked.fulfill()
      }
    }
    let shown = expectation(for: NSPredicate { _, _ in
      var visible = false
      self.onMain {
        visible = NativeBridgeTestMessenger.forPresenter(presenter)?.bridge?.testCredentialPrompt != nil
      }
      return visible
    }, evaluatedWith: presenter)
    wait(for: [shown], timeout: 2)
    let readsBeforeUnlock = keychain.readPolicies.count
    onMain {
      let controller = (NativeBridgeTestMessenger.forPresenter(presenter)?.bridge?.testCredentialPrompt)!
      enterWalletPIN([1, 2, 3, 4, 5, 6], in: presenter)
    }
    wait(for: [unlocked], timeout: 8)

    let opened = response as? [String: Any]
    XCTAssertEqual(opened?["status"] as? String, "opened")
    let inventory = opened?["inventory"] as? [String: Any]
    XCTAssertEqual(inventory?["version"] as? Int, 1)
    XCTAssertEqual(inventory?["state"] as? String, "locked")
    XCTAssertEqual(inventory?["profile"] as? String, "ios-keychain-device-passcode")
    XCTAssertEqual(inventory?["recoveryEligible"] as? Bool, true)
    XCTAssertEqual(
      Set(inventory?.keys.map { $0 } ?? []),
      ["version", "state", "profile", "recoveryEligible"])
    XCTAssertEqual(keychain.readPolicies.count, readsBeforeUnlock + 1)
    XCTAssertEqual(keychain.protectedQueryFlags.last?.attributes, true)
    XCTAssertEqual(keychain.protectedQueryFlags.last?.data, true)
    XCTAssertEqual(keychain.protectedQueryFlags.last?.reference, false)
    XCTAssertEqual(keychain.protectedQueryFlags.last?.persistentReference, false)

    let owner = vault_custody_round_scan_begin()
    XCTAssertEqual(owner.status, 0)
    XCTAssertEqual(vault_round_cancel_intake(owner.scan), 0)
    XCTAssertEqual(keychain.readPolicies.count, readsBeforeUnlock + 1,
      "Ready review must not start another protected read")
  }

  func testEveryMalformedCombinedProtectedFieldFailsBeforePurposeSpecificNativeUse() {
    let required = [
      kSecAttrService as String, kSecAttrAccount as String,
      kSecAttrAccessible as String, kSecAttrGeneric as String,
    ]
    let cases = [
      "top-level", "service", "account", "synchronizable", "accessibility", "marker",
      "added-access-control", "missing-data", "wrong-data-type", "short-data",
    ] + required.map { "missing-\($0)" }

    for name in cases {
      let sessions = FaultVaultSessions()
      let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
      do { fixture = try actualMultiWalletCoordinator(sessions: sessions) }
      catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); continue }
      let (coordinator, keychain, directory) = fixture
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
      keychain.protectedResult = { attributes, data in
        if name == "top-level" { return [Data()] as CFArray }
        var value = attributes
        value[kSecValueData as String] = data as CFData
        switch name {
        case "service": value[kSecAttrService as String] = "wrong"
        case "account": value[kSecAttrAccount as String] = "wrong"
        case "synchronizable": value[kSecAttrSynchronizable as String] = true
        case "accessibility": value[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        case "marker": value[kSecAttrGeneric as String] = Data()
        case "added-access-control": value[kSecAttrAccessControl as String] = "wrong"
        case "missing-data": value.removeValue(forKey: kSecValueData as String)
        case "wrong-data-type": value[kSecValueData as String] = "secret"
        case "short-data": value[kSecValueData as String] = Data(repeating: 1, count: 79) as CFData
        default:
          if name.hasPrefix("missing-") {
            value.removeValue(forKey: String(name.dropFirst("missing-".count)))
          } else { XCTFail("Unknown malformed case \(name)") }
        }
        return value as CFDictionary
      }
      XCTAssertNil(revealPhrase(coordinator, expected: .custodyCorrupt), name)
      XCTAssertEqual(sessions.pairingExportBegins.count, 0, name)
      XCTAssertEqual(sessions.phraseWrites, 0, name)
      XCTAssertEqual(keychain.protectedQueryFlags.last?.attributes, true, name)
      XCTAssertEqual(keychain.protectedQueryFlags.last?.data, true, name)
      onMain {
        XCTAssertEqual(
          coordinator.classifyInventory(IOSVaultInventoryObservation(.locked)).failure,
          .unavailable, name)
      }
    }

    let sessions = FaultVaultSessions()
    let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
    do { fixture = try actualMultiWalletCoordinator(sessions: sessions) }
    catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); return }
    let (coordinator, keychain, directory) = fixture
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let words = revealPhrase(coordinator)
    XCTAssertEqual(words?.wordIndex(at: 23), 102)
    XCTAssertTrue(keychain.readPolicies.suffix(2).allSatisfy {
      $0.hasAuthenticationContext && $0.noninteractive && !$0.hasAccessControl
    })
    XCTAssertEqual(sessions.phraseWrites, 1,
      "Root64 without an ACL must remain readable")
    closePhrase(coordinator)
  }

  func testMalformedColdBootstrapResultNeverPreparesOrPublishesReady() throws {
    let (store, keychain, directory) = try actualMultiWalletStore()
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    try store.lock()
    let sessions = FaultVaultSessions(), admission = IOSRustAdmission()
    XCTAssertEqual(sessions.viewingInvalidate(), 0)
    let readsBefore = keychain.readPolicies.count
    keychain.mutateMetadata { $0[kSecAttrGeneric as String] = Data() }

    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(),
      admission: admission, sessions: sessions, testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    onMain {
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    let observed = bridgeCall(
      messenger, "vaultInspect", ["version": 2]) as? [String: Any]
    XCTAssertEqual(observed?["status"] as? String, "observed")
    XCTAssertEqual(
      (observed?["inventory"] as? [String: Any])?["state"] as? String,
      "unavailable")
    XCTAssertEqual(keychain.readPolicies.count, readsBefore,
      "Malformed Root64 metadata must fail before protected authentication")
    XCTAssertEqual(sessions.viewingCommits, 0)
    XCTAssertNotEqual(vault_viewing_status(), 0)
  }

  func testExpiredViewingCommitNeverPublishesReadyAfterCreation() {
    let sessions = FaultVaultSessions()
    sessions.viewingCommitStatus = 5
    XCTAssertEqual(sessions.viewingInvalidate(), 0)
    var token = VaultNativeToken()
    withUnsafeMutableBytes(of: &token.bytes) { $0[0] = 7 }
    let owner = IOSViewingInstallOwner(&token, cancel: sessions.viewingInstallCancel)
    XCTAssertFalse(owner.commit { sessions.viewingInstallCommit($0) })
    XCTAssertEqual(sessions.viewingCommits, 1)
    XCTAssertEqual(sessions.viewingCancels, 1)
    XCTAssertNotEqual(vault_viewing_status(), 0)

    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain {
      XCTAssertEqual(
        coordinator.classifyInventory(IOSVaultInventoryObservation(.locked)).failure,
        .unavailable)
    }
  }

  func testViewingInstallOwnerCommitsOnceAndOnlyCancelsAbandonedWork() {
    var cancels = 0
    func makeOwner() -> IOSViewingInstallOwner {
      var token = VaultNativeToken()
      withUnsafeMutableBytes(of: &token.bytes) { $0[0] = 7 }
      let owner = IOSViewingInstallOwner(&token) { _ in cancels += 1; return 0 }
      XCTAssertTrue(withUnsafeBytes(of: token.bytes) { $0.allSatisfy { $0 == 0 } })
      return owner
    }

    var owner: IOSViewingInstallOwner? = makeOwner()
    XCTAssertEqual(owner?.withToken { withUnsafeBytes(of: $0.bytes) { $0[0] } }, 7)
    var commits = 0
    XCTAssertEqual(owner?.commit { _ in commits += 1; return 0 }, true)
    XCTAssertNil(owner?.withToken { _ in true })
    XCTAssertEqual(owner?.commit { _ in commits += 1; return 0 }, false)
    XCTAssertEqual(owner?.cancel(), true)
    owner = nil
    XCTAssertEqual(commits, 1)
    XCTAssertEqual(cancels, 0)

    owner = makeOwner()
    XCTAssertNotNil(owner)
    owner = nil
    XCTAssertEqual(cancels, 1)
  }

  func testViewingInstallOwnerRequiresOneFreshSuccessfulCommit() {
    for commitStatus in [UInt32(2), 5] {
      var token = VaultNativeToken()
      withUnsafeMutableBytes(of: &token.bytes) { $0[0] = UInt8(commitStatus) }
      var cancels = 0
      let owner = IOSViewingInstallOwner(&token) { _ in cancels += 1; return 0 }
      XCTAssertFalse(owner.commit { _ in commitStatus })
      XCTAssertEqual(cancels, 1)
    }

    var token = VaultNativeToken()
    withUnsafeMutableBytes(of: &token.bytes) { $0[0] = 9 }
    var cancels = 0
    var commits = 0
    let cancelled = IOSViewingInstallOwner(&token) { _ in cancels += 1; return 0 }
    XCTAssertTrue(cancelled.cancel())
    XCTAssertFalse(cancelled.commit { _ in commits += 1; return 0 })
    XCTAssertEqual(cancels, 1)
    XCTAssertEqual(commits, 0)
  }

  func testFailedInventoryNeverTreatsAuthenticationOrStorageFailureAsAnEmptyVault() {
    let keychain = InventoryKeychain()
    keychain.result = protectedInventoryAttributes()
    keychain.status = errSecInteractionNotAllowed
    let absentMarker = IOSVaultInventory.observe(
      keychain: keychain, expectations: SyntheticVaultExpectations())
    XCTAssertEqual(absentMarker.state, .inconsistent)
    XCTAssertEqual(absentMarker.issue, .markerMissing)
    XCTAssertEqual(keychain.copyTrace.map(\.identity), IOSVaultIdentity.known)
    for (status, markerPresent, expected, issue) in [
      (errSecItemNotFound, false, IOSVaultInventory.empty, nil as IOSVaultInspectionIssue?),
      (errSecDecode, true, .corrupt, .keychainCorrupt),
      (errSecInteractionNotAllowed, true, .locked, nil),
      (errSecNotAvailable, true, .unavailable, .keychainUnavailable),
      (errSecAuthFailed, true, .unavailable, .keychainFailure),
      (errSecMissingEntitlement, true, .unavailable, .keychainFailure),
      (errSecParam, true, .unavailable, .keychainFailure),
      (errSecUserCanceled, true, .unavailable, .keychainFailure),
    ] {
      let before = keychain.copyTrace.count
      keychain.status = status
      let expectations = SyntheticVaultExpectations(present: markerPresent)
      let observed = IOSVaultInventory.observe(keychain: keychain, expectations: expectations)
      XCTAssertEqual(observed.state, expected)
      XCTAssertEqual(observed.issue, issue)
      let trace = Array(keychain.copyTrace.dropFirst(before))
      let selected = IOSVaultIdentity.bound
      let selectedIndex = IOSVaultIdentity.known.firstIndex(of: selected)!
      let expectedIdentities: [IOSVaultIdentity]
      if status == errSecInteractionNotAllowed {
        expectedIdentities = IOSVaultIdentity.known + [selected]
      } else if status == errSecItemNotFound {
        expectedIdentities = IOSVaultIdentity.known
      } else {
        expectedIdentities = Array(IOSVaultIdentity.known.prefix(selectedIndex + 1))
      }
      XCTAssertEqual(trace.map(\.identity), expectedIdentities)
      XCTAssertTrue(trace.filter { $0.identity == selected }.allSatisfy { $0.status == status })
      for entry in trace where entry.identity != selected {
        XCTAssertEqual(entry.status, errSecItemNotFound)
      }
    }
    XCTAssertEqual(Set(IOSVaultInventory.empty.wire.keys), ["version", "state"])
  }

  func testDeliberateInventoryUsesNoACLRootAndClosesItsExactOwner() {
    let fixture: (IOSMultiWalletStore, SyntheticWalletRootKeychain, URL)
    do { fixture = try actualMultiWalletStore() }
    catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); return }
    let (store, keychain, directory) = fixture
    defer {
      try? store.lock()
      try? FileManager.default.removeItem(at: directory)
    }
    XCTAssertNoThrow(try store.lock())
    let setupReads = keychain.readPolicies.count
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate,
      sessions: FaultVaultSessions(), testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      presenter = UIViewController()
      window = UIWindow(windowScene: scene)
      window.rootViewController = presenter
      window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer {
      onMain {
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
      }
    }
    let finished = expectation(description: "authenticated attributes inspection ended")
    var response: Any?
    onMain {
      messenger.call("vaultInspect", arguments: ["version": 2]) {
        response = $0
        finished.fulfill()
      }
    }
    let shown = expectation(for: NSPredicate { _, _ in
      var visible = false
      self.onMain {
        visible = NativeBridgeTestMessenger.forPresenter(presenter)?.bridge?.testCredentialPrompt != nil
      }
      return visible
    }, evaluatedWith: presenter)
    wait(for: [shown], timeout: 2)
    onMain {
      let controller = (NativeBridgeTestMessenger.forPresenter(presenter)?.bridge?.testCredentialPrompt)!
      enterWalletPIN([1, 2, 3, 4, 5, 6], in: presenter)
    }
    wait(for: [finished], timeout: 8)
    let opened = response as? [String: Any]
    XCTAssertEqual(opened?["status"] as? String, "opened")
    XCTAssertEqual(
      (opened?["inventory"] as? [String: Any])?["state"] as? String,
      "locked")
    XCTAssertNoThrow(try gate.acquireObservation().close())
    XCTAssertEqual(keychain.readPolicies.count, setupReads + 1)
    XCTAssertEqual(keychain.protectedQueryFlags.last?.attributes, true)
    XCTAssertEqual(keychain.protectedQueryFlags.last?.data, true)
    XCTAssertEqual(keychain.protectedQueryFlags.last?.reference, false)
    XCTAssertEqual(keychain.protectedQueryFlags.last?.persistentReference, false)
    XCTAssertTrue(keychain.readPolicies.dropFirst(setupReads).allSatisfy {
      $0.hasAuthenticationContext && $0.noninteractive && !$0.hasAccessControl
    })
  }

  func testUnlockCompletesWithoutSuccessorPaintOrPrivacyReady() throws {
    let (store, _, directory) = try actualMultiWalletStore()
    defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
    try store.lock()
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testMultiWallet: store)
    let peer = NativeBridgeTestMessenger()
    peer.automaticPrivacyReady = false
    let context = try privacyWindow(bridge, peer)
    defer { onMain { context.close() } }
    awaitPrivacyTuple(peer)
    var eventCount = 0
    onMain {
      XCTAssertEqual(peer.privacyReady(peer.privacyTuple!)?["status"] as? String, "released")
      peer.outbound = { if $0.method == "privacyCover" { eventCount += 1 } }
    }
    let finished = expectation(description: "unlock completes independently of Flutter successor paint")
    var result: Any?
    onMain { peer.call("vaultInspect", arguments: ["version": 2]) { result = $0; finished.fulfill() } }
    waitForWalletPIN(in: context.root)
    onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: context.root) }
    wait(for: [finished], timeout: 8)
    XCTAssertEqual((result as? [String: Any])?["status"] as? String, "opened")
    onMain {
      XCTAssertNil(bridge.testCredentialPrompt)
      XCTAssertFalse(bridge.requiresPrivacyCover)
      XCTAssertEqual(eventCount, 0)
      XCTAssertNil(context.root.presentedViewController)
    }
    XCTAssertNoThrow(try coordinator.storageGate.acquireObservation().close())
  }

  func testExplicitWalletLockUsesGlobalCoverWithoutPublishingBackgroundRetirement() throws {
    for painted in [false, true] {
      let (store, _, directory) = try actualMultiWalletStore()
      defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
      let admission = IOSRustAdmission()
      let sessions = FaultVaultSessions()
      // Actual Rust C ABI, with a deterministic completion inside 100 ms.
      // No synthetic session or privacy decision is substituted.
      sessions.sessionTransitionOverride = { command, _, ticket in
        vault_session_transition(command, command == 3 ? 50 : 0, ticket)
      }
      let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
        testExpectations: SyntheticVaultExpectations(), admission: admission, sessions: sessions,
        testMultiWallet: store), admission: admission, testPresentationSafe: { true }, testMultiWallet: store)
      let peer = NativeBridgeTestMessenger()
      peer.automaticPrivacyReady = false
      let context = try privacyWindow(bridge, peer)
      defer { onMain { context.close() } }
      awaitPrivacyTuple(peer)
      let old = try XCTUnwrap(onMainValue { peer.privacyTuple })
      let oldSelection = try XCTUnwrap(old["selectionEpoch"] as? NSNumber).int64Value
      var retirements = 0
      onMain {
        XCTAssertEqual(peer.privacyReady(old)?["status"] as? String, "released")
        peer.outbound = { if $0.method == "walletSelectionRetired" { retirements += 1 } }
      }
      let response = bridgeCall(peer, "lockVaultWallet", ["version": 1, "publicFramePainted": painted]) as? [String: Any]
      XCTAssertEqual(response?["status"] as? String, "locked")
      onMain {
        XCTAssertEqual(retirements, 0, "An explicit caller must not retire its own in-flight Lock")
        XCTAssertEqual(peer.sessionState?["selection"] as? String, "locked")
        XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending)
        XCTAssertEqual(bridge.requiresPrivacyCover, !painted)
        let stale = peer.privacyReady(old)
        XCTAssertEqual(stale?["status"] as? String, "stale")
        XCTAssertEqual(stale?["state"] as? String, "locked")
        XCTAssertEqual((stale?["selectionEpoch"] as? NSNumber)?.int64Value, oldSelection + 1,
          "Every explicit Lock advances selection once, painted=\(painted)")
        XCTAssertEqual((peer.privacyReady(old)?["selectionEpoch"] as? NSNumber)?.int64Value, oldSelection + 1,
          "Late Ready cannot retire the same Lock twice")
        let current = stale!.filter { $0.key != "status" }
        XCTAssertEqual(peer.privacyReady(current)?["status"] as? String, "released")
        XCTAssertFalse(bridge.requiresPrivacyCover)
      }
      XCTAssertEqual(store.observation().state, .locked)
    }
  }

  func testProtectedDataReadinessResumesOnlyTheCurrentForegroundAfterRealLock() throws {
    for availableBeforeLock in [false, true] {
      for leavesBeforeAvailability in [false, true] {
        let (store, _, directory) = try actualMultiWalletStore()
        defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
        let admission = IOSRustAdmission()
        let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
          testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store),
          admission: admission, testPresentationSafe: { true }, testMultiWallet: store)
        var available = true
        onMain { bridge.testProtectedDataAvailable = { available } }
        let peer = NativeBridgeTestMessenger()
        let context = try privacyWindow(bridge, peer)
        defer { onMain { context.close() } }
        var resumed = 0
        let observer = NotificationCenter.default.addObserver(forName: NativeBridge.custodyResumed,
          object: nil, queue: .main) { _ in resumed += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        let started = expectation(description: "real native Lock held")
        let finished = expectation(description: "real native Lock drained")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        onMain {
          bridge.testMultiWalletBackgroundLock = {
            started.fulfill()
            guard release.wait(timeout: .now() + 8) == .success else { throw IOSVaultFailure.storage }
          }
          bridge.testMultiWalletBackgroundLockDidFinish = { finished.fulfill() }
          available = false
          bridge.willResignActive()
          bridge.resetSensitiveState()
          bridge.didBecomeActive()
          XCTAssertEqual(resumed, 0)
          if availableBeforeLock {
            available = true
            NotificationCenter.default.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
            XCTAssertEqual(resumed, 0, "Readiness cannot bypass the actual Lock drain")
          }
          if leavesBeforeAvailability { bridge.willResignActive() }
        }
        wait(for: [started], timeout: 3)
        release.signal()
        wait(for: [finished], timeout: 8)
        onMain {
          XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending)
          XCTAssertEqual(resumed, availableBeforeLock && !leavesBeforeAvailability ? 1 : 0)
          available = true
          NotificationCenter.default.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
          XCTAssertEqual(resumed, leavesBeforeAvailability ? 0 : 1)
          if leavesBeforeAvailability { bridge.didBecomeActive() }
          XCTAssertEqual(resumed, 1)
          NotificationCenter.default.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
          XCTAssertEqual(resumed, 1, "Duplicate readiness cannot resume or retry entry twice")
        }
        XCTAssertEqual(store.observation().state, .locked, "OS unlock never opens a wallet")
      }
    }
  }

  func testExplicitLockConsumesDeferredForegroundResumeBeforeFreshProtectedOperations() throws {
    for resumesWhilePending in [true, false] {
      let (store, _, directory) = try actualMultiWalletStore()
      defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
      let admission = IOSRustAdmission()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
        testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store)
      let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission,
        testPresentationSafe: { true }, testMultiWallet: store)
      let peer = NativeBridgeTestMessenger()
      let context = try privacyWindow(bridge, peer)
      defer { onMain { context.close() } }
      var resumed = 0
      let observer = NotificationCenter.default.addObserver(forName: NativeBridge.custodyResumed,
        object: nil, queue: .main) { _ in resumed += 1 }
      defer { NotificationCenter.default.removeObserver(observer) }
      let workerHeld = expectation(description: "real native serial worker held before admitted Lock")
      let release = DispatchSemaphore(value: 0)
      defer { release.signal() }
      onMain { bridge.testEnqueueRustWork { workerHeld.fulfill(); _ = release.wait(timeout: .now() + 8) } }
      wait(for: [workerHeld], timeout: 2)
      let locked = expectation(description: "actual store Lock drains")
      onMain {
        peer.call("lockVaultWallet", arguments: ["version": 1]) {
          XCTAssertEqual(($0 as? [String: Any])?["status"] as? String, "locked")
          locked.fulfill()
        }
        XCTAssertTrue(bridge.testMultiWalletBackgroundLockIsPending)
        XCTAssertTrue(bridge.requiresPrivacyCover)
        bridge.willResignActive()
        if resumesWhilePending { bridge.didBecomeActive() }
        XCTAssertEqual(resumed, 0, "An accepted Lock cannot resume custody before actual settlement")
      }
      release.signal()
      wait(for: [locked], timeout: 8)
      onMain {
        XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending)
        XCTAssertEqual(resumed, resumesWhilePending ? 1 : 0)
        if !resumesWhilePending { bridge.didBecomeActive() }
        XCTAssertEqual(resumed, 1)
      }
      XCTAssertEqual(store.observation().state, .locked)
      let opened = expectation(description: "locked selection still requires fresh PIN")
      onMain {
        peer.call("vaultInspect", arguments: ["version": 2]) {
          XCTAssertEqual(($0 as? [String: Any])?["status"] as? String, "opened")
          opened.fulfill()
        }
      }
      waitForWalletPIN(in: context.root)
      onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: context.root) }
      wait(for: [opened], timeout: 8)
      let phraseClosed = expectation(description: "fresh protected phrase request can ask and cancel normally")
      onMain {
        peer.call("launchPhraseView", arguments: ["version": 1, "id": String(repeating: "f", count: 64)]) {
          XCTAssertEqual(($0 as? [String: Any])?["status"] as? String, "cancelled")
          phraseClosed.fulfill()
        }
      }
      waitForWalletPIN(in: context.root)
      onMain { XCTAssertEqual(peer.credentialAction(.cancel), .accepted) }
      wait(for: [phraseClosed], timeout: 8)
      XCTAssertNoThrow(try coordinator.storageGate.reserveRemoval().close())
    }
  }

  func testGlobalPrivacyRetirementRejectsOldOpenReadyBeforeNativeLockDrain() throws {
    let (store, _, directory) = try actualMultiWalletStore()
    defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
    let admission = IOSRustAdmission()
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store),
      admission: admission, testPresentationSafe: { true }, testMultiWallet: store)
    let peer = NativeBridgeTestMessenger()
    peer.automaticPrivacyReady = false
    let context = try privacyWindow(bridge, peer)
    defer { onMain { context.close() } }
    awaitPrivacyTuple(peer)
    let old = try XCTUnwrap(onMainValue { peer.privacyTuple })
    onMain { XCTAssertEqual(peer.privacyReady(old)?["status"] as? String, "released") }
    let started = expectation(description: "native lock admitted")
    let finished = expectation(description: "native lock drained")
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    var lockingRevisions = Set<String>()
    onMain {
      peer.outbound = { call in
        if call.method == "sessionState", let fields = call.arguments as? [String: Any],
           fields["selection"] as? String == "locking", let revision = fields["revision"] as? String {
          lockingRevisions.insert(revision)
        }
      }
      bridge.testMultiWalletBackgroundLock = {
        started.fulfill()
        guard release.wait(timeout: .now() + 8) == .success else { throw IOSVaultFailure.storage }
      }
      bridge.testMultiWalletBackgroundLockDidFinish = { finished.fulfill() }
      bridge.willResignActive(); bridge.resetSensitiveState()
      XCTAssertFalse(lockingRevisions.isEmpty)
      XCTAssertTrue(bridge.requiresPrivacyCover)
      XCTAssertNotNil(context.window.viewWithTag(IOSScanPreviewHost.privacyCoverTag))
      XCTAssertEqual(peer.privacyReady(old)?["status"] as? String, "stale")
    }
    wait(for: [started], timeout: 3)
    XCTAssertEqual((bridgeCall(peer, "vaultInventory", nil) as? FlutterError)?.code, "vault_busy")
    release.signal()
    wait(for: [finished], timeout: 3)
    onMain {
      bridge.didBecomeActive()
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending)
      XCTAssertEqual(peer.privacyReady(old)?["status"] as? String, "stale")
      XCTAssertEqual(peer.privacyReady(peer.privacyTuple!)?["status"] as? String, "released")
      XCTAssertFalse(bridge.requiresPrivacyCover)
    }
    XCTAssertEqual(store.observation().state, .locked)
  }

  func testExpiredForegroundLifecycleLockWaitsForAFreshForegroundTrigger() throws {
    let admission = IOSRustAdmission(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, sessions: sessions)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() },
      testVault: coordinator, admission: admission, testPresentationSafe: { true },
      testInventoryObservation: { IOSVaultInventoryObservation(.locked, recoveryEligible: true) })
    let peer = NativeBridgeTestMessenger()
    onMain { peer.configure(bridge, presenter: nil); bridge.didBecomeActive() }
    defer { onMain {
      bridge.testMultiWalletBackgroundLock = nil
      bridge.testMultiWalletBackgroundLockDidFinish = nil
      bridge.willResignActive()
    } }
    let mutex = NSLock()
    var claims = 0, steps = 0
    var forceExpiry = true
    sessions.sessionTransitionOverride = { command, now, ticket in
      mutex.lock()
      if command == 3 { steps += 1 }
      // Bound the old recursive path so a failing regression test still drains.
      let expire = command == 3 && forceExpiry && steps <= 2
      mutex.unlock()
      let receipt = vault_session_transition(command, expire ? now + 120_000 : now, ticket)
      if command == 2, receipt.status == 0 { mutex.lock(); claims += 1; mutex.unlock() }
      return receipt
    }
    let started = expectation(description: "background executor admitted")
    let finished = expectation(description: "initial and queued foreground executors expired")
    finished.expectedFulfillmentCount = 2
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    onMain {
      bridge.testMultiWalletBackgroundLock = {
        started.fulfill()
        _ = release.wait(timeout: .now() + 8)
      }
      bridge.testMultiWalletBackgroundLockDidFinish = { finished.fulfill() }
      bridge.willResignActive(); bridge.resetSensitiveState()
    }
    wait(for: [started], timeout: 3)
    onMain {
      bridge.testMultiWalletBackgroundLock = {}
      // A foreground request received during the first attempt queues one retry.
      bridge.didBecomeActive()
    }
    release.signal()
    wait(for: [finished], timeout: 3)
    let noRetry = expectation(description: "the second expiry cannot request another retry")
    noRetry.isInverted = true
    onMain { bridge.testMultiWalletBackgroundLockDidFinish = { noRetry.fulfill() } }
    wait(for: [noRetry], timeout: 0.2)
    mutex.lock(); let attempts = claims; forceExpiry = false; mutex.unlock()
    XCTAssertEqual(attempts, 2)
    onMain {
      XCTAssertTrue(bridge.testMultiWalletBackgroundLockIsPending)
      XCTAssertTrue(bridge.walletLockFailureRequiresGuidance)
    }
    let retried = expectation(description: "fresh foreground retry completed")
    onMain {
      bridge.testMultiWalletBackgroundLockDidFinish = { retried.fulfill() }
      bridge.didBecomeActive()
    }
    wait(for: [retried], timeout: 3)
    onMain { XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending) }
    mutex.lock(); let finalClaims = claims; mutex.unlock()
    XCTAssertEqual(finalClaims, 3)
  }

  func testGlobalFaultGuidanceCanReleaseVisualCoverWithoutClearingNativeFence() throws {
    let admission = IOSRustAdmission()
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: IOSVaultCoordinator(admission: admission),
      admission: admission, testPresentationSafe: { true },
      testInventoryObservation: { IOSVaultInventoryObservation(.locked, recoveryEligible: true) })
    let peer = NativeBridgeTestMessenger()
    peer.automaticPrivacyReady = false
    let context = try privacyWindow(bridge, peer)
    defer { onMain { context.close() } }
    awaitPrivacyTuple(peer)
    let failed = expectation(description: "actual lock failure returned")
    onMain {
      bridge.testMultiWalletBackgroundLock = { throw IOSVaultFailure.storage }
      bridge.testMultiWalletBackgroundLockDidFinish = { failed.fulfill() }
      bridge.resetSensitiveState()
    }
    wait(for: [failed], timeout: 3)
    let foregroundFailure = expectation(description: "foreground confirms lock remains unconfirmed")
    onMain {
      bridge.testMultiWalletBackgroundLockDidFinish = { foregroundFailure.fulfill() }
      bridge.didBecomeActive()
    }
    wait(for: [foregroundFailure], timeout: 3)
    let fault = try XCTUnwrap(onMainValue { peer.privacyTuple })
    onMain {
      XCTAssertEqual(fault["state"] as? String, "lockUnconfirmed")
      XCTAssertTrue(bridge.testMultiWalletBackgroundLockIsPending)
      XCTAssertEqual(peer.privacyReady(fault)?["status"] as? String, "released")
      XCTAssertFalse(bridge.requiresPrivacyCover)
      XCTAssertTrue(bridge.walletLockFailureRequiresGuidance)
    }
    XCTAssertEqual((bridgeCall(peer, "vaultInventory", nil) as? FlutterError)?.code, "vault_busy")
    let retried = expectation(description: "fresh native lock retry drained")
    onMain {
      bridge.testMultiWalletBackgroundLock = {}
      bridge.testMultiWalletBackgroundLockDidFinish = { retried.fulfill() }
      bridge.didBecomeActive()
    }
    wait(for: [retried], timeout: 3)
    onMain {
      XCTAssertFalse(bridge.walletLockFailureRequiresGuidance)
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending)
      XCTAssertTrue(bridge.requiresPrivacyCover)
      XCTAssertEqual(peer.privacyReady(fault)?["status"] as? String, "stale")
      XCTAssertEqual(peer.privacyReady(peer.privacyTuple!)?["status"] as? String, "released")
    }
  }

  func testEngineReplacementRetainsAcceptedWorkerUntilDrainForLiveAndDetachedRoots() throws {
    for detached in [false, true] {
      let (store, keychain, directory) = try actualMultiWalletStore()
      defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
      try store.lock()
      let admission = IOSRustAdmission()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
        testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store)
      let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
        testPresentationSafe: { true }, testMultiWallet: store)
      let old = NativeBridgeTestMessenger(), next = NativeBridgeTestMessenger()
      let context = try privacyWindow(bridge, old)
      defer { onMain { context.close() } }
      let entered = expectation(description: "accepted original credential worker held")
      let ended = expectation(description: "original operation ends only after worker drain")
      let release = DispatchSemaphore(value: 0)
      defer { keychain.onCopy = nil; release.signal() }
      var original: Any?, replied = false
      onMain {
        old.call("vaultInspect", arguments: ["version": 2]) {
          original = $0; replied = true; ended.fulfill()
        }
      }
      waitForWalletPIN(in: context.root)
      let stale = try XCTUnwrap(onMainValue { old.credentialChallenge })
      keychain.onCopy = { entered.fulfill(); _ = release.wait(timeout: .now() + 8) }
      onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: context.root) }
      wait(for: [entered], timeout: 3)
      var successor: UIViewController!, window: UIWindow!, oldRoot: UIView!
      try onMain {
        let scene = try XCTUnwrap(context.window.windowScene)
        oldRoot = context.root.view
        if detached { context.window.rootViewController = nil }
        successor = UIViewController(); window = UIWindow(windowScene: scene)
        window.rootViewController = successor; window.makeKeyAndVisible()
        next.configure(bridge, presenter: successor)
        XCTAssertTrue(oldRoot.isHidden)
        XCTAssertFalse(oldRoot.isUserInteractionEnabled)
        XCTAssertTrue(oldRoot.accessibilityElementsHidden)
        XCTAssertFalse(old.hasCredentialHandler)
        XCTAssertTrue(next.hasCredentialHandler)
        XCTAssertFalse(replied, "Actual configure cannot manufacture worker drain")
        expectRemovalBlocked(coordinator.storageGate, by: .busy)
        var blocked: Any?
        next.call("vaultInspect", arguments: ["version": 2]) { blocked = $0 }
        XCTAssertEqual((blocked as? FlutterError)?.code, "vault_busy")
        XCTAssertEqual(next.secretCall("verify", arguments: [
          "version": 1, "operation": stale["operation"]!, "token": stale["token"]!,
          "method": "pin", "primary": FlutterStandardTypedData(bytes: Data("123456".utf8)),
          "confirmation": NSNull()]), .staleRoute)
      }
      defer { onMain { window?.isHidden = true; window?.rootViewController = nil } }
      keychain.onCopy = nil; release.signal()
      wait(for: [ended], timeout: 8)
      // The old engine's terminal callback keeps its drain, but cannot publish to its successor.
      XCTAssertEqual((original as? FlutterError)?.code, "vault_inactive")
      XCTAssertNoThrow(try coordinator.storageGate.reserveRemoval().close())
      XCTAssertEqual(store.observation().state, .locked)
      let freshEnded = expectation(description: "successor requires a fresh credential and can cancel")
      onMain {
        next.call("vaultInspect", arguments: ["version": 2]) { value in
          XCTAssertEqual((value as? [String: Any])?["status"] as? String, "cancelled")
          freshEnded.fulfill()
        }
      }
      waitForWalletPIN(in: successor)
      onMain {
        XCTAssertEqual(next.credentialChallenge?["purpose"] as? String, "unlock")
        XCTAssertEqual(next.credentialAction(.cancel), .accepted)
      }
      wait(for: [freshEnded], timeout: 8)
      onMain { XCTAssertTrue(oldRoot.isHidden); XCTAssertTrue(oldRoot.accessibilityElementsHidden) }
    }
  }

  func testEngineReplacementRevokesUnusedCapabilityAndPermanentlyConcealsOldRoot() throws {
    for detached in [false, true] {
      let (store, _, directory) = try actualMultiWalletStore()
      defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
      try store.lock()
      let admission = IOSRustAdmission()
      let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
        testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store),
        admission: admission, testPresentationSafe: { true }, testMultiWallet: store)
      let old = NativeBridgeTestMessenger(), next = NativeBridgeTestMessenger()
      let context = try privacyWindow(bridge, old)
      defer { onMain { context.close() } }
      let finished = expectation(description: "detached operation actually ended")
      onMain { old.call("vaultInspect", arguments: ["version": 2]) { _ in finished.fulfill() } }
      waitForWalletPIN(in: context.root)
      let stale = try XCTUnwrap(onMainValue { old.credentialChallenge })
      var successor: UIViewController!, window: UIWindow!
      try onMain {
        let source = context.root.view!
        if detached { context.window.rootViewController = nil }
        successor = UIViewController()
        window = UIWindow(windowScene: try XCTUnwrap(context.window.windowScene))
        window.rootViewController = successor; window.makeKeyAndVisible()
        next.configure(bridge, presenter: successor)
        XCTAssertTrue(source.isHidden)
        XCTAssertFalse(source.isUserInteractionEnabled)
        XCTAssertTrue(source.accessibilityElementsHidden)
        XCTAssertFalse(old.hasCredentialHandler)
        XCTAssertTrue(next.hasCredentialHandler)
      }
      defer { onMain { window.isHidden = true; window.rootViewController = nil } }
      wait(for: [finished], timeout: 3)
      onMain {
        XCTAssertNil(bridge.testCredentialPrompt)
        XCTAssertEqual(next.secretCall("verify", arguments: [
          "version": 1, "operation": stale["operation"]!, "token": stale["token"]!,
          "method": "pin", "primary": FlutterStandardTypedData(bytes: Data("123456".utf8)),
          "confirmation": NSNull()]), .staleRoute)
      }
    }
  }

  func testWalletAdditionAuthorityEventNeedsNoRenderReplyAndBackgroundRevokesPermission() throws {
    let (store, _, directory) = try actualMultiWalletStore()
    defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
    let admission = IOSRustAdmission()
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store),
      admission: admission, testMultiWallet: store)
    let peer = NativeBridgeTestMessenger()
    var events: [String] = []
    onMain {
      peer.outbound = { call in
        if call.method == "sessionState", let fields = call.arguments as? [String: Any],
           fields["addition"] as? Bool == true { events.append("addition") }
      }
      peer.configure(bridge, presenter: nil)
      bridge.didBecomeActive()
    }
    XCTAssertEqual((bridgeCall(peer, "beginWalletAddition", ["version": 1]) as? [String: Any])?["status"] as? String, "locked")
    onMain {
      XCTAssertFalse(events.isEmpty)
      XCTAssertEqual(peer.sessionState?["addition"] as? Bool, true)
      XCTAssertTrue(bridge.requiresPrivacyCover, "A missing attached window cannot be visually released")
    }
    let locked = expectation(description: "background revokes addition authority")
    onMain {
      bridge.testMultiWalletBackgroundLockDidFinish = { locked.fulfill() }
      bridge.resetSensitiveState()
    }
    wait(for: [locked], timeout: 3)
    XCTAssertThrowsError(try store.claimAdditionRecovery()) { XCTAssertEqual($0 as? IOSVaultFailure, .cancelled) }
  }

  func testSetupConfirmBackThenSetBackRetainsExactParentAndFencesOldRevision() throws {
    let (store, _, directory) = try actualMultiWalletStore(installWallet: false)
    defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store)
    let native = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testMultiWallet: store)
    let peer = NativeBridgeTestMessenger()
    let context = try privacyWindow(native, peer)
    defer { onMain { context.close() } }
    let id = String(repeating: "e", count: 64)
    let begun = try XCTUnwrap(bridgeCall(peer, "beginSetupFlow", ["version": 1, "id": id,
      "mode": "create", "profile": "ios-keychain-device-passcode"]) as? [String: Any])
    let owner: [String: Any] = ["version": 1, "id": id, "generation": try XCTUnwrap(begun["generation"])]
    let initial = owner.merging(["revision": 1]) { _, new in new }
    let rewound = expectation(description: "Confirm Back returns exact authoritative revision")
    var rewind: [String: Any]?
    onMain {
      peer.call("continueSetupFlow", arguments: initial.merging(["method": "pin", "useBiometrics": false]) { _, new in new }) {
        rewind = $0 as? [String: Any]; rewound.fulfill()
      }
    }
    waitForWalletPIN(in: context.root)
    onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: context.root) }
    let confirm = expectation(for: NSPredicate { _, _ in
      self.onMainValue { peer.credentialChallenge?["purpose"] as? String == "confirm" }
    }, evaluatedWith: nil)
    wait(for: [confirm], timeout: 3)
    onMain { XCTAssertEqual(peer.credentialAction(.back), .accepted) }
    wait(for: [rewound], timeout: 3)
    XCTAssertEqual(Set(rewind?.keys.map { $0 } ?? []), ["version", "id", "generation", "revision", "status"])
    XCTAssertEqual(rewind?["status"] as? String, "rewound")
    let revision = try XCTUnwrap(rewind?["revision"] as? Int)
    XCTAssertEqual(revision, 3)
    XCTAssertThrowsError(try coordinator.storageGate.reserveRemoval()) { XCTAssertEqual($0 as? IOSVaultFailure, .busy) }
    XCTAssertEqual((bridgeCall(peer, "continueSetupFlow", initial.merging([
      "method": "pin", "useBiometrics": false]) { _, new in new }) as? FlutterError)?.code, "invalid_argument")
    let returned = expectation(description: "fresh Set Back returns existing lock choice")
    var choice: [String: Any]?
    onMain {
      peer.call("continueSetupFlow", arguments: owner.merging([
        "revision": revision, "method": "pin", "useBiometrics": false]) { _, new in new }) {
          choice = $0 as? [String: Any]; returned.fulfill()
        }
    }
    waitForWalletPIN(in: context.root)
    onMain {
      XCTAssertEqual(peer.credentialChallenge?["purpose"] as? String, "set")
      XCTAssertEqual(peer.credentialAction(.back), .accepted)
    }
    wait(for: [returned], timeout: 3)
    XCTAssertEqual(choice?["phase"] as? String, "lockChoice")
    XCTAssertEqual(choice?["revision"] as? Int, 4)
    onMain { XCTAssertNil(context.root.presentedViewController) }
    XCTAssertThrowsError(try coordinator.storageGate.reserveRemoval()) { XCTAssertEqual($0 as? IOSVaultFailure, .busy) }
    XCTAssertEqual((bridgeCall(peer, "cancelSetupFlow", owner) as? [String: Any])?["phase"] as? String, "cancelled")
    XCTAssertNoThrow(try coordinator.storageGate.reserveRemoval().close())
  }

  func testEngineReplacementRetiresPasscodeParentAfterConfirmBackWithoutActiveChild() throws {
    let (store, _, directory) = try actualMultiWalletStore()
    defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testMultiWallet: store)
    let old = NativeBridgeTestMessenger(), next = NativeBridgeTestMessenger()
    let context = try privacyWindow(bridge, old)
    defer { onMain { context.close() } }
    let id = String(repeating: "d", count: 64)
    let rewound = expectation(description: "Confirm Back retains only the change parent")
    onMain {
      old.call("launchVaultPasscodeChange", arguments: ["version": 1, "id": id]) {
        XCTAssertEqual(($0 as? [String: Any])?["status"] as? String, "rewound")
        rewound.fulfill()
      }
    }
    waitForWalletPIN(in: context.root)
    onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: context.root) }
    let set = expectation(for: NSPredicate { _, _ in
      self.onMainValue { old.credentialChallenge?["purpose"] as? String == "set" }
    }, evaluatedWith: nil)
    wait(for: [set], timeout: 8)
    onMain { enterWalletPIN([6, 5, 4, 3, 2, 1], in: context.root) }
    let confirm = expectation(for: NSPredicate { _, _ in
      self.onMainValue { old.credentialChallenge?["purpose"] as? String == "confirm" }
    }, evaluatedWith: nil)
    wait(for: [confirm], timeout: 3)
    onMain { XCTAssertEqual(old.credentialAction(.back), .accepted) }
    wait(for: [rewound], timeout: 3)
    onMain { XCTAssertNil(bridge.testCredentialPrompt) }
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    onMain {
      next.automaticPrivacyReady = false
      next.configure(bridge, presenter: context.root)
    }
    let drained = expectation(for: NSPredicate { _, _ in
      self.onMainValue { !bridge.hasPrivatePresentation }
    }, evaluatedWith: nil)
    wait(for: [drained], timeout: 3)
    XCTAssertNoThrow(try coordinator.storageGate.reserveRemoval().close())
    XCTAssertEqual((bridgeCall(next, "launchVaultPasscodeChange", ["version": 1, "id": id]) as? FlutterError)?.code,
      "vault_cancelled", "A replacement engine cannot resume the old authorization grant")
    onMain { XCTAssertNil(bridge.testCredentialPrompt); XCTAssertTrue(bridge.requiresPrivacyCover) }
  }

  func testCaptureRetiresPasscodeParentAfterConfirmBackBeforeItCanResume() throws {
    for captureKind in ["sceneRecording", "directRecording", "screenshot"] {
      let (store, _, directory) = try actualMultiWalletStore()
      defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
      let admission = IOSRustAdmission()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
        testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store)
      var safe = true
      let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
        testPresentationSafe: { safe }, testMultiWallet: store)
      let peer = NativeBridgeTestMessenger()
      let context = try privacyWindow(bridge, peer)
      defer { onMain { context.close() } }
      let id = String(repeating: "b", count: 64)
      let rewound = expectation(description: "old credential grant retained after Confirm Back")
      onMain {
        peer.call("launchVaultPasscodeChange", arguments: ["version": 1, "id": id]) {
          XCTAssertEqual(($0 as? [String: Any])?["status"] as? String, "rewound")
          rewound.fulfill()
        }
      }
      waitForWalletPIN(in: context.root)
      onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: context.root) }
      let set = expectation(for: NSPredicate { _, _ in
        self.onMainValue { peer.credentialChallenge?["purpose"] as? String == "set" }
      }, evaluatedWith: nil)
      wait(for: [set], timeout: 8)
      onMain { enterWalletPIN([6, 5, 4, 3, 2, 1], in: context.root) }
      let confirm = expectation(for: NSPredicate { _, _ in
        self.onMainValue { peer.credentialChallenge?["purpose"] as? String == "confirm" }
      }, evaluatedWith: nil)
      wait(for: [confirm], timeout: 3)
      onMain { XCTAssertEqual(peer.credentialAction(.back), .accepted) }
      wait(for: [rewound], timeout: 3)
      let cleanupHeld = expectation(description: "exact native grant cleanup is held")
      let release = DispatchSemaphore(value: 0)
      defer { release.signal() }
      onMain { bridge.testEnqueueRustWork { cleanupHeld.fulfill(); _ = release.wait(timeout: .now() + 8) } }
      wait(for: [cleanupHeld], timeout: 2)
      onMain {
        XCTAssertNil(bridge.testCredentialPrompt)
        XCTAssertTrue(bridge.hasPrivatePresentation, "The retained parent must reach the scene capture guard")
        peer.automaticPrivacyReady = false
        safe = captureKind == "screenshot"
        if captureKind == "sceneRecording" {
          if bridge.hasPrivatePresentation { bridge.captureProtectionChanged() }
        } else if captureKind == "directRecording" { bridge.captureProtectionChanged() }
        else { bridge.revokePrivatePresentation() }
        XCTAssertTrue(bridge.requiresPrivacyCover, "Capture covers before retained grant cleanup")
        expectRemovalBlocked(coordinator.storageGate, by: .busy)
        safe = true
        bridge.captureProtectionChanged()
        bridge.resumeCredentialVisualProtectionIfSafe()
      }
      release.signal()
      let drained = expectation(for: NSPredicate { _, _ in
        guard let removal = try? coordinator.storageGate.reserveRemoval() else { return false }
        removal.close(); return true
      }, evaluatedWith: nil)
      wait(for: [drained], timeout: 3)
      var reuse: Any?, returned = false
      onMain {
        peer.call("launchVaultPasscodeChange", arguments: ["version": 1, "id": id]) {
          reuse = $0; returned = true
        }
      }
      let checked = expectation(for: NSPredicate { _, _ in
        self.onMainValue { returned || peer.credentialChallenge != nil }
      }, evaluatedWith: nil)
      wait(for: [checked], timeout: 3)
      onMain {
        XCTAssertEqual((reuse as? FlutterError)?.code, "vault_cancelled", captureKind)
        XCTAssertNil(bridge.testCredentialPrompt, "Capture stop cannot resume the old grant")
      }
      // Also retire the intentionally reusable parent when this test runs on unfixed source.
      _ = bridgeCall(peer, "cancelVaultPasscodeChange", ["version": 1, "id": id])
      XCTAssertNoThrow(try coordinator.storageGate.reserveRemoval().close())
    }
  }

  func testPasscodeChangeDeadlineReleasesRewoundParentAndReportsExpiryOnResume() throws {
    let (store, _, directory) = try actualMultiWalletStore()
    defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testMultiWallet: store)
    var now: TimeInterval = 1_000
    var timers: [(TimeInterval, () -> Void)] = []
    bridge.testPasscodeChangeNow = { now }
    bridge.testPasscodeChangeSchedule = { delay, fire in timers.append((delay, fire)); return {} }
    let peer = NativeBridgeTestMessenger()
    let context = try privacyWindow(bridge, peer)
    defer { onMain { context.close() } }
    let id = String(repeating: "f", count: 64)
    let rewound = expectation(description: "Confirm Back retains the parent")
    onMain {
      peer.call("launchVaultPasscodeChange", arguments: ["version": 1, "id": id]) {
        XCTAssertEqual(($0 as? [String: Any])?["status"] as? String, "rewound")
        rewound.fulfill()
      }
    }
    waitForWalletPIN(in: context.root)
    onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: context.root) }
    let set = expectation(for: NSPredicate { _, _ in
      self.onMainValue { peer.credentialChallenge?["purpose"] as? String == "set" }
    }, evaluatedWith: nil)
    wait(for: [set], timeout: 8)
    onMain { enterWalletPIN([6, 5, 4, 3, 2, 1], in: context.root) }
    let confirm = expectation(for: NSPredicate { _, _ in
      self.onMainValue { peer.credentialChallenge?["purpose"] as? String == "confirm" }
    }, evaluatedWith: nil)
    wait(for: [confirm], timeout: 3)
    onMain { XCTAssertEqual(peer.credentialAction(.back), .accepted) }
    wait(for: [rewound], timeout: 3)
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    onMain {
      XCTAssertEqual(timers.count, 1)
      now += 120
      timers[0].1()
    }
    let drained = expectation(for: NSPredicate { _, _ in
      guard let removal = try? coordinator.storageGate.reserveRemoval() else { return false }
      removal.close(); return true
    }, evaluatedWith: nil)
    wait(for: [drained], timeout: 3)
    XCTAssertEqual((bridgeCall(peer, "launchVaultPasscodeChange", ["version": 1, "id": id]) as? FlutterError)?.code,
      "vault_expired", "Resuming the expired parent reports the change failure")
  }

  func testPasscodeChangeDeadlineRevokesIdleSetPhaseAsExpiredWithoutInput() throws {
    let (store, _, directory) = try actualMultiWalletStore()
    defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testMultiWallet: store)
    var now: TimeInterval = 1_000
    var timers: [(TimeInterval, () -> Void)] = []
    bridge.testPasscodeChangeNow = { now }
    bridge.testPasscodeChangeSchedule = { delay, fire in timers.append((delay, fire)); return {} }
    let peer = NativeBridgeTestMessenger()
    let context = try privacyWindow(bridge, peer)
    defer { onMain { context.close() } }
    let id = String(repeating: "e", count: 64)
    var revocations: [String] = []
    let finished = expectation(description: "Flutter receives the expiry without another submission")
    var outcome: Any?
    onMain {
      peer.outbound = { call in
        if call.method == "operationRevoked" {
          revocations.append((call.arguments as? [String: Any])?["reason"] as? String ?? "")
        }
      }
      peer.call("launchVaultPasscodeChange", arguments: ["version": 1, "id": id]) {
        outcome = $0; finished.fulfill()
      }
    }
    waitForWalletPIN(in: context.root)
    onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: context.root) }
    let set = expectation(for: NSPredicate { _, _ in
      self.onMainValue { peer.credentialChallenge?["purpose"] as? String == "set" }
    }, evaluatedWith: nil)
    wait(for: [set], timeout: 8)
    onMain {
      XCTAssertEqual(timers.map { $0.0 }, [120])
      now += 120
      timers[0].1()
    }
    wait(for: [finished], timeout: 8)
    onMain {
      XCTAssertEqual(revocations, ["expired"])
      XCTAssertEqual((outcome as? FlutterError)?.code, "vault_expired",
        "Expiry must reach Flutter as a terminal failure that shows the change-failed message")
      XCTAssertNil(bridge.testCredentialPrompt)
      peer.outbound = nil
    }
    let drained = expectation(for: NSPredicate { _, _ in
      guard let removal = try? coordinator.storageGate.reserveRemoval() else { return false }
      removal.close(); return true
    }, evaluatedWith: nil)
    wait(for: [drained], timeout: 3)
  }

  func testEngineReplacementRetiresIdleSetupParentBeforeReleasingStorage() throws {
    let (store, _, directory) = try actualMultiWalletStore(installWallet: false)
    defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testMultiWallet: store)
    let old = NativeBridgeTestMessenger(), next = NativeBridgeTestMessenger()
    let context = try privacyWindow(bridge, old)
    defer { onMain { context.close() } }
    let id = String(repeating: "c", count: 64)
    let begun = try XCTUnwrap(bridgeCall(old, "beginSetupFlow", ["version": 1, "id": id,
      "mode": "restore", "profile": "ios-keychain-device-passcode"]) as? [String: Any])
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    onMain { next.configure(bridge, presenter: context.root) }
    let closed = expectation(for: NSPredicate { _, _ in
      self.onMainValue { !bridge.hasPrivatePresentation }
    }, evaluatedWith: nil)
    wait(for: [closed], timeout: 3)
    let args: [String: Any] = ["version": 1, "id": id, "generation": begun["generation"]!]
    let receipt = bridgeCall(next, "readSetupFlow", args) as? [String: Any]
    XCTAssertEqual(receipt?["phase"] as? String, "failed")
    XCTAssertEqual(receipt?["code"] as? String, "vault_recovery_interrupted")
    XCTAssertNoThrow(try coordinator.storageGate.reserveRemoval().close())
  }

  private struct PrivacyWindowContext {
    let window: UIWindow
    let root: UIViewController
    let previous: UIWindow?
    func close() { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
  }

  private func privacyWindow(_ bridge: NativeBridge, _ peer: NativeBridgeTestMessenger) throws -> PrivacyWindowContext {
    var context: PrivacyWindowContext!
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
      let previous = scene.windows.first { $0.isKeyWindow }
      let root = UIViewController(), window = UIWindow(windowScene: scene)
      window.rootViewController = root; window.makeKeyAndVisible()
      context = PrivacyWindowContext(window: window, root: root, previous: previous)
      peer.configure(bridge, presenter: root); bridge.didBecomeActive()
    }
    return context
  }

  private func awaitPrivacyTuple(_ peer: NativeBridgeTestMessenger) {
    let ready = expectation(for: NSPredicate { _, _ in self.onMainValue { peer.privacyTuple != nil } }, evaluatedWith: nil)
    wait(for: [ready], timeout: 3)
  }

  func testInventoryReadSurvivesInactiveWithoutStartingAnotherQuery() {
    let fixture: (IOSMultiWalletStore, SyntheticWalletRootKeychain, URL)
    do { fixture = try actualMultiWalletStore() }
    catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); return }
    let (store, keychain, directory) = fixture
    defer {
      try? store.lock()
      try? FileManager.default.removeItem(at: directory)
    }
    XCTAssertNoThrow(try store.lock())
    let setupReads = keychain.readPolicies.count
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate,
      sessions: FaultVaultSessions(), testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      presenter = UIViewController()
      window = UIWindow(windowScene: scene)
      window.rootViewController = presenter
      window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer {
      onMain {
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
      }
    }
    let inspected = expectation(description: "Root64 read entered transient inactivity")
    let finished = expectation(description: "vaultInspect published after foreground return")
    let resume = DispatchSemaphore(value: 0)
    defer { resume.signal() }
    var delivered = false
    keychain.onCopy = {
      keychain.onCopy = nil
      self.onMain {
        bridge.willResignActive()
        inspected.fulfill()
      }
      _ = resume.wait(timeout: .now() + 8)
    }
    onMain {
      messenger.call("vaultInspect", arguments: ["version": 2]) { result in
        let opened = result as? [String: Any]
        XCTAssertEqual(opened?["status"] as? String, "opened")
        XCTAssertEqual(
          (opened?["inventory"] as? [String: Any])?["state"] as? String,
          "locked")
        delivered = true
        finished.fulfill()
      }
    }
    let shown = expectation(for: NSPredicate { _, _ in
      var visible = false
      self.onMain {
        visible = NativeBridgeTestMessenger.forPresenter(presenter)?.bridge?.testCredentialPrompt != nil
      }
      return visible
    }, evaluatedWith: presenter)
    wait(for: [shown], timeout: 2)
    onMain {
      let controller = (NativeBridgeTestMessenger.forPresenter(presenter)?.bridge?.testCredentialPrompt)!
      enterWalletPIN([1, 2, 3, 4, 5, 6], in: presenter)
    }
    wait(for: [inspected], timeout: 8)
    onMain { XCTAssertFalse(delivered); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    resume.signal()
    wait(for: [finished], timeout: 8)
    XCTAssertEqual(keychain.readPolicies.count, setupReads + 1)
    XCTAssertNoThrow(try gate.acquireObservation().close())
  }

  func testAuthenticatedInventoryMapsRootReadAuthenticationStatusesToTerminalCorruption() {
    for (status, label): (OSStatus, String) in [
      (errSecUserCanceled, "cancelled"),
      (errSecAuthFailed, "failed"),
    ] {
      let fixture: (IOSMultiWalletStore, SyntheticWalletRootKeychain, URL)
      do { fixture = try actualMultiWalletStore() }
      catch { XCTFail("Could not create current Root64 fixture: \(error)"); continue }
      let (store, keychain, directory) = fixture
      defer {
        try? store.lock()
        try? FileManager.default.removeItem(at: directory)
      }
      XCTAssertNoThrow(try store.lock())
      keychain.protectedCopyFailure = status
      let readsBefore = keychain.readPolicies.count

      let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
      let coordinator = IOSVaultCoordinator(
        testKeychain: SyntheticVaultKeychain(),
        testExpectations: SyntheticVaultExpectations(),
        admission: admission, storageGate: gate, testMultiWallet: store)
      let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission, testMultiWallet: store)
      let messenger = NativeBridgeTestMessenger()
      var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
      onMain {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          .first { $0.activationState == .foregroundActive }!
        previous = scene.windows.first { $0.isKeyWindow }
        presenter = UIViewController()
        window = UIWindow(windowScene: scene)
        window.rootViewController = presenter
        window.makeKeyAndVisible()
        messenger.configure(bridge, presenter: presenter)
        bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      }

      let finished = expectation(description: "current Root64 provider returned terminal \(label)")
      var response: Any?
      var responseCount = 0
      onMain {
        messenger.call("vaultInspect", arguments: ["version": 2]) {
          response = $0
          responseCount += 1
          finished.fulfill()
        }
      }
      let shown = expectation(for: NSPredicate { _, _ in
        var visible = false
        self.onMain {
          visible = NativeBridgeTestMessenger.forPresenter(presenter)?.bridge?.testCredentialPrompt != nil
        }
        return visible
      }, evaluatedWith: presenter)
      wait(for: [shown], timeout: 2)
      var firstController: IOSCredentialPrompt!
      onMain {
        firstController = NativeBridgeTestMessenger.forPresenter(presenter)?.bridge?.testCredentialPrompt
        enterWalletPIN([1, 2, 3, 4, 5, 6], in: presenter)
      }
      wait(for: [finished], timeout: 8)

      XCTAssertEqual(responseCount, 1)
      XCTAssertEqual(
        (response as? FlutterError)?.code,
        IOSVaultFailure.unavailable.channelCode)
      XCTAssertEqual(keychain.readPolicies.count, readsBefore + 1)
      XCTAssertEqual(keychain.readPolicies.last?.hasAuthenticationContext, true)
      XCTAssertEqual(keychain.readPolicies.last?.noninteractive, true)
      XCTAssertEqual(keychain.readPolicies.last?.hasAccessControl, false)
      XCTAssertThrowsError(try store.selectedPresentation(),
        "A terminal corrupt Root64 read must leave no selected vault")
      let pinReturned = expectation(for: NSPredicate { _, _ in
        self.onMainValue { bridge.testCredentialPrompt !== firstController }
      }, evaluatedWith: firstController)
      wait(for: [pinReturned], timeout: 2)
      onMain {
        XCTAssertNil(presenter.presentedViewController,
          "A Root64 read failure must not present a second PIN keypad")
      }
      do { let observation = try gate.acquireObservation(); observation.close() }
      catch { XCTFail("Terminal Root64 failure did not release storage admission: \(error)") }
      onMain {
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
      }
    }
  }

  func testAlteredAuthenticatedInventoryNeverCreatesLockedAuthority() {
    let fixture: (IOSMultiWalletStore, SyntheticWalletRootKeychain, URL)
    do { fixture = try actualMultiWalletStore() }
    catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); return }
    let (store, keychain, directory) = fixture
    defer {
      try? store.lock()
      try? FileManager.default.removeItem(at: directory)
    }
    let setupReads = keychain.readPolicies.count
    keychain.mutateMetadata { $0[kSecAttrGeneric as String] = Data() }
    let observation = store.observation()
    XCTAssertEqual(observation.state, .unavailable)
    XCTAssertNotEqual(observation.state, .locked)
    XCTAssertEqual(keychain.readPolicies.count, setupReads,
      "Malformed Root64 metadata must fail before a protected read")
  }

  func testVaultInspectV2ParsesExactVersionAndSeparatesObservedFromOpened() {
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate, sessions: sessions)
    var observation = IOSVaultInventoryObservation(.empty)
    var ready = false
    var presenterRequests = 0
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testInventoryObservation: { observation },
      testSelectedWalletReady: { ready })
    let messenger = NativeBridgeTestMessenger()
    onMain {
      bridge.configure(messenger: messenger, presenter: {
        presenterRequests += 1
        return nil
      })
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    let configuredPresenterRequests = presenterRequests

    let invalidRequests: [Any?] = [
      nil, [:] as [String: Any], ["version": 1], ["version": true],
      ["version": 2.0], ["version": 2, "extra": 0],
    ]
    for invalid in invalidRequests {
      XCTAssertEqual(
        (bridgeCall(messenger, "vaultInspect", invalid) as? FlutterError)?.code,
        "invalid_argument")
    }

    let empty = bridgeCall(messenger, "vaultInspect", ["version": 2]) as? [String: Any]
    XCTAssertEqual(Set(empty?.keys.map { $0 } ?? []),
      ["version", "status", "inventory"])
    XCTAssertEqual(empty?["version"] as? Int, 2)
    XCTAssertEqual(empty?["status"] as? String, "observed")
    let emptyInventory = empty?["inventory"] as? [String: Any]
    XCTAssertEqual(emptyInventory?["version"] as? Int, 1)
    XCTAssertEqual(emptyInventory?["state"] as? String, "empty")

    observation = IOSVaultInventoryObservation(.unavailable, .keychainUnavailable)
    let unavailable = bridgeCall(
      messenger, "vaultInspect", ["version": 2]) as? [String: Any]
    XCTAssertEqual(unavailable?["status"] as? String, "observed")
    XCTAssertEqual(
      (unavailable?["inventory"] as? [String: Any])?["state"] as? String,
      "unavailable")
    onMain { XCTAssertNil(bridge.testCredentialPrompt, "Unavailable authentication or key storage cannot create credential input") }

    observation = IOSVaultInventoryObservation(.locked, recoveryEligible: true)
    ready = true
    sessions.passphraseStatusOverride = {
      VaultPassphraseContextStateResult(status: 0, kind: 1, generation: 1)
    }
    let opened = bridgeCall(messenger, "vaultInspect", ["version": 2]) as? [String: Any]
    XCTAssertEqual(Set(opened?.keys.map { $0 } ?? []),
      ["version", "status", "inventory"])
    XCTAssertEqual(opened?["status"] as? String, "opened")
    let openedInventory = opened?["inventory"] as? [String: Any]
    XCTAssertEqual(openedInventory?["version"] as? Int, 1)
    XCTAssertEqual(openedInventory?["state"] as? String, "locked")
    XCTAssertEqual(openedInventory?["profile"] as? String,
      "ios-keychain-device-passcode")
    onMain { XCTAssertNil(bridge.testCredentialPrompt, "An already-ready selected vault creates no credential request") }
    XCTAssertNoThrow(try gate.acquireObservation().close())
  }

  func testVaultInspectAfterSuccessfulNativeSetupOpensWithoutSecondPINOrAuthentication() throws {
    let (store, rootKeychain, directory) = try actualMultiWalletStore(installWallet: false)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(),
      admission: admission, testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    var recoveryPINs: [IOSCredentialPrompt] = []
    var bridgePresenterRequests = 0
    var window: UIWindow!, previous: UIWindow?, setupPresenter: UIViewController!
    try onMain {
      let scene = try XCTUnwrap(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          .first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      setupPresenter = UIViewController()
      window = UIWindow(windowScene: scene)
      window.rootViewController = setupPresenter
      window.makeKeyAndVisible()
      bridge.configure(messenger: messenger, presenter: {
        bridgePresenterRequests += 1
        return nil
      })
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    let configuredBridgePresenterRequests = bridgePresenterRequests
    defer {
      onMain {
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
      }
    }

    func restoreDraft() -> VaultNativeToken {
      var indices = Data(repeating: 0, count: 48)
      indices[47] = 102
      let draft = indices.withUnsafeBytes {
        vault_custody_restore($0.baseAddress, $0.count)
      }
      XCTAssertEqual(draft.status, 0)
      return draft.lease
    }
    let firstPIN = expectation(description: "native setup PIN")
    let confirmedPIN = expectation(description: "native setup PIN confirmation")
    let setupCompleted = expectation(description: "native setup completed")
    onMain {
      XCTAssertTrue(bridge.testBeginRestoredMultiWalletRecovery(
        token: restoreDraft,
        presentPIN: { purpose, feedback, method, completion in
          guard setupPresenter.presentedViewController == nil else {
            throw IOSVaultFailure.busy
          }
          let controller = IOSCredentialPrompt(
            purpose: purpose, feedback: feedback, completion: completion)
          controller.testPhaseChanged = { nextPurpose, _ in
            if nextPurpose == .confirm { confirmedPIN.fulfill() }
          }
          recoveryPINs.append(controller)
          _ = try CredentialProtocolTestClient.forPrompt(controller)
          firstPIN.fulfill()
          return controller
        }, completion: { result in
          XCTAssertNil(result.failure)
          setupCompleted.fulfill()
        }))
    }

    func enterFixturePIN(_ controller: IOSCredentialPrompt) {
      onMain { enterProtocolPIN([1, 2, 3, 4, 5, 6], in: controller) }
    }

    wait(for: [firstPIN], timeout: 2)
    enterFixturePIN(try XCTUnwrap(recoveryPINs.first))
    wait(for: [confirmedPIN], timeout: 2)
    enterFixturePIN(try XCTUnwrap(recoveryPINs.first))
    wait(for: [setupCompleted], timeout: 8)

    let protectedReadsAfterSetup = rootKeychain.readPolicies.count

    let opened = bridgeCall(
      messenger, "vaultInspect", ["version": 2]) as? [String: Any]
    XCTAssertEqual(opened?["status"] as? String, "opened")
    XCTAssertEqual(
      (opened?["inventory"] as? [String: Any])?["state"] as? String,
      "locked")
    XCTAssertEqual(recoveryPINs.count, 1,
      "Inspecting the selected vault must not present another numeric PIN")
    onMain { XCTAssertNil(bridge.testCredentialPrompt, "The selected OPENED path creates no credential request") }
    XCTAssertEqual(rootKeychain.readPolicies.count, protectedReadsAfterSetup,
      "The already-selected OPENED path must not perform another protected Root64 read")
  }

  func testVaultInspectV2UnlockHasNoSetupEntryAndOnlyReportsAnOpenedOrCancelledResult() throws {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testInventoryObservation: {
        IOSVaultInventoryObservation(.locked, recoveryEligible: true)
      }, testSelectedWalletReady: { false })
    let messenger = NativeBridgeTestMessenger()
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    try onMain {
      let scene = try XCTUnwrap(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          .first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      presenter = UIViewController()
      window = UIWindow(windowScene: scene)
      window.rootViewController = presenter
      window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer {
      onMain {
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
      }
    }

    let replied = expectation(description: "vaultInspect replied after native interruption")
    var response: [String: Any]?
    onMain {
      messenger.call("vaultInspect", arguments: ["version": 2]) {
        response = $0 as? [String: Any]
        replied.fulfill()
      }
    }
    let shown = expectation(for: NSPredicate { _, _ in
      var visible = false
      self.onMain { visible = NativeBridgeTestMessenger.forPresenter(presenter)?.bridge?.testCredentialPrompt != nil }
      return visible
    }, evaluatedWith: presenter)
    wait(for: [shown], timeout: 2)
    try onMain {
      let controller = try XCTUnwrap(NativeBridgeTestMessenger.forPresenter(presenter)?.bridge?.testCredentialPrompt)
      XCTAssertEqual(messenger.credentialChallenge?["purpose"] as? String, "unlock")
      XCTAssertNil(messenger.credentialChallenge?["vault"])
      XCTAssertNil(response, "Unlock cannot return an unauthenticated setup result")
      let operation = try XCTUnwrap(messenger.credentialChallenge?["operation"])
      XCTAssertEqual(messenger.secretCall("revoke", arguments: ["version": 1, "operation": operation]), .accepted)
    }
    wait(for: [replied], timeout: 3)
    let cancelled = try XCTUnwrap(response)
    XCTAssertEqual(Set(cancelled.keys), ["version", "status"])
    XCTAssertEqual(cancelled["version"] as? Int, 2)
    XCTAssertEqual(cancelled["status"] as? String, "cancelled")
  }

  func testPassiveVaultInventoryReturnsLockedStorageWithoutViewingAuthority() {
    let sessions = FaultVaultSessions(), admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(),
      admission: admission, sessions: sessions)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testInventoryObservation: {
        IOSVaultInventoryObservation(.locked, recoveryEligible: true)
      }, testSelectedWalletReady: { false })
    let messenger = NativeBridgeTestMessenger()
    onMain {
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }

    let inventory = bridgeCall(messenger, "vaultInventory", nil) as? [String: Any]
    XCTAssertEqual(Set(inventory?.keys.map { $0 } ?? []),
      ["version", "state", "profile", "recoveryEligible"])
    XCTAssertEqual(inventory?["version"] as? Int, 1)
    XCTAssertEqual(inventory?["state"] as? String, "locked")
    XCTAssertEqual(inventory?["profile"] as? String,
      "ios-keychain-device-passcode")
    XCTAssertEqual(inventory?["recoveryEligible"] as? Bool, true)
    XCTAssertNotEqual(sessions.viewingStatus(), 0,
      "Passive storage observation must not manufacture viewing authority")
  }

  func testRustBackedWalletAdditionTransferAndRecoveryClaimAreSingleUse() throws {
    let (store, _, directory) = try actualMultiWalletStore()
    defer {
      try? store.lockUntilSettled()
      try? FileManager.default.removeItem(at: directory)
    }

    XCTAssertNoThrow(try store.selectedPresentation())
    try store.beginAdditionTransfer(current: { true })
    XCTAssertThrowsError(try store.selectedPresentation(),
      "The source wallet must be retired before setup permission is published")
    XCTAssertNoThrow(try store.claimAdditionRecovery())
    XCTAssertThrowsError(try store.claimAdditionRecovery()) { error in
      XCTAssertEqual(error as? IOSVaultFailure, .cancelled,
        "The pending permission may be claimed only once")
    }
    let pin = IOSWalletPIN()
    [UInt8(6), 5, 4, 3, 2, 1].forEach { XCTAssertTrue(pin.append($0)) }
    let authorization = try store.authorizeDraftPIN(
      pin, interactiveSetup: true, current: { true })
    XCTAssertEqual(authorization.outcome, .ok,
      "Launch consumption must preserve kind-6 authority until cancellation or completion")
    try store.releasePending(authorization.continuation)
    try store.lockUntilSettled()
    XCTAssertThrowsError(try store.claimAdditionRecovery()) { error in
      XCTAssertEqual(error as? IOSVaultFailure, .cancelled,
        "Lock must revoke a claimed addition permission")
    }
  }

  func testRustBackedCancelledAdditionIssuesExactlyOneFreshClaimAndNeverOpensSource() throws {
    let (store, _, directory) = try actualMultiWalletStore()
    defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
    try store.beginAdditionTransfer(current: { true })
    let first = try store.claimAdditionRecovery()
    XCTAssertEqual(first.count, 8)
    try store.renewAdditionRecovery(first)
    XCTAssertThrowsError(try store.selectedPresentation())
    XCTAssertThrowsError(try store.renewAdditionRecovery(first))
    let second = try store.claimAdditionRecovery()
    XCTAssertNotEqual(first, second)
    XCTAssertThrowsError(try store.claimAdditionRecovery())
    XCTAssertThrowsError(try store.renewAdditionRecovery(first))
    try store.renewAdditionRecovery(second)
    let third = try store.claimAdditionRecovery()
    let pin = IOSWalletPIN()
    [UInt8(6), 5, 4, 3, 2, 1].forEach { XCTAssertTrue(pin.append($0)) }
    let authorization = try store.authorizeDraftPIN(pin, interactiveSetup: true, current: { true })
    XCTAssertEqual(authorization.outcome, .ok)
    try store.releasePending(authorization.continuation)
    try store.renewAdditionRecovery(third)
    XCTAssertThrowsError(try store.selectedPresentation())
    try store.lockUntilSettled()
    XCTAssertThrowsError(try store.claimAdditionRecovery())
    XCTAssertThrowsError(try store.renewAdditionRecovery(third))
  }

  func testPublicAdditionPaintNeverReleasesAnExistingPrivacyCover() throws {
    for covered in [false, true] {
      let (store, _, directory) = try actualMultiWalletStore()
      defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
      let admission = IOSRustAdmission()
      let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
        testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store),
        admission: admission, testPresentationSafe: { true }, testMultiWallet: store)
      let peer = NativeBridgeTestMessenger()
      peer.automaticPrivacyReady = false
      let context = try privacyWindow(bridge, peer)
      defer { onMain { context.close() } }
      awaitPrivacyTuple(peer)
      if !covered {
        onMain { XCTAssertEqual(peer.privacyReady(peer.privacyTuple!)?["status"] as? String, "released") }
      }
      var retirements = 0
      var sceneCoverInstallations = 0
      let observer = NotificationCenter.default.addObserver(forName: NativeBridge.accountDisplayRevoked,
        object: nil, queue: .main) { _ in sceneCoverInstallations += 1 }
      defer { NotificationCenter.default.removeObserver(observer) }
      onMain { peer.outbound = { call in
        if call.method == "sessionState", let fields = call.arguments as? [String: Any],
           fields["addition"] as? Bool == true { retirements += 1 }
      } }
      let response = bridgeCall(peer, "beginWalletAddition",
        ["version": 1, "publicFramePainted": true]) as? [String: Any]
      XCTAssertEqual(response?["status"] as? String, "locked")
      onMain {
        XCTAssertGreaterThan(retirements, 0)
        XCTAssertEqual(bridge.requiresPrivacyCover, covered)
        XCTAssertEqual(sceneCoverInstallations, covered ? 1 : 0,
          "SceneDelegate must not install a second plate over cleared public paint")
      }
      XCTAssertThrowsError(try store.selectedPresentation())
      XCTAssertNoThrow(try store.claimAdditionRecovery())
      XCTAssertThrowsError(try store.claimAdditionRecovery())
      onMain { bridge.willResignActive(); XCTAssertTrue(bridge.requiresPrivacyCover) }
    }
  }

  func testFullWalletAdditionPrecheckLeavesSelectedWalletOpenWithoutCover() throws {
    let (store, _, directory) = try actualMultiWalletStore()
    defer {
      try? store.lockUntilSettled()
      try? FileManager.default.removeItem(at: directory)
    }
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission,
      testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testCapacityReached: { true }, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    var retirementEvents = 0
    messenger.outbound = { call in
      if call.method == "sessionState", let fields = call.arguments as? [String: Any],
         fields["addition"] as? Bool == true { retirementEvents += 1 }
    }
    let context = try privacyWindow(bridge, messenger)
    defer { onMain { context.close() } }
    awaitPrivacyTuple(messenger)
    onMain { _ = messenger.privacyReady(messenger.privacyTuple!) }


    let response = bridgeCall(
      messenger, "beginWalletAddition", ["version": 1]) as? [String: Any]
    XCTAssertEqual(Set(response?.keys.map { $0 } ?? []), ["version", "status"])
    XCTAssertEqual(response?["status"] as? String, "full")
    XCTAssertEqual(retirementEvents, 0)
    XCTAssertNoThrow(try store.selectedPresentation(),
      "The capacity refusal must leave the current selection open")
    onMain { XCTAssertFalse(bridge.requiresPrivacyCover) }
  }

  func testBeginWalletAdditionFailureAfterTransferRevokesPermissionDirectly() throws {
    let (store, _, directory) = try actualMultiWalletStore()
    defer {
      try? store.lockUntilSettled()
      try? FileManager.default.removeItem(at: directory)
    }
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission,
      testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    bridge.testBeforeWalletAdditionTransfer = {
      do { try store.beginAdditionTransfer(current: { true }) }
      catch { XCTFail("Fixture transfer failed: \(error)") }
      DispatchQueue.main.sync {
        bridge.willResignActive()
        bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      }
    }
    defer { onMain { bridge.testBeforeWalletAdditionTransfer = nil } }
    onMain {
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }

    let response = bridgeCall(
      messenger, "beginWalletAddition", ["version": 1]) as? FlutterError
    XCTAssertEqual(response?.code, "vault_cancelled")
    XCTAssertThrowsError(try store.claimAdditionRecovery()) { error in
      XCTAssertEqual(error as? IOSVaultFailure, .cancelled,
        "A failed transfer completion must revoke command-17 authority itself")
    }
  }

  func testBeginWalletAdditionStaleSuccessRevokesPermissionDirectly() throws {
    let (store, _, directory) = try actualMultiWalletStore()
    defer {
      try? store.lockUntilSettled()
      try? FileManager.default.removeItem(at: directory)
    }
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission,
      testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    bridge.testAfterWalletAdditionTransfer = {
      DispatchQueue.main.sync {
        bridge.willResignActive()
        bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      }
    }
    defer { onMain { bridge.testAfterWalletAdditionTransfer = nil } }
    onMain {
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }

    let response = bridgeCall(
      messenger, "beginWalletAddition", ["version": 1]) as? FlutterError
    XCTAssertEqual(response?.code, "vault_inactive")
    XCTAssertThrowsError(try store.claimAdditionRecovery()) { error in
      XCTAssertEqual(error as? IOSVaultFailure, .cancelled,
        "A stale successful transfer must revoke command-17 authority before replying")
    }
  }

  func testOccupiedRecoveryLaunchWithoutAdditionPermissionStopsBeforeWords() throws {
    let (store, _, directory) = try actualMultiWalletStore()
    defer {
      try? store.lockUntilSettled()
      try? FileManager.default.removeItem(at: directory)
    }
    try store.lockUntilSettled()
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission,
      testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      presenter = UIViewController()
      window = UIWindow(windowScene: scene)
      window.rootViewController = presenter
      window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer { onMain { window.isHidden = true; previous?.makeKeyAndVisible() } }

    let response = bridgeCall(messenger, "beginSetupFlow", [
      "version": 1, "id": String(repeating: "d", count: 64), "mode": "restore",
      "profile": "ios-keychain-device-passcode",
    ])
    XCTAssertEqual((response as? FlutterError)?.code, "vault_unavailable")
    XCTAssertFalse(response is [String: Any], "Refused admission cannot fabricate an accepted generation")
    onMain {
      XCTAssertNil(presenter.presentedViewController,
        "An occupied store without command 18 must not expose recovery words")
      XCTAssertFalse(bridge.hasPhrasePresentation)
    }
  }

  func testOccupiedCreateRecoveryLaunchWithoutPermissionStopsBeforeWords() throws {
    let (store, _, directory) = try actualMultiWalletStore()
    defer {
      try? store.lockUntilSettled()
      try? FileManager.default.removeItem(at: directory)
    }
    try store.lockUntilSettled()
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission,
      testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission, testPresentationSafe: { true }, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      presenter = UIViewController()
      window = UIWindow(windowScene: scene)
      window.rootViewController = presenter
      window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer { onMain { window.isHidden = true; previous?.makeKeyAndVisible() } }

    let response = bridgeCall(messenger, "beginSetupFlow", [
      "version": 1, "id": String(repeating: "c", count: 64), "mode": "create",
      "profile": "ios-keychain-device-passcode",
    ])
    XCTAssertEqual((response as? FlutterError)?.code, "vault_unavailable")
    XCTAssertFalse(response is [String: Any], "A refused creation cannot publish a setup owner")
    XCTAssertFalse(bridge.testRecoveryAdmissionHasFault)
    let successor = try coordinator.storageGate.reserveOwner()
    successor.close()
    onMain {
      XCTAssertNil(presenter.presentedViewController,
        "Creation must enforce command 18 before exposing native credentials or words")
    }
  }

  func testClaimedRecoveryCancellationRevokesPermissionBeforeOwnerRelease() throws {
    let (store, _, directory) = try actualMultiWalletStore()
    defer {
      try? store.lockUntilSettled()
      try? FileManager.default.removeItem(at: directory)
    }
    try store.beginAdditionTransfer(current: { true })
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission,
      testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission, testPresentationSafe: { true }, testMultiWallet: store)
    defer { onMain { XCTAssertTrue(bridge.testReleaseTerminalSetupFlow()) } }
    let messenger = NativeBridgeTestMessenger()
    let done = expectation(description: "claimed recovery cancelled after revocation")
    var outcome: [String: Any]?
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      presenter = UIViewController()
      window = UIWindow(windowScene: scene)
      window.rootViewController = presenter
      window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer { onMain { window.isHidden = true; previous?.makeKeyAndVisible() } }

    let id = String(repeating: "e", count: 64)
    let begun = try XCTUnwrap(bridgeCall(messenger, "beginSetupFlow", [
      "version": 1, "id": id, "mode": "restore",
      "profile": "ios-keychain-device-passcode",
    ]) as? [String: Any])
    XCTAssertEqual(begun["phase"] as? String, "lockChoice")
    let frame: [String: Any] = ["version": 1, "id": id,
      "generation": try XCTUnwrap(begun["generation"]), "revision": 1]
    onMain {
      messenger.call("continueSetupFlow", arguments: frame.merging([
        "method": "pin", "useBiometrics": false
      ]) { _, new in new }) { outcome = $0 as? [String: Any]; done.fulfill() }
    }
    waitForWalletPIN(in: presenter)
    try onMain {
      let recovery = try XCTUnwrap(bridge.testRecoveryOwner)
      let operation = try XCTUnwrap(messenger.credentialChallenge?["operation"])
      messenger.call("cancelSetupFlow", arguments: ["version": 1, "id": id,
        "generation": begun["generation"]!]) { _ in }
      messenger.secretCall("revoke", arguments: ["version": 1, "operation": operation])
    }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(outcome?["phase"] as? String, "cancelled")
    XCTAssertFalse(bridge.testRecoveryAdmissionHasFault)
    let successor = try coordinator.storageGate.reserveOwner()
    successor.close()
    let pin = IOSWalletPIN()
    [UInt8(1), 2, 3, 4, 5, 6].forEach { XCTAssertTrue(pin.append($0)) }
    let refused = try store.perform(kind: .add, pin: pin, current: { true })
    XCTAssertEqual(refused.outcome, .stale,
      "A cancelled claimed recovery must not retain kind-6 admission")
  }

  func testInitialEmptyRecoveryPresentationStillOpensWithoutAdditionPermission() throws {
    try checkEmptyRecoveryCredentialLock(background: false)
  }

  func testRestoreInputBridgeReleasesWakeOnInactiveAndReacquiresOnlyWhileLive() throws {
    try checkEmptyRecoveryCredentialLock(background: false, inputWake: true)
  }

  func testForegroundLockFollowsBackgroundCredentialCleanup() throws {
    try checkEmptyRecoveryCredentialLock(background: true)
  }

  func testForegroundLockAfterCredentialCleanupRejectsAnotherDeparture() throws {
    try checkEmptyRecoveryCredentialLock(background: true, leavesAgain: true)
  }

  func testSetupContinueUnderTransientCoverRefusesInactiveAndKeepsTheParent() throws {
    let (store, _, directory) = try actualMultiWalletStore(installWallet: false)
    defer {
      try? store.lockUntilSettled()
      try? FileManager.default.removeItem(at: directory)
    }
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission,
      testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission, testPresentationSafe: { true }, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    var window: UIWindow!, previous: UIWindow?
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      let presenter = UIViewController()
      window = UIWindow(windowScene: scene)
      window.rootViewController = presenter
      window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer { onMain { window.isHidden = true; previous?.makeKeyAndVisible() } }

    let id = String(repeating: "d", count: 64)
    let begun = try XCTUnwrap(bridgeCall(messenger, "beginSetupFlow", [
      "version": 1, "id": id, "mode": "restore",
      "profile": "ios-keychain-device-passcode",
    ]) as? [String: Any])
    XCTAssertEqual(begun["phase"] as? String, "lockChoice")
    let identity: [String: Any] = ["version": 1, "id": id,
      "generation": try XCTUnwrap(begun["generation"])]
    // A Continue tap that reaches native after willResignActive.
    onMain { bridge.willResignActive() }
    let refused = bridgeCall(messenger, "continueSetupFlow", identity.merging([
      "revision": 1, "method": "pin", "useBiometrics": false,
    ]) { _, new in new })
    XCTAssertEqual((refused as? FlutterError)?.code, "vault_inactive",
                   "A transient-cover refusal must be distinguishable from busy")
    onMain { bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    let kept = try XCTUnwrap(bridgeCall(messenger, "readSetupFlow", identity) as? [String: Any])
    XCTAssertEqual(kept["phase"] as? String, "lockChoice")
    XCTAssertEqual((kept["revision"] as? NSNumber)?.int64Value, 1, "The parent did not advance")
    _ = bridgeCall(messenger, "cancelSetupFlow", identity)
    let retired = expectation(for: NSPredicate { _, _ in
      self.onMainValue { !bridge.testRecoveryAdmissionIsBusy }
    }, evaluatedWith: nil)
    wait(for: [retired], timeout: 8)
  }

  private func checkEmptyRecoveryCredentialLock(background: Bool, leavesAgain: Bool = false,
                                               inputWake: Bool = false) throws {
    let (store, _, directory) = try actualMultiWalletStore(installWallet: false)
    defer {
      try? store.lockUntilSettled()
      try? FileManager.default.removeItem(at: directory)
    }
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission,
      testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission, testPresentationSafe: { true }, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    let done = expectation(description: "initial empty recovery cancelled normally")
    let explicitLockDone = background || inputWake ? nil : expectation(description: "busy Lock joins exact setup cleanup")
    var outcome: [String: Any]?
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      presenter = UIViewController()
      window = UIWindow(windowScene: scene)
      window.rootViewController = presenter
      window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer { onMain { window.isHidden = true; previous?.makeKeyAndVisible() } }

    let id = String(repeating: "e", count: 64)
    let begun = try XCTUnwrap(bridgeCall(messenger, "beginSetupFlow", [
      "version": 1, "id": id, "mode": "restore",
      "profile": "ios-keychain-device-passcode",
    ]) as? [String: Any])
    XCTAssertEqual(begun["phase"] as? String, "lockChoice")
    let frame: [String: Any] = ["version": 1, "id": id,
      "generation": try XCTUnwrap(begun["generation"]), "revision": 1]
    onMain {
      messenger.call("continueSetupFlow", arguments: frame.merging([
        "method": "pin", "useBiometrics": false
      ]) { _, new in new }) { outcome = $0 as? [String: Any]; done.fulfill() }
    }
    waitForWalletPIN(in: presenter)
    if inputWake {
      let priorIdle = onMainValue { UIApplication.shared.isIdleTimerDisabled }
      XCTAssertFalse(priorIdle, "The isolated input fixture starts without an OS wake hold")
      onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: presenter) }
      let confirming = expectation(for: NSPredicate { _, _ in
        self.onMainValue { self.presentedWalletPIN(in: presenter)?.testPurpose == .confirm }
      }, evaluatedWith: presenter)
      wait(for: [confirming], timeout: 8)
      onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: presenter) }
      wait(for: [done], timeout: 12)
      XCTAssertEqual(outcome?["phase"] as? String, "restoreInput")
      let recovery = try XCTUnwrap(onMainValue { bridge.testRecoveryOwner })
      try onMain {
        let operation = String(repeating: "9", count: 64)
        let token = try recovery.beginInput(operation)
        defer { token.erase() }
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)
        bridge.willResignActive()
        XCTAssertTrue(recovery.restoreInputActive)
        XCTAssertEqual(UIApplication.shared.isIdleTimerDisabled, priorIdle,
                       "NativeBridge must release the restore hold on inactive")
        recovery.resume()
        XCTAssertEqual(UIApplication.shared.isIdleTimerDisabled, priorIdle,
                       "An inactive scene cannot reacquire the hold")
        bridge.didBecomeActive()
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)
        XCTAssertTrue(try recovery.cancelInput(operation), "The same input capability survives transient inactivity")
      }
      let identity = frame.filter { $0.key != "revision" }
      _ = bridgeCall(messenger, "cancelSetupFlow", identity)
      let retired = expectation(for: NSPredicate { _, _ in
        self.onMainValue { !bridge.testRecoveryAdmissionIsBusy }
      }, evaluatedWith: nil)
      wait(for: [retired], timeout: 8)
      onMain {
        bridge.didBecomeActive()
        XCTAssertEqual(UIApplication.shared.isIdleTimerDisabled, priorIdle,
                       "A retired restore owner cannot reacquire the hold")
      }
      return
    }
    try onMain {
      let recovery = try XCTUnwrap(bridge.testRecoveryOwner)
      if background {
        bridge.willResignActive()
        bridge.resetSensitiveState()
      } else {
        messenger.call("lockVaultWallet", arguments: ["version": 1]) { value in
          XCTAssertEqual((value as? [String: Any])?["status"] as? String, "locked")
          explicitLockDone?.fulfill()
        }
      }
    }
    wait(for: [done], timeout: 8)
    if let explicitLockDone { wait(for: [explicitLockDone], timeout: 8) }
    XCTAssertEqual(outcome?["phase"] as? String, "failed")
    if background {
      XCTAssertEqual(outcome?["code"] as? String, "vault_recovery_interrupted")
      onMain {
        bridge.didBecomeActive()
        NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      }
      let lockFinished = expectation(description: "Foreground Lock follows actual native setup cleanup")
      var lockReply: Any?
      onMain {
        XCTAssertNil(bridge.testCredentialPrompt)
        if leavesAgain { bridge.willResignActive() }
        messenger.call("lockVaultWallet", arguments: ["version": 1]) {
          lockReply = $0; lockFinished.fulfill()
        }
      }
      wait(for: [lockFinished], timeout: 3)
      if leavesAgain {
        XCTAssertEqual((lockReply as? FlutterError)?.code, "vault_busy",
          "Inactive admission refuses the request without starting another Lock")
      } else {
        XCTAssertNil((lockReply as? FlutterError)?.code,
          "Foreground Lock must report its actual receipt; pending=\(bridge.testMultiWalletBackgroundLockIsPending), flags=\(vault_session_transition(8, 0, 0).flags), owner=\(coordinator.storageGate.currentOwner != nil), observations=\(coordinator.storageGate.hasObservations), vaultBusy=\(coordinator.isBusy), presentation=\(bridge.hasPrivatePresentation)")
        XCTAssertEqual((lockReply as? [String: Any])?["status"] as? String, "locked")
      }
      XCTAssertNil(onMainValue { bridge.testCredentialPrompt })
      XCTAssertFalse(onMainValue { bridge.testMultiWalletBackgroundLockHasCleanupFault })
    }
    XCTAssertFalse(bridge.testRecoveryAdmissionHasFault)
    let successor = try coordinator.storageGate.reserveOwner()
    successor.close()
    XCTAssertEqual(store.observation().state, .empty)
  }

  func testSetupBiometricEvaluationSurvivesInactiveButActualBackgroundRetiresOwner() throws {
    try checkSetupBiometricInactive(enrollmentFailure: nil)
  }

  func testSetupBiometricCancellationWaitsForLateSuccessBeforeReleasingOwner() throws {
    try checkSetupBiometricInactive(enrollmentFailure: nil, lateSuccess: true)
  }

  func testSetupBiometricFailureBeforeForegroundKeepsOwnerUntilBackground() throws {
    try checkSetupBiometricInactive(enrollmentFailure: .cancelled)
  }

  func testSetupBiometricStorageFailureNeverContinuesToWords() throws {
    try checkSetupBiometricInactive(enrollmentFailure: .storage)
  }

  func testSetupBiometricSuccessBeforeForegroundWaitsForTheSameScene() throws {
    try checkSetupBiometricInactive(enrollmentFailure: nil, completeBeforeForeground: true)
  }

  private func checkSetupBiometricInactive(
    enrollmentFailure: IOSVaultFailure?, completeBeforeForeground: Bool = false,
    lateSuccess: Bool = false
  ) throws {
    let (store, _, directory) = try actualMultiWalletStore(installWallet: false)
    let gate = IOSVaultStorageGate()
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission,
      storageGate: gate, testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission, testPresentationSafe: { true }, testMultiWallet: store)
    bridge.testSetupBiometricPresentation = .init(
      displayName: "Face ID", systemImageName: "faceid")
    let evaluationStarted = expectation(description: "setup biometric evaluation started")
    var enrollmentReply: ((Result<IOSVaultBiometrics.PendingEnrollment, IOSVaultFailure>) -> Void)?
    bridge.testPrepareSetupBiometricEnrollment = { current, reply in
      XCTAssertTrue(current())
      enrollmentReply = reply
      evaluationStarted.fulfill()
    }
    let finished = expectation(description: "actual background retired setup")
    let callbackPendingAtCancel = enrollmentFailure == nil && !completeBeforeForeground
    let premature = callbackPendingAtCancel
      ? expectation(description: "Cancellation must join the outstanding OS enrollment reply") : nil
    premature?.isInverted = true
    var providerSettled = false
    var outcome: Result<Void, IOSVaultFailure>?
    let messenger = NativeBridgeTestMessenger()
    let setupID = String(repeating: "b", count: 64)
    var introductionSnapshot: [String: Any]?
    func observe(_ raw: Any?) {
      if enrollmentFailure == .storage, let failure = raw as? FlutterError {
        XCTAssertEqual(failure.code, "vault_storage")
        guard outcome == nil else { return }
        XCTAssertNil(introductionSnapshot, "Uncertain cleanup cannot continue to recovery words")
        outcome = .failure(.storage)
        finished.fulfill()
        return
      }
      guard let packet = raw as? [String: Any], let phase = packet["phase"] as? String else {
        XCTFail("Setup must return a public snapshot"); return
      }
      if phase == "backupIntroduction" { introductionSnapshot = packet; return }
      guard ["failed", "cancelled", "cancelledAfterBackupExhaustion", "completed"].contains(phase) else {
        XCTFail("Unexpected setup reply phase: \(phase)"); return
      }
      guard outcome == nil else { return } // Continue and cancel join the same terminal owner.
      if !providerSettled { premature?.fulfill() }
      if phase == "cancelled" { outcome = .failure(.cancelled) }
      else if phase == "cancelledAfterBackupExhaustion" { outcome = .failure(.backupExhausted) }
      else {
        switch packet["code"] as? String {
        case "vault_storage": outcome = .failure(.storage)
        case "vault_inactive": outcome = .failure(.inactive)
        case "vault_recovery_interrupted": outcome = .failure(.recoveryInterrupted)
        default: XCTFail("Unexpected terminal setup result"); outcome = .failure(.native)
        }
      }
      finished.fulfill()
    }
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      presenter = UIViewController()
      window = UIWindow(windowScene: scene)
      window.rootViewController = presenter
      window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer {
      try? store.lockUntilSettled()
      try? FileManager.default.removeItem(at: directory)
      onMain {
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKeyAndVisible()
      }
    }

    let beginReply = bridgeCall(messenger, "beginSetupFlow", ["version": 1, "id": setupID,
      "mode": "create", "profile": "ios-keychain-device-passcode"])
    let begun = try XCTUnwrap(beginReply as? [String: Any],
      "Setup admission failed: \((beginReply as? FlutterError)?.code ?? "unexpected reply")")
    let setupOwner: [String: Any] = ["version": 1, "id": setupID,
      "generation": try XCTUnwrap(begun["generation"])]
    let first = setupOwner.merging(["revision": 1]) { _, new in new }
    onMain {
      messenger.call("continueSetupFlow", arguments: first.merging([
        "method": "pin", "useBiometrics": true
      ]) { _, new in new }, completion: observe)
    }
    waitForWalletPIN(in: presenter)
    var pin = try XCTUnwrap(onMainValue { self.presentedWalletPIN(in: presenter) })
    try onMain {
      enterWalletPIN([1, 2, 3, 4, 5, 6], in: presenter)
    }
    let confirming = expectation(for: NSPredicate { _, _ in
      self.onMainValue { self.presentedWalletPIN(in: presenter)?.testPurpose == .confirm }
    }, evaluatedWith: presenter)
    wait(for: [confirming], timeout: 8)
    onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: presenter) }
    wait(for: [evaluationStarted], timeout: 8)
    pin = try XCTUnwrap(onMainValue { self.presentedWalletPIN(in: presenter) })
    let recovery = try XCTUnwrap(onMainValue { bridge.testRecoveryOwner })
    onMain {
      bridge.willResignActive()
    }
    let inactiveSettled = expectation(description: "inactive callbacks settled")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { inactiveSettled.fulfill() }
    wait(for: [inactiveSettled], timeout: 1)
    if let enrollmentFailure {
      onMain { enrollmentReply?(.failure(enrollmentFailure)) }
      let failureSettled = expectation(description: "inactive failure callback settled")
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { failureSettled.fulfill() }
      wait(for: [failureSettled], timeout: 1)
    }

    if enrollmentFailure == .storage {
      wait(for: [finished], timeout: 8)
      XCTAssertEqual(outcome?.failure, .storage)
      XCTAssertTrue(bridge.testRecoveryAdmissionHasFault)
      XCTAssertFalse(bridge.testCredentialInputIsActive)
      XCTAssertThrowsError(try gate.reserveOwner())
      onMain {
        // Stop this synthetic peer before a faulted fixture can answer queued
        // privacy messages after XCTest resets Rust for the next fixture.
        messenger.automaticPrivacyReady = false
        bridge.didBecomeActive()
      }
      XCTAssertEqual((bridgeCall(messenger, "lockVaultWallet", ["version": 1]) as? FlutterError)?.code, "vault_storage")
      XCTAssertTrue(bridge.testRecoveryAdmissionHasFault)
      XCTAssertThrowsError(try gate.reserveOwner(), "Lock cannot repair failed storage cleanup")
      onMain {
        // Consume this fixture's settled OS callback before its scene retires.
        enrollmentReply = nil
        bridge.testPrepareSetupBiometricEnrollment = nil
        bridge.willResignActive()
      }
      return
    }

    XCTAssertNil(outcome,
      "A Face ID-owned inactive interval must keep the admitted setup owner")
    var unexpectedlyReleasedOwner: IOSVaultStorageGate.Owner?
    do {
      unexpectedlyReleasedOwner = try gate.reserveOwner()
      XCTFail("Transient inactivity must not release the setup storage owner")
    } catch {}
    unexpectedlyReleasedOwner?.close()

    if completeBeforeForeground {
      onMain { enrollmentReply?(.success(.init(domainState: Data([0x41])))) }
      onMain {
        XCTAssertFalse(bridge.testCredentialInputIsActive,
          "Inactive OS completion must not rearm input or require premature visual release")
        XCTAssertFalse(bridge.testCredentialInputIsActive)
        bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
      }
      let introductionReady = expectation(for: NSPredicate { _, _ in
        self.onMainValue {
          introductionSnapshot != nil && bridge.testCredentialPrompt == nil && recovery.testPublicBackupDetached &&
            !bridge.testCredentialInputIsActive
        }
      }, evaluatedWith: presenter)
      wait(for: [introductionReady], timeout: 3)
      onMain {
        XCTAssertTrue(recovery.testHasRecoverySession)
        XCTAssertNil(presenter.presentedViewController)
        XCTAssertFalse(presenter.view.accessibilityElementsHidden)
        XCTAssertFalse(window.subviews.contains { $0.accessibilityIdentifier == "vault.native.setup_frame_cover" })
      }
    }

    onMain {
      bridge.resetSensitiveState()
      messenger.call("cancelSetupFlow", arguments: setupOwner, completion: observe)
    }
    if let premature {
      wait(for: [premature], timeout: 0.15)
      XCTAssertNil(outcome, "Revocation alone is not an OS callback/cleanup acknowledgement")
      var earlyOwner: IOSVaultStorageGate.Owner?
      do {
        earlyOwner = try gate.reserveOwner()
        XCTFail("The prior OS callback must settle before a successor can be admitted")
      } catch {}
      earlyOwner?.close()
      onMain {
        providerSettled = true
        if lateSuccess { enrollmentReply?(.success(.init(domainState: Data([0x41])))) }
        else { enrollmentReply?(.failure(.cancelled)) }
      }
    }
    wait(for: [finished], timeout: 8)
    XCTAssertTrue(outcome?.failure == .inactive || outcome?.failure == .recoveryInterrupted)
    let next = try gate.reserveOwner()
    next.close()
  }

  func testPINFirstSetupRetiresBeforeAndAfterOpeningWordScreens() throws {
    enum Stage: CaseIterable {
      case setPIN, confirmPIN, masked, revealed, quiz, quizComplete, restoreEntry
      var restores: Bool { self == .restoreEntry }
      var passesPIN: Bool { self != .setPIN && self != .confirmPIN }
    }
    // Word 24 is now the same native restoreInput owner as word 1. Its local
    // completion/retirement boundary is covered by recovery_input_screen_test.dart.
    for stage in Stage.allCases {
      for background in [false, true] {
        let (store, _, directory) = try actualMultiWalletStore(installWallet: false)
        let gate = IOSVaultStorageGate(), owner = try gate.reserveOwner()
        let worker = DispatchQueue(label: "recovery-step-retirement")
        let padReady = expectation(description: "setup credential admitted")
        let finished = expectation(description: "exact setup retirement")
        let native = RecoveryFaultNative(); native.publicDisplay = true
        var recovery: IOSRecoveryOwner!, pad: IOSCredentialPrompt!
        defer { owner.close(); try? FileManager.default.removeItem(at: directory) }
        try onMain {
          let committer = IOSMultiWalletRecoveryCommitter(store: store, storageOwner: owner, worker: worker,
            presentPIN: { purpose, feedback, method, completion in
              pad = IOSCredentialPrompt(purpose: purpose, feedback: feedback, completion: completion)
              _ = try CredentialProtocolTestClient.forPrompt(pad)
              padReady.fulfill(); return pad
            })
          recovery = IOSRecoveryOwner(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, mode: stage.restores ? .restore : .create, native: native,
            committer: committer, safe: { true }, cleanupFailure: { XCTFail("Unexpected native cleanup failure") }) { result in
              if background {
                XCTAssertTrue(result.failure == .inactive || result.failure == .recoveryInterrupted)
              } else { XCTAssertEqual(result.failure, .cancelled) }
              finished.fulfill()
            }
          recovery.configurePublicBackup(accepted: {}, transition: { _ in })
          try recovery.start()
        }
        wait(for: [padReady], timeout: 8)
        onMain {
          XCTAssertEqual(native.creates, 0)
          XCTAssertEqual(pad.testPurpose, .set)
          enterProtocolPIN(Array(1...(stage == .setPIN ? 2 : 6)), in: pad)
        }
        if stage != .setPIN {
          let confirming = expectation(for: NSPredicate { _, _ in pad.testPurpose == .confirm }, evaluatedWith: nil)
          wait(for: [confirming], timeout: 8)
          onMain { enterProtocolPIN(Array(1...(stage == .confirmPIN ? 2 : 6)), in: pad) }
        }
        if stage.passesPIN {
          let ready = expectation(for: NSPredicate { _, _ in
            self.onMainValue { recovery.testHasRecoverySession && recovery.testPublicBackupDetached }
          }, evaluatedWith: nil)
          wait(for: [ready], timeout: 8)
          try onMain {
            if [.revealed, .quiz, .quizComplete].contains(stage) {
              try recovery.continuePublicBackup(.revealWords)
              let request = IOSWordDisplayRequest(id: String(repeating: "a", count: 64), generation: 1, revision: 1)
              let packet = try recovery.wordDisplayPacket(request)
              packet.close(); recovery.retireWordDisplay()
            }
            if stage == .quiz || stage == .quizComplete {
              try recovery.continuePublicBackup(.beginQuiz)
              if stage == .quizComplete {
                for index in 0..<24 {
                  guard case .ready(let round, _) = try recovery.quizState() else { XCTFail(); return }
                  XCTAssertEqual(round, index + 1)
                  _ = try recovery.chooseQuiz(slot: 1)
                }
                guard case .confirmed = try recovery.quizState() else { XCTFail(); return }
                XCTAssertEqual(native.confirmationChecks, 24)
              }
            }
          }
        }
        onMain { if background { recovery.interrupt() } else { recovery.close() } }
        wait(for: [finished], timeout: 8)
        XCTAssertEqual(store.observation().state, .empty)
        let nextPIN = IOSWalletPIN()
        [UInt8(1), 2, 3, 4, 5, 6].forEach { XCTAssertTrue(nextPIN.append($0)) }
        defer { nextPIN.erase() }
        let next = try store.authorizeDraftPIN(nextPIN, interactiveSetup: true, current: { true })
        XCTAssertEqual(next.outcome, .ok)
        if next.outcome == .ok { try store.releasePending(next.continuation) }
      }
    }
  }

  func testWalletSelectionRetiredEventRequiresActualBackgroundAndPrecedesLockDrain() {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(admission: admission)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission)
    let messenger = NativeBridgeTestMessenger()
    let lockStarted = expectation(description: "background selection lock started")
    let lockFinished = expectation(description: "background selection lock finished")
    let allowLock = DispatchSemaphore(value: 0)
    defer { allowLock.signal() }
    let orderLock = NSLock()
    var order: [String] = []
    let record: (String) -> Void = { stage in
      orderLock.lock(); defer { orderLock.unlock() }
      order.append(stage)
    }
    let recordedOrder: () -> [String] = {
      orderLock.lock(); defer { orderLock.unlock() }
      return order
    }
    var events: [String: [String: Any]] = [:]
    messenger.outbound = { call in
      if call.method == "sessionState", let arguments = call.arguments as? [String: Any],
         arguments["selection"] as? String == "locking", let revision = arguments["revision"] as? String {
        if events[revision] == nil { record("retirement") }
        events[revision] = arguments
      }
    }
    bridge.testMultiWalletBackgroundLock = {
      record("beforeStep")
      lockStarted.fulfill()
      XCTAssertEqual(allowLock.wait(timeout: .now() + 2), .success)
    }
    bridge.testSessionLockDidClaim = { _ in record("claim") }
    bridge.testSessionLockDidStep = { result in
      XCTAssertEqual(result.status, 0)
      record("step")
    }
    bridge.testMultiWalletBackgroundLockDidFinish = { lockFinished.fulfill() }
    onMain {
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      bridge.willResignActive()
      XCTAssertTrue(events.isEmpty,
        "A native fullscreen modal must not retire the selected vault")
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      bridge.resetSensitiveState()
      bridge.resetSensitiveState()
    }
    // The lifecycle fence is asynchronous. Inspect publication with the real
    // executor held before its Rust step, rather than at callback return.
    wait(for: [lockStarted], timeout: 1)
    XCTAssertEqual(recordedOrder(), ["retirement", "claim", "beforeStep"])
    onMain {
      XCTAssertEqual(events.count, 1,
        "A duplicate background callback must not publish a second pending retirement")
      let event = events.values.first
      XCTAssertEqual(Set(event?.keys.map { $0 } ?? []), ["version", "revision", "selection", "hidden", "context", "fault", "lockFailed", "addition"])
      XCTAssertEqual(event?["version"] as? Int, 1)
      XCTAssertGreaterThan(UInt64(event?["revision"] as? String ?? "") ?? 0, 0)
    }
    allowLock.signal()
    wait(for: [lockFinished], timeout: 1)
    XCTAssertEqual(recordedOrder(), ["retirement", "claim", "beforeStep", "step"])
  }

  func testInspectionChannelGuardFailuresCarryFixedInventoryDiagnostics() {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission)
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil) }

    let inactive = bridgeCall(messenger, "vaultInspect", ["version": 2]) as? FlutterError
    XCTAssertEqual(inactive?.code, "vault_busy")
    XCTAssertEqual((inactive?.details as? [String: Any])?["phase"] as? String, "inventory")
    XCTAssertEqual((inactive?.details as? [String: Any])?["reason"] as? String, "inactive")

    onMain { bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    let invalid = bridgeCall(
      messenger, "vaultInspect", ["version": 2, "unexpected": true]) as? FlutterError
    XCTAssertEqual(invalid?.code, "invalid_argument")
    XCTAssertEqual((invalid?.details as? [String: Any])?["phase"] as? String, "inventory")
    XCTAssertEqual((invalid?.details as? [String: Any])?["reason"] as? String, "invalid-input")
  }

  func testVaultInspectV2LocksStaleSelectionBeforeFreshUnlockRestoresViewing() throws {
    let (store, _, directory) = try actualMultiWalletStore()
    defer {
      try? store.lock()
      try? FileManager.default.removeItem(at: directory)
    }
    let sessions = FaultVaultSessions(), admission = IOSRustAdmission()
    XCTAssertNoThrow(try store.selectedPresentation(),
      "The fixture must begin with a selected Root64 wallet")
    var reportActualViewing = false
    sessions.passphraseStatusOverride = {
      reportActualViewing
        ? vault_passphrase_context_status()
        : VaultPassphraseContextStateResult(status: 14, kind: 0, generation: 0)
    }
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(),
      admission: admission, sessions: sessions, testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission,
      testInventoryObservation: {
        IOSVaultInventoryObservation(.locked, recoveryEligible: true)
      }, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    try onMain {
      XCTAssertEqual(coordinator.passphraseContextKind(), .unavailable)
      let scene = try XCTUnwrap(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          .first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      presenter = UIViewController()
      window = UIWindow(windowScene: scene)
      window.rootViewController = presenter
      window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer {
      onMain {
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
      }
    }

    let replied = expectation(description: "fresh unlock restores viewing readiness")
    var response: Any?
    onMain {
      messenger.call("vaultInspect", arguments: ["version": 2]) {
        response = $0
        replied.fulfill()
      }
    }
    let shown = expectation(for: NSPredicate { _, _ in
      var visible = false
      self.onMain {
        visible = NativeBridgeTestMessenger.forPresenter(presenter)?.bridge?.testCredentialPrompt != nil
      }
      return visible
    }, evaluatedWith: presenter)
    wait(for: [shown], timeout: 2)
    XCTAssertThrowsError(try store.selectedPresentation(),
      "vaultInspect must fully lock a stale Root64 selection before fresh unlock")
    reportActualViewing = true
    onMain {
      let controller = (NativeBridgeTestMessenger.forPresenter(presenter)?.bridge?.testCredentialPrompt)!
      enterWalletPIN([1, 2, 3, 4, 5, 6], in: presenter)
    }
    wait(for: [replied], timeout: 8)

    let opened = response as? [String: Any]
    XCTAssertEqual(Set(opened?.keys.map { $0 } ?? []),
      ["version", "status", "inventory"])
    XCTAssertEqual(opened?["status"] as? String, "opened")
    XCTAssertEqual(
      (opened?["inventory"] as? [String: Any])?["state"] as? String,
      "locked")
    onMain { XCTAssertEqual(coordinator.passphraseContextKind(), .base) }
    XCTAssertNoThrow(try store.selectedPresentation())
  }

  func testProtectedKeychainDiagnosticReasonsAreFixedAndDoNotExposeStatusValues() {
    let cases: [(OSStatus, String)] = [
      (errSecUserCanceled, "cancelled"),
      (errSecAuthFailed, "auth-failed"),
      (errSecInteractionNotAllowed, "interaction-not-allowed"),
      (errSecNotAvailable, "not-available"),
      (errSecItemNotFound, "item-not-found"),
      (errSecDecode, "decode"),
      (errSecMissingEntitlement, "missing-entitlement"),
      (errSecParam, "invalid-parameter"),
      (OSStatus.min, "unexpected-keychain"),
    ]
    for (status, expected) in cases {
      XCTAssertEqual(IOSVaultFailure.keychainDiagnosticReason(status), expected)
    }
  }

  func testExpectationDistinguishesMissingCustodyAndNeverMasksProviderFailure() {
    let keychain = InventoryKeychain()
    let marker = SyntheticVaultExpectations()
    keychain.status = errSecItemNotFound
    XCTAssertEqual(IOSVaultInventory.inspect(keychain: keychain, expectations: marker), .empty)
    marker.present = true
    let missing = IOSVaultInventory.observe(keychain: keychain, expectations: marker)
    XCTAssertEqual(missing.state, .missing)
    XCTAssertEqual(missing.issue, .keychainMissing)
    keychain.status = errSecNotAvailable
    XCTAssertEqual(IOSVaultInventory.inspect(keychain: keychain, expectations: marker), .unavailable)
    let copies = keychain.copies
    marker.readFailure = .corrupt
    let corrupt = IOSVaultInventory.observe(keychain: keychain, expectations: marker)
    XCTAssertEqual(corrupt.state, .corrupt)
    XCTAssertEqual(corrupt.issue, .markerCorrupt)
    marker.readFailure = .unavailable
    let unavailable = IOSVaultInventory.observe(keychain: keychain, expectations: marker)
    XCTAssertEqual(unavailable.state, .unavailable)
    XCTAssertEqual(unavailable.issue, .markerUnavailable)
    XCTAssertEqual(keychain.copies, copies)
    XCTAssertEqual(Set(IOSVaultInventory.missing.wire.keys), ["version", "state"])
  }

  func testExpectationCommitFailureReconcilesOnlyTheAuthorizedCreation() {
    for afterWrite in [false, true] {
      let keychain = SyntheticVaultKeychain()
      let marker = SyntheticVaultExpectations()
      marker.commitFailure = !afterWrite
      marker.failAfterWrite = afterWrite
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
      onMain { coordinator.didBecomeActive() }
      create(coordinator, expected: .storage)
      XCTAssertEqual(keychain.additionMetadata.count, 1)
      XCTAssertEqual(marker.present, afterWrite)
      XCTAssertEqual(marker.pending?.state, .authorized)
      // A fresh coordinator may finish only the exact journaled transaction.
      marker.commitFailure = false
      marker.failAfterWrite = false
      let reopened = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
      onMain { reopened.didBecomeActive() }
      create(reopened, expected: .alreadyExists)
      XCTAssertEqual(keychain.additionMetadata.count, 1)
      XCTAssertTrue(marker.present)
      XCTAssertNil(marker.pending)
      XCTAssertNil(export(reopened, expected: .unavailable))
    }
  }

  func testCreationJournalReconciliationPreservesAmbiguousStates() throws {
    func journal(_ state: IOSVaultPendingCreationState, _ network: IOSVaultNetwork = .selected) throws
      -> IOSVaultPendingCreation {
      try IOSVaultPendingCreation(state: state, network: network,
        transactionId: Data([7] + Array(repeating: 0, count: IOSVaultPendingCreation.transactionBytes - 1)))
    }

    do {
      let marker = SyntheticVaultExpectations(); marker.pending = try journal(.prepared)
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: marker)
      XCTAssertFalse(coordinator.hasCleanupFault); XCTAssertNil(marker.pending); XCTAssertFalse(marker.present)
    }
    do {
      let marker = SyntheticVaultExpectations(); marker.pending = try journal(.authorized)
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: marker)
      XCTAssertFalse(coordinator.hasCleanupFault); XCTAssertNil(marker.pending); XCTAssertFalse(marker.present)
    }
    do {
      let keychain = SyntheticVaultKeychain(), marker = SyntheticVaultExpectations()
      let original = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
      onMain { original.didBecomeActive() }
      marker.commitFailure = true
      create(original, expected: .storage)
      marker.commitFailure = false
      let reopened = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
      XCTAssertFalse(reopened.hasCleanupFault); XCTAssertTrue(marker.present); XCTAssertNil(marker.pending)
    }
    do {
      let keychain = SyntheticVaultKeychain(), marker = SyntheticVaultExpectations()
      let original = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
      onMain { original.didBecomeActive() }
      marker.commitFailure = true
      create(original, expected: .storage)
      marker.commitFailure = false
      marker.pending = try journal(.prepared)
      let reopened = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
      XCTAssertTrue(reopened.hasCleanupFault)
      XCTAssertNotNil(marker.pending)
      XCTAssertFalse(marker.present)
    }
    XCTAssertThrowsError(try journal(.authorized, .testnet)) {
      XCTAssertEqual($0 as? IOSVaultFailure, .corrupt)
    }
  }

  func testCreationJournalRestoresExactIdentityAsLockedPendingBootstrap() throws {
    let keychain = NetworkVaultKeychain(), marker = SyntheticVaultExpectations()
    let identity = IOSVaultIdentity.bound
    keychain.seed(identity, CurrentCustodyFixture.mainnetRecord)
    keychain.inventoryStatus[NetworkVaultKeychain.key(identity)] = errSecInteractionNotAllowed
    marker.pending = try IOSVaultPendingCreation(state: .authorized, network: .selected,
      transactionId: Data([11] + Array(repeating: 0, count: IOSVaultPendingCreation.transactionBytes - 1)))
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
    XCTAssertFalse(coordinator.hasCleanupFault)
    XCTAssertTrue(marker.present)
    XCTAssertNil(marker.pending)
    let observed = IOSVaultInventory.observe(keychain: keychain, expectations: marker)
    XCTAssertEqual(observed.state, .locked)
    XCTAssertNil(observed.issue)
    XCTAssertTrue(observed.recoveryEligible)
  }

  func testMarkerlessSelectedItemWithoutJournalIsNeverOpenedOrDeleted() {
    let keychain = NetworkVaultKeychain(), marker = SyntheticVaultExpectations()
    let identity = IOSVaultIdentity.bound
    keychain.seed(identity, CurrentCustodyFixture.mainnetRecord)
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
    XCTAssertFalse(coordinator.hasCleanupFault)
    XCTAssertFalse(marker.present)
    XCTAssertNil(marker.pending)
    XCTAssertEqual(keychain.data(identity), CurrentCustodyFixture.mainnetRecord)
    let observed = IOSVaultInventory.observe(keychain: keychain, expectations: marker)
    XCTAssertEqual(observed.state, .inconsistent)
    XCTAssertEqual(observed.issue, .markerMissing)
  }

  func testBadOrDisappearingExpectationPreventsProtectedUseAndNeverRepairsIt() throws {
    do {
      let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(
        sessions: FaultVaultSessions())
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
      let setupReads = keychain.readPolicies.count
      let document = directory.appendingPathComponent("wallets.bin")
      XCTAssertEqual(chmod(document.path, 0o644), 0)
      XCTAssertNil(revealPhrase(coordinator, expected: .custodyCorrupt))
      XCTAssertEqual(keychain.readPolicies.count, setupReads,
        "Malformed document metadata must fail before Root64 authentication")
      onMain {
        XCTAssertEqual(
          coordinator.classifyInventory(IOSVaultInventoryObservation(.locked)).failure,
          .unavailable)
      }
      XCTAssertEqual(vault_custody_round_scan_begin().status, 14,
        "A corrupt selected-wallet document must invalidate the process viewing state")
      XCTAssertEqual(chmod(document.path, 0o600), 0)
    }

    do {
      let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(
        sessions: FaultVaultSessions())
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
      let setupReads = keychain.readPolicies.count
      let document = directory.appendingPathComponent("wallets.bin")
      let heldDocument = directory.appendingPathComponent("wallets.held")
      try FileManager.default.moveItem(at: document, to: heldDocument)
      XCTAssertNil(revealPhrase(coordinator, expected: .custodyMissing))
      XCTAssertEqual(keychain.readPolicies.count, setupReads,
        "Missing current document must fail before Root64 authentication")
      try FileManager.default.moveItem(at: heldDocument, to: document)
    }

    do {
      let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(
        sessions: FaultVaultSessions())
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
      let setupReads = keychain.readPolicies.count
      keychain.onCopy = {
        keychain.onCopy = nil
        keychain.replaceSyntheticRecord(nil)
      }
      XCTAssertNil(revealPhrase(coordinator, expected: .custodyMissing),
        "C2 may authenticate the original Root64, but the protected read must reject its disappearance")
      XCTAssertNil(revealPhrase(coordinator, expected: .cancelled),
        "The first missing-Root failure invalidates viewing before another phrase owner can begin")
      XCTAssertEqual(keychain.readPolicies.count, setupReads + 2)
      XCTAssertNil(keychain.syntheticRecord(),
        "A disappearing Root64 must not be silently repaired")
    }
  }

  func testExpectationCodecRejectsEveryExpandedOrAlteredField() throws {
    for network in [IOSVaultNetwork.mainnet] {
      let bytes = IOSVaultExpectationCodec.encode(network)
      XCTAssertEqual(bytes, Data([83, 69, 65, 76, 69, 88, 80, 0, 0, 2, 3, UInt8(network.rawValue), 0, 0, 0, 0]))
      XCTAssertEqual(try IOSVaultExpectationCodec.decode(bytes), .bound(network))
      for index in bytes.indices {
        var altered = bytes
        altered[index] ^= 1
        XCTAssertThrowsError(try IOSVaultExpectationCodec.validate(altered)) {
          XCTAssertEqual($0 as? IOSVaultFailure, .corrupt)
        }
      }
    }
    XCTAssertThrowsError(try IOSVaultExpectationCodec.decode(IOSVaultExpectationCodec.encode(.testnet)))
    let obsolete = Data([83, 69, 65, 76, 69, 88, 80, 0, 0, 1, 3, 0, 0, 0, 0, 0])
    XCTAssertThrowsError(try IOSVaultExpectationCodec.decode(obsolete))
    for length in [0, 15, 17, 32] {
      XCTAssertThrowsError(try IOSVaultExpectationCodec.validate(Data(repeating: 0, count: length)))
    }
  }

  func testCreationJournalCodecBindsStateNetworkTransactionAndDigest() throws {
    for network in [IOSVaultNetwork.mainnet] {
      for state in [IOSVaultPendingCreationState.prepared, .authorized] {
        let value = try IOSVaultPendingCreation(state: state, network: network,
          transactionId: Data([UInt8(network.rawValue), state.rawValue] +
            Array(repeating: 9, count: IOSVaultPendingCreation.transactionBytes - 2)))
        let encoded = IOSVaultPendingCreationCodec.encode(value)
        XCTAssertEqual(encoded.count, IOSVaultPendingCreationCodec.bytes)
        XCTAssertEqual(try IOSVaultPendingCreationCodec.decode(encoded), value)
        for index in encoded.indices {
          var altered = encoded; altered[index] ^= 1
          XCTAssertThrowsError(try IOSVaultPendingCreationCodec.decode(altered)) {
            XCTAssertEqual($0 as? IOSVaultFailure, .corrupt)
          }
        }
      }
    }
    XCTAssertThrowsError(try IOSVaultPendingCreation(state: .prepared, network: .testnet,
      transactionId: Data(repeating: 9, count: IOSVaultPendingCreation.transactionBytes)))
    XCTAssertThrowsError(try IOSVaultPendingCreation(state: .prepared, network: .mainnet,
      transactionId: Data(repeating: 0, count: IOSVaultPendingCreation.transactionBytes)))
  }

  func testFileCreationJournalPublishesTransitionsAndBlocksRemovalUntilDeleted() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("vault", isDirectory: true)
    let protection = SyntheticVaultFileProtection()
    let marker = IOSFileVaultExpectations(testDirectory: directory, testProtection: protection)
    let prepared = try marker.prepareCreation(.selected)
    XCTAssertEqual(try marker.readPendingCreation(), prepared)
    XCTAssertThrowsError(try marker.prepareRemoval()) { XCTAssertEqual($0 as? IOSVaultFailure, .storage) }
    let authorized = try marker.authorizeCreation(prepared)
    XCTAssertEqual(authorized.state, .authorized)
    XCTAssertEqual(try marker.recoverCreationJournal(), authorized)
    let path = directory.appendingPathComponent("vault.creation.pending")
    XCTAssertEqual(try path.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    XCTAssertNoThrow(try protection.verify(path))
    XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: path.path)[.posixPermissions] as? NSNumber)?.intValue,
                   0o600)
    try marker.deleteCreation(authorized)
    XCTAssertNil(try marker.readPendingCreation())
    XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
  }

  func testFileCreationJournalPreservesMalformedAndForeignTemporaryState() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("vault", isDirectory: true)
    let protection = SyntheticVaultFileProtection()
    let marker = IOSFileVaultExpectations(testDirectory: directory, testProtection: protection)
    let prepared = try marker.prepareCreation(.selected)
    let pending = directory.appendingPathComponent("vault.creation.pending")
    var corrupt = try Data(contentsOf: pending); corrupt[corrupt.startIndex] ^= 1
    try corrupt.write(to: pending)
    try protection.apply(pending)
    XCTAssertThrowsError(try marker.recoverCreationJournal())
    XCTAssertTrue(FileManager.default.fileExists(atPath: pending.path))
    try IOSVaultPendingCreationCodec.encode(prepared).write(to: pending)
    try protection.apply(pending)
    let foreign = directory.appendingPathComponent(".creation-foreign.prepare.tmp")
    try Data([1]).write(to: foreign)
    XCTAssertEqual(chmod(foreign.path, 0o600), 0)
    try protection.apply(foreign)
    XCTAssertThrowsError(try marker.recoverCreationJournal())
    XCTAssertTrue(FileManager.default.fileExists(atPath: foreign.path))
    XCTAssertEqual(try marker.readPendingCreation(), prepared)
  }

  func testFileCreationJournalRecoversExactInterruptedPublications() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("vault", isDirectory: true)
    let protection = SyntheticVaultFileProtection()
    let marker = IOSFileVaultExpectations(testDirectory: directory, testProtection: protection)
    let prepared = try marker.prepareCreation(.selected)
    try marker.deleteCreation(prepared)
    let id = prepared.transactionId.map { String(format: "%02x", $0) }.joined()
    let prepareTemporary = directory.appendingPathComponent(".creation-\(id).prepare.tmp")
    try IOSVaultPendingCreationCodec.encode(prepared).write(to: prepareTemporary)
    XCTAssertEqual(chmod(prepareTemporary.path, 0o600), 0)
    try protection.apply(prepareTemporary)
    // The prepare file did not reach its fixed-name publication point, so it
    // cannot precede a Keychain mutation and is safely retired on restart.
    XCTAssertNil(try marker.recoverCreationJournal())
    XCTAssertFalse(FileManager.default.fileExists(atPath: prepareTemporary.path))

    let published = try marker.prepareCreation(.selected)
    XCTAssertEqual(published.state, .prepared)

    let publishedId = published.transactionId.map { String(format: "%02x", $0) }.joined()
    let authorized = try IOSVaultPendingCreation(state: .authorized, network: published.network,
      transactionId: published.transactionId)
    let authorizeTemporary = directory.appendingPathComponent(".creation-\(publishedId).authorize.tmp")
    try IOSVaultPendingCreationCodec.encode(authorized).write(to: authorizeTemporary)
    XCTAssertEqual(chmod(authorizeTemporary.path, 0o600), 0)
    try protection.apply(authorizeTemporary)
    var excluded = authorizeTemporary
    var exclusion = URLResourceValues(); exclusion.isExcludedFromBackup = true
    try excluded.setResourceValues(exclusion)
    XCTAssertEqual(try marker.recoverCreationJournal(), authorized)
    XCTAssertFalse(FileManager.default.fileExists(atPath: authorizeTemporary.path))
    XCTAssertEqual(try marker.readPendingCreation(), authorized)
  }

  func testFileCreationJournalRetiresBoundedPreKeyWriteCuts() throws {
    let variants = [Data(), Data([1, 2, 3]), Data(repeating: 0xa5, count: IOSVaultPendingCreationCodec.bytes)]
    for bytes in variants {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let directory = root.appendingPathComponent("vault", isDirectory: true)
      let marker = IOSFileVaultExpectations(testDirectory: directory,
        testProtection: SyntheticVaultFileProtection())
      let prepared = try marker.prepareCreation(.selected)
      try marker.deleteCreation(prepared)
      let id = prepared.transactionId.map { String(format: "%02x", $0) }.joined()
      let temporary = directory.appendingPathComponent(".creation-\(id).prepare.tmp")
      XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: bytes,
        attributes: [.posixPermissions: 0o600]))
      // Deliberately do not apply child protection: this models interruption
      // immediately after exclusive inode creation. The protected parent and
      // safe held inode still prove that no journal publication occurred.
      XCTAssertNil(try marker.recoverCreationJournal())
      XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
      XCTAssertNil(try marker.readPendingCreation())
      XCTAssertNil(try marker.readForm())
    }
  }

  func testFileCreationJournalRetiresPartialAuthorizationBeforeSwap() throws {
    for bytes in [Data(), Data([4, 5]), Data(repeating: 0x5a, count: IOSVaultPendingCreationCodec.bytes)] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let directory = root.appendingPathComponent("vault", isDirectory: true)
      let marker = IOSFileVaultExpectations(testDirectory: directory,
        testProtection: SyntheticVaultFileProtection())
      let prepared = try marker.prepareCreation(.selected)
      let id = prepared.transactionId.map { String(format: "%02x", $0) }.joined()
      let temporary = directory.appendingPathComponent(".creation-\(id).authorize.tmp")
      XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: bytes,
        attributes: [.posixPermissions: 0o600]))
      XCTAssertEqual(try marker.recoverCreationJournal(), prepared)
      XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
      XCTAssertEqual(try marker.readPendingCreation(), prepared)
      XCTAssertNil(try marker.readForm())
    }
  }

  func testCoordinatorRestartConvergesPreKeyWriteCutsWithoutCreatingCustody() throws {
    for authorizeCut in [false, true] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let directory = root.appendingPathComponent("vault", isDirectory: true)
      let marker = IOSFileVaultExpectations(testDirectory: directory,
        testProtection: SyntheticVaultFileProtection())
      let prepared = try marker.prepareCreation(.selected)
      if !authorizeCut { try marker.deleteCreation(prepared) }
      let id = prepared.transactionId.map { String(format: "%02x", $0) }.joined()
      let kind = authorizeCut ? "authorize" : "prepare"
      let temporary = directory.appendingPathComponent(".creation-\(id).\(kind).tmp")
      XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: Data([1]),
        attributes: [.posixPermissions: 0o600]))
      let keychain = SyntheticVaultKeychain()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
      XCTAssertFalse(coordinator.hasCleanupFault)
      XCTAssertTrue(keychain.additionMetadata.isEmpty)
      XCTAssertNil(try marker.readPendingCreation())
      XCTAssertNil(try marker.readForm())
      XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
    }
  }

  func testFileCreationJournalRequiresExactPostSwapResidue() throws {
    for validResidue in [true, false] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let directory = root.appendingPathComponent("vault", isDirectory: true)
      let protection = SyntheticVaultFileProtection()
      let marker = IOSFileVaultExpectations(testDirectory: directory, testProtection: protection)
      let prepared = try marker.prepareCreation(.selected)
      let authorized = try marker.authorizeCreation(prepared)
      let id = prepared.transactionId.map { String(format: "%02x", $0) }.joined()
      let temporary = directory.appendingPathComponent(".creation-\(id).authorize.tmp")
      let bytes = validResidue ? IOSVaultPendingCreationCodec.encode(prepared) : Data(repeating: 7,
        count: IOSVaultPendingCreationCodec.bytes)
      XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: bytes,
        attributes: [.posixPermissions: 0o600]))
      try protection.apply(temporary)
      var excluded = temporary
      var exclusion = URLResourceValues(); exclusion.isExcludedFromBackup = true
      try excluded.setResourceValues(exclusion)
      if validResidue {
        XCTAssertEqual(try marker.recoverCreationJournal(), authorized)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
      } else {
        XCTAssertThrowsError(try marker.recoverCreationJournal())
        XCTAssertTrue(FileManager.default.fileExists(atPath: temporary.path))
      }
      XCTAssertEqual(try marker.readPendingCreation(), authorized)
      XCTAssertNil(try marker.readForm())
    }
  }

  func testFileCreationJournalPreservesUnsafeAndAmbiguousPreKeyFiles() throws {
    enum UnsafeVariant { case symlink, hardlink, publicMode, oversized, multiple, foreign, zeroId }
    for variant in [UnsafeVariant.symlink, .hardlink, .publicMode, .oversized, .multiple, .foreign, .zeroId] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let directory = root.appendingPathComponent("vault", isDirectory: true)
      let protection = SyntheticVaultFileProtection()
      let marker = IOSFileVaultExpectations(testDirectory: directory, testProtection: protection)
      let prepared = try marker.prepareCreation(.selected)
      try marker.deleteCreation(prepared)
      let id = prepared.transactionId.map { String(format: "%02x", $0) }.joined()
      var temporary = directory.appendingPathComponent(".creation-\(id).prepare.tmp")
      switch variant {
      case .symlink:
        try FileManager.default.createSymbolicLink(at: temporary,
          withDestinationURL: directory.appendingPathComponent("missing"))
      case .hardlink:
        let source = directory.appendingPathComponent("source")
        XCTAssertTrue(FileManager.default.createFile(atPath: source.path, contents: Data(),
          attributes: [.posixPermissions: 0o600]))
        XCTAssertEqual(link(source.path, temporary.path), 0)
      case .publicMode:
        XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: Data(),
          attributes: [.posixPermissions: 0o644]))
      case .oversized:
        XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path,
          contents: Data(repeating: 1, count: IOSVaultPendingCreationCodec.bytes + 1),
          attributes: [.posixPermissions: 0o600]))
      case .multiple:
        XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: Data(),
          attributes: [.posixPermissions: 0o600]))
        let other = directory.appendingPathComponent(".creation-\(String(repeating: "1", count: 64)).prepare.tmp")
        XCTAssertTrue(FileManager.default.createFile(atPath: other.path, contents: Data(),
          attributes: [.posixPermissions: 0o600]))
      case .foreign:
        temporary = directory.appendingPathComponent(".creation-foreign.prepare.tmp")
        XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: Data(),
          attributes: [.posixPermissions: 0o600]))
      case .zeroId:
        temporary = directory.appendingPathComponent(".creation-\(String(repeating: "0", count: 64)).prepare.tmp")
        XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: Data(),
          attributes: [.posixPermissions: 0o600]))
      }
      XCTAssertThrowsError(try marker.recoverCreationJournal())
      var preserved = stat()
      XCTAssertEqual(lstat(temporary.path, &preserved), 0)
      XCTAssertNil(try marker.readPendingCreation())
      XCTAssertNil(try marker.readForm())
    }
  }

  func testFileCreationJournalPreservesPreKeyFileWhenParentMetadataFails() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("vault", isDirectory: true)
    let marker = IOSFileVaultExpectations(testDirectory: directory,
      testProtection: SyntheticVaultFileProtection())
    let prepared = try marker.prepareCreation(.selected)
    try marker.deleteCreation(prepared)
    let id = prepared.transactionId.map { String(format: "%02x", $0) }.joined()
    let temporary = directory.appendingPathComponent(".creation-\(id).prepare.tmp")
    XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: Data(),
      attributes: [.posixPermissions: 0o600]))
    XCTAssertEqual(chmod(directory.path, 0o755), 0)
    XCTAssertThrowsError(try marker.recoverCreationJournal())
    XCTAssertTrue(FileManager.default.fileExists(atPath: temporary.path))
  }

  func testFileCreationJournalRetiresBoundedMarkerWriteCutsOnlyForAuthorizedCreation() throws {
    for bytes in [Data(), Data([8, 9]), Data(repeating: 0xcc, count: IOSVaultExpectationCodec.bytes)] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let directory = root.appendingPathComponent("vault", isDirectory: true)
      let marker = IOSFileVaultExpectations(testDirectory: directory,
        testProtection: SyntheticVaultFileProtection())
      let prepared = try marker.prepareCreation(.selected)
      let authorized = try marker.authorizeCreation(prepared)
      let temporary = directory.appendingPathComponent(".creation-marker-\(UUID().uuidString).tmp")
      XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: bytes,
        attributes: [.posixPermissions: 0o600]))
      XCTAssertEqual(try marker.recoverCreationJournal(), authorized)
      XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
      XCTAssertEqual(try marker.readPendingCreation(), authorized)
      XCTAssertNil(try marker.readForm())
    }
  }

  func testFileCreationJournalPreservesUnsafeOrUnboundMarkerTemporary() throws {
    for authorized in [false, true] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let directory = root.appendingPathComponent("vault", isDirectory: true)
      let marker = IOSFileVaultExpectations(testDirectory: directory,
        testProtection: SyntheticVaultFileProtection())
      let prepared = try marker.prepareCreation(.selected)
      if authorized { _ = try marker.authorizeCreation(prepared) }
      let temporary = directory.appendingPathComponent(".creation-marker-\(UUID().uuidString).tmp")
      XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: Data(),
        attributes: [.posixPermissions: authorized ? 0o644 : 0o600]))
      XCTAssertThrowsError(try marker.recoverCreationJournal())
      XCTAssertTrue(FileManager.default.fileExists(atPath: temporary.path))
      XCTAssertEqual(try marker.readPendingCreation()?.state, authorized ? .authorized : .prepared)
      XCTAssertNil(try marker.readForm())
    }

    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("vault", isDirectory: true)
    let marker = IOSFileVaultExpectations(testDirectory: directory,
      testProtection: SyntheticVaultFileProtection())
    let prepared = try marker.prepareCreation(.selected)
    _ = try marker.authorizeCreation(prepared)
    let foreign = directory.appendingPathComponent(".creation-marker-foreign.tmp")
    XCTAssertTrue(FileManager.default.createFile(atPath: foreign.path, contents: Data(),
      attributes: [.posixPermissions: 0o600]))
    XCTAssertThrowsError(try marker.recoverCreationJournal())
    XCTAssertTrue(FileManager.default.fileExists(atPath: foreign.path))
  }

  func testProductionFileExpectationNeverSubstitutesMissingSystemProtection() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = IOSFileVaultExpectations(directory: root.appendingPathComponent("vault", isDirectory: true))
    do {
      try marker.commitNew()
      XCTAssertTrue(try marker.read())
      let attributes = try FileManager.default.attributesOfItem(atPath: marker.directory.path)
      let protection = (attributes[.protectionKey] as? FileProtectionType)?.rawValue ?? (attributes[.protectionKey] as? String)
      XCTAssertEqual(protection, FileProtectionType.complete.rawValue)
    } catch {
      let attributes = try FileManager.default.attributesOfItem(atPath: marker.directory.path)
      let protection = (attributes[.protectionKey] as? FileProtectionType)?.rawValue ?? (attributes[.protectionKey] as? String)
      XCTAssertNotEqual(protection, FileProtectionType.complete.rawValue)
      XCTAssertEqual(error as? IOSVaultFailure, .storage)
      XCTAssertThrowsError(try marker.read()) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
      XCTAssertFalse(FileManager.default.fileExists(atPath: marker.directory.appendingPathComponent("vault.expected").path))
    }
  }

  func testFileExpectationPersistsPrivatelyAndInspectionNeverCreatesOrReplacesIt() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("vault", isDirectory: true)
    let protection = SyntheticVaultFileProtection()
    let marker = IOSFileVaultExpectations(testDirectory: directory, testProtection: protection)
    XCTAssertFalse(try marker.read())
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    try marker.commitNew()
    let path = directory.appendingPathComponent("vault.expected")
    let bytes = try Data(contentsOf: path)
    let modified = try FileManager.default.attributesOfItem(atPath: path.path)[.modificationDate] as! Date
    XCTAssertTrue(try IOSFileVaultExpectations(testDirectory: directory, testProtection: protection).read())
    XCTAssertEqual(try Data(contentsOf: path), IOSVaultExpectationCodec.encode(.selected))
    XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path.path)[.modificationDate] as? Date, modified)
    XCTAssertThrowsError(try marker.commitNew())
    XCTAssertEqual(try Data(contentsOf: path), bytes)
    for url in [directory, path] {
      XCTAssertEqual(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
      XCTAssertNoThrow(try protection.verify(url))
      try protection.remove(url)
      XCTAssertThrowsError(try marker.read()) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
      try protection.apply(url)
      var altered = url
      var values = URLResourceValues()
      values.isExcludedFromBackup = false
      try altered.setResourceValues(values)
      XCTAssertThrowsError(try marker.read()) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
      values.isExcludedFromBackup = true
      try altered.setResourceValues(values)
    }
    // Malformed contents, relaxed permissions and links stay failed closed.
    XCTAssertEqual(chmod(directory.path, 0o755), 0)
    XCTAssertThrowsError(try marker.read()) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
    XCTAssertEqual(chmod(directory.path, 0o700), 0)
    try Data(repeating: 0, count: 16).write(to: path)
    XCTAssertThrowsError(try marker.read()) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
    try bytes.write(to: path)
    XCTAssertEqual(chmod(path.path, 0o644), 0)
    XCTAssertThrowsError(try marker.read()) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
    XCTAssertEqual(chmod(path.path, 0o600), 0)
    let alias = directory.appendingPathComponent("alias")
    XCTAssertEqual(link(path.path, alias.path), 0)
    XCTAssertThrowsError(try marker.read()) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
    XCTAssertEqual(unlink(alias.path), 0)
    XCTAssertEqual(unlink(path.path), 0)
    XCTAssertEqual(symlink(alias.path, path.path), 0)
    XCTAssertThrowsError(try marker.read()) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
    XCTAssertEqual(unlink(path.path), 0)
    XCTAssertEqual(mkfifo(path.path, 0o600), 0)
    XCTAssertThrowsError(try marker.read()) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
  }

  func testCustodyWireCodesAreDistinctFromDraftAndOperationFailures() {
    XCTAssertEqual(IOSVaultFailure.custodyMissing.channelCode, "vault_custody_missing")
    XCTAssertEqual(IOSVaultFailure.custodyCorrupt.channelCode, "vault_custody_corrupt")
    XCTAssertEqual(IOSVaultFailure.corrupt.channelCode, "vault_corrupt")
    XCTAssertEqual(IOSVaultFailure.native.channelCode, "vault_native")
    XCTAssertEqual(IOSVaultFailure.alreadyExists.channelCode, "vault_already_exists")
    XCTAssertEqual(IOSVaultFailure.resourceLimit.channelCode, "vault_resource_limit")
    XCTAssertEqual(IOSVaultFailure.unsupportedAddress.channelCode, "vault_unsupported_address")
    XCTAssertEqual(IOSVaultFailure.externalSaplingRecipient.channelCode, "vault_external_sapling_recipient")
    XCTAssertEqual(
      IOSVaultFailure.consensusBranchExpiry.channelCode,
      "vault_consensus_branch_expiry"
    )
  }

  func testMissingFreshCustodyInvalidatesProcessView() {
    let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
    do { fixture = try actualMultiWalletCoordinator(sessions: FaultVaultSessions()) }
    catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); return }
    let (coordinator, keychain, directory) = fixture
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    keychain.replaceSyntheticRecord(nil)
    XCTAssertNil(revealPhrase(coordinator, expected: .custodyMissing))
    onMain {
      XCTAssertEqual(
        coordinator.classifyInventory(IOSVaultInventoryObservation(.locked)).failure,
        .unavailable)
    }
    XCTAssertEqual(vault_custody_round_scan_begin().status, 14)
  }

  func testBridgePhraseAuthorizationRequiresObservedOneUseConsumeWithoutNativeRenderer() throws {
    let context = try preparedBridgePhrase()
    defer { closeBridgePhrase(context) }
    authenticateWordDisplay(context)
    XCTAssertEqual(context.sessions.phraseWrites, 0)
    var rejected: Any?
    onMain {
      context.messenger.wordCall("wordDisplay.phrase.consume", arguments: ["version": 1, "id": context.id]) { rejected = $0 }
    }
    XCTAssertEqual((rejected as? [String: Any])?["code"] as? String, "staleRead")
    XCTAssertEqual(context.sessions.phraseWrites, 0)
    let terminal = expectation(description: "exact read closes after drain")
    readWordDisplay(context.messenger, id: context.id) {
      XCTAssertEqual($0["reason"] as? String, "closed")
      XCTAssertEqual($0["cleanup"] as? String, "settled")
      terminal.fulfill()
    }
    XCTAssertEqual(context.sessions.phraseWrites, 1)
    onMain { XCTAssertNil(context.presenter.presentedViewController) }
    XCTAssertEqual((bridgeCall(context.messenger, "cancelPhraseView", ["version": 1, "id": context.id]) as? [String: Any])?["status"] as? String, "closed")
    wait(for: [terminal], timeout: 8)
    XCTAssertFalse(context.coordinator.isBusy)
    XCTAssertEqual(context.sessions.cancellations, 1)
  }

  func testPhraseAuthorizationWaitsForExistingGlobalReadyWithoutFreshCredentialOrRead() throws {
    let context = try preparedBridgePhrase()
    defer { closeBridgePhrase(context) }
    let authorized = expectation(description: "same authorization resumes after global Ready")
    let compared = expectation(description: "original credential comparison completed")
    var returned = false
    onMain {
      context.messenger.automaticPrivacyReady = false
      context.bridge.resumeCredentialVisualProtectionIfSafe()
      context.messenger.call("launchPhraseView", arguments: ["version": 1, "id": context.id]) { value in
        XCTAssertEqual((value as? [String: Any])?["status"] as? String, "readAuthorized")
        returned = true; authorized.fulfill()
      }
    }
    waitForWalletPIN(in: context.presenter)
    context.keychain.onCopy = { compared.fulfill() }
    onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: context.presenter) }
    wait(for: [compared], timeout: 8)
    let settledPrompt = expectation(for: NSPredicate { _, _ in
      self.onMainValue { context.bridge.testCredentialPrompt == nil }
    }, evaluatedWith: nil)
    wait(for: [settledPrompt], timeout: 8)
    context.keychain.onCopy = nil
    let reads = context.keychain.readPolicies.count
    onMain {
      XCTAssertFalse(returned)
      XCTAssertEqual(context.sessions.phraseWrites, 0)
      var denied: Any?
      context.messenger.wordCall("wordDisplay.phrase.awaitTerminal", arguments: ["version": 1, "id": context.id]) { denied = $0 }
      XCTAssertEqual((denied as? [String: Any])?["code"] as? String, "inactive")
      let tuple = context.messenger.privacyTuple!
      XCTAssertEqual(context.messenger.privacyReady(tuple)?["status"] as? String, "released")
    }
    wait(for: [authorized], timeout: 8)
    XCTAssertEqual(context.keychain.readPolicies.count, reads)
    let ended = expectation(description: "same granted purpose closes normally")
    readWordDisplay(context.messenger, id: context.id) { _ in ended.fulfill() }
    _ = bridgeCall(context.messenger, "cancelPhraseView", ["version": 1, "id": context.id])
    wait(for: [ended], timeout: 8)
  }

  func testBridgePhrasePINBackReturnsNormalUserCancellation() throws {
    let context = try preparedBridgePhrase()
    defer { closeBridgePhrase(context) }
    let replied = expectation(description: "native PIN Back returns normal user cancellation")
    var response: Any?
    let setupReads = context.keychain.readPolicies.count
    onMain {
      context.messenger.call(
        "launchPhraseView", arguments: ["version": 1, "id": context.id]
      ) {
        response = $0
        replied.fulfill()
      }
    }
    waitForWalletPIN(in: context.presenter)
    onMain {
      let controller = presentedWalletPIN(in: context.presenter)!
      XCTAssertEqual(requestCredentialBack(controller), .accepted)
    }
    wait(for: [replied], timeout: 8)
    let cancelled = response as? [String: Any]
    XCTAssertEqual(Set(cancelled?.keys.map { $0 } ?? []), ["version", "id", "status"])
    XCTAssertEqual(cancelled?["version"] as? Int, 1)
    XCTAssertEqual(cancelled?["id"] as? String, context.id)
    XCTAssertEqual(cancelled?["status"] as? String, "cancelled")
    XCTAssertFalse(context.bridge.hasPhrasePresentation)
    XCTAssertFalse(context.coordinator.isBusy)
    XCTAssertEqual(context.sessions.phraseWrites, 0)
    XCTAssertEqual(context.sessions.cancellations, 1)
    XCTAssertEqual(context.keychain.readPolicies.count, setupReads,
      "Back before PIN submission must not attempt selected authorization")
  }

  func testSigningPolicySaveEnrolledBiometricCancellationPreventsCredentialOnlyDowngrade() throws {
    let biometricAttempt = expectation(description: "enrolled factor checked before policy save")
    let replied = expectation(description: "policy save returns biometric cancellation")
    biometricAttempt.assertForOverFulfill = true
    replied.assertForOverFulfill = true
    var expectedIdentity: IOSWalletCredentialIdentity?
    var factorChecks = 0
    let context = try preparedBridgePhrase(authenticateBiometricEnrollment: { identity, current in
      XCTAssertTrue(current())
      XCTAssertTrue(identity == expectedIdentity)
      XCTAssertTrue(try IOSVaultBiometrics.shared.isEnabled(identity))
      XCTAssertEqual(try IOSVaultBiometrics.shared.signingPolicy(identity), .credentialThenBiometrics)
      factorChecks += 1
      biometricAttempt.fulfill()
      throw IOSVaultFailure.cancelled
    })
    defer { closeBridgePhrase(context) }
    let identity = try context.store.selectedCredentialIdentity()
    expectedIdentity = identity
    XCTAssertFalse(try IOSVaultBiometrics.shared.isEnabled(identity))
    let markerQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.keplr.vizor.vault.biometric.marker.v1",
      kSecAttrAccount as String: identity.walletID.hex,
      kSecAttrSynchronizable as String: false,
    ]
    var marker = markerQuery
    marker[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    marker[kSecValueData as String] = try IOSVaultBiometrics.BindingRecord(
      domainState: Data(repeating: 0xA5, count: 32), signingPolicy: .credentialThenBiometrics).encoded()
    // A marker for this newly generated synthetic vault models enrolled native
    // state. The existing factor seam supplies OS cancellation, not a success grant.
    let added = SecItemAdd(marker as CFDictionary, nil)
    XCTAssertEqual(added, errSecSuccess)
    guard added == errSecSuccess else { return }
    defer {
      XCTAssertTrue([errSecSuccess, errSecItemNotFound].contains(SecItemDelete(markerQuery as CFDictionary)))
    }
    XCTAssertTrue(try IOSVaultBiometrics.shared.isEnabled(identity))
    let before = try context.store.files.snapshot()
    let rootBefore = try XCTUnwrap(context.keychain.syntheticRecord())
    var response: Any?
    var replies = 0
    var postAuthorizationCalls = 0
    onMain {
      context.bridge.testBiometricSettingsProvider = IOSBiometricSettingsProvider(
        isEnabled: { _ in
          postAuthorizationCalls += 1
          XCTFail("Cancelled credential authentication must not reach the settings operation")
          return true
        },
        configure: { _, _, _, _ in
          postAuthorizationCalls += 1
          XCTFail("Policy save must not start enrollment after biometric cancellation")
        },
        authorizeRemoval: { _, _ in
          postAuthorizationCalls += 1
          XCTFail("Signing policy cancellation must not authorize biometric removal")
          throw IOSVaultFailure.storage
        },
        retire: { _ in
          postAuthorizationCalls += 1
          XCTFail("Biometric cancellation must preserve enrollment")
        })
      context.messenger.call("configureVaultSigningSettings", arguments: [
        "version": 1, "policy": "credential",
      ]) {
        response = $0
        replies += 1
        replied.fulfill()
      }
    }
    waitForWalletPIN(in: context.presenter)
    let pinReady = expectation(for: NSPredicate { _, _ in
      self.onMainValue {
        guard let controller = self.presentedWalletPIN(in: context.presenter),
              controller.testMethod == .pin else { return false }
        return context.bridge.testCredentialInputIsActive
      }
    }, evaluatedWith: context.presenter)
    wait(for: [pinReady], timeout: 8)
    onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: context.presenter) }
    wait(for: [biometricAttempt, replied], timeout: 8)
    let cancelled = try XCTUnwrap(response as? [String: Any])
    XCTAssertEqual(Set(cancelled.keys), ["version", "status"])
    XCTAssertEqual(cancelled["version"] as? Int, 1)
    XCTAssertEqual(cancelled["status"] as? String, "cancelled")
    XCTAssertEqual(factorChecks, 1)
    XCTAssertEqual(replies, 1)
    XCTAssertEqual(postAuthorizationCalls, 0)
    XCTAssertEqual(try IOSVaultBiometrics.shared.signingPolicy(identity), .credentialThenBiometrics,
      "A credential-only Save must not commit when its enrolled biometric is cancelled")
    XCTAssertTrue(try IOSVaultBiometrics.shared.isEnabled(identity))
    XCTAssertTrue(context.keychain.syntheticRecord() == rootBefore)
    XCTAssertTrue(try context.store.files.snapshot().document == before.document)
    XCTAssertTrue(try context.store.files.snapshot().counter != before.counter,
      "The actual native credential attempt must retain its durable checkpoint")
    XCTAssertTrue(try context.store.selectedCredentialIdentity() == identity)
    XCTAssertFalse(context.coordinator.hasCleanupFault)
    let nextOwner = try context.coordinator.storageGate.reserveOwner()
    nextOwner.close()
  }

  func testSettingsBiometricDisableUsesOnlyItsEnrolledFactorWithoutCredentialOrAlert() throws {
    let context = try preparedBridgePhrase()
    defer { closeBridgePhrase(context) }
    let identity = try context.store.selectedCredentialIdentity()
    let checkpoint = try context.store.files.snapshot().counter
    var enabled = true
    var factorChecks = 0
    var retired = 0
    var response: Any?
    let replied = expectation(description: "direct OS-authorized removal")
    context.bridge.testBiometricSettingsProvider = IOSBiometricSettingsProvider(
      isEnabled: { captured in XCTAssertEqual(captured, identity); return enabled },
      configure: { _, _, _, _ in XCTFail("Disable must not enroll") },
      authorizeRemoval: { captured, current in
        XCTAssertEqual(captured, identity)
        XCTAssertTrue(current())
        self.onMain { XCTAssertNil(context.presenter.presentedViewController,
          "The enrolled OS factor must be requested without a vault credential or confirmation") }
        factorChecks += 1
        return .authorized
      },
      retire: { captured in XCTAssertEqual(captured, identity); retired += 1; enabled = false })
    onMain {
      context.messenger.call("configureVaultBiometrics", arguments: nil) {
        response = $0
        replied.fulfill()
      }
    }
    wait(for: [replied], timeout: 8)
    XCTAssertEqual((response as? [String: Any])?["status"] as? String, "configured")
    XCTAssertEqual(factorChecks, 1)
    XCTAssertEqual(retired, 1)
    XCTAssertFalse(enabled)
    XCTAssertNil(context.presenter.presentedViewController)
    XCTAssertEqual(try context.store.files.snapshot().counter, checkpoint,
      "Available-factor removal must not reserve a credential attempt")
    let next = try context.coordinator.storageGate.reserveOwner(); next.close()
  }

  func testSettingsUnavailableRemovalFallbackChargesWrongCredentialAndRequiresTheSelectedVault() throws {
    let context = try preparedBridgePhrase(authenticateBiometricEnrollment: { _, _ in
      XCTFail("The removal fallback must not ask the unavailable factor again")
      throw IOSVaultFailure.unavailable
    })
    defer { closeBridgePhrase(context) }
    let identity = try context.store.selectedCredentialIdentity()
    let checkpoint = try context.store.files.snapshot().counter
    var enabled = true
    var response: Any?
    var retired = 0
    let replied = expectation(description: "fallback removal after fresh selected credential")
    context.bridge.testBiometricSettingsProvider = IOSBiometricSettingsProvider(
      isEnabled: { captured in XCTAssertEqual(captured, identity); return enabled },
      configure: { _, _, _, _ in XCTFail("Fallback removal must not enroll") },
      authorizeRemoval: { _, _ in .credentialRequired },
      retire: { captured in XCTAssertEqual(captured, identity); enabled = false; retired += 1 })
    onMain {
      context.messenger.call("configureVaultBiometrics", arguments: nil) {
        response = $0
        replied.fulfill()
      }
    }
    waitForWalletPIN(in: context.presenter)
    let ready = expectation(for: NSPredicate { _, _ in
      self.onMainValue {
        return self.presentedWalletPIN(in: context.presenter) != nil &&
          context.bridge.testCredentialInputIsActive
      }
    }, evaluatedWith: nil)
    wait(for: [ready], timeout: 8)
    onMain { enterWalletPIN([6, 5, 4, 3, 2, 1], in: context.presenter) }
    let mismatched = expectation(for: NSPredicate { _, _ in
      self.onMainValue {
        guard let pin = self.presentedWalletPIN(in: context.presenter) else { return false }
        return pin.testFeedback == .mismatch && context.bridge.testCredentialInputIsActive
      }
    }, evaluatedWith: nil)
    wait(for: [mismatched], timeout: 8)
    XCTAssertNil(response)
    XCTAssertEqual(retired, 0)
    XCTAssertTrue(enabled)
    XCTAssertNotEqual(try context.store.files.snapshot().counter, checkpoint,
      "The wrong fallback credential must use the durable attempt budget")
    onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: context.presenter) }
    wait(for: [replied], timeout: 8)
    XCTAssertEqual((response as? [String: Any])?["status"] as? String, "configured")
    XCTAssertEqual(retired, 1)
    XCTAssertFalse(enabled)
    XCTAssertEqual(try context.store.selectedCredentialIdentity(), identity)
    XCTAssertFalse(context.coordinator.hasCleanupFault)
    let next = try context.coordinator.storageGate.reserveOwner(); next.close()
  }

  func testSettingsBiometricEnableSurvivesOSPromptInactivity() throws {
    let context = try preparedBridgePhrase(
      authenticateBiometricEnrollment: { _, current in
        XCTAssertTrue(current())
        return false
      })
    defer { closeBridgePhrase(context) }
    try context.store.lock()
    let openingPIN = IOSWalletPIN()
    [UInt8(1), 2, 3, 4, 5, 6].forEach { XCTAssertTrue(openingPIN.append($0)) }
    let opened = try context.store.perform(
      kind: .unlock, pin: openingPIN, current: { true })
    XCTAssertEqual(opened.outcome, .ok)
    let configured = expectation(description: "biometric provider receives enable request")
    let replied = expectation(description: "biometric settings reply")
    var providerCurrent: (() -> Bool)?
    var providerCompletion: ((Result<Void, IOSVaultFailure>) -> Void)?
    var retiredIdentity: IOSWalletCredentialIdentity?
    var response: Any?
    var enabledState = false
    let attemptCheckpoint = try context.store.files.snapshot().counter

    context.bridge.testBiometricSettingsProvider = IOSBiometricSettingsProvider(
      isEnabled: { _ in enabledState },
      configure: { _, enabled, current, completion in
        XCTAssertTrue(enabled)
        XCTAssertNil(context.presenter.presentedViewController,
          "Enable must reach OS biometrics without a credential or confirmation presentation")
        providerCurrent = current
        providerCompletion = { result in
          if case .success = result { enabledState = true }
          completion(result)
        }
        configured.fulfill()
      },
      authorizeRemoval: { _, _ in XCTFail("Enable must not authorize removal"); throw IOSVaultFailure.storage },
      retire: { identity in retiredIdentity = identity; enabledState = false })

    onMain {
      context.messenger.call("configureVaultBiometrics", arguments: nil) {
        response = $0
        if providerCurrent == nil { configured.fulfill() }
        replied.fulfill()
      }
    }
    wait(for: [configured], timeout: 8)
    guard providerCurrent != nil else {
      XCTFail("Settings terminated before its OS enrollment provider began")
      return
    }

    onMain {
      context.bridge.willResignActive()
      XCTAssertTrue(providerCurrent?() == true,
        "The OS biometric prompt's inactive transition must keep Settings authorization current")
      context.bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: context.bridge)
      providerCompletion?(.success(()))
    }
    wait(for: [replied], timeout: 8)

    let payload = try XCTUnwrap(response as? [String: Any])
    XCTAssertEqual(payload["version"] as? Int, 1)
    XCTAssertEqual(payload["status"] as? String, "configured")
    XCTAssertNil(retiredIdentity,
      "Successful enrollment after foreground return must not be rolled back")
    XCTAssertTrue(enabledState)
    XCTAssertEqual(try context.store.files.snapshot().counter, attemptCheckpoint,
      "Direct OS enrollment must not reserve or compare a vault credential")
    XCTAssertNil(context.presenter.presentedViewController)
  }

  func testWordReadBackgroundDrainsWithoutWordGraceAtEveryAutoLockDelay() throws {
    for delay in [0, 30, 60] {
      let context = try preparedBridgePhrase()
      defer { closeBridgePhrase(context) }
      let preferences = IOSVaultPresentationStore(directory: context.directory.appendingPathComponent("word-preferences"))
      try preferences.writeAutoLockDelay(delay)
      onMain {
        context.bridge.testAutoLockStore = preferences
        context.bridge.testAllScenesBackground = { true }
      }
      authenticateWordDisplay(context)
      let reading = expectation(description: "authorized payload read held")
      let consumed = expectation(description: "late consume rejected")
      let terminal = expectation(description: "native drain ends observed read")
      let release = DispatchSemaphore(value: 0)
      defer { release.signal(); context.keychain.onCopy = nil }
      context.keychain.onCopy = { reading.fulfill(); _ = release.wait(timeout: .now() + 8) }
      var ended = false
      onMain {
        let fields: [String: Any] = ["version": 1, "id": context.id]
        context.messenger.wordCall("wordDisplay.phrase.awaitTerminal", arguments: fields) { value in
          let result = value as? [String: Any]
          XCTAssertEqual(result?["reason"] as? String, "interrupted")
          XCTAssertEqual(result?["cleanup"] as? String, "settled")
          ended = true; terminal.fulfill()
        }
        context.messenger.wordCall("wordDisplay.phrase.consume", arguments: fields) { value in
          XCTAssertNotEqual((value as? [String: Any])?["status"] as? String, "words")
          consumed.fulfill()
        }
      }
      wait(for: [reading], timeout: 8)
      onMain {
        XCTAssertNil(context.bridge.testCredentialPrompt)
        if let tuple = context.messenger.privacyTuple {
          XCTAssertEqual(context.messenger.privacyReady(tuple)?["status"] as? String, "unsafe")
        } else { XCTFail("Missing native privacy tuple") }
        context.bridge.willResignActive()
        context.bridge.didEnterBackground()
        XCTAssertTrue(context.bridge.requiresPrivacyCover)
        XCTAssertFalse(ended, "A stalled payload worker is not settled cleanup")
      }
      context.keychain.onCopy = nil; release.signal()
      wait(for: [consumed, terminal], timeout: 8)
      XCTAssertEqual(context.sessions.phraseWrites, 0)
      onMain { context.bridge.didBecomeActive() }
      XCTAssertFalse(context.bridge.hasDeliveredWordDisplay)
    }
  }

  func testGlobalCoverInterruptsDeliveredWordsWithoutFlutterAndRepublishesSettlement() throws {
    let context = try preparedBridgePhrase()
    defer { closeBridgePhrase(context) }
    authenticateWordDisplay(context)
    let terminal = expectation(description: "exposure survives real native cleanup")
    readWordDisplay(context.messenger, id: context.id) { value in
      XCTAssertEqual(value["reason"] as? String, "exposure")
      XCTAssertEqual(value["cleanup"] as? String, "settled")
      terminal.fulfill()
    }
    var epoch: Int64 = 0
    onMain {
      context.messenger.automaticPrivacyReady = false
      epoch = (context.messenger.privacyTuple?["coverEpoch"] as? NSNumber)?.int64Value ?? 0
      context.bridge.wordDisplayWillCover(reason: "exposure")
      IOSScanPreviewHost.installPrivacyCover(in: context.window)
      context.bridge.wordDisplayDidCover()
      XCTAssertTrue(context.bridge.hasDeliveredWordDisplay)
    }
    wait(for: [terminal], timeout: 8)
    onMain {
      XCTAssertFalse(context.bridge.hasDeliveredWordDisplay)
      XCTAssertGreaterThan((context.messenger.privacyTuple?["coverEpoch"] as? NSNumber)?.int64Value ?? 0, epoch)
      XCTAssertTrue(context.bridge.requiresPrivacyCover)
    }
  }

  func testBridgePhrasePendingCredentialSurvivesTransientInactivityUntilFreshDisclosure() throws {
    let context = try preparedBridgePhrase()
    defer { closeBridgePhrase(context) }
    let authorized = expectation(description: "same pending phrase authorization resumes")
    onMain {
      context.messenger.call("launchPhraseView", arguments: ["version": 1, "id": context.id]) {
        XCTAssertEqual(($0 as? [String: Any])?["status"] as? String, "readAuthorized")
        authorized.fulfill()
      }
    }
    waitForWalletPIN(in: context.presenter)
    try onMain {
      let prompt = try XCTUnwrap(context.bridge.testCredentialPrompt)
      let root = try XCTUnwrap(context.coordinator.storageGate.currentOwner)
      let ticket = try XCTUnwrap(root.privateWork?.ticket)
      context.bridge.willResignActive()
      XCTAssertTrue(context.bridge.testCredentialPrompt === prompt)
      XCTAssertEqual(vault_work_retirement(ticket), 0)
      context.bridge.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: context.bridge)
      enterWalletPIN([1, 2, 3, 4, 5, 6], in: context.presenter)
    }
    wait(for: [authorized], timeout: 8)
    try onMain {
      let root = try XCTUnwrap(context.coordinator.storageGate.currentOwner)
      let ticket = try XCTUnwrap(root.privateWork?.ticket)
      context.bridge.willResignActive()
      XCTAssertNotEqual(vault_work_retirement(ticket), 0,
        "The authorized disclosure is private; transient inactivity must retire it")
      context.bridge.didBecomeActive()
    }
  }

  func testBridgePhrasePINActualBackgroundClosesPresentationAndOwnerTogether() throws {
    let context = try preparedBridgePhrase()
    defer { closeBridgePhrase(context) }
    let replied = expectation(description: "background closes phrase operation and PIN owner")
    var response: Any?
    let setupReads = context.keychain.readPolicies.count
    onMain {
      context.messenger.call(
        "launchPhraseView", arguments: ["version": 1, "id": context.id]
      ) {
        response = $0
        replied.fulfill()
      }
    }
    waitForWalletPIN(in: context.presenter)
    onMain {
      XCTAssertNotNil(presentedWalletPIN(in: context.presenter))
      context.bridge.resetSensitiveState()
    }
    wait(for: [replied], timeout: 8)
    let dismissed = expectation(for: NSPredicate { _, _ in
      self.onMainValue { context.presenter.presentedViewController == nil }
    }, evaluatedWith: context.presenter)
    wait(for: [dismissed], timeout: 8)
    awaitCleanup(context.coordinator)
    XCTAssertEqual((response as? FlutterError)?.code, "vault_unavailable")
    XCTAssertFalse(context.bridge.hasPhrasePresentation)
    XCTAssertFalse(context.bridge.hasPrivatePresentation)
    XCTAssertFalse(context.coordinator.isBusy)
    XCTAssertEqual(context.sessions.phraseWrites, 0)
    XCTAssertEqual(context.sessions.cancellations, 1)
    XCTAssertEqual(context.sessions.resets, 0)
    XCTAssertEqual(context.keychain.readPolicies.count, setupReads,
      "Closing the presented PIN before submit must not attempt selected authorization")
    let latePIN = expectation(description: "background must not present a late PIN")
    latePIN.isInverted = true
    DispatchQueue.main.async {
      if self.presentedWalletPIN(in: context.presenter) != nil { latePIN.fulfill() }
    }
    wait(for: [latePIN], timeout: 0.2)
  }

  func testMissingSelectedReauthorizationReturnsUnavailableWithoutAdmissionDeadlock() throws {
    let sessions = FaultVaultSessions()
    let (store, _, directory) = try actualMultiWalletStore()
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(),
      sessions: sessions, testMultiWallet: store)
    onMain { coordinator.didBecomeActive() }

    XCTAssertNil(revealPhrase(coordinator, expected: .unavailable))
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertFalse(coordinator.hasCleanupFault)

    installFixedSelectedReauthorization(on: coordinator, store: store)
    let words = try XCTUnwrap(revealPhrase(coordinator))
    XCTAssertEqual(words.wordIndex(at: 23), 102)
    closePhrase(coordinator)
  }

  func testActualRoot64CoordinatorNetworkSwitchReturnsThroughCacheAndPreservesProtectedReads() {
    let sessions = FaultVaultSessions()
    let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
    do { fixture = try actualMultiWalletCoordinator(sessions: sessions) }
    catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); return }
    let (coordinator, keychain, directory) = fixture
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    XCTAssertEqual(IOSVaultNetwork.selected, .mainnet)

    func selectedBinding() throws -> Data {
      let reply = try IOSWalletNative.call(13)
      defer { reply.close() }
      XCTAssertEqual(reply.outcome, IOSWalletOutcome.ok.rawValue)
      XCTAssertEqual(reply.extraCount, 32)
      return try reply.withExtra { Data(buffer: $0) }
    }
    func selectionSession() throws -> IOSWalletSelectionSession {
      let reply = try IOSWalletNative.call(15)
      defer { reply.close() }
      XCTAssertEqual(reply.outcome, IOSWalletOutcome.ok.rawValue)
      XCTAssertEqual(reply.extraCount, 8)
      return try reply.withExtra { try IOSWalletSelectionSession(Data($0)) }
    }
    func switchNetwork(_ target: IOSVaultNetwork) {
      let finished = expectation(description: "coordinator switched to \(target.label)")
      let session: IOSWalletSelectionSession
      do { session = try selectionSession() }
      catch { XCTFail("Selection session was unavailable before switch: \(error)"); return }
      onMain {
        coordinator.switchNetwork(
          target, expectedSelectionSession: session, current: { true }
        ) { result in
          XCTAssertNil(result.failure)
          finished.fulfill()
        }
      }
      wait(for: [finished], timeout: 8)
    }

    let mainnetBinding: Data
    do { mainnetBinding = try selectedBinding() }
    catch { XCTFail("Initial selected binding was unavailable: \(error)"); return }
    let setupReads = keychain.readPolicies.count

    switchNetwork(.testnet)
    XCTAssertEqual(IOSVaultNetwork.selected, .testnet)
    XCTAssertEqual(keychain.readPolicies.count, setupReads + 2,
      "Testnet requires credential verification and the first protected target read")

    switchNetwork(.mainnet)
    XCTAssertEqual(IOSVaultNetwork.selected, .mainnet)
    XCTAssertEqual(keychain.readPolicies.count, setupReads + 2,
      "Returning to the cached Mainnet identity must not reread Root64")
    XCTAssertEqual(try? selectedBinding(), mainnetBinding)

    XCTAssertNotNil(revealPhrase(coordinator))
    closePhrase(coordinator)
    XCTAssertEqual(sessions.phraseWrites, 1)
    XCTAssertEqual(keychain.readPolicies.count, setupReads + 4,
      "An ordinary protected read must remain valid after the cached return")
  }

  func testBridgeTestnetAuthorizationSurvivesBiometricInactiveAndResume() throws {
    try checkBridgeTestnetBiometrics(returnWhileInactive: false)
  }

  func testBridgeTestnetAuthorizationWaitsForForegroundAfterBiometrics() throws {
    try checkBridgeTestnetBiometrics(returnWhileInactive: true)
  }

  func testBridgeTestnetBiometricsActualBackgroundNeverActivates() throws {
    try checkBridgeTestnetBiometrics(returnWhileInactive: false, interruption: "background")
  }

  func testBridgeTestnetBiometricsCaptureNeverActivates() throws {
    try checkBridgeTestnetBiometrics(returnWhileInactive: false, interruption: "capture")
  }

  private func checkBridgeTestnetBiometrics(returnWhileInactive: Bool, interruption: String? = nil) throws {
    weak var biometricBridge: NativeBridge?
    let biometricCheck = expectation(description: "selected biometric second factor")
    let resumed = expectation(description: "biometric prompt returns to foreground")
    let (store, _, directory) = try actualMultiWalletStore(
      authenticateBiometricEnrollment: { _, current in
        guard let bridge = biometricBridge else { throw IOSVaultFailure.inactive }
        self.onMain {
          bridge.willResignActive()
          XCTAssertTrue(current(), "Temporary biometric inactivity must retain the exact Testnet intent")
          if interruption == "background" { bridge.resetSensitiveState() }
          if interruption == "capture" { bridge.revokePrivatePresentation() }
          let resume = {
            bridge.didBecomeActive()
            DispatchQueue.main.async {
              // Let the queued lifecycle continuation and UIKit release reply run.
              NativeBridgeTestMessenger.resumeReadiness(for: bridge, waitForRelease: false)
            }
            resumed.fulfill()
          }
          if returnWhileInactive { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: resume) }
          else { resume() }
        }
        biometricCheck.fulfill()
        return false
      }, signingPolicyReader: { _ in .credentialThenBiometrics })
    defer {
      try? store.lockUntilSettled()
      try? FileManager.default.removeItem(at: directory)
    }
    let before = try store.selectedPresentation()
    let document = try store.files.snapshot().document
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testMultiWallet: store)
    biometricBridge = bridge
    let messenger = NativeBridgeTestMessenger()
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      presenter = UIViewController()
      window = UIWindow(windowScene: scene)
      window.rootViewController = presenter
      window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer { onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() } }
    let terminal = expectation(description: "Testnet terminal receipt reaches the original Flutter operation")
    var reply: Any?
    onMain {
      messenger.call("networkSwitch", arguments: ["version": 2, "target": 2, "session": before.session.wire]) {
        reply = $0
        terminal.fulfill()
      }
    }
    waitForWalletPIN(in: presenter)
    enterWalletPIN([1, 2, 3, 4, 5, 6], in: presenter)
    wait(for: [biometricCheck, resumed, terminal], timeout: 8)
    if interruption != nil {
      XCTAssertEqual(vault_network_state().network, 1)
      XCTAssertFalse(coordinator.isBusy)
      XCTAssertEqual(try store.files.snapshot().document, document)
      XCTAssertTrue(reply is FlutterError || (reply as? [String: Any])?["status"] as? String == "cancelled")
      return
    }
    let state = try XCTUnwrap(reply as? [String: Any])
    XCTAssertEqual(state["network"] as? Int, 2)
    XCTAssertEqual(vault_network_state().network, 2)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertFalse(coordinator.hasCleanupFault)
    XCTAssertEqual(try store.files.snapshot().document, document, "Network authorization must not rewrite the profile")
    let after = try store.selectedPresentation()
    XCTAssertEqual(after.name, before.name)
    XCTAssertEqual(after.avatar, before.avatar)
    let returned = expectation(description: "Mainnet return needs no second authorization")
    onMain {
      messenger.call("networkSwitch", arguments: ["version": 2, "target": 1, "session": after.session.wire]) { value in
        XCTAssertEqual((value as? [String: Any])?["network"] as? Int, 1)
        returned.fulfill()
      }
    }
    wait(for: [returned], timeout: 8)
  }

  func testNetworkSwitchRejectsCancelledDeniedAndUnverifiedAuthorization() throws {
    for refusal: IOSVaultFailure? in [.cancelled, .denied, nil] {
      let (coordinator, _, store, directory) = try actualMultiWalletCoordinatorWithStore(
        sessions: FaultVaultSessions())
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      let session = try store.selectionSession()
      let before = vault_network_state()
      let finished = expectation(description: "network refusal retains Mainnet")
      onMain {
        coordinator.installSelectedVerification { request, completion in
          XCTAssertTrue(request.isCurrent())
          XCTAssertEqual(request.lease.count, 32)
          XCTAssertEqual(IOSVaultNetwork.selected, .mainnet)
          completion(refusal.map { .failure($0) } ?? .success(()))
        }
        coordinator.didBecomeActive()
        coordinator.switchNetwork(.testnet, expectedSelectionSession: session, current: { true }) { result in
          XCTAssertEqual(result.failure, refusal ?? .native,
            "A successful prompt callback without the Rust credential ACK is insufficient")
          finished.fulfill()
        }
      }
      wait(for: [finished], timeout: 8)
      XCTAssertEqual(vault_network_state().network, before.network)
      XCTAssertEqual(vault_network_state().epoch, before.epoch)
      XCTAssertEqual(try store.selectionSession(), session)
      XCTAssertFalse(coordinator.hasCleanupFault)
    }
  }

  func testNetworkSwitchRejectsSessionCapturedBeforePresentationEpochChanges() throws {
    let (store, _, directory) = try actualMultiWalletStore()
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(),
      admission: admission, sessions: FaultVaultSessions(), testMultiWallet: store)
    onMain { coordinator.didBecomeActive() }
    let stale = try store.selectionSession()
    _ = try store.updateSelectedPresentation(
      name: "Advanced session", avatar: 2, expectedSession: stale,
      current: { true })
    XCTAssertNotEqual(try store.selectionSession(), stale)
    let originalNetwork = IOSVaultNetwork.selected
    let target: IOSVaultNetwork = originalNetwork == .mainnet ? .testnet : .mainnet
    let rejected = expectation(description: "stale selection session rejected before begin")
    onMain {
      coordinator.switchNetwork(
        target, expectedSelectionSession: stale, current: { true }
      ) { result in
        XCTAssertEqual(result.failure, .cancelled)
        rejected.fulfill()
      }
    }
    wait(for: [rejected], timeout: 2)
    XCTAssertEqual(IOSVaultNetwork.selected, originalNetwork)
  }

  func testNetworkTokenBindingRejectsStaleTokenAtTerminalCheck() throws {
    let (store, _, directory) = try actualMultiWalletStore()
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    let binding = try store.selectedBinding()
    XCTAssertEqual(binding.withBytes {
      vault_network_bind_current($0.baseAddress, $0.count)
    }, 0)
    let target: IOSVaultNetwork = IOSVaultNetwork.selected == .mainnet ? .testnet : .mainnet
    var authorization = Data()
    defer { authorization.resetBytes(in: authorization.startIndex..<authorization.endIndex) }
    if target.rawValue == 2 {
      var challenge = binding.withBytes { vault_network_authorization_begin($0.baseAddress, $0.count) }
      defer { withUnsafeMutableBytes(of: &challenge.token) { IOSSharedSpendBytes.erase($0) } }
      XCTAssertEqual(challenge.status, 0)
      authorization = withUnsafeBytes(of: challenge.token) { Data($0) }
      let credential = IOSWalletPIN()
      defer { credential.erase() }
      [UInt8(1), 2, 3, 4, 5, 6].forEach { _ = credential.append($0) }
      let verified = try store.verifySelectedOperation(pin: credential, lease: authorization, purpose: .networkSwitch,
        selectedSession: store.selectionSession(), policy: .credential,
        deadline: IOSMonotonicClock.now() + 120, current: { true })
      XCTAssertEqual(verified.outcome, .ok)
    }
    let begun = binding.withBytes { generation in
      authorization.withUnsafeBytes { proof in
        vault_network_switch_begin(target.rawValue, generation.baseAddress, generation.count,
          proof.isEmpty ? nil : proof.bindMemory(to: UInt8.self).baseAddress, proof.count)
      }
    }
    XCTAssertEqual(begun.status, 0)
    let token = withUnsafeBytes(of: begun.token) { Data($0) }
    XCTAssertThrowsError(try store.selectionSession()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
    }
    XCTAssertTrue(try store.selectedBinding(networkToken: token).withBytes { actual in
      binding.withBytes { $0.elementsEqual(actual) }
    })
    XCTAssertEqual(vault_network_switch_cancel(begun.token), 0)
    XCTAssertThrowsError(try store.selectedBinding(networkToken: token)) {
      XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
    }
  }

  func testNativeAddressStatusOneDoesNotClassifyValidCustodyAsCorrupt() throws {
    let (coordinator, _, store, directory) = try actualMultiWalletCoordinatorWithStore(sessions: FaultVaultSessions())
    defer { try? FileManager.default.removeItem(at: directory) }
    onMain { coordinator.didBecomeActive() }
    XCTAssertEqual(export(coordinator), try currentAccountPairingDisplayFixture(store: store))
    let address = Array((receiveCases()[1]["address"] as! String).utf8)
    address.withUnsafeBufferPointer { candidate in
      var result = VaultAddressVerificationResult()
      result.status = 1
      XCTAssertEqual(IOSAddressVerificationResult.accept(
        &result, expected: candidate, expectedNetwork: IOSVaultNetwork.selected.rawValue).failure, .native)
    }
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testViewingUnavailableAddressStatusesStayOperationLocal() {
    let address = Array((receiveCases()[1]["address"] as! String).utf8)
    address.withUnsafeBufferPointer { candidate in
      for status in [UInt32(14), UInt32(15)] {
        var result = VaultAddressVerificationResult()
        result.status = status
        XCTAssertEqual(IOSAddressVerificationResult.accept(
          &result, expected: candidate, expectedNetwork: IOSVaultNetwork.selected.rawValue).failure, .unavailable)
      }
    }
  }

  func testMissingAndCorruptRootItemsFailWithoutDisclosure() {
    func verify(
      _ expected: IOSVaultFailure,
      mutate: (SyntheticWalletRootKeychain) -> Void
    ) {
      let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
      do { fixture = try actualMultiWalletCoordinator(sessions: FaultVaultSessions()) }
      catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); return }
      let (coordinator, keychain, directory) = fixture
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
      mutate(keychain)
      XCTAssertNil(revealPhrase(coordinator, expected: expected))
      XCTAssertTrue(keychain.readPolicies.suffix(1).allSatisfy {
        $0.hasAuthenticationContext && $0.noninteractive && !$0.hasAccessControl
      })
    }

    verify(.custodyMissing) { $0.replaceSyntheticRecord(nil) }
    for (status, failure): (OSStatus, IOSVaultFailure) in [
      (errSecUserCanceled, .custodyCorrupt),
      (errSecAuthFailed, .custodyCorrupt),
      (errSecInteractionNotAllowed, .custodyCorrupt),
      (errSecDecode, .custodyCorrupt),
    ] {
      verify(failure) { $0.protectedCopyFailure = status }
    }
    for length in [0, 63, 64, 65, 4096] {
      verify(.custodyCorrupt) {
        $0.replaceSyntheticRecord(Data(repeating: 255, count: length))
      }
    }
  }

  func testOriginalDeadlineGatesReadAndCommitWithoutRunningTheUITimer() {
    let clock = VaultTestClock()
    let lifetime = IOSVaultLifetime(now: clock.now)
    lifetime.didBecomeActive()
    let ticket = lifetime.reserve(deadline: 100.1)!
    clock.set(100.1)
    XCTAssertEqual(lifetime.currentFailure(ticket), .expired)
    XCTAssertFalse(lifetime.isCurrent(ticket))
    XCTAssertNil(lifetime.commitIfActive(ticket) { XCTFail("Expired material must not persist") })
    XCTAssertFalse(lifetime.finishIfActive(ticket))
    lifetime.cancel(ticket)
    XCTAssertNil(lifetime.reserve(deadline: 100.1))
  }

  func testCompletedInactiveCleanupIsNotRepeatedByBackgroundOrDuplicateCallbacks() throws {
    let sessions = FaultVaultSessions()
    let closeWorkersFinished = DispatchSemaphore(value: 0)
    sessions.sessionTransitionOverride = { command, nowMs, ticket in
      let result = vault_session_transition(command, nowMs, ticket)
      if command == 7, result.status == 0, !Thread.isMainThread {
        closeWorkersFinished.signal()
      }
      return result
    }
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(
      sessions: sessions)
    defer { try? FileManager.default.removeItem(at: directory) }
    onMain { coordinator.didBecomeActive() }
    let delivered = expectation(description: "account reveal ready")
    onMain { coordinator.exportAccount(id: Self.accountRevealId) { _ in delivered.fulfill() } }
    wait(for: [delivered], timeout: 8)
    onMain { coordinator.willResignActive(preserveAdmittedOperation: false) }
    awaitCleanup(coordinator)
    onMain {
      coordinator.didEnterBackground()
      coordinator.didEnterBackground()
      coordinator.willResignActive(preserveAdmittedOperation: false)
      XCTAssertEqual(sessions.resets, 1)
      coordinator.didBecomeActive()
      coordinator.didEnterBackground()
      // Keep main delivery queued until both real Rust close workers finish.
      // Cleanup must still retain those callbacks after Rust drops its fence.
      for _ in 0..<2 {
        XCTAssertEqual(closeWorkersFinished.wait(timeout: .now() + 8), .success)
      }
      XCTAssertEqual(coordinator.sessionTransitions.state().flags & IOSSessionTransitions.Flag.closePending, 0)
      XCTAssertTrue(coordinator.isBusy)
    }
    awaitCleanup(coordinator)
    onMain { XCTAssertEqual(sessions.resets, 2) }
  }

  func testBackgroundErasesDeliveredViewingKeyHandleWithoutSecondCompletion() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer { try? FileManager.default.removeItem(at: directory) }
    onMain { coordinator.didBecomeActive() }
    let done = expectation(description: "viewing-key owner delivered once")
    var handle: IOSVaultDisplayBuffer?
    var callbacks = 0
    onMain { coordinator.exportAccount(id: Self.accountRevealId) { result in
      handle = try? result.get()
      callbacks += 1
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    onMain {
      coordinator.didEnterBackground()
      XCTAssertNil(handle?.withBytes { $0.count })
    }
    awaitCleanup(coordinator)
    XCTAssertEqual(callbacks, 1)
  }

  func testCustodyAdmissionTicketIncludesTransitionAndRejectsStaleScanAdoption() {
    let admission = IOSRustAdmission()
    let previous = admission.ticket()
    let captured = admission.transitionWithTicket { $0 }
    XCTAssertFalse(admission.isCurrent(previous))
    XCTAssertTrue(admission.isCurrent(captured))
    XCTAssertEqual(admission.dispatch(captured) { 7 }, 7)
    admission.transition {}
    var adopted = false
    XCTAssertNil(admission.dispatch(captured) { adopted = true })
    XCTAssertFalse(adopted)
  }

  func testViewingScanUsesInstalledIdentityWithoutProtectedKeychainReadOrReset() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let reads = keychain.readPolicies.count
    keychain.copyFailure = errSecAuthFailed
    let owner = vault_custody_round_scan_begin()
    XCTAssertEqual(owner.status, 0)
    XCTAssertEqual(keychain.readPolicies.count, reads)
    XCTAssertEqual(vault_round_cancel_intake(owner.scan), 0)
    XCTAssertEqual(vault_round_cancel_intake(owner.scan), 2)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testCameraRegistryRejectsOccupiedScanAndStaleViewAfterReplacement() {
    let registry = IOSCameraAdmissionRegistry()
    let first = String(repeating: "a", count: 64)
    let second = String(repeating: "b", count: 64)
    XCTAssertTrue(registry.beginScan(first, purpose: .requestReview))
    XCTAssertFalse(registry.beginScan(second, purpose: .requestReview))
    let old = registry.reserve(viewId: 1, handle: first)!
    var closed = 0
    XCTAssertTrue(registry.attach(old) { closed += 1 })
    XCTAssertFalse(registry.attach(old) { XCTFail("Duplicate attachment") })
    XCTAssertNil(registry.reserve(viewId: 2, handle: first))
    registry.invalidate()?()
    XCTAssertEqual(closed, 1)
    XCTAssertTrue(registry.beginScan(second, purpose: .requestReview))
    let replacement = registry.reserve(viewId: 1, handle: second)!
    XCTAssertTrue(registry.attach(replacement) { closed += 1 })
    XCTAssertFalse(registry.isActive(old))
    XCTAssertFalse(registry.release(old))
    XCTAssertFalse(registry.complete(old))
    XCTAssertFalse(registry.attach(old) {})
    XCTAssertNil(registry.clearHandle(first))
    XCTAssertTrue(registry.isActive(replacement))
    XCTAssertEqual(closed, 1)
    XCTAssertTrue(registry.complete(replacement))
    XCTAssertFalse(registry.release(replacement))
    XCTAssertFalse(registry.hasOwner)
  }

  func testCameraRegistryTransferPreservesPhysicalViewAndRejectsSourceAdmission() {
    let registry = IOSCameraAdmissionRegistry()
    let source = String(repeating: "a", count: 64)
    let selected = String(repeating: "b", count: 64)
    XCTAssertTrue(registry.beginScan(source, purpose: .unified))
    let original = registry.reserve(viewId: 7, handle: source)!
    var closed = 0
    var observed: IOSCameraAdmission?
    XCTAssertTrue(registry.attach(original, close: { closed += 1 }, transferred: { observed = $0 }))

    XCTAssertNil(registry.transfer(original, to: selected, purpose: .receiveAddress))
    XCTAssertTrue(registry.isActive(original))
    XCTAssertNil(observed)

    let transferred = registry.transfer(
      original, to: selected, purpose: .requestReview
    )!
    XCTAssertEqual(transferred.token, original.token)
    XCTAssertEqual(transferred.viewId, original.viewId)
    XCTAssertEqual(transferred.generation, original.generation)
    XCTAssertEqual(transferred.handle, selected)
    XCTAssertEqual(transferred.purpose, .requestReview)
    XCTAssertEqual(registry.ownedHandle, selected)
    XCTAssertTrue(registry.hasOwner)
    XCTAssertTrue(registry.isActive(transferred))
    XCTAssertEqual(observed, transferred)
    XCTAssertFalse(registry.isActive(original))
    XCTAssertFalse(registry.release(original))
    XCTAssertFalse(registry.complete(original))
    XCTAssertNil(registry.clearHandle(source))
    XCTAssertNil(registry.transfer(original, to: String(repeating: "c", count: 64), purpose: .receiveAddress))
    XCTAssertEqual(closed, 0)

    registry.invalidate()?()
    XCTAssertEqual(closed, 1)
    XCTAssertFalse(registry.isActive(transferred))
    XCTAssertFalse(registry.hasOwner)
  }

  func testCameraRegistryTransferRejectsNonUnifiedSource() {
    let registry = IOSCameraAdmissionRegistry()
    let source = String(repeating: "a", count: 64)
    let selected = String(repeating: "b", count: 64)
    XCTAssertTrue(registry.beginScan(source, purpose: .requestReview))
    let original = registry.reserve(viewId: 8, handle: source)!
    XCTAssertTrue(registry.attach(original) {})
    XCTAssertNil(registry.transfer(original, to: selected, purpose: .requestReview))
    XCTAssertTrue(registry.isActive(original))
    XCTAssertEqual(registry.ownedHandle, source)
    XCTAssertTrue(registry.release(original))
  }

  func testCameraRegistryTransferPreflightFailureKeepsExactSourceAdmission() {
    let registry = IOSCameraAdmissionRegistry()
    let source = String(repeating: "a", count: 64)
    let selected = String(repeating: "b", count: 64)
    XCTAssertTrue(registry.beginScan(source, purpose: .unified))
    let original = registry.reserve(viewId: 8, handle: source)!
    var preflights = 0
    XCTAssertTrue(registry.attach(
      original,
      close: {},
      transferPreflight: { candidate in
        preflights += 1
        XCTAssertEqual(candidate.handle, selected)
        return false
      },
      transferred: { _ in XCTFail("Rejected preflight cannot commit transfer") }))
    XCTAssertNil(registry.transfer(original, to: selected, purpose: .requestReview))
    XCTAssertEqual(preflights, 1)
    XCTAssertTrue(registry.isActive(original))
    XCTAssertEqual(registry.ownedHandle, source)
    XCTAssertTrue(registry.release(original))
  }

  func testCameraRegistryTransferCommitFailureRequiresExactCaptureRootRelease() {
    let registry = IOSCameraAdmissionRegistry()
    let source = String(repeating: "a", count: 64)
    let selected = String(repeating: "b", count: 64)
    XCTAssertTrue(registry.beginScan(source, purpose: .unified))
    let original = registry.reserve(viewId: 8, handle: source)!
    let root = NSObject(), session = NSObject(), preview = NSObject()
    let identity = IOSStableCaptureIdentity(
      root: ObjectIdentifier(root), session: ObjectIdentifier(session),
      preview: ObjectIdentifier(preview), token: original.token,
      viewId: original.viewId, generation: original.generation)
    var closed = 0
    XCTAssertTrue(registry.attach(
      original,
      close: { closed += 1 },
      prepareTransfer: { _ in { false } },
      releaseCaptureRoot: { $0 == identity }))
    XCTAssertNil(registry.transfer(original, to: selected, purpose: .requestReview))
    XCTAssertEqual(closed, 0)
    XCTAssertTrue(registry.hasOwner)
    XCTAssertEqual(registry.ownedHandle, selected)
    XCTAssertFalse(registry.isActive(original))
    let faulted = IOSCameraAdmission(
      token: original.token,
      viewId: original.viewId,
      handle: selected,
      generation: original.generation,
      purpose: .requestReview)
    XCTAssertTrue(registry.isActive(faulted))
    XCTAssertFalse(registry.release(faulted))
    XCTAssertFalse(registry.complete(faulted))
    XCTAssertNil(registry.clearHandle(selected))

    XCTAssertNil(registry.invalidate())
    XCTAssertEqual(closed, 0)
    XCTAssertTrue(registry.hasOwner)
    XCTAssertTrue(registry.releaseCapture(identity))
    XCTAssertFalse(registry.hasOwner)
  }

  func testUnifiedSelectedStageClearAndAbsentStageReleasePreserveExactCaptureDebt() {
    let registry = IOSCameraAdmissionRegistry()
    let source = String(repeating: "a", count: 64)
    let selected = String(repeating: "b", count: 64)
    XCTAssertTrue(registry.beginScan(source, purpose: .unified))
    let original = registry.reserve(viewId: 9, handle: source)!
    let root = NSObject(), session = NSObject(), preview = NSObject()
    let identity = IOSStableCaptureIdentity(
      root: ObjectIdentifier(root), session: ObjectIdentifier(session),
      preview: ObjectIdentifier(preview), token: original.token,
      viewId: original.viewId, generation: original.generation)
    var closed = 0
    XCTAssertTrue(registry.attach(
      original,
      close: { closed += 1 },
      prepareTransfer: { _ in { true } },
      releaseCaptureRoot: { $0 == identity }))
    let transferred = registry.transfer(
      original, to: selected, purpose: .requestReview)!

    // Rollback removes the selected logical stage first. Its clear callback and
    // the later absent-stage camera release still cannot retire capture debt.
    XCTAssertNil(IOSUnifiedSelectedCameraAdmission.clear(
      selected, ownsSelectedCapture: true, registry: registry))
    XCTAssertFalse(IOSUnifiedSelectedCameraAdmission.release(
      transferred, ownsSelectedCapture: true, registry: registry))
    XCTAssertEqual(closed, 0)
    XCTAssertTrue(registry.hasOwner)

    XCTAssertTrue(registry.releaseCapture(identity))
    XCTAssertFalse(registry.hasOwner)
  }

  func testCameraRegistryUnifiedCloseEndpointRunsOutsideLockAndKeepsExactSlot() {
    let registry = IOSCameraAdmissionRegistry()
    let source = String(repeating: "a", count: 64)
    XCTAssertTrue(registry.beginScan(source, purpose: .unified))
    let admission = registry.reserve(viewId: 9, handle: source)!
    var callbacks = 0
    XCTAssertTrue(registry.attach(
      admission,
      close: {},
      terminalClose: { completion in
        XCTAssertTrue(registry.isActive(admission))
        callbacks += 1
        completion(true)
      }))
    var stopped: [Bool] = []
    XCTAssertTrue(registry.closeUnified(admission) { stopped.append($0) })
    XCTAssertTrue(registry.closeUnified(admission) { stopped.append($0) })
    XCTAssertEqual(callbacks, 1)
    XCTAssertEqual(stopped, [true, true])
    XCTAssertTrue(registry.isActive(admission))
    XCTAssertTrue(registry.complete(admission))
    XCTAssertFalse(registry.closeUnified(admission) { _ in })
  }

  func testCameraRegistryCancellationJoinsInFlightUnifiedTerminalClose() {
    let registry = IOSCameraAdmissionRegistry()
    let source = String(repeating: "a", count: 64)
    XCTAssertTrue(registry.beginScan(source, purpose: .unified))
    let admission = registry.reserve(viewId: 10, handle: source)!
    var starts = 0
    var finish: ((Bool) -> Void)?
    var results: [Bool] = []
    XCTAssertTrue(registry.attach(
      admission,
      close: { XCTFail("Cancellation must join the accepted terminal close") },
      terminalClose: { completion in
        starts += 1
        finish = completion
      }))
    XCTAssertTrue(registry.closeUnified(admission) { results.append($0) })
    var cancellation = registry.clearHandle(source)
    XCTAssertNotNil(cancellation)
    cancellation?()
    cancellation = nil
    XCTAssertEqual(starts, 1)
    XCTAssertTrue(results.isEmpty)
    finish?(true)
    XCTAssertEqual(results, [true])
    XCTAssertFalse(registry.hasOwner)
  }

  func testNativeSigningRoundReplayRegistersFreshQrPresentationOwner() {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      admission: admission)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission)
    let messenger = NativeBridgeTestMessenger()
    let displayId = String(repeating: "d", count: 64)
    let begin: [String: Any] = [
      "version": 1, "id": displayId, "boostBrightness": false,
    ]
    var window: UIWindow!
    var previous: UIWindow?
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      let presenter = UIViewController()
      window = UIWindow(windowScene: scene)
      window.rootViewController = presenter
      window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter)
    }

    XCTAssertEqual(
      (bridgeCall(messenger, "beginQrPresentation", begin) as? FlutterError)?.code,
      "vault_unavailable")
    onMain {
      bridge.testRegisterSigningRoundHiddenResult([
        "outcome": "replay", "displayId": displayId,
      ])
    }
    let active = bridgeCall(messenger, "beginQrPresentation", begin) as? [String: Any]
    XCTAssertEqual(active?["id"] as? String, displayId)
    XCTAssertEqual(active?["status"] as? String, "active")
    XCTAssertEqual(
      (bridgeCall(messenger, "endQrPresentation", ["version": 1, "id": displayId])
        as? [String: Any])?["status"] as? String,
      "ended")

    onMain { window.isHidden = true; previous?.makeKey() }
  }


  func testInactiveRevokesQrAndHeldRoundReplayReopensOnlyAfterResume() {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      admission: admission)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission)
    let messenger = NativeBridgeTestMessenger()
    let oldId = String(repeating: "d", count: 64)
    let replayId = String(repeating: "e", count: 64)
    var window: UIWindow!
    var previous: UIWindow?
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      let presenter = UIViewController()
      window = UIWindow(windowScene: scene)
      window.rootViewController = presenter
      window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter)
      bridge.testRegisterSigningRoundHiddenResult(["outcome": "replay", "displayId": oldId])
    }
    defer { onMain { window.isHidden = true; previous?.makeKey() } }
    func begin(_ id: String) -> String? {
      (bridgeCall(messenger, "beginQrPresentation", [
        "version": 1, "id": id, "boostBrightness": false,
      ]) as? [String: Any])?["status"] as? String
    }
    func end(_ id: String) -> String? {
      (bridgeCall(messenger, "endQrPresentation", ["version": 1, "id": id])
        as? [String: Any])?["status"] as? String
    }
    XCTAssertEqual(begin(oldId), "active")
    onMain { bridge.willResignActive() }
    XCTAssertEqual(end(oldId), "absent")
    onMain {
      bridge.testRegisterSigningRoundHiddenResult([
        "outcome": "replay", "displayId": replayId,
      ])
    }
    // Holding a reply does not publish a QR or renew its revoked lease.
    XCTAssertEqual(end(replayId), "absent")
    onMain { bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    XCTAssertEqual(begin(replayId), "active")
    XCTAssertEqual(end(oldId), "absent")
    XCTAssertEqual(end(replayId), "ended")
  }

  func testNativeAccountPrivacyEventCarriesExactPurposeAndIdentity() throws {
    let admission = IOSRustAdmission()
    let (coordinator, _, store, directory) = try actualMultiWalletCoordinatorWithStore(
      sessions: FaultVaultSessions(), admission: admission)
    defer { try? FileManager.default.removeItem(at: directory) }
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true }, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    let context = try privacyWindow(bridge, messenger)
    defer { onMain { context.close() } }
    awaitPrivacyTuple(messenger)
    installFixedSelectedReauthorization(on: coordinator, store: store)
    let id = String(repeating: "c", count: 64)
    let arguments: [String: Any] = ["version": 1, "id": id]
    let reply = bridgeCall(messenger, "revealAccount", arguments) as! [String: Any]
    XCTAssertEqual(reply["id"] as? String, id)
    XCTAssertNotNil(reply["display"] as? FlutterStandardTypedData)
    var observed: [String: Any]?
    messenger.outbound = { call in
      if call.method == "privacyRevoked" { observed = call.arguments as? [String: Any] }
    }
    onMain { bridge.willResignActive(); XCTAssertTrue(bridge.requiresPrivacyCover) }
    XCTAssertEqual(Set(observed!.keys), ["version", "kind", "id"])
    XCTAssertEqual(observed?["kind"] as? String, "account")
    XCTAssertEqual(observed?["id"] as? String, id)
    let stale = ["version": 1, "id": String(repeating: "d", count: 64)] as [String: Any]
    XCTAssertEqual((bridgeCall(messenger, "cancelAccountReveal", stale) as? [String: Any])?["status"] as? String, "absent")
    onMain { XCTAssertTrue(bridge.requiresPrivacyCover) }
    XCTAssertEqual((bridgeCall(messenger, "cancelAccountReveal", arguments) as? [String: Any])?["status"] as? String, "closed")
    onMain { bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge); XCTAssertFalse(bridge.requiresPrivacyCover) }
  }

  private func securityLogEventCount(_ store: IOSMultiWalletStore) throws -> Int {
    let walletID = try store.selectedCredentialIdentity().walletID
    let session = try store.selectionSession().wire
    let done = expectation(description: "security log read")
    var count = -1
    IOSWalletSecurityLog.shared.read(IOSSecurityLogTicket(walletID: walletID, session: session)) {
      count = (try? $0.get())?.count ?? 0
      done.fulfill()
    }
    wait(for: [done], timeout: 8)
    return count
  }

  func testBridgeQuantumSafeAddressNeedsNoCredentialAndSharesThePreparedDisplay() throws {
    var biometricChecks = 0
    let context = try preparedBridgePhrase(authenticateBiometricEnrollment: { _, _ in
      biometricChecks += 1
      return false
    })
    defer { closeBridgePhrase(context) }
    XCTAssertEqual(IOSVaultNetwork.selected, .mainnet)
    switchBridgeNetwork(context, to: .testnet)
    defer {
      if IOSVaultNetwork.selected != .mainnet { switchBridgeNetwork(context, to: .mainnet) }
      XCTAssertEqual(IOSVaultNetwork.selected, .mainnet)
    }
    XCTAssertEqual(IOSVaultNetwork.selected, .testnet)
    let eventsBefore = try securityLogEventCount(context.store)
    let arguments: [String: Any] = ["version": 1, "id": context.id]
    let readsBefore = context.keychain.readPolicies.count
    let replied = expectation(description: "Quantum-Safe address reply")
    var reply: Any?
    onMain {
      context.messenger.call("revealQuantumSafeAddress", arguments: arguments) {
        reply = $0
        replied.fulfill()
      }
    }
    wait(for: [replied], timeout: 8)
    let value = try XCTUnwrap(reply as? [String: Any])
    XCTAssertEqual(Set(value.keys), ["version", "id", "display"])
    XCTAssertEqual(value["version"] as? Int, 1)
    XCTAssertEqual(value["id"] as? String, context.id)
    let expected = try XCTUnwrap((value["display"] as? FlutterStandardTypedData)?.data)
    let display = try XCTUnwrap(JSONSerialization.jsonObject(with: expected) as? [String: Any])
    XCTAssertEqual(display["kind"] as? String, "pqReceiveAddress")
    XCTAssertEqual(display["network"] as? String, "testnet")
    XCTAssertEqual(display["address"] as? String,
      try publicQuantumSafeAddress())
    XCTAssertEqual(biometricChecks, 0, "Credential-only signing policy; the phrase-only biometric rule does not apply")
    XCTAssertNil(onMainValue { context.messenger.credentialChallenge })
    XCTAssertEqual(context.keychain.readPolicies.count, readsBefore)
    XCTAssertEqual(context.sessions.pairingExportBegins.last?.0, 3)
    onMain { XCTAssertTrue(context.bridge.hasPrivateAccountDisplay) }

    let again = bridgeCall(context.messenger, "readAccountReveal", arguments) as? [String: Any]
    XCTAssertEqual((again?["display"] as? FlutterStandardTypedData)?.data, expected)
    XCTAssertEqual(context.keychain.readPolicies.count, readsBefore, "Reading the display does not read custody again")
    XCTAssertEqual(context.sessions.pairingExports, 1)

    var revoked: [String: Any]?
    onMain {
      context.messenger.outbound = { call in
        if call.method == "privacyRevoked" { revoked = call.arguments as? [String: Any] }
      }
      context.bridge.willResignActive()
    }
    XCTAssertEqual(revoked?["kind"] as? String, "account")
    XCTAssertEqual(revoked?["id"] as? String, context.id)
    XCTAssertEqual((bridgeCall(context.messenger, "readAccountReveal", arguments) as? FlutterError)?.code,
      "vault_cancelled")
    XCTAssertEqual((bridgeCall(context.messenger, "cancelAccountReveal", arguments) as? [String: Any])?["status"]
      as? String, "closed")
    onMain {
      context.bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: context.bridge)
      XCTAssertFalse(context.bridge.hasAccountReveal)
    }
    XCTAssertNoThrow(try context.coordinator.storageGate.reserveRemoval().close())
    XCTAssertFalse(IOSSecurityLogSource.methods.contains("revealQuantumSafeAddress"))
    XCTAssertNil(IOSSecurityLogSource.event(
      method: "revealQuantumSafeAddress", arguments: arguments, response: value))
    XCTAssertEqual(try securityLogEventCount(context.store), eventsBefore,
      "Showing the Quantum-Safe address leaves no Security log entry")
  }

  func testBridgeQuantumSafeAddressMainnetNeedsNoPINOrProtectedRead() throws {
    let context = try preparedBridgePhrase()
    defer { closeBridgePhrase(context) }
    let reads = context.keychain.readPolicies.count
    let arguments: [String: Any] = ["version": 1, "id": context.id]
    let reply = try XCTUnwrap(bridgeCall(context.messenger, "revealQuantumSafeAddress", arguments) as? [String: Any])
    let bytes = try XCTUnwrap((reply["display"] as? FlutterStandardTypedData)?.data)
    let display = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    XCTAssertEqual(display["network"] as? String, "mainnet")
    XCTAssertEqual(display["kind"] as? String, "pqReceiveAddress")
    XCTAssertNil(onMainValue { context.messenger.credentialChallenge })
    XCTAssertEqual(context.keychain.readPolicies.count, reads)
    XCTAssertEqual((bridgeCall(context.messenger, "cancelAccountReveal", arguments) as? [String: Any])?["status"]
      as? String, "closed")
    XCTAssertFalse(context.coordinator.hasCleanupFault)
  }

  func testBridgeQuantumSafeAddressRefusalPublishesNoDisplay() throws {
    let admission = IOSRustAdmission(), sessions = FaultVaultSessions()
    let (coordinator, _, store, directory) = try actualMultiWalletCoordinatorWithStore(
      sessions: sessions, admission: admission)
    defer { try? FileManager.default.removeItem(at: directory) }
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    let context = try privacyWindow(bridge, messenger)
    defer { onMain { context.close() } }
    awaitPrivacyTuple(messenger)
    installFixedSelectedReauthorization(on: coordinator, store: store)
    sessions.pairingExportBeginOverride = {
      var refused = VaultNativeLeaseResult(); refused.status = 15; return refused
    }
    let arguments: [String: Any] = ["version": 1, "id": String(repeating: "e", count: 64)]
    // After admission the credential step union carries only its closed failure codes.
    XCTAssertEqual((bridgeCall(messenger, "revealQuantumSafeAddress", arguments) as? FlutterError)?.code,
      "vault_unavailable")
    XCTAssertEqual(sessions.pairingExportBegins.count, 1)
    XCTAssertEqual((bridgeCall(messenger, "readAccountReveal", arguments) as? FlutterError)?.code,
      "vault_cancelled")
    onMain { XCTAssertFalse(bridge.hasAccountReveal) }
    XCTAssertNoThrow(try coordinator.storageGate.reserveRemoval().close())
    XCTAssertEqual(sessions.viewingInvalidations, 0)
  }

  func testBridgeQuantumSafeAccountAsksTheAccountCredentialAndSharesTheAccountDisplay() throws {
    var biometricChecks = 0
    let context = try preparedBridgePhrase(authenticateBiometricEnrollment: { _, _ in
      biometricChecks += 1
      return false
    })
    defer { closeBridgePhrase(context) }
    XCTAssertEqual(IOSVaultNetwork.selected, .mainnet)
    switchBridgeNetwork(context, to: .testnet)
    defer {
      if IOSVaultNetwork.selected != .mainnet { switchBridgeNetwork(context, to: .mainnet) }
      XCTAssertEqual(IOSVaultNetwork.selected, .mainnet)
    }
    XCTAssertEqual(IOSVaultNetwork.selected, .testnet)
    let eventsBefore = try securityLogEventCount(context.store)
    let arguments: [String: Any] = ["version": 1, "id": context.id]
    let replied = expectation(description: "Quantum-Safe keys account QR reply")
    var reply: Any?
    onMain {
      context.messenger.call("revealQuantumSafeAccount", arguments: arguments) {
        reply = $0
        replied.fulfill()
      }
    }
    waitForWalletPIN(in: context.presenter)
    XCTAssertEqual(onMainValue { context.messenger.credentialChallenge?["purpose"] as? String }, "authorize")
    XCTAssertEqual(context.sessions.pqAccountQrCalls, 0, "No seed is read before the credential")
    onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: context.presenter) }
    wait(for: [replied], timeout: 8)
    let value = try XCTUnwrap(reply as? [String: Any])
    XCTAssertEqual(Set(value.keys), ["version", "id", "display"])
    XCTAssertEqual(value["version"] as? Int, 1)
    XCTAssertEqual(value["id"] as? String, context.id)
    let expected = try XCTUnwrap((value["display"] as? FlutterStandardTypedData)?.data)
    let display = try XCTUnwrap(JSONSerialization.jsonObject(with: expected) as? [String: Any])
    XCTAssertEqual(display["kind"] as? String, "account")
    XCTAssertEqual(display["quantumStorage"] as? Bool, true)
    XCTAssertEqual(display["network"] as? String, "testnet")
    XCTAssertEqual((display["frames"] as? [Any])?.count, 2)
    XCTAssertEqual((display["coarserFrames"] as? [[Any]])?.map(\.count), [4, 8])
    XCTAssertEqual(biometricChecks, 0, "Credential-only signing policy; the phrase-only biometric rule does not apply")
    XCTAssertEqual(context.sessions.pqAccountQrCalls, 1)
    XCTAssertEqual(context.sessions.pqAccountQrValidRecords, 1)
    XCTAssertTrue(context.sessions.pairingExportBegins.isEmpty, "Not the verification-only account export")
    onMain { XCTAssertTrue(context.bridge.hasPrivateAccountDisplay) }

    let again = bridgeCall(context.messenger, "readAccountReveal", arguments) as? [String: Any]
    XCTAssertEqual((again?["display"] as? FlutterStandardTypedData)?.data, expected)
    XCTAssertEqual(context.sessions.pqAccountQrCalls, 1, "Reading the display does not derive again")

    var revoked: [String: Any]?
    onMain {
      context.messenger.outbound = { call in
        if call.method == "privacyRevoked" { revoked = call.arguments as? [String: Any] }
      }
      context.bridge.willResignActive()
    }
    XCTAssertEqual(revoked?["kind"] as? String, "account")
    XCTAssertEqual(revoked?["id"] as? String, context.id)
    XCTAssertEqual((bridgeCall(context.messenger, "readAccountReveal", arguments) as? FlutterError)?.code,
      "vault_cancelled")
    XCTAssertEqual((bridgeCall(context.messenger, "cancelAccountReveal", arguments) as? [String: Any])?["status"]
      as? String, "closed")
    onMain {
      context.bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: context.bridge)
      XCTAssertFalse(context.bridge.hasAccountReveal)
    }
    XCTAssertNoThrow(try context.coordinator.storageGate.reserveRemoval().close())
    XCTAssertFalse(IOSSecurityLogSource.methods.contains("revealQuantumSafeAccount"))
    XCTAssertNil(IOSSecurityLogSource.event(
      method: "revealQuantumSafeAccount", arguments: arguments, response: value))
    XCTAssertEqual(try securityLogEventCount(context.store), eventsBefore,
      "Showing the account QR with keys leaves no Security log entry, like the account QR")
  }

  func testBridgeQuantumSafeAccountPINBackReadsNoSeedAndLeavesNoDisplay() throws {
    let context = try preparedBridgePhrase()
    defer { closeBridgePhrase(context) }
    let arguments: [String: Any] = ["version": 1, "id": context.id]
    let replied = expectation(description: "PIN Back returns normal user cancellation")
    var response: Any?
    onMain {
      context.messenger.call("revealQuantumSafeAccount", arguments: arguments) {
        response = $0
        replied.fulfill()
      }
    }
    waitForWalletPIN(in: context.presenter)
    onMain {
      let controller = presentedWalletPIN(in: context.presenter)!
      XCTAssertEqual(requestCredentialBack(controller), .accepted)
    }
    wait(for: [replied], timeout: 8)
    let cancelled = response as? [String: Any]
    XCTAssertEqual(cancelled?["id"] as? String, context.id)
    XCTAssertEqual(cancelled?["status"] as? String, "cancelled")
    XCTAssertEqual(context.sessions.pqAccountQrCalls, 0)
    XCTAssertEqual((bridgeCall(context.messenger, "readAccountReveal", arguments) as? FlutterError)?.code,
      "vault_cancelled")
    let settled = expectation(for: NSPredicate { _, _ in
      self.onMainValue { !context.bridge.hasAccountReveal && !context.coordinator.isBusy }
    }, evaluatedWith: nil)
    wait(for: [settled], timeout: 8)
    XCTAssertFalse(context.coordinator.hasCleanupFault)
  }

  func testBridgeQuantumSafeAccountRefusalPublishesNoDisplay() throws {
    let admission = IOSRustAdmission(), sessions = FaultVaultSessions()
    let (coordinator, _, store, directory) = try actualMultiWalletCoordinatorWithStore(
      sessions: sessions, admission: admission)
    defer { try? FileManager.default.removeItem(at: directory) }
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    let context = try privacyWindow(bridge, messenger)
    defer { onMain { context.close() } }
    awaitPrivacyTuple(messenger)
    installFixedSelectedReauthorization(on: coordinator, store: store)
    sessions.pqAccountQrOverride = {
      VaultNativeFinishResult(status: 33, response: VaultMobileBuffer(data: nil, len: 0))
    }
    let arguments: [String: Any] = ["version": 1, "id": String(repeating: "e", count: 64)]
    // After admission the credential step union carries only its closed failure codes.
    XCTAssertEqual((bridgeCall(messenger, "revealQuantumSafeAccount", arguments) as? FlutterError)?.code,
      "vault_unavailable")
    XCTAssertEqual(sessions.pqAccountQrCalls, 1)
    XCTAssertTrue(sessions.pairingExportBegins.isEmpty)
    XCTAssertEqual((bridgeCall(messenger, "readAccountReveal", arguments) as? FlutterError)?.code,
      "vault_cancelled")
    onMain { XCTAssertFalse(bridge.hasAccountReveal) }
    XCTAssertNoThrow(try coordinator.storageGate.reserveRemoval().close())
    XCTAssertEqual(sessions.viewingInvalidations, 0)
  }

  private func bridgeCall(_ messenger: NativeBridgeTestMessenger, _ method: String, _ arguments: Any?) -> Any? {
    let done = expectation(description: "native MethodChannel replies to \(method)")
    var value: Any?
    onMain { messenger.call(method, arguments: arguments) { value = $0; done.fulfill() } }
    wait(for: [done], timeout: 8)
    return value
  }

  private struct BridgePINReviewContext {
    let bridge: NativeBridge
    let messenger: NativeBridgeTestMessenger
    let presenter: UIViewController
    let window: UIWindow
    let previous: UIWindow?
    let store: IOSMultiWalletStore
    let directory: URL
    let sessions: FaultVaultSessions
    let approval: [String: Any]
  }

  private struct BridgePhraseContext {
    let bridge: NativeBridge
    let messenger: NativeBridgeTestMessenger
    let presenter: UIViewController
    let window: UIWindow
    let previous: UIWindow?
    let coordinator: IOSVaultCoordinator
    let keychain: SyntheticWalletRootKeychain
    let store: IOSMultiWalletStore
    let directory: URL
    let sessions: FaultVaultSessions
    let id: String
  }

  private func preparedBridgePhrase(
    authenticateBiometricEnrollment: @escaping (
      IOSWalletCredentialIdentity, @escaping () -> Bool
    ) throws -> Bool = {
      try IOSVaultBiometrics.shared.authenticateIfEnabled($0, current: $1)
    }
  ) throws -> BridgePhraseContext {
    // The test host runs its real Flutter engine in this process. Its initial
    // privacyAttach must finish before this fixture binds the same Rust owner.
    let attached = expectation(for: NSPredicate { _, _ in
      self.onMainValue { NativeBridge.shared.testPrivacyPeerAttached }
    }, evaluatedWith: nil)
    wait(for: [attached], timeout: 8)
    guard onMainValue({ NativeBridge.shared.testPrivacyPeerAttached }) else {
      throw IOSVaultFailure.inactive
    }
    let bound = expectation(description: "application privacyAttach main turn drained")
    DispatchQueue.main.async { bound.fulfill() }
    wait(for: [bound], timeout: 8)
    let (store, keychain, directory) = try actualMultiWalletStore(
      authenticateBiometricEnrollment: authenticateBiometricEnrollment)
    let sessions = FaultVaultSessions()
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission,
      sessions: sessions, testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }, testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true },
      testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      presenter = UIViewController()
      window = UIWindow(windowScene: scene)
      window.rootViewController = presenter
      window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    return BridgePhraseContext(
      bridge: bridge, messenger: messenger, presenter: presenter, window: window,
      previous: previous, coordinator: coordinator, keychain: keychain,
      store: store, directory: directory, sessions: sessions,
      id: String(repeating: "8b", count: 32))
  }


  private func authenticateWordDisplay(_ context: BridgePhraseContext) {
    let ready = expectation(description: "fresh credential authorizes one word read")
    onMain {
      context.messenger.call("launchPhraseView", arguments: ["version": 1, "id": context.id]) { value in
        XCTAssertEqual((value as? [String: Any])?["status"] as? String, "readAuthorized")
        XCTAssertNil((value as? [String: Any])?["words"])
        ready.fulfill()
      }
    }
    waitForWalletPIN(in: context.presenter)
    onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: context.presenter) }
    wait(for: [ready], timeout: 8)
    XCTAssertEqual(context.sessions.phraseWrites, 0)
  }

  private func readWordDisplay(_ messenger: NativeBridgeTestMessenger, id: String,
                               terminal: @escaping ([String: Any]) -> Void) {
    let read = expectation(description: "one bounded public-fixture W reply")
    onMain {
      let fields: [String: Any] = ["version": 1, "id": id]
      messenger.wordCall("wordDisplay.phrase.awaitTerminal", arguments: fields) { value in
        guard let result = value as? [String: Any] else { XCTFail("Missing terminal result"); return }
        terminal(result)
      }
      messenger.wordCall("wordDisplay.phrase.consume", arguments: fields) { value in
        var result = value as? [String: Any]
        XCTAssertEqual(result?["status"] as? String, "words")
        XCTAssertEqual((result?["words"] as? [String])?.count, 24)
        result?.removeAll()
        read.fulfill()
      }
    }
    wait(for: [read], timeout: 8)
  }

  private func waitForWalletPIN(in presenter: UIViewController) {
    let shown = expectation(for: NSPredicate { _, _ in
      self.onMainValue { self.presentedWalletPIN(in: presenter) != nil }
    }, evaluatedWith: presenter)
    wait(for: [shown], timeout: 8)
  }

  private func presentedWalletPIN(in presenter: UIViewController) -> IOSCredentialPrompt? {
    NativeBridgeTestMessenger.forPresenter(presenter)?.bridge?.testCredentialPrompt
  }

  private func enterWalletPIN(_ digits: [Int], in presenter: UIViewController) {
    guard let peer = NativeBridgeTestMessenger.forPresenter(presenter) else {
      XCTFail("Missing original engine test peer"); return
    }
    let ready = expectation(for: NSPredicate { _, _ in
      peer.bridge?.testCredentialInputIsActive == true
    }, evaluatedWith: nil)
    wait(for: [ready], timeout: 2)
    guard digits.count == 6 else { return }
    let expected: CredentialProtocolTestClient.Submission = peer.credentialChallenge?["feedback"] as? String == "delayed" ? .busy : .accepted
    XCTAssertEqual(peer.submitCredential(digits.map { UInt8($0) + 0x30 }), expected)
  }

  private func enterProtocolPIN(_ digits: [Int], in prompt: IOSCredentialPrompt) {
    do {
      let peer = try CredentialProtocolTestClient.forPrompt(prompt)
      let ready = expectation(for: NSPredicate { _, _ in peer.active }, evaluatedWith: nil)
      wait(for: [ready], timeout: 2)
      guard digits.count == 6 else { return }
      XCTAssertEqual(peer.submit(digits.map { UInt8($0) + 0x30 }), .accepted)
    } catch { XCTFail("The native model peer could not submit") }
  }

  @discardableResult
  private func requestCredentialBack(_ prompt: IOSCredentialPrompt) -> CredentialProtocolTestClient.Submission {
    if let peer = NativeBridgeTestMessenger.forPrompt(prompt) {
      let names = peer.credentialChallenge?["actions"] as? [String] ?? []
      return peer.credentialAction(names.contains("back") ? .back : .cancel)
    }
    do {
      let peer = try CredentialProtocolTestClient.forPrompt(prompt)
      let names = peer.lastChallenge?["actions"] as? [String] ?? []
      return peer.action(names.contains("back") ? .back : .cancel)
    } catch { XCTFail("Missing original credential owner"); return .unavailable }
  }

  private func closeBridgePhrase(_ context: BridgePhraseContext) {
    onMain {
      if context.bridge.hasPhrasePresentation {
        context.bridge.resetSensitiveState()
      }
    }
    try? context.store.lock()
    try? FileManager.default.removeItem(at: context.directory)
    onMain {
      context.window.isHidden = true
      context.window.rootViewController = nil
      context.previous?.makeKey()
    }
  }

  private func onMainValue<T>(_ action: () -> T) -> T {
    if Thread.isMainThread { return action() }
    return DispatchQueue.main.sync(execute: action)
  }

  @discardableResult
  private func create(_ coordinator: IOSVaultCoordinator, expected: IOSVaultFailure? = nil,
                      deadline: TimeInterval? = nil) {
    let words = Data(repeating: 0, count: 47) + Data([102])
    let draft = words.withUnsafeBytes { vault_custody_restore($0.baseAddress, $0.count) }
    XCTAssertEqual(draft.status, 0)
    let done = expectation(description: "restored vault stored")
    onMain {
      coordinator.completeRestoredDraft(token: draft.lease,
        deadline: deadline ?? IOSMonotonicClock.now() + 300) { result in
        XCTAssertEqual(result.failure, expected)
        done.fulfill()
      }
    }
    wait(for: [done], timeout: 8)
  }

  @discardableResult
  private func export(
    _ coordinator: IOSVaultCoordinator, expected: IOSVaultFailure? = nil
  ) -> Data? {
    let done = expectation(description: "viewing-only account export")
    var value: Data?
    var handle: IOSVaultDisplayBuffer?
    onMain {
      coordinator.exportAccount(id: Self.accountRevealId) { result in
        XCTAssertEqual(result.failure, expected)
        handle = try? result.get()
        value = handle?.withBytes { Data(buffer: $0) }
        done.fulfill()
      }
    }
    wait(for: [done], timeout: 8)
    if let handle {
      discard(coordinator)
      XCTAssertNil(handle.withBytes { $0.count })
    }
    return value
  }

  @discardableResult
  private func revealQuantumSafe(
    _ coordinator: IOSVaultCoordinator, id: String = VaultTests.accountRevealId,
    account: Bool = false,
    expected: IOSVaultFailure? = nil, file: StaticString = #filePath, line: UInt = #line
  ) -> Data? {
    let done = expectation(description: "Quantum-Safe reveal settled")
    var value: Data?
    var handle: IOSVaultDisplayBuffer?
    onMain {
      let completion: IOSVaultCoordinator.AccountExportCompletion = { result in
        XCTAssertEqual(result.failure, expected, file: file, line: line)
        handle = try? result.get()
        value = handle?.withBytes { Data(buffer: $0) }
        done.fulfill()
      }
      if account { coordinator.revealQuantumSafeAccount(id: id, completion: completion) }
      else { coordinator.revealQuantumSafeAddress(id: id, completion: completion) }
    }
    wait(for: [done], timeout: 8)
    if let handle {
      discard(coordinator)
      XCTAssertNil(handle.withBytes { $0.count }, file: file, line: line)
    }
    return value
  }

  /// Testnet needs the vault's credential through the bridge; Mainnet does not.
  private func switchBridgeNetwork(_ context: BridgePhraseContext, to target: IOSVaultNetwork) {
    let session: IOSWalletSelectionSession
    do { session = try context.store.selectionSession() }
    catch { XCTFail("Selection session was unavailable before switch: \(error)"); return }
    let switched = expectation(description: "bridge switched to \(target.label)")
    onMain {
      context.messenger.call("networkSwitch", arguments: [
        "version": 2, "target": target.rawValue, "session": session.wire,
      ]) { value in
        XCTAssertEqual((value as? [String: Any])?["network"] as? Int, Int(target.rawValue))
        switched.fulfill()
      }
    }
    if target == .testnet {
      waitForWalletPIN(in: context.presenter)
      onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: context.presenter) }
    }
    wait(for: [switched], timeout: 8)
  }

  private func switchSelectedNetwork(
    _ coordinator: IOSVaultCoordinator, _ store: IOSMultiWalletStore, to target: IOSVaultNetwork
  ) {
    let finished = expectation(description: "coordinator switched to \(target.label)")
    let session: IOSWalletSelectionSession
    do { session = try store.selectionSession() }
    catch { XCTFail("Selection session was unavailable before switch: \(error)"); return }
    onMain {
      coordinator.switchNetwork(target, expectedSelectionSession: session, current: { true }) {
        XCTAssertNil($0.failure)
        finished.fulfill()
      }
    }
    wait(for: [finished], timeout: 8)
  }

  private func discard(_ coordinator: IOSVaultCoordinator, expected: IOSVaultFailure? = nil) {
    let done = expectation(description: "owned response and native lease released")
    onMain { coordinator.discardResponse { result in
      XCTAssertEqual(result.failure, expected)
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
  }

  private func awaitCleanup(_ coordinator: IOSVaultCoordinator, expected: IOSVaultFailure? = nil) {
    let done = expectation(description: "native worker cleanup acknowledged")
    onMain { coordinator.cancel { result in
      XCTAssertEqual(result.failure, expected)
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
  }

  private func draft(verified: Bool = true) -> (VaultNativeToken, Data) {
    let draft = vault_custody_create()
    XCTAssertEqual(draft.status, 0)
    if verified {
      XCTAssertNoThrow(try finishCreatedQuiz(draft.lease))
    }
    return (draft.lease, Data())
  }

  /// The public test mnemonic's Quantum-Safe address, from the fixture that the core Bonsai tests pin.
  private func publicQuantumSafeAddress() throws -> String {
    let url = try XCTUnwrap(
      Bundle(for: VaultTests.self).url(forResource: "pq-public-vault-testnet", withExtension: "json"))
    let fixture = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    XCTAssertEqual(fixture["schema"] as? String, "vizor.pq-public-vault.v1")
    return try XCTUnwrap(fixture["receiveAddress"] as? String)
  }

  private func fixture(_ name: String, _ ext: String) -> Data {
    let bundle = Bundle(for: VaultTests.self)
    let selectedName = IOSVaultNetwork.selected == .mainnet ? "mainnet-\(name)" : name
    let manifestName = IOSVaultNetwork.selected == .mainnet ? "mainnet-manifest" : "testnet-manifest"
    guard let url = bundle.url(forResource: selectedName, withExtension: ext),
          let manifestURL = bundle.url(forResource: manifestName, withExtension: "json"),
          let data = try? Data(contentsOf: url),
          let manifestData = try? Data(contentsOf: manifestURL),
          let manifest = try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
          manifest["network"] as? String == IOSVaultNetwork.selected.label,
          let files = manifest["files"] as? [String: Any],
          let entry = files["\(selectedName).\(ext)"] as? [String: Any],
          entry["bytes"] as? Int == data.count,
          let expectedHash = entry["sha256"] as? String,
          Data(SHA256.hash(data: data)).map({ String(format: "%02x", $0) }).joined() == expectedHash else {
      XCTFail("missing or altered \(IOSVaultNetwork.selected.label) fixture \(selectedName).\(ext)")
      return Data()
    }
    return data
  }


  private func currentAccountPairingDisplayFixture(store: IOSMultiWalletStore) throws -> Data {
    let intent = Data(repeating: 0xab, count: 32)
    let begun = intent.withUnsafeBytes {
      vault_custody_export_begin(IOSAccountExportKind.account.rawValue, $0.baseAddress, $0.count)
    }
    XCTAssertEqual(begun.status, 0)
    defer { _ = vault_custody_export_cancel(begun.lease) }
    let lease = withUnsafeBytes(of: begun.lease) { Data($0) }
    let pin = IOSWalletPIN()
    defer { pin.erase() }
    [UInt8(1), 2, 3, 4, 5, 6].forEach { _ = pin.append($0) }
    let verified = try store.verifySelectedOperation(
      pin: pin, lease: lease, selectedSession: store.selectionSession(),
      policy: .credential, deadline: IOSMonotonicClock.now() + 120, current: { true })
    XCTAssertEqual(verified.outcome, .ok)
    XCTAssertTrue(verified.continuation.isEmpty)
    let pairing = vault_custody_export_finish(begun.lease)
    defer { vault_mobile_free(pairing.response) }
    XCTAssertEqual(pairing.status, 0)
    let rendered = vault_custody_render_account(pairing.response.data, pairing.response.len)
    defer { vault_mobile_free(rendered.display) }
    XCTAssertEqual(rendered.status, 0)
    return Data(bytes: try XCTUnwrap(rendered.display.data), count: rendered.display.len)
  }

  private func nativeJSON(_ object: [String: Any]) -> [String: Any] {
    let data = try! JSONSerialization.data(withJSONObject: object)
    return data.withUnsafeBytes {
      let response = vault_mobile_call($0.baseAddress, $0.count)
      defer { vault_mobile_free(response) }
      let result = Data(bytes: response.data!, count: response.len)
      return try! JSONSerialization.jsonObject(with: result) as! [String: Any]
    }
  }

  private func onMain(_ action: () throws -> Void) rethrows {
    if Thread.isMainThread { try action() } else { try DispatchQueue.main.sync(execute: action) }
  }
}

// Public synthetic BIP39 entropy-zero records for the current network-bound format.
private enum CurrentCustodyFixture {
  static let testnetRecord = bytes("565a4f464656310000010200000000010000000000000000000000000000000000000000000000000000000000000000275e8f875703f3e575376f44233cff14d7feb0e4f9ec18838b0587a2c4129d44")
  static let mainnetRecord = bytes("565a4f4646563100000101000000000100000000000000000000000000000000000000000000000000000000000000000213d2bcd0895a303067930e5bda1fe79057b95da0b42fff7adefdd915ca44df")

  static func bytes(_ hex: String) -> Data {
    Data(stride(from: 0, to: hex.count, by: 2).map { index -> UInt8 in
      let start = hex.index(hex.startIndex, offsetBy: index)
      return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
    })
  }

  static func attributes(_ identity: IOSVaultIdentity) -> [String: Any] {
    var values = IOSVaultQueries.addition(Data([0]) as CFData, context: LAContext(), identity: identity)! as! [String: Any]
    values.removeValue(forKey: kSecValueData as String)
    values.removeValue(forKey: kSecUseAuthenticationContext as String)
    values[kSecAttrAccessible as String] = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
    return values
  }

  /// A protected, backup-excluded real marker file with exact bytes.
  static func writeMarker(_ bytes: Data, in directory: URL, protection: SyntheticVaultFileProtection) throws {
    let excluded: URLResourceValues = { var values = URLResourceValues(); values.isExcludedFromBackup = true; return values }()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    try protection.apply(directory)
    var folder = directory; try folder.setResourceValues(excluded)
    let path = directory.appendingPathComponent("vault.expected")
    XCTAssertTrue(FileManager.default.createFile(atPath: path.path, contents: bytes, attributes: [.posixPermissions: 0o600]))
    try protection.apply(path)
    var file = path; try file.setResourceValues(excluded)
  }
}

/// Test-only Keychain keyed by service and account. No OS authentication is
/// modelled; reads record the exact context and reason only.
private final class NetworkVaultKeychain: IOSVaultKeychain {
  private struct Item { var data: Data; var attributes: [String: Any] }
  private let lock = NSLock()
  private var items: [String: Item] = [:]
  private(set) var events: [String] = []
  private(set) var reads: [(identity: String, context: LAContext, reason: String)] = []
  private(set) var queriedIdentities: [String] = []
  private func requireCurrent(_ key: String) -> Bool {
    lock.lock(); queriedIdentities.append(key); lock.unlock()
    let current = (IOSVaultIdentity.known + IOSVaultIdentity.known).map(Self.key).contains(key)
    XCTAssertTrue(current, "Obsolete custody must never be queried, read or deleted")
    return current
  }
  var readStatus: [String: OSStatus] = [:]
  var inventoryStatus: [String: OSStatus] = [:]
  var deleteStatus: [String: OSStatus] = [:]
  var addStatus: OSStatus?
  var onRead: ((String) -> Void)?
  var onInventory: ((String) -> Void)?

  static func key(_ identity: IOSVaultIdentity) -> String { "\(identity.service)|\(identity.account)" }
  private static func key(_ values: [String: Any]) -> String {
    "\(values[kSecAttrService as String] as! String)|\(values[kSecAttrAccount as String] as! String)"
  }

  func seed(_ identity: IOSVaultIdentity, _ data: Data) {
    lock.lock(); defer { lock.unlock() }
    items[Self.key(identity)] = Item(data: data, attributes: CurrentCustodyFixture.attributes(identity))
  }
  func data(_ identity: IOSVaultIdentity) -> Data? {
    lock.lock(); defer { lock.unlock() }
    return items[Self.key(identity)]?.data
  }
  func attributes(_ identity: IOSVaultIdentity) -> [String: Any]? {
    lock.lock(); defer { lock.unlock() }
    return items[Self.key(identity)]?.attributes
  }
  var identities: Set<String> { lock.lock(); defer { lock.unlock() }; return Set(items.keys) }

  func add(_ query: CFDictionary) -> OSStatus {
    var values = query as! [String: Any]
    let context = values.removeValue(forKey: kSecUseAuthenticationContext as String) as! LAContext
    XCTAssertTrue(context.interactionNotAllowed)
    XCTAssertEqual(context.touchIDAuthenticationAllowableReuseDuration, 0)
    let key = Self.key(values)
    guard requireCurrent(key) else { return errSecParam }
    lock.lock(); defer { lock.unlock() }
    events.append("add:\(key)")
    if let addStatus { return addStatus }
    guard items[key] == nil else { return errSecDuplicateItem }
    let value = values.removeValue(forKey: kSecValueData as String) as! CFData
    values[kSecAttrAccessible as String] = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
    items[key] = Item(data: Data(bytes: CFDataGetBytePtr(value)!, count: CFDataGetLength(value)), attributes: values)
    return errSecSuccess
  }

  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    let values = query as! [String: Any]
    let context = values[kSecUseAuthenticationContext as String] as! LAContext
    let key = Self.key(values)
    guard requireCurrent(key) else { return (errSecParam, nil) }
    let returnsData = values[kSecReturnData as String] as? Bool == true
    let returnsAttributes = values[kSecReturnAttributes as String] as? Bool == true
    guard returnsData else {
      XCTAssertNil(values[kSecReturnData as String])
      lock.lock()
      let item = items[key]
      let status = inventoryStatus[key]
      let hook = onInventory
      lock.unlock()
      hook?(key)
      if let status, item != nil { return (status, nil) }
      return item.map { (errSecSuccess, $0.attributes as CFDictionary) } ?? (errSecItemNotFound, nil)
    }
    XCTAssertFalse(context.interactionNotAllowed)
    XCTAssertTrue(returnsAttributes)
    lock.lock()
    events.append("read:\(key)")
    reads.append((key, context, context.localizedReason))
    let status = readStatus[key]
    let item = items[key]
    let hook = onRead
    lock.unlock()
    hook?(key)
    if let status { return (status, nil) }
    guard let item else { return (errSecItemNotFound, nil) }
    var result = item.attributes
    result[kSecValueData as String] = item.data as CFData
    return (errSecSuccess, result as CFDictionary)
  }

  func delete(_ query: CFDictionary) -> OSStatus {
    let values = query as! [String: Any]
    XCTAssertNil(values[kSecValueData as String])
    let key = Self.key(values)
    guard requireCurrent(key) else { return errSecParam }
    lock.lock(); defer { lock.unlock() }
    events.append("delete:\(key)")
    if let status = deleteStatus[key] { return status }
    return items.removeValue(forKey: key) == nil ? errSecItemNotFound : errSecSuccess
  }
}

private enum TestPairingDecodeError: Error {
  case invalid
  case emptyFrames
  case tooManyFrames(Int)
  case frameKeys(index: Int, keys: [String])
  case frameSize(index: Int, value: Any.Type?)
  case frameModules(index: Int, size: Int, value: Any.Type?)
  case frameModuleCount(index: Int, size: Int, count: Int)
  case frameModuleAlphabet(index: Int, size: Int)
}

private struct TestCborReader {
  private let bytes: [UInt8]
  private(set) var offset = 0

  init(_ data: Data) { bytes = Array(data) }

  mutating func array() throws -> Int { try value(major: 4) }
  mutating func map() throws -> Int { try value(major: 5) }
  mutating func unsigned() throws -> Int { try value(major: 0) }

  mutating func data() throws -> Data {
    let count = try value(major: 2)
    guard count >= 0, offset <= bytes.count, count <= bytes.count - offset else {
      throw TestPairingDecodeError.invalid
    }
    defer { offset += count }
    return Data(bytes[offset..<(offset + count)])
  }

  mutating func string() throws -> String {
    guard let value = String(data: try data(major: 3), encoding: .utf8) else {
      throw TestPairingDecodeError.invalid
    }
    return value
  }

  mutating func finish() throws {
    guard offset == bytes.count else { throw TestPairingDecodeError.invalid }
  }

  private mutating func data(major: UInt8) throws -> Data {
    let count = try value(major: major)
    guard count >= 0, offset <= bytes.count, count <= bytes.count - offset else {
      throw TestPairingDecodeError.invalid
    }
    defer { offset += count }
    return Data(bytes[offset..<(offset + count)])
  }

  private mutating func value(major: UInt8) throws -> Int {
    guard offset < bytes.count else { throw TestPairingDecodeError.invalid }
    let head = bytes[offset]
    offset += 1
    guard head >> 5 == major else { throw TestPairingDecodeError.invalid }
    let additional = head & 0x1f
    if additional < 24 { return Int(additional) }
    let count: Int
    switch additional {
    case 24: count = 1
    case 25: count = 2
    case 26: count = 4
    case 27: count = 8
    default: throw TestPairingDecodeError.invalid
    }
    guard offset <= bytes.count, count <= bytes.count - offset else {
      throw TestPairingDecodeError.invalid
    }
    var value: UInt64 = 0
    for byte in bytes[offset..<(offset + count)] { value = (value << 8) | UInt64(byte) }
    offset += count
    guard value <= UInt64(Int.max) else { throw TestPairingDecodeError.invalid }
    return Int(value)
  }
}

private struct TestAccountExport {
  let fieldCount: Int
  let displayName: String?
  let identityBytes: Data
  let network: Int
  let seedFingerprint: Data
  let accountCommitment: Data

  init(_ bytes: Data) throws {
    var reader = TestCborReader(bytes)
    let fields = try reader.map()
    fieldCount = fields
    guard (5...8).contains(fields),
          try reader.unsigned() == 2 else { throw TestPairingDecodeError.invalid }
    network = try reader.unsigned()
    guard [1, 2].contains(network),
          try reader.unsigned() == 3, try reader.unsigned() == 0,
          try reader.unsigned() == 4 else { throw TestPairingDecodeError.invalid }
    seedFingerprint = try reader.data()
    guard try reader.unsigned() == 5 else { throw TestPairingDecodeError.invalid }
    let ufvk = try reader.string()
    guard !ufvk.isEmpty, ufvk.utf8.count <= 1024,
          try reader.unsigned() == 6 else { throw TestPairingDecodeError.invalid }
    accountCommitment = try reader.data()
    identityBytes = Data([0xa5]) + bytes.dropFirst().prefix(reader.offset - 1)
    var name: String?
    var lastKey = 6
    for _ in 5..<fields {
      let key = try reader.unsigned()
      guard key > lastKey else { throw TestPairingDecodeError.invalid }
      lastKey = key
      switch key {
      case 21:
        let value = try reader.string()
        guard !value.isEmpty, value.utf8.count <= 64 else { throw TestPairingDecodeError.invalid }
        name = value
      default: throw TestPairingDecodeError.invalid
      }
    }
    displayName = name
    try reader.finish()
    guard seedFingerprint.count == 32, accountCommitment.count == 32 else {
      throw TestPairingDecodeError.invalid
    }
  }
}

private enum TestPairingQr {
  static func evidence(frames: [[String: Any]], expected: Data) throws -> Data {
    guard !frames.isEmpty else { throw TestPairingDecodeError.emptyFrames }
    guard frames.count == 2 else { throw TestPairingDecodeError.tooManyFrames(frames.count) }
    for (index, frame) in frames.enumerated() {
      try validateFrame(frame, index: index)
    }
    return try JSONSerialization.data(withJSONObject: [
      "schema": "vault.ios-pairing-qr-evidence.v1",
      "syntheticOnly": true,
      "expectedCbor": expected.hex,
      "frames": frames,
    ], options: [.prettyPrinted, .sortedKeys])
  }

  static func validateFrame(_ frame: [String: Any], index: Int) throws {
    let keys = frame.keys.sorted()
    guard Set(keys) == ["size", "modules"] else {
      throw TestPairingDecodeError.frameKeys(index: index, keys: keys)
    }
    guard let size = frame["size"] as? Int, (21...117).contains(size) else {
      throw TestPairingDecodeError.frameSize(
        index: index, value: frame["size"].map { type(of: $0) }
      )
    }
    guard let modules = frame["modules"] as? String else {
      throw TestPairingDecodeError.frameModules(
        index: index, size: size, value: frame["modules"].map { type(of: $0) }
      )
    }
    guard modules.utf8.count == size * size else {
      throw TestPairingDecodeError.frameModuleCount(
        index: index, size: size, count: modules.utf8.count
      )
    }
    guard modules.utf8.allSatisfy({ $0 == 48 || $0 == 49 }) else {
      throw TestPairingDecodeError.frameModuleAlphabet(index: index, size: size)
    }
  }
}

private extension Data {
  var hex: String { map { String(format: "%02x", $0) }.joined() }
}

private extension Result {
  var failure: Failure? {
    if case .failure(let failure) = self { return failure }
    return nil
  }
}

/// Records real FlutterMethodChannel connection retirement without aborting the
/// process, so an off-platform call is an ordinary failing regression assertion.
private final class CameraChannelRecorder {
  private let lock = NSLock()
  private var retired: [(String, Bool)] = []
  private var releases: [Bool] = []
  var onRetire: (() -> Void)?
  var onRelease: (() -> Void)?
  func retire(_ channel: String) {
    lock.lock(); retired.append((channel, Thread.isMainThread)); let callback = onRetire; lock.unlock()
    callback?()
  }
  func release() {
    lock.lock(); releases.append(Thread.isMainThread); let callback = onRelease; lock.unlock()
    callback?()
  }
  var retirements: [(String, Bool)] { lock.lock(); defer { lock.unlock() }; return retired }
  var releaseThreads: [Bool] { lock.lock(); defer { lock.unlock() }; return releases }
}

private final class CameraThreadMessenger: NSObject, FlutterBinaryMessenger {
  let record: CameraChannelRecorder
  private let lock = NSLock()
  private var handlers: [String: FlutterBinaryMessageHandler] = [:]
  private var connections: [Int64: String] = [:]
  private var nextConnection: Int64 = 1
  init(_ record: CameraChannelRecorder) { self.record = record }
  deinit { record.release() }
  func send(onChannel channel: String, message: Data?) {}
  func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply?) { callback?(nil) }
  func setMessageHandlerOnChannel(_ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler?) -> Int64 {
    lock.lock(); handlers[channel] = handler
    let connection = nextConnection; nextConnection += 1
    connections[connection] = channel; lock.unlock()
    if handler == nil { record.retire(channel) }
    return connection
  }
  func cleanUpConnection(_ connection: Int64) {
    lock.lock(); let channel = connections.removeValue(forKey: connection)
    if let channel { handlers[channel] = nil }; lock.unlock()
    if let channel { record.retire(channel) }
  }
  func hasHandler(_ channel: String) -> Bool {
    lock.lock(); defer { lock.unlock() }; return handlers[channel] != nil
  }
  func stop(_ channel: String) {
    lock.lock(); let handler = handlers[channel]; lock.unlock()
    let codec = FlutterStandardMethodCodec.sharedInstance()
    handler?(codec.encode(FlutterMethodCall(methodName: "stop", arguments: nil))) { _ in }
  }
}

private final class CameraPlatformViewBox {
  var value: IOSQrCameraPlatformView?
}

final class QrCameraTeardownTests: XCTestCase {
  private func onMain(_ body: () -> Void) {
    if Thread.isMainThread { body() } else { DispatchQueue.main.sync(execute: body) }
  }
  private func bridge() -> NativeBridge {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission)
    return NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission)
  }
  private func checkLastRelease(queue: DispatchQueue?, explicitStop: Bool = false) {
    let record = CameraChannelRecorder(), box = CameraPlatformViewBox()
    let retired = expectation(description: "exact channel retired")
    let messengerReleased = expectation(description: "channel's final messenger ownership released")
    record.onRetire = { retired.fulfill() }; record.onRelease = { messengerReleased.fulfill() }
    weak var platform: IOSQrCameraPlatformView?
    weak var preview: UIView?
    onMain {
      autoreleasepool {
        let messenger = CameraThreadMessenger(record)
        box.value = IOSQrCameraPlatformView(frame: CGRect(x: 0, y: 0, width: 64, height: 64),
          viewId: 4101, arguments: nil, messenger: messenger, bridge: bridge())
        platform = box.value; preview = box.value?.view()
        if explicitStop {
          messenger.stop("com.keplr.vizor.vault/qr-camera/4101")
          messenger.stop("com.keplr.vizor.vault/qr-camera/4101")
        }
      }
    }
    let released = expectation(description: "platform final release origin")
    let drop = {
      autoreleasepool { box.value = nil }
      XCTAssertNil(platform, "The platform view must not escape its deinit")
      released.fulfill()
    }
    if let queue { queue.async(execute: drop) } else { onMain(drop) }
    wait(for: [released, retired, messengerReleased], timeout: 8)
    XCTAssertEqual(record.retirements.map { $0.0 }, ["com.keplr.vizor.vault/qr-camera/4101"])
    XCTAssertEqual(record.retirements.map { $0.1 }, [true], "Flutter connection removal must use the platform thread")
    XCTAssertEqual(record.releaseThreads, [true], "The final channel-owned messenger reference must be released on main")
    let previewReleased = expectation(description: "native preview and empty capture shutdown drain")
    func observeDrain(_ remaining: Int) {
      if preview == nil { previewReleased.fulfill(); return }
      guard remaining > 0 else { XCTFail("Preview retained after actual queue teardown"); previewReleased.fulfill(); return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { observeDrain(remaining - 1) }
    }
    onMain { observeDrain(200) }
    wait(for: [previewReleased], timeout: 4)
  }
  func testVideoAutoreleaseFinalReleaseRetiresRealChannelOnMain() {
    checkLastRelease(queue: DispatchQueue(label: "vault.qr.preview.test-release"))
  }
  func testMetadataAutoreleaseFinalReleaseRetiresRealChannelOnMain() {
    checkLastRelease(queue: DispatchQueue(label: "vault.qr.metadata.test-release"))
  }
  func testSessionAutoreleaseFinalReleaseRetiresRealChannelOnMain() {
    checkLastRelease(queue: DispatchQueue(label: "vault.qr.session.test-release"))
  }
  func testMainFinalReleaseRetiresInline() { checkLastRelease(queue: nil) }
  func testRepeatedExplicitStopThenWorkerFinalReleaseJoinsExistingShutdown() {
    checkLastRelease(queue: DispatchQueue(label: "vault.qr.preview.test-stop-release"), explicitStop: true)
  }
  func testDeferredOldChannelRetirementPreservesSuccessor() {
    let record = CameraChannelRecorder(), old = CameraPlatformViewBox(), next = CameraPlatformViewBox()
    let retired = expectation(description: "two exact channel retirements"); retired.expectedFulfillmentCount = 2
    record.onRetire = { retired.fulfill() }
    var messenger: CameraThreadMessenger!
    let firstRetired = expectation(description: "old view released")
    onMain {
      messenger = CameraThreadMessenger(record)
      let native = bridge()
      old.value = IOSQrCameraPlatformView(frame: .zero, viewId: 4102, arguments: nil, messenger: messenger, bridge: native)
      next.value = IOSQrCameraPlatformView(frame: .zero, viewId: 4103, arguments: nil, messenger: messenger, bridge: native)
    }
    DispatchQueue(label: "vault.qr.preview.test-successor").async {
      autoreleasepool { old.value = nil }
      DispatchQueue.main.async {
        XCTAssertFalse(messenger.hasHandler("com.keplr.vizor.vault/qr-camera/4102"))
        XCTAssertTrue(messenger.hasHandler("com.keplr.vizor.vault/qr-camera/4103"))
        messenger.stop("com.keplr.vizor.vault/qr-camera/4103")
        next.value = nil; firstRetired.fulfill()
      }
    }
    wait(for: [firstRetired, retired], timeout: 8)
    XCTAssertEqual(record.retirements.map { $0.0 }.sorted(),
      ["com.keplr.vizor.vault/qr-camera/4102", "com.keplr.vizor.vault/qr-camera/4103"])
    XCTAssertTrue(record.retirements.allSatisfy { $0.1 })
    onMain { messenger = nil }
  }
}


extension VaultTests {
  func testSigningKeychainClassificationUsesGenericFailureClasses() {
    let cases: [(OSStatus, IOSVaultFailure)] = [
      (errSecUserCanceled, .cancelled), (errSecAuthFailed, .denied),
      (errSecInteractionNotAllowed, .unavailable), (errSecNotAvailable, .unavailable),
    ]
    for (status, expected) in cases {
      XCTAssertEqual(IOSVaultFailure.keychain(status), expected)
    }
    XCTAssertEqual(IOSVaultFailure.keychain(errSecDecode), .corrupt)
  }

  func testInactiveCameraPermissionQueryIsNotReportedAsPermissionDenial() {
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations())
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: IOSRustAdmission(),
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    onMain {
      bridge.requestCameraPermission { outcome in
        XCTAssertEqual(outcome.failure, .inactive)
        if case .success = outcome { XCTFail("Inactive is not an OS permission decision") }
      }
    }
  }

}

// Coordinator fault tests explicitly release the new observer/consume gate;
// product callers cannot request an eager protected phrase read.
private extension IOSVaultCoordinator {
  func revealTestPhrase(id: String, conceal: @escaping (IOSVaultFailure) -> Void,
                       diagnostics: IOSPhraseDiagnosticTrace? = nil,
                       completion: @escaping PhraseCompletion) {
    revealPhrase(id: id, conceal: conceal, diagnostics: diagnostics,
      readAuthorized: { _ = self.consumePhrase(id: id) }, completion: completion)
  }
}


final class PrivateWorkRootDrainTests: XCTestCase {
  func testTerminalReplyKeepsExclusionAfterExactPrivateChildDrainWithoutGrantingStorageUse() throws {
    let gate = IOSVaultStorageGate(), work = IOSTestPrivateWork()
    let effects = IOSPrivateWorkEffects { _ in work }
    let root = try gate.reserveOwner(), child = try root.acquireUse()
    let registration = try XCTUnwrap(effects.bind(VAULT_WORK_ADDRESS_SCAN, root: root,
      protect: { XCTFail("Clean root") }, retire: { _ in root.close() }))
    let reply = try XCTUnwrap(root.retainTerminalReply())
    root.close()
    XCTAssertEqual(work.pending, [registration.ticket])
    child.close()
    XCTAssertTrue(work.pending.isEmpty, "Private completion requires the real last child")
    XCTAssertFalse(reply.isCurrent, "Public reply exclusion cannot access storage")
    XCTAssertThrowsError(try gate.reserveOwner())
    XCTAssertThrowsError(try gate.reserveRemoval())
    reply.close()
    let removal = try gate.reserveRemoval(); removal.close()
  }

  func testRetirementJoinRequiresEveryNativeReceiptAndActualRootChildDrain() throws {
    for failEnd in [false, true] {
      let gate = IOSVaultStorageGate(), root = try gate.reserveOwner(), child = try root.acquireUse()
      let work = IOSTestPrivateWork(), effects = IOSPrivateWorkEffects { _ in work }
      let parent = try XCTUnwrap(effects.bind(VAULT_WORK_CREDENTIAL, root: root, protect: {}, retire: { _ in root.close() }))
      let operation = try XCTUnwrap(effects.begin(VAULT_WORK_CREDENTIAL, retire: { _ in }))
      XCTAssertTrue(effects.ownsRoot(root)); XCTAssertTrue(effects.hasLiveWork)
      work.retirements[parent.ticket] = .lock; work.retirements[operation.ticket] = .lock
      work.failEnd = failEnd
      var joined: Bool?
      effects.applyRetirementsAndJoin { joined = $0 }
      XCTAssertNil(joined); XCTAssertFalse(effects.hasLiveWork)
      _ = operation.end(confirmed: true)
      XCTAssertNil(joined)
      child.close()
      XCTAssertEqual(joined, !failEnd)
      XCTAssertFalse(effects.hasWork); XCTAssertFalse(effects.ownsRoot(root))
    }
  }

  func testTerminalReceiptWaitsForEveryChildAndRemainsExactAfterReplacement() throws {
    let gate = IOSVaultStorageGate(), owner = try gate.reserveOwner()
    let first = try owner.acquireUse(), second = try owner.acquireUse()
    var receipts: [Bool] = []
    owner.whenDrained { receipts.append($0) }
    owner.close(); first.close(); owner.close()
    XCTAssertTrue(receipts.isEmpty)
    second.close(); second.close(); owner.close()
    XCTAssertEqual(receipts, [true])
    let successor = try gate.reserveOwner()
    var late: Bool?
    owner.whenDrained { late = $0 }
    XCTAssertEqual(late, true)
    XCTAssertTrue(successor.isCurrent)
    successor.close()
  }

  func testAbandonmentKeepsChildDebtAndReportsAnUncertainDrain() throws {
    let gate = IOSVaultStorageGate(), owner = try gate.reserveOwner()
    let child = try owner.acquireUse()
    var receipt: Bool?
    owner.whenDrained { receipt = $0 }
    owner.abandon()
    XCTAssertNil(receipt)
    XCTAssertTrue(gate.hasCleanupFault)
    child.close()
    XCTAssertEqual(receipt, false)
  }

  func testDrainCallbackCanReenterTheGateAndNeverReleasesItsSuccessor() throws {
    let gate = IOSVaultStorageGate(), owner = try gate.reserveOwner()
    var successor: IOSVaultStorageGate.Owner?
    owner.whenDrained {
      XCTAssertTrue($0)
      successor = try? gate.reserveOwner()
    }
    owner.close(); owner.close()
    XCTAssertTrue(try XCTUnwrap(successor).isCurrent)
    successor?.close()
  }

  func testAcceptedChildCloseAfterDrainDeliversTheSameTerminalReceipt() throws {
    let gate = IOSVaultStorageGate(), owner = try gate.reserveOwner()
    let child = try owner.acquireUse()
    var receipt: Bool?
    owner.whenDrained { receipt = $0 }
    owner.close()
    XCTAssertNil(receipt)
    XCTAssertTrue(child.closeAfterDrain())
    XCTAssertEqual(receipt, true)
    XCTAssertFalse(child.closeAfterDrain())
  }

  func testRustRetirementCannotEndWorkBeforeTheResourceRootDrains() throws {
    let gate = IOSVaultStorageGate(), owner = try gate.reserveOwner()
    let child = try owner.acquireUse()
    let work = IOSTestPrivateWork(), effects = IOSPrivateWorkEffects { _ in work }
    let registration = try XCTUnwrap(effects.bind(VAULT_WORK_UNIFIED_SCAN, root: owner,
      protect: { XCTFail("Clean drain") }, retire: { _ in owner.close() }))
    XCTAssertTrue(owner.privateWork === registration)
    XCTAssertEqual(registration.kind, VAULT_WORK_UNIFIED_SCAN)
    XCTAssertNil(effects.bind(VAULT_WORK_SIGNING_ROUND, root: owner, protect: {}, retire: { _ in }))
    work.retirements[registration.ticket] = .background
    effects.applyRetirements()
    XCTAssertEqual(work.pending, Set([registration.ticket]))
    child.close()
    XCTAssertTrue(work.pending.isEmpty)
    XCTAssertFalse(work.faulted)
  }
}

final class PrivateCredentialWorkTests: XCTestCase {
  private func onMain(_ body: () -> Void) {
    if Thread.isMainThread { body() } else { DispatchQueue.main.sync(execute: body) }
  }

  func testRustRetirementWaitsForTheExactPurposeAndCannotRetireItsSuccessor() {
    onMain {
      let work = IOSTestPrivateWork()
      var kinds: [UInt32] = [], cancellations = 0
      var reasons: [String] = []
      let effects = IOSPrivateWorkEffects { kinds.append($0); return work }
      let owner = IOSCredentialOperationOwner(workEffects: effects, safe: { true }, selectedSession: { nil },
        sendRevoked: { _, reason in reasons.append(reason) })
      let first = String(repeating: "1", count: 64), second = String(repeating: "2", count: 64)
      XCTAssertTrue(owner.begin(id: first, current: { true }, cancel: { _, _ in cancellations += 1; return true }, reply: { _ in }))
      let ticket = work.pending.first!
      XCTAssertEqual(kinds, [VAULT_WORK_CREDENTIAL])
      effects.applyRetirements()
      XCTAssertEqual(cancellations, 0)
      work.retirements[ticket] = .lock
      effects.applyRetirements(); effects.applyRetirements()
      XCTAssertEqual(cancellations, 1)
      XCTAssertEqual(reasons, ["lock"])
      XCTAssertEqual(work.pending, Set([ticket]))
      owner.complete(id: first, value: ["status": "cancelled"])
      XCTAssertTrue(work.pending.isEmpty)
      XCTAssertTrue(owner.begin(id: second, current: { true }, cancel: { _, _ in XCTFail("Successor was not retired"); return true }, reply: { _ in }))
      effects.applyRetirements()
      XCTAssertEqual(owner.operationID, second)
      owner.complete(id: second, value: ["status": "completed"])
      XCTAssertTrue(work.pending.isEmpty)
      XCTAssertFalse(work.faulted)
    }
  }

  func testRustRefusalDoesNotAdmitACredentialParent() {
    onMain {
      let work = IOSTestPrivateWork(); work.refuseBegin = true
      let owner = IOSCredentialOperationOwner(workEffects: IOSPrivateWorkEffects { _ in work },
        safe: { true }, selectedSession: { nil }, sendRevoked: { _, _ in })
      var reply: [String: Any]?
      XCTAssertFalse(owner.begin(id: String(repeating: "1", count: 64), current: { true },
        cancel: { _, _ in XCTFail("No parent admitted"); return true }, reply: { reply = $0 as? [String: Any] }))
      XCTAssertEqual(reply?["code"] as? String, "busy")
      XCTAssertNil(owner.operationID)
      XCTAssertTrue(work.pending.isEmpty)
    }
  }

  func testUncertainPurposeCleanupPoisonsTheSharedRegistry() {
    onMain {
      let work = IOSTestPrivateWork()
      let owner = IOSCredentialOperationOwner(workEffects: IOSPrivateWorkEffects { _ in work },
        safe: { true }, selectedSession: { nil }, sendRevoked: { _, _ in })
      let id = String(repeating: "1", count: 64)
      var reply: [String: Any]?
      XCTAssertTrue(owner.begin(id: id, current: { true }, cancel: { _, _ in true }, reply: { reply = $0 as? [String: Any] }))
      owner.complete(id: id, value: FlutterError(code: "vault_storage", message: nil, details: nil))
      XCTAssertEqual(reply?["code"] as? String, "cleanupUncertain")
      XCTAssertTrue(work.faulted)
      XCTAssertTrue(work.pending.isEmpty)
      XCTAssertFalse(owner.begin(id: String(repeating: "2", count: 64), current: { true }, cancel: { _, _ in true }, reply: { _ in }))
    }
  }

  func testFailedRegistryEndCannotPublishAHealthyCompletion() {
    onMain {
      let work = IOSTestPrivateWork(); work.failEnd = true
      let owner = IOSCredentialOperationOwner(workEffects: IOSPrivateWorkEffects { _ in work },
        safe: { true }, selectedSession: { nil }, sendRevoked: { _, _ in })
      let id = String(repeating: "1", count: 64)
      var reply: [String: Any]?
      XCTAssertTrue(owner.begin(id: id, current: { true }, cancel: { _, _ in true }, reply: { reply = $0 as? [String: Any] }))
      owner.complete(id: id, value: ["status": "completed"])
      XCTAssertEqual(reply?["code"] as? String, "cleanupUncertain")
      XCTAssertTrue(work.faulted)
      XCTAssertNil(owner.operationID)
    }
  }

  func testPromptSettlementReentryEndsOnlyTheOriginalCredentialTicket() throws {
    var failure: Error?
    onMain {
      do {
        let work = IOSTestPrivateWork()
        let owner = IOSCredentialOperationOwner(workEffects: IOSPrivateWorkEffects { _ in work },
          safe: { true }, selectedSession: { nil }, sendRevoked: { _, _ in })
        let id = String(repeating: "1", count: 64)
        var terminal: [[String: Any]] = []
        XCTAssertTrue(owner.begin(id: id, current: { true }, cancel: { _, _ in true }, reply: {
          if let value = $0 as? [String: Any], value["next"] as? String != "needCredential" { terminal.append(value) }
        }))
        let prompt = IOSCredentialPrompt(purpose: .unlock, completion: { _ in })
        try owner.bind(prompt, current: { true }, settled: { owner.complete(id: id, value: ["status": "completed"]) })
        owner.complete(id: id, value: ["status": "completed"])
        XCTAssertTrue(work.pending.isEmpty)
        XCTAssertFalse(work.faulted)
        XCTAssertNil(owner.operationID)
        owner.complete(id: id, value: ["status": "completed"])
        XCTAssertTrue(work.pending.isEmpty)
        XCTAssertFalse(work.faulted)
        // The initial challenge consumed its own reply. A late exact revoke
        // observer sees the single healthy retained terminal, not a rewrite.
        let packet = try XCTUnwrap(IOSCredentialWirePacket(FlutterStandardMethodCodec.sharedInstance().encode(
          FlutterMethodCall(methodName: "revoke", arguments: ["version": 1, "operation": id]))))
        defer { packet.finish() }
        let fields = try XCTUnwrap(packet.methodCall()).1
        owner.handle("revoke", fields: fields, packet: packet) {
          if let value = $0 as? [String: Any] { terminal.append(value) }
        }
        XCTAssertEqual(terminal.count, 1)
        XCTAssertEqual(terminal.first?["next"] as? String, "done")
      } catch { failure = error }
    }
    if let failure { throw failure }
  }
}

final class PrivateWorkEffectsTests: XCTestCase {
  func testExpiredJoinFaultsUndrainedWorkWithoutClaimingAnEndReceipt() {
    let work = IOSTestPrivateWork(), effects = IOSPrivateWorkEffects { _ in work }
    let held = effects.begin(VAULT_WORK_CREDENTIAL) { _ in }!
    var replies = 0
    let expire = effects.applyRetirementsAndJoin { clean in XCTAssertFalse(clean); replies += 1 }
    let later = effects.begin(VAULT_WORK_SETUP) { _ in }!
    expire(); expire()
    XCTAssertEqual(replies, 1)
    XCTAssertTrue(work.faulted)
    XCTAssertEqual(work.pending, [held.ticket, later.ticket])
    held.end(confirmed: true); later.end(confirmed: true)
    XCTAssertEqual(replies, 1)
    XCTAssertTrue(work.pending.isEmpty)
  }

  func testRetirementRetainsExactDebtUntilResourceCleanup() {
    let work = IOSTestPrivateWork(), effects = IOSPrivateWorkEffects { _ in work }
    var retired = 0
    let first = effects.begin(VAULT_WORK_SECRET_REVEAL) { _ in retired += 1 }!
    let second = effects.begin(VAULT_WORK_SIGNING_ROUND) { _ in XCTFail("Not retired") }!
    work.retirements[first.ticket] = .inactive
    effects.applyRetirements(); effects.applyRetirements()
    XCTAssertEqual(retired, 1)
    XCTAssertEqual(work.pending, Set([first.ticket, second.ticket]))
    first.end(confirmed: true); first.end(confirmed: true)
    XCTAssertEqual(work.pending, Set([second.ticket]))
    XCTAssertFalse(work.faulted)
  }

  func testTransferRebindsOnlyTheExactLiveTicket() {
    let work = IOSTestPrivateWork(), effects = IOSPrivateWorkEffects { _ in work }
    var deliveries: [String] = []
    let owner = effects.begin(VAULT_WORK_UNIFIED_SCAN) { _ in deliveries.append("neutral") }!
    XCTAssertTrue(owner.transfer { _ in deliveries.append("selected") })
    XCTAssertEqual(work.pending, Set([owner.ticket]))
    work.retirements[owner.ticket] = .background
    effects.applyRetirements()
    XCTAssertEqual(deliveries, ["selected"])
    XCTAssertFalse(owner.transfer { _ in deliveries.append("late") })
    owner.end(confirmed: true)
    XCTAssertTrue(work.pending.isEmpty)
  }

  func testUnconfirmedPhaseFaultsAndConcealsBeforeAnyPublication() {
    let work = IOSTestPrivateWork(), effects = IOSPrivateWorkEffects { _ in work }
    work.failPhase = true
    var deliveries: [IOSPrivateWorkRetirement] = []
    let owner = effects.begin(VAULT_WORK_SETUP) { deliveries.append($0) }!
    XCTAssertFalse(owner.phase(.retained))
    XCTAssertEqual(deliveries, [.unknown])
    XCTAssertTrue(work.faulted)
    XCTAssertTrue(work.pending.contains(owner.ticket))
  }

  func testReentrantCleanupCannotDeliverToAnEndedOwner() {
    let work = IOSTestPrivateWork(), effects = IOSPrivateWorkEffects { _ in work }
    var first: IOSPrivateWorkRegistration!, second: IOSPrivateWorkRegistration!
    var deliveries: [UInt64] = []
    first = effects.begin(VAULT_WORK_SIGNING_ROUND) { _ in
      deliveries.append(first.ticket)
      second.end(confirmed: true)
    }!
    second = effects.begin(VAULT_WORK_UNIFIED_SCAN) { _ in
      deliveries.append(second.ticket)
      first.end(confirmed: true)
    }!
    work.retirements[first.ticket] = .lock
    work.retirements[second.ticket] = .lock
    effects.applyRetirements()
    // Whichever callback runs first ends its peer before that peer's snapshot
    // entry is visited. Only the surviving exact owner can receive an effect.
    XCTAssertEqual(deliveries.count, 1)
    XCTAssertEqual(work.pending, Set(deliveries))
    effects.applyRetirements()
    XCTAssertEqual(deliveries.count, 1)
    XCTAssertEqual(work.pending, Set(deliveries))
    XCTAssertFalse(work.faulted)
    first.end(confirmed: true); second.end(confirmed: true)
    XCTAssertTrue(work.pending.isEmpty)
  }

  func testUnconfirmedCleanupAndUnknownReceiptsKeepFaultSticky() {
    for unknown in [false, true] {
      let work = IOSTestPrivateWork(), effects = IOSPrivateWorkEffects { _ in work }
      var reason: IOSPrivateWorkRetirement?
      let owner = effects.begin(VAULT_WORK_SECRET_REVEAL) { reason = $0 }!
      if unknown {
        work.retirements[owner.ticket] = .unknown
        effects.applyRetirements()
        XCTAssertEqual(reason, .unknown)
      } else { owner.end(confirmed: false) }
      XCTAssertTrue(work.faulted)
      XCTAssertNil(effects.begin(VAULT_WORK_CREDENTIAL) { _ in })
    }
  }
}
