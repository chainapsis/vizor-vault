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

private final class FaultVaultSessions: IOSVaultNativeSessions {
  var beginSpendOverride: ((VaultSpendBinding) -> VaultNativeLeaseResult)?
  var phaseSpendOverride: ((VaultNativeToken) -> VaultSpendPhaseResult)?
  var rollbackSpendOverride: ((VaultNativeToken) -> VaultNativeRollbackResult)?
  var spendFinishes = 0
  var signingFinishes = 0
  var signingRollbacks = 0
  func beginSpend(_ binding: VaultSpendBinding) -> VaultNativeLeaseResult {
    beginSpendOverride?(binding) ?? vault_spend_begin(binding)
  }
  func phaseSpend(_ token: VaultNativeToken) -> VaultSpendPhaseResult {
    phaseSpendOverride?(token) ?? vault_spend_phase(token)
  }
  func rollbackSpend(_ token: VaultNativeToken) -> VaultNativeRollbackResult {
    rollbackSpendOverride?(token) ?? vault_spend_rollback(token)
  }
  func finishSpend(_ lease: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> VaultNativeFinishResult {
    spendFinishes += 1
    return vault_custody_spend_finish(lease, protected.baseAddress, protected.count)
  }
  var abortStatus: UInt32?
  var resetSucceeds = true
  var resets = 0
  var cancelStatus: UInt32?
  var cancellations = 0
  var cancellationResults: [UInt32] = []
  var beginResults: [UInt32] = []
  var beginStatus: UInt32?
  var beginHasToken = false
  var begins = 0
  var phraseBeginOverride: (() -> VaultPhraseBeginResult)?
  var phraseWriteOverride: ((UnsafeMutableBufferPointer<UInt8>) -> UInt32)?
  var beforePhraseWrite: (() -> Void)?
  var afterPhraseWrite: (() -> Void)?
  var onCancel: (() -> Void)?
  var phraseBegins = 0
  var phraseWrites = 0
  var reviewProfiles: [IOSVaultReviewProfile] = []
  var reviewScanOverride: ((IOSVaultReviewProfile) -> VaultScanResult)?
  var viewingPrepareStatus: UInt32?
  var viewingCommitStatus: UInt32?
  var viewingCommits = 0
  var viewingCancels = 0
  var renderedResponses: [Data] = []
  var renderedLeases: [Data] = []
  var beforeRender: (() -> Void)?
  var afterRender: (() -> Void)?
  var renderFailure: UInt32?
  var abortAfterRender = false
  var finishOverride: (() -> VaultNativeFinishResult)?
  var renderOverride: (() -> VaultNativeDisplayResult)?
  var pairingExports = 0
  var pairingExportBegins: [(UInt32, Data)] = []
  var pairingExportCancels = 0
  var pairingRenders = 0
  var renderedPairings: [Data] = []
  var beforePairingFinish: (() -> Void)?
  var afterPairingFinish: (() -> Void)?
  var beforePairingRender: (() -> Void)?
  var afterPairingRender: (() -> Void)?
  var pairingExportOverride: (() -> VaultNativeFinishResult)?
  var pairingExportBeginOverride: (() -> VaultQrLifetimeLeaseResult)?
  var pairingExportRemainingMsOverride: UInt32?
  var pairingRenderOverride: (() -> VaultNativeDisplayResult)?
  var passphraseBegins = 0
  var passphraseSubmits = 0
  var passphraseSubmitOverride: (() -> UInt32)?
  var observePublicPassphraseSubmit: ((UnsafeBufferPointer<UInt8>, UnsafeBufferPointer<UInt8>) -> Void)?
  var passphrasePrepares = 0
  var passphraseCommits = 0
  var passphraseCancels = 0
  var passphraseCancelOverride: ((VaultNativeToken) -> UInt32)?
  var passphraseCloseBegins = 0
  var passphraseCloseCommits = 0
  var passphraseCloseCommitOverride: ((VaultNativeToken) -> UInt32)?
  var passphraseStatusOverride: (() -> VaultPassphraseContextStateResult)?
  func finish(_ lease: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> VaultNativeFinishResult {
    signingFinishes += 1
    return finishOverride?() ?? vault_native_finish(lease, protected.baseAddress, protected.count)
  }
  func rollbackSigning(_ token: VaultNativeToken) -> VaultNativeRollbackResult {
    signingRollbacks += 1
    return vault_native_rollback(token)
  }
  func renderResponse(_ lease: VaultNativeToken, _ response: UnsafeBufferPointer<UInt8>) -> VaultNativeDisplayResult {
    renderedResponses.append(Data(buffer: response))
    renderedLeases.append(withUnsafeBytes(of: lease.bytes) { Data($0) })
    beforeRender?()
    if let renderOverride { return renderOverride() }
    let result = vault_native_render_response(lease, response.baseAddress, response.count)
    if abortAfterRender { _ = vault_native_abort(lease, 1) }
    afterRender?()
    if let renderFailure {
      vault_mobile_free(result.display)
      return VaultNativeDisplayResult(
        status: renderFailure, display: VaultMobileBuffer(data: nil, len: 0),
        lifetime_kind: 0, remaining_ms: 0)
    }
    return result
  }
  func beginAccountExport(_ kind: IOSAccountExportKind, _ intent: UnsafeBufferPointer<UInt8>) -> VaultQrLifetimeLeaseResult {
    pairingExportBegins.append((kind.rawValue, Data(buffer: intent)))
    var result = pairingExportBeginOverride?()
      ?? vault_custody_export_begin(kind.rawValue, intent.baseAddress, intent.count)
    if let remainingMs = pairingExportRemainingMsOverride, result.status == 0 {
      result.lifetime_kind = IOSQrLifetime.timedTag
      result.remaining_ms = remainingMs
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
  func beginPassphraseContextClose() -> VaultPassphraseContextCloseResult {
    passphraseCloseBegins += 1
    return vault_passphrase_context_close_begin()
  }
  func commitPassphraseContextClose(_ close: VaultNativeToken) -> UInt32 {
    passphraseCloseCommits += 1
    return passphraseCloseCommitOverride?(close) ?? vault_passphrase_context_close_commit(close)
  }
  func passphraseContextStatus() -> VaultPassphraseContextStateResult {
    passphraseStatusOverride?() ?? vault_passphrase_context_status()
  }
  func begin(_ binding: VaultNativeBinding) -> VaultNativeLeaseResult {
    begins += 1
    if let beginStatus {
      var token = VaultNativeToken()
      if beginHasToken { withUnsafeMutableBytes(of: &token.bytes) { $0[0] = 1 } }
      return VaultNativeLeaseResult(status: beginStatus, lease: token)
    }
    let result = vault_native_begin(binding)
    beginResults.append(result.status)
    return result
  }
  func beginIndependentBatch(_ binding: VaultNativeBatchBinding) -> VaultNativeLeaseResult {
    begins += 1
    return vault_native_begin_independent_batch(binding)
  }
  func beginPhrase() -> VaultPhraseBeginResult { phraseBegins += 1; return phraseBeginOverride?() ?? vault_phrase_reveal_begin() }
  func beginReviewScan(_ profile: IOSVaultReviewProfile) -> VaultScanResult {
    reviewProfiles.append(profile)
    if let reviewScanOverride { return reviewScanOverride(profile) }
    switch profile {
    case .ordinary: return vault_custody_begin_review_scan()
    case .multipleRecipientV1:
      return vault_custody_begin_multiple_recipient_review_scan()
    case .independentTransactionBatchV1:
      return vault_custody_begin_independent_batch_review_scan()
    }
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
  func abortSigning(_ lease: VaultNativeToken) -> UInt32 { abortStatus ?? vault_native_abort(lease, 1) }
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

/// Exercises the real native MethodChannel codec and handler without an engine,
/// an AV camera, an OS authentication prompt or user wallet data.
private final class NativeBridgeTestMessenger: NSObject, FlutterBinaryMessenger {
  private var handlers: [String: FlutterBinaryMessageHandler] = [:]
  private var connections: [Int64: String] = [:]
  private var nextConnection: Int64 = 1
  var outbound: ((FlutterMethodCall) -> Void)?
  var outboundReply: ((FlutterMethodCall, @escaping (Any?) -> Void) -> Void)?
  func send(onChannel channel: String, message: Data?) { send(onChannel: channel, message: message, binaryReply: nil) }
  func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply?) {
    guard let message else {
      callback?(FlutterStandardMethodCodec.sharedInstance().encodeSuccessEnvelope(nil)); return
    }
    let call = FlutterStandardMethodCodec.sharedInstance().decodeMethodCall(message)
    outbound?(call)
    if let outboundReply {
      outboundReply(call) { value in
        callback?(FlutterStandardMethodCodec.sharedInstance().encodeSuccessEnvelope(value))
      }
    } else {
      callback?(FlutterStandardMethodCodec.sharedInstance().encodeSuccessEnvelope(nil))
    }
  }
  func setMessageHandlerOnChannel(_ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler?) -> Int64 {
    handlers[channel] = handler
    let connection = nextConnection
    nextConnection += 1
    connections[connection] = channel
    return connection
  }
  func cleanUpConnection(_ connection: Int64) {
    if let channel = connections.removeValue(forKey: connection) { handlers[channel] = nil }
  }
  func call(_ method: String, arguments: Any?, completion: @escaping (Any?) -> Void) {
    let codec = FlutterStandardMethodCodec.sharedInstance()
    let payload = codec.encode(FlutterMethodCall(methodName: method, arguments: arguments))
    guard let handler = handlers[NativeBridge.channelName] else { XCTFail("Native channel was not configured"); return }
    handler(payload) { reply in
      if let reply { completion(codec.decodeEnvelope(reply)) } else { completion(nil) }
    }
  }
}

private final class RetirementTestPresenter: UIViewController {
  var appeared: (() -> Void)?
  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    let callback = appeared; appeared = nil; callback?()
  }
}

final class VaultTests: XCTestCase {
  private func walletAdditionMetadata(origin: UInt8) throws -> Data {
    try IOSWalletAdditionMetadata(
      origin: origin, setupMonth: "2026-11", walletStart: .none).bytes
  }

  private func actualMultiWalletStore(installWallet: Bool = true)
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
      files: files, roots: IOSWalletRootStore(keychain: rootKeychain))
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
    capturePassphraseAttemptDelivery: ((@escaping () -> Void) -> Void)? = nil
  ) throws -> (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL) {
    let (coordinator, rootKeychain, _, directory) = try actualMultiWalletCoordinatorWithStore(
      sessions: sessions, admission: admission, now: now,
      capturePassphraseAttemptDelivery: capturePassphraseAttemptDelivery)
    return (coordinator, rootKeychain, directory)
  }

  private func actualMultiWalletCoordinatorWithStore(
    sessions: IOSVaultNativeSessions,
    admission: IOSRustAdmission = IOSRustAdmission(),
    now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
    capturePassphraseAttemptDelivery: ((@escaping () -> Void) -> Void)? = nil
  ) throws -> (IOSVaultCoordinator, SyntheticWalletRootKeychain, IOSMultiWalletStore, URL) {
    let (store, rootKeychain, directory) = try actualMultiWalletStore()

    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(),
      admission: admission, now: now, sessions: sessions,
      capturePassphraseAttemptDelivery: capturePassphraseAttemptDelivery,
      testMultiWallet: store)
    installFixedSelectedReauthorization(on: coordinator, store: store)
    return (coordinator, rootKeychain, store, directory)
  }

  private func installFixedSelectedReauthorization(
    on coordinator: IOSVaultCoordinator,
    store: IOSMultiWalletStore
  ) {
    let worker = DispatchQueue(label: "vault-tests-selected-reauthorization")
    onMain {
      coordinator.installSelectedReauthorization { request, completion in
        worker.async {
          let outcome: Result<Data, IOSVaultFailure>
          do {
            let pin = IOSWalletPIN()
            [UInt8(1), 2, 3, 4, 5, 6].forEach { _ = pin.append($0) }
            let result = try store.reauthorizeSelected(
              pin: pin, intent: request.intent,
              selectedSession: try store.selectionSession(), current: { true })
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

  func testNativeFirstVideoFramePublishesOnlyOnceForCurrentViewOnMainWithoutProtectedRead() {
    let admission = IOSRustAdmission(), keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain,
      testExpectations: SyntheticVaultExpectations(), admission: admission, sessions: FaultVaultSessions())
    var presentationSafe = true
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { presentationSafe }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)
    let arguments: [String: Any] = ["version": 1, "id": String(repeating: "cd", count: 32)]
    let handle = (bridgeCall(messenger, "startVaultAddressScan", arguments) as! [String: Any])["handle"] as! String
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

  func testNativeCameraCloseRetiresFlashlightWithoutAnAppLifecycleChange() {
    let admission = IOSRustAdmission(), keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain,
      testExpectations: SyntheticVaultExpectations(), admission: admission, sessions: FaultVaultSessions())
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)
    let arguments: [String: Any] = ["version": 1, "id": String(repeating: "ce", count: 32)]
    let handle = (bridgeCall(messenger, "startVaultAddressScan", arguments) as! [String: Any])["handle"] as! String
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

  func testVizorNativeHeadingAndSuggestionsUseApprovedFontsWithoutChangingLabels() {
    onMain {
      do { try IOSRecoveryStyle.registerFonts() }
      catch { XCTFail("Bundled native fonts unavailable: \(error)"); return }
      let header = IOSSecretWordHeader(title: "Check your 24 words", closeLabel: "Cancel", close: {})
      XCTAssertEqual(header.titleLabel.font.fontName, "YoungSerif-Regular")
      XCTAssertEqual(header.titleLabel.textAlignment, .center)
      XCTAssertEqual(header.closeButton.accessibilityLabel, "Cancel")
      XCTAssertNotNil(header.closeButton.image(for: .normal))
      let suggestion = IOSRecoverySuggestionButton(title: "abandon", unique: true)
      XCTAssertEqual(suggestion.configuration?.title, "abandon")
      XCTAssertEqual(suggestion.configuration?.background.cornerRadius, 10)
      XCTAssertEqual(suggestion.configuration?.background.backgroundColor, IOSRecoveryStyle.heading)
      XCTAssertEqual(IOSRecoveryStyle.valueFont(24, compatibleWith: .init()).fontName, "GeistMono-Regular")
    }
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

  #if VAULT_NATIVE_POLISH_CAPTURE
  func testN1PassphraseCatalog() throws {
    for profile in NativePolishCapture.n1Profiles {
      let keychain = SyntheticVaultKeychain()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain,
        testExpectations: SyntheticVaultExpectations(), sessions: FaultVaultSessions())
      onMain { coordinator.didBecomeActive() }; create(coordinator)
      let shown = expectation(description: "N1 public passphrase shown")
      let done = expectation(description: "N1 public passphrase closed")
      var window: UIWindow!, previous: UIWindow?, controller: IOSPassphraseViewController!
      try polishOnMain {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          .first { $0.activationState == .foregroundActive })
        previous = scene.windows.first { $0.isKeyWindow }
        window = UIWindow(windowScene: scene); window.overrideUserInterfaceStyle = profile.style
        let presenter = UIViewController(); window.rootViewController = presenter; window.makeKeyAndVisible()
        controller = IOSPassphraseViewController(id: "n1-public-passphrase", coordinator: coordinator,
          storageOwner: try coordinator.storageGate.reserveOwner()) { _ in done.fulfill() }
        controller.overrideUserInterfaceStyle = profile.style
        if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = profile.category }
        controller.setTestCapture { .safe }; controller.testFocus = { _ in }
        presenter.present(controller, animated: false) { shown.fulfill() }
      }
      wait(for: [shown], timeout: 8)
      NativePolishCapture.awaitEntryEndpoint(controller: controller, test: self)
      try polishOnMain {
        guard controller.testFirstField.isSecureTextEntry, controller.testConfirmationField.isSecureTextEntry else {
          throw NSError(domain: "CleartextPassphraseCaptureRefused", code: 1)
        }
      }
      try NativePolishCapture.captureState("passphrase-entry", profile: profile, controller: controller, test: self, keyboard: true, field: controller.testFirstField)
      try polishOnMain { controller.testSubmit() }
      NativePolishCapture.awaitEntryEndpoint(controller: controller, test: self)
      try NativePolishCapture.captureState("passphrase-input-error", profile: profile, controller: controller, test: self, keyboard: true, field: controller.testFirstField)
      try polishOnMain {
        controller.testFirstField.text = "public fixture"
        controller.testConfirmationField.text = "public fixture"
        controller.testFirstField.sendActions(for: .editingChanged)
      }
      onMain { controller.testCancelButton.sendActions(for: .touchUpInside) }
      wait(for: [done], timeout: 8)
      let reading = expectation(description: "public phrase synthetic protected read held")
      let phraseReady = expectation(description: "public phrase ready")
      let phraseDone = expectation(description: "public phrase closed")
      let releaseRead = DispatchSemaphore(value: 0)
      defer { releaseRead.signal(); keychain.onCopy = nil }
      keychain.onCopy = { reading.fulfill(); _ = releaseRead.wait(timeout: .now() + 20) }
      var phrase: IOSPhraseViewController!
      try polishOnMain {
        phrase = IOSPhraseViewController(id: "n1-public-phrase", coordinator: coordinator,
          storageOwner: try coordinator.storageGate.reserveOwner()) { _ in phraseDone.fulfill() }
        phrase.overrideUserInterfaceStyle = profile.style
        if #available(iOS 17.0, *) { phrase.traitOverrides.preferredContentSizeCategory = profile.category }
        phrase.setTestCapture { .safe }; phrase.testScreenFocus = { _ in phraseReady.fulfill() }
        window.rootViewController!.present(phrase, animated: false)
      }
      wait(for: [reading], timeout: 8)
      try NativePolishCapture.captureState("phrase-unlock", profile: profile, controller: phrase, test: self)
      keychain.onCopy = nil; releaseRead.signal()
      wait(for: [phraseReady], timeout: 8)
      try NativePolishCapture.captureState("phrase-words", profile: profile, controller: phrase, test: self)
      onMain { phrase.close() }
      wait(for: [phraseDone], timeout: 8)
      let removalReady = expectation(description: "N1 public removal shown")
      let removalDone = expectation(description: "N1 public removal dismissed")
      var removal: IOSRetirementViewController!
      onMain {
        removal = IOSRetirementViewController(); removal.overrideUserInterfaceStyle = profile.style
        if #available(iOS 17.0, *) { removal.traitOverrides.preferredContentSizeCategory = profile.category }
        window.rootViewController!.present(removal, animated: false) { removalReady.fulfill() }
      }
      wait(for: [removalReady], timeout: 8)
      try NativePolishCapture.captureState("retire-confirm", profile: profile, controller: removal, test: self)
      try polishOnMain {
        let ack = try XCTUnwrap(NativeRecoveryTestUI.descendants(removal.view).compactMap { $0 as? UIButton }
          .first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.retirementAcknowledge })
        ack.sendActions(for: .touchUpInside)
      }
      try NativePolishCapture.captureState("retire-checked", profile: profile, controller: removal, test: self)
      onMain { removal.dismissVerified { _ in removalDone.fulfill() } }
      wait(for: [removalDone], timeout: 8)
      try polishOnMain {
        let appearance = IOSPrivacyCoverAppearance()
        appearance.install(in: window, tag: 0x5345414C)
        let cover = try XCTUnwrap(window.viewWithTag(0x5345414C))
        let publicCover = UIViewController(); publicCover.view = cover
        try NativePolishCapture.record("privacy-cover", profile: profile, controller: publicCover, test: self)
        cover.removeFromSuperview()
        window.isHidden = true; window.rootViewController = nil; previous?.makeKey()
      }
    }
  }

  func testPassphraseSpaceWarningCatalog() throws {
    for profile in NativePolishCapture.n1Profiles {
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
        testExpectations: SyntheticVaultExpectations(), sessions: FaultVaultSessions())
      onMain { coordinator.didBecomeActive() }; create(coordinator)
      let shown = expectation(description: "public space warning shown"), done = expectation(description: "public space warning closed")
      var window: UIWindow!, previous: UIWindow?, controller: IOSPassphraseViewController!
      try polishOnMain {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive })
        previous = scene.windows.first { $0.isKeyWindow }; window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = profile.style
        let presenter = UIViewController(); window.rootViewController = presenter; window.makeKeyAndVisible()
        controller = IOSPassphraseViewController(id: "public-space-warning-capture", coordinator: coordinator,
          storageOwner: try coordinator.storageGate.reserveOwner()) { _ in done.fulfill() }
        controller.overrideUserInterfaceStyle = profile.style
        if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = profile.category }
        controller.setTestCapture { .safe }; controller.testFocus = { _ in }
        presenter.present(controller, animated: false) { shown.fulfill() }
      }
      wait(for: [shown], timeout: 8)
      NativePolishCapture.awaitEntryEndpoint(controller: controller, test: self)
      try polishOnMain {
        guard controller.testFirstField.isSecureTextEntry, controller.testConfirmationField.isSecureTextEntry else {
          throw NSError(domain: "CleartextPassphraseCaptureRefused", code: 1)
        }
        controller.testFillPublicFixture()
        XCTAssertTrue(controller.testSpaceWarningVisible)
      }
      try NativePolishCapture.captureState("passphrase-space-warning", profile: profile, controller: controller, test: self, keyboard: true, field: controller.testConfirmationField)
      onMain { controller.testCancelButton.sendActions(for: .touchUpInside) }
      wait(for: [done], timeout: 8)
      onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
    }
  }

  func testN1PassphraseEntryEndpoints() throws {
    for profile in NativePolishCapture.supplementaryN1Profiles {
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
        testExpectations: SyntheticVaultExpectations(), sessions: FaultVaultSessions())
      onMain { coordinator.didBecomeActive() }; create(coordinator)
      let shown = expectation(description: "N1 public passphrase endpoint shown")
      let done = expectation(description: "N1 public passphrase endpoint closed")
      var window: UIWindow!, previous: UIWindow?, controller: IOSPassphraseViewController!
      try polishOnMain {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          .first { $0.activationState == .foregroundActive })
        previous = scene.windows.first { $0.isKeyWindow }
        window = UIWindow(windowScene: scene); window.overrideUserInterfaceStyle = profile.style
        let presenter = UIViewController(); window.rootViewController = presenter; window.makeKeyAndVisible()
        controller = IOSPassphraseViewController(id: "n1-public-passphrase-endpoint", coordinator: coordinator,
          storageOwner: try coordinator.storageGate.reserveOwner()) { _ in done.fulfill() }
        controller.overrideUserInterfaceStyle = profile.style
        if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = profile.category }
        controller.setTestCapture { .safe }; controller.testFocus = { _ in }
        presenter.present(controller, animated: false) { shown.fulfill() }
      }
      wait(for: [shown], timeout: 8)
      NativePolishCapture.awaitEntryEndpoint(controller: controller, test: self)
      try polishOnMain {
        guard controller.testFirstField.isSecureTextEntry, controller.testConfirmationField.isSecureTextEntry else {
          throw NSError(domain: "CleartextPassphraseCaptureRefused", code: 1)
        }
        try NativePolishCapture.record("passphrase-entry", profile: profile, controller: controller, test: self)
        controller.testCancelButton.sendActions(for: .touchUpInside)
      }
      wait(for: [done], timeout: 8)
      onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
    }
  }


  func testPolishRoundFiveNativeThemePresentation() throws {
    for mode in IOSAppAppearance.allCases {
      for dense in (NativePolishCapture.canvas390 ? [false] : [false, true]) {
        let suite = "public-theme-capture-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = IOSAppAppearanceStore(defaults: defaults)
        XCTAssertTrue(store.write(mode))
        let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
          testExpectations: SyntheticVaultExpectations(), sessions: FaultVaultSessions())
        onMain { coordinator.didBecomeActive() }; create(coordinator)
        let shown = expectation(description: "empty public input theme shown")
        let done = expectation(description: "empty public input theme closed")
        var window: UIWindow!, previous: UIWindow?, controller: IOSPassphraseViewController!
        var profile: NativePolishCapture.Profile!, osStyle: UIUserInterfaceStyle = .unspecified
        try polishOnMain {
          let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
          osStyle = scene.traitCollection.userInterfaceStyle
          XCTAssertTrue(osStyle == .light || osStyle == .dark)
          let resolved = mode == .system ? osStyle : mode.style
          profile = try XCTUnwrap(NativePolishCapture.profiles.first {
            $0.style == resolved && ($0.category == .accessibilityLarge) == dense
          })
          previous = scene.windows.first { $0.isKeyWindow }
          let presenter = UIViewController()
          window = UIWindow(windowScene: scene); window.rootViewController = presenter
          store.apply(to: window); window.makeKeyAndVisible()
          controller = IOSPassphraseViewController(id: "public-theme-input", coordinator: coordinator,
            storageOwner: try coordinator.storageGate.reserveOwner()) { _ in done.fulfill() }
          controller.setTestCapture { .safe }; controller.testFocus = { _ in }
          presenter.present(controller, animated: false) { shown.fulfill() }
        }
        wait(for: [shown], timeout: 8)
        NativePolishCapture.awaitEntryEndpoint(controller: controller, test: self)
        try polishOnMain {
          XCTAssertEqual(window.overrideUserInterfaceStyle, mode.style)
          XCTAssertTrue(controller.testFirstField.text?.isEmpty != false)
          XCTAssertTrue(coordinator.isBusy)
          try NativePolishCapture.record("theme-" + mode.rawValue + "-empty-passphrase", profile: profile,
            controller: controller, test: self, setAppearance: false)
          XCTAssertEqual(controller.overrideUserInterfaceStyle, .unspecified)
          let resolved = mode == .system ? osStyle : mode.style
          XCTAssertEqual(controller.traitCollection.userInterfaceStyle, resolved)
          IOSScanPreviewHost.installPrivacyCover(in: window)
          let cover = try XCTUnwrap(window.viewWithTag(IOSScanPreviewHost.privacyCoverTag))
          XCTAssertEqual(cover.alpha, 1); XCTAssertFalse(cover.isHidden)
          let format = UIGraphicsImageRendererFormat(); format.scale = 3
          let image = UIGraphicsImageRenderer(bounds: CGRect(x: 0, y: 0,
            width: profile.width, height: profile.height), format: format).image { _ in
              cover.drawHierarchy(in: CGRect(x: 0, y: 0, width: profile.width, height: profile.height),
                afterScreenUpdates: true)
            }
          let attachment = XCTAttachment(image: image)
          attachment.name = "theme-" + mode.rawValue + "-privacy-cover-" + profile.name + ".png"
          attachment.lifetime = .keepAlways; add(attachment)
          let observation: [String: Any] = ["mode": mode.rawValue, "osStyle": osStyle.rawValue,
            "windowOverride": window.overrideUserInterfaceStyle.rawValue,
            "resolvedStyle": controller.traitCollection.userInterfaceStyle.rawValue,
            "profile": profile.name, "syntheticCaptureSafety": true, "osPrompt": false,
            "emptyInputOnly": true, "sameController": window.rootViewController?.presentedViewController === controller,
            "ownerStillPresent": coordinator.isBusy, "coverAlpha": cover.alpha]
          let receipt = XCTAttachment(data: try JSONSerialization.data(withJSONObject: observation,
            options: [.sortedKeys]), uniformTypeIdentifier: "public.json")
          receipt.name = "theme-observation-" + mode.rawValue + "-" + profile.name + ".json"
          receipt.lifetime = .keepAlways; add(receipt)
          controller.close()
        }
        wait(for: [done], timeout: 8)
        onMain { window.isHidden = true; previous?.makeKeyAndVisible() }
      }
    }
  }

  func testPolishRoundFivePassphraseFailurePresentation() throws {
    for profile in NativePolishCapture.profiles {
      for (label, status) in [("denied", errSecAuthFailed)] {
        let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
        let coordinator = IOSVaultCoordinator(testKeychain: keychain,
          testExpectations: SyntheticVaultExpectations(), sessions: sessions)
        onMain { coordinator.didBecomeActive() }; create(coordinator)
        let shown = expectation(description: "public passphrase error baseline shown")
        let done = expectation(description: "public passphrase error baseline closed")
        var window: UIWindow!, previous: UIWindow?, controller: IOSPassphraseViewController!
        var lastFocus: UIView?
        let retryAllowed = true
        let expectedError = "Try passcode again"
        try polishOnMain {
          let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
          previous = scene.windows.first { $0.isKeyWindow }
          let presenter = UIViewController()
          window = UIWindow(windowScene: scene); window.overrideUserInterfaceStyle = profile.style
          window.rootViewController = presenter; window.makeKeyAndVisible()
          controller = IOSPassphraseViewController(id: "r5-public-passphrase", coordinator: coordinator,
            storageOwner: try coordinator.storageGate.reserveOwner()) { _ in done.fulfill() }
          controller.setTestCapture { .safe }; controller.testFocus = { lastFocus = $0 }
          presenter.present(controller, animated: false) { shown.fulfill() }
        }
        wait(for: [shown], timeout: 8)
        NativePolishCapture.awaitEntryEndpoint(controller: controller, test: self)
        try polishOnMain {
          controller.testFirstField.text = String(repeating: "a", count: 1025)
          controller.testConfirmationField.text = String(repeating: "a", count: 1025)
          controller.testSubmit()
          XCTAssertEqual(controller.testError, "This passphrase is too long. Enter a shorter passphrase.")
          XCTAssertTrue(controller.testFirstField.text?.isEmpty == true)
          XCTAssertEqual(sessions.passphraseSubmits, 0)
          try NativePolishCapture.record("passphrase-too-long-" + label, profile: profile,
            controller: controller, test: self)
          keychain.copyFailure = status
          controller.testFillPublicFixture(); controller.testSubmit()
        }
        let failed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
          var matches = false
          self.onMain {
            matches = controller.testError == expectedError &&
              lastFocus === (retryAllowed ? controller.testSubmitButton : controller.testCancelButton)
          }
          return matches
        }, object: nil)
        wait(for: [failed], timeout: 8)
        try polishOnMain {
          XCTAssertEqual(controller.testSubmitButton.configuration?.title, "Try passcode again")
          XCTAssertTrue(controller.testFirstField.isHidden)
          XCTAssertTrue(controller.testConfirmationField.isHidden)
          XCTAssertFalse(controller.testFirstField.isFirstResponder)
          XCTAssertFalse(controller.testConfirmationField.isFirstResponder)
          XCTAssertTrue(controller.testFirstLabel.isHidden)
          XCTAssertTrue(controller.testConfirmationLabel.isHidden)
          XCTAssertTrue(controller.testFirstField.text?.isEmpty == true)
          XCTAssertEqual(controller.testSubmitButton.isHidden, !retryAllowed)
          XCTAssertTrue(lastFocus === (retryAllowed ? controller.testSubmitButton : controller.testCancelButton))
          try NativePolishCapture.record("passphrase-auth-" + label, profile: profile,
            controller: controller, test: self)
          XCTAssertEqual(sessions.passphraseSubmits, 1)
          keychain.copyFailure = nil
          if retryAllowed {
            controller.testSubmitButton.sendActions(for: .touchUpInside)
          } else {
            XCTAssertEqual(controller.testCancelButton.accessibilityLabel, "Close")
            controller.testCancelButton.sendActions(for: .touchUpInside)
          }
        }
        wait(for: [done], timeout: 8)
        onMain {
          XCTAssertEqual(coordinator.passphraseContextKind(), retryAllowed ? .passphrase : .base)
          XCTAssertEqual(sessions.passphraseSubmits, 1, "Authentication retry does not resubmit input")
        }
        let closed = expectation(description: "selected public passphrase context closed")
        onMain { coordinator.closePassphraseContext { result in
          XCTAssertNil(result.failure); closed.fulfill()
        } }
        wait(for: [closed], timeout: 8)
        onMain {
          XCTAssertEqual(coordinator.passphraseContextKind(), .base)
          window.isHidden = true; previous?.makeKeyAndVisible()
        }
        let evidence: [String: Any] = ["profile": profile.name, "rawStatus": Int(status),
          "classifiedFailure": label, "syntheticKeychain": true, "osPrompt": false,
          "newInputVisibleDuringRetry": false, "retryAllowed": retryAllowed,
          "submitsAfterRetry": sessions.passphraseSubmits,
          "selectedContextClosedToBase": true, "publicFixtureOnly": true]
        let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: evidence,
          options: [.sortedKeys]), uniformTypeIdentifier: "public.json")
        attachment.name = "r5-passphrase-observation-\(label)-\(profile.name).json"
        attachment.lifetime = .keepAlways; add(attachment)
      }
    }
  }

  func testPolishRoundOneEmptyPassphraseKeyboard() throws {
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), sessions: FaultVaultSessions())
    onMain { coordinator.didBecomeActive() }; create(coordinator)
    for profile in NativePolishCapture.profiles.prefix(2) {
      let shown = expectation(description: "empty secure keyboard shown")
      let done = expectation(description: "empty secure keyboard closed")
      var window: UIWindow!, previous: UIWindow?, controller: IOSPassphraseViewController!
      try polishOnMain {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }!
        previous = scene.windows.first { $0.isKeyWindow }
        window = UIWindow(windowScene: scene); window.overrideUserInterfaceStyle = profile.style
        let presenter = UIViewController(); window.rootViewController = presenter; window.makeKeyAndVisible()
        controller = IOSPassphraseViewController(id: "polish-keyboard", coordinator: coordinator,
          storageOwner: try coordinator.storageGate.reserveOwner()) { _ in done.fulfill() }
        controller.overrideUserInterfaceStyle = profile.style
        controller.setTestCapture { .safe }; controller.testFocus = { _ in }
        presenter.present(controller, animated: false) { shown.fulfill() }
      }
      wait(for: [shown], timeout: 8)
      onMain {
        XCTAssertTrue(controller.testFirstField.isSecureTextEntry && controller.testConfirmationField.isSecureTextEntry)
        XCTAssertTrue(controller.testFirstField.text?.isEmpty ?? true)
        XCTAssertTrue(controller.testConfirmationField.text?.isEmpty ?? true)
        controller.testFirstField.becomeFirstResponder()
      }
      try NativePolishCapture.keyboardCheckpoint("passphrase-entry-" + profile.name, test: self)
      onMain { controller.testCancelButton.sendActions(for: .touchUpInside) }
      wait(for: [done], timeout: 8)
      onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
    }
  }
  func testPolishRoundTwoMaskedPassphraseKeyboard() throws {
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), sessions: FaultVaultSessions())
    onMain { coordinator.didBecomeActive() }; create(coordinator)
    for profile in NativePolishCapture.n1Profiles {
      let shown = expectation(description: "public masked secure keyboard shown")
      let done = expectation(description: "public masked secure keyboard closed")
      var window: UIWindow!, previous: UIWindow?, controller: IOSPassphraseViewController!
      try polishOnMain {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }!
        previous = scene.windows.first { $0.isKeyWindow }
        window = UIWindow(windowScene: scene); window.overrideUserInterfaceStyle = profile.style
        let presenter = UIViewController(); window.rootViewController = presenter; window.makeKeyAndVisible()
        controller = IOSPassphraseViewController(id: "polish-keyboard", coordinator: coordinator,
          storageOwner: try coordinator.storageGate.reserveOwner()) { _ in done.fulfill() }
        controller.overrideUserInterfaceStyle = profile.style
        if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = profile.category }
        controller.setTestCapture { .safe }; controller.testFocus = { _ in }
        presenter.present(controller, animated: false) { shown.fulfill() }
      }
      wait(for: [shown], timeout: 8)
      NativePolishCapture.awaitEntryEndpoint(controller: controller, test: self)
      onMain {
        XCTAssertTrue(controller.testFirstField.isSecureTextEntry && controller.testConfirmationField.isSecureTextEntry)
        XCTAssertTrue(controller.testFirstField.text?.isEmpty ?? true)
        XCTAssertTrue(controller.testConfirmationField.text?.isEmpty ?? true)
        controller.testFirstField.text = "public capture fixture"
        controller.testConfirmationField.text = "public capture fixture"
        controller.testFirstField.sendActions(for: .editingChanged)
        XCTAssertFalse(controller.testFirstField.text?.isEmpty ?? true)
        XCTAssertFalse(controller.testConfirmationField.text?.isEmpty ?? true)
      }
      try NativePolishCapture.captureState("passphrase-masked", profile: profile, controller: controller, test: self, keyboard: true, field: controller.testConfirmationField)
      onMain { controller.testCancelButton.sendActions(for: .touchUpInside) }
      wait(for: [done], timeout: 8)
      onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
    }
  }
  func testPolishRoundFourPhraseCopy() throws {
    for profile in NativePolishCapture.profiles {
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
        testExpectations: SyntheticVaultExpectations(), sessions: FaultVaultSessions())
      onMain { coordinator.didBecomeActive() }; create(coordinator)
      let shown = expectation(description: "public changed phrase screen shown")
      let done = expectation(description: "public changed phrase screen closed")
      var window: UIWindow!, previous: UIWindow?, phrase: IOSPhraseViewController!
      try polishOnMain {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive })
        previous = scene.windows.first { $0.isKeyWindow }
        window = UIWindow(windowScene: scene); window.overrideUserInterfaceStyle = profile.style
        let presenter = UIViewController(); window.rootViewController = presenter; window.makeKeyAndVisible()
        phrase = IOSPhraseViewController(id: "polish4-phrase", coordinator: coordinator,
          storageOwner: try coordinator.storageGate.reserveOwner()) { _ in done.fulfill() }
        phrase.setTestCapture { .safe }; phrase.testScreenFocus = { _ in shown.fulfill() }
        presenter.present(phrase, animated: false)
      }
      wait(for: [shown], timeout: 8)
      try polishOnMain {
        let nodes = NativeRecoveryTestUI.descendants(phrase.view)
        let cells = nodes.compactMap { $0 as? IOSSecretWordCell }
        guard cells.count == 24, cells.enumerated().allSatisfy({ $0.element.accessibilityValue == ($0.offset == 23 ? "art" : "abandon") }) else {
          phrase.close(); throw NSError(domain: "NonPublicPhraseCaptureRefused", code: 1)
        }
        let texts = nodes.compactMap { ($0 as? UILabel)?.text }
        XCTAssertEqual(texts.filter { $0.contains("Anyone with these words can spend") }.count, 1)
        XCTAssertEqual(texts.filter { $0.contains("Do not photograph or share this screen.") }.count, 1)
        XCTAssertFalse(texts.contains("This screen closes automatically."))
        XCTAssertFalse(texts.contains("Do not photograph or share this screen. It closes automatically."))
        try NativePolishCapture.record("recovery-words", profile: profile, controller: phrase, test: self)
        phrase.close()
      }
      wait(for: [done], timeout: 8)
      onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
    }
  }

  func testPolishRoundOneNativePrivateSurfaces() throws {
    for profile in NativePolishCapture.profiles {
      let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain,
        testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      onMain { coordinator.didBecomeActive() }; create(coordinator)
      var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
      onMain {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          .first { $0.activationState == .foregroundActive }!
        previous = scene.windows.first { $0.isKeyWindow }
        presenter = UIViewController(); window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = profile.style
        window.rootViewController = presenter; window.makeKeyAndVisible()
      }
      let passShown = expectation(description: "polish passphrase shown")
      let passDone = expectation(description: "polish passphrase closed")
      var passphrase: IOSPassphraseViewController!
      try polishOnMain {
        passphrase = IOSPassphraseViewController(id: "polish-passphrase", coordinator: coordinator,
          storageOwner: try coordinator.storageGate.reserveOwner()) { _ in passDone.fulfill() }
        passphrase.setTestCapture { .safe }; passphrase.testFocus = { _ in }
        presenter.present(passphrase, animated: false) { passShown.fulfill() }
      }
      wait(for: [passShown], timeout: 8)
      NativePolishCapture.awaitEntryEndpoint(controller: passphrase, test: self)
      try polishOnMain {
        try NativePolishCapture.record("passphrase-entry", profile: profile, controller: passphrase, test: self)
        XCTAssertTrue(passphrase.testFirstField.isSecureTextEntry)
        XCTAssertTrue(passphrase.testConfirmationField.isSecureTextEntry)
        passphrase.testFillPublicFixture()
        try NativePolishCapture.record("passphrase-masked", profile: profile, controller: passphrase, test: self)
        passphrase.testMarkedText = { true }; passphrase.testSubmit()
        try NativePolishCapture.record("passphrase-input-error", profile: profile, controller: passphrase, test: self)
        passphrase.testCancelButton.sendActions(for: .touchUpInside)
      }
      wait(for: [passDone], timeout: 8)

      let phraseReady = expectation(description: "public phrase ready")
      let phraseDone = expectation(description: "public phrase closed")
      var phrase: IOSPhraseViewController!
      try polishOnMain {
        phrase = IOSPhraseViewController(id: "polish-phrase", coordinator: coordinator,
          storageOwner: try coordinator.storageGate.reserveOwner()) { _ in phraseDone.fulfill() }
        phrase.setTestCapture { .safe }; phrase.testScreenFocus = { _ in phraseReady.fulfill() }
        presenter.present(phrase, animated: false)
      }
      wait(for: [phraseReady], timeout: 8)
      try polishOnMain {
        let cells = NativeRecoveryTestUI.descendants(phrase.view).compactMap { $0 as? IOSSecretWordCell }
        XCTAssertEqual(cells.count, 24)
        guard cells.enumerated().allSatisfy({ $0.element.accessibilityValue == ($0.offset == 23 ? "art" : "abandon") }) else {
          phrase.close(); throw NSError(domain: "NonPublicPhraseCaptureRefused", code: 1)
        }
        try NativePolishCapture.record("recovery-words", profile: profile, controller: phrase, test: self)
        phrase.close()
      }
      wait(for: [phraseDone], timeout: 8)

      let removalReady = expectation(description: "native removal shown")
      let removalDone = expectation(description: "native removal dismissed")
      var removal: IOSRetirementViewController!
      onMain {
        removal = IOSRetirementViewController()
        presenter.present(removal, animated: false) { removalReady.fulfill() }
      }
      wait(for: [removalReady], timeout: 8)
      NativePolishCapture.awaitEntryEndpoint(controller: removal, test: self)
      try polishOnMain {
        try NativePolishCapture.record("remove-native-confirm", profile: profile, controller: removal, test: self)
        let acknowledgment = try XCTUnwrap(NativeRecoveryTestUI.descendants(removal.view).compactMap { $0 as? UIButton }
          .first { $0.configuration?.title == "I have a recovery copy or have verified that my funds moved" })
        acknowledgment.sendActions(for: .touchUpInside)
        try NativePolishCapture.record("remove-native-confirm-selected", profile: profile, controller: removal, test: self)
        removal.disable()
        try NativePolishCapture.record("remove-native-busy", profile: profile, controller: removal, test: self)
        removal.dismissVerified { _ in removalDone.fulfill() }
      }
      wait(for: [removalDone], timeout: 8)
      onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
    }
  }
  private func polishOnMain(_ body: () throws -> Void) throws {
    var result: Result<Void, Error>!
    onMain { result = Result { try body() } }
    try result.get()
  }
  #endif

  private static let accountRevealId = String(repeating: "ab", count: 32)
  override func setUp() {
    super.setUp()
    _ = nativeJSON(["op": "reset"])
    XCTAssertEqual(vault_viewing_invalidate(), 0)
    XCTAssertTrue(IOSNativeOwner.reset())
  }

  override func tearDown() {
    XCTAssertEqual(vault_viewing_invalidate(), 0)
    XCTAssertTrue(IOSNativeOwner.reset())
    _ = nativeJSON(["op": "reset"])
    super.tearDown()
  }

  func testNativeRetirementPresentationDoesNotCancelDuringInitialAttachment() {
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!, controller: IOSRetirementViewController!
    var cancelled = false
    let presenterReady = expectation(description: "native presenter attached before modal")
    let appeared = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      var current = false
      self.onMain { current = controller?.presentationIsCurrent == true }
      return current
    }, object: nil)
    let dismissed = expectation(description: "native public intent actually dismissed")
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      let source = RetirementTestPresenter(); source.appeared = { presenterReady.fulfill() }; presenter = source
      window = UIWindow(windowScene: scene); window.rootViewController = presenter; window.makeKeyAndVisible()
    }
    wait(for: [presenterReady], timeout: 8)
    onMain {
      controller = IOSRetirementViewController()
      do { try controller.present(from: presenter, confirm: { XCTFail("Unconfirmed intent") }, cancel: { cancelled = true }) }
      catch { XCTFail("Native presentation failed: \(error)") }
    }
    wait(for: [appeared], timeout: 8)
    onMain {
      XCTAssertFalse(cancelled, "Initial attachment cancelled despite current=\(controller.presentationIsCurrent), window=\(controller.view.window != nil), active=\(UIApplication.shared.applicationState == .active)")
      XCTAssertTrue(controller.presentationIsCurrent)
      controller.dismissVerified { result in XCTAssertNil(result.failure); XCTAssertNil(presenter.presentedViewController); dismissed.fulfill() }
    }
    wait(for: [dismissed], timeout: 8)
    onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
  }

  func testRetirementAppearanceAndBusyAccessibilityFollowLiveTraitsExactlyOnce() throws {
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!, controller: IOSRetirementViewController!
    var focusCount = 0
    let presenterReady = expectation(description: "native retirement presenter attached")
    let appeared = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      var current = false
      self.onMain { current = controller?.presentationIsCurrent == true }
      return current
    }, object: nil)
    let confirmed = expectation(description: "retirement confirmation disables controls")
    let focused = expectation(description: "busy status focused once")
    let duplicate = expectation(description: "busy status was not focused twice")
    duplicate.isInverted = true
    let dismissed = expectation(description: "retirement modal dismissed")
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      let source = RetirementTestPresenter(); source.appeared = { presenterReady.fulfill() }; presenter = source
      window = UIWindow(windowScene: scene); window.rootViewController = presenter; window.makeKeyAndVisible()
    }
    wait(for: [presenterReady], timeout: 8)
    onMain {
      controller = IOSRetirementViewController()
      controller.testBusyFocus = { target in
        focusCount += 1
        XCTAssertEqual((target as? UILabel)?.text, "Finishing on this phone…")
        if focusCount == 1 { focused.fulfill() } else { duplicate.fulfill() }
      }
      do {
        try controller.present(from: presenter, confirm: {
          controller.disable(); confirmed.fulfill()
        }, cancel: { XCTFail("Current retirement presentation cannot cancel") })
      } catch { XCTFail("Native presentation failed: \(error)") }
    }
    wait(for: [appeared], timeout: 8)
    onMain {
      let descendants = NativeRecoveryTestUI.descendants(controller.view)
      let title = descendants.compactMap { $0 as? UILabel }
        .first { $0.text == "Remove wallet from this phone" }
      let acknowledgment = descendants.compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == "I have a recovery copy or have verified that my funds moved" }!
      let remove = descendants.compactMap { $0 as? UIButton }.first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.retirementConfirm }!
      let keep = descendants.compactMap { $0 as? UIButton }.first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.retirementKeep }!
      XCTAssertTrue(title?.accessibilityTraits.contains(.header) == true)

      func assertSurfaces(_ style: UIUserInterfaceStyle) {
        controller.overrideUserInterfaceStyle = style
        controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
        XCTAssertEqual(acknowledgment.layer.borderWidth, 0)
        XCTAssertEqual(remove.configuration?.background.backgroundColor, IOSRecoveryStyle.plumFill)
        XCTAssertTrue(keep.superview === controller.view)
        XCTAssertEqual(keep.accessibilityLabel, "Keep wallet")
        XCTAssertFalse(remove.isDescendant(of: descendants.compactMap { $0 as? UIScrollView }.first!))
      }
      assertSurfaces(.light); assertSurfaces(.dark); assertSurfaces(.light)
      acknowledgment.sendActions(for: .touchUpInside)
      XCTAssertTrue(remove.isEnabled)
      func assertAcknowledgmentRendering(enabled: Bool) {
        controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
        let ink = enabled ? IOSRecoveryStyle.heading : IOSRecoveryStyle.secondary
        XCTAssertEqual(acknowledgment.titleLabel?.textColor.resolvedColor(with: controller.traitCollection),
          ink.resolvedColor(with: controller.traitCollection))
        XCTAssertLessThanOrEqual(acknowledgment.imageView?.bounds.width ?? .infinity, 32)
        XCTAssertLessThanOrEqual(acknowledgment.imageView?.bounds.height ?? .infinity, 32)
        XCTAssertEqual(acknowledgment.configuration?.background.backgroundColor, IOSRecoveryStyle.base)
        XCTAssertEqual(acknowledgment.titleLabel?.backgroundColor?.cgColor.alpha ?? 0, 0)
      }
      func capture(_ style: UIUserInterfaceStyle, _ name: String, enabled: Bool) {
        controller.overrideUserInterfaceStyle = style
        assertAcknowledgmentRendering(enabled: enabled)
        let image = UIGraphicsImageRenderer(bounds: controller.view.bounds).image { _ in
          controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
      }
      capture(.light, "native-retirement-selected-idle-light.png", enabled: true)
      capture(.dark, "native-retirement-selected-idle-dark.png", enabled: true)
      controller.overrideUserInterfaceStyle = .light
      remove.sendActions(for: .touchUpInside)
      XCTAssertFalse(acknowledgment.isEnabled); XCTAssertFalse(remove.isEnabled); XCTAssertFalse(keep.isEnabled)
    }
    wait(for: [confirmed, focused], timeout: 8)
    onMain {
      let descendants = NativeRecoveryTestUI.descendants(controller.view)
      let status = descendants.compactMap { $0 as? UILabel }
        .first { $0.text == "Finishing on this phone…" }!
      let acknowledgment = descendants.compactMap { $0 as? UIButton }
        .first { $0.configuration?.title == "I have a recovery copy or have verified that my funds moved" }!
      XCTAssertEqual(focusCount, 1)
      XCTAssertTrue(status.isDescendant(of: controller.view))
      for (style, name) in [(UIUserInterfaceStyle.light, "native-retirement-busy-light.png"),
                            (.dark, "native-retirement-busy-dark.png")] {
        controller.overrideUserInterfaceStyle = style
        controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
        XCTAssertEqual(acknowledgment.titleLabel?.textColor.resolvedColor(with: controller.traitCollection),
          IOSRecoveryStyle.secondary.resolvedColor(with: controller.traitCollection))
        XCTAssertLessThanOrEqual(acknowledgment.imageView?.bounds.width ?? .infinity, 32)
        XCTAssertLessThanOrEqual(acknowledgment.imageView?.bounds.height ?? .infinity, 32)
        let image = UIGraphicsImageRenderer(bounds: controller.view.bounds).image { _ in
          controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
      }
      controller.dismissVerified { result in
        XCTAssertNil(result.failure); dismissed.fulfill()
      }
    }
    wait(for: [dismissed, duplicate], timeout: 0.4)
    onMain {
      XCTAssertEqual(focusCount, 1)
      window.isHidden = true; window.rootViewController = nil; previous?.makeKey()
    }
  }

  func testRetirementAcknowledgmentReflowsAtAccessibilityXXXLWithoutStretchingItsIcon() throws {
    try IOSRecoveryStyle.registerFonts()
    var window: UIWindow!, previous: UIWindow?, host: UIViewController!, controller: IOSRetirementViewController!
    var largeFont: CGFloat = 0, largeHeight: CGFloat = 0
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      window = UIWindow(windowScene: scene)
      host = UIViewController(); window.rootViewController = host; window.makeKeyAndVisible()
      controller = IOSRetirementViewController()
      host.addChild(controller); host.view.addSubview(controller.view)
      controller.view.frame = CGRect(x: 0, y: 0, width: 320, height: 1800)
      controller.didMove(toParent: host)

      func apply(_ category: UIContentSizeCategory) -> UIButton {
        host.setOverrideTraitCollection(UITraitCollection(traitsFrom: [
          UITraitCollection(preferredContentSizeCategory: category),
          UITraitCollection(userInterfaceStyle: .light),
        ]), forChild: controller)
        controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
        let button = NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UIButton }
          .first { $0.configuration?.title == "I have a recovery copy or have verified that my funds moved" }!
        button.isSelected = true; button.updateConfiguration()
        controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
        return button
      }

      let large = apply(.large)
      largeFont = large.titleLabel!.font.pointSize; largeHeight = large.bounds.height
      let accessibility = apply(.accessibilityExtraExtraExtraLarge)
      XCTAssertGreaterThan(accessibility.titleLabel!.font.pointSize, largeFont)
      XCTAssertGreaterThan(accessibility.bounds.height, largeHeight)
      XCTAssertGreaterThanOrEqual(accessibility.bounds.height, 56)
      XCTAssertLessThanOrEqual(accessibility.imageView?.bounds.width ?? .infinity, 32)
      XCTAssertLessThanOrEqual(accessibility.imageView?.bounds.height ?? .infinity, 32)
      XCTAssertEqual(accessibility.titleLabel?.numberOfLines, 0)

      let captureBounds = CGRect(x: 0, y: 0, width: 320, height: ceil(accessibility.bounds.height + 48))
      let image = UIGraphicsImageRenderer(bounds: captureBounds).image { context in
        IOSRecoveryStyle.ground.resolvedColor(with: controller.traitCollection).setFill()
        context.fill(captureBounds)
        accessibility.drawHierarchy(in: CGRect(x: 24, y: 24, width: 272,
          height: accessibility.bounds.height), afterScreenUpdates: true)
      }
      let attachment = XCTAttachment(image: image)
      attachment.name = "native-retirement-selected-accessibility-xxxl-320.png"
      attachment.lifetime = .keepAlways; add(attachment)

      controller.willMove(toParent: nil); controller.view.removeFromSuperview(); controller.removeFromParent()
      window.isHidden = true; window.rootViewController = nil; previous?.makeKey()
    }
  }

  func testRetirementDismissSuppressesPendingBusyAccessibilityPost() {
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!, controller: IOSRetirementViewController!
    var focusCount = 0
    let presenterReady = expectation(description: "native retirement presenter attached")
    let appeared = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      var current = false
      self.onMain { current = controller?.presentationIsCurrent == true }
      return current
    }, object: nil)
    let lateFocus = expectation(description: "closed retirement did not post busy focus")
    lateFocus.isInverted = true
    let dismissed = expectation(description: "retirement modal dismissed before pending focus")
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      let source = RetirementTestPresenter(); source.appeared = { presenterReady.fulfill() }; presenter = source
      window = UIWindow(windowScene: scene); window.rootViewController = presenter; window.makeKeyAndVisible()
    }
    wait(for: [presenterReady], timeout: 8)
    onMain {
      controller = IOSRetirementViewController()
      controller.testBusyFocus = { _ in focusCount += 1; lateFocus.fulfill() }
      do {
        try controller.present(from: presenter, confirm: {}, cancel: { XCTFail("Current retirement presentation cannot cancel") })
      } catch { XCTFail("Native presentation failed: \(error)") }
    }
    wait(for: [appeared], timeout: 8)
    onMain {
      controller.disable()
      controller.dismissVerified { result in XCTAssertNil(result.failure); dismissed.fulfill() }
    }
    wait(for: [dismissed, lateFocus], timeout: 0.4)
    onMain {
      XCTAssertEqual(focusCount, 0)
      window.isHidden = true; window.rootViewController = nil; previous?.makeKey()
    }
  }

  func testSetupMetadataChannelAdmitsOnlyStrictVersionTwoBeforeSelectedRead() {
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations())
    let bridge = NativeBridge(testVault: coordinator, admission: IOSRustAdmission())
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }) }
    let admitted = bridgeCall(messenger, "vaultSetupMetadataRead", ["version": 2])
    XCTAssertEqual((admitted as? FlutterError)?.code, "vault_unavailable",
      "A valid v2 request reaches the selected-context read; this fixture has no selected wallet")
    for invalid in [["version": 1], ["version": true], ["version": 2.0],
                    ["version": 2, "extra": 1]] as [[String: Any]] {
      XCTAssertEqual((bridgeCall(messenger, "vaultSetupMetadataRead", invalid) as? FlutterError)?.code,
        "invalid_argument")
    }
  }

  func testRetirementChannelRejectsExpandedIntentAndReturnsAbsentWithoutPINAttempt() {
    let expected = SyntheticVaultExpectations(present: true), id = String(repeating: "a", count: 64)
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: expected)
    let bridge = NativeBridge(testVault: coordinator, admission: IOSRustAdmission())
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }) }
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
      let bridge = NativeBridge(testVault: coordinator, admission: IOSRustAdmission())
      let messenger = NativeBridgeTestMessenger()
      let terminal = expectation(description: "exact delete flow cancelled")
      var completed = false
      var flow: IOSWalletPINAttemptFlow!
      onMain {
        bridge.configure(messenger: messenger, presenter: { nil })
        bridge.didBecomeActive()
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
      let bridge = NativeBridge(testVault: coordinator, admission: IOSRustAdmission())
      let messenger = NativeBridgeTestMessenger()
      let terminal = expectation(description: "exact passcode flow cancelled")
      var completed = false
      var flow: IOSWalletPasscodeChangeFlow!
      onMain {
        bridge.configure(messenger: messenger, presenter: { nil })
        bridge.didBecomeActive()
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

  func testRetirementChannelRefusesLiveTypedReviewWithoutClearingIt() throws {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)
    let arguments: [String: Any] = ["version": 1, "id": String(repeating: "c", count: 64)]
    let started = try XCTUnwrap(bridgeCall(messenger, "startVaultReviewScan", arguments) as? [String: Any])
    XCTAssertEqual(started["id"] as? String, arguments["id"] as? String)
    XCTAssertEqual((bridgeCall(messenger, "launchVaultRetirement", ["version": 1, "id": String(repeating: "d", count: 64)]) as? FlutterError)?.code, "vault_busy")
    XCTAssertNotNil(bridgeCall(messenger, "cancelVaultReviewScan", arguments) as? [String: Any])
    let closed = try XCTUnwrap(bridgeCall(messenger, "acknowledgeVaultReviewScanHidden", arguments) as? [String: Any])
    XCTAssertEqual(closed["status"] as? String, "closed")
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  private func genericCall(_ messenger: NativeBridgeTestMessenger, _ command: [String: Any]) -> Any? {
    bridgeCall(messenger, "nativeCall", FlutterStandardTypedData(bytes: try! JSONSerialization.data(withJSONObject: command)))
  }
  private func genericValue(_ reply: Any?) -> [String: Any]? {
    guard let typed = reply as? FlutterStandardTypedData else { return nil }
    return try? JSONSerialization.jsonObject(with: typed.data) as? [String: Any]
  }

  func testPrivateHiddenAckWaitersRetainExclusionUntilReplyReturns() throws {
    for purpose in ["Review", "Address"] {
      let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
        admission: admission, storageGate: gate)
      let bridge = NativeBridge(testVault: coordinator, admission: admission,
        testPresentationSafe: { true }, testCameraAuthorized: { true })
      let messenger = NativeBridgeTestMessenger()
      onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
      create(coordinator)
      let arguments: [String: Any] = ["version": 1, "id": String(repeating: "a", count: 64)]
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testBeforeGenericDispatch: { entered.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 8), .success) })
    let messenger = NativeBridgeTestMessenger()
    var resetReply: [String: Any]?
    let input = FlutterStandardTypedData(bytes: try JSONSerialization.data(withJSONObject: ["op": "reset"]))
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive()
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testBeforeGenericDispatch: { entered.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 8), .success) })
    let messenger = NativeBridgeTestMessenger()
    let input = FlutterStandardTypedData(bytes: try JSONSerialization.data(withJSONObject: ["op": "reset"]))
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive()
      messenger.call("nativeCall", arguments: input) {
        XCTAssertEqual(($0 as? FlutterError)?.code, "app_inactive")
        self.expectRemovalBlocked(gate, by: .busy); replied.fulfill()
      }
    }
    wait(for: [entered], timeout: 8)
    onMain { bridge.resetSensitiveState(); bridge.didBecomeActive() }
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
      let bridge = NativeBridge(testVault: coordinator, admission: admission,
        testGenericResult: { _ in nil }, testGenericReset: { verified && IOSNativeOwner.reset() })
      let messenger = NativeBridgeTestMessenger()
      onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission, testInventory: {
      entered.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 8), .success); return .empty
    })
    let messenger = NativeBridgeTestMessenger()
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive()
      messenger.call("vaultInventory", arguments: nil) {
        XCTAssertEqual(($0 as? FlutterError)?.code, "vault_inactive")
        self.expectRemovalBlocked(gate, by: .busy); replied.fulfill()
      }
    }
    wait(for: [entered], timeout: 8)
    expectRemovalBlocked(gate, by: .busy)
    onMain { bridge.resetSensitiveState(); bridge.didBecomeActive() }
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission, testInventory: {
      inspections += 1
      return .empty
    })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }

    let owner = try gate.reserveOwner()
    owner.block()
    owner.close()
    let reply = bridgeCall(messenger, "vaultInventory", nil) as? FlutterError

    XCTAssertEqual(reply?.code, "vault_storage")
    XCTAssertEqual(reply?.message, "Custody cleanup was not confirmed.")
    XCTAssertNil(reply?.details)
    XCTAssertEqual(inspections, 0)
  }

  func testInventoryCleanupFaultWinsAtDeliveryAfterObservationAdmission() throws {
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate)
    let entered = expectation(description: "inventory observation admitted")
    let replied = expectation(description: "cleanup fault delivered")
    let release = DispatchSemaphore(value: 0)
    let bridge = NativeBridge(testVault: coordinator, admission: admission, testInventory: {
      entered.fulfill()
      XCTAssertEqual(release.wait(timeout: .now() + 8), .success)
      return .empty
    })
    let messenger = NativeBridgeTestMessenger()
    let faultSource = try gate.acquireObservation()
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil })
      bridge.didBecomeActive()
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

  func testRecoveryPreflightRetainsRootThroughRefusedPresentationReply() throws {
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate(), keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate)
    let entered = expectation(description: "recovery preflight admitted"), replied = expectation(description: "no presenter reply")
    let release = DispatchSemaphore(value: 0)
    let bridge = NativeBridge(testVault: coordinator, admission: admission, testInventory: {
      entered.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 8), .success); return .empty
    })
    let messenger = NativeBridgeTestMessenger()
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive()
      messenger.call("launchRecovery", arguments: ["version": 1, "mode": "restore", "profile": "ios-keychain-device-passcode"]) {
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

  func testPrivateReviewAndDetachedCameraUseOutliveHiddenAcknowledgement() throws {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)
    let arguments: [String: Any] = ["version": 1, "id": String(repeating: "a", count: 64)]
    let opened = bridgeCall(messenger, "startVaultReviewScan", arguments) as? [String: Any]
    let handle = try XCTUnwrap(opened?["handle"] as? String)
    var use: IOSVaultStorageGate.Use?
    onMain {
      let camera = bridge.reserveCamera(viewId: 14, handle: handle)!
      use = bridge.acquireCameraUse(camera)
    }
    XCTAssertNotNil(use)
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    _ = bridgeCall(messenger, "cancelVaultReviewScan", arguments)
    XCTAssertEqual((bridgeCall(messenger, "acknowledgeVaultReviewScanHidden", arguments) as? [String: Any])?["status"] as? String, "closed")
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    use?.close()
    let removal = try coordinator.storageGate.reserveRemoval(); removal.close()
  }

  func testPrivateAddressRootExcludesRemovalBeforeReadAndUntilHiddenAck() throws {
    let admission = IOSRustAdmission(), keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)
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
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testVault: coordinator, admission: admission, testPresentationSafe: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)
    let arguments: [String: Any] = ["version": 1, "id": String(repeating: "a", count: 64)]
    XCTAssertNotNil((bridgeCall(messenger, "revealAccount", arguments) as? [String: Any])?["display"])
    XCTAssertFalse(coordinator.isBusy)
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    let stale: [String: Any] = ["version": 1, "id": String(repeating: "b", count: 64)]
    XCTAssertEqual((bridgeCall(messenger, "cancelAccountReveal", stale) as? [String: Any])?["status"] as? String, "absent")
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    _ = bridgeCall(messenger, "cancelAccountReveal", arguments)
    let removal = try coordinator.storageGate.reserveRemoval(); removal.close()
  }

  private func expectRemovalBlocked(_ gate: IOSVaultStorageGate, by expected: IOSVaultFailure,
                                    file: StaticString = #filePath, line: UInt = #line) {
    do {
      let removal = try gate.reserveRemoval()
      removal.close()
      XCTFail("Unexpected removal admission", file: file, line: line)
    } catch { XCTAssertEqual(error as? IOSVaultFailure, expected, file: file, line: line) }
  }

  func testCoordinatorRejectsForeignAndClosedRootsBeforeNativeBegin() throws {
    let gate = IOSVaultStorageGate(), other = IOSVaultStorageGate()
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
    sessions.beginStatus = 4
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(),
      storageGate: gate, sessions: sessions)
    let foreign = try other.reserveOwner(), stale = try gate.reserveOwner()
    stale.close()
    let current = try gate.reserveOwner()
    onMain {
      coordinator.didBecomeActive()
      for owner in [foreign, stale] {
        coordinator.withStorageOwner(owner) {
          coordinator.finishSigning(binding: VaultNativeBinding(), deadline: IOSMonotonicClock.now() + 120) {
            XCTAssertEqual($0.failure, .cancelled)
          }
        }
      }
      XCTAssertEqual(sessions.begins, 0)
      coordinator.withStorageOwner(current) {
        coordinator.finishSigning(binding: VaultNativeBinding(), deadline: IOSMonotonicClock.now() + 120) {
          XCTAssertEqual($0.failure, .busy)
        }
      }
      coordinator.finishSigning(binding: VaultNativeBinding(), deadline: IOSMonotonicClock.now() + 120) {
        XCTAssertEqual($0.failure, .busy)
      }
    }
    XCTAssertEqual(sessions.begins, 1)
    XCTAssertTrue(keychain.contexts.isEmpty)
    XCTAssertTrue(current.isCurrent)
    XCTAssertFalse(gate.hasCleanupFault)
    foreign.close(); current.close()
    let removal = try gate.reserveRemoval(); removal.close()
  }

  func testCoordinatorExclusiveAdmissionPrecedesEveryNativeBeginAndIdleReset() throws {
    for kind in ["root", "observation", "removal"] {
      let gate = IOSVaultStorageGate(), keychain = RemovalKeychain(), sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(present: true),
        storageGate: gate, sessions: sessions)
      let root = kind == "root" ? try gate.reserveOwner() : nil
      let observation = kind == "observation" ? try gate.acquireObservation() : nil
      let removal = kind == "removal" ? try gate.reserveRemoval() : nil
      onMain {
        coordinator.didBecomeActive()
        coordinator.exportAccount(id: Self.accountRevealId) { XCTAssertEqual($0.failure, .busy) }
        coordinator.finishSigning(binding: VaultNativeBinding(), deadline: IOSMonotonicClock.now() + 120) {
          XCTAssertEqual($0.failure, .busy)
        }
        coordinator.revealPhrase(id: String(repeating: "a", count: 64),
          conceal: { _ in XCTFail("Rejected custody cannot conceal another owner") }) { XCTAssertEqual($0.failure, .busy) }
        coordinator.beginReviewScan() { XCTAssertEqual($0.failure, .busy) }
        coordinator.removeConfirmedVault { XCTAssertEqual($0.failure, .busy) }
        coordinator.didEnterBackground()
      }
      XCTAssertEqual(sessions.begins, 0); XCTAssertEqual(sessions.phraseBegins, 0)
      XCTAssertEqual(sessions.resets, 0)
      XCTAssertTrue(keychain.events.isEmpty)
      XCTAssertFalse(gate.hasCleanupFault)
      root?.close(); observation?.close(); removal?.close()
      let next = try gate.reserveRemoval(); next.close()
    }
  }

  func testCoordinatorBorrowedRootCancellationWaitsForActualViewingWorkerDrain() throws {
    let gate = IOSVaultStorageGate(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), storageGate: gate, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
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
    let gate = IOSVaultStorageGate(), keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), storageGate: gate)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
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

  func testCoordinatorUnknownBeginPoisonsSharedGateBeforeAnyOtherCustody() throws {
    let gate = IOSVaultStorageGate(), keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
    sessions.beginStatus = 99
    let first = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(),
      storageGate: gate, sessions: sessions)
    let second = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), storageGate: gate)
    onMain {
      first.didBecomeActive(); second.didBecomeActive()
      first.finishSigning(binding: VaultNativeBinding(), deadline: IOSMonotonicClock.now() + 120) {
        XCTAssertEqual($0.failure, .storage)
      }
      second.exportAccount(id: Self.accountRevealId) { XCTAssertEqual($0.failure, .storage) }
    }
    XCTAssertEqual(sessions.begins, 1)
    XCTAssertTrue(keychain.contexts.isEmpty)
    XCTAssertTrue(first.hasCleanupFault); XCTAssertTrue(second.hasCleanupFault)
    expectRemovalBlocked(gate, by: .storage)
  }

  func testCoordinatorAmbiguousBeginBlocksExactRootReentryBeforeFailureCallback() throws {
    for purpose in ["sign", "phrase"] {
      let gate = IOSVaultStorageGate(), keychain = SyntheticVaultKeychain()
      let firstSessions = FaultVaultSessions(), secondSessions = FaultVaultSessions()
      firstSessions.beginStatus = 99
      firstSessions.phraseBeginOverride = { VaultPhraseBeginResult(status: 99, handle: VaultNativeToken()) }
      secondSessions.beginStatus = 4
      let first = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(),
        storageGate: gate, sessions: firstSessions)
      let second = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(),
        storageGate: gate, sessions: secondSessions)
      let root = try gate.reserveOwner()
      onMain {
        first.didBecomeActive(); second.didBecomeActive()
        func rejected(_ failure: IOSVaultFailure?) {
          XCTAssertEqual(failure, .storage)
          XCTAssertTrue(gate.hasCleanupFault)
          second.withStorageOwner(root) {
            second.finishSigning(binding: VaultNativeBinding(), deadline: IOSMonotonicClock.now() + 120) {
              XCTAssertEqual($0.failure, .storage)
            }
          }
        }
        first.withStorageOwner(root) {
          if purpose == "sign" {
            first.finishSigning(binding: VaultNativeBinding(), deadline: IOSMonotonicClock.now() + 120) { rejected($0.failure) }
          } else {
            first.revealPhrase(id: String(repeating: "a", count: 64),
              conceal: { _ in XCTFail("Ambiguous begin cannot present words") }) { rejected($0.failure) }
          }
        }
      }
      XCTAssertEqual(secondSessions.begins, 0)
      XCTAssertTrue(keychain.contexts.isEmpty)
      root.close()
    }
  }

  func testAcceptedViewingExportRejectsPublicationAndDrainsBorrowedRootAfterCallerClosesIt() throws {
    let gate = IOSVaultStorageGate(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), storageGate: gate, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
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

  func testCoordinatorBorrowedRootTransfersScanWithoutAStorageAdmissionGap() throws {
    let gate = IOSVaultStorageGate(), keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), storageGate: gate)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let root = try gate.reserveOwner()
    let prepared = expectation(description: "borrowed scan prepared")
    let transferred = expectation(description: "borrowed scan transfer drained")
    var handle: VaultNativeToken?
    onMain {
      coordinator.withStorageOwner(root) {
        coordinator.beginReviewScan() { result in
          XCTAssertNil(result.failure)
          handle = (try? result.get())?.0.copyHandle()
          prepared.fulfill()
        }
      }
    }
    wait(for: [prepared], timeout: 8)
    let exact = try XCTUnwrap(handle)
    onMain {
      coordinator.transferReviewScan(handle: exact) { result in
        XCTAssertNil(result.failure)
        XCTAssertTrue(root.isCurrent)
        self.expectRemovalBlocked(gate, by: .busy)
        transferred.fulfill()
      }
    }
    wait(for: [transferred], timeout: 8)
    XCTAssertEqual(vault_native_status(exact), 6)
    XCTAssertEqual(vault_native_cancel_handle(exact), 0)
    root.close()
    let removal = try gate.reserveRemoval(); removal.close()
  }

  func testCoordinatorSelectsOnlyTheExplicitMultipleRecipientNativeProfile() {
    let sessions = FaultVaultSessions()
    sessions.cancelStatus = 0
    sessions.reviewScanOverride = { _ in
      var result = VaultScanResult(); result.status = 0
      withUnsafeMutableBytes(of: &result.handle.bytes) { $0[0] = 1 }
      result.lifetime_kind = IOSQrLifetime.timedTag
      result.remaining_ms = 120_000
      return result
    }
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(),
      sessions: sessions
    )
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let finished = expectation(description: "multiple recipient scan prepared")
    var scanOwner: IOSVaultScanHandleOwner?
    onMain {
      coordinator.beginMultipleRecipientReviewScan() { result in
        XCTAssertNil(result.failure)
        scanOwner = try? result.get().0
        finished.fulfill()
      }
    }
    wait(for: [finished], timeout: 8)
    XCTAssertEqual(sessions.reviewProfiles.count, 1)
    guard case .multipleRecipientV1? = sessions.reviewProfiles.last else {
      return XCTFail("wrong native review profile")
    }
    XCTAssertNotNil(scanOwner?.copyHandle())
    onMain { coordinator.didEnterBackground() }
    awaitCleanup(coordinator)
    XCTAssertEqual(sessions.cancellations, 1)
  }

  func testCoordinatorSelectsOnlyTheExplicitIndependentBatchNativeProfile() {
    let sessions = FaultVaultSessions()
    sessions.cancelStatus = 0
    sessions.reviewScanOverride = { _ in
      var result = VaultScanResult(); result.status = 0
      withUnsafeMutableBytes(of: &result.handle.bytes) { $0[0] = 2 }
      result.lifetime_kind = IOSQrLifetime.timedTag
      result.remaining_ms = 120_000
      return result
    }
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(),
      sessions: sessions
    )
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let finished = expectation(description: "independent batch scan prepared")
    var scanOwner: IOSVaultScanHandleOwner?
    onMain {
      coordinator.beginIndependentBatchReviewScan() { result in
        XCTAssertNil(result.failure)
        scanOwner = try? result.get().0
        finished.fulfill()
      }
    }
    wait(for: [finished], timeout: 8)
    XCTAssertEqual(sessions.reviewProfiles.count, 1)
    guard case .independentTransactionBatchV1? = sessions.reviewProfiles.last else {
      return XCTFail("wrong native review profile")
    }
    XCTAssertNotNil(scanOwner?.copyHandle())
    onMain { coordinator.didEnterBackground() }
    awaitCleanup(coordinator)
    XCTAssertEqual(sessions.cancellations, 1)
  }

  func testSelectedNetworkEnforcesTheRealExpandedReviewProfilePolicy() {
    let record = CurrentCustodyFixture.mainnetRecord
    record.withUnsafeBytes { bytes in
      let protected = bytes.bindMemory(to: UInt8.self)
      let install = vault_viewing_install_begin()
      XCTAssertEqual(install.status, 0)
      XCTAssertEqual(vault_custody_viewing_install_prepare(
        install.install, protected.baseAddress, protected.count), 0)
      XCTAssertEqual(vault_viewing_install_commit(install.install), 0)
      let multiple = vault_custody_begin_multiple_recipient_review_scan()
      XCTAssertEqual(multiple.status, 0)
      XCTAssertTrue(withUnsafeBytes(of: multiple.handle.bytes) { $0.contains { $0 != 0 } })
      XCTAssertEqual(vault_native_cancel_handle(multiple.handle), 0)
      let batch = vault_custody_begin_independent_batch_review_scan()
      XCTAssertEqual(batch.status, 0)
      XCTAssertTrue(withUnsafeBytes(of: batch.handle.bytes) { $0.contains { $0 != 0 } })
      XCTAssertEqual(vault_native_cancel_handle(batch.handle), 0)
    }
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
        XCTAssertNil(result.failure); XCTAssertFalse(coordinator.isBusy); finished.fulfill()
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
                            begin: @escaping () -> VaultQrLifetimeLeaseResult = vault_address_scan_begin) -> IOSVaultAddressScan {
    IOSVaultAddressScan(coordinator: coordinator, now: clock.now, foreground: foreground,
      cameraOccupied: { registry.hasOwner }, beginNative: begin,
      registerCamera: { registry.beginScan($0, purpose: .receiveAddress) },
      clearCamera: { registry.clearHandle($0)?() }, cancelNative: vault_native_cancel_handle, revoke: { _ in })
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
    onMain { coordinator.revealPhrase(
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
    let firstBytes = IOSPassphraseUTF8(first)!, confirmationBytes = IOSPassphraseUTF8(confirmation)!
    onMain {
      coordinator.submitPassphrase(
        id: id, first: firstBytes, confirmation: confirmationBytes, completion: completion)
    }
    firstBytes.close(); confirmationBytes.close()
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
    XCTAssertEqual(sessions.passphraseCloseCommits, 1)
  }

  func testPassphrasePendingStatusNeverPublishesBaseOrPassphrase() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      sessions: sessions)
    sessions.passphraseStatusOverride = {
      VaultPassphraseContextStateResult(status: 4, kind: 1)
    }
    onMain { XCTAssertEqual(coordinator.passphraseContextKind(), .unavailable) }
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

  func testPassphraseCloseKeepsExactTokenAndSelectionUntilPendingClaimsDrain() throws {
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
    sessions.passphraseCloseCommitOverride = { token in
      if sessions.passphraseCloseCommits < 3 { return 4 }
      terminalAttempt.fulfill()
      _ = allowTerminal.wait(timeout: .now() + 8)
      return vault_passphrase_context_close_commit(token)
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
    XCTAssertEqual(sessions.passphraseCloseCommits, 3)
    allowTerminal.signal()
    wait(for: [closed], timeout: 8)
    onMain { XCTAssertEqual(coordinator.passphraseContextKind(), .base) }
    XCTAssertEqual(callbacks, 1)
    XCTAssertFalse(coordinator.isBusy)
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
      coordinator.willResignActive(allowIdleReset: false)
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
    XCTAssertEqual(sessions.passphraseCloseCommits, 1)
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
    onMain { coordinator.willResignActive(allowIdleReset: false) }
    awaitCleanup(coordinator)
    onMain {
      XCTAssertEqual(coordinator.passphraseContextKind(), .passphrase)
      XCTAssertEqual(sessions.passphraseCloseBegins, 0)
      XCTAssertEqual(sessions.passphraseCloseCommits, 0)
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
    XCTAssertEqual(sessions.passphraseCloseCommits, 1)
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
      VaultPassphraseContextStateResult(status: 14, kind: 0)
    }
    let closed = expectation(description: "native owner closes despite unavailable public status")
    onMain {
      coordinator.didEnterBackground(allowIdleReset: false)
      func observe() {
        if sessions.passphraseCloseCommits > 0, !coordinator.isBusy {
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
    XCTAssertEqual(sessions.passphraseCloseCommits, 1)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testPassphraseOverlayBlocksMarkedTextAndConfiguresSecureFieldsWithoutSubmitting() throws {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator)
    let baselineReads = keychain.readPolicies.count
    let shown = expectation(description: "passphrase overlay presented")
    let done = expectation(description: "passphrase overlay closes")
    var controller: IOSPassphraseViewController!, window: UIWindow!, previous: UIWindow?
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      let presenter = UIViewController()
      window = UIWindow(windowScene: scene); window.rootViewController = presenter; window.makeKeyAndVisible()
      controller = IOSPassphraseViewController(
        id: "passphrase-overlay", coordinator: coordinator,
        storageOwner: try! coordinator.storageGate.reserveOwner()
      ) { result in
        XCTAssertEqual(result.failure, .cancelled)
        done.fulfill()
      }
      controller.setTestCapture { .safe }
      controller.testFocus = { _ in }
      if #available(iOS 17.0, *) {
        controller.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
      }
      presenter.present(controller, animated: false, completion: { shown.fulfill() })
    }
    wait(for: [shown], timeout: 8)
    onMain {
      controller.view.layoutIfNeeded()
      let scroll = controller.testScrollView
      let submit = controller.testSubmitButton
      let cancel = controller.testCancelButton
      let submitRect = submit.convert(submit.bounds, to: controller.view)
      let cancelRect = cancel.convert(cancel.bounds, to: controller.view)
      XCTAssertGreaterThanOrEqual(submitRect.minY, scroll.frame.maxY + 15)
      XCTAssertLessThanOrEqual(cancelRect.maxY, controller.view.keyboardLayoutGuide.layoutFrame.minY - 15)
      XCTAssertLessThanOrEqual(cancelRect.maxY, controller.view.safeAreaLayoutGuide.layoutFrame.maxY - 15)
      scroll.setContentOffset(CGPoint(x: 0, y: 60), animated: false)
      controller.view.layoutIfNeeded()
      XCTAssertEqual(submit.convert(submit.bounds, to: controller.view), submitRect)
      XCTAssertEqual(cancel.convert(cancel.bounds, to: controller.view), cancelRect)
      for field in [controller.testFirstField, controller.testConfirmationField] {
        XCTAssertTrue(field.isSecureTextEntry)
        XCTAssertEqual(field.textContentType, .oneTimeCode)
        XCTAssertEqual(field.autocorrectionType, .no)
        XCTAssertEqual(field.spellCheckingType, .no)
        XCTAssertEqual(field.smartQuotesType, .no)
        XCTAssertEqual(field.smartDashesType, .no)
        XCTAssertEqual(field.smartInsertDeleteType, .no)
        XCTAssertEqual(field.autocapitalizationType, .none)
        XCTAssertNil(field.restorationIdentifier)
        XCTAssertEqual(field.borderStyle, .none)
        XCTAssertEqual(field.backgroundColor, IOSRecoveryStyle.base)
        XCTAssertEqual(field.layer.cornerRadius, IOSRecoveryStyle.inputRadius)
        XCTAssertEqual(field.leftView?.frame.width, 12)
        XCTAssertEqual(field.rightView?.frame.width, 12)
      }
      XCTAssertEqual(controller.testFirstField.placeholder, "Enter passphrase")
      XCTAssertEqual(controller.testConfirmationField.placeholder, "Enter it again")
      XCTAssertEqual(controller.testFirstLabel.text, "Passphrase")
      XCTAssertEqual(controller.testConfirmationLabel.text, "Confirm passphrase")
      XCTAssertFalse(controller.testFirstLabel.isAccessibilityElement)
      XCTAssertFalse(controller.testConfirmationLabel.isAccessibilityElement)
      XCTAssertTrue(controller.testFirstLabel.accessibilityElementsHidden)
      XCTAssertTrue(controller.testConfirmationLabel.accessibilityElementsHidden)
      XCTAssertTrue(controller.testFirstLabel.adjustsFontForContentSizeCategory)
      XCTAssertTrue(controller.testConfirmationLabel.adjustsFontForContentSizeCategory)
      controller.view.layoutIfNeeded()
      XCTAssertGreaterThan(controller.testFirstLabel.intrinsicContentSize.height, 0)
      XCTAssertGreaterThan(controller.testConfirmationLabel.intrinsicContentSize.height, 0)
      XCTAssertTrue(controller.testFirstLabel.isDescendant(of: controller.testScrollView))
      XCTAssertTrue(controller.testConfirmationLabel.isDescendant(of: controller.testScrollView))
      XCTAssertTrue(controller.testFirstField.isDescendant(of: controller.testScrollView))
      XCTAssertFalse(controller.testSubmitButton.isDescendant(of: controller.testScrollView))
      XCTAssertFalse(controller.testCancelButton.isDescendant(of: controller.testScrollView))
      XCTAssertEqual(controller.testSubmitButton.configuration?.title, "Open wallet")
      XCTAssertTrue(controller.testSubmitButton.isEnabled)
      XCTAssertTrue(controller.testCancelButton.superview === controller.view)
      XCTAssertFalse(controller.testSubmitButton.superview === controller.testCancelButton.superview)
      let safe = controller.view.safeAreaLayoutGuide.layoutFrame
      XCTAssertEqual(cancel.center.y - cancel.bounds.height / 2, safe.minY + 6)
      XCTAssertEqual(cancelRect.size, CGSize(width: 44, height: 44))
      XCTAssertEqual(cancelRect.maxX, safe.maxX - 16)
      XCTAssertEqual(scroll.center.y - scroll.bounds.height / 2, safe.minY + 56)
      XCTAssertEqual(scroll.frame.minY - cancelRect.maxY, 6)
      XCTAssertGreaterThan(controller.testScrollView.contentSize.height, 0)
      controller.testSubmit()
      XCTAssertEqual(controller.testError, "Enter a passphrase.")
      XCTAssertEqual(sessions.passphraseSubmits, 0)
      XCTAssertEqual(keychain.readPolicies.count, baselineReads)
      XCTAssertTrue(controller.testSubmitButton.isEnabled)
      XCTAssertFalse(controller.textFieldShouldReturn(controller.testConfirmationField))
      XCTAssertEqual(controller.testError, "Enter a passphrase.")
      XCTAssertEqual(sessions.passphraseSubmits, 0)
      XCTAssertEqual(keychain.readPolicies.count, baselineReads)
      controller.testFirstField.text = "public passphrase"
      controller.testFirstField.sendActions(for: .editingChanged)
      XCTAssertTrue(controller.testSubmitButton.isEnabled)
      controller.testSubmit()
      XCTAssertEqual(controller.testError, "Enter a passphrase.")
      XCTAssertEqual(sessions.passphraseSubmits, 0)
      XCTAssertEqual(keychain.readPolicies.count, baselineReads)
      controller.testFirstField.text = ""
      controller.testConfirmationField.text = "public passphrase"
      controller.testConfirmationField.sendActions(for: .editingChanged)
      XCTAssertTrue(controller.testSubmitButton.isEnabled)
      controller.testSubmit()
      XCTAssertEqual(controller.testError, "Enter a passphrase.")
      XCTAssertEqual(sessions.passphraseSubmits, 0)
      XCTAssertEqual(keychain.readPolicies.count, baselineReads)
      controller.testFirstField.text = "public passphrase"
      controller.testConfirmationField.text = "public passphrase"
      controller.testConfirmationField.sendActions(for: .editingChanged)
      XCTAssertTrue(controller.testSubmitButton.isEnabled)
      controller.testConfirmationField.text = ""
      controller.testConfirmationField.sendActions(for: .editingChanged)
      XCTAssertTrue(controller.testSubmitButton.isEnabled)
      controller.testFirstField.text = "unfinished"
      controller.testConfirmationField.text = "unfinished"
      controller.testConfirmationField.sendActions(for: .editingChanged)
      XCTAssertTrue(controller.testSubmitButton.isEnabled)
      controller.testMarkedText = { true }
      controller.testSubmit()
      XCTAssertEqual(controller.testError, "Finish entering both passphrases before continuing.")
      XCTAssertEqual(sessions.passphraseSubmits, 0)
      XCTAssertEqual(keychain.readPolicies.count, baselineReads)
      controller.close()
      XCTAssertTrue(submit.superview!.accessibilityElementsHidden)
      XCTAssertFalse(controller.view.subviews.last!.isHidden)
    }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(sessions.passphraseCancels, 1)
    onMain { window.isHidden = true; previous?.makeKey() }
  }

  func testPassphraseOverlayKeepsWhitespaceValidAndClosesOnTerminalRootFailure() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let baselineReads = keychain.readPolicies.count
    keychain.protectedCopyFailure = errSecUserCanceled
    let shown = expectation(description: "passphrase overlay presented")
    let failed = expectation(description: "terminal Root64 failure closes the overlay")
    var controller: IOSPassphraseViewController!, window: UIWindow!, previous: UIWindow?
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      let presenter = UIViewController()
      window = UIWindow(windowScene: scene); window.rootViewController = presenter; window.makeKeyAndVisible()
      controller = IOSPassphraseViewController(
        id: "passphrase-whitespace-retry", coordinator: coordinator,
        storageOwner: try! coordinator.storageGate.reserveOwner()
      ) { result in
        XCTAssertEqual(result.failure, .custodyCorrupt)
        failed.fulfill()
      }
      controller.setTestCapture { .safe }
      controller.testFocus = { _ in }
      presenter.present(controller, animated: false) { shown.fulfill() }
    }
    wait(for: [shown], timeout: 8)
    onMain {
      controller.testFirstField.text = " "
      controller.testConfirmationField.text = " "
      controller.testFirstField.sendActions(for: .editingChanged)
      controller.testConfirmationField.sendActions(for: .editingChanged)
      XCTAssertTrue(controller.testSubmitButton.isEnabled, "Whitespace is a valid, untrimmed passphrase")
      controller.testSubmit()
      XCTAssertFalse(controller.testSubmitButton.isEnabled, "Pending authentication disables resubmission")
      XCTAssertTrue(controller.testSubmitButton.superview!.accessibilityElementsHidden)
    }
    wait(for: [failed], timeout: 8)
    onMain {
      XCTAssertNil(controller.presentingViewController)
      XCTAssertTrue(controller.testSubmitButton.superview!.accessibilityElementsHidden)
      XCTAssertTrue(controller.testFirstField.text?.isEmpty == true)
      XCTAssertTrue(controller.testConfirmationField.text?.isEmpty == true)
      XCTAssertNil(controller.testError)
      XCTAssertEqual(controller.testSubmitButton.configuration?.title, "Open wallet")
      XCTAssertEqual(sessions.passphraseSubmits, 1)
      XCTAssertEqual(keychain.readPolicies.count, baselineReads + 1)
    }
    keychain.protectedCopyFailure = nil
    XCTAssertEqual(sessions.passphrasePrepares, 0)
    XCTAssertEqual(sessions.passphraseCommits, 0)
    XCTAssertEqual(sessions.passphraseCancels, 1)
    XCTAssertFalse(coordinator.isBusy)
    onMain { window.isHidden = true; previous?.makeKeyAndVisible() }
  }

  func testAppAppearanceAcceptsOnlyTheExactPublicContract() {
    XCTAssertNotNil(IOSAppAppearanceCommand.parse(method: "appAppearanceRead", arguments: ["version": 1]))
    for mode in IOSAppAppearance.allCases {
      guard case .write(let actual)? = IOSAppAppearanceCommand.parse(
        method: "appAppearanceWrite", arguments: ["version": 1, "theme": mode.rawValue]) else {
        XCTFail("Expected exact appearance write"); continue
      }
      XCTAssertEqual(actual, mode)
    }
    for arguments: [String: Any] in [
      ["version": true, "theme": "dark"], ["version": 1.0, "theme": "dark"],
      ["version": 1, "theme": "other"], ["version": 1, "theme": 0],
      ["version": 1, "theme": "dark", "network": 0], ["theme": "dark"],
    ] {
      XCTAssertNil(IOSAppAppearanceCommand.parse(method: "appAppearanceWrite", arguments: arguments))
    }
    XCTAssertNil(IOSAppAppearanceCommand.parse(method: "appAppearanceRead",
      arguments: ["version": 1, "theme": "dark"]))
  }

  func testAppAppearanceIsAppWideAndPersistsTheExactThemeKey() throws {
    let suite = "public-appearance-" + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = IOSAppAppearanceStore(defaults: defaults)
    XCTAssertEqual(store.read(), .system)
    for mode in IOSAppAppearance.allCases {
      XCTAssertTrue(store.write(mode))
      XCTAssertEqual(defaults.string(forKey: "vault_ui_theme"), mode.rawValue)
      XCTAssertEqual(IOSAppAppearanceStore(defaults: defaults).read(), mode)
    }
    XCTAssertEqual(Set(defaults.persistentDomain(forName: suite)!.keys), ["vault_ui_theme"])
  }

  func testAppAppearanceOnlyRecolorsTheSameWindowAndOpaquePrivacyCover() throws {
    let suite = "public-appearance-window-" + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = IOSAppAppearanceStore(defaults: defaults)
    onMain {
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 812))
      let controller = UIViewController()
      controller.view.backgroundColor = IOSRecoveryStyle.ground
      window.rootViewController = controller
      let appearance = IOSPrivacyCoverAppearance()
      let tag = IOSScanPreviewHost.privacyCoverTag
      appearance.install(in: window, tag: tag)
      let cover = window.viewWithTag(tag)!
      let publicMarks = cover.subviews.compactMap { $0 as? UIImageView }
      XCTAssertEqual(publicMarks.count, 1, "The public bundled seal must decode without private snapshots")
      XCTAssertNotNil(publicMarks.first?.image)
      XCTAssertTrue(cover.accessibilityElementsHidden)
      for mode in [IOSAppAppearance.light, .dark, .system] {
        XCTAssertTrue(store.write(mode)); store.apply(to: window)
        XCTAssertEqual(window.overrideUserInterfaceStyle, mode.style)
        XCTAssertTrue(window.rootViewController === controller)
        XCTAssertTrue(window.viewWithTag(tag) === cover)
        XCTAssertEqual(cover.alpha, 1)
        XCTAssertFalse(cover.isHidden)
        XCTAssertTrue(cover.isUserInteractionEnabled)
        XCTAssertTrue(cover.superview === window)
        if mode != .system {
          let selectedTraits = UITraitCollection(userInterfaceStyle: mode.style)
          XCTAssertEqual(controller.view.backgroundColor?.resolvedColor(with: window.traitCollection),
            IOSRecoveryStyle.ground.resolvedColor(with: selectedTraits))
        }
      }
    }
  }

  func testAppAppearanceLeavesUnownedSceneWindowsTransparent() throws {
    let suite = "public-appearance-owned-window-" + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = IOSAppAppearanceStore(defaults: defaults)
    onMain {
      guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
        .first(where: { $0.activationState == .foregroundActive }),
        let delegate = scene.delegate as? SceneDelegate, let owned = delegate.window else {
        XCTFail("The actual app-owned scene window is required"); return
      }
      let previousStyle = owned.overrideUserInterfaceStyle
      let previousBackground = owned.backgroundColor
      let other = UIWindow(windowScene: scene)
      other.rootViewController = UIViewController()
      other.backgroundColor = .clear
      other.overrideUserInterfaceStyle = .unspecified
      other.windowLevel = .normal + 1
      defer {
        other.isHidden = true; other.windowScene = nil
        owned.overrideUserInterfaceStyle = previousStyle
        owned.backgroundColor = previousBackground
      }
      XCTAssertTrue(scene.windows.contains { $0 === other })
      for mode in IOSAppAppearance.allCases {
        XCTAssertTrue(store.write(mode)); store.applyToWindows()
        XCTAssertEqual(owned.overrideUserInterfaceStyle, mode.style)
        XCTAssertEqual(other.overrideUserInterfaceStyle, .unspecified)
        XCTAssertEqual(other.backgroundColor, .clear,
          "UIKit overlay windows must not receive the app's opaque ground colour")
      }
    }
  }

  func testPassphraseSpaceWarningUsesUnicodeZsWithoutChangingInput() {
    let spaces = [" ", "\u{00A0}", "\u{1680}", "\u{2000}", "\u{2001}", "\u{2002}", "\u{2003}",
      "\u{2004}", "\u{2005}", "\u{2006}", "\u{2007}", "\u{2008}", "\u{2009}", "\u{200A}", "\u{202F}", "\u{205F}", "\u{3000}"]
    for space in spaces {
      for value in [space, space + "public", "public" + space, "public" + space + space + "fixture"] {
        XCTAssertTrue(IOSPassphraseSpaceWarning.matches(value))
      }
      XCTAssertFalse(IOSPassphraseSpaceWarning.matches("public" + space + "fixture"))
    }
    for value in ["", "public", "public fixture", "\tpublic", "public\n", "public\u{2028}fixture", "public\u{200B}fixture"] {
      XCTAssertFalse(IOSPassphraseSpaceWarning.matches(value))
    }
    XCTAssertTrue(IOSPassphraseSpaceWarning.matches("public \u{3000}fixture"))
  }

  func testPassphraseSpaceWarningAnnouncesVisibilityEdgesFromFirstFieldOnly() throws {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator)
    let baseline = keychain.readPolicies.count
    let shown = expectation(description: "public warning input shown"), done = expectation(description: "public warning input closed")
    var window: UIWindow!, previous: UIWindow?, controller: IOSPassphraseViewController!
    var announcements: [String] = []
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }; window = UIWindow(windowScene: scene)
      let presenter = UIViewController(); window.rootViewController = presenter; window.makeKeyAndVisible()
      controller = IOSPassphraseViewController(id: "public-space-warning", coordinator: coordinator,
        storageOwner: try coordinator.storageGate.reserveOwner()) { _ in done.fulfill() }
      controller.setTestCapture { .safe }; controller.testFocus = { _ in }
      controller.testSpaceWarningAnnouncement = { announcements.append($0) }
      presenter.present(controller, animated: false) { shown.fulfill() }
    }
    wait(for: [shown], timeout: 8)
    onMain {
      controller.testFirstField.text = " public"; controller.testFirstField.sendActions(for: .editingChanged)
      XCTAssertTrue(controller.testSpaceWarningVisible); XCTAssertEqual(announcements, [IOSNativeCopy.passphraseSpaceWarning])
      controller.testFirstField.text = " public fixture"; controller.testFirstField.sendActions(for: .editingChanged)
      XCTAssertEqual(announcements.count, 1)
      controller.testFirstField.text = "public fixture"; controller.testFirstField.sendActions(for: .editingChanged)
      controller.testConfirmationField.text = " confirmation "; controller.testConfirmationField.sendActions(for: .editingChanged)
      XCTAssertFalse(controller.testSpaceWarningVisible); XCTAssertEqual(announcements.count, 1)
      controller.testFirstField.text = "public  fixture"; controller.testFirstField.sendActions(for: .editingChanged)
      XCTAssertTrue(controller.testSpaceWarningVisible); XCTAssertEqual(announcements.count, 2)
      controller.testFirstField.text = ""; controller.testFirstField.sendActions(for: .editingChanged)
      XCTAssertFalse(controller.testSpaceWarningVisible)
      controller.testSubmit(); XCTAssertEqual(controller.testError, "Enter a passphrase.")
      controller.testFirstField.text = " public"; controller.testFirstField.sendActions(for: .editingChanged)
      controller.testConfirmationField.text = ""; controller.testSubmit()
      XCTAssertTrue(controller.testSpaceWarningVisible); XCTAssertEqual(announcements.count, 3)
      XCTAssertEqual(controller.testError, "Enter a passphrase.")
      XCTAssertTrue(controller.testFirstField.isSecureTextEntry); XCTAssertTrue(controller.testConfirmationField.isSecureTextEntry)
      XCTAssertEqual(sessions.passphraseSubmits, 0); XCTAssertEqual(keychain.readPolicies.count, baseline)
      controller.testCancelButton.sendActions(for: .touchUpInside)
    }
    wait(for: [done], timeout: 8)
    onMain { XCTAssertFalse(controller.testSpaceWarningVisible); window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
  }

  func testPassphraseSpaceWarningDoesNotBlockOrRewriteMatchingBytes() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let baselineReads = keychain.readPolicies.count
    let publicValue = "\u{00A0}public  fixture\u{3000}"
    var observed = false
    sessions.observePublicPassphraseSubmit = { first, confirmation in
      XCTAssertTrue(first.elementsEqual(publicValue.utf8)); XCTAssertTrue(confirmation.elementsEqual(publicValue.utf8)); observed = true
    }
    let shown = expectation(description: "public matching warning shown"), done = expectation(description: "matching warning opens")
    var window: UIWindow!, previous: UIWindow?, controller: IOSPassphraseViewController!
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }; window = UIWindow(windowScene: scene)
      let presenter = UIViewController(); window.rootViewController = presenter; window.makeKeyAndVisible()
      controller = IOSPassphraseViewController(id: "public-matching-space", coordinator: coordinator,
        storageOwner: try coordinator.storageGate.reserveOwner()) { result in XCTAssertNil(result.failure); done.fulfill() }
      controller.setTestCapture { .safe }; controller.testFocus = { _ in }
      presenter.present(controller, animated: false) { shown.fulfill() }
    }
    wait(for: [shown], timeout: 8)
    onMain {
      controller.testFirstField.text = publicValue; controller.testConfirmationField.text = publicValue
      controller.testFirstField.sendActions(for: .editingChanged)
      XCTAssertTrue(controller.testSpaceWarningVisible); XCTAssertTrue(controller.testSubmitButton.isEnabled)
      controller.testSubmit()
    }
    wait(for: [done], timeout: 8)
    onMain {
      XCTAssertTrue(observed); XCTAssertEqual(sessions.passphraseSubmits, 1); XCTAssertEqual(sessions.passphraseCommits, 1)
      XCTAssertEqual(keychain.readPolicies.count - baselineReads, 1)
      XCTAssertTrue(controller.testFirstField.text?.isEmpty != false); XCTAssertTrue(controller.testConfirmationField.text?.isEmpty != false)
      XCTAssertFalse(controller.testSpaceWarningVisible)
      window.isHidden = true; window.rootViewController = nil; previous?.makeKey()
    }
    let closed = expectation(description: "matching warning selected context closed")
    onMain { coordinator.closePassphraseContext { result in
      XCTAssertNil(result.failure); closed.fulfill()
    } }
    wait(for: [closed], timeout: 8)
  }

  func testPassphraseInputErrorsRestoreFieldsAndFocusWithoutProtectedRead() throws {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain,
      testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator)
    let baselineReads = keychain.readPolicies.count
    let shown = expectation(description: "public input errors shown")
    let done = expectation(description: "public input errors closed")
    var controller: IOSPassphraseViewController!, window: UIWindow!, previous: UIWindow?, focus: UIView?
    var keyboardShows = 0
    let keyboardObserver = NotificationCenter.default.addObserver(forName: UIResponder.keyboardDidShowNotification,
      object: nil, queue: .main) { _ in keyboardShows += 1 }
    defer { NotificationCenter.default.removeObserver(keyboardObserver) }
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      let presenter = UIViewController()
      window = UIWindow(windowScene: scene); window.overrideUserInterfaceStyle = .light
      window.rootViewController = presenter; window.makeKeyAndVisible()
      controller = IOSPassphraseViewController(id: "public-input-errors", coordinator: coordinator,
        storageOwner: try! coordinator.storageGate.reserveOwner()) { _ in done.fulfill() }
      controller.setTestCapture { .safe }; controller.testFocus = { focus = $0 }
      presenter.present(controller, animated: false) { shown.fulfill() }
    }
    wait(for: [shown], timeout: 8)
    onMain {
      focus = nil
      XCTAssertTrue(controller.testConfirmationField.becomeFirstResponder())
      controller.testSubmit()
      XCTAssertEqual(controller.testError, "Enter a passphrase.")
      XCTAssertEqual(sessions.passphraseSubmits, 0)
      XCTAssertEqual(keychain.readPolicies.count, baselineReads)
    }
    let requiredFocus = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      var matches = false
      self.onMain { matches = focus === controller.testFirstField && controller.testFirstField.isFirstResponder }
      return matches
    }, object: nil)
    wait(for: [requiredFocus], timeout: 8)
    onMain {
      focus = nil
      XCTAssertTrue(controller.testConfirmationField.becomeFirstResponder())
      controller.testFirstField.text = String(repeating: "a", count: 1025)
      controller.testConfirmationField.text = String(repeating: "a", count: 1025)
      controller.testSubmit()
      XCTAssertEqual(controller.testError, "This passphrase is too long. Enter a shorter passphrase.")
      XCTAssertEqual(sessions.passphraseSubmits, 0)
    }
    let inputFocus = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      var matches = false
      self.onMain { matches = focus === controller.testFirstField && controller.testFirstField.isFirstResponder }
      return matches
    }, object: nil)
    wait(for: [inputFocus], timeout: 8)
    onMain {
      focus = nil
      XCTAssertTrue(controller.testConfirmationField.becomeFirstResponder())
      controller.testFirstField.text = "public first"
      controller.testConfirmationField.text = "public second"
      controller.testSubmit()
    }
    let mismatch = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      var matches = false
      self.onMain {
        matches = controller.testError == "The passphrases do not match. Enter them again." &&
          focus === controller.testFirstField && controller.testFirstField.isFirstResponder
      }
      return matches
    }, object: nil)
    wait(for: [mismatch], timeout: 8)
    onMain {
      controller.view.layoutIfNeeded()
      let submitRect = controller.testSubmitButton.convert(controller.testSubmitButton.bounds, to: controller.view)
      let cancelRect = controller.testCancelButton.convert(controller.testCancelButton.bounds, to: controller.view)
      XCTAssertGreaterThanOrEqual(submitRect.minY, controller.testScrollView.frame.maxY + 15)
      XCTAssertLessThanOrEqual(cancelRect.maxY, controller.view.keyboardLayoutGuide.layoutFrame.minY - 15)
      XCTAssertTrue(controller.testFirstField.isFirstResponder)
      XCTAssertFalse(controller.testConfirmationField.isFirstResponder)
      XCTAssertTrue(controller.testFirstField.text?.isEmpty == true)
      XCTAssertTrue(controller.testConfirmationField.text?.isEmpty == true)
      let facts: [String: Any] = ["firstResponder": controller.testFirstField.isFirstResponder,
        "keyboardGuideHeight": controller.view.keyboardLayoutGuide.layoutFrame.height,
        "keyboardDidShowCount": keyboardShows,
        "softwareKeyboardObserved": controller.view.keyboardLayoutGuide.layoutFrame.height > controller.view.safeAreaInsets.bottom + 100 && keyboardShows > 0,
        "protectedReads": keychain.readPolicies.count - baselineReads,
        "inputValuesCaptured": false]
      let attachment = XCTAttachment(data: try! JSONSerialization.data(withJSONObject: facts, options: [.sortedKeys]), uniformTypeIdentifier: "public.json")
      attachment.name = "passphrase-input-error-keyboard-facts.json"; attachment.lifetime = .keepAlways; self.add(attachment)
    }
    #if VAULT_NATIVE_POLISH_CAPTURE
    if !(ProcessInfo.processInfo.environment["VAULT_POLISH_CAPTURE_RUN"] ?? "").isEmpty {
      try NativePolishCapture.keyboardCheckpoint("passphrase-input-error-mismatch-light", test: self)
    }
    #endif
    onMain {
      XCTAssertEqual(keychain.readPolicies.count, baselineReads)
      XCTAssertEqual(sessions.passphraseSubmits, 1)
      XCTAssertFalse(controller.testFirstField.isHidden)
      XCTAssertFalse(controller.testConfirmationField.isHidden)
      XCTAssertTrue(focus === controller.testFirstField)
      XCTAssertEqual(controller.testSubmitButton.configuration?.title, "Open wallet")
      controller.close()
    }
    wait(for: [done], timeout: 8)
    onMain { window.isHidden = true; previous?.makeKeyAndVisible() }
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
    XCTAssertEqual(sessions.begins, 0); XCTAssertEqual(sessions.resets, 0)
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testMultiWallet: store)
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
      bridge.configure(messenger: messenger, presenter: { presenter })
      bridge.didBecomeActive()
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
        visible = presenter.presentedViewController is IOSWalletPINViewController
      }
      return visible
    }, evaluatedWith: presenter)
    wait(for: [shown], timeout: 2)
    let readsBeforeUnlock = keychain.readPolicies.count
    onMain {
      let controller = presenter.presentedViewController as! IOSWalletPINViewController
      for digit in 1...6 {
        NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UIButton }
          .first { $0.title(for: .normal) == String(digit) }?
          .sendActions(for: .touchUpInside)
      }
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

    let phraseAuthorized = expectation(description: "selected phrase reauthorization completed")
    var revealedWords: IOSPhraseWords?
    onMain {
      coordinator.revealPhrase(id: "phrase", conceal: { _ in }) { result in
        XCTAssertNil(result.failure)
        revealedWords = try? result.get()
        phraseAuthorized.fulfill()
      }
    }
    let phrasePINShown = expectation(for: NSPredicate { _, _ in
      var visible = false
      self.onMain {
        visible = presenter.presentedViewController is IOSWalletPINViewController
      }
      return visible
    }, evaluatedWith: presenter)
    wait(for: [phrasePINShown], timeout: 2)
    onMain {
      let controller = presenter.presentedViewController as! IOSWalletPINViewController
      for digit in 1...6 {
        NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UIButton }
          .first { $0.title(for: .normal) == String(digit) }?
          .sendActions(for: .touchUpInside)
      }
    }
    wait(for: [phraseAuthorized], timeout: 8)
    let words = try XCTUnwrap(revealedWords)
    XCTAssertEqual(words.wordIndex(at: 23), 102)
    closePhrase(coordinator)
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
      service: "com.chainapsis.seal.tests.vault.\(suffix)",
      account: "public-synthetic-\(suffix)",
      marker: Data("seal-tests/attribute-measurement/\(suffix)".utf8))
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
    onMain { coordinator.revealPhrase(id: "phrase", conceal: { _ in }) { result in
      XCTAssertNil(result.failure)
      words = try? result.get()
      deliveries += 1
      if inactive { premature.fulfill() }
      delivered.fulfill()
    } }
    wait(for: [reading], timeout: 8)
    onMain {
      inactive = true
      coordinator.willResignActive(allowIdleReset: false)
      coordinator.willResignActive(allowIdleReset: false)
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
      coordinator.revealPhrase(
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
      coordinator.willResignActive(allowIdleReset: false)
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
    onMain { coordinator.revealPhrase(id: "phrase", conceal: { _ in }) {
      XCTAssertEqual($0.failure, .phraseInterrupted); cancelled.fulfill()
    } }
    wait(for: [reading], timeout: 8)
    onMain {
      coordinator.didEnterBackground(allowIdleReset: false)
      coordinator.closePhrase(id: "phrase") { XCTAssertNil($0.failure); acknowledged = true; drained.fulfill() }
      coordinator.didBecomeActive()
      coordinator.revealPhrase(id: "replacement", conceal: { _ in }) { XCTAssertEqual($0.failure, .busy) }
      XCTAssertFalse(acknowledged); XCTAssertTrue(coordinator.isBusy)
    }
    resume.signal(); wait(for: [cancelled, drained], timeout: 8)
    XCTAssertEqual(sessions.phraseWrites, 0); XCTAssertEqual(sessions.resets, 0); XCTAssertFalse(coordinator.isBusy)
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
    onMain { coordinator.revealPhrase(id: "phrase", conceal: { _ in }) {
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

  func testPhraseTerminalReturnReleasesRootAndDistinguishesUserCancel() throws {
    for deliberate in [true, false] {
      let sessions = FaultVaultSessions()
      let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
      let done = expectation(description: "terminal phrase return owns no storage lease")
      var controller: IOSPhraseViewController!, window: UIWindow!, previous: UIWindow?
      onMain {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          .first { $0.activationState == .foregroundActive }!
        previous = scene.windows.first { $0.isKeyWindow }
        let presenter = UIViewController()
        window = UIWindow(windowScene: scene)
        window.rootViewController = presenter
        window.makeKeyAndVisible()
        controller = IOSPhraseViewController(id: "phrase", coordinator: coordinator,
          storageOwner: try! coordinator.storageGate.reserveOwner()) { result in
          XCTAssertEqual(result.failure, .cancelled)
          XCTAssertEqual(controller.cancelledByUser, deliberate)
          do {
            let subsequent = try coordinator.storageGate.reserveOwner()
            subsequent.close()
          } catch { XCTFail("Terminal callback still holds the phrase storage owner: \(error)") }
          done.fulfill()
        }
        controller.setTestCapture { .safe }
        controller.testScreenFocus = { _ in
          if deliberate {
            controller.selectedPINCancelledByUser()
            controller.close()
          }
          else { presenter.dismiss(animated: false) }
        }
        presenter.present(controller, animated: false)
      }
      wait(for: [done], timeout: 10)
      onMain { window.isHidden = true; previous?.makeKey() }
    }
  }

  func testPhrasePublicationRechecksCaptureAfterRenderingBeforeUnshielding() throws {
    for captureCheck in [4, 5] {
      let sessions = FaultVaultSessions()
      let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
      let setupReads = keychain.readPolicies.count
      let done = expectation(description: "capture changed during render fails closed")
      var controller: IOSPhraseViewController!, window: UIWindow!, previous: UIWindow?, checks = 0
      onMain {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }!
        previous = scene.windows.first { $0.isKeyWindow }
        let presenter = UIViewController(); window = UIWindow(windowScene: scene); window.rootViewController = presenter; window.makeKeyAndVisible()
        controller = IOSPhraseViewController(id: "phrase", coordinator: coordinator,
          storageOwner: try! coordinator.storageGate.reserveOwner()) { result in
          XCTAssertEqual(result.failure, .screenCaptureActive)
          XCTAssertTrue(controller.testShieldVisible)
          XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view).allSatisfy { !$0.isAccessibilityElement || $0.accessibilityValue == nil })
          XCTAssertNil(presenter.presentedViewController); XCTAssertFalse(coordinator.isBusy); done.fulfill()
        }
        controller.setTestCapture { checks += 1; return checks < captureCheck ? .safe : .captured }
        presenter.present(controller, animated: false)
      }
      wait(for: [done], timeout: 8)
      XCTAssertGreaterThanOrEqual(checks, captureCheck); XCTAssertEqual(sessions.cancellations, 1); XCTAssertEqual(sessions.resets, 0)
      XCTAssertEqual(keychain.readPolicies.count, setupReads + 2)
      onMain { window.isHidden = true; previous?.makeKey() }
    }
  }

  func testPhraseCaptureUnknownDuringRootReadStaysShieldedUntilSafe() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let setupReads = keychain.readPolicies.count
    let reading = expectation(description: "protected copy blocked")
    let rendered = expectation(description: "phrase derivation finished")
    let resume = DispatchSemaphore(value: 0)
    let focused = expectation(description: "words focused after capture becomes safe")
    let done = expectation(description: "exact phrase owner closed")
    var rootReads = 0
    keychain.onCopy = {
      rootReads += 1
      if rootReads == 2 {
        reading.fulfill()
        _ = resume.wait(timeout: .now() + 8)
      }
    }
    sessions.afterPhraseWrite = { rendered.fulfill() }
    var controller: IOSPhraseViewController!, window: UIWindow!, previous: UIWindow?
    var capture = IOSPhraseViewController.CaptureState.safe
    var focusCount = 0
    var announcements: [String] = []
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      let presenter = UIViewController()
      window = UIWindow(windowScene: scene); window.rootViewController = presenter; window.makeKeyAndVisible()
      controller = IOSPhraseViewController(id: "phrase-capture-wait", coordinator: coordinator,
        storageOwner: try! coordinator.storageGate.reserveOwner()) { result in
        XCTAssertEqual(result.failure, .cancelled); done.fulfill()
      }
      controller.setTestCapture { capture }
      controller.testVoiceOverNotice.testIsVoiceOverRunning = { true }
      controller.testVoiceOverNotice.testAnnouncement = { [weak controller] message in
        XCTAssertTrue(controller?.testShieldVisible == true)
        announcements.append(message)
      }
      controller.testScreenFocus = { target in
        focusCount += 1
        XCTAssertEqual((target as? UILabel)?.text, "Your recovery words")
        focused.fulfill()
      }
      presenter.present(controller, animated: false)
    }
    wait(for: [reading], timeout: 8)
    onMain {
      XCTAssertTrue(coordinator.phrasePresentationIsCurrent(id: "phrase-capture-wait"))
      capture = .unknown
      controller.testCaptureChanged()
      XCTAssertTrue(controller.testShieldVisible)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view)
        .allSatisfy { $0.accessibilityLabel?.hasPrefix("Recovery word ") != true })
    }
    resume.signal()
    wait(for: [rendered], timeout: 8)
    onMain {
      XCTAssertTrue(controller.testShieldVisible)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view)
        .allSatisfy { $0.accessibilityLabel?.hasPrefix("Recovery word ") != true })
      capture = .safe
      controller.testCaptureChanged()
    }
    wait(for: [focused], timeout: 8)
    onMain {
      XCTAssertEqual(focusCount, 1)
      controller.testCaptureChanged()
      controller.testCaptureChanged()
      XCTAssertEqual(announcements, [IOSNativeCopy.phraseVoiceOverWarning])
      XCTAssertFalse(controller.testShieldVisible)
      XCTAssertEqual(NativeRecoveryTestUI.descendants(controller.view)
        .filter { $0.accessibilityLabel?.hasPrefix("Recovery word ") == true }.count, 24)
      controller.close()
    }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(sessions.cancellations, 1); XCTAssertEqual(sessions.resets, 0)
    XCTAssertEqual(keychain.readPolicies.count, setupReads + 2)
    onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
  }

  func testPhraseOwnerInvalidationAfterRootReadRetiresBeforeDisplay() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let setupReads = keychain.readPolicies.count
    let reading = expectation(description: "protected copy blocked")
    let rendered = expectation(description: "phrase derivation finished")
    let resume = DispatchSemaphore(value: 0)
    let neverFocused = expectation(description: "invalidated words never focused")
    neverFocused.isInverted = true
    let done = expectation(description: "invalidated phrase owner retired")
    var rootReads = 0
    keychain.onCopy = {
      rootReads += 1
      if rootReads == 2 {
        reading.fulfill()
        _ = resume.wait(timeout: .now() + 8)
      }
    }
    sessions.afterPhraseWrite = { rendered.fulfill() }
    var controller: IOSPhraseViewController!, window: UIWindow!, previous: UIWindow?
    var capture = IOSPhraseViewController.CaptureState.safe
    let root = try coordinator.storageGate.reserveOwner()
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      let presenter = UIViewController()
      window = UIWindow(windowScene: scene); window.rootViewController = presenter; window.makeKeyAndVisible()
      controller = IOSPhraseViewController(id: "phrase-owner-invalidated", coordinator: coordinator,
        storageOwner: root) { result in
        XCTAssertEqual(result.failure, .cancelled); done.fulfill()
      }
      controller.setTestCapture { capture }
      controller.testScreenFocus = { _ in neverFocused.fulfill() }
      presenter.present(controller, animated: false)
    }
    wait(for: [reading], timeout: 8)
    onMain {
      capture = .unknown
      controller.testCaptureChanged()
      XCTAssertTrue(controller.testShieldVisible)
    }
    resume.signal()
    wait(for: [rendered], timeout: 8)
    onMain {
      root.close()
      XCTAssertFalse(root.isCurrent)
      XCTAssertFalse(coordinator.phrasePresentationIsCurrent(id: "phrase-owner-invalidated"))
      capture = .safe
      controller.testCaptureChanged()
      XCTAssertTrue(controller.testShieldVisible)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view)
        .allSatisfy { $0.accessibilityLabel?.hasPrefix("Recovery word ") != true })
    }
    wait(for: [done], timeout: 8)
    wait(for: [neverFocused], timeout: 0.2)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertEqual(sessions.cancellations, 1); XCTAssertEqual(sessions.resets, 0)
    XCTAssertEqual(keychain.readPolicies.count, setupReads + 2)
    onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
  }

  func testPhraseCaptureDetectedDuringRootReadCancelsAfterExactDrain() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let setupReads = keychain.readPolicies.count
    let reading = expectation(description: "protected copy blocked")
    let resume = DispatchSemaphore(value: 0)
    let done = expectation(description: "captured phrase read drained")
    var rootReads = 0
    keychain.onCopy = {
      rootReads += 1
      if rootReads == 2 {
        reading.fulfill()
        _ = resume.wait(timeout: .now() + 8)
      }
    }
    var controller: IOSPhraseViewController!, window: UIWindow!, previous: UIWindow?
    var capture = IOSPhraseViewController.CaptureState.safe
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      let presenter = UIViewController()
      window = UIWindow(windowScene: scene); window.rootViewController = presenter; window.makeKeyAndVisible()
      controller = IOSPhraseViewController(id: "phrase-capture-cancel", coordinator: coordinator,
        storageOwner: try! coordinator.storageGate.reserveOwner()) { result in
        XCTAssertEqual(result.failure, .screenCaptureActive); done.fulfill()
      }
      controller.setTestCapture { capture }
      presenter.present(controller, animated: false)
    }
    wait(for: [reading], timeout: 8)
    onMain {
      capture = .captured
      controller.testCaptureChanged()
      XCTAssertTrue(controller.testShieldVisible)
      XCTAssertTrue(coordinator.isBusy)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view)
        .allSatisfy { $0.accessibilityLabel?.hasPrefix("Recovery word ") != true })
    }
    resume.signal()
    wait(for: [done], timeout: 8)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertEqual(sessions.cancellations, 1); XCTAssertEqual(sessions.resets, 0)
    XCTAssertEqual(keychain.readPolicies.count, setupReads + 2)
    onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
  }

  func testVisiblePhraseRetiresDuringTransientInactive() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let setupReads = keychain.readPolicies.count
    let visible = expectation(description: "phrase words visible")
    let done = expectation(description: "visible phrase cancelled by inactivity")
    var controller: IOSPhraseViewController!, window: UIWindow!, previous: UIWindow?
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      let presenter = UIViewController()
      window = UIWindow(windowScene: scene); window.rootViewController = presenter; window.makeKeyAndVisible()
      controller = IOSPhraseViewController(id: "phrase-stale-handoff", coordinator: coordinator,
        storageOwner: try! coordinator.storageGate.reserveOwner()) { result in
        XCTAssertEqual(result.failure, .phraseInterrupted); done.fulfill()
      }
      controller.setTestCapture { .safe }
      controller.testScreenFocus = { _ in visible.fulfill() }
      presenter.present(controller, animated: false)
    }
    wait(for: [visible], timeout: 8)
    onMain {
      XCTAssertFalse(controller.testShieldVisible)
      XCTAssertEqual(NativeRecoveryTestUI.descendants(controller.view)
        .filter { $0.accessibilityLabel?.hasPrefix("Recovery word ") == true }.count, 24)
      coordinator.willResignActive(allowIdleReset: false)
      controller.willResignActive()
      XCTAssertTrue(controller.testShieldVisible)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view)
        .allSatisfy {
          $0.accessibilityLabel?.hasPrefix("Recovery word ") != true
            && $0.accessibilityValue == nil
        })
    }
    wait(for: [done], timeout: 8)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertEqual(sessions.cancellations, 1); XCTAssertEqual(sessions.resets, 0)
    XCTAssertEqual(keychain.readPolicies.count, setupReads + 2)
    onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
  }

  func testVisiblePhraseScreenshotReportsExposureAfterConcealingAndReleasingWake() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let setupReads = keychain.readPolicies.count
    let visible = expectation(description: "phrase words visible")
    let done = expectation(description: "visible phrase exposure delivered after cleanup")
    done.assertForOverFulfill = true
    var controller: IOSPhraseViewController!, window: UIWindow!, previous: UIWindow?
    var disabled = false
    var completions = 0
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      let presenter = UIViewController()
      window = UIWindow(windowScene: scene); window.rootViewController = presenter; window.makeKeyAndVisible()
      let idle = IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 })
      controller = IOSPhraseViewController(id: "phrase-screenshot", coordinator: coordinator,
        storageOwner: try! coordinator.storageGate.reserveOwner(), idle: idle) { result in
        completions += 1
        XCTAssertEqual(result.failure, .recoveryScreenshotExposure)
        XCTAssertTrue(controller.testShieldVisible)
        XCTAssertFalse(disabled)
        XCTAssertFalse(coordinator.phrasePresentationIsCurrent(id: "phrase-screenshot"))
        XCTAssertFalse(coordinator.isBusy)
        done.fulfill()
      }
      controller.setTestCapture { .safe }
      controller.testScreenFocus = { _ in visible.fulfill() }
      presenter.present(controller, animated: false)
    }
    wait(for: [visible], timeout: 8)
    onMain {
      XCTAssertFalse(controller.testShieldVisible)
      XCTAssertTrue(disabled)
      XCTAssertEqual(NativeRecoveryTestUI.descendants(controller.view)
        .filter { $0.accessibilityLabel?.hasPrefix("Recovery word ") == true }.count, 24)
      NotificationCenter.default.post(name: UIApplication.userDidTakeScreenshotNotification, object: nil)
      XCTAssertTrue(controller.testShieldVisible)
      XCTAssertFalse(disabled)
      XCTAssertFalse(coordinator.phrasePresentationIsCurrent(id: "phrase-screenshot"))
      XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view)
        .allSatisfy { $0.accessibilityLabel?.hasPrefix("Recovery word ") != true && $0.accessibilityValue == nil })
      NotificationCenter.default.post(name: UIApplication.userDidTakeScreenshotNotification, object: nil)
      XCTAssertTrue(controller.testShieldVisible)
      XCTAssertFalse(disabled)
    }
    wait(for: [done], timeout: 8)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertEqual(sessions.cancellations, 1); XCTAssertEqual(sessions.resets, 0)
    XCTAssertEqual(keychain.readPolicies.count, setupReads + 2)
    onMain {
      XCTAssertEqual(completions, 1)
      window.isHidden = true; window.rootViewController = nil; previous?.makeKey()
    }
  }

  func testRoundContinuationRefusalHasAnExactLocalStatusAndChannelCode() {
    XCTAssertEqual(IOSVaultFailure.requestRefusal(26), .roundContinuationUnavailable)
    XCTAssertEqual(IOSVaultFailure.ownerFailure(26), .roundContinuationUnavailable)
    XCTAssertEqual(IOSVaultFailure.roundContinuationUnavailable.channelCode,
                   "vault_round_continuation_unavailable")
    for status: UInt32 in [24, 25, 27] {
      XCTAssertNil(IOSVaultFailure.requestRefusal(status))
    }
  }

  func testScreenshotNotificationPreservesPhraseExposureWithBothActualObservers() throws {
    for sceneObserverFirst in [true, false] {
      let sessions = FaultVaultSessions(), admission = IOSRustAdmission()
      let (coordinator, keychain, store, directory) = try actualMultiWalletCoordinatorWithStore(
        sessions: sessions, admission: admission)
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
      let bridge = NativeBridge(testVault: coordinator, admission: admission, testPresentationSafe: { true })
      let messenger = NativeBridgeTestMessenger()
      var sceneDelegate: SceneDelegate!
      let id = String(repeating: sceneObserverFirst ? "a" : "b", count: 64)
      let done = expectation(description: "screenshot exposure delivered after phrase dismissal")
      let reading = expectation(description: "phrase read waits behind its shield")
      let resume = DispatchSemaphore(value: 0)
      defer { resume.signal() }
      let setupReads = keychain.readPolicies.count
      let readLock = NSLock()
      var readCount = 0
      keychain.onCopy = {
        readLock.lock()
        readCount += 1
        let isPayloadRead = readCount == 2
        readLock.unlock()
        if isPayloadRead {
          reading.fulfill()
          _ = resume.wait(timeout: .now() + 8)
        }
      }
      var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
      var completions = 0
      onMain {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          .first { $0.activationState == .foregroundActive }!
        previous = scene.windows.first { $0.isKeyWindow }
        sceneDelegate = SceneDelegate()
        presenter = UIViewController()
        window = UIWindow(windowScene: scene)
        window.rootViewController = presenter
        window.makeKeyAndVisible()
        sceneDelegate.window = window
        sceneDelegate.testNativeBridge = bridge
        if sceneObserverFirst { XCTAssertTrue(sceneDelegate.testInstallCaptureObserver()) }
        bridge.configure(messenger: messenger, presenter: { presenter })
        installFixedSelectedReauthorization(on: coordinator, store: store)
        bridge.didBecomeActive()
        messenger.call("launchPhraseView", arguments: ["version": 1, "id": id]) { response in
          completions += 1
          let failure = response as? FlutterError
          XCTAssertEqual(failure?.code, "vault_recovery_screenshot_exposure")
          XCTAssertEqual((failure?.details as? [String: Any])?["reason"] as? String,
                         "recovery-screenshot-exposure")
          XCTAssertNil(presenter.presentedViewController)
          XCTAssertFalse(bridge.hasPhrasePresentation)
          XCTAssertFalse(bridge.hasPrivatePresentation)
          XCTAssertFalse(coordinator.isBusy)
          done.fulfill()
        }
      }
      wait(for: [reading], timeout: 8)
      try onMain {
        let phrase = try XCTUnwrap(presenter.presentedViewController as? IOSPhraseViewController)
        XCTAssertTrue(phrase.testShieldVisible)
        if !sceneObserverFirst { XCTAssertTrue(sceneDelegate.testInstallCaptureObserver()) }
        NotificationCenter.default.post(name: UIApplication.userDidTakeScreenshotNotification, object: nil)
        XCTAssertTrue(phrase.testShieldVisible)
        XCTAssertTrue(bridge.hasPhrasePresentation)
        XCTAssertTrue(coordinator.isBusy)
        XCTAssertTrue(coordinator.phrasePresentationIsCurrent(id: id))
        XCTAssertEqual(completions, 0)
        XCTAssertEqual(sessions.cancellations, 0)
        XCTAssertNil(window.viewWithTag(0x5345414C), "A non-exposure screenshot must not strand a scene cover")
        XCTAssertTrue(NativeRecoveryTestUI.descendants(phrase.view).allSatisfy {
          $0.accessibilityLabel?.hasPrefix("Recovery word ") != true && $0.accessibilityValue == nil
        })
      }
      resume.signal()
      let visible = expectation(for: NSPredicate { _, _ in
        var ready = false
        self.onMain {
          ready = NativeRecoveryTestUI.descendants(window).filter {
            $0.accessibilityLabel?.hasPrefix("Recovery word ") == true
          }.count == 24
        }
        return ready
      }, evaluatedWith: presenter)
      wait(for: [visible], timeout: 8)
      try onMain {
        let phrase = try XCTUnwrap(presenter.presentedViewController as? IOSPhraseViewController)
        XCTAssertTrue(bridge.hasPhrasePresentation)
        XCTAssertFalse(phrase.testShieldVisible)
        // Both production observers are registered; do not call either handler directly.
        NotificationCenter.default.post(name: UIApplication.userDidTakeScreenshotNotification, object: nil)
        XCTAssertTrue(phrase.testShieldVisible)
        XCTAssertFalse(coordinator.phrasePresentationIsCurrent(id: id))
        XCTAssertTrue(NativeRecoveryTestUI.descendants(phrase.view).allSatisfy {
          $0.accessibilityLabel?.hasPrefix("Recovery word ") != true && $0.accessibilityValue == nil
        })
        NotificationCenter.default.post(name: UIApplication.userDidTakeScreenshotNotification, object: nil)
      }
      wait(for: [done], timeout: 8)
      onMain {
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(sessions.cancellations, 1)
        XCTAssertEqual(sessions.resets, 0)
        XCTAssertEqual(keychain.readPolicies.count, setupReads + 2)
        window.isHidden = true
        window.rootViewController = nil
        sceneDelegate.window = nil
        previous?.makeKey()
      }
    }
  }

  func testPhraseGridMovesFocusAfterOldDeadlineAndSuppressesLateFocusAfterClose() throws {
    let sessions = FaultVaultSessions(), clock = VaultTestClock()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions, now: clock.now)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let shown = expectation(description: "phrase presented")
    let firstFocused = expectation(description: "first phrase page focused")
    let lateFocus = expectation(description: "closed phrase must not move screen focus")
    lateFocus.isInverted = true
    let done = expectation(description: "phrase closed")
    var controller: IOSPhraseViewController!, window: UIWindow!, previous: UIWindow?
    var suppressFocus = false
    var captureChecks = 0
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      let presenter = UIViewController()
      window = UIWindow(windowScene: scene); window.rootViewController = presenter; window.makeKeyAndVisible()
      controller = IOSPhraseViewController(id: "phrase-focus", coordinator: coordinator,
        storageOwner: try! coordinator.storageGate.reserveOwner()) { result in
          XCTAssertEqual(result.failure, .phraseInterrupted)
          done.fulfill()
        }
      controller.setTestCapture {
        captureChecks += 1
        if captureChecks == 5 { clock.set(220) }
        return .safe
      }
      controller.testScreenFocus = { target in
        if suppressFocus { lateFocus.fulfill(); return }
        XCTAssertEqual(clock.now(), 220)
        let label = target as? UILabel
        XCTAssertEqual(label?.text, "Your recovery words")
        XCTAssertTrue(label?.accessibilityTraits.contains(.header) == true)
        XCTAssertNil(target.accessibilityValue, "Focus must not publish a recovery word")
        firstFocused.fulfill()
      }
      presenter.present(controller, animated: false, completion: { shown.fulfill() })
    }
    wait(for: [shown, firstFocused], timeout: 8)
    XCTAssertGreaterThanOrEqual(captureChecks, 6)
    onMain {
      XCTAssertEqual(NativeRecoveryTestUI.descendants(controller.view)
        .filter { $0.accessibilityLabel?.hasPrefix("Recovery word ") == true }.count, 24)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UIButton }
        .contains { $0.configuration?.title == "Done viewing" })
      suppressFocus = true
      NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
    }
    wait(for: [lateFocus], timeout: 0.2)
    wait(for: [done], timeout: 8)
    onMain { window.isHidden = true; previous?.makeKey() }
    XCTAssertEqual(sessions.cancellations, 1)
  }

  func testNativePhraseChannelUsesExactIdsBlocksResetAndRepliesAfterDismissal() throws {
    let sessions = FaultVaultSessions(), admission = IOSRustAdmission()
    let (coordinator, keychain, store, directory) = try actualMultiWalletCoordinatorWithStore(
      sessions: sessions, admission: admission)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let messenger = NativeBridgeTestMessenger()
    let bridge = NativeBridge(testVault: coordinator, admission: admission, testPresentationSafe: { true })
    let id = String(repeating: "a", count: 64), other = String(repeating: "b", count: 64)
    let closed = expectation(description: "launch terminal after native dismissal")
    let read = expectation(description: "phrase protected read starts after native presentation")
    let setupReads = keychain.readPolicies.count
    let readLock = NSLock()
    var readCount = 0
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    keychain.onCopy = {
      readLock.lock()
      readCount += 1
      let isPayloadRead = readCount == 2
      readLock.unlock()
      if isPayloadRead { read.fulfill() }
    }
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      presenter = UIViewController(); window = UIWindow(windowScene: scene); window.rootViewController = presenter; window.makeKeyAndVisible()
      bridge.configure(messenger: messenger, presenter: { presenter })
      installFixedSelectedReauthorization(on: coordinator, store: store)
      bridge.didBecomeActive()
      messenger.call("launchPhraseView", arguments: ["version": true, "id": id]) { XCTAssertEqual(($0 as? FlutterError)?.code, "invalid_argument") }
      messenger.call("launchPhraseView", arguments: ["version": 1, "id": id]) { response in
        let error = response as? FlutterError
        XCTAssertEqual(error?.code, "vault_cancelled")
        let details = error?.details as? [String: Any]
        XCTAssertEqual(Set(details?.keys.map { $0 } ?? []), ["version", "phase", "reason"])
        XCTAssertEqual(details?["version"] as? Int, 1)
        XCTAssertEqual(details?["phase"] as? String, "phrase-presentation")
        XCTAssertEqual(details?["reason"] as? String, "cancelled")
        XCTAssertNil(presenter.presentedViewController); XCTAssertFalse(bridge.hasPrivatePresentation); XCTAssertFalse(coordinator.isBusy)
        closed.fulfill()
      }
    }
    wait(for: [read], timeout: 8)
    let visible = expectation(for: NSPredicate { _, _ in
      var ready = false
      self.onMain { ready = NativeRecoveryTestUI.descendants(window).filter { $0.accessibilityLabel == "Recovery word 1" }.count == 1 }
      return ready
    }, evaluatedWith: presenter)
    wait(for: [visible], timeout: 8)
    let first = expectation(description: "first exact close"), second = expectation(description: "joined exact close")
    onMain {
      messenger.call("cancelPhraseView", arguments: ["version": 1, "id": other]) {
        XCTAssertEqual(($0 as? [String: Any])?["status"] as? String, "absent")
        XCTAssertTrue(bridge.hasPrivatePresentation); XCTAssertTrue(coordinator.isBusy)
      }
      messenger.call("nativeCall", arguments: FlutterStandardTypedData(bytes: Data(#"{"op":"reset"}"#.utf8))) {
        XCTAssertEqual(($0 as? FlutterError)?.code, "session_pending")
      }
      for done in [first, second] {
        messenger.call("cancelPhraseView", arguments: ["version": 1, "id": id]) { reply in
          XCTAssertEqual((reply as? [String: Any])?["status"] as? String, "closed")
          XCTAssertNil(presenter.presentedViewController); done.fulfill()
        }
      }
      let controller = presenter.presentedViewController as! IOSPhraseViewController
      XCTAssertTrue(controller.testShieldVisible)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view).allSatisfy { $0.accessibilityLabel != "Recovery word 1" })
    }
    wait(for: [closed, first, second], timeout: 8)
    XCTAssertEqual(sessions.resets, 0); XCTAssertEqual(sessions.cancellations, 1)
    XCTAssertEqual(keychain.readPolicies.count, setupReads + 2)
    onMain { window.isHidden = true; previous?.makeKey() }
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
          "transparentState", "unsupportedMask", "searchLimit", "address"])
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
      XCTAssertEqual(sessions.begins, 0); XCTAssertEqual(sessions.resets, 0)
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
    let registry = IOSCameraAdmissionRegistry()
    let current = addressOwner(coordinator, registry: registry, clock: clock)
    _ = acceptAddress(current, registry: registry, address: receiveCases()[1]["address"] as! String)
    XCTAssertEqual(vault_viewing_invalidate(), 0)
    let denied = expectation(description: "address process view unavailable")
    onMain { current.verify(id: "address") { XCTAssertEqual($0.failure, .native); denied.fulfill() } }
    wait(for: [denied], timeout: 8)
    XCTAssertTrue(keychain.readPolicies.isEmpty)
    acknowledgeAddress(current)
    XCTAssertEqual(sessions.begins, 0); XCTAssertEqual(sessions.resets, 0)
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
      coordinator.willResignActive(allowIdleReset: false)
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
    let registry = IOSCameraAdmissionRegistry()
    let current = addressOwner(coordinator, registry: registry, clock: clock)
    _ = acceptAddress(current, registry: registry, address: receiveCases()[1]["address"] as! String)
    sessions.cancelStatus = 9
    let failed = expectation(description: "unknown address cleanup blocks publication")
    onMain { current.verify(id: "address") { XCTAssertEqual($0.failure, .storage); failed.fulfill() } }
    wait(for: [failed], timeout: 8); acknowledgeAddress(current, expected: .storage)
    XCTAssertTrue(current.hasCleanupFault); XCTAssertTrue(coordinator.hasCleanupFault)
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

  func testNativeAddressChannelOwnsPurposeStopsBeforeReadAndRejectsRawCandidateArguments() {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions(), admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), admission: admission, sessions: sessions)
    let bridge = NativeBridge(testVault: coordinator, admission: admission, testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)
    let id = String(repeating: "cd", count: 32), arguments: [String: Any] = ["version": 1, "id": String(repeating: "cd", count: 32)]
    let start = bridgeCall(messenger, "startVaultAddressScan", arguments) as! [String: Any]
    let handle = start["handle"] as! String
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission)
    let lease = try XCTUnwrap(Mirror(reflecting: bridge).children
      .first { $0.label == "scanPreviewPresentation" }?.value as? IOSScanPreviewPresentation)
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive })
    let prior = scene.windows.first { $0.isKeyWindow }
    let window = UIWindow(windowScene: scene); window.rootViewController = UIViewController()
    window.makeKeyAndVisible()
    defer { window.isHidden = true; prior?.makeKey() }
    let camera = IOSCameraAdmission(token: 1, viewId: 9, handle: String(repeating: "b", count: 64),
      generation: 1, purpose: .unified)
    XCTAssertTrue(lease.registerCameraWork(id: String(repeating: "a", count: 64), admission: camera))
    bridge.didBecomeActive()
    IOSScanPreviewHost.installPrivacyCover(in: window)
    bridge.willResignActive()
    XCTAssertNotNil(window.viewWithTag(IOSScanPreviewHost.privacyCoverTag))
    bridge.didBecomeActive()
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)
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
    XCTAssertEqual(sessions.begins, 0)
  }

  func testSelectedCameraFailureAfterFirstPresentationAllowsFreshNeutralFreeze() throws {
    try reproduceSelectedCameraFailure(firstFramePresented: true)
  }

  func testActualUnifiedCameraTerminationWaitsForMetadataQueueBeforeSelectionAck() throws {
    // Public SingleRequest setup, not an optical/sensor or Round producer test.
    // Cleanup uses the actual platform view, capture record, storage child and
    // session/metadata queues. Never send the camera channel's start command.
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
    let keys = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(
      testKeychain: keys, testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate)
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)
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
    let document = try XCTUnwrap(try JSONSerialization.jsonObject(
      with: fixture("request-frames", "json")) as? [String: Any])
    let frames = try XCTUnwrap(document["frames"] as? [String])
    XCTAssertGreaterThan(frames.count, 1)
    let first = try XCTUnwrap(frames.first)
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true },
      testSigningRoundCancelIntake: { _ in nativeCancels += 1; return 0 })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)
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
    native.lifetime_kind = IOSQrLifetime.untimedTag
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission)
    let messenger = NativeBridgeTestMessenger()
    let id = String(repeating: "e", count: 64)
    var observations: [(IOSUnifiedScanCommand.Selection, String, Bool)] = []
    bridge.testUnifiedSelectedCleanupObserver = { observations.append(($0, $1, $2)) }
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }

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
  }

  func testViewingAccountRevealExportsSingleAccountMapWithoutProtectedRead() throws {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions
    )
    onMain { coordinator.didBecomeActive() }
    create(coordinator)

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

    XCTAssertEqual(pairingBytes.first, 0xa5)
    var removedVersion = Data([0xa6, 1, 1])
    removedVersion.append(pairingBytes.dropFirst())
    XCTAssertThrowsError(try TestAccountExport(removedVersion))
    var removedSoftware = Data([0xa6])
    removedSoftware.append(pairingBytes.dropFirst())
    removedSoftware.append(contentsOf: [20, 0x83, 1, 0, 0])
    XCTAssertThrowsError(try TestAccountExport(removedSoftware))
    var namedAccount = Data([0xa6])
    namedAccount.append(pairingBytes.dropFirst())
    namedAccount.append(contentsOf: [21, 0x61, 0x61])
    XCTAssertNoThrow(try TestAccountExport(namedAccount))

    let display = try XCTUnwrap(
      JSONSerialization.jsonObject(with: displayBytes) as? [String: Any]
    )
    XCTAssertEqual(Set(display.keys), [
      "ok", "kind", "protocolVersion", "network", "accountIndex", "frames",
      "walletStartHeight",
    ])
    XCTAssertEqual(display["ok"] as? Bool, true)
    XCTAssertEqual(display["kind"] as? String, "account")
    XCTAssertEqual(display["protocolVersion"] as? Int, 2)
    XCTAssertEqual(display["network"] as? String, IOSVaultNetwork.selected.label)
    XCTAssertEqual(display["accountIndex"] as? Int, 0)
    XCTAssertTrue(display.keys.contains("walletStartHeight"))
    XCTAssertTrue(display["walletStartHeight"] is NSNull)
    XCTAssertNil(display["accountCommitment"])
    XCTAssertNil(display["seedFingerprint"])
    let frames = try XCTUnwrap(display["frames"] as? [[String: Any]])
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

  func testAccountPairingUsesViewingIdentityWithoutReadingDeniedKeychain() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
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
      VaultQrLifetimeLeaseResult(
        status: 4, lease: VaultNativeToken(), lifetime_kind: 0, remaining_ms: 0)
    }
    XCTAssertNil(export(coordinator, expected: .busy))
    XCTAssertEqual(sessions.pairingExportBegins.count, 1)
    XCTAssertEqual(sessions.pairingExports, 0)
    XCTAssertEqual(sessions.pairingExportCancels, 0)
    XCTAssertEqual(keychain.readPolicies.count, readsBefore)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testExpiringAccountPairingDisclosureKeepsItsOriginalDeadline() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions
    )
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    sessions.pairingExportRemainingMsOverride = 200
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
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { release.signal() }
    wait(for: [terminal], timeout: 8)
    XCTAssertEqual(sessions.pairingExportBegins.count, 1)
    XCTAssertEqual(sessions.pairingExports, 1)
    XCTAssertEqual(sessions.pairingExportCancels, 0)
    XCTAssertEqual(sessions.pairingRenders, 0)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testCancelledInFlightAccountExportSuppressesPublicationAndWaitsForCleanup() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), sessions: sessions
    )
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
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
    onMain { coordinator.didBecomeActive() }
    XCTAssertNotNil(export(coordinator))
    XCTAssertEqual(sessions.pairingExportBegins.count, 2)
    XCTAssertEqual(sessions.pairingExports, 2)
    XCTAssertEqual(sessions.pairingRenders, 1)
    XCTAssertEqual(callbacks, 1)
  }

  func testCancelledLatePairingRenderCannotPublishOrRetireAReplacement() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), sessions: sessions
    )
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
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
    onMain { coordinator.didBecomeActive() }
    XCTAssertNotNil(export(coordinator))
    XCTAssertEqual(sessions.pairingExports, 2)
    XCTAssertEqual(sessions.pairingRenders, 2)
    XCTAssertEqual(callbacks, 1)
  }

  func testCompletedReviewBindingIsExactImmutableAndClosedWithItsOwner() {
    let handle = String(repeating: "ab", count: 32)
    var source: [String: Any] = ["ok": true, "handle": handle, "review": [String: Any](),
      "requestDigest": String(repeating: "01", count: 32), "reviewHash": String(repeating: "02", count: 32),
      "effectHash": String(repeating: "03", count: 32), "lifetime": ["kind": "untimed"]]
    let binding = IOSVaultReviewBinding.fromCompleted(source, handle: handle)!
    source["requestDigest"] = String(repeating: "04", count: 32)
    XCTAssertTrue(binding.matches(reviewBinding(handle)))
    XCTAssertFalse(binding.matches(IOSVaultReviewBinding.fromCompleted(source, handle: handle)!))
    XCTAssertEqual(binding.withBinding { withUnsafeBytes(of: $0) { Data($0) } },
      Data(repeating: 0xab, count: 32) + Data(repeating: 1, count: 32) + Data(repeating: 2, count: 32) + Data(repeating: 3, count: 32))
    binding.close()
    XCTAssertNil(binding.withBinding { _ in true })
    XCTAssertFalse(binding.matchesHandle(handle))
  }

  func testReviewScanProfilesHaveClosedWireIdentities() {
    XCTAssertEqual(IOSVaultReviewProfile.ordinary.wireName, "ordinary_v1")
    XCTAssertEqual(IOSVaultReviewProfile.multipleRecipientV1.wireName, "multiple_recipient_v1")
    XCTAssertEqual(IOSVaultReviewProfile.independentTransactionBatchV1.wireName, "independent_transaction_batch_v1")
  }

  func testCompletedReviewBindingRequiresTheOwnedProfileShape() {
    let handle = String(repeating: "ab", count: 32)
    let ordinary: [String: Any] = ["ok": true, "handle": handle, "review": [String: Any](),
      "requestDigest": String(repeating: "01", count: 32), "reviewHash": String(repeating: "02", count: 32),
      "effectHash": String(repeating: "03", count: 32), "lifetime": ["kind": "untimed"]]
    var multiple = ordinary
    multiple["profile"] = "multiple_recipient_v1"
    let batch: [String: Any] = ["ok": true, "handle": handle, "review": [String: Any](),
      "profile": "independent_transaction_batch_v1", "batchDigest": String(repeating: "04", count: 32),
      "reviewHash": String(repeating: "05", count: 32), "lifetime": ["kind": "untimed"]]
    XCTAssertNotNil(IOSVaultReviewBinding.fromCompleted(ordinary, handle: handle, profile: .ordinary))
    XCTAssertNil(IOSVaultReviewBinding.fromCompleted(multiple, handle: handle, profile: .ordinary))
    XCTAssertNotNil(IOSVaultReviewBinding.fromCompleted(multiple, handle: handle, profile: .multipleRecipientV1))
    XCTAssertNil(IOSVaultReviewBinding.fromCompleted(ordinary, handle: handle, profile: .multipleRecipientV1))
    XCTAssertNotNil(IOSVaultReviewBinding.fromCompleted(batch, handle: handle, profile: .independentTransactionBatchV1))
    XCTAssertNil(IOSVaultReviewBinding.fromCompleted(multiple, handle: handle, profile: .independentTransactionBatchV1))
  }

  func testMalformedCompletedReviewBindingCannotReachReview() {
    let handle = String(repeating: "ab", count: 32)
    let source: [String: Any] = ["ok": true, "handle": handle, "review": [String: Any](),
      "requestDigest": String(repeating: "01", count: 32), "reviewHash": String(repeating: "02", count: 32),
      "effectHash": String(repeating: "03", count: 32), "lifetime": ["kind": "untimed"]]
    let invalid: [(String, Any)] = [("ok", 1), ("review", "invalid"), ("handle", handle.uppercased()),
      ("requestDigest", String(repeating: "a", count: 63)), ("reviewHash", String(repeating: "a", count: 64) + "\n"),
      ("effectHash", String(repeating: "AB", count: 32)), ("extra", true)]
    for (key, value) in invalid {
      var candidate = source
      candidate[key] = value
      XCTAssertNil(IOSVaultReviewBinding.fromCompleted(candidate, handle: handle))
    }
    var missing = source
    missing.removeValue(forKey: "effectHash")
    XCTAssertNil(IOSVaultReviewBinding.fromCompleted(missing, handle: handle))
    XCTAssertNil(IOSVaultReviewBinding.fromCompleted(source, handle: String(repeating: "cd", count: 32)))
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

  func testCreateExportAndDuplicateCreationPreserveFirstProtectedRecord() {
    let keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations())
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    XCTAssertEqual(keychain.additionMetadata.count, 1)
    let metadata = keychain.additionMetadata[0]
    XCTAssertEqual(metadata[kSecAttrSynchronizable as String] as? Bool, false)
    XCTAssertEqual(metadata[kSecUseDataProtectionKeychain as String] as? Bool, true)
    // Fresh custody uses only the identity bound to the build network.
    XCTAssertEqual(metadata[kSecAttrService as String] as? String, "com.chainapsis.seal.vault.v3")
    XCTAssertEqual(metadata[kSecAttrAccount as String] as? String,
                   "bip39-english-24-\(IOSVaultNetwork.selected.label)-0")
    XCTAssertNotNil(metadata[kSecAttrAccessControl as String])
    XCTAssertEqual(metadata[kSecAttrGeneric as String] as? Data, IOSVaultQueries.policyMarker)
    XCTAssertTrue(keychain.creationPolicies[0].noninteractive)
    XCTAssertEqual(keychain.creationPolicies[0].reuse, 0)
    XCTAssertEqual(export(coordinator), currentAccountPairingDisplayFixture())
    create(coordinator, expected: .alreadyExists)
    XCTAssertEqual(export(coordinator), currentAccountPairingDisplayFixture())
    XCTAssertEqual(keychain.additionMetadata.count, 1)
    XCTAssertTrue(keychain.contexts.isEmpty)
    XCTAssertTrue(keychain.readPolicies.isEmpty)
  }

  func testBackupCheckRetriesOnSameDraftAndCorrectThirdConsumesOnce() {
    let native = IOSDirectRecoveryNative()
    let (token, correct) = draft(verified: false)
    var wrong = correct
    let index = ((UInt16(wrong[0]) << 8 | UInt16(wrong[1])) + 1) % 2048
    wrong[0] = UInt8(index >> 8); wrong[1] = UInt8(index & 255)
    for remaining in [UInt32(2), 1] {
      let checked = wrong.withUnsafeBytes { native.checkConfirmation(token, answers: $0) }
      XCTAssertEqual(checked.status, 24)
      XCTAssertEqual(checked.attempts_remaining, remaining)
      let words = vault_custody_words(token)
      XCTAssertEqual(words.status, 0)
      vault_mobile_free(words.response)
    }
    for _ in 0..<2 {
      let checked = correct.withUnsafeBytes { native.checkConfirmation(token, answers: $0) }
      XCTAssertEqual(checked.status, 0)
      XCTAssertEqual(checked.attempts_remaining, 0, "An idempotent match must not refill the budget")
    }
    let completed = correct.withUnsafeBytes {
      vault_custody_confirm(token, $0.baseAddress, $0.count)
    }
    defer { vault_mobile_free(completed.response) }
    XCTAssertEqual(completed.status, 0)
    XCTAssertEqual(completed.response.len, IOSVaultQueries.payloadBytes)
    let duplicate = correct.withUnsafeBytes {
      vault_custody_confirm(token, $0.baseAddress, $0.count)
    }
    defer { vault_mobile_free(duplicate.response) }
    XCTAssertEqual(duplicate.status, 6)
    XCTAssertEqual(duplicate.response.len, 0)
  }

  func testBackupExhaustionAndStaleCleanupCannotAffectReplacement() {
    let native = IOSDirectRecoveryNative()
    let (token, correct) = draft(verified: false)
    var wrong = correct
    for offset in stride(from: 0, to: 6, by: 2) {
      let index = ((UInt16(wrong[offset]) << 8 | UInt16(wrong[offset + 1])) + 1) % 2048
      wrong[offset] = UInt8(index >> 8); wrong[offset + 1] = UInt8(index & 255)
    }
    for (status, remaining) in [(UInt32(24), UInt32(2)), (24, 1), (25, 0)] {
      let checked = wrong.withUnsafeBytes { native.checkConfirmation(token, answers: $0) }
      XCTAssertEqual(checked.status, status)
      XCTAssertEqual(checked.attempts_remaining, remaining)
    }
    let fourth = correct.withUnsafeBytes { native.checkConfirmation(token, answers: $0) }
    XCTAssertEqual(fourth.status, 6)
    let rejected = correct.withUnsafeBytes { vault_custody_confirm(token, $0.baseAddress, $0.count) }
    XCTAssertEqual(rejected.status, 6)
    XCTAssertEqual(rejected.response.len, 0)
    vault_mobile_free(rejected.response)
    let replacement = vault_custody_create()
    XCTAssertEqual(replacement.status, 0)
    defer { XCTAssertEqual(vault_custody_abort(replacement.lease), 0) }
    XCTAssertEqual(vault_custody_abort(token), 6)
    let stale = wrong.withUnsafeBytes { native.checkConfirmation(token, answers: $0) }
    XCTAssertEqual(stale.status, 6)
    let words = vault_custody_words(replacement.lease)
    defer { vault_mobile_free(words.response) }
    XCTAssertEqual(words.status, 0)
  }

  func testUncheckedBackupSaveAndMalformedCheckDoNotConsumePendingDraft() {
    let native = IOSDirectRecoveryNative()
    let (token, correct) = draft(verified: false)
    defer { XCTAssertEqual(vault_custody_abort(token), 0) }
    let rejected = correct.withUnsafeBytes { vault_custody_confirm(token, $0.baseAddress, $0.count) }
    XCTAssertEqual(rejected.status, 3)
    XCTAssertEqual(rejected.response.len, 0)
    vault_mobile_free(rejected.response)
    let malformed = Data(repeating: 0, count: 5).withUnsafeBytes { native.checkConfirmation(token, answers: $0) }
    XCTAssertEqual(malformed.status, 1)
    XCTAssertEqual(malformed.attempts_remaining, 0)
    let matched = correct.withUnsafeBytes { native.checkConfirmation(token, answers: $0) }
    XCTAssertEqual(matched.status, 0)
    XCTAssertEqual(matched.attempts_remaining, 2)
  }

  func testChangedVerifiedBackupAnswerCannotReachKeychainAndConsumesDraft() {
    let (token, correct) = draft()
    var changed = correct
    let index = (UInt16(changed[0]) << 8 | UInt16(changed[1]))
    let wrong = (index + 1) % 2048
    changed[0] = UInt8(wrong >> 8); changed[1] = UInt8(wrong & 255)
    let rejected = changed.withUnsafeBytes {
      vault_custody_confirm(token, $0.baseAddress, $0.count)
    }
    defer { vault_mobile_free(rejected.response) }
    XCTAssertEqual(rejected.status, 1)
    XCTAssertEqual(rejected.response.len, 0)
    let result = vault_custody_words(token)
    defer { vault_mobile_free(result.response) }
    XCTAssertNotEqual(result.status, 0)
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
    let obsolete = IOSVaultIdentity(service: "com.chainapsis.seal.vault.v2",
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testMultiWallet: store)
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
      bridge.configure(messenger: messenger, presenter: { presenter })
      bridge.didBecomeActive()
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
        visible = presenter.presentedViewController is IOSWalletPINViewController
      }
      return visible
    }, evaluatedWith: presenter)
    wait(for: [shown], timeout: 2)
    let readsBeforeUnlock = keychain.readPolicies.count
    onMain {
      let controller = presenter.presentedViewController as! IOSWalletPINViewController
      for digit in 1...6 {
        NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UIButton }
          .first { $0.title(for: .normal) == String(digit) }?
          .sendActions(for: .touchUpInside)
      }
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

    let owner = scan(coordinator)
    XCTAssertNotNil(owner)
    XCTAssertTrue(owner?.close() ?? false)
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil })
      bridge.didBecomeActive()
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testMultiWallet: store)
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
      bridge.configure(messenger: messenger, presenter: { presenter })
      bridge.didBecomeActive()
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
        visible = presenter.presentedViewController is IOSWalletPINViewController
      }
      return visible
    }, evaluatedWith: presenter)
    wait(for: [shown], timeout: 2)
    onMain {
      let controller = presenter.presentedViewController as! IOSWalletPINViewController
      for digit in 1...6 {
        NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UIButton }
          .first { $0.title(for: .normal) == String(digit) }?
          .sendActions(for: .touchUpInside)
      }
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testMultiWallet: store)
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
      bridge.configure(messenger: messenger, presenter: { presenter })
      bridge.didBecomeActive()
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
        visible = presenter.presentedViewController is IOSWalletPINViewController
      }
      return visible
    }, evaluatedWith: presenter)
    wait(for: [shown], timeout: 2)
    onMain {
      let controller = presenter.presentedViewController as! IOSWalletPINViewController
      for digit in 1...6 {
        NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UIButton }
          .first { $0.title(for: .normal) == String(digit) }?
          .sendActions(for: .touchUpInside)
      }
    }
    wait(for: [inspected], timeout: 8)
    onMain { XCTAssertFalse(delivered); bridge.didBecomeActive() }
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
      let bridge = NativeBridge(
        testVault: coordinator, admission: admission, testMultiWallet: store)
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
        bridge.configure(messenger: messenger, presenter: { presenter })
        bridge.didBecomeActive()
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
          visible = presenter.presentedViewController is IOSWalletPINViewController
        }
        return visible
      }, evaluatedWith: presenter)
      wait(for: [shown], timeout: 2)
      var firstController: IOSWalletPINViewController!
      onMain {
        firstController = presenter.presentedViewController as? IOSWalletPINViewController
        for digit in 1...6 {
          NativeRecoveryTestUI.descendants(firstController.view).compactMap { $0 as? UIButton }
            .first { $0.title(for: .normal) == String(digit) }?
            .sendActions(for: .touchUpInside)
        }
      }
      wait(for: [finished], timeout: 8)

      XCTAssertEqual(responseCount, 1)
      XCTAssertEqual(
        (response as? FlutterError)?.code,
        IOSVaultFailure.custodyCorrupt.channelCode)
      XCTAssertEqual(keychain.readPolicies.count, readsBefore + 1)
      XCTAssertEqual(keychain.readPolicies.last?.hasAuthenticationContext, true)
      XCTAssertEqual(keychain.readPolicies.last?.noninteractive, true)
      XCTAssertEqual(keychain.readPolicies.last?.hasAccessControl, false)
      XCTAssertThrowsError(try store.selectedPresentation(),
        "A terminal corrupt Root64 read must leave no selected wallet")
      let pinReturned = expectation(for: NSPredicate { _, _ in
        self.onMainValue { firstController.presentingViewController == nil }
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission,
      testInventoryObservation: { observation },
      testSelectedWalletReady: { ready })
    let messenger = NativeBridgeTestMessenger()
    onMain {
      bridge.configure(messenger: messenger, presenter: {
        presenterRequests += 1
        return nil
      })
      bridge.didBecomeActive()
    }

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
    XCTAssertEqual(presenterRequests, 0,
      "Unavailable authentication or key storage must not open the PIN keypad")

    observation = IOSVaultInventoryObservation(.locked, recoveryEligible: true)
    ready = true
    sessions.passphraseStatusOverride = {
      VaultPassphraseContextStateResult(status: 0, kind: 1)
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
    XCTAssertEqual(presenterRequests, 0,
      "An already-ready selected wallet must not present another PIN keypad")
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    var recoveryPINs: [IOSWalletPINViewController] = []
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
      bridge.didBecomeActive()
    }
    defer {
      onMain {
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
      }
    }

    var indices = Data(repeating: 0, count: 48)
    indices[47] = 102
    let draft = indices.withUnsafeBytes {
      vault_custody_restore($0.baseAddress, $0.count)
    }
    XCTAssertEqual(draft.status, 0)
    let firstPIN = expectation(description: "native setup PIN")
    let confirmedPIN = expectation(description: "native setup PIN confirmation")
    let setupCompleted = expectation(description: "native setup completed")
    onMain {
      XCTAssertTrue(bridge.testBeginRestoredMultiWalletRecovery(
        token: draft.lease,
        presentPIN: { purpose, feedback, completion in
          guard setupPresenter.presentedViewController == nil else {
            throw IOSVaultFailure.busy
          }
          let controller = IOSWalletPINViewController(
            purpose: purpose, feedback: feedback, completion: completion)
          controller.testPhaseChanged = { nextPurpose, _ in
            if nextPurpose == .confirm { confirmedPIN.fulfill() }
          }
          recoveryPINs.append(controller)
          setupPresenter.present(controller, animated: false) { firstPIN.fulfill() }
          return controller
        }, completion: { result in
          XCTAssertNil(result.failure)
          setupCompleted.fulfill()
        }))
    }

    func enterFixturePIN(_ controller: IOSWalletPINViewController) {
      onMain {
        controller.loadViewIfNeeded()
        for digit in 1...6 {
          let button = NativeRecoveryTestUI.descendants(controller.view)
            .compactMap { $0 as? UIButton }
            .first { $0.title(for: .normal) == String(digit) }
          XCTAssertNotNil(button)
          button?.sendActions(for: .touchUpInside)
        }
      }
    }

    wait(for: [firstPIN], timeout: 2)
    enterFixturePIN(try XCTUnwrap(recoveryPINs.first))
    wait(for: [confirmedPIN], timeout: 2)
    enterFixturePIN(try XCTUnwrap(recoveryPINs.last))
    wait(for: [setupCompleted], timeout: 8)
    XCTAssertEqual(recoveryPINs.count, 1)
    XCTAssertEqual(store.observation().state, .locked)
    let protectedReadsAfterSetup = rootKeychain.readPolicies.count

    let opened = bridgeCall(
      messenger, "vaultInspect", ["version": 2]) as? [String: Any]
    XCTAssertEqual(opened?["status"] as? String, "opened")
    XCTAssertEqual(
      (opened?["inventory"] as? [String: Any])?["state"] as? String,
      "locked")
    XCTAssertEqual(recoveryPINs.count, 1,
      "Inspecting the selected wallet must not present another numeric PIN")
    XCTAssertEqual(bridgePresenterRequests, 0,
      "The already-selected OPENED path must not request an unlock presenter")
    XCTAssertEqual(rootKeychain.readPolicies.count, protectedReadsAfterSetup,
      "The already-selected OPENED path must not perform another protected Root64 read")
  }

  func testVaultInspectV2UnlockHasNoSetupEntryAndOnlyReportsAnOpenedOrCancelledResult() throws {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission,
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
      bridge.configure(messenger: messenger, presenter: { presenter })
      bridge.didBecomeActive()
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
      self.onMain { visible = presenter.presentedViewController is IOSWalletPINViewController }
      return visible
    }, evaluatedWith: presenter)
    wait(for: [shown], timeout: 2)
    try onMain {
      let controller = try XCTUnwrap(presenter.presentedViewController as? IOSWalletPINViewController)
      XCTAssertFalse(NativeRecoveryTestUI.descendants(controller.view).contains {
        $0.accessibilityIdentifier == "native.wallet.pin.setup"
          || ($0 as? UIButton)?.title(for: .normal) == "Create or restore a wallet"
      })
      XCTAssertNil(response, "Unlock cannot return an unauthenticated setup result")
      controller.interrupt()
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission,
      testInventoryObservation: {
        IOSVaultInventoryObservation(.locked, recoveryEligible: true)
      }, testSelectedWalletReady: { false })
    let messenger = NativeBridgeTestMessenger()
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil })
      bridge.didBecomeActive()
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
    let authorization = try store.perform(kind: .add, pin: pin, current: { true })
    XCTAssertEqual(authorization.outcome, .ok,
      "Launch consumption must preserve kind-6 authority until cancellation or completion")
    try store.releasePending(authorization.continuation)
    try store.lockUntilSettled()
    XCTAssertThrowsError(try store.claimAdditionRecovery()) { error in
      XCTAssertEqual(error as? IOSVaultFailure, .cancelled,
        "Lock must revoke a claimed addition permission")
    }
  }

  func testBeginWalletAdditionUsesDistinctRetirementEventAndWaitsForExactFrameAck() throws {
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    let event = expectation(description: "wallet addition retirement emitted")
    let rendered = expectation(description: "wallet addition frame accepted")
    var reply: ((Any?) -> Void)?
    var epoch: Int64?
    messenger.outboundReply = { call, respond in
      XCTAssertEqual(call.method, "walletAdditionRetired")
      let arguments = call.arguments as? [String: Any]
      XCTAssertEqual(Set(arguments?.keys.map { $0 } ?? []), ["version", "epoch"])
      XCTAssertEqual(arguments?["version"] as? Int, 1)
      epoch = (arguments?["epoch"] as? NSNumber)?.int64Value
      reply = respond
      event.fulfill()
    }
    bridge.testMultiWalletRetirementRenderDidAccept = { accepted in
      XCTAssertEqual(accepted, epoch)
      rendered.fulfill()
    }
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil })
      bridge.didBecomeActive()
    }

    let response = bridgeCall(
      messenger, "beginWalletAddition", ["version": 1]) as? [String: Any]
    wait(for: [event], timeout: 2)
    XCTAssertEqual(Set(response?.keys.map { $0 } ?? []), ["version", "status"])
    XCTAssertEqual(response?["version"] as? Int, 1)
    XCTAssertEqual(response?["status"] as? String, "locked")
    onMain {
      XCTAssertEqual(bridge.testMultiWalletRetirementRenderEpoch, epoch)
      XCTAssertTrue(bridge.requiresPrivacyCover,
        "Rust completion cannot stand in for the setup route's rendered frame")
    }

    let exactEpoch = try XCTUnwrap(epoch)
    reply?(["version": 1, "epoch": exactEpoch, "rendered": true])
    wait(for: [rendered], timeout: 2)
    onMain { XCTAssertFalse(bridge.requiresPrivacyCover) }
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission,
      testCapacityReached: { true }, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    var retirementEvents = 0
    messenger.outbound = { call in
      if call.method == "walletAdditionRetired" { retirementEvents += 1 }
    }
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil })
      bridge.didBecomeActive()
    }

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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    bridge.testBeforeWalletAdditionTransfer = {
      do { try store.beginAdditionTransfer(current: { true }) }
      catch { XCTFail("Fixture transfer failed: \(error)") }
      DispatchQueue.main.sync {
        bridge.willResignActive()
        bridge.didBecomeActive()
      }
    }
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil })
      bridge.didBecomeActive()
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    bridge.testAfterWalletAdditionTransfer = {
      DispatchQueue.main.sync {
        bridge.willResignActive()
        bridge.didBecomeActive()
      }
    }
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil })
      bridge.didBecomeActive()
    }

    let response = bridgeCall(
      messenger, "beginWalletAddition", ["version": 1]) as? FlutterError
    XCTAssertEqual(response?.code, "vault_inactive")
    XCTAssertThrowsError(try store.claimAdditionRecovery()) { error in
      XCTAssertEqual(error as? IOSVaultFailure, .cancelled,
        "A stale successful transfer must revoke command-17 authority before replying")
    }
  }

  func testBackgroundRevokesPendingAdditionAndStaleAdditionFrameCannotUncover() throws {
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    let additionEvent = expectation(description: "addition retirement emitted")
    let backgroundEvent = expectation(description: "background retirement emitted")
    let backgroundLock = expectation(description: "background Lock revoked addition")
    let backgroundRendered = expectation(description: "background frame accepted")
    var additionEpoch: Int64?, backgroundEpoch: Int64?
    var additionReply: ((Any?) -> Void)?, backgroundReply: ((Any?) -> Void)?
    messenger.outboundReply = { call, respond in
      let arguments = call.arguments as? [String: Any]
      let epoch = (arguments?["epoch"] as? NSNumber)?.int64Value
      if call.method == "walletAdditionRetired" {
        additionEpoch = epoch; additionReply = respond; additionEvent.fulfill()
      } else if call.method == "walletSelectionRetired" {
        backgroundEpoch = epoch; backgroundReply = respond; backgroundEvent.fulfill()
      } else {
        XCTFail("Unexpected retirement method: \(call.method)")
        respond(nil)
      }
    }
    bridge.testMultiWalletBackgroundLockDidFinish = { backgroundLock.fulfill() }
    bridge.testMultiWalletRetirementRenderDidAccept = { accepted in
      XCTAssertEqual(accepted, backgroundEpoch,
        "The obsolete addition frame must not acknowledge its successor")
      backgroundRendered.fulfill()
    }
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil })
      bridge.didBecomeActive()
    }
    let begun = bridgeCall(
      messenger, "beginWalletAddition", ["version": 1]) as? [String: Any]
    XCTAssertEqual(begun?["status"] as? String, "locked")
    wait(for: [additionEvent], timeout: 2)

    onMain { bridge.resetSensitiveState() }
    wait(for: [backgroundEvent, backgroundLock], timeout: 3)
    XCTAssertNotEqual(additionEpoch, backgroundEpoch)
    additionReply?(["version": 1, "epoch": additionEpoch!, "rendered": true])
    onMain {
      XCTAssertEqual(bridge.testMultiWalletRetirementRenderEpoch, backgroundEpoch)
      XCTAssertTrue(bridge.requiresPrivacyCover)
    }
    backgroundReply?(["version": 1, "epoch": backgroundEpoch!, "rendered": true])
    wait(for: [backgroundRendered], timeout: 2)
    onMain { XCTAssertFalse(bridge.requiresPrivacyCover) }
    XCTAssertThrowsError(try store.claimAdditionRecovery()) { error in
      XCTAssertEqual(error as? IOSVaultFailure, .cancelled,
        "Actual background Lock must invalidate the pending permission")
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testMultiWallet: store)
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
      bridge.configure(messenger: messenger, presenter: { presenter })
      bridge.didBecomeActive()
    }
    defer { onMain { window.isHidden = true; previous?.makeKeyAndVisible() } }

    let response = bridgeCall(messenger, "launchRecovery", [
      "version": 1, "mode": "restore",
      "profile": "ios-keychain-device-passcode",
    ]) as? [String: Any]
    XCTAssertEqual(Set(response?.keys.map { $0 } ?? []), ["version", "status"])
    XCTAssertEqual(response?["version"] as? Int, 1)
    XCTAssertEqual(response?["status"] as? String, "cancelled")
    onMain {
      XCTAssertNil(presenter.presentedViewController,
        "An occupied store without command 18 must not expose recovery words")
      XCTAssertFalse(bridge.hasPhrasePresentation)
    }
  }

  func testDirectOccupiedRecoveryPresentationWithoutPermissionStopsBeforeWords() throws {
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    let done = expectation(description: "direct occupied recovery refused")
    var outcome: Result<Void, IOSVaultFailure>?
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
      bridge.configure(messenger: messenger, presenter: { presenter })
      bridge.didBecomeActive()
      bridge.presentRecovery(mode: .restore, from: presenter) {
        outcome = $0
        done.fulfill()
      }
    }
    defer { onMain { window.isHidden = true; previous?.makeKeyAndVisible() } }

    wait(for: [done], timeout: 2)
    XCTAssertEqual(outcome?.failure, .cancelled)
    onMain {
      XCTAssertNil(presenter.presentedViewController,
        "The internal presentation entry must enforce command 18 independently")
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    let done = expectation(description: "claimed recovery cancelled after revocation")
    var outcome: Result<Void, IOSVaultFailure>?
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
      bridge.configure(messenger: messenger, presenter: { presenter })
      bridge.didBecomeActive()
      bridge.presentRecovery(mode: .restore, from: presenter) {
        outcome = $0
        done.fulfill()
      }
      let recovery = try XCTUnwrap(
        presenter.presentedViewController as? IOSRecoveryViewController)
      recovery.close()
    }
    defer { onMain { window.isHidden = true; previous?.makeKeyAndVisible() } }

    wait(for: [done], timeout: 3)
    XCTAssertEqual(outcome?.failure, .cancelled)
    let pin = IOSWalletPIN()
    [UInt8(1), 2, 3, 4, 5, 6].forEach { XCTAssertTrue(pin.append($0)) }
    let refused = try store.perform(kind: .add, pin: pin, current: { true })
    XCTAssertEqual(refused.outcome, .stale,
      "A cancelled claimed recovery must not retain kind-6 admission")
  }

  func testInitialEmptyRecoveryPresentationStillOpensWithoutAdditionPermission() throws {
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    let done = expectation(description: "initial empty recovery cancelled normally")
    var outcome: Result<Void, IOSVaultFailure>?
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
      bridge.configure(messenger: messenger, presenter: { presenter })
      bridge.didBecomeActive()
      bridge.presentRecovery(mode: .restore, from: presenter) {
        outcome = $0
        done.fulfill()
      }
      let recovery = try XCTUnwrap(
        presenter.presentedViewController as? IOSRecoveryViewController)
      recovery.close()
    }
    defer { onMain { window.isHidden = true; previous?.makeKeyAndVisible() } }

    wait(for: [done], timeout: 3)
    XCTAssertEqual(outcome?.failure, .cancelled)
    XCTAssertEqual(store.observation().state, .empty)
  }

  func testWalletSelectionRetiredEventRequiresActualBackgroundAndPrecedesLockDrain() {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(admission: admission)
    let bridge = NativeBridge(testVault: coordinator, admission: admission)
    let messenger = NativeBridgeTestMessenger()
    let lockStarted = expectation(description: "background selection lock started")
    let lockFinished = expectation(description: "background selection lock finished")
    let allowLock = DispatchSemaphore(value: 0)
    var events: [[String: Any]] = []
    messenger.outbound = { call in
      if call.method == "walletSelectionRetired",
         let arguments = call.arguments as? [String: Any] {
        events.append(arguments)
      }
    }
    bridge.testMultiWalletBackgroundLock = {
      lockStarted.fulfill()
      _ = allowLock.wait(timeout: .now() + 2)
    }
    bridge.testMultiWalletBackgroundLockDidFinish = { lockFinished.fulfill() }
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil })
      bridge.didBecomeActive()
      bridge.willResignActive()
      XCTAssertTrue(events.isEmpty,
        "A native fullscreen modal must not retire the selected wallet")
      bridge.didBecomeActive()
      bridge.resetSensitiveState()
      XCTAssertEqual(events.count, 1,
        "Actual background must publish selection retirement before Lock drains")
      bridge.resetSensitiveState()
      XCTAssertEqual(events.count, 1,
        "A duplicate background callback must not publish a second pending retirement")
    }
    let event = events.first
    XCTAssertEqual(Set(event?.keys.map { $0 } ?? []), ["version", "epoch"])
    XCTAssertEqual(event?["version"] as? Int, 1)
    XCTAssertGreaterThan((event?["epoch"] as? NSNumber)?.int64Value ?? 0, 0)
    wait(for: [lockStarted], timeout: 1)
    allowLock.signal()
    wait(for: [lockFinished], timeout: 1)
  }

  func testNonRetryableWalletLockFailureShowsGuidanceWithoutRemovingPrivacyCover() throws {
    let guidanceText = "Close and reopen this app before another protected action."
    for failure in [IOSVaultFailure.storage, .native] {
      let admission = IOSRustAdmission()
      let bridge = NativeBridge(
        testVault: IOSVaultCoordinator(admission: admission), admission: admission)
      let messenger = NativeBridgeTestMessenger()
      var sceneDelegate: SceneDelegate!
      var window: UIWindow!, previous: UIWindow?, scene: UIWindowScene!
      let firstFinished = expectation(description: "non-retryable background Lock finished")
      let retryFinished = expectation(description: "foreground Lock still fails")
      var completions = 0
      bridge.testMultiWalletBackgroundLock = { throw failure }
      bridge.testMultiWalletBackgroundLockDidFinish = {
        completions += 1
        if completions == 1 { firstFinished.fulfill() }
        else if completions == 2 { retryFinished.fulfill() }
        else { XCTFail("A terminal Lock error must not spin in a retry loop") }
      }
      messenger.outboundReply = { call, respond in
        guard call.method == "walletSelectionRetired",
              let arguments = call.arguments as? [String: Any] else {
          respond(nil); return
        }
        respond(["version": 1, "epoch": arguments["epoch"]!, "rendered": true])
      }
      try onMain {
        scene = try XCTUnwrap(UIApplication.shared.connectedScenes
          .compactMap { $0 as? UIWindowScene }
          .first { $0.activationState == .foregroundActive })
        previous = scene.windows.first { $0.isKeyWindow }
        let presenter = UIViewController()
        window = UIWindow(windowScene: scene)
        window.rootViewController = presenter
        window.makeKeyAndVisible()
        sceneDelegate = SceneDelegate()
        sceneDelegate.window = window
        sceneDelegate.testNativeBridge = bridge
        XCTAssertTrue(sceneDelegate.testInstallCaptureObserver())
        bridge.configure(messenger: messenger, presenter: { presenter })
        bridge.didBecomeActive()
        IOSScanPreviewHost.installPrivacyCover(in: window)
        bridge.resetSensitiveState()
      }
      defer {
        onMain {
          sceneDelegate = nil
          window.isHidden = true
          previous?.makeKey()
        }
      }
      wait(for: [firstFinished], timeout: 2)
      try onMain {
        let cover = try XCTUnwrap(window.viewWithTag(IOSScanPreviewHost.privacyCoverTag))
        let guidance = NativeRecoveryTestUI.descendants(cover)
          .compactMap { $0 as? UILabel }.filter { $0.text == guidanceText }
        XCTAssertEqual(guidance.count, 1,
          "A non-PENDING Rust Lock failure must show the existing restart guidance")
        XCTAssertFalse(cover.accessibilityElementsHidden)
        XCTAssertTrue(cover.accessibilityViewIsModal,
          "The guidance must not expose the covered wallet's accessibility tree")
        XCTAssertEqual(cover.alpha, 1)
        XCTAssertTrue(cover.isOpaque)
        XCTAssertTrue(window.subviews.last === cover)
        XCTAssertTrue(bridge.testMultiWalletBackgroundLockIsPending)
        XCTAssertTrue(bridge.requiresPrivacyCover)
        sceneDelegate.sceneDidBecomeActive(scene)
      }
      wait(for: [retryFinished], timeout: 2)
      try onMain {
        let cover = try XCTUnwrap(window.viewWithTag(IOSScanPreviewHost.privacyCoverTag))
        XCTAssertEqual(NativeRecoveryTestUI.descendants(cover)
          .compactMap { $0 as? UILabel }.filter { $0.text == guidanceText }.count, 1)
        XCTAssertTrue(bridge.requiresPrivacyCover)
        XCTAssertTrue(bridge.testMultiWalletBackgroundLockIsPending)
        XCTAssertEqual(cover.alpha, 1)
        XCTAssertTrue(cover.isOpaque)
      }
    }
  }

  func testWalletLockFailureGuidanceClearsOnlyAfterSuccessfulLockRetry() {
    let admission = IOSRustAdmission()
    let bridge = NativeBridge(
      testVault: IOSVaultCoordinator(admission: admission), admission: admission)
    let messenger = NativeBridgeTestMessenger()
    let failed = expectation(description: "Lock failed without a retryable response")
    let locked = expectation(description: "foreground retry finally locked")
    let rendered = expectation(description: "retired frame acknowledged")
    var reply: ((Any?) -> Void)?, epoch: Any?
    messenger.outboundReply = { call, respond in
      guard call.method == "walletSelectionRetired",
            let arguments = call.arguments as? [String: Any] else {
        respond(nil); return
      }
      epoch = arguments["epoch"]
      reply = respond
    }
    bridge.testMultiWalletBackgroundLock = { throw IOSVaultFailure.storage }
    bridge.testMultiWalletBackgroundLockDidFinish = { failed.fulfill() }
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil })
      bridge.didBecomeActive()
      bridge.resetSensitiveState()
    }
    wait(for: [failed], timeout: 2)
    onMain {
      XCTAssertTrue(bridge.walletLockFailureRequiresGuidance)
      XCTAssertTrue(bridge.requiresPrivacyCover)
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockHasCleanupFault)
      bridge.testMultiWalletBackgroundLock = {}
      bridge.testMultiWalletBackgroundLockDidFinish = { locked.fulfill() }
      bridge.didBecomeActive()
    }
    wait(for: [locked], timeout: 2)
    onMain {
      XCTAssertFalse(bridge.walletLockFailureRequiresGuidance)
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending)
      XCTAssertTrue(bridge.requiresPrivacyCover,
        "Successful retry cannot bypass the exact retired-frame acknowledgement")
      bridge.testMultiWalletRetirementRenderDidAccept = { _ in rendered.fulfill() }
      reply?(["version": 1, "epoch": epoch!, "rendered": true])
    }
    wait(for: [rendered], timeout: 2)
    onMain { XCTAssertFalse(bridge.requiresPrivacyCover) }
  }

  func testWalletSelectionRetirementCoverWaitsForLockAfterExactRenderAck() {
    let admission = IOSRustAdmission()
    let bridge = NativeBridge(
      testVault: IOSVaultCoordinator(admission: admission), admission: admission)
    let messenger = NativeBridgeTestMessenger()
    let lockStarted = expectation(description: "background lock started")
    let lockFinished = expectation(description: "background lock finished")
    let renderAccepted = expectation(description: "exact rendered boundary accepted")
    let allowLock = DispatchSemaphore(value: 0)
    var retirementEpoch: Int64?
    var reply: ((Any?) -> Void)?
    messenger.outboundReply = { call, respond in
      guard call.method == "walletSelectionRetired",
            let arguments = call.arguments as? [String: Any] else {
        respond(nil); return
      }
      retirementEpoch = (arguments["epoch"] as? NSNumber)?.int64Value
      reply = respond
    }
    bridge.testMultiWalletBackgroundLock = {
      lockStarted.fulfill()
      _ = allowLock.wait(timeout: .now() + 2)
    }
    bridge.testMultiWalletBackgroundLockDidFinish = { lockFinished.fulfill() }
    bridge.testMultiWalletRetirementRenderDidAccept = { epoch in
      XCTAssertEqual(epoch, retirementEpoch)
      renderAccepted.fulfill()
    }
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil })
      bridge.didBecomeActive()
      bridge.resetSensitiveState()
      XCTAssertTrue(bridge.requiresPrivacyCover)
    }
    wait(for: [lockStarted], timeout: 1)
    let epoch = try! XCTUnwrap(retirementEpoch)
    reply?(["version": 1, "epoch": epoch, "rendered": true])
    wait(for: [renderAccepted], timeout: 1)
    onMain {
      XCTAssertNil(bridge.testMultiWalletRetirementRenderEpoch)
      XCTAssertTrue(bridge.testMultiWalletBackgroundLockIsPending)
      XCTAssertTrue(bridge.requiresPrivacyCover)
    }
    allowLock.signal()
    wait(for: [lockFinished], timeout: 1)
    onMain { XCTAssertFalse(bridge.requiresPrivacyCover) }
  }

  func testWalletSelectionRetirementCoverWaitsForExactRenderAckAfterLock() {
    let admission = IOSRustAdmission()
    let bridge = NativeBridge(
      testVault: IOSVaultCoordinator(admission: admission), admission: admission)
    let messenger = NativeBridgeTestMessenger()
    let lockFinished = expectation(description: "background lock finished")
    let renderAccepted = expectation(description: "exact rendered boundary accepted")
    var retirementEpoch: Int64?
    var reply: ((Any?) -> Void)?
    messenger.outboundReply = { call, respond in
      guard call.method == "walletSelectionRetired",
            let arguments = call.arguments as? [String: Any] else {
        respond(nil); return
      }
      retirementEpoch = (arguments["epoch"] as? NSNumber)?.int64Value
      reply = respond
    }
    bridge.testMultiWalletBackgroundLock = {}
    bridge.testMultiWalletBackgroundLockDidFinish = { lockFinished.fulfill() }
    bridge.testMultiWalletRetirementRenderDidAccept = { _ in renderAccepted.fulfill() }
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil })
      bridge.didBecomeActive()
      bridge.resetSensitiveState()
    }
    wait(for: [lockFinished], timeout: 1)
    onMain {
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending)
      XCTAssertEqual(bridge.testMultiWalletRetirementRenderEpoch, retirementEpoch)
      XCTAssertTrue(bridge.requiresPrivacyCover)
    }
    let epoch = try! XCTUnwrap(retirementEpoch)
    reply?(["version": 1, "epoch": epoch, "rendered": true])
    wait(for: [renderAccepted], timeout: 1)
    onMain { XCTAssertFalse(bridge.requiresPrivacyCover) }
  }

  func testWalletSelectionRetirementRejectsStaleAndNegativeRenderReplies() {
    let admission = IOSRustAdmission()
    let bridge = NativeBridge(
      testVault: IOSVaultCoordinator(admission: admission), admission: admission)
    let messenger = NativeBridgeTestMessenger()
    let firstLockFinished = expectation(description: "first background lock finished")
    let secondLockFinished = expectation(description: "second background lock finished")
    let thirdLockFinished = expectation(description: "replacement background lock finished")
    let firstEvent = expectation(description: "first retirement event emitted")
    let secondEvent = expectation(description: "second retirement event emitted")
    let thirdEvent = expectation(description: "third retirement event emitted")
    let renderAccepted = expectation(description: "replacement render accepted")
    var epochs: [Int64] = []
    var replies: [(Any?) -> Void] = []
    messenger.outboundReply = { call, respond in
      guard call.method == "walletSelectionRetired",
            let arguments = call.arguments as? [String: Any],
            let epoch = (arguments["epoch"] as? NSNumber)?.int64Value else {
        respond(nil); return
      }
      epochs.append(epoch)
      replies.append(respond)
      switch epochs.count {
      case 1: firstEvent.fulfill()
      case 2: secondEvent.fulfill()
      case 3: thirdEvent.fulfill()
      default: XCTFail("Unexpected retirement event")
      }
    }
    bridge.testMultiWalletBackgroundLock = {}
    var lockCompletions = 0
    bridge.testMultiWalletBackgroundLockDidFinish = {
      lockCompletions += 1
      switch lockCompletions {
      case 1: firstLockFinished.fulfill()
      case 2: secondLockFinished.fulfill()
      case 3: thirdLockFinished.fulfill()
      default: XCTFail("Unexpected background lock completion")
      }
    }
    bridge.testMultiWalletRetirementRenderDidAccept = { epoch in
      XCTAssertEqual(epoch, epochs.last)
      renderAccepted.fulfill()
    }
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil })
      bridge.didBecomeActive()
      bridge.resetSensitiveState()
    }
    wait(for: [firstEvent, firstLockFinished], timeout: 2)
    onMain {
      bridge.didBecomeActive()
      bridge.resetSensitiveState()
    }
    wait(for: [secondEvent, secondLockFinished], timeout: 2)
    XCTAssertNotEqual(epochs[0], epochs[1])
    replies[0](["version": 1, "epoch": epochs[0], "rendered": true])
    replies[1](["version": 1, "epoch": epochs[1], "rendered": false])
    onMain {
      XCTAssertEqual(bridge.testMultiWalletRetirementRenderEpoch, epochs[1])
      XCTAssertTrue(bridge.requiresPrivacyCover)
    }

    // A fresh bridge callback represents the still-current exact event. The
    // negative callback above is terminal in Flutter, so invoke the validator
    // through a replacement event rather than reusing one reply twice.
    onMain { bridge.didBecomeActive(); bridge.resetSensitiveState() }
    wait(for: [thirdEvent], timeout: 1)
    replies[2](["version": 1, "epoch": epochs[2], "rendered": true])
    wait(for: [renderAccepted, thirdLockFinished], timeout: 1)
    onMain {
      XCTAssertNil(bridge.testMultiWalletRetirementRenderEpoch)
      XCTAssertFalse(bridge.requiresPrivacyCover)
    }
  }

  func testInspectionChannelGuardFailuresCarryFixedInventoryDiagnostics() {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testVault: coordinator, admission: admission)
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }) }

    let inactive = bridgeCall(messenger, "vaultInspect", ["version": 2]) as? FlutterError
    XCTAssertEqual(inactive?.code, "vault_busy")
    XCTAssertEqual((inactive?.details as? [String: Any])?["phase"] as? String, "inventory")
    XCTAssertEqual((inactive?.details as? [String: Any])?["reason"] as? String, "inactive")

    onMain { bridge.didBecomeActive() }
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
        : VaultPassphraseContextStateResult(status: 14, kind: 0)
    }
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(),
      admission: admission, sessions: sessions, testMultiWallet: store)
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission,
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
      bridge.configure(messenger: messenger, presenter: { presenter })
      bridge.didBecomeActive()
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
        visible = presenter.presentedViewController is IOSWalletPINViewController
      }
      return visible
    }, evaluatedWith: presenter)
    wait(for: [shown], timeout: 2)
    XCTAssertThrowsError(try store.selectedPresentation(),
      "vaultInspect must fully lock a stale Root64 selection before fresh unlock")
    reportActualViewing = true
    onMain {
      let controller = presenter.presentedViewController as! IOSWalletPINViewController
      for digit in 1...6 {
        NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UIButton }
          .first { $0.title(for: .normal) == String(digit) }?
          .sendActions(for: .touchUpInside)
      }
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
      XCTAssertNil(scan(coordinator, expected: .unavailable),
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
    XCTAssertEqual(
      IOSVaultFailure.consensusBranchExpiry.channelCode,
      "vault_consensus_branch_expiry"
    )
  }

  func testPersistentRecordCorruptionInvalidatesProcessViewBeforeSigning() {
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
    keychain.replaceSyntheticRecord(Data(repeating: 255, count: IOSWalletRootQueries.recordBytes))
    let reviewed = reviewedSigningOperation()
    let done = expectation(description: "protected record rejected before signing")
    onMain { coordinator.finishSigning(binding: reviewed.binding, deadline: reviewed.deadline) {
      XCTAssertEqual($0.failure, .custodyCorrupt); done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    onMain {
      XCTAssertEqual(
        coordinator.classifyInventory(IOSVaultInventoryObservation(.locked)).failure,
        .unavailable)
    }
    XCTAssertNil(scan(coordinator, expected: .unavailable))
    XCTAssertTrue(sessions.renderedResponses.isEmpty)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertFalse(coordinator.hasCleanupFault)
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
    XCTAssertNil(scan(coordinator, expected: .unavailable))
  }

  func testFreshIdentityMismatchInvalidatesProcessView() {
    let sessions = FaultVaultSessions()
    sessions.finishOverride = {
      VaultNativeFinishResult(status: 3, response: VaultMobileBuffer(data: nil, len: 0))
    }
    let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
    do { fixture = try actualMultiWalletCoordinator(sessions: sessions) }
    catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); return }
    let (coordinator, _, directory) = fixture
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let reviewed = reviewedSigningOperation()
    let done = expectation(description: "fresh identity mismatch rejected")
    onMain { coordinator.finishSigning(binding: reviewed.binding, deadline: reviewed.deadline) {
      XCTAssertEqual($0.failure, .custodyCorrupt); done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    onMain {
      XCTAssertEqual(
        coordinator.classifyInventory(IOSVaultInventoryObservation(.locked)).failure,
        .unavailable)
    }
  }

  func testSelectedAuthorizationCancellationReturnsTheCurrentReviewForRetry() throws {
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
    onMain {
      coordinator.didBecomeActive()
      coordinator.installSelectedReauthorization { _, completion in
        completion(.failure(.cancelled))
      }
    }
    let reviewed = reviewedSigningOperation()
    let cancelled = expectation(description: "selected authorization cancelled")
    onMain {
      coordinator.finishSigning(binding: reviewed.binding, deadline: reviewed.deadline) { result in
        XCTAssertEqual(result.failure, .cancelled)
        cancelled.fulfill()
      }
    }
    wait(for: [cancelled], timeout: 8)
    XCTAssertEqual(sessions.begins, 1,
      "Cancelling the keypad rolls the admitted lease back to the same review")
    XCTAssertEqual(sessions.signingRollbacks, 1)
    XCTAssertEqual(sessions.signingFinishes, 0,
      "Closing the keypad before submit must not sign")

    installFixedSelectedReauthorization(on: coordinator, store: store)
    let retried = expectation(description: "same review signs after authorization retry")
    onMain {
      coordinator.finishSigning(binding: reviewed.binding, deadline: reviewed.deadline) { result in
        XCTAssertNil(result.failure)
        retried.fulfill()
      }
    }
    wait(for: [retried], timeout: 8)
    XCTAssertEqual(sessions.begins, 2)
    XCTAssertEqual(sessions.signingRollbacks, 1)
    XCTAssertEqual(sessions.signingFinishes, 1)
    awaitCleanup(coordinator)
  }

  func testReviewApprovalPinCloseRestoresTheSameReviewBeforeRetry() throws {
    let sessions = FaultVaultSessions()
    let (store, rootKeychain, directory) = try actualMultiWalletStore()
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(),
      sessions: sessions, testMultiWallet: store)
    let registry = IOSCameraAdmissionRegistry()
    let owner = reviewOwner(coordinator, registry: registry, sessions: sessions)
    onMain {
      coordinator.didBecomeActive()
      coordinator.installSelectedReauthorization { _, completion in
        completion(.failure(.cancelled))
      }
    }
    guard let fields = completedReview(owner, registry: registry) else { return }
    let setupReads = rootKeychain.readPolicies.count
    let cancelled = expectation(description: "parent review returns after PIN close")
    onMain {
      owner.approve(IOSVaultReviewApproval.parse(fields)!) { result in
        XCTAssertEqual(result.failure, .cancelled)
        cancelled.fulfill()
      }
    }
    wait(for: [cancelled], timeout: 8)
    XCTAssertEqual(rootKeychain.readPolicies.count, setupReads,
      "Closing before submit must not attempt a PIN or protected payload read")
    XCTAssertEqual(sessions.begins, 1)
    XCTAssertEqual(sessions.signingRollbacks, 1)
    XCTAssertEqual(sessions.signingFinishes, 0)

    installFixedSelectedReauthorization(on: coordinator, store: store)
    let retried = expectation(description: "same parent review retries after PIN close")
    var display: IOSVaultDisplayBuffer?
    onMain {
      owner.approve(IOSVaultReviewApproval.parse(fields)!) { result in
        XCTAssertNil(result.failure)
        display = try? result.get()
        retried.fulfill()
      }
    }
    wait(for: [retried], timeout: 8)
    XCTAssertEqual(sessions.begins, 2)
    XCTAssertEqual(sessions.signingRollbacks, 1)
    XCTAssertEqual(sessions.signingFinishes, 1)
    onMain {
      XCTAssertNotNil(display?.withBytes { $0.count })
      XCTAssertTrue(owner.cancel(id: fields["id"] as! String))
    }
    acknowledgeReview(owner, id: fields["id"] as! String)
  }

  func testBridgePhrasePINSurvivesTransientInactiveAndRevealsPublicFixture() throws {
    let context = try preparedBridgePhrase()
    defer { closeBridgePhrase(context) }
    let replied = expectation(description: "phrase channel replies after explicit close")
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
      context.bridge.willResignActive()
      XCTAssertNotNil(presentedWalletPIN(in: context.presenter))
      context.bridge.didBecomeActive()
      enterWalletPIN([1, 2, 3, 4, 5, 6], in: context.presenter)
    }
    let visible = expectation(for: NSPredicate { _, _ in
      self.onMainValue {
        guard let phrase = context.presenter.presentedViewController
          as? IOSPhraseViewController,
          phrase.presentedViewController == nil else { return false }
        return NativeRecoveryTestUI.descendants(phrase.view)
          .filter { $0.accessibilityLabel?.hasPrefix("Recovery word ") == true }.count == 24
      }
    }, evaluatedWith: context.presenter)
    wait(for: [visible], timeout: 8)
    XCTAssertNil(response)
    XCTAssertEqual(context.sessions.phraseWrites, 1)
    XCTAssertEqual(context.keychain.readPolicies.count, setupReads + 2)
    let closed = bridgeCall(
      context.messenger, "cancelPhraseView",
      ["version": 1, "id": context.id]) as? [String: Any]
    XCTAssertEqual(closed?["status"] as? String, "closed")
    wait(for: [replied], timeout: 8)
    XCTAssertEqual((response as? FlutterError)?.code, "vault_cancelled")
    XCTAssertFalse(context.bridge.hasPhrasePresentation)
    XCTAssertFalse(context.coordinator.isBusy)
    XCTAssertEqual(context.sessions.cancellations, 1)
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
      let controller = presentedWalletPIN(in: context.presenter)
      let back = NativeRecoveryTestUI.descendants(controller!.view)
        .compactMap { $0 as? UIButton }
        .first { $0.accessibilityIdentifier == "native.wallet.pin.back" }
      XCTAssertNotNil(back)
      XCTAssertTrue(back?.isEnabled == true)
      back?.sendActions(for: .touchUpInside)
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
    XCTAssertEqual((response as? FlutterError)?.code, "vault_phrase_interrupted")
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

  func testBridgeTransientInactiveReturnsToExactReviewAndCorrectPINSigns() throws {
    let context = try preparedBridgePINReview()
    defer { closeBridgePINReview(context) }
    let replied = expectation(description: "approval signs after transient inactivity")
    var response: Any?
    onMain {
      context.messenger.call("approveVaultReview", arguments: context.approval) {
        response = $0
        replied.fulfill()
      }
    }
    waitForWalletPIN(in: context.presenter)
    onMain {
      context.bridge.willResignActive()
      XCTAssertTrue(context.bridge.hasPrivatePresentation)
      XCTAssertTrue(context.presenter.presentedViewController is IOSWalletPINViewController)
      context.bridge.didBecomeActive()
      enterWalletPIN([1, 2, 3, 4, 5, 6], in: context.presenter)
    }
    wait(for: [replied], timeout: 8)
    XCTAssertNotNil((response as? [String: Any])?["display"] as? FlutterStandardTypedData)
    XCTAssertEqual(context.sessions.signingFinishes, 1)
    closeApprovedBridgeReview(context)
  }

  func testBridgeTransientInactiveWrongPINRetriesSameReviewThenSigns() throws {
    let context = try preparedBridgePINReview()
    defer { closeBridgePINReview(context) }
    let replied = expectation(description: "approval signs after wrong PIN retry")
    var response: Any?
    onMain {
      context.messenger.call("approveVaultReview", arguments: context.approval) {
        response = $0
        replied.fulfill()
      }
    }
    waitForWalletPIN(in: context.presenter)
    onMain {
      context.bridge.willResignActive()
      context.bridge.didBecomeActive()
      enterWalletPIN([6, 5, 4, 3, 2, 1], in: context.presenter)
    }
    let mismatch = expectation(for: NSPredicate { _, _ in
      self.onMainValue {
        guard let controller = context.presenter.presentedViewController else { return false }
        return NativeRecoveryTestUI.descendants(controller.view)
          .compactMap { ($0 as? UILabel)?.text }
          .contains(IOSNativeCopy.walletPINMismatch)
      }
    }, evaluatedWith: context.presenter)
    wait(for: [mismatch], timeout: 8)
    onMain {
      XCTAssertTrue(context.bridge.hasPrivatePresentation)
      enterWalletPIN([1, 2, 3, 4, 5, 6], in: context.presenter)
    }
    wait(for: [replied], timeout: 8)
    XCTAssertNotNil((response as? [String: Any])?["display"] as? FlutterStandardTypedData)
    XCTAssertEqual(context.sessions.signingFinishes, 1)
    closeApprovedBridgeReview(context)
  }

  func testBridgeActualBackgroundClosesReviewAndPINOwnerTogether() throws {
    let context = try preparedBridgePINReview()
    defer { closeBridgePINReview(context) }
    let replied = expectation(description: "background rejects approval")
    var response: Any?
    onMain {
      context.messenger.call("approveVaultReview", arguments: context.approval) {
        response = $0
        replied.fulfill()
      }
    }
    waitForWalletPIN(in: context.presenter)
    onMain {
      context.bridge.resetSensitiveState()
    }
    wait(for: [replied], timeout: 8)
    XCTAssertNotNil(response as? FlutterError)
    XCTAssertEqual(context.sessions.signingFinishes, 0)
    let id = context.approval["id"] as! String
    let acknowledged = bridgeCall(
      context.messenger, "acknowledgeVaultReviewScanHidden",
      ["version": 1, "id": id]) as? [String: Any]
    XCTAssertEqual(acknowledged?["status"] as? String, "closed")
    let dismissed = expectation(for: NSPredicate { _, _ in
      self.onMainValue { context.presenter.presentedViewController == nil }
    }, evaluatedWith: context.presenter)
    wait(for: [dismissed], timeout: 8)
    onMain { XCTAssertFalse(context.bridge.hasPrivatePresentation) }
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

  func testSelectedReauthorizationDocumentCorruptionKeepsCustodyClassificationAndInvalidatesViewing() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let document = directory.appendingPathComponent("wallets.bin")
    XCTAssertEqual(chmod(document.path, 0o644), 0)
    defer { XCTAssertEqual(chmod(document.path, 0o600), 0) }

    let reviewed = reviewedSigningOperation()
    let rejected = expectation(description: "corrupt C2 document remains a custody failure")
    onMain {
      coordinator.finishSigning(binding: reviewed.binding, deadline: reviewed.deadline) { result in
        XCTAssertEqual(result.failure, .custodyCorrupt)
        rejected.fulfill()
      }
    }
    wait(for: [rejected], timeout: 8)
    XCTAssertEqual(sessions.begins, 1,
      "C2 document corruption is classified after the admitted signing lease begins")
    XCTAssertEqual(sessions.signingFinishes, 0,
      "C2 document corruption must fail before protected crypto runs")
    onMain {
      XCTAssertEqual(
        coordinator.classifyInventory(IOSVaultInventoryObservation(.locked)).failure,
        .unavailable)
    }
    XCTAssertNil(scan(coordinator, expected: .unavailable))
  }

  func testRootReadAuthenticationFailuresInvalidateProcessViewAndBlockRetry() {
    for status: OSStatus in [
      errSecUserCanceled,
      errSecAuthFailed,
      errSecInteractionNotAllowed,
    ] {
      let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
      do { fixture = try actualMultiWalletCoordinator(sessions: FaultVaultSessions()) }
      catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); continue }
      let (coordinator, keychain, directory) = fixture
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
      keychain.protectedCopyFailure = status
      XCTAssertNil(revealPhrase(coordinator, expected: .custodyCorrupt))
      keychain.protectedCopyFailure = nil
      XCTAssertNil(scan(coordinator, expected: .unavailable),
        "A terminal Root64 failure must not permit an in-process retry")
      onMain {
        XCTAssertEqual(
          coordinator.classifyInventory(IOSVaultInventoryObservation(.locked)).failure,
          .unavailable)
      }
    }

    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations())
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let expired = expectation(description: "expired approval rejected")
    onMain {
      coordinator.finishSigning(
        binding: VaultNativeBinding(), deadline: IOSMonotonicClock.now() - 1
      ) { result in
        XCTAssertEqual(result.failure, .expired)
        expired.fulfill()
      }
    }
    wait(for: [expired], timeout: 8)
    let owner = scan(coordinator)
    XCTAssertNotNil(owner)
    XCTAssertTrue(owner?.close() ?? false)
  }

  func testGenericNativeRejectionAfterValidProtectedReadIsNeverCustodyCorruption() {
    let sessions = FaultVaultSessions()
    let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
    do { fixture = try actualMultiWalletCoordinator(sessions: sessions) }
    catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); return }
    let (coordinator, _, directory) = fixture
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    sessions.phraseWriteOverride = { _ in 1 }
    XCTAssertNil(revealPhrase(coordinator, expected: .native))
    XCTAssertEqual(sessions.phraseWrites, 1)
    var finishes = 0
    sessions.finishOverride = {
      finishes += 1
      return VaultNativeFinishResult(status: 1, response: VaultMobileBuffer(data: nil, len: 0))
    }
    let reviewed = reviewedSigningOperation()
    let done = expectation(description: "generic rejection remains operation local")
    onMain { coordinator.finishSigning(binding: reviewed.binding, deadline: reviewed.deadline) {
      XCTAssertEqual($0.failure, .native); done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(finishes, 1)
    XCTAssertFalse(coordinator.hasCleanupFault)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertEqual(export(coordinator), currentAccountPairingDisplayFixture())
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
    XCTAssertEqual(keychain.readPolicies.count, setupReads + 1,
      "The first target activation must use the real protected Root64")

    switchNetwork(.mainnet)
    XCTAssertEqual(IOSVaultNetwork.selected, .mainnet)
    XCTAssertEqual(keychain.readPolicies.count, setupReads + 1,
      "Returning to the cached Mainnet identity must not reread Root64")
    XCTAssertEqual(try? selectedBinding(), mainnetBinding)

    XCTAssertNotNil(revealPhrase(coordinator))
    closePhrase(coordinator)
    XCTAssertEqual(sessions.phraseWrites, 1)
    XCTAssertEqual(keychain.readPolicies.count, setupReads + 3,
      "An ordinary protected read must remain valid after the cached return")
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
    XCTAssertEqual(binding.withUnsafeBytes {
      vault_network_bind_current($0.bindMemory(to: UInt8.self).baseAddress, $0.count)
    }, 0)
    let target: IOSVaultNetwork = IOSVaultNetwork.selected == .mainnet ? .testnet : .mainnet
    let begun = binding.withUnsafeBytes {
      vault_network_switch_begin(
        target.rawValue, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
    }
    XCTAssertEqual(begun.status, 0)
    let token = withUnsafeBytes(of: begun.token) { Data($0) }
    XCTAssertThrowsError(try store.selectionSession()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
    }
    XCTAssertEqual(try store.selectedBinding(networkToken: token), binding)
    XCTAssertEqual(vault_network_switch_cancel(begun.token), 0)
    XCTAssertThrowsError(try store.selectedBinding(networkToken: token)) {
      XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
    }
  }

  func testNativeAddressStatusOneDoesNotClassifyValidCustodyAsCorrupt() {
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations())
    onMain { coordinator.didBecomeActive() }; create(coordinator)
    XCTAssertEqual(export(coordinator), currentAccountPairingDisplayFixture())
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

  func testTransientInactiveDuringRootReadDefersApprovalUntilForeground() {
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
    let reviewed = reviewedSigningOperation()
    let setupReads = keychain.readPolicies.count
    let reading = expectation(description: "approval protected copy pending")
    let approved = expectation(description: "approval resumes after foreground")
    let resume = DispatchSemaphore(value: 0)
    defer { resume.signal(); awaitCleanup(coordinator) }
    let copyLock = NSLock()
    var copyCount = 0
    keychain.onCopy = {
      copyLock.lock()
      copyCount += 1
      let isInitialRead = copyCount == 1
      copyLock.unlock()
      if isInitialRead {
        reading.fulfill()
        _ = resume.wait(timeout: .now() + 8)
      }
    }
    var approvals = 0
    onMain {
      coordinator.finishSigning(binding: reviewed.binding, deadline: reviewed.deadline) { result in
        XCTAssertNil(result.failure)
        approvals += 1
        approved.fulfill()
      }
    }
    wait(for: [reading], timeout: 8)
    onMain { coordinator.willResignActive(allowIdleReset: false) }
    resume.signal()
    let stayedPending = expectation(description: "inactive approval remains pending")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { stayedPending.fulfill() }
    wait(for: [stayedPending], timeout: 1)
    XCTAssertEqual(approvals, 0)
    onMain { coordinator.didBecomeActive() }
    wait(for: [approved], timeout: 8)
    XCTAssertEqual(approvals, 1)
    XCTAssertEqual(sessions.signingFinishes, 1)
    XCTAssertEqual(keychain.readPolicies.count, setupReads + 2)
    XCTAssertEqual(sessions.beginResults, [0],
      "Transient inactivity must not admit a replacement signing lease")
    XCTAssertTrue(coordinator.isBusy)
    awaitCleanup(coordinator)
    XCTAssertFalse(coordinator.hasCleanupFault)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testBackgroundCancelsCopyAndLateCallbackPreservesReplacement() {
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
    let reviewed = reviewedSigningOperation()
    let setupReads = keychain.readPolicies.count
    let reading = expectation(description: "approval copy pending before background")
    let cancelledDone = expectation(description: "late C2 result observes background cancellation")
    let resume = DispatchSemaphore(value: 0)
    defer { resume.signal() }
    keychain.onCopy = {
      reading.fulfill()
      _ = resume.wait(timeout: .now() + 8)
    }
    var cancelled = 0
    onMain {
      coordinator.finishSigning(binding: reviewed.binding, deadline: reviewed.deadline) { result in
        XCTAssertEqual(result.failure, .cancelled)
        cancelled += 1
        cancelledDone.fulfill()
      }
    }
    wait(for: [reading], timeout: 8)
    onMain {
      coordinator.didEnterBackground(allowIdleReset: false)
      coordinator.didBecomeActive()
      XCTAssertTrue(coordinator.isBusy,
        "The admitted lease remains busy until the late C2 grant is drained")
    }
    XCTAssertEqual(cancelled, 0)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertEqual(sessions.beginResults, [0])
    keychain.onCopy = nil
    resume.signal()
    wait(for: [cancelledDone], timeout: 8)
    XCTAssertEqual(cancelled, 1)
    XCTAssertTrue(sessions.renderedResponses.isEmpty)
    XCTAssertEqual(sessions.signingFinishes, 0)
    XCTAssertEqual(sessions.signingRollbacks, 0,
      "Lifecycle retirement aborts the admitted lease instead of restoring its review")
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertFalse(coordinator.hasCleanupFault)
    let staleReads = keychain.readPolicies.count
    let stale = expectation(description: "background-retired review cannot sign again")
    onMain {
      coordinator.finishSigning(binding: reviewed.binding, deadline: reviewed.deadline) { result in
        XCTAssertEqual(result.failure, .native)
        stale.fulfill()
      }
    }
    wait(for: [stale], timeout: 8)
    XCTAssertEqual(keychain.readPolicies.count, staleReads,
      "A retired review cannot reach selected authorization or protected payload read")
    XCTAssertEqual(sessions.signingFinishes, 0)

    let replacement = reviewedSigningOperation()
    let replaced = expectation(description: "fresh replacement review signs after the old grant drains")
    onMain {
      coordinator.finishSigning(binding: replacement.binding, deadline: replacement.deadline) { result in
        XCTAssertNil(result.failure)
        replaced.fulfill()
      }
    }
    wait(for: [replaced], timeout: 8)
    XCTAssertEqual(sessions.beginResults, [0, 2, 0])
    XCTAssertEqual(sessions.signingFinishes, 1)
    awaitCleanup(coordinator)
    XCTAssertEqual(export(coordinator), currentAccountPairingDisplayFixture())
    XCTAssertEqual(cancelled, 1)
    XCTAssertEqual(keychain.readPolicies.count, setupReads + 3)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testActualNativeSigningRetainsResponseUntilExplicitDiscard() {
    let sessions = FaultVaultSessions()
    let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
    do { fixture = try actualMultiWalletCoordinator(sessions: sessions) }
    catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); return }
    let (coordinator, _, directory) = fixture
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let reviewed = reviewedSigningOperation()
    let binding = reviewed.binding
    let done = expectation(description: "actual Rust signing")
    onMain {
      coordinator.finishSigning(binding: binding, deadline: reviewed.deadline) { result in
        XCTAssertNil(result.failure)
        done.fulfill()
      }
    }
    wait(for: [done], timeout: 8)
    XCTAssertTrue(coordinator.isBusy)
    XCTAssertEqual(vault_custody_begin_review_scan().status, 4)
    let response = render(coordinator)!
    XCTAssertEqual(sessions.renderedResponses.count, 1)
    let attachment = XCTAttachment(data: sessions.renderedResponses.first!, uniformTypeIdentifier: "public.data")
    attachment.name = "native-vault-signing-response.cbor"
    attachment.lifetime = .keepAlways
    add(attachment)
    discard(coordinator)
    XCTAssertNil(response.withBytes { $0.count })
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertFalse(coordinator.isBusy)
    let replacement = vault_custody_begin_review_scan()
    XCTAssertEqual(replacement.status, 0)
    XCTAssertEqual(vault_native_cancel_handle(replacement.handle), 0)
  }

  func testWrongSigningHandlePreservesCurrentReviewWithoutReadOrReset() {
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
    let setupReads = keychain.readPolicies.count
    let reviewed = reviewedSigningOperation()
    let binding = reviewed.binding
    var wrong = binding
    withUnsafeMutableBytes(of: &wrong.handle.bytes) { $0[0] ^= 1 }
    onMain {
      coordinator.finishSigning(binding: wrong, deadline: reviewed.deadline) {
        XCTAssertEqual($0.failure, .native)
      }
    }
    XCTAssertEqual(keychain.readPolicies.count, setupReads)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertFalse(coordinator.hasCleanupFault)
    let handle = withUnsafeBytes(of: binding.handle.bytes) { Data($0).hex }
    XCTAssertEqual(nativeJSON(["op": "review", "handle": handle])["ok"] as? Bool, true)
    let done = expectation(description: "unrelated review remains signable")
    onMain {
      coordinator.finishSigning(binding: binding, deadline: reviewed.deadline) {
        XCTAssertNil($0.failure)
        done.fulfill()
      }
    }
    wait(for: [done], timeout: 8)
    discard(coordinator)
  }

  func testNativeOnlyResponseConversionRetainsOneDisplayAndNeverReSigns() {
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
    let setupReads = keychain.readPolicies.count
    signReady(coordinator)
    let display = render(coordinator)!
    let value = display.withBytes { try! JSONSerialization.jsonObject(with: Data(buffer: $0)) as! [String: Any] }!
    XCTAssertEqual(value["kind"] as? String, "signingResponse")
    XCTAssertEqual(sessions.renderedResponses.count, 1)
    XCTAssertEqual(keychain.readPolicies.count, setupReads + 2)
    XCTAssertTrue(keychain.readPolicies.suffix(2).allSatisfy {
      $0.hasAuthenticationContext && $0.noninteractive && !$0.hasAccessControl
    })
    onMain {
      XCTAssertTrue(coordinator.isBusy)
      coordinator.renderSigningResponse { XCTAssertEqual($0.failure, .busy) }
      coordinator.finishSigning(binding: VaultNativeBinding(), deadline: IOSMonotonicClock.now() + 120) {
        XCTAssertEqual($0.failure, .busy)
      }
    }
    discard(coordinator)
    XCTAssertNil(display.withBytes { $0.count })
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertEqual(sessions.begins, 1)
  }

  func testApprovalParserRejectsNoncanonicalVersionIdentityAndBindings() {
    let source: [String: Any] = ["version": 1, "id": String(repeating: "ab", count: 32), "handle": String(repeating: "cd", count: 32),
      "requestDigest": String(repeating: "01", count: 32), "reviewHash": String(repeating: "02", count: 32), "effectHash": String(repeating: "03", count: 32)]
    let approval = IOSVaultReviewApproval.parse(source)!
    approval.close()
    XCTAssertNil(approval.binding.withBinding { _ in true })
    for (key, value) in [("version", true), ("version", 1.0), ("id", String(repeating: "AB", count: 32)),
                         ("handle", String(repeating: "x", count: 64)), ("requestDigest", "a"),
                         ("reviewHash", String(repeating: "a", count: 64) + "\n"), ("effectHash", String(repeating: "AB", count: 32)), ("extra", true)] as [(String, Any)] {
      var candidate = source; candidate[key] = value
      XCTAssertNil(IOSVaultReviewApproval.parse(candidate))
    }
    var missing = source; missing.removeValue(forKey: "effectHash")
    XCTAssertNil(IOSVaultReviewApproval.parse(missing))
  }

  func testTransactionApprovalUsesTheStoredOrdinaryOrMultipleOwnerProfileOnly() {
    let admittedProfiles: [IOSVaultReviewProfile] = IOSVaultNetwork.selected == .mainnet
      ? [.ordinary] : [.ordinary, .multipleRecipientV1]
    for profile in admittedProfiles {
      let sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
        testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      let registry = IOSCameraAdmissionRegistry()
      let owner = reviewOwner(coordinator, registry: registry, sessions: sessions)
      onMain { coordinator.didBecomeActive() }
      create(coordinator)
      let id = String(repeating: "ab", count: 32)
      let handle = startReview(owner, id: id, profile: profile)!
      let fields: [String: Any] = ["version": 1, "id": id, "handle": handle,
        "requestDigest": String(repeating: "01", count: 32),
        "reviewHash": String(repeating: "02", count: 32),
        "effectHash": String(repeating: "03", count: 32)]

      onMain {
        XCTAssertNil(owner.parseTransactionApproval(
          fields.merging(["handle": String(repeating: "ee", count: 32)]) { _, replacement in replacement }
        ))
        XCTAssertNil(owner.parseTransactionApproval(
          fields.merging(["reviewHash": String(repeating: "f", count: 63)]) { _, replacement in replacement }
        ))
        let changedHash = owner.parseTransactionApproval(
          fields.merging(["reviewHash": String(repeating: "ee", count: 32)]) { _, replacement in replacement }
        )!
        XCTAssertEqual(changedHash.binding.profile, profile)
        changedHash.close()
      }

      let stale = expectation(description: "stored profile keeps stale id in the approval guard")
      onMain {
        let approval = owner.parseTransactionApproval(
          fields.merging(["id": String(repeating: "ee", count: 32)]) { _, replacement in replacement }
        )!
        XCTAssertEqual(approval.binding.profile, profile)
        owner.approve(approval) { XCTAssertEqual($0.failure, .cancelled); stale.fulfill() }
      }
      wait(for: [stale], timeout: 8)

      let current = expectation(description: "stored profile reaches the current owner guard")
      onMain {
        let approval = owner.parseTransactionApproval(fields)!
        XCTAssertEqual(approval.binding.profile, profile)
        owner.approve(approval) { XCTAssertEqual($0.failure, .busy); current.fulfill() }
      }
      wait(for: [current], timeout: 8)
      onMain { XCTAssertTrue(owner.cancel(id: id)) }
      acknowledgeReview(owner, id: id)
    }

    if IOSVaultNetwork.selected == .testnet {
      let sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
        testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      let registry = IOSCameraAdmissionRegistry()
      let owner = reviewOwner(coordinator, registry: registry, sessions: sessions)
      onMain { coordinator.didBecomeActive() }
      create(coordinator)
      let id = String(repeating: "ab", count: 32)
      let handle = startReview(owner, id: id, profile: .independentTransactionBatchV1)!
      let generic: [String: Any] = ["version": 1, "id": id, "handle": handle,
        "requestDigest": String(repeating: "01", count: 32),
        "reviewHash": String(repeating: "02", count: 32),
        "effectHash": String(repeating: "03", count: 32)]
      onMain {
        XCTAssertNil(owner.parseTransactionApproval(generic))
        XCTAssertTrue(owner.cancel(id: id))
      }
      acknowledgeReview(owner, id: id)
    }
  }

  func testStaleApprovalPreservesReviewAndEveryCurrentBindingMismatchPreventsRead() {
    for field in ["id", "handle", "requestDigest", "reviewHash", "effectHash"] {
      let keychain = SyntheticVaultKeychain()
      let sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      let registry = IOSCameraAdmissionRegistry()
      let owner = reviewOwner(coordinator, registry: registry, sessions: sessions)
      onMain { coordinator.didBecomeActive() }
      create(coordinator)
      guard let fields = completedReview(owner, registry: registry) else { return }
      var changed = fields; changed[field] = String(repeating: "ee", count: 32)
      let completed = expectation(description: "incorrect approval never accesses key")
      onMain { owner.approve(IOSVaultReviewApproval.parse(changed)!) {
        XCTAssertEqual($0.failure, field == "id" || field == "handle" ? .cancelled : .native); completed.fulfill()
      } }
      wait(for: [completed], timeout: 8)
      XCTAssertEqual(keychain.readPolicies.count, 0)
      XCTAssertEqual(sessions.begins, 0)
      if field == "id" || field == "handle" { onMain { XCTAssertTrue(owner.cancel(id: fields["id"] as! String)) } }
      acknowledgeReview(owner, id: fields["id"] as! String)
      XCTAssertEqual(sessions.resets, 0)
    }
  }

  func testNativeApprovalUsesSelectedAndPayloadReadsOneResponseAndDistinctHiddenAck() {
    let sessions = FaultVaultSessions()
    let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
    do { fixture = try actualMultiWalletCoordinator(sessions: sessions) }
    catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); return }
    let (coordinator, keychain, directory) = fixture
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    let registry = IOSCameraAdmissionRegistry()
    let owner = reviewOwner(coordinator, registry: registry, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    let setupReads = keychain.readPolicies.count
    guard let fields = completedReview(owner, registry: registry) else { return }
    XCTAssertEqual(keychain.readPolicies.count, setupReads)
    let ready = expectation(description: "approved exact native request becomes QR display")
    var display: IOSVaultDisplayBuffer?
    var callbacks = 0
    onMain {
      XCTAssertNil(owner.responseLifetime(id: fields["id"] as! String))
      XCTAssertNil(owner.responseLifetime(id: String(repeating: "ff", count: 32)))
      owner.approve(IOSVaultReviewApproval.parse(fields)!) { result in
        XCTAssertNil(result.failure); display = try? result.get(); callbacks += 1; ready.fulfill()
      }
      owner.approve(IOSVaultReviewApproval.parse(fields)!) { XCTAssertEqual($0.failure, .busy) }
    }
    wait(for: [ready], timeout: 8)
    XCTAssertEqual(keychain.readPolicies.count, setupReads + 2)
    XCTAssertEqual(sessions.beginResults, [0])
    XCTAssertEqual(sessions.begins, 1)
    XCTAssertEqual(sessions.renderedResponses.count, 1)
    onMain {
      XCTAssertNotNil(owner.responseLifetime(id: fields["id"] as! String))
      XCTAssertNil(owner.responseLifetime(id: String(repeating: "ff", count: 32)))
      owner.approve(IOSVaultReviewApproval.parse(fields)!) { XCTAssertEqual($0.failure, .busy) }
      owner.acknowledgeHidden(id: fields["id"] as! String) { XCTAssertEqual($0.failure, .busy) }
      XCTAssertTrue(owner.cancel(id: fields["id"] as! String))
      XCTAssertNil(owner.responseLifetime(id: fields["id"] as! String))
      XCTAssertNil(display?.withBytes { $0.count })
      XCTAssertTrue(owner.hasOwner)
    }
    acknowledgeReview(owner, id: fields["id"] as! String)
    XCTAssertFalse(owner.hasOwner)
    XCTAssertEqual(callbacks, 1)
    XCTAssertEqual(sessions.resets, 0)
    let attachment = XCTAttachment(data: sessions.renderedResponses.first!, uniformTypeIdentifier: "public.data")
    attachment.name = "native-approved-signing-response.cbor"; attachment.lifetime = .keepAlways; add(attachment)
  }

  func testApprovalInactiveDuringRootReadAlwaysRetiresAndDrainsOwner() {
    for background in [false, true] {
      let sessions = FaultVaultSessions()
      let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
      do { fixture = try actualMultiWalletCoordinator(sessions: sessions) }
      catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); return }
      let (coordinator, keychain, directory) = fixture
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      let registry = IOSCameraAdmissionRegistry()
      var foreground = true
      let owner = reviewOwner(coordinator, registry: registry, sessions: sessions, foreground: { foreground })
      onMain { coordinator.didBecomeActive() }
      guard let fields = completedReview(owner, registry: registry) else { return }
      let entered = expectation(description: "fresh protected read awaits authentication")
      let resume = DispatchSemaphore(value: 0)
      keychain.onCopy = { entered.fulfill(); _ = resume.wait(timeout: .now() + 8) }
      let completed = expectation(description: "approval completes once")
      onMain { owner.approve(IOSVaultReviewApproval.parse(fields)!) {
        XCTAssertEqual($0.failure, .cancelled); completed.fulfill()
      } }
      wait(for: [entered], timeout: 8)
      onMain {
        foreground = false
        coordinator.willResignActive(allowIdleReset: false)
        owner.interrupt()
        XCTAssertTrue(owner.hasOwner)
        XCTAssertTrue(sessions.renderedResponses.isEmpty)
        if background {
          owner.interrupt()
          coordinator.didEnterBackground(allowIdleReset: false)
        }
      }
      keychain.onCopy = nil
      resume.signal()
      onMain { foreground = true; coordinator.didBecomeActive() }
      wait(for: [completed], timeout: 8)
      acknowledgeReview(owner, id: fields["id"] as! String)
      XCTAssertEqual(sessions.renderedResponses.count, 0)
      XCTAssertFalse(owner.hasCleanupFault)
      XCTAssertEqual(sessions.resets, 0)
    }
  }

  func testApprovalOriginalDeadlineBoundsAuthenticationAndResponseConversion() {
    let original = vault_qr_lifetime_policy()
    XCTAssertEqual(original.status, 0)
    defer { XCTAssertEqual(vault_qr_lifetime_policy_set(original.lifetime_kind).status, 0) }
    XCTAssertEqual(vault_qr_lifetime_policy_set(IOSQrLifetime.timedTag).status, 0)
    for point in 0...2 {
      let clock = VaultTestClock()
      let sessions = FaultVaultSessions()
      let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
      do { fixture = try actualMultiWalletCoordinator(sessions: sessions, now: clock.now) }
      catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); continue }
      let (coordinator, keychain, directory) = fixture
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      let registry = IOSCameraAdmissionRegistry()
      let owner = reviewOwner(coordinator, registry: registry, sessions: sessions, now: clock.now)
      onMain { coordinator.didBecomeActive() }
      guard let fields = completedReview(owner, registry: registry) else { return }
      if point == 0 { clock.set(220) }
      if point == 1 { keychain.onCopy = { clock.set(220) } }
      if point == 2 { sessions.afterRender = { clock.set(220) } }
      let done = expectation(description: "original approval deadline cannot renew")
      onMain { owner.approve(IOSVaultReviewApproval.parse(fields)!) {
        XCTAssertEqual($0.failure, .expired,
          "point \(point), reads \(keychain.readPolicies.count), busy \(coordinator.isBusy)")
        done.fulfill()
      } }
      wait(for: [done], timeout: 8)
      XCTAssertFalse(coordinator.isBusy)
      acknowledgeReview(owner, id: fields["id"] as! String)
      XCTAssertEqual(sessions.begins, point == 0 ? 0 : 1)
      XCTAssertEqual(sessions.resets, 0)
    }
  }

  func testEmptyOrOversizedNativeSigningResponseCannotPublishReadiness() {
    for oversized in [false, true] {
      let sessions = FaultVaultSessions()
      let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
      do { fixture = try actualMultiWalletCoordinator(sessions: sessions) }
      catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); continue }
      let (coordinator, _, directory) = fixture
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
      sessions.finishOverride = {
        let buffer = oversized ? vault_custody_dictionary().response : VaultMobileBuffer(data: nil, len: 0)
        if oversized { XCTAssertGreaterThan(buffer.len, 1536) }
        return VaultNativeFinishResult(status: 0, response: buffer)
      }
      let reviewed = reviewedSigningOperation()
      let rejected = expectation(description: "invalid response shape cannot signal readiness")
      onMain { coordinator.finishSigning(binding: reviewed.binding, deadline: reviewed.deadline) {
        XCTAssertEqual($0.failure, .native); rejected.fulfill()
      } }
      wait(for: [rejected], timeout: 8)
      XCTAssertTrue(sessions.renderedResponses.isEmpty)
      XCTAssertFalse(coordinator.isBusy)
      XCTAssertFalse(coordinator.hasCleanupFault)
      XCTAssertEqual(sessions.resets, 0)
      let replacement = vault_custody_create()
      XCTAssertEqual(replacement.status, 0)
      XCTAssertEqual(vault_custody_abort(replacement.lease), 0)
    }
  }

  func testMalformedNativeDisplayAllocationCannotPublishOrRetainLease() {
    for nonemptyFailure in [false, true] {
      let sessions = FaultVaultSessions()
      let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
      do { fixture = try actualMultiWalletCoordinator(sessions: sessions) }
      catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); continue }
      let (coordinator, _, directory) = fixture
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
      signReady(coordinator)
      XCTAssertEqual(sessions.beginResults, [0])
      sessions.renderOverride = {
        let buffer = nonemptyFailure ? vault_custody_dictionary().response : VaultMobileBuffer(data: nil, len: 0)
        return VaultNativeDisplayResult(
          status: nonemptyFailure ? 9 : 0, display: buffer,
          lifetime_kind: nonemptyFailure ? 0 : IOSQrLifetime.untimedTag,
          remaining_ms: 0)
      }
      XCTAssertNil(render(coordinator, expected: .native))
      XCTAssertFalse(coordinator.isBusy)
      XCTAssertFalse(coordinator.hasCleanupFault)
      XCTAssertEqual(sessions.resets, 0)
      let replacement = vault_custody_create()
      XCTAssertEqual(replacement.status, 0)
      XCTAssertEqual(vault_custody_abort(replacement.lease), 0)
    }
  }

  func testCancellationDuringConversionAndAfterNativeCommitWithholdsLateDisplay() {
    for afterCommit in [false, true] {
      let sessions = FaultVaultSessions()
      let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
      do { fixture = try actualMultiWalletCoordinator(sessions: sessions) }
      catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); continue }
      let (coordinator, _, directory) = fixture
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
      signReady(coordinator)
      XCTAssertEqual(sessions.beginResults, [0])
      let entered = expectation(description: "response conversion worker paused")
      let resume = DispatchSemaphore(value: 0)
      defer { resume.signal(); awaitCleanup(coordinator) }
      let barrier = { entered.fulfill(); _ = resume.wait(timeout: .now() + 8) }
      if afterCommit { sessions.afterRender = barrier } else { sessions.beforeRender = barrier }
      let terminal = expectation(description: "late display cannot publish")
      var callbacks = 0
      onMain { coordinator.renderSigningResponse {
        XCTAssertEqual($0.failure, .cancelled)
        callbacks += 1
        terminal.fulfill()
      } }
      wait(for: [entered], timeout: 8)
      let clean = expectation(description: "cleanup waits for conversion worker")
      var cleaned = false
      let started = IOSMonotonicClock.now()
      onMain {
        coordinator.cancel { XCTAssertNil($0.failure); cleaned = true; clean.fulfill() }
        XCTAssertTrue(coordinator.isBusy)
        coordinator.exportAccount(id: Self.accountRevealId) { XCTAssertEqual($0.failure, .busy) }
        coordinator.renderSigningResponse { XCTAssertEqual($0.failure, .busy) }
      }
      XCTAssertLessThan(IOSMonotonicClock.now() - started, 1)
      XCTAssertFalse(cleaned)
      resume.signal()
      wait(for: [terminal, clean], timeout: 8)
      XCTAssertEqual(callbacks, 1)
      XCTAssertFalse(coordinator.isBusy)
      XCTAssertFalse(coordinator.hasCleanupFault)
      XCTAssertEqual(sessions.resets, 0)
      XCTAssertEqual(sessions.begins, 1)
      let replacement = vault_custody_create()
      XCTAssertEqual(replacement.status, 0)
      XCTAssertEqual(vault_custody_abort(replacement.lease), 0)
    }
  }

  func testOriginalDeadlineDuringResponseConversionWithholdsOutputWithoutUiTimer() {
    for afterCommit in [false, true] {
      let sessions = FaultVaultSessions()
      let clock = VaultTestClock()
      let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
      do { fixture = try actualMultiWalletCoordinator(sessions: sessions, now: clock.now) }
      catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); continue }
      let (coordinator, _, directory) = fixture
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
      signReady(coordinator, deadline: 150)
      if afterCommit { sessions.afterRender = { clock.set(150) } }
      else { sessions.beforeRender = { clock.set(150) } }
      XCTAssertNil(render(coordinator, expected: .expired))
      XCTAssertFalse(coordinator.isBusy)
      XCTAssertFalse(coordinator.hasCleanupFault)
      XCTAssertEqual(sessions.resets, 0)
      XCTAssertEqual(sessions.begins, 1)
    }
  }

  func testConversionFailureUsesExactAbsentLeaseProofAndNeverGlobalReset() {
    for status in [UInt32(0), 5, 6, 9, 77] {
      let sessions = FaultVaultSessions()
      let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
      do { fixture = try actualMultiWalletCoordinator(sessions: sessions) }
      catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); continue }
      let (coordinator, _, directory) = fixture
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
      signReady(coordinator)
      sessions.renderFailure = 9
      sessions.abortAfterRender = status != 0
      sessions.abortStatus = status == 0 ? nil : status
      let unknown = ![UInt32(0), 5, 6].contains(status)
      XCTAssertNil(render(coordinator, expected: unknown ? .storage : .native))
      XCTAssertEqual(coordinator.hasCleanupFault, unknown)
      XCTAssertFalse(coordinator.isBusy)
      XCTAssertEqual(sessions.resets, 0)
      XCTAssertEqual(sessions.begins, 1)
    }
  }

  func testResponsePublicationCanReentrantlyCancelWithoutRetainingDisplay() {
    let sessions = FaultVaultSessions()
    let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
    do { fixture = try actualMultiWalletCoordinator(sessions: sessions) }
    catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); return }
    let (coordinator, _, directory) = fixture
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    signReady(coordinator)
    let delivered = expectation(description: "display callback runs once")
    let cleaned = expectation(description: "reentrant cancel drains")
    var display: IOSVaultDisplayBuffer?
    var callbacks = 0
    onMain { coordinator.renderSigningResponse {
      XCTAssertNil($0.failure)
      display = try? $0.get()
      callbacks += 1
      coordinator.cancel { XCTAssertNil($0.failure); cleaned.fulfill() }
      XCTAssertNil(display?.withBytes { $0.count })
      delivered.fulfill()
    } }
    wait(for: [delivered, cleaned], timeout: 8)
    XCTAssertEqual(callbacks, 1)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testInvalidSigningDeadlinesCannotBeginOrRetrieve() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let clock = VaultTestClock()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions)
    onMain {
      coordinator.didBecomeActive()
      let deadlines: [TimeInterval] = [99, 100, 220.01, .infinity, -.infinity, .nan]
      for deadline in deadlines {
        coordinator.finishSigning(binding: VaultNativeBinding(), deadline: deadline) {
          XCTAssertEqual($0.failure, .expired)
        }
      }
    }
    XCTAssertEqual(sessions.begins, 0)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertTrue(keychain.contexts.isEmpty)
    XCTAssertFalse(coordinator.isBusy)
  }

  func testSigningOriginalDeadlineExpiresDuringProtectedReadWithoutUiTimer() {
    let sessions = FaultVaultSessions()
    let clock = VaultTestClock()
    let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
    do { fixture = try actualMultiWalletCoordinator(sessions: sessions, now: clock.now) }
    catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); return }
    let (coordinator, keychain, directory) = fixture
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let setupReads = keychain.readPolicies.count
    var reads = 0
    keychain.onCopy = {
      reads += 1
      if reads == 2 { clock.set(220) }
    }
    let reviewed = reviewedSigningOperation()
    let done = expectation(description: "late protected read cannot sign")
    onMain {
      coordinator.finishSigning(binding: reviewed.binding, deadline: 220) {
        XCTAssertEqual($0.failure, .expired)
        done.fulfill()
      }
    }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(keychain.readPolicies.count, setupReads + 2)
    XCTAssertFalse(coordinator.isBusy)
    let draft = vault_custody_create()
    XCTAssertEqual(draft.status, 0)
    XCTAssertEqual(vault_custody_abort(draft.lease), 0)
  }

  func testKnownBeginRejectionsNeverResetButUnknownStatusBlocksCustody() {
    let rejections: [(UInt32, IOSVaultFailure)] = [(1, .invalidInput), (2, .native), (3, .bindingMismatch),
      (4, .busy), (5, .expired), (7, .unavailable), (9, .storage), (100, .storage)]
    for (status, expected) in rejections {
      let keychain = SyntheticVaultKeychain()
      let sessions = FaultVaultSessions()
      sessions.beginStatus = status
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      onMain {
        coordinator.didBecomeActive()
        coordinator.finishSigning(binding: VaultNativeBinding(), deadline: IOSMonotonicClock.now() + 120) {
          XCTAssertEqual($0.failure, expected)
        }
      }
      XCTAssertEqual(sessions.resets, 0)
      XCTAssertTrue(keychain.contexts.isEmpty)
      XCTAssertEqual(coordinator.hasCleanupFault, expected == .storage)
      if expected == .storage {
        onMain { coordinator.exportAccount(id: Self.accountRevealId) { XCTAssertEqual($0.failure, .storage) } }
      }
    }
  }

  func testMalformedBeginStatusTokenPairsBlockBeforeProtectedRetrieval() {
    let statuses: [UInt32] = [0, 1, 2, 3, 4, 5, 7]
    for status in statuses {
      let sessions = FaultVaultSessions()
      let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
      do { fixture = try actualMultiWalletCoordinator(sessions: sessions) }
      catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); continue }
      let (coordinator, keychain, directory) = fixture
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      sessions.beginStatus = status
      sessions.beginHasToken = status != 0
      let setupReads = keychain.readPolicies.count
      onMain {
        coordinator.didBecomeActive()
        coordinator.finishSigning(binding: VaultNativeBinding(), deadline: IOSMonotonicClock.now() + 120) {
          XCTAssertEqual($0.failure, .storage)
        }
        coordinator.exportAccount(id: Self.accountRevealId) { XCTAssertEqual($0.failure, .storage) }
      }
      XCTAssertEqual(sessions.resets, 0)
      XCTAssertEqual(keychain.readPolicies.count, setupReads)
      XCTAssertTrue(coordinator.hasCleanupFault)
      XCTAssertFalse(coordinator.isBusy)
    }
  }

  func testNativeRecoveryControlsRestoreExportAndSignTheOriginalRequest() throws {
    let sessions = FaultVaultSessions()
    let (store, _, directory) = try actualMultiWalletStore(installWallet: false)
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      sessions: sessions, testMultiWallet: store)
    let done = expectation(description: "native restore controls protect the fixture")
    let shown = expectation(description: "native recovery presented")
    var ui: NativeRecoveryTestUI?
    var failure: Error?
    onMain {
      coordinator.didBecomeActive()
      let root = try! coordinator.storageGate.reserveOwner()
      weak var presented: IOSRecoveryViewController?
      let committer = IOSMultiWalletRecoveryCommitter(
        store: store, storageOwner: root,
        worker: DispatchQueue(label: "vault-tests-native-restore-root64"),
        presentPIN: { purpose, feedback, completion in
          guard let recovery = presented, recovery.presentedViewController == nil else {
            throw IOSVaultFailure.inactive
          }
          let keypad = IOSWalletPINViewController(
            purpose: purpose, feedback: feedback, completion: completion)
          keypad.testPhaseChanged = { [weak keypad] nextPurpose, _ in
            guard nextPurpose == .confirm, let keypad else { return }
            for digit in 1...6 {
              let key = NativeRecoveryTestUI.descendants(keypad.view).compactMap { $0 as? UIButton }
                .first { $0.title(for: .normal) == String(digit) }
              XCTAssertNotNil(key)
              key?.sendActions(for: .touchUpInside)
            }
          }
          recovery.present(keypad, animated: false) {
            // Fixed public fixture PIN, through the real native controls only.
            for digit in 1...6 {
              let key = NativeRecoveryTestUI.descendants(keypad.view).compactMap { $0 as? UIButton }
                .first { $0.title(for: .normal) == String(digit) }
              XCTAssertNotNil(key)
              key?.sendActions(for: .touchUpInside)
            }
          }
          return keypad
        })
      let controller = IOSRecoveryViewController(testMode: .restore,
        committer: committer, capture: { .safe }) { result in
          XCTAssertNil(result.failure); root.close(); done.fulfill()
        }
      presented = controller
      do {
        ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
      } catch { failure = error; controller.close() }
    }
    defer { onMain { ui?.hide() } }
    if let failure { throw failure }
    wait(for: [shown], timeout: 8)
    onMain {
      do {
        let restore = XCTAttachment(data: ui!.capture(), uniformTypeIdentifier: "public.png")
        restore.name = "native-recovery-restore.png"; restore.lifetime = .keepAlways; add(restore)
        try ui!.restoreAndConfirm()

      } catch { failure = error; ui?.controller.close() }
    }
    if let failure { throw failure }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(export(coordinator), currentAccountPairingDisplayFixture())
    installFixedSelectedReauthorization(on: coordinator, store: store)
    let signed = expectation(description: "restored native vault signs original PCZT")
    let reviewed = reviewedSigningOperation()
    onMain { coordinator.finishSigning(binding: reviewed.binding, deadline: reviewed.deadline) { result in
      XCTAssertNil(result.failure); signed.fulfill()
    } }
    wait(for: [signed], timeout: 8)
    let handle = render(coordinator)
    XCTAssertEqual(sessions.renderedResponses.count, 1)
    let response = try XCTUnwrap(sessions.renderedResponses.first)
    let attachment = XCTAttachment(data: response, uniformTypeIdentifier: "public.data")
    attachment.name = "native-recovery-signing-response.cbor"; attachment.lifetime = .keepAlways; add(attachment)
    discard(coordinator)
    XCTAssertNil(handle?.withBytes { $0.count })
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

  func testAccountExportDoesNotResetAnExistingGenericReview() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let existing = reviewedBinding()
    XCTAssertNil(export(coordinator, expected: .busy))
    XCTAssertEqual(sessions.pairingExportBegins.count, 1)
    XCTAssertEqual(sessions.pairingExports, 0)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertEqual(vault_native_cancel_handle(existing.handle), 0)
  }

  func testCompletedInactiveCleanupIsNotRepeatedByBackgroundOrDuplicateCallbacks() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let delivered = expectation(description: "account reveal ready")
    onMain { coordinator.exportAccount(id: Self.accountRevealId) { _ in delivered.fulfill() } }
    wait(for: [delivered], timeout: 8)
    onMain { coordinator.willResignActive() }
    awaitCleanup(coordinator)
    onMain {
      coordinator.didEnterBackground()
      coordinator.didEnterBackground()
      coordinator.willResignActive()
      XCTAssertEqual(sessions.resets, 1)
      coordinator.didBecomeActive()
      coordinator.didEnterBackground()
      XCTAssertEqual(sessions.resets, 2)
    }
  }

  func testFailedRespondedLeaseCleanupErasesRetainedHandleAndLatchesStorageFault() {
    let sessions = FaultVaultSessions()
    let fixture: (IOSVaultCoordinator, SyntheticWalletRootKeychain, URL)
    do { fixture = try actualMultiWalletCoordinator(sessions: sessions) }
    catch { XCTFail("Failed to create actual multi-wallet fixture: \(error)"); return }
    let (coordinator, _, directory) = fixture
    defer {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      try? FileManager.default.removeItem(at: directory)
    }
    onMain { coordinator.didBecomeActive() }
    let done = expectation(description: "native response owned")
    let reviewed = reviewedSigningOperation()
    onMain { coordinator.finishSigning(binding: reviewed.binding, deadline: reviewed.deadline) { result in
      XCTAssertNil(result.failure)
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    let handle = render(coordinator)
    XCTAssertNotNil(handle?.withBytes { $0.count })
    sessions.abortStatus = 9
    sessions.resetSucceeds = false
    discard(coordinator, expected: .storage)
    XCTAssertNil(handle?.withBytes { $0.count })
    XCTAssertTrue(coordinator.hasCleanupFault)
    onMain { coordinator.exportAccount(id: Self.accountRevealId) { XCTAssertEqual($0.failure, .storage) } }
    XCTAssertEqual(sessions.resets, 0)
  }

  func testBackgroundErasesDeliveredViewingKeyHandleWithoutSecondCompletion() {
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations())
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let done = expectation(description: "viewing-key owner delivered once")
    var handle: IOSVaultDisplayBuffer?
    var callbacks = 0
    onMain { coordinator.exportAccount(id: Self.accountRevealId) { result in
      handle = try? result.get().0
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

  func testViewingScanReturnsOnlyNativeHandleAndPreservesOriginalLifetime() {
    let original = vault_qr_lifetime_policy()
    XCTAssertEqual(original.status, 0)
    defer { XCTAssertEqual(vault_qr_lifetime_policy_set(original.lifetime_kind).status, 0) }
    for kind in [IOSQrLifetime.untimedTag, IOSQrLifetime.timedTag] {
      XCTAssertEqual(vault_qr_lifetime_policy_set(kind).status, 0)
      let keychain = SyntheticVaultKeychain()
      let sessions = FaultVaultSessions()
      let clock = VaultTestClock()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions)
      onMain { coordinator.didBecomeActive() }
      create(coordinator, deadline: 400)
      let owner = scan(coordinator)!
      defer { awaitCleanup(coordinator) }
      switch (kind, owner.lifetime) {
      case (IOSQrLifetime.untimedTag, .untimed?): break
      case (IOSQrLifetime.timedTag, .timed(let deadline)?): XCTAssertGreaterThan(deadline, clock.now())
      default: XCTFail("Native review scan must preserve its captured QR policy")
      }
      let captured = owner.lifetime
      XCTAssertEqual(vault_qr_lifetime_policy_set(kind == IOSQrLifetime.untimedTag ? IOSQrLifetime.timedTag : IOSQrLifetime.untimedTag).status, 0)
      XCTAssertEqual(owner.lifetime, captured)
      let handle = owner.copyHandle()!
      XCTAssertEqual(withUnsafeBytes(of: handle.bytes) { $0.count }, 32)
      XCTAssertEqual(vault_native_status(handle), 6)
      XCTAssertTrue(keychain.readPolicies.isEmpty)
      XCTAssertEqual(vault_unified_scan_begin().status, 4)
      XCTAssertEqual(vault_custody_create().status, 4)
      XCTAssertTrue(coordinator.isBusy)
      awaitCleanup(coordinator)
      XCTAssertNil(owner.copyHandle())
      XCTAssertEqual(sessions.cancellations, 1)
      XCTAssertEqual(sessions.cancellationResults, [0])
      XCTAssertEqual(sessions.resets, 0)
      XCTAssertFalse(coordinator.hasCleanupFault)
    }
  }

  func testProtectedScanTransfersExactOwnershipWithoutGlobalReset() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let owner = scan(coordinator)!
    let handle = owner.copyHandle()!
    onMain { coordinator.transferReviewScan(handle: VaultNativeToken()) { XCTAssertEqual($0.failure, .cancelled) } }
    XCTAssertNotNil(owner.copyHandle())
    XCTAssertTrue(coordinator.isBusy)
    let transferred = expectation(description: "viewing owner drained without reset")
    onMain { coordinator.transferReviewScan(handle: handle) { result in
      XCTAssertNil(result.failure)
      transferred.fulfill()
    } }
    wait(for: [transferred], timeout: 8)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertNil(owner.copyHandle())
    XCTAssertEqual(sessions.cancellations, 0)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertEqual(vault_unified_scan_begin().status, 4)
    XCTAssertEqual(vault_native_cancel_handle(handle), 0)
    let replacement = scan(coordinator)!
    let nextHandle = replacement.copyHandle()!
    XCTAssertNotEqual(withUnsafeBytes(of: handle.bytes) { Data($0) }, withUnsafeBytes(of: nextHandle.bytes) { Data($0) })
    XCTAssertEqual(vault_native_cancel_handle(handle), 2)
    XCTAssertNotNil(replacement.copyHandle())
    XCTAssertEqual(vault_custody_create().status, 4)
    awaitCleanup(coordinator)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testViewingScanUsesInstalledIdentityWithoutProtectedKeychainReadOrReset() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let reads = keychain.readPolicies.count
    keychain.copyFailure = errSecAuthFailed
    let owner = scan(coordinator)
    XCTAssertNotNil(owner?.copyHandle())
    XCTAssertEqual(keychain.readPolicies.count, reads)
    awaitCleanup(coordinator)
    XCTAssertNil(owner?.copyHandle())
    XCTAssertEqual(sessions.cancellations, 1)
    XCTAssertEqual(sessions.cancellationResults, [0])
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testBackgroundBeforeScanAdoptionRejectsLateViewingResultUntilDrain() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let reading = expectation(description: "worker paused before native scan adoption")
    let resume = DispatchSemaphore(value: 0)
    var first = true
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions,
      beforeReviewScanAdoption: {
        if first { first = false; reading.fulfill(); _ = resume.wait(timeout: .now() + 8) }
      })
    defer { resume.signal(); awaitCleanup(coordinator) }
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let cancelled = expectation(description: "late viewing result rejected after drain")
    var callbacks = 0
    onMain { coordinator.beginReviewScan() { result in
      XCTAssertEqual(result.failure, .cancelled)
      callbacks += 1
      cancelled.fulfill()
    } }
    wait(for: [reading], timeout: 8)
    XCTAssertTrue(sessions.reviewProfiles.isEmpty)
    onMain {
      // The review route owns the exchange, as in NativeBridge's external-owner path.
      coordinator.didEnterBackground(allowIdleReset: false)
      coordinator.didBecomeActive()
      XCTAssertTrue(coordinator.isBusy)
      coordinator.beginReviewScan() { XCTAssertEqual($0.failure, .busy) }
    }
    XCTAssertEqual(callbacks, 0)
    XCTAssertEqual(sessions.cancellations, 0)
    XCTAssertEqual(sessions.resets, 0)
    resume.signal()
    wait(for: [cancelled], timeout: 8)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertTrue(sessions.reviewProfiles.isEmpty)
    XCTAssertEqual(sessions.cancellations, 0)
    XCTAssertEqual(sessions.resets, 0)
    let replacement = scan(coordinator)!
    XCTAssertNotNil(replacement.copyHandle())
    XCTAssertEqual(callbacks, 1)
    awaitCleanup(coordinator)
    XCTAssertEqual(sessions.cancellationResults, [0])
    XCTAssertEqual(sessions.resets, 0)
  }

  func testBackgroundAfterNativeScanAdoptionCancelsExactHandleBeforeReplacement() {
    let sessions = FaultVaultSessions()
    let derived = expectation(description: "native scan adopted before main delivery")
    let resume = DispatchSemaphore(value: 0)
    var first = true
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions,
      beforeReviewDelivery: {
        if first { first = false; derived.fulfill(); _ = resume.wait(timeout: .now() + 8) }
      })
    defer { resume.signal(); awaitCleanup(coordinator) }
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let cancelled = expectation(description: "exact late scan cleanup acknowledged")
    var callbacks = 0
    onMain { coordinator.beginReviewScan() { result in
      XCTAssertEqual(result.failure, .cancelled)
      callbacks += 1
      cancelled.fulfill()
    } }
    wait(for: [derived], timeout: 8)
    XCTAssertEqual(sessions.reviewProfiles.count, 1)
    XCTAssertEqual(vault_custody_create().status, 4)
    onMain {
      coordinator.didEnterBackground(allowIdleReset: false)
      coordinator.didBecomeActive()
      XCTAssertTrue(coordinator.isBusy)
      coordinator.beginReviewScan() { XCTAssertEqual($0.failure, .busy) }
    }
    XCTAssertEqual(callbacks, 0)
    XCTAssertEqual(sessions.cancellations, 0)
    XCTAssertEqual(sessions.resets, 0)
    resume.signal()
    wait(for: [cancelled], timeout: 8)
    XCTAssertEqual(callbacks, 1)
    XCTAssertEqual(sessions.cancellations, 1)
    XCTAssertEqual(sessions.cancellationResults, [0])
    XCTAssertEqual(sessions.resets, 0)
    let replacement = scan(coordinator)!
    XCTAssertNotNil(replacement.copyHandle())
    XCTAssertEqual(callbacks, 1)
    awaitCleanup(coordinator)
    XCTAssertEqual(sessions.cancellationResults, [0, 0])
    XCTAssertEqual(sessions.resets, 0)
    // With no external owner left, the separate idle background policy may reset.
    onMain {
      XCTAssertFalse(coordinator.isBusy)
      coordinator.didEnterBackground()
      XCTAssertEqual(sessions.resets, 1)
      coordinator.didBecomeActive()
    }
  }

  func testScanLifetimeBeforeOrAfterNativeAdoptionDoesNotWaitForTimer() {
    for afterAdoption in [false, true] {
      let keychain = SyntheticVaultKeychain()
      let sessions = FaultVaultSessions()
      let clock = VaultTestClock()
      // Acquisition remains bounded even when the eventual QR is Untimed.
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions,
        beforeReviewScanAdoption: { if !afterAdoption { clock.set(220) } },
        beforeReviewDelivery: { if afterAdoption { clock.set(220) } })
      onMain { coordinator.didBecomeActive() }
      create(coordinator, deadline: 400)
      XCTAssertNil(scan(coordinator, expected: .expired))
      XCTAssertEqual(sessions.reviewProfiles.count, afterAdoption ? 1 : 0)
      XCTAssertEqual(sessions.cancellations, afterAdoption ? 1 : 0)
      XCTAssertEqual(sessions.cancellationResults, afterAdoption ? [0] : [])
      XCTAssertEqual(sessions.resets, 0)
      XCTAssertFalse(coordinator.isBusy)
      let draft = vault_custody_create()
      XCTAssertEqual(draft.status, 0)
      XCTAssertEqual(vault_custody_abort(draft.lease), 0)
    }
  }

  func testDeliveredScanCannotTransferAfterOriginalLifetime() {
    let clock = VaultTestClock()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator, deadline: 400)
    let owner = scan(coordinator)!
    let handle = owner.copyHandle()!
    clock.set(220)
    let done = expectation(description: "expired transfer cleans originating handle")
    onMain { coordinator.transferReviewScan(handle: handle) { result in
      XCTAssertEqual(result.failure, .expired)
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    XCTAssertNil(owner.copyHandle())
    XCTAssertEqual(sessions.cancellations, 1)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertFalse(coordinator.isBusy)
  }

  func testUnconfirmedScanCleanupLatchesFaultWithoutResetFallback() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let owner = scan(coordinator)!
    let handle = owner.copyHandle()!
    sessions.cancelStatus = 9
    awaitCleanup(coordinator, expected: .storage)
    XCTAssertTrue(coordinator.hasCleanupFault)
    XCTAssertNotNil(owner.copyHandle())
    onMain { coordinator.beginReviewScan() { XCTAssertEqual($0.failure, .storage) } }
    XCTAssertEqual(sessions.resets, 0)
    sessions.cancelStatus = nil
    XCTAssertTrue(owner.close())
    XCTAssertEqual(vault_native_status(handle), 6)
    XCTAssertTrue(coordinator.hasCleanupFault)
  }

  func testInvalidScanResultsNeverResolveCleanupUncertainty() {
    for (status, nonzero) in [(UInt32(0), false), (5, false), (1, true), (9, true)] {
      var cancelled = 0
      let owner = IOSVaultScanHandleOwner { _ in cancelled += 1; return 0 }
      XCTAssertTrue(owner.beginAdoption())
      var result = VaultScanResult()
      result.status = status
      if nonzero { withUnsafeMutableBytes(of: &result.handle.bytes) { $0.initializeMemory(as: UInt8.self, repeating: 7) } }
      XCTAssertEqual(owner.accept(result).failure, .storage)
      XCTAssertNil(owner.copyHandle())
      XCTAssertFalse(owner.close())
      XCTAssertEqual(cancelled, nonzero ? 1 : 0)
      XCTAssertFalse(owner.close())
      XCTAssertEqual(cancelled, nonzero ? 1 : 0)
    }
    for (status, failure): (UInt32, IOSVaultFailure) in [
      (1, .native), (4, .native), (9, .native), (11, .networkMismatch),
    ] {
      let owner = IOSVaultScanHandleOwner { _ in XCTFail("Rejected input has no handle to cancel"); return 9 }
      XCTAssertTrue(owner.beginAdoption())
      var result = VaultScanResult()
      result.status = status
      XCTAssertEqual(owner.accept(result).failure, failure)
      XCTAssertTrue(owner.close())
    }
  }

  func testScanHandleOwnerCapturesLifetimeWithInjectedClock() {
    let clock = VaultTestClock()
    let owner = IOSVaultScanHandleOwner(now: clock.now, cancel: { _ in 0 })
    XCTAssertTrue(owner.beginAdoption())
    var result = VaultScanResult()
    result.status = 0
    result.lifetime_kind = IOSQrLifetime.timedTag
    result.remaining_ms = 120_000
    withUnsafeMutableBytes(of: &result.handle.bytes) {
      $0.initializeMemory(as: UInt8.self, repeating: 7)
    }
    XCTAssertNil(owner.accept(result).failure)
    XCTAssertEqual(owner.lifetime, .timed(deadline: 220))
    XCTAssertNil(owner.lifetime?.failure(now: 219.999))
    XCTAssertEqual(owner.lifetime?.failure(now: 220), .expired)
    XCTAssertTrue(owner.close())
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

  func testReviewOwnerRequiresRevocationThenExactHiddenAcknowledgement() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    let registry = IOSCameraAdmissionRegistry()
    var events: [String] = []
    let owner = reviewOwner(coordinator, registry: registry, sessions: sessions) { id in events.append("shield:\(id)") }
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let first = startReview(owner, id: "first")!
    let camera = registry.reserve(viewId: 7, handle: first)!
    XCTAssertTrue(registry.attach(camera) { events.append("camera-closed") })
    onMain {
      owner.acknowledgeHidden(id: "first") { XCTAssertEqual($0.failure, .busy) }
      XCTAssertTrue(owner.allowsCamera(first))
      owner.start(id: "second") { XCTAssertEqual($0.failure, .busy) }
      XCTAssertTrue(owner.cancel(id: "first"))
      XCTAssertTrue(owner.hasOwner)
      XCTAssertTrue(owner.requiresPrivacyCover)
      XCTAssertEqual(events, ["shield:first", "camera-closed"])
      owner.acknowledgeHidden(id: "stale") { XCTAssertEqual(try? $0.get(), false) }
      XCTAssertTrue(owner.hasOwner)
      XCTAssertFalse(owner.allowsCamera(first))
    }
    acknowledgeReview(owner, id: "first")
    XCTAssertFalse(owner.hasOwner)
    XCTAssertEqual(sessions.cancellations, 1)
    XCTAssertEqual(sessions.resets, 0)
    let second = startReview(owner, id: "second")!
    onMain {
      XCTAssertFalse(owner.cancel(id: "first"))
      owner.acknowledgeHidden(id: "first") { XCTAssertEqual(try? $0.get(), false) }
      XCTAssertTrue(owner.allowsCamera(second))
      XCTAssertTrue(owner.cancel(id: "second"))
    }
    acknowledgeReview(owner, id: "second")
    XCTAssertEqual(sessions.cancellations, 2)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testReviewOwnerLifecycleCancelsExactRequestWithoutIdleReset() {
    for reviewing in [false, true] {
      let sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      let registry = IOSCameraAdmissionRegistry()
      let owner = reviewOwner(coordinator, registry: registry, sessions: sessions)
      onMain { coordinator.didBecomeActive() }
      create(coordinator)
      let handle = startReview(owner, id: "current")!
      let camera = registry.reserve(viewId: 4, handle: handle)!
      onMain {
        if reviewing { XCTAssertTrue(owner.completeReview(handle, binding: reviewBinding(handle)) { registry.complete(camera) }) }
        coordinator.willResignActive(allowIdleReset: false)
        owner.interrupt()
        coordinator.didEnterBackground(allowIdleReset: false)
        owner.interrupt()
        coordinator.didEnterBackground(allowIdleReset: false)
        XCTAssertTrue(owner.requiresPrivacyCover)
      }
      acknowledgeReview(owner, id: "current")
      XCTAssertEqual(sessions.cancellations, 1)
      XCTAssertEqual(sessions.resets, 0)
      XCTAssertFalse(owner.hasCleanupFault)
      onMain { coordinator.didBecomeActive() }
      _ = startReview(owner, id: "replacement")
      onMain { XCTAssertFalse(owner.cancel(id: "current")); owner.cancel(id: "replacement") }
      acknowledgeReview(owner, id: "replacement")
    }
  }

  func testCompletedReviewOwnsBindingAndRejectsReentrantHandoffUntilRetirement() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    let registry = IOSCameraAdmissionRegistry()
    let owner = reviewOwner(coordinator, registry: registry, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let handle = startReview(owner, id: "current")!
    let camera = registry.reserve(viewId: 10, handle: handle)!
    XCTAssertTrue(registry.attach(camera) {})
    let binding = reviewBinding(handle)
    let duplicate = reviewBinding(handle)
    onMain {
      XCTAssertTrue(owner.completeReview(handle, binding: binding) {
        XCTAssertFalse(owner.completeReview(handle, binding: duplicate) { XCTFail("Reentrant completion"); return false })
        return registry.complete(camera)
      })
      XCTAssertNil(duplicate.withBinding { _ in true })
      XCTAssertNotNil(binding.withBinding { _ in true })
      XCTAssertFalse(owner.allowsCamera(handle))
      XCTAssertTrue(owner.cancel(id: "current"))
      XCTAssertNil(binding.withBinding { _ in true })
    }
    acknowledgeReview(owner, id: "current")
    XCTAssertEqual(sessions.resets, 0)
  }

  func testReviewOwnerInactivityCancelsViewingScan() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let clock = VaultTestClock()
    let reading = expectation(description: "viewing scan paused before delivery")
    let resume = DispatchSemaphore(value: 0)
    var first = true
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions,
      beforeReviewDelivery: {
        if first { first = false; reading.fulfill(); _ = resume.wait(timeout: .now() + 8) }
      })
    defer { resume.signal(); awaitCleanup(coordinator) }
    let registry = IOSCameraAdmissionRegistry()
    var foreground = true
    let owner = reviewOwner(coordinator, registry: registry, sessions: sessions, now: clock.now, foreground: { foreground })
    onMain { coordinator.didBecomeActive() }
    create(coordinator, deadline: 400)
    let published = expectation(description: "inactive scene cancels original scan")
    var handle: String?
    onMain { owner.start(id: "current") { result in
      XCTAssertEqual(result.failure, .cancelled); handle = try? result.get().handle; published.fulfill()
    } }
    wait(for: [reading], timeout: 8)
    onMain {
      foreground = false
      coordinator.willResignActive(allowIdleReset: false)
      owner.interrupt()
      // The outer review owner is not published until coordinator delivery.
      XCTAssertFalse(owner.hasOwner)
      XCTAssertFalse(owner.requiresPrivacyCover)
      XCTAssertTrue(coordinator.isBusy)
    }
    XCTAssertTrue(keychain.readPolicies.isEmpty)
    XCTAssertEqual(sessions.cancellations, 0)
    XCTAssertEqual(sessions.resets, 0)
    resume.signal()
    wait(for: [published], timeout: 8)
    XCTAssertNil(handle)
    onMain { foreground = true; coordinator.didBecomeActive() }
    acknowledgeReview(owner, id: "current")
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertFalse(owner.hasOwner)
    XCTAssertFalse(owner.hasCleanupFault)
    XCTAssertEqual(sessions.cancellations, 1)
    XCTAssertEqual(sessions.cancellationResults, [0])
    XCTAssertEqual(sessions.resets, 0)
  }

  func testReviewOwnerTransferDrainCancellationSuppressesPublicationAndWaitsForCleanup() {
    let sessions = FaultVaultSessions()
    let draining = expectation(description: "transfer releases protected custody on its worker")
    let resume = DispatchSemaphore(value: 0)
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions,
      beforeScanTransferDrain: { draining.fulfill(); _ = resume.wait(timeout: .now() + 8) })
    let registry = IOSCameraAdmissionRegistry()
    let owner = reviewOwner(coordinator, registry: registry, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let cancelled = expectation(description: "start never publishes after revocation")
    onMain { owner.start(id: "current") { result in
      XCTAssertEqual(result.failure, .cancelled); cancelled.fulfill()
    } }
    wait(for: [draining], timeout: 8)
    var acknowledged = false
    let ack = expectation(description: "hidden ACK waits for serial custody drain")
    onMain {
      owner.interrupt()
      owner.acknowledgeHidden(id: "current") { result in
        XCTAssertEqual(try? result.get(), true); acknowledged = true; ack.fulfill()
      }
      XCTAssertTrue(coordinator.isBusy)
      XCTAssertTrue(owner.hasOwner)
      XCTAssertFalse(acknowledged)
      owner.start(id: "replacement") { XCTAssertEqual($0.failure, .busy) }
    }
    resume.signal()
    wait(for: [cancelled, ack], timeout: 8)
    XCTAssertFalse(owner.hasOwner)
    XCTAssertFalse(registry.hasOwner)
    XCTAssertEqual(sessions.cancellations, 1)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testReviewOwnerFinalCameraCommitRechecksDeadlineAndReentrantRevocation() {
    for deadlineCrossing in [false, true] {
      let sessions = FaultVaultSessions()
      let clock = VaultTestClock()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions)
      if deadlineCrossing {
        sessions.reviewScanOverride = { _ in
          var result = vault_custody_begin_review_scan()
          result.lifetime_kind = IOSQrLifetime.timedTag
          result.remaining_ms = 120_000
          return result
        }
      }
      let registry = IOSCameraAdmissionRegistry()
      let owner = reviewOwner(coordinator, registry: registry, sessions: sessions, now: clock.now)
      onMain { coordinator.didBecomeActive() }
      create(coordinator, deadline: 400)
      let handle = startReview(owner, id: "current")!
      let camera = registry.reserve(viewId: 3, handle: handle)!
      onMain {
        XCTAssertFalse(owner.completeReview(handle, binding: reviewBinding(handle)) {
          XCTAssertTrue(registry.complete(camera))
          if deadlineCrossing { clock.set(220) } else { owner.interrupt() }
          return true
        })
        XCTAssertTrue(owner.hasOwner)
        XCTAssertTrue(owner.requiresPrivacyCover)
        XCTAssertFalse(owner.allowsCamera(handle))
      }
      acknowledgeReview(owner, id: "current")
      XCTAssertEqual(sessions.cancellations, 1)
      XCTAssertEqual(sessions.resets, 0)
    }
  }

  func testReviewOwnerOccupiedCameraRejectsBeforeKeychainAndCleanupFaultNeverResets() throws {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    let registry = IOSCameraAdmissionRegistry()
    let owner = reviewOwner(coordinator, registry: registry, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let neutral = vault_unified_scan_begin()
    XCTAssertEqual(neutral.status, 0)
    let existing = IOSSharedSpendBinding.hex(neutral.lease)
    XCTAssertTrue(registry.beginScan(existing, purpose: .requestReview))
    onMain { owner.start(id: "rejected") { XCTAssertEqual($0.failure, .busy) } }
    XCTAssertTrue(keychain.readPolicies.isEmpty)
    XCTAssertEqual(vault_native_cancel_handle(neutral.lease), 0)
    registry.clearHandle(existing)?()
    _ = startReview(owner, id: "current")
    sessions.cancelStatus = 9
    onMain { owner.cancel(id: "current") }
    acknowledgeReview(owner, id: "current", expected: .storage)
    XCTAssertTrue(owner.hasCleanupFault)
    XCTAssertTrue(owner.requiresPrivacyCover)
    onMain { owner.start(id: "replacement") { XCTAssertEqual($0.failure, .storage) } }
    XCTAssertEqual(sessions.resets, 0)
    sessions.cancelStatus = nil
    _ = nativeJSON(["op": "reset"])
  }

  func testNativeReviewChannelRequiresPermissionAndSeparateHiddenAck() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), admission: admission, sessions: sessions)
    var permitted = false
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { permitted })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)
    let id = String(repeating: "a", count: 64)
    let arguments: [String: Any] = ["version": 1, "id": id]
    XCTAssertEqual((bridgeCall(messenger, "startVaultReviewScan", arguments) as? FlutterError)?.code, "vault_unavailable")
    XCTAssertTrue(keychain.readPolicies.isEmpty)
    XCTAssertEqual((bridgeCall(messenger, "startVaultReviewScan", ["version": true, "id": id]) as? FlutterError)?.code, "invalid_argument")
    permitted = true
    let reply = bridgeCall(messenger, "startVaultReviewScan", arguments) as! [String: Any]
    XCTAssertEqual(Set(reply.keys), ["version", "id", "handle", "lifetime"])
    XCTAssertTrue(IOSQrLifetime.validatesChannelValue(reply["lifetime"]))
    XCTAssertEqual(reply["id"] as? String, id)
    let handle = reply["handle"] as! String
    XCTAssertTrue(IOSQrFrameValidator.isValidHandle(handle))
    XCTAssertEqual((bridgeCall(messenger, "acknowledgeVaultReviewScanHidden", arguments) as? FlutterError)?.code, "vault_busy")
    let reset = FlutterStandardTypedData(bytes: try! JSONSerialization.data(withJSONObject: ["op": "reset"]))
    XCTAssertEqual((bridgeCall(messenger, "nativeCall", reset) as? FlutterError)?.code, "session_pending")
    var events: [String] = []
    let shield = NotificationCenter.default.addObserver(forName: NativeBridge.accountDisplayRevoked,
      object: nil, queue: .main) { _ in events.append("shield") }
    defer { NotificationCenter.default.removeObserver(shield) }
    messenger.outbound = { call in
      XCTAssertEqual(call.method, "privacyRevoked")
      let event = call.arguments as! [String: Any]
      XCTAssertEqual(event["kind"] as? String, "reviewScan")
      XCTAssertEqual(event["id"] as? String, id)
      events.append("revoked")
    }
    var camera: IOSCameraAdmission!
    onMain {
      camera = bridge.reserveCamera(viewId: 8, handle: handle)
      XCTAssertNotNil(camera)
      XCTAssertTrue(bridge.attachCamera(camera) { events.append("camera-closed") })
      XCTAssertTrue(bridge.canStartCamera(camera))
    }
    XCTAssertEqual((bridgeCall(messenger, "cancelVaultReviewScan", arguments) as? [String: Any])?["status"] as? String, "revoked")
    onMain {
      XCTAssertTrue(bridge.requiresPrivacyCover)
      XCTAssertFalse(bridge.canStartCamera(camera))
    }
    XCTAssertEqual(events, ["shield", "revoked", "camera-closed"])
    XCTAssertEqual((bridgeCall(messenger, "acknowledgeVaultReviewScanHidden", arguments) as? [String: Any])?["status"] as? String, "closed")
    onMain { XCTAssertFalse(bridge.requiresPrivacyCover); XCTAssertFalse(bridge.hasPrivatePresentation) }
    XCTAssertEqual(sessions.resets, 0)
  }

  func testGrantedCameraPermissionQueryDoesNotReserveCustodyAroundExistingOwner() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: keychain, testExpectations: SyntheticVaultExpectations(),
      admission: admission, sessions: sessions)
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)

    let arguments: [String: Any] = [
      "version": 1, "id": String(repeating: "a", count: 64),
    ]
    XCTAssertNotNil(
      (bridgeCall(messenger, "startVaultReviewScan", arguments) as? [String: Any])?["handle"])

    var granted: Bool?
    onMain {
      XCTAssertTrue(bridge.canRequestCameraPermission)
      bridge.requestCameraPermission { outcome in
        switch outcome {
        case .success(let value): granted = value
        case .failure: XCTFail("An authorized camera query must succeed")
        }
      }
    }
    XCTAssertEqual(granted, true)

    XCTAssertEqual(
      (bridgeCall(messenger, "cancelVaultReviewScan", arguments) as? [String: Any])?["status"] as? String,
      "revoked")
    XCTAssertEqual(
      (bridgeCall(messenger, "acknowledgeVaultReviewScanHidden", arguments) as? [String: Any])?["status"] as? String,
      "closed")
  }

  func testNativeSigningRoundReplayRegistersFreshQrPresentationOwner() {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      admission: admission)
    let bridge = NativeBridge(testVault: coordinator, admission: admission)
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
      bridge.configure(messenger: messenger, presenter: { presenter })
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


  func testNativeReviewCameraRejectsMalformedRequestAndRetainsCoverUntilAck() {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)
    let id = String(repeating: "b", count: 64)
    let arguments: [String: Any] = ["version": 1, "id": id]
    let reply = bridgeCall(messenger, "startVaultReviewScan", arguments) as! [String: Any]
    let finished = expectation(description: "actual native parser rejects a malformed camera request")
    var camera: IOSCameraAdmission!
    onMain {
      camera = bridge.reserveCamera(viewId: 9, handle: reply["handle"] as! String)
      XCTAssertTrue(bridge.attachCamera(camera) {})
      bridge.submitScanFrame(admission: camera, fragment: "malformed") { response in
        let value = try! JSONSerialization.jsonObject(with: response) as! [String: Any]
        XCTAssertEqual(value["ok"] as? Bool, false)
        XCTAssertTrue(bridge.requiresPrivacyCover)
        finished.fulfill()
      }
    }
    wait(for: [finished], timeout: 8)
    XCTAssertEqual((bridgeCall(messenger, "acknowledgeVaultReviewScanHidden", arguments) as? [String: Any])?["status"] as? String, "closed")
    onMain { XCTAssertFalse(bridge.requiresPrivacyCover); bridge.releaseCamera(camera) }
  }

  func testNativeAccountPrivacyEventCarriesExactPurposeAndIdentity() {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)
    let id = String(repeating: "c", count: 64)
    let arguments: [String: Any] = ["version": 1, "id": id]
    let reply = bridgeCall(messenger, "revealAccount", arguments) as! [String: Any]
    XCTAssertEqual(reply["id"] as? String, id)
    XCTAssertNotNil(reply["display"] as? FlutterStandardTypedData)
    var observed: [String: Any]?
    messenger.outbound = { call in
      XCTAssertEqual(call.method, "privacyRevoked")
      observed = call.arguments as? [String: Any]
    }
    onMain { bridge.willResignActive(); XCTAssertTrue(bridge.requiresPrivacyCover) }
    XCTAssertEqual(Set(observed!.keys), ["version", "kind", "id"])
    XCTAssertEqual(observed?["kind"] as? String, "account")
    XCTAssertEqual(observed?["id"] as? String, id)
    let stale = ["version": 1, "id": String(repeating: "d", count: 64)] as [String: Any]
    XCTAssertEqual((bridgeCall(messenger, "cancelAccountReveal", stale) as? [String: Any])?["status"] as? String, "absent")
    onMain { XCTAssertTrue(bridge.requiresPrivacyCover) }
    XCTAssertEqual((bridgeCall(messenger, "cancelAccountReveal", arguments) as? [String: Any])?["status"] as? String, "closed")
    onMain { XCTAssertFalse(bridge.requiresPrivacyCover) }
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

  private func preparedBridgePhrase() throws -> BridgePhraseContext {
    let (store, keychain, directory) = try actualMultiWalletStore()
    let sessions = FaultVaultSessions()
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission,
      sessions: sessions, testMultiWallet: store)
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission,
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
      bridge.configure(messenger: messenger, presenter: { presenter })
      bridge.didBecomeActive()
    }
    return BridgePhraseContext(
      bridge: bridge, messenger: messenger, presenter: presenter, window: window,
      previous: previous, coordinator: coordinator, keychain: keychain,
      store: store, directory: directory, sessions: sessions,
      id: String(repeating: "8b", count: 32))
  }

  private func preparedBridgePINReview() throws -> BridgePINReviewContext {
    let (store, _, directory) = try actualMultiWalletStore()
    let sessions = FaultVaultSessions()
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission,
      sessions: sessions, testMultiWallet: store)
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission,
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
      bridge.configure(messenger: messenger, presenter: { presenter })
      bridge.didBecomeActive()
    }
    let id = String(repeating: "7a", count: 32)
    let started = try XCTUnwrap(bridgeCall(
      messenger, "startVaultReviewScan", ["version": 1, "id": id]) as? [String: Any])
    let handle = try XCTUnwrap(started["handle"] as? String)
    let camera = try XCTUnwrap(onMainValue { bridge.reserveCamera(viewId: 2100, handle: handle) })
    let document = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: fixture("request-frames", "json")) as? [String: Any])
    let frames = try XCTUnwrap(document["frames"] as? [String])
    var terminal: [String: Any] = [:]
    for (index, fragment) in frames.enumerated() {
      let received = expectation(description: "review frame \(index + 1)")
      onMain {
        bridge.submitScanFrame(admission: camera, fragment: fragment) { data in
          terminal = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
          received.fulfill()
        }
      }
      wait(for: [received], timeout: 8)
      XCTAssertEqual(terminal["ok"] as? Bool, true)
    }
    XCTAssertEqual(terminal["handle"] as? String, handle)
    let approval: [String: Any] = [
      "version": 1, "id": id, "handle": handle,
      "requestDigest": try XCTUnwrap(terminal["requestDigest"] as? String),
      "reviewHash": try XCTUnwrap(terminal["reviewHash"] as? String),
      "effectHash": try XCTUnwrap(terminal["effectHash"] as? String),
    ]
    return BridgePINReviewContext(
      bridge: bridge, messenger: messenger, presenter: presenter, window: window,
      previous: previous, store: store, directory: directory, sessions: sessions,
      approval: approval)
  }

  private func waitForWalletPIN(in presenter: UIViewController) {
    let shown = expectation(for: NSPredicate { _, _ in
      self.onMainValue { self.presentedWalletPIN(in: presenter) != nil }
    }, evaluatedWith: presenter)
    wait(for: [shown], timeout: 8)
  }

  private func presentedWalletPIN(
    in presenter: UIViewController
  ) -> IOSWalletPINViewController? {
    var current: UIViewController? = presenter
    while let presented = current?.presentedViewController {
      if let pin = presented as? IOSWalletPINViewController { return pin }
      current = presented
    }
    return nil
  }

  private func enterWalletPIN(_ digits: [Int], in presenter: UIViewController) {
    let controller = presentedWalletPIN(in: presenter)!
    for digit in digits {
      NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UIButton }
        .first { $0.title(for: .normal) == String(digit) }?
        .sendActions(for: .touchUpInside)
    }
  }

  private func closeApprovedBridgeReview(_ context: BridgePINReviewContext) {
    let id = context.approval["id"] as! String
    XCTAssertEqual(
      (bridgeCall(context.messenger, "cancelVaultReviewScan", ["version": 1, "id": id])
        as? [String: Any])?["status"] as? String,
      "revoked")
    XCTAssertEqual(
      (bridgeCall(context.messenger, "acknowledgeVaultReviewScanHidden", ["version": 1, "id": id])
        as? [String: Any])?["status"] as? String,
      "closed")
  }

  private func closeBridgePINReview(_ context: BridgePINReviewContext) {
    try? context.store.lock()
    try? FileManager.default.removeItem(at: context.directory)
    onMain {
      context.window.isHidden = true
      context.window.rootViewController = nil
      context.previous?.makeKey()
    }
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

  private func reviewOwner(_ coordinator: IOSVaultCoordinator, registry: IOSCameraAdmissionRegistry,
                           sessions: FaultVaultSessions, now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
                           foreground: @escaping () -> Bool = { true }, revoke: @escaping (String) -> Void = { _ in }) -> IOSVaultReviewScan {
    IOSVaultReviewScan(coordinator: coordinator, now: now, foreground: foreground,
      cameraOccupied: { registry.hasOwner }, registerCamera: { registry.beginScan($0, purpose: .requestReview) },
      clearCamera: { registry.clearHandle($0)?() }, cancelNative: sessions.cancelHandle, revoke: revoke)
  }

  private func startReview(
    _ owner: IOSVaultReviewScan,
    id: String,
    profile: IOSVaultReviewProfile = .ordinary
  ) -> String? {
    let done = expectation(description: "viewing scan reaches its native camera owner")
    var handle: String?
    onMain {
      owner.start(id: id, profile: profile) { result in
        XCTAssertNil(result.failure); handle = try? result.get().handle; done.fulfill()
      }
    }
    wait(for: [done], timeout: 8)
    return handle
  }

  private func completedReview(
    _ owner: IOSVaultReviewScan, registry: IOSCameraAdmissionRegistry
  ) -> [String: Any]? {
    let id = String(repeating: "ab", count: 32)
    guard let handle = startReview(owner, id: id) else { return nil }
    func retireFixtureOwner() {
      onMain { XCTAssertTrue(owner.cancel(id: id)) }
      acknowledgeReview(owner, id: id)
    }
    guard let camera = registry.reserve(viewId: 1, handle: handle),
          let input = try? JSONSerialization.jsonObject(
            with: fixture("request-frames", "json")) as? [String: Any],
          let frames = input["frames"] as? [String] else {
      XCTFail("selected-network review fixture is invalid")
      retireFixtureOwner()
      return nil
    }
    var terminal: [String: Any] = [:]
    var stage = 0
    for (index, fragment) in frames.enumerated() {
      stage = index + 1
      terminal = nativeJSON(["op": "scanframe", "handle": handle, "fragment": fragment])
      XCTAssertEqual(terminal["ok"] as? Bool, true)
    }
    guard let binding = IOSVaultReviewBinding.fromCompleted(terminal, handle: handle) else {
      let outcome = terminal["status"] as? String
        ?? terminal["error"] as? String
        ?? ((terminal["ok"] as? Bool) == true ? "invalid-complete" : "invalid-response")
      XCTFail("selected-network review fixture did not complete at stage \(stage)/\(frames.count): \(outcome)")
      retireFixtureOwner()
      return nil
    }
    onMain { XCTAssertTrue(owner.completeReview(handle, binding: binding) { registry.complete(camera) }) }
    return ["version": 1, "id": id, "handle": handle, "requestDigest": terminal["requestDigest"]!,
      "reviewHash": terminal["reviewHash"]!, "effectHash": terminal["effectHash"]!]
  }

  private func acknowledgeReview(_ owner: IOSVaultReviewScan, id: String, expected: IOSVaultFailure? = nil) {
    let done = expectation(description: "exact hidden ACK joins terminal native cleanup")
    onMain { owner.acknowledgeHidden(id: id) { result in XCTAssertEqual(result.failure, expected); done.fulfill() } }
    wait(for: [done], timeout: 8)
  }

  @discardableResult
  private func scan(_ coordinator: IOSVaultCoordinator, expected: IOSVaultFailure? = nil) -> IOSVaultScanHandleOwner? {
    let done = expectation(description: "viewing local scan prepared")
    var owner: IOSVaultScanHandleOwner?
    onMain { coordinator.beginReviewScan() { result in
      XCTAssertEqual(result.failure, expected)
      owner = try? result.get().0
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    return owner
  }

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
        handle = try? result.get().0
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

  private func discard(_ coordinator: IOSVaultCoordinator, expected: IOSVaultFailure? = nil) {
    let done = expectation(description: "owned response and native lease released")
    onMain { coordinator.discardResponse { result in
      XCTAssertEqual(result.failure, expected)
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
  }

  private func render(_ coordinator: IOSVaultCoordinator, expected: IOSVaultFailure? = nil) -> IOSVaultDisplayBuffer? {
    let done = expectation(description: "native response moves once into QR conversion")
    var value: IOSVaultDisplayBuffer?
    onMain { coordinator.renderSigningResponse { result in
      XCTAssertEqual(result.failure, expected)
      value = try? result.get()
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    return value
  }

  private func signReady(_ coordinator: IOSVaultCoordinator, deadline: TimeInterval? = nil) {
    let reviewed = reviewedSigningOperation()
    let ready = expectation(description: "native signing readiness exposes no raw response")
    onMain { coordinator.finishSigning(binding: reviewed.binding, deadline: deadline ?? reviewed.deadline) {
      XCTAssertNil($0.failure)
      ready.fulfill()
    } }
    wait(for: [ready], timeout: 8)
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
    let words = vault_custody_words(draft.lease)
    defer { vault_mobile_free(words.response) }
    XCTAssertEqual(words.status, 0)
    XCTAssertEqual(words.response.len, 48)
    let challenge = vault_custody_challenge(draft.lease)
    defer { vault_mobile_free(challenge.response) }
    XCTAssertEqual(challenge.status, 0)
    XCTAssertEqual(challenge.response.len, 3)
    let positions = UnsafeBufferPointer(start: challenge.response.data!, count: 3)
    let wordBytes = UnsafeBufferPointer(start: words.response.data!, count: 48)
    let answers = Data(positions.flatMap { position in
      [wordBytes[Int(position) * 2], wordBytes[Int(position) * 2 + 1]]
    })
    if verified {
      let check = answers.withUnsafeBytes {
        vault_custody_check_confirmation(draft.lease, $0.baseAddress, $0.count)
      }
      XCTAssertEqual(check.status, 0)
      XCTAssertLessThanOrEqual(check.attempts_remaining, 2)
    }
    return (draft.lease, answers)
  }

  private func reviewedSigningOperation() -> (binding: VaultNativeBinding, deadline: TimeInterval) {
    let deadline = IOSMonotonicClock.now() + 120
    return (reviewedBinding(), deadline)
  }

  private func reviewBinding(_ handle: String) -> IOSVaultReviewBinding {
    IOSVaultReviewBinding.fromCompleted(["ok": true, "handle": handle, "review": [String: Any](),
      "requestDigest": String(repeating: "01", count: 32), "reviewHash": String(repeating: "02", count: 32),
      "effectHash": String(repeating: "03", count: 32), "lifetime": ["kind": "untimed"]], handle: handle)!
  }

  private func reviewedBinding() -> VaultNativeBinding {
    // The linked native archive rejects the generation-zero JSON open path.
    // Use the same current viewing identity and request frames as the app.
    let scan = vault_custody_begin_review_scan()
    XCTAssertEqual(scan.status, 0)
    let handle = withUnsafeBytes(of: scan.handle.bytes) { Data($0).hex }
    let document = try! JSONSerialization.jsonObject(with: fixture("request-frames", "json")) as! [String: Any]
    var review: [String: Any] = [:]
    for fragment in document["frames"] as! [String] {
      review = nativeJSON(["op": "scanframe", "handle": handle, "fragment": fragment])
      XCTAssertEqual(review["ok"] as? Bool, true)
    }
    XCTAssertEqual(review["handle"] as? String, handle)
    XCTAssertEqual(review["ok"] as? Bool, true)
    var binding = VaultNativeBinding()
    func copy<T>(_ key: String, _ value: inout T) -> Bool {
      guard let hex = review[key] as? String, hex.count == MemoryLayout<T>.size * 2 else {
        XCTFail("selected-network review omitted \(key)")
        return false
      }
      var bytes = [UInt8]()
      bytes.reserveCapacity(MemoryLayout<T>.size)
      for index in stride(from: 0, to: hex.count, by: 2) {
        let start = hex.index(hex.startIndex, offsetBy: index)
        let end = hex.index(start, offsetBy: 2)
        guard let byte = UInt8(hex[start..<end], radix: 16) else {
          XCTFail("selected-network review returned invalid hex for \(key)")
          return false
        }
        bytes.append(byte)
      }
      withUnsafeMutableBytes(of: &value) { $0.copyBytes(from: bytes) }
      return true
    }
    guard copy("handle", &binding.handle.bytes),
          copy("requestDigest", &binding.request_digest),
          copy("reviewHash", &binding.review_hash),
          copy("effectHash", &binding.effect_hash) else { return VaultNativeBinding() }
    return binding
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


  private func currentAccountPairingDisplayFixture() -> Data {
    let intent = [UInt8](repeating: 0xab, count: 32)
    var begun = intent.withUnsafeBufferPointer {
      vault_custody_export_begin(IOSAccountExportKind.account.rawValue, $0.baseAddress, $0.count)
    }
    defer { withUnsafeMutableBytes(of: &begun.lease) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    XCTAssertEqual(begun.status, 0)
    let pairing = vault_custody_export_finish(begun.lease)
    defer { vault_mobile_free(pairing.response) }
    XCTAssertEqual(pairing.status, 0)
    let rendered = vault_custody_render_account(pairing.response.data, pairing.response.len)
    defer { vault_mobile_free(rendered.display) }
    XCTAssertEqual(rendered.status, 0)
    return Data(bytes: rendered.display.data!, count: rendered.display.len)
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
  let network: Int
  let seedFingerprint: Data
  let accountCommitment: Data

  init(_ bytes: Data) throws {
    var reader = TestCborReader(bytes)
    let fields = try reader.map()
    guard (5...6).contains(fields),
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
    var lastKey = 6
    for _ in 5..<fields {
      let key = try reader.unsigned()
      guard key > lastKey else { throw TestPairingDecodeError.invalid }
      lastKey = key
      switch key {
      case 21:
        guard try reader.string().utf8.count <= 64 else { throw TestPairingDecodeError.invalid }
      default: throw TestPairingDecodeError.invalid
      }
    }
    try reader.finish()
    guard seedFingerprint.count == 32, accountCommitment.count == 32 else {
      throw TestPairingDecodeError.invalid
    }
  }
}

private enum TestPairingQr {
  static func evidence(frames: [[String: Any]], expected: Data) throws -> Data {
    guard !frames.isEmpty else { throw TestPairingDecodeError.emptyFrames }
    guard frames.count == 1 else { throw TestPairingDecodeError.tooManyFrames(frames.count) }
    for (index, frame) in frames.enumerated() {
      try validateFrame(frame, index: index)
    }
    return try JSONSerialization.data(withJSONObject: [
      "schema": "seal.ios-pairing-qr-evidence.v1",
      "syntheticOnly": true,
      "expectedCbor": expected.hex,
      "frames": frames,
    ], options: [.prettyPrinted, .sortedKeys])
  }

  private static func validateFrame(_ frame: [String: Any], index: Int) throws {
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
    return NativeBridge(testVault: coordinator, admission: admission)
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
          messenger.stop("com.chainapsis.seal/qr-camera/4101")
          messenger.stop("com.chainapsis.seal/qr-camera/4101")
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
    XCTAssertEqual(record.retirements.map { $0.0 }, ["com.chainapsis.seal/qr-camera/4101"])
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
        XCTAssertFalse(messenger.hasHandler("com.chainapsis.seal/qr-camera/4102"))
        XCTAssertTrue(messenger.hasHandler("com.chainapsis.seal/qr-camera/4103"))
        messenger.stop("com.chainapsis.seal/qr-camera/4103")
        next.value = nil; firstRetired.fulfill()
      }
    }
    wait(for: [firstRetired, retired], timeout: 8)
    XCTAssertEqual(record.retirements.map { $0.0 }.sorted(),
      ["com.chainapsis.seal/qr-camera/4102", "com.chainapsis.seal/qr-camera/4103"])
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
    let bridge = NativeBridge(testVault: coordinator, admission: IOSRustAdmission(),
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    onMain {
      bridge.requestCameraPermission { outcome in
        XCTAssertEqual(outcome.failure, .inactive)
        if case .success = outcome { XCTFail("Inactive is not an OS permission decision") }
      }
    }
  }

  func testProtectedSigningRootFailureRollsBackBeforeCallbackAndBlocksOnUncertainRollback() throws {
    for status: OSStatus in [
      errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed,
    ] {
      for rollbackFails in [false, true] {
        let sessions = FaultVaultSessions(), clock = VaultTestClock()
        let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(
          sessions: sessions, now: clock.now)
        defer {
          XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
          try? FileManager.default.removeItem(at: directory)
        }
        onMain { coordinator.didBecomeActive() }
        var lease = VaultNativeToken()
        _ = withUnsafeMutableBytes(of: &lease) { $0.initializeMemory(as: UInt8.self, repeating: 7) }
        let expectedLease = withUnsafeBytes(of: lease) { Data($0) }
        var order: [String] = []
        sessions.beginSpendOverride = { _ in VaultNativeLeaseResult(status: 0, lease: lease) }
        sessions.phaseSpendOverride = { _ in
          var phase = VaultSpendPhaseResult(); phase.status = 0; phase.phase = 6
          phase.lifetime_kind = IOSQrLifetime.timedTag; phase.remaining_ms = 42_000
          return phase
        }
        sessions.rollbackSpendOverride = { token in
          XCTAssertEqual(withUnsafeBytes(of: token) { Data($0) }, expectedLease)
          order.append("rollback")
          var result = VaultNativeRollbackResult(); result.status = rollbackFails ? 9 : 0
          result.lifetime_kind = IOSQrLifetime.timedTag; result.remaining_ms = 42_000
          return result
        }
        keychain.protectedCopyFailure = status
        keychain.onCopy = { order.append("read") }
        var value = VaultSpendBinding()
        _ = withUnsafeMutableBytes(of: &value) { $0.initializeMemory(as: UInt8.self, repeating: 3) }
        let binding = IOSSharedSpendBinding(taking: &value)
        let done = expectation(description: "terminal custody failure follows exact rollback drain")
        var owner: IOSVaultStorageGate.Owner!
        onMain {
          owner = try! coordinator.storageGate.reserveOwner()
          coordinator.withStorageOwner(owner) {
            coordinator.finishSharedSpend(binding: binding, deadline: clock.now() + 42) { outcome in
              order.append("callback")
              XCTAssertEqual(outcome.failure, rollbackFails ? .storage : .custodyCorrupt)
              XCTAssertEqual(order, ["read", "rollback", "callback"])
              XCTAssertEqual(sessions.spendFinishes, 0)
              XCTAssertEqual(coordinator.hasCleanupFault, rollbackFails)
              done.fulfill()
            }
          }
        }
        wait(for: [done], timeout: 8)
        onMain { owner.close() }
      }
    }
  }
}
