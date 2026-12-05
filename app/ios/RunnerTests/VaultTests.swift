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

private final class FaultVaultSessions: IOSVaultNativeSessions {
  var abortStatus: UInt32?
  var resetSucceeds = true
  var resets = 0
  var cancelStatus: UInt32?
  var cancellations = 0
  var cancellationResults: [UInt32] = []
  var roundReviews = 0
  var roundReviewOverride: ((VaultNativeToken) -> VaultRoundReviewResult)?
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
  func beginAccountExport(_ kind: IOSAccountExportKind, _ intent: UnsafeBufferPointer<UInt8>) -> VaultQrLifetimeLeaseResult {
    pairingExportBegins.append((kind.rawValue, Data(buffer: intent)))
    var result = pairingExportBeginOverride?()
      ?? vault_custody_export_begin(kind.rawValue, intent.baseAddress, intent.count)
    if let remainingMs = pairingExportRemainingMsOverride, result.status == 0 {
      result.lifetime_kind = IOSQrLifetime.timedTag
      result.remaining_ms = remainingMs
    }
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
  func beginPhrase() -> VaultPhraseBeginResult { phraseBegins += 1; return phraseBeginOverride?() ?? vault_phrase_reveal_begin() }
  func reviewRound(_ review: VaultNativeToken) -> VaultRoundReviewResult {
    roundReviews += 1
    return roundReviewOverride?(review) ?? vault_custody_round_review(review)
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

/// Exercises the real native MethodChannel codec and handler without an engine,
/// an AV camera, an OS authentication prompt or user wallet data.
private final class NativeBridgeTestMessenger: NSObject, FlutterBinaryMessenger {
  private static let roots = NSMapTable<UIViewController, NativeBridgeTestMessenger>(
    keyOptions: .weakMemory, valueOptions: .weakMemory)
  private(set) weak var bridge: NativeBridge?
  private var credentialIdentity: [String: Any] = [:]
  private(set) var credentialFrame: [String: Any]?
  var holdCredentialRelease = false
  private(set) var credentialReleaseReply: (() -> Void)?
  func acknowledgeCredentialRelease() {
    let reply = credentialReleaseReply; credentialReleaseReply = nil
    holdCredentialRelease = false; reply?()
  }
  func configure(_ bridge: NativeBridge, presenter: UIViewController?) {
    self.bridge = bridge
    if let presenter { Self.roots.setObject(self, forKey: presenter) }
    bridge.configure(messenger: self, presenter: { [weak presenter] in presenter })
    secretCall("attach", arguments: ["version": 1])
    call("attachPublicPresentationClient", arguments: ["version": 2]) { _ in }
  }
  static func forPresenter(_ presenter: UIViewController) -> NativeBridgeTestMessenger? {
    roots.object(forKey: presenter)
  }
  static func forPrompt(_ prompt: IOSCredentialPrompt) -> NativeBridgeTestMessenger? {
    let values = roots.objectEnumerator()
    while let peer = values?.nextObject() as? NativeBridgeTestMessenger {
      if peer.bridge?.testCredentialPrompt === prompt { return peer }
    }
    return nil
  }
  static func resumeReadiness(for bridge: NativeBridge) {
    let values = roots.objectEnumerator()
    while let peer = values?.nextObject() as? NativeBridgeTestMessenger {
      if peer.bridge === bridge {
        peer.secretCall("attach", arguments: ["version": 1])
        peer.call("attachPublicPresentationClient", arguments: ["version": 2]) { _ in }
      }
    }
  }
  @discardableResult
  func secretCall(_ method: String, arguments: [String: Any]) -> IOSCredentialControlStatus {
    let data = FlutterStandardMethodCodec.sharedInstance().encode(
      FlutterMethodCall(methodName: method, arguments: arguments))
    var reply: Data?
    handlers[IOSCredentialChannel.name]?(data) { reply = $0 }
    guard let reply, reply.count == 5, Array(reply.prefix(4)) == [0, 8, 2, 1],
          let status = IOSCredentialControlStatus(rawValue: reply[4]) else {
      XCTFail("Expected fixed native secret-channel reply"); return .unavailable
    }
    return status
  }
  @discardableResult
  func submitCredential(_ bytes: [UInt8], confirmation: [UInt8]? = nil) -> IOSCredentialControlStatus {
    var fields = credentialIdentity
    fields["primary"] = FlutterStandardTypedData(bytes: Data(bytes))
    fields["confirmation"] = confirmation.map { FlutterStandardTypedData(bytes: Data($0)) } ?? NSNull()
    return secretCall("submitCredential", arguments: fields)
  }
  @discardableResult
  func credentialAction(_ action: IOSCredentialAction) -> IOSCredentialControlStatus {
    var fields = credentialIdentity; fields["action"] = action.rawValue
    return secretCall("credentialAction", arguments: fields)
  }
  private var handlers: [String: FlutterBinaryMessageHandler] = [:]
  var hasCredentialHandler: Bool { handlers[IOSCredentialChannel.name] != nil }
  private var connections: [Int64: String] = [:]
  private var nextConnection: Int64 = 1
  var outbound: ((FlutterMethodCall) -> Void)?
  var outboundReply: ((FlutterMethodCall, @escaping (Any?) -> Void) -> Void)?
  var publicCredentialReply: (([String: Any], @escaping (Any?) -> Void) -> Void)?
  func send(onChannel channel: String, message: Data?) { send(onChannel: channel, message: message, binaryReply: nil) }
  func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply?) {
    guard let message else {
      callback?(FlutterStandardMethodCodec.sharedInstance().encodeSuccessEnvelope(nil)); return
    }
    let call = FlutterStandardMethodCodec.sharedInstance().decodeMethodCall(message)
    if channel == IOSCredentialChannel.name, let fields = call.arguments as? [String: Any] {
      credentialIdentity = fields.filter { ["version", "id", "generation", "revision"].contains($0.key) }
      var reply = credentialIdentity
      if call.method == "activateCredential" { reply["accepted"] = true }
      else {
        reply["surface"] = call.method == "presentCredential" ? fields["method"] :
          call.method == "concealCredential" ? "hidden" : "released"
        reply["rendered"] = true
      }
      if call.method == "presentCredential" { credentialFrame = fields }
      let encoded = FlutterStandardMethodCodec.sharedInstance().encodeSuccessEnvelope(reply)
      if call.method == "releaseCredential", holdCredentialRelease {
        credentialReleaseReply = { callback?(encoded) }
      } else { callback?(encoded) }
      return
    }
    outbound?(call)
    if call.method == "walletEntryPresentation", let fields = call.arguments as? [String: Any] {
      if let publicCredentialReply {
        publicCredentialReply(fields) { value in
          callback?(FlutterStandardMethodCodec.sharedInstance().encodeSuccessEnvelope(value))
        }
        return
      }
      var reply = fields; reply["rendered"] = true
      callback?(FlutterStandardMethodCodec.sharedInstance().encodeSuccessEnvelope(reply)); return
    }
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

final class VaultTests: XCTestCase {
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
      error(.biometryNotAvailable), current: true), .storage,
      "Display-only capability checks must not weaken selected-vault authorization")
  }

  func testBiometricPolicyAvailabilityClassifiesOnlyKnownNonStorageFailures() {
    func error(_ code: LAError.Code, domain: String = LAError.errorDomain) -> NSError {
      NSError(domain: domain, code: code.rawValue)
    }

    XCTAssertEqual(IOSVaultBiometrics.policyAvailabilityDisposition(
      error(.biometryNotEnrolled), current: true), .retireEnrollment)
    for code: LAError.Code in [.appCancel, .systemCancel, .userCancel, .authenticationFailed] {
      XCTAssertEqual(IOSVaultBiometrics.policyAvailabilityDisposition(
        error(code), current: true), .cancelled)
    }
    for code: LAError.Code in [.biometryLockout, .notInteractive] {
      XCTAssertEqual(IOSVaultBiometrics.policyAvailabilityDisposition(
        error(code), current: true), .unavailable)
    }
    for code: LAError.Code in [.biometryNotAvailable, .passcodeNotSet, .invalidContext] {
      XCTAssertEqual(IOSVaultBiometrics.policyAvailabilityDisposition(
        error(code), current: true), .storage)
    }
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
    try IOSWalletAdditionMetadata(
      origin: origin, setupMonth: "2026-11", walletStart: .none).bytes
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
      coordinator.installAccountRevealAuthorization { request, completion in
        worker.async {
          let outcome: Result<Void, IOSVaultFailure>
          do {
            let pin = IOSWalletPIN()
            defer { pin.erase() }
            [UInt8(1), 2, 3, 4, 5, 6].forEach { _ = pin.append($0) }
            let session = try store.selectionSession()
            let policy = try store.signingPolicy(
              for: store.selectedCredentialIdentity(), selectedSession: session)
            let result = try store.verifyAccountReveal(
              pin: pin, lease: request.lease, selectedSession: session,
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

  func testNativeFirstVideoFramePublishesOnlyOnceForCurrentViewOnMainWithoutProtectedRead() {
    let admission = IOSRustAdmission(), keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain,
      testExpectations: SyntheticVaultExpectations(), admission: admission, sessions: FaultVaultSessions())
    var presentationSafe = true
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { presentationSafe }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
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
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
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
      let header = IOSSecretWordHeader(title: "Enter your secret passphrase", closeLabel: "Cancel", close: {})
      XCTAssertEqual(header.titleLabel.font.fontName, "YoungSerif-Medium")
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
  func testHiddenVaultApprovedStatesAfter() throws {
    let light = NativePolishCapture.Profile(
      name: "375-light", width: 375, height: 812, style: .light, category: .large)
    let dark = NativePolishCapture.Profile(
      name: "375-dark", width: 375, height: 812, style: .dark, category: .large)
    let large = NativePolishCapture.Profile(
      name: "320-large", width: 320, height: 740, style: .light, category: .accessibilityLarge)
    let states = ["composition", "invalid", "required", "resource-limit", "spaces", "unreadable"]
    let cases = states.map { ($0, light) } + [
      ("spaces-after-required", light), ("spaces", dark), ("composition", large), ("spaces", large)]
    for (state, profile) in cases {
      let sessions = FaultVaultSessions(), keychain = SyntheticVaultKeychain()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain,
        testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      onMain { coordinator.didBecomeActive() }; create(coordinator)
      let baselineReads = keychain.readPolicies.count
      let shown = expectation(description: "hidden \(state) shown")
      let done = expectation(description: "hidden \(state) drained")
      var window: UIWindow!, previous: UIWindow?, controller: IOSPassphraseViewController!
      try polishOnMain {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          .first { $0.activationState == .foregroundActive })
        previous = scene.windows.first { $0.isKeyWindow }
        window = UIWindow(windowScene: scene); window.overrideUserInterfaceStyle = profile.style
        let presenter = UIViewController(); window.rootViewController = presenter; window.makeKeyAndVisible()
        controller = IOSPassphraseViewController(id: "public-hidden-\(state)", coordinator: coordinator,
          storageOwner: try coordinator.storageGate.reserveOwner()) { _ in done.fulfill() }
        controller.setTestCapture { .safe }; controller.testFocus = { _ in }
        if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = profile.category }
        presenter.present(controller, animated: false) { shown.fulfill() }
      }
      wait(for: [shown], timeout: 8)
      NativePolishCapture.awaitEntryEndpoint(controller: controller, test: self)
      onMain {
        NativePolishCapture.apply(profile, to: controller)
        XCTAssertTrue(controller.testFirstField.becomeFirstResponder())
      }
      XCTAssertTrue(NativePolishCapture.keyboardVisible(controller, true))
      var expected = ""
      onMain {
        let first = controller.testFirstField, confirmation = controller.testConfirmationField
        if state == "spaces-after-required" { controller.testSubmit() }
        if state != "required" {
          first.text = state.hasPrefix("spaces") ? " public fixture " : "public fixture"
          confirmation.text = first.text
          first.sendActions(for: .editingChanged)
        }
        switch state {
        case "composition":
          controller.testMarkedText = { true }; controller.testSubmit()
          expected = IOSNativeCopy.passphraseFinishBoth
        case "invalid":
          sessions.passphraseSubmitOverride = { 1 }; controller.testSubmit()
          expected = IOSNativeCopy.passphraseInvalid
        case "required":
          controller.testSubmit(); expected = IOSNativeCopy.passphraseRequired
        case "resource-limit":
          first.text = String(repeating: "a", count: 1025); confirmation.text = first.text
          controller.testSubmit(); expected = IOSNativeCopy.passphraseTooLongRetry
        case "spaces", "spaces-after-required": expected = IOSNativeCopy.passphraseSpaceWarning
        default:
          controller.testPresentUnreadableInput(); expected = IOSNativeCopy.passphraseUnreadable
        }
      }
      let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        var matches = false
        self.onMain {
          matches = state.hasPrefix("spaces") ? controller.testSpaceWarningVisible : controller.testError == expected
        }
        return matches
      }, object: nil)
      wait(for: [ready], timeout: 8)
      XCTAssertTrue(NativePolishCapture.keyboardVisible(controller, true))
      try polishOnMain {
        controller.view.layoutIfNeeded()
        let labels = NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UILabel }
        XCTAssertEqual(labels.filter { $0.text == IOSNativeCopy.passphraseExplanation }.count, 1)
        XCTAssertFalse(labels.contains { $0.text == IOSNativeCopy.passphraseTypoNote })
        let filled = state == "composition" || state.hasPrefix("spaces")
        XCTAssertEqual(controller.testSubmitButton.isEnabled, filled, "\(state) / \(profile.name)")
        for field in [controller.testFirstField, controller.testConfirmationField] {
          XCTAssertTrue(field.isSecureTextEntry)
          XCTAssertEqual(field.textContentType, .oneTimeCode)
          XCTAssertEqual(field.placeholder, field === controller.testFirstField
            ? IOSNativeCopy.enterPassphrase : IOSNativeCopy.enterPassphraseAgain)
          XCTAssertNil(field.rightView)
          XCTAssertEqual(field.text?.isEmpty ?? true, !filled, "\(state) / \(profile.name)")
        }
        if filled {
          XCTAssertEqual(controller.testFirstField.text, state.hasPrefix("spaces") ? " public fixture " : "public fixture")
        }
        XCTAssertEqual(sessions.passphraseSubmits, state == "invalid" ? 1 : 0)
        XCTAssertEqual(keychain.readPolicies.count, baselineReads)
        if state == "spaces-after-required" {
          XCTAssertEqual(controller.testError, IOSNativeCopy.passphraseRequired)
        }
        let target = state.hasPrefix("spaces") ? controller.testSpaceWarningView : controller.testErrorLabel
        XCTAssertGreaterThan(target.bounds.height, 0)
        let scroll = controller.testScrollView
        let rect = target.convert(target.bounds, to: scroll)
        let viewport = scroll.bounds.inset(by: scroll.adjustedContentInset)
        if rect.height <= viewport.height - 64 {
          XCTAssertGreaterThanOrEqual(rect.minY, viewport.minY)
          XCTAssertLessThanOrEqual(rect.maxY, viewport.maxY)
          for edge in scroll.subviews where edge.layer is CAGradientLayer && !edge.isHidden {
            XCTAssertFalse(rect.intersects(edge.frame), "Current feedback must clear the scroll fade")
          }
        } else {
          XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
        }
        let action = controller.testSubmitButton.convert(controller.testSubmitButton.bounds, to: controller.view)
        XCTAssertLessThanOrEqual(action.maxY, controller.view.keyboardLayoutGuide.layoutFrame.minY - 15)
        try NativePolishCapture.record("hidden-\(state)", profile: profile, controller: controller, test: self)
        controller.close()
      }
      wait(for: [done], timeout: 8)
      onMain {
        XCTAssertEqual(sessions.passphraseCancels, 1)
        XCTAssertEqual(coordinator.passphraseContextKind(), .base)
        window.isHidden = true; window.rootViewController = nil; previous?.makeKey()
      }
    }
  }

  func testHiddenVaultEntryFitsAboveKeyboardAt375Points() throws {
    let profile = NativePolishCapture.Profile(
      name: "group-e-375-light", width: 375, height: 812, style: .light, category: .large)
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator)
    let shown = expectation(description: "hidden entry shown")
    let done = expectation(description: "hidden entry cleaned up")
    var window: UIWindow!, previous: UIWindow?, controller: IOSPassphraseViewController!
    try polishOnMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      window = UIWindow(windowScene: scene); window.overrideUserInterfaceStyle = .light
      let presenter = UIViewController(); window.rootViewController = presenter; window.makeKeyAndVisible()
      controller = IOSPassphraseViewController(id: "public-hidden-entry-layout", coordinator: coordinator,
        storageOwner: try coordinator.storageGate.reserveOwner()) { _ in done.fulfill() }
      controller.setTestCapture { .safe }; controller.testFocus = { _ in }
      if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = .large }
      presenter.present(controller, animated: false) { shown.fulfill() }
    }
    wait(for: [shown], timeout: 8)
    defer {
      onMain { controller.close() }
      wait(for: [done], timeout: 8)
      onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
    }
    NativePolishCapture.awaitEntryEndpoint(controller: controller, test: self)
    onMain {
      NativePolishCapture.apply(profile, to: controller)
      XCTAssertTrue(controller.testFirstField.becomeFirstResponder())
    }
    let keyboardShown = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      var shown = false
      self.onMain {
        controller.view.layoutIfNeeded()
        shown = controller.view.keyboardLayoutGuide.layoutFrame.height > controller.view.safeAreaInsets.bottom + 100
      }
      return shown
    }, object: nil)
    wait(for: [keyboardShown], timeout: 8)
    try polishOnMain {
      let scroll = controller.testScrollView
      XCTAssertEqual(scroll.contentOffset.y, -scroll.adjustedContentInset.top, accuracy: 1)
      for group in [controller.testFirstGroup, controller.testConfirmationGroup] {
        XCTAssertGreaterThanOrEqual(group.bounds.height, 72)
        XCTAssertEqual(group.bounds.width, 327, accuracy: 1)
      }
      let labels = NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UILabel }
      let intro = try XCTUnwrap(labels.first { $0.text == IOSNativeCopy.passphraseExplanation })
      XCTAssertTrue(intro.text?.contains("a typo opens an empty vault") == true)
      XCTAssertFalse(labels.contains { $0.text == IOSNativeCopy.passphraseTypoNote })
      XCTAssertEqual(intro.textAlignment, .center)
      XCTAssertEqual(intro.textColor, IOSRecoveryStyle.secondary)
      XCTAssertEqual(intro.font, IOSVaultFoundation.body.font(compatibleWith: intro.traitCollection))
      let introInScroll = intro.convert(intro.bounds, to: scroll)
      let firstCard = controller.testFirstGroup.convert(controller.testFirstGroup.bounds, to: scroll)
      let confirmationCard = controller.testConfirmationGroup.convert(controller.testConfirmationGroup.bounds, to: scroll)
      XCTAssertEqual(introInScroll.minY, 16, accuracy: 0.5)
      XCTAssertEqual(firstCard.minY - introInScroll.maxY, 28, accuracy: 0.5)
      XCTAssertEqual(confirmationCard.minY - firstCard.maxY, 12, accuracy: 0.5)
      XCTAssertEqual(controller.testFirstLabel.text, "Extra word")
      XCTAssertEqual(controller.testConfirmationLabel.text, "Confirm extra word")
      XCTAssertEqual(controller.testFirstField.placeholder, "Extra word")
      XCTAssertEqual(controller.testConfirmationField.placeholder, "Enter it again")
      let introRect = intro.convert(intro.bounds, to: controller.view)
      let submitRect = controller.testSubmitButton.convert(controller.testSubmitButton.bounds, to: controller.view)
      XCTAssertLessThanOrEqual(introRect.maxY, scroll.frame.maxY - 32)
      XCTAssertLessThan(introRect.maxY, submitRect.minY)
      XCTAssertLessThanOrEqual(submitRect.maxY, controller.view.keyboardLayoutGuide.layoutFrame.minY - 16)
      XCTAssertTrue(controller.testFirstField.isSecureTextEntry)
      XCTAssertTrue(controller.testConfirmationField.isSecureTextEntry)
      XCTAssertEqual(sessions.passphraseSubmits, 0)
    }
    try polishOnMain {
      try NativePolishCapture.record("group-e-hidden-entry", profile: profile,
        controller: controller, test: self)
    }
  }

  func testN1PassphraseCatalog() throws {
    for profile in NativePolishCapture.n1Profiles {
      let (coordinator, keychain, directory) = try actualMultiWalletCoordinator(
        sessions: FaultVaultSessions())
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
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
      try NativePolishCapture.captureState("passphrase-entry", profile: profile, controller: controller, test: self, keyboard: !NativePolishCapture.rules, field: controller.testFirstField)
      try polishOnMain { controller.testSubmit() }
      NativePolishCapture.awaitEntryEndpoint(controller: controller, test: self)
      try NativePolishCapture.captureState("passphrase-input-error", profile: profile, controller: controller, test: self, keyboard: !NativePolishCapture.rules, field: controller.testFirstField)
      try polishOnMain {
        controller.testFirstField.text = "public fixture"
        controller.testConfirmationField.text = "public fixture"
        controller.testFirstField.sendActions(for: .editingChanged)
      }
      if NativePolishCapture.rules {
        try NativePolishCapture.captureState("passphrase-masked", profile: profile, controller: controller, test: self)
      }
      onMain { controller.testCancelButton.sendActions(for: .touchUpInside) }
      wait(for: [done], timeout: 8)
      if NativePolishCapture.rules {
        onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        continue
      }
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
      try NativePolishCapture.captureState("passphrase-space-warning", profile: profile, controller: controller, test: self, keyboard: !NativePolishCapture.rules, field: controller.testConfirmationField)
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


  func testPolishRoundFiveNativeSystemAppearancePresentation() throws {
    for dense in (NativePolishCapture.canvas390 ? [false] : [false, true]) {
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
        let resolved = osStyle
        profile = try XCTUnwrap(NativePolishCapture.profiles.first {
          $0.style == resolved && ($0.category == .accessibilityLarge) == dense
        })
        previous = scene.windows.first { $0.isKeyWindow }
        let presenter = UIViewController()
        window = UIWindow(windowScene: scene); window.rootViewController = presenter
        window.backgroundColor = IOSRecoveryStyle.ground; window.makeKeyAndVisible()
        controller = IOSPassphraseViewController(id: "public-theme-input", coordinator: coordinator,
          storageOwner: try coordinator.storageGate.reserveOwner()) { _ in done.fulfill() }
        controller.setTestCapture { .safe }; controller.testFocus = { _ in }
        presenter.present(controller, animated: false) { shown.fulfill() }
      }
      wait(for: [shown], timeout: 8)
      NativePolishCapture.awaitEntryEndpoint(controller: controller, test: self)
      try polishOnMain {
        XCTAssertEqual(window.overrideUserInterfaceStyle, .unspecified)
        XCTAssertTrue(controller.testFirstField.text?.isEmpty != false)
        func labels(_ view: UIView) -> [UILabel] {
          (view as? UILabel).map { [$0] } ?? view.subviews.flatMap(labels)
        }
        let heading = try XCTUnwrap(labels(controller.view).first {
          $0.accessibilityIdentifier == IOSNativeAccessibilityID.passphraseScreen
        })
        XCTAssertEqual(heading.textAlignment, .center)
        XCTAssertEqual(heading.font, IOSVaultFoundation.title.font(compatibleWith: heading.traitCollection))
        XCTAssertTrue(coordinator.isBusy)
        try NativePolishCapture.record("theme-" + (osStyle == .dark ? "dark" : "light") + "-empty-passphrase", profile: profile,
          controller: controller, test: self, setAppearance: false)
        XCTAssertEqual(controller.overrideUserInterfaceStyle, .unspecified)
        let resolved = osStyle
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
        attachment.name = "theme-" + (osStyle == .dark ? "dark" : "light") + "-privacy-cover-" + profile.name + ".png"
        attachment.lifetime = .keepAlways; add(attachment)
        let observation: [String: Any] = ["mode": (osStyle == .dark ? "dark" : "light"), "osStyle": osStyle.rawValue,
          "windowOverride": window.overrideUserInterfaceStyle.rawValue,
          "resolvedStyle": controller.traitCollection.userInterfaceStyle.rawValue,
          "profile": profile.name, "syntheticCaptureSafety": true, "osPrompt": false,
          "emptyInputOnly": true, "sameController": window.rootViewController?.presentedViewController === controller,
          "ownerStillPresent": coordinator.isBusy, "coverAlpha": cover.alpha]
        let receipt = XCTAttachment(data: try JSONSerialization.data(withJSONObject: observation,
          options: [.sortedKeys]), uniformTypeIdentifier: "public.json")
        receipt.name = "theme-observation-" + (osStyle == .dark ? "dark" : "light") + "-" + profile.name + ".json"
        receipt.lifetime = .keepAlways; add(receipt)
        controller.close()
      }
      wait(for: [done], timeout: 8)
      onMain { window.isHidden = true; previous?.makeKeyAndVisible() }
    }
  }

  func testPolishRoundFivePassphraseFailurePresentation() throws {
    for profile in NativePolishCapture.profiles {
      for label in ["mismatch"] {
        let sessions = FaultVaultSessions()
        let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
        defer {
          XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
          try? FileManager.default.removeItem(at: directory)
        }
        onMain { coordinator.didBecomeActive() }
        let shown = expectation(description: "public passphrase error baseline shown")
        let done = expectation(description: "public passphrase error baseline closed")
        var window: UIWindow!, previous: UIWindow?, controller: IOSPassphraseViewController!
        var terminal: IOSVaultFailure?
        try polishOnMain {
          let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
          previous = scene.windows.first { $0.isKeyWindow }
          let presenter = UIViewController()
          window = UIWindow(windowScene: scene); window.overrideUserInterfaceStyle = profile.style
          window.rootViewController = presenter; window.makeKeyAndVisible()
          controller = IOSPassphraseViewController(id: "r5-public-passphrase", coordinator: coordinator,
            storageOwner: try coordinator.storageGate.reserveOwner()) { result in
              terminal = result.failure
              done.fulfill()
            }
          controller.setTestCapture { .safe }; controller.testFocus = { _ in }
          presenter.present(controller, animated: false) { shown.fulfill() }
        }
        wait(for: [shown], timeout: 8)
        NativePolishCapture.awaitEntryEndpoint(controller: controller, test: self)
        try polishOnMain {
          controller.testFirstField.text = String(repeating: "a", count: 1025)
          controller.testConfirmationField.text = String(repeating: "a", count: 1025)
          controller.testSubmit()
          XCTAssertEqual(controller.testError, "This extra word is too long. Enter a shorter one.")
          XCTAssertTrue(controller.testFirstField.text?.isEmpty == true)
          XCTAssertEqual(sessions.passphraseSubmits, 0)
          try NativePolishCapture.record("passphrase-too-long-" + label, profile: profile,
            controller: controller, test: self)
          controller.testFirstField.text = "public fixture"
          controller.testConfirmationField.text = "different public fixture"
          controller.testSubmit()
        }
        let mismatch = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
          var matches = false
          self.onMain { matches = controller.testError == IOSNativeCopy.passphrasesDoNotMatch }
          return matches
        }, object: nil)
        wait(for: [mismatch], timeout: 8)
        try polishOnMain {
          XCTAssertFalse(controller.testFirstField.isHidden)
          XCTAssertFalse(controller.testConfirmationField.isHidden)
          XCTAssertEqual(sessions.passphraseSubmits, 1)
          try NativePolishCapture.record("passphrase-mismatch-" + label, profile: profile,
            controller: controller, test: self)
          controller.testCancelButton.sendActions(for: .touchUpInside)
        }
        wait(for: [done], timeout: 8)
        onMain {
          XCTAssertEqual(terminal, .cancelled)
          XCTAssertEqual(sessions.passphraseSubmits, 1)
          XCTAssertEqual(coordinator.passphraseContextKind(), .base)
          window.isHidden = true; previous?.makeKeyAndVisible()
        }
        let evidence: [String: Any] = ["profile": profile.name,
          "retiredScenario": "single-wallet OS authentication denial",
          "currentFailure": "passphrase mismatch", "osPrompt": false,
          "submits": sessions.passphraseSubmits,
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
      let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: FaultVaultSessions())
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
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
        guard cells.count == 24, cells.enumerated().allSatisfy({
          $0.element.accessibilityValue == ($0.offset == 23 ? "art" : "abandon")
        }) else {
          phrase.close(); throw NSError(domain: "NonPublicPhraseCaptureRefused", code: 1)
        }
        let texts = nodes.compactMap { ($0 as? UILabel)?.text }
        XCTAssertFalse(texts.contains(IOSNativeCopy.writeDownRecoveryWordsPaper))
        XCTAssertEqual(texts.filter { $0 == IOSNativeCopy.phraseTitle }.count, 1)
        XCTAssertEqual(texts.filter { $0 == IOSNativeCopy.phraseWarning }.count, 1)
        XCTAssertFalse(texts.contains("This screen closes automatically."))
        XCTAssertFalse(texts.contains("Do not photograph or share this screen. It closes automatically."))
        try NativePolishCapture.record("recovery-words-all", profile: profile, controller: phrase, test: self)
        phrase.close()
      }
      wait(for: [done], timeout: 8)
      onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
    }
  }

  func testPolishRoundOneNativePrivateSurfaces() throws {
    for profile in NativePolishCapture.profiles {
      let sessions = FaultVaultSessions()
      let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
      defer {
        XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
        try? FileManager.default.removeItem(at: directory)
      }
      onMain { coordinator.didBecomeActive() }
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
        guard cells.count == 24, cells.enumerated().allSatisfy({
          $0.element.accessibilityValue == ($0.offset == 23 ? "art" : "abandon")
        }) else {
          phrase.close(); throw NSError(domain: "NonPublicPhraseCaptureRefused", code: 1)
        }
        try NativePolishCapture.record("recovery-words-all", profile: profile, controller: phrase, test: self)
        phrase.close()
      }
      wait(for: [phraseDone], timeout: 8)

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

  func testSetupMetadataChannelAdmitsOnlyStrictVersionTwoBeforeSelectedRead() {
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations())
    let bridge = NativeBridge(testVault: coordinator, admission: IOSRustAdmission())
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil) }
    let admitted = bridgeCall(messenger, "vaultSetupMetadataRead", ["version": 2])
    XCTAssertEqual((admitted as? FlutterError)?.code, "vault_unavailable",
      "A valid v2 request reaches the selected-context read; this fixture has no selected vault")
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
      let bridge = NativeBridge(testVault: coordinator, admission: IOSRustAdmission())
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
      let bridge = NativeBridge(testVault: coordinator, admission: IOSRustAdmission())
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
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
      let bridge = NativeBridge(testVault: coordinator, admission: admission,
        testPresentationSafe: { true }, testCameraAuthorized: { true })
      let messenger = NativeBridgeTestMessenger()
      onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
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
      let bridge = NativeBridge(testVault: coordinator, admission: admission,
        testGenericResult: { _ in nil }, testGenericReset: { verified && IOSNativeOwner.reset() })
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission, testInventory: {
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission, testInventory: {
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission, testInventory: {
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

  func testSetupFlowActualBackgroundRetiresPublicOwner() throws {
    try checkSetupFlowPublicOwner(background: true)
  }

  func testSetupIdleBackupBackgroundDeliversExactTermination() throws {
    try checkSetupCreatePublicIntroduction(interruptBackup: true)
  }

  func testSetupCreateCredentialsReturnDetachedPublicIntroductionBeforeWordReveal() throws {
    try checkSetupCreatePublicIntroduction(interruptBackup: false)
  }

  private func checkSetupCreatePublicIntroduction(interruptBackup: Bool) throws {
    let (store, _, directory) = try actualMultiWalletStore(installWallet: false)
    defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store)
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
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
    XCTAssertEqual((bridgeCall(messenger, "acknowledgeSetupFrame", first) as? [String: Any])?["acknowledged"] as? Bool, true)
    let introduction = expectation(description: "Native credentials return a detached word-free introduction")
    var snapshot: [String: Any]?
    onMain {
      messenger.holdCredentialRelease = true
      messenger.call("continueSetupFlow", arguments: first.merging([
        "method": "pin", "useBiometrics": false
      ]) { _, new in new }) { snapshot = $0 as? [String: Any]; introduction.fulfill() }
    }
    waitForWalletPIN(in: presenter)
    let recovery = try XCTUnwrap(onMainValue { presenter.presentedViewController as? IOSRecoveryViewController })
    onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: presenter) }
    let confirming = expectation(for: NSPredicate { _, _ in
      self.onMainValue { self.presentedWalletPIN(in: presenter)?.testPurpose == .confirm }
    }, evaluatedWith: presenter)
    wait(for: [confirming], timeout: 8)
    onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: presenter) }
    wait(for: [introduction], timeout: 12)
    XCTAssertEqual(snapshot?["phase"] as? String, "backupIntroduction")
    XCTAssertEqual(snapshot?["biometricNotice"] as? String, "none")
    XCTAssertEqual(Set(snapshot?.keys.map { $0 } ?? []),
      ["version", "id", "generation", "revision", "phase", "biometricNotice"])
    XCTAssertEqual((snapshot?["revision"] as? NSNumber)?.int64Value, 3)
    onMain {
      XCTAssertNil(presenter.presentedViewController); XCTAssertNil(recovery.viewIfLoaded?.window)
      XCTAssertTrue(recovery.view.accessibilityElementsHidden)
      XCTAssertTrue(presenter.view.accessibilityElementsHidden)
      XCTAssertFalse(NativeRecoveryTestUI.descendants(recovery.view).contains { $0 is IOSSecretWordCell })
      XCTAssertTrue(window.subviews.contains { $0.accessibilityIdentifier == "vault.native.setup_frame_cover" && $0.isOpaque && $0.alpha == 1 })
    }
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    let publicFrame = owner.merging(["revision": 3]) { _, new in new }
    let releasePending = expectation(for: NSPredicate { _, _ in
      self.onMainValue { messenger.credentialReleaseReply != nil }
    }, evaluatedWith: nil)
    wait(for: [releasePending], timeout: 2)
    XCTAssertEqual((bridgeCall(messenger, "acknowledgeSetupFrame", publicFrame) as? FlutterError)?.code, "vault_inactive",
      "A final public frame cannot retire native protection before exact secret release")
    onMain { messenger.acknowledgeCredentialRelease() }
    let released = expectation(for: NSPredicate { _, _ in
      self.onMainValue { bridge.testCredentialPrompt == nil }
    }, evaluatedWith: nil)
    wait(for: [released], timeout: 2)
    XCTAssertEqual((bridgeCall(messenger, "acknowledgeSetupFrame", publicFrame) as? [String: Any])?["acknowledged"] as? Bool, true)
    onMain { XCTAssertFalse(presenter.view.accessibilityElementsHidden) }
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
    let nativeReturned = expectation(description: "Revealed native words return only on terminal cancellation")
    var nativeResult: [String: Any]?
    onMain {
      messenger.call("continueSetupFlow", arguments: publicFrame.merging(["action": "revealWords"]) { _, new in new }) {
        nativeResult = $0 as? [String: Any]; nativeReturned.fulfill()
      }
    }
    let words = expectation(for: NSPredicate { _, _ in
      self.onMainValue {
        recovery.viewIfLoaded?.window === window && NativeRecoveryTestUI.descendants(recovery.view)
          .contains { $0.accessibilityIdentifier == IOSNativeAccessibilityID.recoveryBackupWritten }
      }
    }, evaluatedWith: recovery)
    wait(for: [words], timeout: 8)
    onMain {
      XCTAssertFalse(recovery.view.accessibilityElementsHidden)
      XCTAssertEqual(NativeRecoveryTestUI.descendants(recovery.view).filter { $0 is IOSSecretWordCell }.count, 24)
    }
    let terminal = try XCTUnwrap(bridgeCall(messenger, "cancelSetupFlow", owner) as? [String: Any])
    wait(for: [nativeReturned], timeout: 8)
    XCTAssertEqual(terminal["phase"] as? String, "cancelled")
    XCTAssertEqual(nativeResult?["phase"] as? String, "cancelled")
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testSetupInitialFrameCoverExistsBeforeAdmissionResetAndExactAckReleasesIt() throws {
    try checkSetupInitialFrameCover(.release)
  }

  func testSetupInitialFrameAckRefusesMissingAndWrongWindowCover() throws {
    try checkSetupInitialFrameCover(.displaced)
  }

  func testSetupInitialFrameCancellationRestoresPriorAccessibilityWithoutSecretUI() throws {
    try checkSetupInitialFrameCover(.cancel)
  }

  func testSetupInitialFrameExpiryDrainsOwnerBeforeRestoringAccessibility() throws {
    try checkSetupInitialFrameCover(.expiry)
  }

  func testSetupInitialFramePreAdmissionRefusalRemovesOnlyItsCover() throws {
    try checkSetupInitialFrameCover(.refused)
  }

  private enum InitialSetupCoverCheck { case release, displaced, cancel, expiry, refused }

  private func checkSetupInitialFrameCover(_ check: InitialSetupCoverCheck) throws {
    let (store, _, directory) = try actualMultiWalletStore(installWallet: false)
    defer { try? store.lockUntilSettled(); try? FileManager.default.removeItem(at: directory) }
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store)
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testInventory: check == .refused ? { .locked } : nil,
      testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    var window: UIWindow!, other: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    var admissionObservedCover = false
    var observer: NSObjectProtocol?
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      window = UIWindow(windowScene: scene); other = UIWindow(windowScene: scene)
      presenter = UIViewController(); window.rootViewController = presenter; window.makeKeyAndVisible()
      presenter.view.accessibilityElementsHidden = false
      observer = NotificationCenter.default.addObserver(forName: NativeBridge.custodyAdmission,
        object: nil, queue: .main) { _ in
          admissionObservedCover = window.subviews.last?.accessibilityIdentifier == "vault.native.setup_frame_cover"
            && presenter.view.accessibilityElementsHidden
        }
      messenger.configure(bridge, presenter: presenter); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer {
      onMain {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        window.isHidden = true; window.rootViewController = nil
        other.isHidden = true; previous?.makeKey()
      }
    }
    let id = String(repeating: "c", count: 64)
    let beginResult = bridgeCall(messenger, "beginSetupFlow", ["version": 1, "id": id,
      "mode": "create", "profile": "ios-keychain-device-passcode"])
    if check == .refused {
      XCTAssertNotNil(beginResult as? FlutterError)
      onMain {
        XCTAssertNil(presenter.presentedViewController)
        XCTAssertFalse(presenter.view.accessibilityElementsHidden)
        XCTAssertFalse(window.subviews.contains { $0.accessibilityIdentifier == "vault.native.setup_frame_cover" })
        XCTAssertFalse(bridge.hasPrivatePresentation)
      }
      let released = try coordinator.storageGate.reserveOwner(); released.close()
      XCTAssertFalse(coordinator.hasCleanupFault)
      return
    }
    let begun = try XCTUnwrap(beginResult as? [String: Any])
    let owner: [String: Any] = ["version": 1, "id": id, "generation": try XCTUnwrap(begun["generation"])]
    let ack = owner.merging(["revision": 1]) { _, new in new }
    // Check no-cover refusal even on the unfixed bridge, independently of the
    // assertion that initial admission has an actual cover.
    var cover: UIView?
    onMain {
      cover = window.subviews.first { $0.accessibilityIdentifier == "vault.native.setup_frame_cover" }
      XCTAssertNil(presenter.presentedViewController)
      XCTAssertTrue(admissionObservedCover, "Opaque ground and accessibility exclusion must precede native reset")
    }
    switch check {
    case .release:
      try onMain {
        let cover = try XCTUnwrap(cover)
        XCTAssertTrue(cover.isOpaque); XCTAssertEqual(cover.alpha, 1)
        XCTAssertFalse(cover.isHidden); XCTAssertTrue(cover.superview === window)
        XCTAssertEqual(cover.bounds.size, window.bounds.size)
      }
      XCTAssertNotNil(bridgeCall(messenger, "acknowledgeSetupFrame", owner.merging(["revision": 2]) { _, new in new }) as? FlutterError)
      onMain { XCTAssertTrue(presenter.view.accessibilityElementsHidden); XCTAssertEqual(cover?.alpha, 1) }
      XCTAssertEqual((bridgeCall(messenger, "acknowledgeSetupFrame", ack) as? [String: Any])?["acknowledged"] as? Bool, true)
      XCTAssertEqual((bridgeCall(messenger, "acknowledgeSetupFrame", ack) as? [String: Any])?["acknowledged"] as? Bool, true)
      onMain { XCTAssertFalse(presenter.view.accessibilityElementsHidden) }
    case .displaced:
      onMain { cover?.removeFromSuperview() }
      XCTAssertNotNil(bridgeCall(messenger, "acknowledgeSetupFrame", ack) as? FlutterError)
      onMain { if let cover { other.addSubview(cover) }; other.isHidden = false }
      XCTAssertNotNil(bridgeCall(messenger, "acknowledgeSetupFrame", ack) as? FlutterError)
      onMain { XCTAssertTrue(presenter.view.accessibilityElementsHidden) }
    case .cancel:
      onMain { XCTAssertTrue(presenter.view.accessibilityElementsHidden) }
    case .expiry:
      let expired = expectation(description: "Initial public frame deadline")
      DispatchQueue.main.asyncAfter(deadline: .now() + IOSSetupFlowOwner.frameBudget + 0.3) { expired.fulfill() }
      wait(for: [expired], timeout: IOSSetupFlowOwner.frameBudget + 3)
      XCTAssertNotNil(bridgeCall(messenger, "acknowledgeSetupFrame", ack) as? FlutterError)
    case .refused: XCTFail("Refused admission cannot publish an owner")
    }
    let terminal = try XCTUnwrap(bridgeCall(messenger, "cancelSetupFlow", owner) as? [String: Any])
    XCTAssertEqual(terminal["phase"] as? String, check == .expiry ? "failed" : "cancelled")
    if check == .expiry { XCTAssertEqual(terminal["code"] as? String, "vault_expired") }
    onMain {
      XCTAssertNil(presenter.presentedViewController)
      XCTAssertFalse(presenter.view.accessibilityElementsHidden)
      XCTAssertNil(cover?.superview, "Exact cleanup must remove only the setup-owned cover")
      XCTAssertFalse(bridge.hasPrivatePresentation)
    }
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  private func checkSetupFlowPublicOwner(background: Bool) throws {
    let (store, keychain, directory) = try actualMultiWalletStore(installWallet: false)
    defer {
      try? store.lockUntilSettled()
      try? FileManager.default.removeItem(at: directory)
    }
    let rootBefore = keychain.syntheticRecord()
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store)
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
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
      XCTAssertEqual((bridgeCall(messenger, "acknowledgeSetupFrame", ack) as? [String: Any])?["acknowledged"] as? Bool, true)
      onMain { bridge.resetSensitiveState() }
      wait(for: [terminated], timeout: 8)
      XCTAssertEqual(termination?["id"] as? String, id)
      XCTAssertEqual((termination?["generation"] as? NSNumber)?.int64Value, generation)
      XCTAssertEqual(termination?["code"] as? String, "vault_recovery_interrupted")
      let terminal = try XCTUnwrap(bridgeCall(messenger, "cancelSetupFlow", owner) as? [String: Any])
      XCTAssertEqual(terminal["phase"] as? String, "failed")
      XCTAssertEqual(terminal["code"] as? String, "vault_recovery_interrupted")
    } else {
      let ack = owner.merging(["revision": Int64(1)]) { _, new in new }
      XCTAssertEqual((bridgeCall(messenger, "acknowledgeSetupFrame", ack) as? [String: Any])?["acknowledged"] as? Bool, true)
      let returned = expectation(description: "Set Back returns the same admitted public owner")
      var choice: [String: Any]?
      onMain {
        messenger.call("continueSetupFlow", arguments: ack.merging([
          "method": "pin", "useBiometrics": false
        ]) { _, new in new }) { choice = $0 as? [String: Any]; returned.fulfill() }
      }
      waitForWalletPIN(in: presenter)
      onMain {
        enterWalletPIN([1, 2], in: presenter)
        let pin = presentedWalletPIN(in: presenter)!
        // Partial digits are retained only by Flutter and never submitted.
        XCTAssertEqual(messenger.credentialFrame?["purpose"] as? String, "set")
        XCTAssertEqual(requestCredentialBack(pin), .accepted)
      }
      wait(for: [returned], timeout: 5)
      XCTAssertEqual(choice?["phase"] as? String, "lockChoice")
      XCTAssertEqual((choice?["generation"] as? NSNumber)?.int64Value, generation)
      XCTAssertEqual((choice?["revision"] as? NSNumber)?.int64Value, 3)
      onMain { XCTAssertNil(presenter.presentedViewController) }
      expectRemovalBlocked(coordinator.storageGate, by: .busy)
      XCTAssertTrue(rootBefore == keychain.syntheticRecord())
      let resumed = owner.merging(["revision": Int64(3)]) { _, new in new }
      XCTAssertEqual((bridgeCall(messenger, "acknowledgeSetupFrame", resumed) as? [String: Any])?["acknowledged"] as? Bool, true)
      let passwordReturned = expectation(description: "Same owner resumes password then returns to Lock")
      var passwordChoice: [String: Any]?
      onMain {
        messenger.call("continueSetupFlow", arguments: resumed.merging([
          "method": "password", "useBiometrics": false
        ]) { _, new in new }) { passwordChoice = $0 as? [String: Any]; passwordReturned.fulfill() }
      }
      waitForWalletPIN(in: presenter)
      try onMain {
        let pin = try XCTUnwrap(presentedWalletPIN(in: presenter))
        XCTAssertEqual(pin.testMethod, .password)
        XCTAssertEqual(messenger.credentialFrame?["purpose"] as? String, "set")
        XCTAssertEqual(messenger.credentialFrame?["method"] as? String, "password")
        XCTAssertEqual(requestCredentialBack(pin), .accepted)
      }
      wait(for: [passwordReturned], timeout: 5)
      XCTAssertEqual((passwordChoice?["generation"] as? NSNumber)?.int64Value, generation)
      XCTAssertEqual((passwordChoice?["revision"] as? NSNumber)?.int64Value, 5)
      XCTAssertEqual(passwordChoice?["method"] as? String, "password")
      XCTAssertTrue(rootBefore == keychain.syntheticRecord())
      // Cancellation is valid before the returned public frame has been ACKed.
      let terminal = try XCTUnwrap(bridgeCall(messenger, "cancelSetupFlow", owner) as? [String: Any])
      XCTAssertEqual(terminal["phase"] as? String, "cancelled")
      wait(for: [terminated], timeout: 8)
      XCTAssertEqual(termination?["phase"] as? String, "cancelled")
      let nextID = String(repeating: "8", count: 64)
      let successor = try XCTUnwrap(bridgeCall(messenger, "beginSetupFlow", ["version": 1, "id": nextID,
        "mode": "create", "profile": "ios-keychain-device-passcode"]) as? [String: Any])
      let nextGeneration = try XCTUnwrap((successor["generation"] as? NSNumber)?.int64Value)
      XCTAssertGreaterThan(nextGeneration, generation)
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
  }

  func testRecoveryPreflightRetainsRootThroughRefusedPresentationReply() throws {
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate(), keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate)
    let entered = expectation(description: "recovery preflight admitted"), replied = expectation(description: "no presenter reply")
    let release = DispatchSemaphore(value: 0)
    let bridge = NativeBridge(testVault: coordinator, admission: admission, testPresentationSafe: { true }, testInventory: {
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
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
    let (coordinator, _, store, directory) = try actualMultiWalletCoordinatorWithStore(
      sessions: FaultVaultSessions(), admission: admission)
    defer { try? FileManager.default.removeItem(at: directory) }
    let bridge = NativeBridge(testVault: coordinator, admission: admission, testPresentationSafe: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    installFixedSelectedReauthorization(on: coordinator, store: store)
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

  func testPassphraseFocusedCardsClearDockAcrossKeyboardAndDynamicTypeChanges() throws {
    guard #available(iOS 17.0, *) else {
      throw XCTSkip("This geometry case requires native content-size trait overrides")
    }
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator)
    let baselineReads = keychain.readPolicies.count
    let shown = expectation(description: "empty focused-card entry presented")
    let done = expectation(description: "focused-card entry cancelled and drained")
    var controller: IOSPassphraseViewController!, window: UIWindow!, previous: UIWindow?
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      window = UIWindow(windowScene: scene)
      let presenter = UIViewController(); window.rootViewController = presenter; window.makeKeyAndVisible()
      controller = IOSPassphraseViewController(id: "public-empty-focused-card", coordinator: coordinator,
        storageOwner: try coordinator.storageGate.reserveOwner()) { result in
          XCTAssertEqual(result.failure, .cancelled); done.fulfill()
        }
      controller.setTestCapture { .safe }; controller.testFocus = { _ in }
      controller.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
      presenter.present(controller, animated: false) { shown.fulfill() }
    }
    wait(for: [shown], timeout: 8)
    defer {
      onMain { controller.close() }
      wait(for: [done], timeout: 8)
      onMain {
        XCTAssertEqual(sessions.passphraseCancels, 1)
        XCTAssertEqual(sessions.passphraseSubmits, 0)
        XCTAssertEqual(keychain.readPolicies.count, baselineReads)
        XCTAssertEqual(coordinator.passphraseContextKind(), .base)
        window.isHidden = true; window.rootViewController = nil; previous?.makeKey()
      }
    }
    let entrySettled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      self.onMainValue { controller.testScrollView.transform.isIdentity && controller.testScrollView.alpha > 0.99 }
    }, object: nil)
    wait(for: [entrySettled], timeout: 8)
    onMain {
      controller.view.frame = CGRect(x: 0, y: 0, width: 320, height: 740)
      controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
      XCTAssertGreaterThanOrEqual(controller.testFirstField.font!.pointSize / 17, 2)
      XCTAssertTrue(controller.testFirstField.becomeFirstResponder())
    }
    func expectVisible(_ field: UITextField, card: UIView, _ stage: String) {
      func facts() -> [String: Any] {
        self.onMainValue {
          controller.view.layoutIfNeeded()
          let scroll = controller.testScrollView
          let viewport = scroll.convert(scroll.bounds.inset(by: scroll.adjustedContentInset), to: window)
          let rect = card.convert(card.bounds, to: window)
          let entry = field.convert(field.bounds, to: window)
          let dockView = controller.testSubmitButton.superview!
          let dock = dockView.convert(dockView.bounds, to: window)
          let keyboard = controller.view.keyboardLayoutGuide.layoutFrame.intersection(controller.view.bounds)
          let top = viewport.minY + min(24, viewport.height / 2)
          let bottom = min(viewport.maxY - min(32, viewport.height / 2), dock.minY - 12)
          let cardFits = rect.height <= bottom - top
          let target = cardFits ? rect : entry
          let feedback = controller.testErrorLabel
          let guidance = feedback.convert(feedback.bounds, to: window)
          func clear(_ frame: CGRect) -> Bool { frame.minY >= top - 0.5 && frame.maxY <= bottom + 0.5 }
          return ["stage": stage, "coordinate_space": "window", "public_empty_fixture": true,
            "actual_body_text_scale": field.font!.pointSize / 17,
            "card_can_fit": cardFits, "whole_card_clear": clear(rect), "entry_clear": clear(entry),
            "expected_target": cardFits ? "whole-card" : "entry-line-physical-limit",
            "expected_visible": field.isFirstResponder && keyboard.height > controller.view.safeAreaInsets.bottom + 100 && clear(target),
            "card_min_y": rect.minY, "card_max_y": rect.maxY, "card_height": rect.height,
            "entry_min_y": entry.minY, "entry_max_y": entry.maxY,
            "clear_min_y": top, "clear_max_y": bottom, "clear_height": bottom - top,
            "dock_top": dock.minY, "dock_clearance": dock.minY - rect.maxY,
            "guidance_fits_with_card": !feedback.isHidden && rect.union(guidance).height <= bottom - top,
            "guidance_clear": clear(guidance), "guidance_min_y": guidance.minY, "guidance_max_y": guidance.maxY]
        }
      }
      func isVisible() -> Bool { facts()["expected_visible"] as? Bool == true }
      let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in isVisible() }, object: nil)
      XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 8), .completed, stage)
      let stable = expectation(description: "focused card stays clear after caret/keyboard settling")
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
        XCTAssertTrue(isVisible(), stage); stable.fulfill()
      }
      wait(for: [stable], timeout: 2)
      let packet = facts()
      let attachment = XCTAttachment(data: try! JSONSerialization.data(withJSONObject: packet, options: [.sortedKeys]),
        uniformTypeIdentifier: "public.json")
      attachment.name = "focused-card-" + stage.replacingOccurrences(of: " ", with: "-") + ".json"
      attachment.lifetime = .keepAlways; add(attachment)
      if packet["guidance_fits_with_card"] as? Bool == true {
        XCTAssertEqual(packet["guidance_clear"] as? Bool, true, stage)
      }
      onMain {
        XCTAssertTrue(controller.testFirstField.text?.isEmpty != false)
        XCTAssertTrue(controller.testConfirmationField.text?.isEmpty != false)
        XCTAssertTrue(controller.testFirstField.isSecureTextEntry)
        XCTAssertTrue(controller.testConfirmationField.isSecureTextEntry)
        XCTAssertFalse(controller.testSubmitButton.isEnabled)
      }
      if packet["card_can_fit"] as? Bool == false {
        var requested: CGPoint = .zero
        onMain {
          let scroll = controller.testScrollView
          let minimum = -scroll.adjustedContentInset.top
          let maximum = max(minimum, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
          let y = scroll.contentOffset.y
          requested = CGPoint(x: 0, y: min(maximum, max(minimum, y + (y + 12 <= maximum ? 12 : -12))))
          XCTAssertGreaterThan(abs(requested.y - y), 0.5)
          scroll.setContentOffset(requested, animated: false)
        }
        let manual = expectation(description: "oversized card retains manual scroll and native focus")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
          XCTAssertEqual(controller.testScrollView.contentOffset.y, requested.y, accuracy: 0.5)
          XCTAssertTrue(field.isFirstResponder); manual.fulfill()
        }
        wait(for: [manual], timeout: 2)
      }
    }
    expectVisible(controller.testFirstField, card: controller.testFirstGroup, "first card with keyboard")
    onMain { XCTAssertFalse(controller.textFieldShouldReturn(controller.testFirstField)) }
    expectVisible(controller.testConfirmationField, card: controller.testConfirmationGroup, "Next confirmation card")
    onMain { controller.testSubmit() }
    expectVisible(controller.testFirstField, card: controller.testFirstGroup, "empty-input validation refocus")
    onMain { XCTAssertTrue(controller.testConfirmationField.becomeFirstResponder()) }
    expectVisible(controller.testConfirmationField, card: controller.testConfirmationGroup, "card and current feedback")
    onMain {
      controller.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraLarge
      controller.view.setNeedsLayout()
    }
    expectVisible(controller.testConfirmationField, card: controller.testConfirmationGroup, "larger Dynamic Type")
    onMain { controller.view.endEditing(true) }
    let hidden = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      self.onMainValue {
        controller.view.layoutIfNeeded()
        let keyboard = controller.view.keyboardLayoutGuide.layoutFrame.intersection(controller.view.bounds)
        return keyboard.height <= controller.view.safeAreaInsets.bottom + 1
      }
    }, object: nil)
    wait(for: [hidden], timeout: 8)
    onMain { XCTAssertTrue(controller.testFirstField.becomeFirstResponder()) }
    expectVisible(controller.testFirstField, card: controller.testFirstGroup, "first card after keyboard returns")
    onMain {
      controller.view.frame = CGRect(x: 0, y: 0, width: 375, height: 812)
      controller.view.setNeedsLayout()
    }
    expectVisible(controller.testFirstField, card: controller.testFirstGroup, "window layout resize")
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
    let entrySettled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      var settled = false
      self.onMain {
        let scroll = controller.testScrollView
        settled = scroll.transform.isIdentity && scroll.alpha > 0.999 &&
          (scroll.layer.animationKeys()?.isEmpty ?? true)
      }
      return settled
    }, object: nil)
    wait(for: [entrySettled], timeout: 8)
    onMain {
      controller.view.layoutIfNeeded()
      let scroll = controller.testScrollView
      let submit = controller.testSubmitButton
      let cancel = controller.testCancelButton
      let submitRect = submit.convert(submit.bounds, to: controller.view)
      let cancelRect = cancel.convert(cancel.bounds, to: controller.view)
      XCTAssertGreaterThanOrEqual(submitRect.minY, scroll.frame.maxY + 3)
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
        if #available(iOS 17.0, *) { XCTAssertEqual(field.inlinePredictionType, .no) }
        XCTAssertNil(field.restorationIdentifier)
        XCTAssertEqual(field.borderStyle, .none)
        XCTAssertEqual(field.backgroundColor, .clear)
        XCTAssertEqual(field.layer.cornerRadius, 0)
        XCTAssertNil(field.leftView)
        XCTAssertNil(field.rightView)
      }
      XCTAssertEqual(controller.testFirstField.placeholder, "Extra word")
      XCTAssertEqual(controller.testConfirmationField.placeholder, "Enter it again")
      XCTAssertEqual(controller.testFirstField.accessibilityLabel, "Extra word")
      XCTAssertEqual(controller.testConfirmationField.accessibilityLabel, "Confirm extra word")
      XCTAssertEqual(controller.testFirstField.returnKeyType, .next)
      XCTAssertEqual(controller.testConfirmationField.returnKeyType, .done)
      XCTAssertEqual(controller.testFirstLabel.text, "Extra word")
      XCTAssertEqual(controller.testConfirmationLabel.text, "Confirm extra word")
      XCTAssertFalse(controller.testFirstLabel.isAccessibilityElement)
      XCTAssertFalse(controller.testConfirmationLabel.isAccessibilityElement)
      XCTAssertTrue(controller.testFirstLabel.accessibilityElementsHidden)
      XCTAssertTrue(controller.testConfirmationLabel.accessibilityElementsHidden)
      for label in [controller.testFirstLabel, controller.testConfirmationLabel] {
        XCTAssertEqual(label.font, IOSVaultFoundation.footnote.font(compatibleWith: label.traitCollection))
      }
      for group in [controller.testFirstGroup, controller.testConfirmationGroup] {
        XCTAssertEqual(group.backgroundColor, IOSRecoveryStyle.base)
        XCTAssertEqual(group.layer.cornerRadius, 16)
        XCTAssertEqual(group.layer.borderWidth, 3)
      }
      for field in [controller.testFirstField, controller.testConfirmationField] {
        XCTAssertEqual(field.bounds.height, ceil(field.font!.pointSize * 24 / 17) + 8, accuracy: 0.5)
        XCTAssertEqual(field.attributedPlaceholder?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont, field.font)
      }
      controller.view.layoutIfNeeded()
      XCTAssertGreaterThan(controller.testFirstLabel.intrinsicContentSize.height, 0)
      XCTAssertGreaterThan(controller.testConfirmationLabel.intrinsicContentSize.height, 0)
      XCTAssertTrue(controller.testFirstLabel.isDescendant(of: controller.testScrollView))
      XCTAssertTrue(controller.testConfirmationLabel.isDescendant(of: controller.testScrollView))
      XCTAssertTrue(controller.testFirstField.isDescendant(of: controller.testScrollView))
      XCTAssertFalse(controller.testSubmitButton.isDescendant(of: controller.testScrollView))
      XCTAssertFalse(controller.testCancelButton.isDescendant(of: controller.testScrollView))
      XCTAssertEqual(controller.testSubmitButton.configuration?.title, "Open")
      XCTAssertFalse(controller.testSubmitButton.isEnabled)
      XCTAssertTrue(controller.testCancelButton.superview === controller.view)
      XCTAssertFalse(controller.testSubmitButton.superview === controller.testCancelButton.superview)
      let safe = controller.view.safeAreaLayoutGuide.layoutFrame
      let navigationTitle = controller.testNavigationTitle
      let navigationBar = navigationTitle.superview!
      XCTAssertEqual(navigationTitle.text, "Open hidden vault")
      XCTAssertEqual(navigationTitle.numberOfLines, 0)
      XCTAssertEqual(navigationTitle.lineBreakMode, .byWordWrapping)
      XCTAssertEqual(navigationTitle.font, IOSVaultFoundation.headline.font(compatibleWith: navigationTitle.traitCollection))
      XCTAssertEqual(navigationBar.frame.minY, safe.minY)
      XCTAssertGreaterThanOrEqual(navigationBar.frame.height, 52)
      XCTAssertEqual(cancel.center.y, navigationBar.frame.midY)
      XCTAssertEqual(cancelRect.size, CGSize(width: 48, height: 48))
      XCTAssertEqual(cancelRect.minX, safe.minX + 10)
      XCTAssertEqual(scroll.frame.minY, navigationBar.frame.maxY, accuracy: 0.01)
      XCTAssertGreaterThan(controller.testScrollView.contentSize.height, 0)
      XCTAssertFalse(controller.testScrollView.alwaysBounceVertical)
      XCTAssertEqual(controller.testScrollView.bounces,
        controller.testScrollView.contentSize.height > controller.testScrollView.bounds
          .inset(by: controller.testScrollView.adjustedContentInset).height + 0.5)
      XCTAssertTrue(controller.view.gestureRecognizers?.contains {
        ($0 as? UIScreenEdgePanGestureRecognizer)?.edges == .left
      } ?? false)
      controller.testSubmit()
      XCTAssertEqual(controller.testError, "Enter an extra word.")
      XCTAssertEqual(sessions.passphraseSubmits, 0)
      XCTAssertEqual(keychain.readPolicies.count, baselineReads)
      XCTAssertFalse(controller.testSubmitButton.isEnabled)
      XCTAssertFalse(controller.textFieldShouldReturn(controller.testConfirmationField))
      XCTAssertEqual(controller.testError, "Enter an extra word.")
      XCTAssertEqual(sessions.passphraseSubmits, 0)
      XCTAssertEqual(keychain.readPolicies.count, baselineReads)
      controller.testFirstField.text = "public passphrase"
      controller.testFirstField.sendActions(for: .editingChanged)
      XCTAssertFalse(controller.testSubmitButton.isEnabled)
      controller.testSubmit()
      XCTAssertEqual(controller.testError, "Enter an extra word.")
      XCTAssertEqual(sessions.passphraseSubmits, 0)
      XCTAssertEqual(keychain.readPolicies.count, baselineReads)
      controller.testFirstField.text = ""
      controller.testConfirmationField.text = "public passphrase"
      controller.testConfirmationField.sendActions(for: .editingChanged)
      XCTAssertFalse(controller.testSubmitButton.isEnabled)
      controller.testSubmit()
      XCTAssertEqual(controller.testError, "Enter an extra word.")
      XCTAssertEqual(sessions.passphraseSubmits, 0)
      XCTAssertEqual(keychain.readPolicies.count, baselineReads)
      controller.testFirstField.text = "public passphrase"
      controller.testConfirmationField.text = "public passphrase"
      controller.testConfirmationField.sendActions(for: .editingChanged)
      XCTAssertTrue(controller.testSubmitButton.isEnabled)
      controller.testConfirmationField.text = "different public fixture"
      controller.testConfirmationField.sendActions(for: .editingChanged)
      XCTAssertFalse(controller.testSubmitButton.isEnabled, "Nonempty mismatched values cannot open")
      XCTAssertFalse(controller.textFieldShouldReturn(controller.testConfirmationField))
      XCTAssertEqual(sessions.passphraseSubmits, 0)
      XCTAssertEqual(controller.testFirstField.text, "public passphrase")
      XCTAssertEqual(controller.testConfirmationField.text, "different public fixture")
      controller.testFirstField.text = "public caf\u{00e9}"
      controller.testConfirmationField.text = "public cafe\u{0301}"
      controller.testConfirmationField.sendActions(for: .editingChanged)
      XCTAssertTrue(controller.testSubmitButton.isEnabled, "Preserve BIP39 NFKD-equivalent confirmation")
      controller.testConfirmationField.text = ""
      controller.testConfirmationField.sendActions(for: .editingChanged)
      XCTAssertFalse(controller.testSubmitButton.isEnabled)
      controller.testFirstField.text = "unfinished"
      controller.testConfirmationField.text = "unfinished"
      controller.testConfirmationField.sendActions(for: .editingChanged)
      XCTAssertTrue(controller.testSubmitButton.isEnabled)
      controller.testMarkedText = { true }
      controller.testSubmit()
      XCTAssertEqual(controller.testError, "Finish entering the extra word in both fields before continuing.")
      XCTAssertEqual(sessions.passphraseSubmits, 0)
      XCTAssertEqual(keychain.readPolicies.count, baselineReads)
      controller.testEdgeBack()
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
      XCTAssertEqual(controller.testSubmitButton.configuration?.title, "Open")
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
    try onMain {
      controller.testFirstField.text = " public"; controller.testFirstField.sendActions(for: .editingChanged)
      XCTAssertTrue(controller.testSpaceWarningVisible); XCTAssertEqual(announcements, [IOSNativeCopy.passphraseSpaceWarning])
      let warning = try XCTUnwrap(controller.testSpaceWarningView.subviews.compactMap { $0 as? UILabel }.first)
      XCTAssertEqual(warning.font.pointSize,
        UIFontMetrics(forTextStyle: .body).scaledValue(for: 16, compatibleWith: warning.traitCollection),
        accuracy: 0.01)
      XCTAssertTrue(warning.adjustsFontForContentSizeCategory)
      XCTAssertEqual(warning.numberOfLines, 0)
      controller.testFirstField.text = " public fixture"; controller.testFirstField.sendActions(for: .editingChanged)
      XCTAssertEqual(announcements.count, 1)
      controller.testFirstField.text = "public fixture"; controller.testFirstField.sendActions(for: .editingChanged)
      controller.testConfirmationField.text = " confirmation "; controller.testConfirmationField.sendActions(for: .editingChanged)
      XCTAssertFalse(controller.testSpaceWarningVisible); XCTAssertEqual(announcements.count, 1)
      controller.testFirstField.text = "public  fixture"; controller.testFirstField.sendActions(for: .editingChanged)
      XCTAssertTrue(controller.testSpaceWarningVisible); XCTAssertEqual(announcements.count, 2)
      controller.testFirstField.text = ""; controller.testFirstField.sendActions(for: .editingChanged)
      XCTAssertFalse(controller.testSpaceWarningVisible)
      controller.testSubmit(); XCTAssertEqual(controller.testError, "Enter an extra word.")
      controller.testFirstField.text = " public"; controller.testFirstField.sendActions(for: .editingChanged)
      controller.testConfirmationField.text = ""; controller.testSubmit()
      XCTAssertTrue(controller.testSpaceWarningVisible); XCTAssertEqual(announcements.count, 3)
      XCTAssertEqual(controller.testError, "Enter an extra word.")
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
      XCTAssertEqual(controller.testError, "Enter an extra word.")
      XCTAssertEqual(controller.testErrorLabel.font.pointSize, IOSRecoveryStyle.font(16, "Medium").pointSize, accuracy: 0.01)
      XCTAssertTrue(controller.testErrorLabel.adjustsFontForContentSizeCategory)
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
      XCTAssertEqual(controller.testError, "This extra word is too long. Enter a shorter one.")
      XCTAssertEqual(controller.testErrorLabel.font.pointSize, IOSRecoveryStyle.font(16, "Medium").pointSize, accuracy: 0.01)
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
        matches = controller.testError == "The entries do not match. Enter the extra word again." &&
          focus === controller.testFirstField && controller.testFirstField.isFirstResponder
      }
      return matches
    }, object: nil)
    wait(for: [mismatch], timeout: 8)
    onMain {
      controller.view.layoutIfNeeded()
      let mismatchRole = IOSVaultFoundation.TypeRole(size: 16, lineHeight: 22, weight: .medium, tracking: -0.31, tabular: false)
      XCTAssertEqual(controller.testErrorLabel.font.pointSize, mismatchRole.font(compatibleWith: controller.traitCollection).pointSize, accuracy: 0.01)
      XCTAssertFalse(controller.testErrorLabel.adjustsFontForContentSizeCategory)
      let submitRect = controller.testSubmitButton.convert(controller.testSubmitButton.bounds, to: controller.view)
      XCTAssertEqual(submitRect.minY, controller.testScrollView.frame.maxY + 4, accuracy: 1)
      XCTAssertLessThanOrEqual(submitRect.maxY, controller.view.keyboardLayoutGuide.layoutFrame.minY - 15)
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
      try NativePolishCapture.keyboardCheckpoint("passphrase-input-error-mismatch-light", test: self,
        metadata: ["public_fixture_only": true, "input_values_captured": false])
    }
    #endif
    onMain {
      XCTAssertEqual(keychain.readPolicies.count, baselineReads)
      XCTAssertEqual(sessions.passphraseSubmits, 1)
      XCTAssertFalse(controller.testFirstField.isHidden)
      XCTAssertFalse(controller.testConfirmationField.isHidden)
      XCTAssertTrue(focus === controller.testFirstField)
      XCTAssertEqual(controller.testSubmitButton.configuration?.title, "Open")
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
        visible = NativeBridgeTestMessenger.forPresenter(presenter)?.bridge?.testCredentialPrompt != nil
      }
      return visible
    }, evaluatedWith: presenter)
    wait(for: [phrasePINShown], timeout: 2)
    onMain {
      let controller = (NativeBridgeTestMessenger.forPresenter(presenter)?.bridge?.testCredentialPrompt)!
      enterWalletPIN([1, 2, 3, 4, 5, 6], in: presenter)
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
        XCTAssertEqual((target as? UILabel)?.text, IOSNativeCopy.phraseTitle)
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
        .allSatisfy { $0.accessibilityLabel?.hasPrefix("Word ") != true })
    }
    resume.signal()
    wait(for: [rendered], timeout: 8)
    onMain {
      XCTAssertTrue(controller.testShieldVisible)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view)
        .allSatisfy { $0.accessibilityLabel?.hasPrefix("Word ") != true })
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
        .filter { $0.accessibilityLabel?.hasPrefix("Word ") == true }.count, 24)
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
        .allSatisfy { $0.accessibilityLabel?.hasPrefix("Word ") != true })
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
        .allSatisfy { $0.accessibilityLabel?.hasPrefix("Word ") != true })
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
        .filter { $0.accessibilityLabel?.hasPrefix("Word ") == true }.count, 24)
      coordinator.willResignActive(allowIdleReset: false)
      controller.willResignActive()
      XCTAssertTrue(controller.testShieldVisible)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view)
        .allSatisfy {
          $0.accessibilityLabel?.hasPrefix("Word ") != true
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
        .filter { $0.accessibilityLabel?.hasPrefix("Word ") == true }.count, 24)
      NotificationCenter.default.post(name: UIApplication.userDidTakeScreenshotNotification, object: nil)
      XCTAssertTrue(controller.testShieldVisible)
      XCTAssertFalse(disabled)
      XCTAssertFalse(coordinator.phrasePresentationIsCurrent(id: "phrase-screenshot"))
      XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view)
        .allSatisfy { $0.accessibilityLabel?.hasPrefix("Word ") != true && $0.accessibilityValue == nil })
      let format = UIGraphicsImageRendererFormat()
      format.scale = 3
      let image = UIGraphicsImageRenderer(bounds: controller.view.bounds, format: format).image { _ in
        controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
      }
      let concealed = XCTAttachment(image: image)
      concealed.name = "ios-phrase-screenshot-concealed.png"
      concealed.lifetime = .keepAlways
      add(concealed)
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
    XCTAssertEqual(IOSVaultFailure.requestRefusal(29), .saplingNewFunds)
    XCTAssertEqual(IOSVaultFailure.ownerFailure(29), .saplingNewFunds)
    XCTAssertEqual(IOSVaultFailure.saplingNewFunds.channelCode, "vault_sapling_new_funds")
    XCTAssertEqual(IOSVaultFailure.requestRefusal(28), .orchardInflow)
    XCTAssertEqual(IOSVaultFailure.ownerFailure(28), .orchardInflow)
    XCTAssertEqual(IOSVaultFailure.orchardInflow.channelCode, "vault_orchard_inflow")
    XCTAssertEqual(IOSVaultFailure.requestRefusal(27), .externalSaplingRecipient)
    XCTAssertEqual(IOSVaultFailure.ownerFailure(27), .externalSaplingRecipient)
    XCTAssertEqual(IOSVaultFailure.externalSaplingRecipient.channelCode, "vault_external_sapling_recipient")
    XCTAssertEqual(IOSVaultFailure.requestRefusal(26), .roundContinuationUnavailable)
    XCTAssertEqual(IOSVaultFailure.ownerFailure(26), .roundContinuationUnavailable)
    XCTAssertEqual(IOSVaultFailure.roundContinuationUnavailable.channelCode,
                   "vault_round_continuation_unavailable")
    for status: UInt32 in [24, 25, 31] {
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
        messenger.configure(bridge, presenter: presenter)
        installFixedSelectedReauthorization(on: coordinator, store: store)
        bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
        // This fixture invokes the bridge directly instead of the scene's
        // initial activation, and has no credential route to acknowledge.
        IOSScanPreviewHost.removePrivacyCoverIfSafe(in: window, captureSafe: true,
          cleanupRequiresCover: bridge.requiresPrivacyCover)
      }
      let activated = expectation(for: NSPredicate { _, _ in
        self.onMainValue { window.viewWithTag(IOSScanPreviewHost.privacyCoverTag) == nil }
      }, evaluatedWith: nil)
      // XCTest's predicate polling must outlive its first polling interval;
      // the actual native fade duration is checked by the cover suite.
      wait(for: [activated], timeout: 2)
      onMain {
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
          $0.accessibilityLabel?.hasPrefix("Word ") != true && $0.accessibilityValue == nil
        })
      }
      resume.signal()
      let visible = expectation(for: NSPredicate { _, _ in
        var ready = false
        self.onMain {
          ready = NativeRecoveryTestUI.descendants(window).filter {
            $0.accessibilityLabel?.hasPrefix("Word ") == true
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
          $0.accessibilityLabel?.hasPrefix("Word ") != true && $0.accessibilityValue == nil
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
    let firstFocused = expectation(description: "phrase grid focused")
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
        XCTAssertEqual(label?.text, IOSNativeCopy.phraseTitle)
        XCTAssertTrue(label?.accessibilityTraits.contains(.header) == true)
        XCTAssertNil(target.accessibilityValue, "Focus must not publish a recovery word")
        firstFocused.fulfill()
      }
      presenter.present(controller, animated: false, completion: { shown.fulfill() })
    }
    wait(for: [shown, firstFocused], timeout: 8)
    XCTAssertGreaterThanOrEqual(captureChecks, 6)
    onMain {
      let visualCells = NativeRecoveryTestUI.descendants(controller.view)
        .compactMap { $0 as? IOSSecretWordCell }
      let expected = (1...24).map(IOSNativeAccessibilityID.phraseWord)
      XCTAssertEqual(visualCells.compactMap(\.accessibilityIdentifier), expected)
      let grid = NativeRecoveryTestUI.descendants(controller.view)
        .compactMap { $0 as? IOSSecretWordGrid }.first
      XCTAssertEqual((grid?.accessibilityElements as? [IOSSecretWordCell])?
        .compactMap(\.accessibilityIdentifier), expected)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UIButton }
        .contains { $0.configuration?.title == IOSNativeCopy.doneViewing })
      let labels = NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UILabel }
      let cardHeaderLabels = labels.filter { $0.text == IOSNativeCopy.recoveryCardRange || $0.text == IOSNativeCopy.recoveryCardTotal }
      XCTAssertEqual(cardHeaderLabels.map(\.text), [IOSNativeCopy.recoveryCardRange])
      for label in cardHeaderLabels {
        XCTAssertEqual(label.numberOfLines, 0)
        XCTAssertEqual(label.lineBreakMode, .byWordWrapping)
        XCTAssertFalse(label.adjustsFontSizeToFitWidth)
      }
      let title = labels.first { $0.accessibilityIdentifier == IOSNativeAccessibilityID.phraseScreen }
      XCTAssertEqual(title?.text, IOSNativeCopy.phraseTitle)
      XCTAssertEqual(title?.numberOfLines, 0)
      XCTAssertEqual(title?.lineBreakMode, .byWordWrapping)
      if let title {
        XCTAssertEqual(title.font, IOSVaultFoundation.headline.font(compatibleWith: title.traitCollection))
      }
      XCTAssertFalse(labels.contains { $0.text == IOSNativeCopy.writeDownRecoveryWordsPaper })
      XCTAssertTrue(labels.contains { $0.text == "Anyone who sees these words can take your funds." })
      if let warning = labels.first(where: { $0.text == IOSNativeCopy.phraseWarning }) {
        let callout = IOSVaultFoundation.callout
        let role = IOSVaultFoundation.TypeRole(size: callout.size, lineHeight: callout.lineHeight,
          weight: .semibold, tracking: callout.tracking, tabular: callout.tabular)
        XCTAssertEqual(warning.font, role.font(compatibleWith: warning.traitCollection))
      }
      XCTAssertEqual(IOSNativeCopy.doneViewing, "Hide")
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
      messenger.configure(bridge, presenter: presenter)
      installFixedSelectedReauthorization(on: coordinator, store: store)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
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
      self.onMain { ready = NativeRecoveryTestUI.descendants(window).filter { $0.accessibilityLabel == "Word 1" }.count == 1 }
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
      XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view).allSatisfy { $0.accessibilityLabel != "Word 1" })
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
    let registry = IOSCameraAdmissionRegistry()
    let current = addressOwner(coordinator, registry: registry, clock: clock)
    _ = acceptAddress(current, registry: registry, address: receiveCases()[1]["address"] as! String)
    XCTAssertEqual(vault_viewing_invalidate(), 0)
    let denied = expectation(description: "address process view unavailable")
    onMain { current.verify(id: "address") { XCTAssertEqual($0.failure, .native); denied.fulfill() } }
    wait(for: [denied], timeout: 8)
    XCTAssertTrue(keychain.readPolicies.isEmpty)
    acknowledgeAddress(current)
    XCTAssertEqual(sessions.resets, 0)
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
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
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
    XCTAssertEqual(sessions.roundReviews, 0)
  }

  func testSelectedCameraFailureAfterFirstPresentationAllowsFreshNeutralFreeze() throws {
    try reproduceSelectedCameraFailure(firstFramePresented: true)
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true },
      testSigningRoundCancelIntake: { _ in nativeCancels += 1; return 0 })
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission)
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
    var request: IOSAccountRevealAuthorizationRequest?
    var complete: ((Result<Void, IOSVaultFailure>) -> Void)?
    let handlerEntered = expectation(description: "account handler reentered exact parent admission on main")
    handlerEntered.assertForOverFulfill = true
    let authorized = expectation(description: "fresh account authorization delivered")
    var handle: IOSVaultDisplayBuffer?
    onMain {
      coordinator.installAccountRevealAuthorization { capturedRequest, completion in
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
        handle = try? result.get().0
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
    onMain { coordinator.willResignActive() }
    XCTAssertTrue(captured.isCurrent(), "Authentication-owned inactivity preserves the exact admitted parent")
    onMain { coordinator.didBecomeActive() }
    let pin = IOSWalletPIN()
    defer { pin.erase() }
    [UInt8(1), 2, 3, 4, 5, 6].forEach { _ = pin.append($0) }
    let verified = try store.verifyAccountReveal(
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
      coordinator.installAccountRevealAuthorization { _, completion in completion(.failure(.cancelled)) }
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
    var request: IOSAccountRevealAuthorizationRequest?
    var complete: ((Result<Void, IOSVaultFailure>) -> Void)?
    let handlerEntered = expectation(description: "account handler reentered exact parent admission on main")
    handlerEntered.assertForOverFulfill = true
    let terminal = expectation(description: "background account owner drains authorization")
    var callbacks = 0
    onMain {
      coordinator.installAccountRevealAuthorization { capturedRequest, completion in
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

  func testActualReceiveAddressNeverRequestsAccountAuthorization() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer { try? FileManager.default.removeItem(at: directory) }
    let ready = expectation(description: "receive address without account authorization")
    onMain {
      coordinator.installAccountRevealAuthorization { _, _ in XCTFail("RECEIVE must not request account authorization") }
      coordinator.didBecomeActive()
      coordinator.exportAccount(id: Self.accountRevealId, kind: .receiveAddress) { result in
        XCTAssertNil(result.failure)
        XCTAssertNotNil((try? result.get())?.0?.withBytes { $0.count })
        ready.fulfill()
      }
    }
    wait(for: [ready], timeout: 8)
    XCTAssertEqual(sessions.pairingExportBegins.first?.0, IOSAccountExportKind.receiveAddress.rawValue)
    XCTAssertEqual(sessions.pairingExports, 1)
    XCTAssertEqual(sessions.pairingRenders, 0)
    discard(coordinator)
  }

  func testViewingAccountRevealExportsSingleAccountMapWithoutProtectedRead() throws {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(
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
      "walletStartHeight", "coarserFrames",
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

  func testExpiringAccountPairingDisclosureKeepsItsOriginalDeadline() throws {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(
      sessions: sessions, testLegacyKeychain: keychain)
    defer { try? FileManager.default.removeItem(at: directory) }
    onMain { coordinator.didBecomeActive() }
    sessions.pairingExportRemainingMsOverride = 2_000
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
    DispatchQueue.global().asyncAfter(deadline: .now() + 2.1) { release.signal() }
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testMultiWallet: store)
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

  func testEntryWaitingHomeSurvivesRequiredObservationReads() throws {
    try exerciseEntryWaitingPresentation(.home)
  }

  func testLiveOldEngineRetirementHidesItsRootAndRetainsTheAcceptedWorker() throws {
    try exerciseCredentialEngineReplacement(detachOldRoot: false)
  }

  func testNonEntryBackgroundRetiresOnlyAfterHiddenDrainAndRejectsOldWaitingACK() throws {
    for heldWorker in [false, true] {
      let (store, _, directory) = try actualMultiWalletStore()
      defer { try? store.lock(); try? FileManager.default.removeItem(at: directory) }
      let admission = IOSRustAdmission()
      let vault = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
        testExpectations: SyntheticVaultExpectations(), admission: admission, testMultiWallet: store)
      let bridge = NativeBridge(testVault: vault, admission: admission,
        testPresentationSafe: { true }, testMultiWallet: store)
      let messenger = NativeBridgeTestMessenger()
      let entered = expectation(description: "native worker entered")
      let terminal = expectation(description: "native worker actually drained")
      let locked = expectation(description: "actual background selection lock drained")
      let waiting = heldWorker ? nil : expectation(description: "generic waiting ACK held")
      let resume = DispatchSemaphore(value: 0)
      defer { resume.signal() }
      var terminalCount = 0, waitingCount = 0
      var oldWaitingReply: (() -> Void)?
      var window: UIWindow!, root: UIViewController!, previous: UIWindow?
      try onMain {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          .first { $0.activationState == .foregroundActive })
        previous = scene.windows.first { $0.isKeyWindow }
        root = UIViewController(); window = UIWindow(windowScene: scene)
        window.rootViewController = root; window.makeKeyAndVisible()
        messenger.publicCredentialReply = { fields, reply in
          waitingCount += 1
          var ack = fields; ack["rendered"] = true
          oldWaitingReply = { reply(ack) }; waiting?.fulfill()
        }
        messenger.outboundReply = { call, reply in
          guard call.method == "walletSelectionRetired", let fields = call.arguments as? [String: Any] else {
            reply(nil); return
          }
          reply(["version": 1, "epoch": fields["epoch"]!, "rendered": true])
        }
        messenger.configure(bridge, presenter: root)
        bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
        bridge.testMultiWalletBackgroundLockDidFinish = { locked.fulfill() }
      }
      defer { onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() } }
      let flow = IOSWalletPINAttemptFlow(purpose: .authorize,
        worker: DispatchQueue(label: "credential.background-regression"),
        presenter: { prompt in
          try bridge.presentCredential(prompt, flow: .signingPolicy, from: root,
            vault: .init(name: "Public fixture", number: 1), current: { true })
        }, attempt: { _, current in
          entered.fulfill()
          if heldWorker {
            guard resume.wait(timeout: .now() + 8) == .success else { throw IOSVaultFailure.storage }
            XCTAssertFalse(current())
            throw IOSVaultFailure.cancelled
          }
          return IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0, continuation: Data())
        })
      onMain { flow.start { _ in terminalCount += 1; terminal.fulfill() } }
      waitForWalletPIN(in: root)
      onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: root) }
      wait(for: [entered], timeout: 3)
      if let waiting { wait(for: [terminal, waiting], timeout: 3) }
      try onMain {
        bridge.willResignActive(); bridge.resetSensitiveState()
        XCTAssertTrue(bridge.requiresPrivacyCover)
        XCTAssertFalse(bridge.testCredentialInputIsActive)
        if heldWorker { XCTAssertEqual(terminalCount, 0) }
        bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
        if heldWorker {
          let early = IOSCredentialPrompt(purpose: .unlock) { _ in }
          XCTAssertThrowsError(try bridge.presentCredential(early, flow: .unlock, from: root, current: { true }))
        }
      }
      if heldWorker { resume.signal(); wait(for: [terminal], timeout: 3) }
      wait(for: [locked], timeout: 3)
      let retired = expectation(for: NSPredicate { _, _ in
        self.onMainValue { bridge.testCredentialPrompt == nil && !bridge.hasPrivatePresentation }
      }, evaluatedWith: nil)
      wait(for: [retired], timeout: 3)
      try onMain {
        XCTAssertEqual(terminalCount, 1)
        XCTAssertEqual(waitingCount, heldWorker ? 0 : 1,
          "Actual background must not create another generic waiting owner")
        XCTAssertFalse(bridge.requiresPrivacyCover)
        let successor = IOSCredentialPrompt(purpose: .unlock) { _ in }
        try bridge.presentCredential(successor, flow: .unlock, from: root, current: { true })
        oldWaitingReply?()
        XCTAssertTrue(bridge.testCredentialPrompt === successor)
        messenger.publicCredentialReply = nil
        successor.interrupt(); successor.finishPresentation()
      }
      let successorRetired = expectation(for: NSPredicate { _, _ in
        self.onMainValue { bridge.testCredentialPrompt == nil }
      }, evaluatedWith: nil)
      wait(for: [successorRetired], timeout: 3)
    }
  }

  func testDetachedOldEngineRetirementStillRequiresPermanentNativeConcealment() throws {
    try exerciseCredentialEngineReplacement(detachOldRoot: true)
  }

  private func exerciseCredentialEngineReplacement(detachOldRoot: Bool) throws {
    let admission = IOSRustAdmission()
    let vault = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testVault: vault, admission: admission, testPresentationSafe: { true })
    let oldMessenger = NativeBridgeTestMessenger(), newMessenger = NativeBridgeTestMessenger()
    var oldRoot: UIViewController!, successor: UIViewController!
    var oldWindow: UIWindow!, newWindow: UIWindow!, previous: UIWindow?
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      oldRoot = UIViewController(); oldWindow = UIWindow(windowScene: scene)
      oldWindow.rootViewController = oldRoot; oldWindow.makeKeyAndVisible()
      oldMessenger.configure(bridge, presenter: oldRoot)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      successor = UIViewController(); newWindow = UIWindow(windowScene: scene)
      newWindow.rootViewController = successor
    }
    defer {
      onMain {
        oldWindow.isHidden = true; oldWindow.rootViewController = nil
        newWindow.isHidden = true; newWindow.rootViewController = nil
        previous?.makeKey()
      }
    }
    let entered = expectation(description: "accepted native worker owns the input")
    let finished = expectation(description: "revoked native worker actually drained")
    let resume = DispatchSemaphore(value: 0)
    defer { resume.signal() }
    var terminalCount = 0
    let flow = IOSWalletPINAttemptFlow(purpose: .unlock,
      worker: DispatchQueue(label: "credential.engine-replacement.worker"),
      presenter: { prompt in
        try bridge.presentCredential(prompt, flow: .unlock, from: oldRoot, current: { true })
      }, attempt: { _, current in
        entered.fulfill()
        guard resume.wait(timeout: .now() + 8) == .success else { throw IOSVaultFailure.storage }
        XCTAssertFalse(current(), "Replacing the engine revokes the accepted operation before drain")
        throw IOSVaultFailure.cancelled
      })
    onMain {
      flow.start { result in
        if case .failure(.cancelled) = result {} else { XCTFail("Expected the original revoked result") }
        terminalCount += 1; finished.fulfill()
      }
    }
    waitForWalletPIN(in: oldRoot)
    onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: oldRoot) }
    wait(for: [entered], timeout: 3)
    try onMain {
      let original = try XCTUnwrap(bridge.testCredentialPrompt)
      let source = oldRoot.view!
      if detachOldRoot { oldWindow.rootViewController = nil; XCTAssertNil(source.window) }
      else { XCTAssertTrue(source.window === oldWindow) }
      newWindow.makeKeyAndVisible()
      newMessenger.configure(bridge, presenter: successor)
      XCTAssertTrue(source.isHidden)
      XCTAssertFalse(source.isUserInteractionEnabled)
      XCTAssertTrue(source.accessibilityElementsHidden)
      XCTAssertFalse(oldMessenger.hasCredentialHandler)
      XCTAssertTrue(newMessenger.hasCredentialHandler)
      XCTAssertTrue(bridge.testCredentialPrompt === original)
      XCTAssertTrue(bridge.requiresPrivacyCover)
      XCTAssertEqual(terminalCount, 0, "Native concealment cannot settle a still-running worker")
      let premature = IOSCredentialPrompt(purpose: .unlock) { _ in }
      XCTAssertThrowsError(try bridge.presentCredential(premature, flow: .unlock, from: successor, current: { true }))
    }
    resume.signal()
    wait(for: [finished], timeout: 3)
    let released = expectation(for: NSPredicate { _, _ in
      self.onMainValue { bridge.testCredentialPrompt == nil }
    }, evaluatedWith: nil)
    wait(for: [released], timeout: 3)
    try onMain {
      XCTAssertEqual(terminalCount, 1)
      let next = IOSCredentialPrompt(purpose: .unlock) { _ in }
      try bridge.presentCredential(next, flow: .unlock, from: successor, current: { true })
      XCTAssertTrue(bridge.testCredentialPrompt === next, "The exact successor can admit after native drain")
      next.interrupt(); next.finishPresentation()
    }
  }

  func testEntryWaitingEarlyHomeCannotReleaseBeforeNativeCleanupAndDetach() throws {
    try exerciseEntryWaitingPresentation(.earlyHome)
  }

  func testEntryWaitingOpenedAttemptCanRevealActualDartFailure() throws {
    try exerciseEntryWaitingPresentation(.entryFailure)
  }

  func testEntryWaitingLostReplyRetriesOnlyOnNewInspectAndRejectsOldAck() throws {
    try exerciseEntryWaitingPresentation(.retry)
  }

  func testEntryWaitingOldAckCannotUncoverCapturePrivacySuccessor() throws {
    try exerciseEntryWaitingPresentation(.privacy)
  }

  func testEntryWaitingSelectionChangeRejectsHomeAck() throws {
    try exerciseEntryWaitingPresentation(.selectionChanged)
  }

  func testEntryWaitingSelectionCaptureStorageFailureCannotRevealDartFailure() throws {
    try exerciseEntryWaitingPresentation(.captureReadFailure)
  }

  func testEntryWaitingCurrentSelectionStorageFailureCannotRevealDartFailure() throws {
    try exerciseEntryWaitingPresentation(.currentReadFailure)
  }

  func testEntryWaitingOpenedAttemptRequiresCapturedSelection() throws {
    try exerciseEntryWaitingPresentation(.openedAbsent)
  }

  func testEntryWaitingDisconnectedWindowReferenceRetiresBeforeReplacementBinds() throws {
    try exerciseEntryWaitingPresentation(.replacement)
  }

  func testEntryCaptureBeforeTerminalRetiresOnlyAfterPrivacyCoverIsInstalled() throws {
    try exerciseEntryWaitingPresentation(.captureDuringEntry)
  }

  func testEntryCaptureAtTerminalCannotInstallAnUnreleasableWaitingPlate() throws {
    try exerciseEntryWaitingPresentation(.captureAtTerminal)
  }

  func testEntryCaptureAfterOpenedRetiresBeforeUnsafeFailureAckAndSafeReturn() throws {
    try exerciseEntryWaitingPresentation(.captureWhileWaiting)
  }

  private enum EntryWaitingTestCase {
    case home, earlyHome, entryFailure, retry, privacy, selectionChanged
    case captureReadFailure, currentReadFailure, openedAbsent, replacement
    case captureDuringEntry, captureAtTerminal, captureWhileWaiting
  }

  private func exerciseEntryWaitingPresentation(_ scenario: EntryWaitingTestCase) throws {
    let (store, _, directory) = try actualMultiWalletStore()
    defer { try? store.lock(); try? FileManager.default.removeItem(at: directory) }
    try store.lock()
    let initialCounter = try store.files.snapshot().counter
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission,
      storageGate: gate, sessions: FaultVaultSessions(), testMultiWallet: store)
    var presentationSafe = true
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { presentationSafe }, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    var frames: [([String: Any], (Any?) -> Void)] = []
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      presenter = UIViewController()
      window = UIWindow(windowScene: scene); window.rootViewController = presenter
      window.makeKeyAndVisible()
      messenger.publicCredentialReply = { fields, reply in
        XCTAssertEqual(Set(fields.keys), ["version", "epoch", "revision", "surface"])
        XCTAssertEqual(fields["version"] as? Int, 2)
        frames.append((fields, reply))
      }
      messenger.configure(bridge, presenter: presenter)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      if scenario == .captureReadFailure { bridge.testEntrySelectionSession = { throw IOSVaultFailure.storage } }
      if scenario == .openedAbsent { bridge.testEntrySelectionSession = { throw IOSVaultFailure.cancelled } }
    }
    defer {
      onMain {
        window.isHidden = true; window.rootViewController = nil
        previous?.makeKey()
      }
    }
    func settle(_ condition: @escaping () -> Bool) {
      let ready = expectation(for: NSPredicate { _, _ in self.onMainValue(condition) }, evaluatedWith: nil)
      wait(for: [ready], timeout: 3)
    }
    func render(_ index: Int, surface: String? = nil, rendered: Bool = true) {
      onMain {
        var value = frames[index].0
        if let surface { value["surface"] = surface }
        value["rendered"] = rendered; frames[index].1(value)
      }
    }
    let completed = expectation(description: "entry API settles independently of visual ACK")
    var response: Any?
    onMain { messenger.call("vaultInspect", arguments: ["version": 2]) { response = $0; completed.fulfill() } }
    waitForWalletPIN(in: presenter)
    onMain { XCTAssertTrue(frames.isEmpty, "Public waiting does not replace an active credential editor") }
    if scenario == .captureDuringEntry || scenario == .captureAtTerminal {
      onMain {
        presentationSafe = false
        if scenario == .captureDuringEntry { bridge.captureProtectionChanged() }
        else { bridge.testCredentialPrompt?.interrupt() }
      }
      wait(for: [completed], timeout: 8)
      settle { bridge.testCredentialPrompt == nil }
      XCTAssertEqual(try store.files.snapshot().counter, initialCounter,
        "Capture before complete submission cannot reserve a credential attempt")
      onMain {
        XCTAssertTrue(frames.isEmpty)
        let mask = window.viewWithTag(IOSScanPreviewHost.privacyCoverTag)
        XCTAssertNotNil(mask)
        IOSScanPreviewHost.removePrivacyCoverIfSafe(in: window,
          captureSafe: false, cleanupRequiresCover: bridge.requiresPrivacyCover)
        XCTAssertTrue(window.viewWithTag(IOSScanPreviewHost.privacyCoverTag) === mask)
      }
      return
    }
    onMain { enterWalletPIN([1, 2, 3, 4, 5, 6], in: presenter) }
    wait(for: [completed], timeout: 8)
    XCTAssertEqual((response as? [String: Any])?["status"] as? String, "opened")
    settle { !frames.isEmpty }
    onMain {
      XCTAssertEqual(frames[0].0["surface"] as? String, "waiting")
      XCTAssertTrue(bridge.requiresPrivacyCover)
      XCTAssertNil(presenter.presentedViewController, "Shared input creates no native credential child")
    }
    XCTAssertNoThrow(try gate.acquireObservation().close(),
      "Visual waiting cannot retain the already-drained storage use")
    let inventory = bridgeCall(messenger, "vaultInventory", nil)
    if scenario == .captureReadFailure || scenario == .openedAbsent {
      XCTAssertEqual((inventory as? FlutterError)?.code, "vault_storage",
        "A failed selection fence denies inventory instead of restoring authority")
    } else { XCTAssertNotNil(inventory as? [String: Any]) }

    if scenario == .replacement {
      onMain {
        let oldSource = presenter.view!
        let scene = window.windowScene!
        window.isHidden = true; window.rootViewController = nil; window.windowScene = nil
        bridge.testClearDisconnectedEntryWindowReference()
        presenter = UIViewController(); window = UIWindow(windowScene: scene)
        window.rootViewController = presenter; window.makeKeyAndVisible()
        messenger.configure(bridge, presenter: presenter)
        XCTAssertTrue(oldSource.isHidden,
          "Retirement proves permanent native concealment, not inferred view destruction")
      }
      settle { bridge.testCredentialPrompt == nil && !bridge.hasPrivatePresentation }
      render(0, surface: "home")
      onMain { XCTAssertFalse(bridge.requiresPrivacyCover) }
      return
    }
    if scenario == .privacy {
      let locked = expectation(description: "native background selection lock drains")
      onMain {
        bridge.testMultiWalletBackgroundLockDidFinish = { locked.fulfill() }
        bridge.willResignActive(); bridge.resetSensitiveState()
      }
      wait(for: [locked], timeout: 8)
      settle { bridge.testCredentialPrompt == nil }
      render(0, surface: "home")
      onMain {
        XCTAssertTrue(bridge.requiresPrivacyCover,
          "Old waiting cannot substitute for the independent retirement frame proof")
        XCTAssertNotNil(window.viewWithTag(IOSScanPreviewHost.privacyCoverTag))
      }
      return
    }
    if scenario == .earlyHome {
      render(0, surface: "home")
      settle { bridge.requiresPrivacyCover }
      onMain { XCTAssertEqual(frames.count, 1) }
      return
    }
    var waitingIndex = 0
    if scenario == .retry {
      render(0, rendered: false)
      let drained = expectation(description: "exact inactive NACK is recorded")
      DispatchQueue.main.async { drained.fulfill() }; wait(for: [drained], timeout: 1)
      onMain { messenger.call("attachPublicPresentationClient", arguments: ["version": 2]) { _ in } }
      settle { frames.count == 2 }
      XCTAssertEqual(frames[1].0["epoch"] as? Int64, frames[0].0["epoch"] as? Int64)
      XCTAssertGreaterThan(frames[1].0["revision"] as? Int64 ?? 0, frames[0].0["revision"] as? Int64 ?? 0)
      render(0)
      waitingIndex = 1
    }
    if scenario == .selectionChanged { try store.lock() }
    if scenario == .currentReadFailure { onMain { bridge.testEntrySelectionSession = { throw IOSVaultFailure.storage } } }
    if scenario == .captureWhileWaiting {
      onMain { presentationSafe = false; bridge.captureProtectionChanged() }
      render(waitingIndex)
      let drained = expectation(description: "public capture ACK remains covered")
      DispatchQueue.main.async { drained.fulfill() }; wait(for: [drained], timeout: 1)
      onMain {
        XCTAssertTrue(bridge.requiresPrivacyCover)
        XCTAssertNotNil(bridge.testCredentialPrompt)
        presentationSafe = true
        bridge.resumeCredentialVisualProtectionIfSafe()
      }
    } else { render(waitingIndex) }
    if [.selectionChanged, .captureReadFailure, .currentReadFailure, .openedAbsent].contains(scenario) {
      settle { bridge.requiresPrivacyCover }
      onMain { XCTAssertFalse(frames.contains { $0.0["surface"] as? String == "home" }) }
      return
    }
    settle { frames.count == waitingIndex + 2 }
    let finalIndex = waitingIndex + 1
    onMain {
      XCTAssertNil(bridge.testCredentialPrompt,
        "The exact secret release ACK precedes final Home/failure proof")
      XCTAssertEqual(frames[finalIndex].0["surface"] as? String, "home")
      XCTAssertTrue(bridge.requiresPrivacyCover)
    }
    render(finalIndex, surface: scenario == .entryFailure ? "entryFailure" : "home")
    settle { !bridge.hasPrivatePresentation && !bridge.requiresPrivacyCover }
    XCTAssertNoThrow(try gate.acquireObservation().close())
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
        IOSVaultFailure.custodyCorrupt.channelCode)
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
    XCTAssertEqual(presenterRequests, configuredPresenterRequests,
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
    XCTAssertEqual(presenterRequests, configuredPresenterRequests,
      "An already-ready selected vault must not present another PIN keypad")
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
    XCTAssertEqual(bridgePresenterRequests, configuredBridgePresenterRequests,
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
      XCTAssertEqual(messenger.credentialFrame?["flow"] as? String, "unlock")
      XCTAssertTrue(messenger.credentialFrame?["vault"] is NSNull)
      XCTAssertNil(response, "Unlock cannot return an unauthenticated setup result")
      controller.interrupt()
    }
    wait(for: [replied], timeout: 3)
    let cancelled = try XCTUnwrap(response)
    XCTAssertEqual(Set(cancelled.keys), ["version", "status"])
    XCTAssertEqual(cancelled["version"] as? Int, 2)
    XCTAssertEqual(cancelled["status"] as? String, "cancelled")
  }

  func testDartUnlockRetirementLocksSelectionAndDrainsBeforeFreshInspect() throws {
    try checkDartUnlockRetirement(nativeBackgroundFirst: false)
  }

  func testDartRetirementAfterNativeBackgroundCannotLockTheOwnerTwice() throws {
    try checkDartUnlockRetirement(nativeBackgroundFirst: true)
  }

  private func checkDartUnlockRetirement(nativeBackgroundFirst: Bool) throws {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testInventoryObservation: {
        IOSVaultInventoryObservation(.locked, recoveryEligible: true)
      }, testSelectedWalletReady: { false })
    let messenger = NativeBridgeTestMessenger()
    var lockCalls = 0, retirementEvents = 0, lockFinished = false
    bridge.testMultiWalletBackgroundLock = { lockCalls += 1 }
    bridge.testMultiWalletBackgroundLockDidFinish = { lockFinished = true }
    messenger.outboundReply = { call, reply in
      guard call.method == "walletSelectionRetired",
            let fields = call.arguments as? [String: Any] else { reply(nil); return }
      retirementEvents += 1
      reply(["version": 1, "epoch": fields["epoch"]!, "rendered": true])
    }
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    try onMain {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      presenter = UIViewController(); window = UIWindow(windowScene: scene)
      window.rootViewController = presenter; window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer { onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() } }
    let inspected = expectation(description: "Revoked unlock returns without opening")
    var firstResponse: Any?
    onMain {
      messenger.call("vaultInspect", arguments: ["version": 2]) {
        firstResponse = $0; inspected.fulfill()
      }
    }
    waitForWalletPIN(in: presenter)
    let firstPrompt = try XCTUnwrap(onMainValue { bridge.testCredentialPrompt })
    let identity = try XCTUnwrap(onMainValue { messenger.credentialFrame }).filter {
      ["version", "id", "generation", "revision"].contains($0.key)
    }
    var status: IOSCredentialControlStatus = .unavailable
    onMain {
      messenger.holdCredentialRelease = true
      if nativeBackgroundFirst {
        bridge.willResignActive(); bridge.resetSensitiveState(); bridge.didBecomeActive()
        NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      }
      status = messenger.secretCall("retireCredential", arguments: identity)
      XCTAssertEqual(status, nativeBackgroundFirst ? .staleRoute : .accepted)
      if status != (nativeBackgroundFirst ? .staleRoute : .accepted) {
        // Preserve the first refusal, then close only this test-owned prompt.
        messenger.holdCredentialRelease = false
        firstPrompt.interrupt(.inactive)
      } else {
        XCTAssertEqual(retirementEvents, 1, "The native retirement event precedes the control reply")
        XCTAssertTrue(bridge.requiresPrivacyCover)
      }
    }
    wait(for: [inspected], timeout: 3)
    if status != (nativeBackgroundFirst ? .staleRoute : .accepted) { return }
    if nativeBackgroundFirst {
      XCTAssertEqual((firstResponse as? [String: Any])?["status"] as? String, "cancelled")
    } else { XCTAssertEqual((firstResponse as? FlutterError)?.code, "vault_inactive") }
    let drained = expectation(for: NSPredicate { _, _ in
      self.onMainValue { lockFinished && messenger.credentialReleaseReply != nil }
    }, evaluatedWith: nil)
    wait(for: [drained], timeout: 3)
    onMain {
      XCTAssertEqual(lockCalls, 1)
      XCTAssertTrue(bridge.requiresPrivacyCover, "Lock completion cannot replace the held secret release")
      XCTAssertEqual(messenger.secretCall("retireCredential", arguments: identity), .staleRoute)
      XCTAssertEqual(retirementEvents, 1)
      messenger.acknowledgeCredentialRelease()
    }
    let released = expectation(for: NSPredicate { _, _ in
      self.onMainValue { bridge.testCredentialPrompt == nil }
    }, evaluatedWith: nil)
    wait(for: [released], timeout: 3)
    let secondInspected = expectation(description: "Fresh inspection still needs new native input")
    var secondResponse: Any?
    onMain {
      messenger.call("vaultInspect", arguments: ["version": 2]) {
        secondResponse = $0; secondInspected.fulfill()
      }
    }
    waitForWalletPIN(in: presenter)
    try onMain {
      let fresh = try XCTUnwrap(bridge.testCredentialPrompt)
      XCTAssertFalse(fresh === firstPrompt)
      XCTAssertNil(secondResponse, "Retirement cannot authenticate the successor")
      XCTAssertEqual(messenger.secretCall("retireCredential", arguments: identity), .staleRoute)
      XCTAssertEqual(lockCalls, 1)
      XCTAssertEqual(retirementEvents, 1)
      fresh.interrupt()
    }
    wait(for: [secondInspected], timeout: 3)
    XCTAssertEqual((secondResponse as? [String: Any])?["status"] as? String, "cancelled")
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
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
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
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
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
        bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      }
    }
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    bridge.testAfterWalletAdditionTransfer = {
      DispatchQueue.main.sync {
        bridge.willResignActive()
        bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      }
    }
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
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testPresentationSafe: { true }, testMultiWallet: store)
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testPresentationSafe: { true }, testMultiWallet: store)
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
    XCTAssertEqual((bridgeCall(messenger, "acknowledgeSetupFrame", frame) as? [String: Any])?["acknowledged"] as? Bool, true)
    onMain {
      messenger.call("continueSetupFlow", arguments: frame.merging([
        "method": "pin", "useBiometrics": false
      ]) { _, new in new }) { outcome = $0 as? [String: Any]; done.fulfill() }
    }
    waitForWalletPIN(in: presenter)
    try onMain {
      let recovery = try XCTUnwrap(presenter.presentedViewController as? IOSRecoveryViewController)
      XCTAssertFalse(NativeRecoveryTestUI.descendants(recovery.view).contains { $0 is IOSSecretWordCell })
      recovery.close()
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

  func testForegroundLockWaitsForBackgroundRetiredCredentialRelease() throws {
    try checkEmptyRecoveryCredentialLock(background: true)
  }

  func testForegroundLockWaitingForCredentialReleaseRejectsAnotherDeparture() throws {
    try checkEmptyRecoveryCredentialLock(background: true, leavesAgain: true)
  }

  private func checkEmptyRecoveryCredentialLock(background: Bool, leavesAgain: Bool = false) throws {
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
      testVault: coordinator, admission: admission, testPresentationSafe: { true }, testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    let done = expectation(description: "initial empty recovery cancelled normally")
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
    XCTAssertEqual((bridgeCall(messenger, "acknowledgeSetupFrame", frame) as? [String: Any])?["acknowledged"] as? Bool, true)
    onMain {
      messenger.call("continueSetupFlow", arguments: frame.merging([
        "method": "pin", "useBiometrics": false
      ]) { _, new in new }) { outcome = $0 as? [String: Any]; done.fulfill() }
    }
    waitForWalletPIN(in: presenter)
    try onMain {
      let recovery = try XCTUnwrap(presenter.presentedViewController as? IOSRecoveryViewController)
      XCTAssertFalse(NativeRecoveryTestUI.descendants(recovery.view).contains { $0 is IOSSecretWordCell })
      if background {
        messenger.holdCredentialRelease = true
        bridge.willResignActive()
        bridge.resetSensitiveState()
      } else {
        var refusal: Any?
        messenger.call("lockVaultWallet", arguments: ["version": 1]) { refusal = $0 }
        XCTAssertEqual((refusal as? FlutterError)?.code, "vault_busy",
          "An active credential owner is not a background-retirement waiter")
        recovery.close()
      }
    }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(outcome?["phase"] as? String, background ? "failed" : "cancelled")
    if background {
      XCTAssertEqual(outcome?["code"] as? String, "vault_recovery_interrupted")
      onMain {
        bridge.didBecomeActive()
        NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      }
      let releasePending = expectation(for: NSPredicate { _, _ in
        self.onMainValue { messenger.credentialReleaseReply != nil }
      }, evaluatedWith: nil)
      wait(for: [releasePending], timeout: 3)
      let lockFinished = expectation(description: "Fresh foreground Lock joins the exact retired credential release")
      var lockReply: Any?
      onMain {
        XCTAssertNotNil(bridge.testCredentialPrompt)
        messenger.call("lockVaultWallet", arguments: ["version": 1]) {
          lockReply = $0; lockFinished.fulfill()
        }
        XCTAssertNil(lockReply,
          "Drained native setup with a pending visual release must not be refused as BUSY")
        if leavesAgain { bridge.willResignActive() }
        messenger.acknowledgeCredentialRelease()
      }
      wait(for: [lockFinished], timeout: 3)
      if leavesAgain {
        XCTAssertEqual((lockReply as? FlutterError)?.code, "vault_inactive",
          "A later departure revokes the original foreground Lock request")
      } else {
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
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testPresentationSafe: { true }, testMultiWallet: store)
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

    let begun = try XCTUnwrap(bridgeCall(messenger, "beginSetupFlow", ["version": 1, "id": setupID,
      "mode": "create", "profile": "ios-keychain-device-passcode"]) as? [String: Any])
    let setupOwner: [String: Any] = ["version": 1, "id": setupID,
      "generation": try XCTUnwrap(begun["generation"])]
    let first = setupOwner.merging(["revision": 1]) { _, new in new }
    XCTAssertEqual((bridgeCall(messenger, "acknowledgeSetupFrame", first) as? [String: Any])?["acknowledged"] as? Bool, true)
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
    var simulatesInactive = false
    let recovery = try XCTUnwrap(onMainValue { presenter.presentedViewController as? IOSRecoveryViewController })
    onMain {
      recovery.testForeground = { !simulatesInactive }
    }
    onMain {
      simulatesInactive = true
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
      XCTAssertTrue(recovery.testShieldVisible)
      XCTAssertFalse(NativeRecoveryTestUI.descendants(recovery.view).contains {
        $0 is IOSSecretWordCell
      })
      XCTAssertThrowsError(try gate.reserveOwner())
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
        XCTAssertTrue(recovery.testShieldVisible)
        XCTAssertFalse(NativeRecoveryTestUI.descendants(recovery.view).contains {
          $0 is IOSSecretWordCell
        })
        simulatesInactive = false
        bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
      }
      let introductionReady = expectation(for: NSPredicate { _, _ in
        self.onMainValue {
          introductionSnapshot != nil && bridge.testCredentialPrompt == nil && recovery.testPublicBackupDetached &&
            recovery.testShieldVisible &&
            !NativeRecoveryTestUI.descendants(recovery.view).contains { $0 is IOSSecretWordCell }
        }
      }, evaluatedWith: presenter)
      wait(for: [introductionReady], timeout: 3)
      onMain {
        XCTAssertTrue(recovery.testHasRecoverySession)
        XCTAssertNil(presenter.presentedViewController)
        XCTAssertTrue(presenter.view.accessibilityElementsHidden)
        XCTAssertTrue(window.subviews.contains { $0.accessibilityIdentifier == "vault.native.setup_frame_cover" && $0.isOpaque && $0.alpha == 1 })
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
      case setPIN, confirmPIN, masked, revealed, quiz, quizComplete, restoreEntry, restoreComplete
      var restores: Bool { self == .restoreEntry || self == .restoreComplete }
      var passesPIN: Bool { self != .setPIN && self != .confirmPIN }
    }

    for stage in Stage.allCases {
      for background in [false, true] {
        let (store, _, directory) = try actualMultiWalletStore(installWallet: false)
        let gate = IOSVaultStorageGate()
        let owner = try gate.reserveOwner()
        let worker = DispatchQueue(label: "recovery-step-retirement")
        let shown = expectation(description: "recovery owner mounted")
        let padReady = expectation(description: "setup keypad")
        let finished = expectation(description: "exact setup retirement")
        let native = RecoveryFaultNative()
        native.publicDisplay = true
        var recovery: IOSRecoveryViewController!
        var pad: IOSCredentialPrompt!
        var ui: NativeRecoveryTestUI!
        defer {
          onMain { ui?.hide() }
          owner.close()
          try? FileManager.default.removeItem(at: directory)
        }
        try onMain {
          let committer = IOSMultiWalletRecoveryCommitter(
            store: store, storageOwner: owner, worker: worker,
            presentPIN: { purpose, feedback, method, completion in
              pad = IOSCredentialPrompt(
                purpose: purpose, feedback: feedback, completion: completion)
              _ = try CredentialProtocolTestClient.forPrompt(pad)
              padReady.fulfill()
              return pad
            })
          recovery = IOSRecoveryViewController(
            testMode: stage.restores ? .restore : .create, native: native,
            committer: committer, capture: { .safe }
          ) { result in
            if background {
              XCTAssertTrue(result.failure == .inactive || result.failure == .recoveryInterrupted,
                "Background at \(stage) returned \(String(describing: result.failure))")
            } else { XCTAssertEqual(result.failure, .cancelled, "Cancel at \(stage)") }
            finished.fulfill()
          }
          ui = try NativeRecoveryTestUI(recovery, publicBackup: !stage.restores) { shown.fulfill() }
        }
        wait(for: [shown, padReady], timeout: 8)
        func enterPIN(_ lastDigit: Int) throws {
          onMain { enterProtocolPIN(Array(1...lastDigit), in: pad) }
        }
        onMain {
          XCTAssertEqual(native.creates, 0)
          XCTAssertEqual(pad.testPurpose, .set)
        }
        try enterPIN(stage == .setPIN ? 2 : 6)
        if stage != .setPIN {
          let confirming = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            pad.testPurpose == .confirm
          }, object: nil)
          wait(for: [confirming], timeout: 8)
          try enterPIN(stage == .confirmPIN ? 2 : 6)
        }
        if stage.passesPIN {
          let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            recovery.presentedViewController == nil && (stage.restores
              ? !recovery.testShieldVisible : ui.publicBackupPhase == .backupIntroduction)
          }, object: nil)
          wait(for: [ready], timeout: 8)
          try onMain {
            switch stage {
            case .revealed:
              try ui.showSetupWordsIfNeeded()
            case .quiz, .quizComplete:
              try ui.startBackupQuiz()
              if stage == .quizComplete {
                for index in 0..<24 {
                  let views = NativeRecoveryTestUI.descendants(recovery.view)
                  XCTAssertTrue(views.compactMap { ($0 as? UILabel)?.text }
                    .contains(IOSNativeCopy.backupQuizSelectWord(index + 1)))
                  let choice = try XCTUnwrap(views.compactMap { $0 as? UIButton }.first {
                    $0.accessibilityIdentifier == "vault.native.recovery.quiz_option_1"
                  })
                  let expectedWord = index == 23 ? "art" : "abandon"
                  XCTAssertTrue(choice.configuration?.title == expectedWord || choice.currentTitle == expectedWord)
                  try ui.click(expectedWord)
                  XCTAssertEqual(native.confirmationChecks, index + 1)
                  XCTAssertFalse(choice.isUserInteractionEnabled)
                  // Match the existing bounded wait for the source feedback swap.
                  let deadline = Date().addingTimeInterval(1.5)
                  while choice.isDescendant(of: recovery.view), Date() < deadline {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                  }
                  XCTAssertFalse(choice.isDescendant(of: recovery.view))
                  if index == 23 {
                    // Clearing the old choice precedes UIKit's detach callback.
                    // Keep the same budget while waiting for the actual frame.
                    while (ui.publicBackupPhase != .backupConfirmed || !recovery.testPublicBackupDetached),
                          !recovery.testIsClosed, Date() < deadline {
                      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                    }
                    XCTAssertEqual(ui.publicBackupPhase, .backupConfirmed)
                    XCTAssertTrue(recovery.testPublicBackupDetached)
                    XCTAssertFalse(NativeRecoveryTestUI.descendants(recovery.view).contains {
                      $0 is IOSSecretWordCell || $0 is UITextField
                    })
                  } else {
                    let labels = NativeRecoveryTestUI.descendants(recovery.view)
                      .compactMap { ($0 as? UILabel)?.text }
                    XCTAssertTrue(labels.contains(IOSNativeCopy.backupQuizSelectWord(index + 2)))
                  }
                }
                XCTAssertEqual(native.confirmationChecks, 24)
              }
            case .restoreComplete:
              for _ in 0..<23 { try ui.typeAndSubmit("abandon") }
              try ui.typeAndSubmit("art")
            default:
              break
            }
          }
        }
        onMain {
          if background {
            NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
          } else { recovery.close() }
          XCTAssertTrue(recovery.testShieldVisible)
        }
        wait(for: [finished], timeout: 8)
        XCTAssertEqual(store.observation().state, .empty)
        // A new reservation through the same store proves that no original
        // draft or checked PIN grant still owns the setup admission.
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
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      bridge.willResignActive()
      XCTAssertTrue(events.isEmpty,
        "A native fullscreen modal must not retire the selected vault")
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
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

  func testNonRetryableWalletLockFailureRequiresPublicGuidanceACKBeforeUncovering() throws {
    for failure in [IOSVaultFailure.storage, .native] {
      let admission = IOSRustAdmission()
      let bridge = NativeBridge(
        testVault: IOSVaultCoordinator(admission: admission), admission: admission)
      let messenger = NativeBridgeTestMessenger()
      var sceneDelegate: SceneDelegate!
      var window: UIWindow!, previous: UIWindow?, scene: UIWindowScene!
      let firstFinished = expectation(description: "non-retryable background Lock finished")
      let retryFinished = expectation(description: "foreground Lock still fails")
      let guidanceShown = expectation(description: "exact public lock guidance requested")
      var guidanceFrame: [String: Any]?, guidanceReply: ((Any?) -> Void)?
      messenger.publicCredentialReply = { fields, reply in
        XCTAssertEqual(fields["surface"] as? String, "lockFailure")
        guidanceFrame = fields; guidanceReply = reply; guidanceShown.fulfill()
      }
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
        messenger.configure(bridge, presenter: presenter)
        bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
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
        XCTAssertEqual(cover.alpha, 1)
        XCTAssertTrue(cover.isOpaque)
        XCTAssertTrue(window.subviews.last === cover)
        XCTAssertTrue(bridge.testMultiWalletBackgroundLockIsPending)
        XCTAssertTrue(bridge.requiresPrivacyCover)
        sceneDelegate.sceneDidBecomeActive(scene)
        NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      }
      wait(for: [retryFinished, guidanceShown], timeout: 2)
      try onMain {
        let cover = try XCTUnwrap(window.viewWithTag(IOSScanPreviewHost.privacyCoverTag))
        XCTAssertTrue(bridge.requiresPrivacyCover)
        XCTAssertTrue(bridge.testMultiWalletBackgroundLockIsPending)
        XCTAssertEqual(cover.alpha, 1)
        XCTAssertTrue(cover.isOpaque)
        var reply = try XCTUnwrap(guidanceFrame)
        XCTAssertEqual(Set(reply.keys), ["version", "epoch", "revision", "surface"])
        XCTAssertEqual(reply["version"] as? Int, 2)
        reply["rendered"] = true
        guidanceReply?(reply)
      }
      let painted = expectation(for: NSPredicate { _, _ in
        self.onMainValue { !bridge.requiresPrivacyCover }
      }, evaluatedWith: nil)
      wait(for: [painted], timeout: 2)
      onMain {
        XCTAssertTrue(bridge.testMultiWalletBackgroundLockIsPending,
          "Public guidance paint cannot clear the native custody lock fence")
        XCTAssertTrue(bridge.walletLockFailureRequiresGuidance)
        IOSScanPreviewHost.removePrivacyCoverIfSafe(in: window, captureSafe: true,
          cleanupRequiresCover: bridge.requiresPrivacyCover)
        XCTAssertNil(window.viewWithTag(IOSScanPreviewHost.privacyCoverTag))
      }
      XCTAssertEqual((bridgeCall(messenger, "vaultInventory", nil) as? FlutterError)?.code, "vault_busy")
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
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      bridge.resetSensitiveState()
    }
    wait(for: [failed], timeout: 2)
    onMain {
      XCTAssertTrue(bridge.walletLockFailureRequiresGuidance)
      XCTAssertTrue(bridge.requiresPrivacyCover)
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockHasCleanupFault)
      bridge.testMultiWalletBackgroundLock = {}
      bridge.testMultiWalletBackgroundLockDidFinish = { locked.fulfill() }
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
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
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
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
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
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
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      bridge.resetSensitiveState()
    }
    wait(for: [firstEvent, firstLockFinished], timeout: 2)
    onMain {
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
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
    onMain { bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge); bridge.resetSensitiveState() }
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
      context.bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: context.bridge)
      enterWalletPIN([1, 2, 3, 4, 5, 6], in: context.presenter)
    }
    let visible = expectation(for: NSPredicate { _, _ in
      self.onMainValue {
        guard let phrase = context.presenter.presentedViewController
          as? IOSPhraseViewController,
          phrase.presentedViewController == nil else { return false }
        return NativeRecoveryTestUI.descendants(phrase.view)
          .filter { $0.accessibilityLabel?.hasPrefix("Word ") == true }.count == 24
      }
    }, evaluatedWith: context.presenter)
    wait(for: [visible], timeout: 8)
    #if VAULT_NATIVE_POLISH_CAPTURE
    let phrase = onMainValue { context.presenter.presentedViewController as! IOSPhraseViewController }
    for profile in NativePolishCapture.remainingBoardProfiles {
      try polishOnMain {
        let labels = NativeRecoveryTestUI.descendants(phrase.view).compactMap { $0 as? UILabel }
        XCTAssertTrue(labels.contains { $0.text == IOSNativeCopy.walletPINNumberedWalletName(1) }, "The actual selected-PIN route includes its native wallet eyebrow")
        try NativePolishCapture.record("phrase-selected", profile: profile, controller: phrase, test: self)
      }
    }
    #endif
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
    XCTAssertEqual(binding.withBytes {
      vault_network_bind_current($0.baseAddress, $0.count)
    }, 0)
    let target: IOSVaultNetwork = IOSVaultNetwork.selected == .mainnet ? .testnet : .mainnet
    let begun = binding.withBytes {
      vault_network_switch_begin(
        target.rawValue, $0.baseAddress, $0.count)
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
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(
      sessions: sessions)
    defer { try? FileManager.default.removeItem(at: directory) }
    onMain { coordinator.didBecomeActive() }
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

  func testBackgroundErasesDeliveredViewingKeyHandleWithoutSecondCompletion() throws {
    let sessions = FaultVaultSessions()
    let (coordinator, _, directory) = try actualMultiWalletCoordinator(sessions: sessions)
    defer { try? FileManager.default.removeItem(at: directory) }
    onMain { coordinator.didBecomeActive() }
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission)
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
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { messenger.configure(bridge, presenter: nil); bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge) }
    installFixedSelectedReauthorization(on: coordinator, store: store)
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

  private func preparedBridgePhrase(
    authenticateBiometricEnrollment: @escaping (
      IOSWalletCredentialIdentity, @escaping () -> Bool
    ) throws -> Bool = {
      try IOSVaultBiometrics.shared.authenticateIfEnabled($0, current: $1)
    }
  ) throws -> BridgePhraseContext {
    let (store, keychain, directory) = try actualMultiWalletStore(
      authenticateBiometricEnrollment: authenticateBiometricEnrollment)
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
      messenger.configure(bridge, presenter: presenter)
      bridge.didBecomeActive(); NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    return BridgePhraseContext(
      bridge: bridge, messenger: messenger, presenter: presenter, window: window,
      previous: previous, coordinator: coordinator, keychain: keychain,
      store: store, directory: directory, sessions: sessions,
      id: String(repeating: "8b", count: 32))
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
    let expected: IOSCredentialControlStatus = peer.credentialFrame?["feedback"] as? String == "delayed" ? .busy : .accepted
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
  private func requestCredentialBack(_ prompt: IOSCredentialPrompt) -> IOSCredentialControlStatus {
    if let peer = NativeBridgeTestMessenger.forPrompt(prompt) {
      let names = peer.credentialFrame?["actions"] as? [String] ?? []
      return peer.credentialAction(names.contains("back") ? .back : .cancel)
    }
    do {
      let peer = try CredentialProtocolTestClient.forPrompt(prompt)
      let names = peer.lastFrame?["actions"] as? [String] ?? []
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
    let verified = try store.verifyAccountReveal(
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
    let bridge = NativeBridge(testVault: coordinator, admission: IOSRustAdmission(),
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    onMain {
      bridge.requestCameraPermission { outcome in
        XCTAssertEqual(outcome.failure, .inactive)
        if case .success = outcome { XCTFail("Inactive is not an OS permission decision") }
      }
    }
  }

}
